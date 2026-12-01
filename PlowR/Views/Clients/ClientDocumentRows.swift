import SwiftUI
import SwiftData

/// What a client's document rows open, shared by the client's page (its
/// newest three) and See All (every one): Edit, Paid, Share, and Revise or
/// Void. One object so both screens behave the same; the screen applies
/// `.clientDocumentActions(_:client:)` once, at its list.
@Observable
final class ClientDocumentActions {
    var gate: ProGate?
    /// A draft, or a revision not yet sent, open in the editor.
    var editing: Proposal?
    /// Revise was tapped on an invoice that's out: Create Revision or Void.
    var revising: Proposal?
    /// Paid was tapped on a document row: asked first (markPaidConfirmation).
    var markingPaid: Proposal?
    /// Share was tapped: its PDF is written, then shared.
    var sharing: Proposal?
    fileprivate var share: DocumentShare?
    /// A document's PDF couldn't be written to share.
    var shareFailure: ShareFile.Failure?

    fileprivate struct DocumentShare: Identifiable {
        let proposal: Proposal
        let url: URL
        var id: URL { url }
    }
}

extension View {
    /// The sheets and prompts behind `ClientDocumentRow`'s buttons.
    func clientDocumentActions(_ actions: ClientDocumentActions, client: Client) -> some View {
        modifier(ClientDocumentActionsModifier(actions: actions, client: client))
    }
}

private struct ClientDocumentActionsModifier: ViewModifier {
    @Bindable var actions: ClientDocumentActions
    let client: Client
    @Environment(\.modelContext) private var modelContext
    @Environment(\.access) private var access
    @Environment(UndoCenter.self) private var undoCenter
    @Query private var allProfiles: [BusinessProfile]
    @Query private var allPaymentMethods: [PaymentMethod]
    /// Asked before sharing an invoice while the client has credit (ClientCredits.offerBeforeSending).
    @State private var creditOffer: ClientCredits.SendOffer?

    func body(content: Content) -> some View {
        content
            .proGateSheet($actions.gate)
            .markPaidConfirmation($actions.markingPaid)
            .shareFileAlert($actions.shareFailure)
            .sheet(item: $actions.editing) { proposal in
                ProposalEditView(proposal: proposal,
                                 termsDays: DocumentEdits.termsDays(for: proposal, profiles: allProfiles),
                                 client: client)
            }
            .alert(creditOffer?.question ?? "", isPresented: Binding(get: { creditOffer != nil },
                                                                     set: { if !$0 { creditOffer = nil } }),
                   presenting: creditOffer) { offer in
                Button("Apply") {
                    undoCenter.applyCredit(offer.amount, to: offer.invoice)
                    writeShare(offer.invoice)
                }
                Button("Not Now", role: .cancel) { writeShare(offer.invoice) }
            } message: { offer in
                Text("It comes off the balance before it's sent: \(Money.text(offer.amount)), after tax, like a payment.")
            }
            // Sent to the client from the share sheet (Mark Sent on): they're
            // awaiting a response.
            .sheet(item: $actions.share) { share in
                DocumentShareView(url: share.url, document: share.proposal, in: modelContext) {
                    undoCenter.endCreditUndo()
                }
                    .presentationDetents([.medium, .large])
            }
            .onChange(of: actions.sharing) { _, proposal in
                guard let proposal else { return }
                actions.sharing = nil
                shareDocument(proposal)
            }
            // An invoice that's out is a record: revised or voided, never
            // edited under its number or reset (InvoiceRecords).
            .confirmationDialog(
                "Revise or Void",
                isPresented: Binding(
                    get: { actions.revising != nil },
                    set: { if !$0 { actions.revising = nil } }
                ),
                titleVisibility: .visible
            ) {
                Button("Create Revision") {
                    if let doc = actions.revising { ServiceLog.revise(doc, client: client, in: modelContext) }
                    actions.revising = nil
                }
                Button("Void Invoice", role: .destructive) {
                    if let doc = actions.revising { InvoiceRecords.void(doc, note: "Voided", in: modelContext) }
                    actions.revising = nil
                }
                Button("Cancel", role: .cancel) { actions.revising = nil }
            } message: {
                if let doc = actions.revising {
                    let copyNumber = InvoiceNumbering.nextRevision(of: doc.invoiceNumber,
                                                                   operatorID: doc.operatorID, in: modelContext)
                    Text("A revision, \(copyNumber), replaces \(doc.invoiceNumber): what was paid moves to it, and \(doc.invoiceNumber) is kept as void. Void takes \(doc.invoiceNumber) back with no replacement: it stays on record and owes nothing, and if nothing was paid on it, its work can be billed again.")
                }
            }
    }

    private func shareDocument(_ proposal: Proposal) {
        // A draft going out is dated today before its PDF is made, and
        // credit the client has is offered first, never applied unasked
        // (DocumentSends.prepare, as the document's page does).
        if let offer = DocumentSends.prepare(proposal, in: modelContext) {
            creditOffer = offer
        } else {
            writeShare(proposal)
        }
    }

    /// The document's PDF written and the share sheet opened.
    private func writeShare(_ proposal: Proposal) {
        let methods = allPaymentMethods
            .filter { $0.operatorID == client.operatorID && $0.isActive }
            .sorted { $0.sortOrder < $1.sortOrder }
        let data = PDFGenerator.generate(
            proposal: proposal,
            zones: client.sortedZones,
            profile: BusinessProfiles.current(allProfiles, operatorID: client.operatorID),
            paymentMethods: methods,
            forceIsInvoice: proposal.isInvoice,
            madeWithPlowR: access.showsMadeWithPlowR
        )
        let url = DocumentFile.url(for: proposal)
        switch ShareFile.write(data, to: url) {
        case .success(let url): actions.share = .init(proposal: proposal, url: url)
        case .failure(let failure): actions.shareFailure = failure
        }
    }
}

/// One of a client's documents: status, number or date, amount and balance,
/// with Share, and Paid, Revise or Edit by status.
struct ClientDocumentRow: View {
    let document: Proposal
    @Bindable var actions: ClientDocumentActions
    @Environment(\.access) private var access
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        // The details and amount side by side, stacked at accessibility
        // sizes; the actions on a line of their own under them, glove-sized
        // (44 pt), wrapping to a column when they don't fit across.
        let stacked = typeSize.isAccessibilitySize
        VStack(alignment: .leading, spacing: PlowRLayout.space1) {
            (stacked ? AnyLayout(VStackLayout(alignment: .leading, spacing: PlowRLayout.space1))
                     : AnyLayout(HStackLayout(spacing: PlowRLayout.space2))) {
                VStack(alignment: .leading, spacing: 4) {
                    HStack(spacing: 5) {
                        StatusChip(document.invoiceStatus.rawValue, systemImage: document.invoiceStatus.systemImage,
                                   status: document.invoiceStatus.chipStatus)
                        if !document.revisionOf.isEmpty {
                            StatusChip("Revision", status: .scheduled)
                        }
                    }
                    Text(document.isInvoice
                         ? document.invoiceNumber
                         : "Proposal · \(document.createdAt.formatted(date: .abbreviated, time: .omitted))")
                        .font(.subheadline)
                        .fontWeight(.medium)
                    if document.isInvoice, let due = document.invoiceDueDate {
                        Text("Due \(due.formatted(date: .abbreviated, time: .omitted))")
                            .font(.caption)
                            .foregroundStyle(PlowRColor.inkSecondary)
                    }
                }
                if !stacked { Spacer() }
                VStack(alignment: stacked ? .leading : .trailing, spacing: 6) {
                    Text(Money.text(document.total))
                        .font(.subheadline)
                        .fontWeight(.semibold)
                    BalanceDueCaption(document: document)
                }
            }
            ViewThatFits(in: .horizontal) {
                HStack(spacing: PlowRLayout.space1) {
                    Spacer(minLength: 0)
                    buttons
                }
                VStack(alignment: .leading, spacing: 0) {
                    buttons
                }
            }
        }
        .padding(.vertical, 2)
    }

    /// Share, and Paid, Revise or Edit by status.
    @ViewBuilder
    private var buttons: some View {
        Button {
            $actions.gate.unless(ProGate.shareDocument(access, document)) {
                actions.sharing = document
            }
        } label: {
            Image(systemName: "square.and.arrow.up")
        }
        .buttonStyle(.plowRRowAction())
        .accessibilityLabel(document.isInvoice ? "Share Invoice" : "Share Proposal")

        if document.invoiceStatus == .sent || document.invoiceStatus == .overdue {
            Button("Paid") {
                actions.markingPaid = document
            }
            .buttonStyle(.plowRRowAction(.done))
            .accessibilityLabel("Mark Paid")
            Button("Revise") {
                $actions.gate.unless(ProGate.edit(access)) { actions.revising = document }
            }
            .buttonStyle(.plowRRowAction())
        } else if document.invoiceStatus == .draft {
            Button("Edit") {
                actions.editing = document
            }
            .buttonStyle(.plowRRowAction())
        } else if document.invoiceStatus == .paid, InvoiceRecords.canEditInPlace(document) {
            // A paid invoice's revision not yet sent: still edited.
            Button("Edit") {
                actions.editing = document
            }
            .buttonStyle(.plowRRowAction())
        } else if document.invoiceStatus == .paid {
            Button("Revise") {
                $actions.gate.unless(ProGate.edit(access)) { actions.revising = document }
            }
            .buttonStyle(.plowRRowAction())
        }
    }
}

/// See All on the client's page: every document of the client's, newest
/// first, but any a delete is holding for its Undo (UndoCenter), as the
/// page leaves them out, so its count matches the page's.
struct ClientDocumentsListView: View {
    let client: Client
    @Environment(UndoCenter.self) private var undoCenter
    @Query private var allDocuments: [Proposal]
    @State private var actions = ClientDocumentActions()

    private var documents: [Proposal] {
        allDocuments.filter { !undoCenter.isPendingDeletion($0) }
    }

    init(client: Client) {
        self.client = client
        let clientID = client.id.uuidString
        _allDocuments = Query(filter: #Predicate<Proposal> { $0.clientID == clientID },
                              sort: \Proposal.createdAt, order: .reverse)
    }

    var body: some View {
        List {
            let shown = documents
            Section {
                ForEach(shown) { document in
                    ClientDocumentRow(document: document, actions: actions)
                }
            } header: {
                Text("\(shown.count) document\(shown.count == 1 ? "" : "s")")
                    .foregroundStyle(PlowRColor.inkSecondary)
            }
            .listRowBackground(PlowRColor.surface)
        }
        .plowRGrouped()
        .navigationTitle("Documents")
        .navigationBarTitleDisplayMode(.inline)
        .clientDocumentActions(actions, client: client)
    }
}
