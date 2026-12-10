import SwiftUI
import SwiftData

struct ProposalDetailView: View {
    @Bindable var proposal: Proposal
    @Environment(\.modelContext) private var modelContext
    @Environment(\.dismiss) private var dismiss
    @Environment(\.access) private var access
    @State private var gate: ProGate?
    @Query private var allProfiles: [BusinessProfile]
    @Query private var allPaymentMethods: [PaymentMethod]
    @Query private var allClients: [Client]
    @Query private var allServiceItems: [ServiceItem]
    @Query private var allContracts: [Contract]
    /// For a number two devices both gave out (InvoiceRecords).
    @Query private var allProposals: [Proposal]
    /// This client's, for when they were last reminded (InvoiceReminders).
    @Query private var clientTexts: [SentText]

    @State private var pdfData: Data? = nil
    @State private var shareURL: URL? = nil
    @State private var showingShare = false
    /// The PDF couldn't be written: said, and nothing offered to share.
    @State private var shareFailure: ShareFile.Failure?
    @State private var showingEditView = false
    @State private var showingReviseDialog = false
    /// A reminder written, open in Messages or Mail.
    @State private var reminder: InvoiceReminders.Draft?
    @State private var showingPayments = false
    @Environment(UndoCenter.self) private var undoCenter
    /// Asked before sharing an invoice whose client has credit (ClientCredits.offerBeforeSending).
    @State private var creditOffer: ClientCredits.SendOffer?
    /// A contract being made from this proposal (Contracts.draft(from:)).
    @State private var contractDraft: Contracts.Draft?
    /// Share, Email or Text, waiting on the credit question.
    @State private var pendingSend: SendRoute = .share
    /// Mail or Messages open (or the share sheet, when they can't send).
    @State private var composing: Composing?
    /// Mail or Messages said the send failed.
    @State private var sendFailed = false
    @State private var showingSends = false

    /// How the document is going out.
    enum SendRoute { case share, email, text }

    /// Email or Text, opened with the PDF written for it.
    struct Composing: Identifiable {
        enum Kind { case mail, messages, shareSheet }
        let kind: Kind
        let channel: DocumentSendChannel
        let url: URL
        let data: Data
        let message: DocumentMessage.Message
        let recipient: String
        let id = UUID()
    }

    init(proposal: Proposal) {
        self.proposal = proposal
        let clientID = proposal.clientID
        _clientTexts = Query(filter: #Predicate<SentText> { $0.clientID == clientID })
    }

    // MARK: - Computed Properties

    private var profile: BusinessProfile? {
        BusinessProfiles.current(allProfiles, operatorID: proposal.operatorID)
    }

    private var activePaymentMethods: [PaymentMethod] {
        allPaymentMethods
            .filter { $0.operatorID == proposal.operatorID && $0.isActive }
            .sorted { $0.sortOrder < $1.sortOrder }
    }

    private var proposalClient: Client? {
        allClients.first { $0.id.uuidString == proposal.clientID }
    }

    private var status: InvoiceStatus { proposal.invoiceStatus }

    private var navTitle: String {
        proposal.isInvoice ? proposal.invoiceNumber : "Quote"
    }

    /// The top banner about the client's credit: "Dana has $20.00 credit ·
    /// Apply" on an invoice it can pay, or how much more was used than
    /// given. Nil with nothing to say.
    private var creditBanner: (text: String, amount: Double, overUsed: Bool)? {
        guard proposal.isInvoice, proposal.voidedAt == nil, proposalClient != nil else { return nil }
        let available = ClientCredits.available(clientID: proposal.clientID, in: modelContext)
        let name = proposal.clientName.isEmpty ? "The client" : proposal.clientName
        if let overUsed = ClientCredits.overUsedText(available), proposal.creditApplied > 0 || proposal.balanceDue > 0 {
            return ("\(name)'s credit: \(overUsed). Remove it from one invoice in Payments.", 0, true)
        }
        let most = ClientCredits.mostToApply(to: proposal, in: modelContext)
        guard most > 0 else { return nil }
        return ("\(name) has \(Money.text(available)) credit", most, false)
    }


    // MARK: - Body

    var body: some View {
        if proposal.isDeleted || proposal.modelContext == nil {
            // Deleted on another device while open: nothing left to show.
            Color.clear.onAppear { dismiss() }
        } else {
            document
        }
    }

    private var document: some View {
        Group {
            if let data = pdfData {
                PDFKitView(data: data)
                    .ignoresSafeArea(edges: .bottom)
            } else {
                ProgressView("Generating PDF…")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .navigationTitle(navTitle)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                if shareURL != nil {
                    Button { startSend(.share) } label: {
                        Image(systemName: "square.and.arrow.up")
                    }
                    .accessibilityLabel(proposal.isInvoice ? "Share Invoice" : "Share Quote")
                } else {
                    Image(systemName: "square.and.arrow.up")
                        .foregroundStyle(.tertiary)
                        .accessibilityLabel(proposal.isInvoice ? "Share Invoice" : "Share Quote")
                        .accessibilityValue("Unavailable")
                }
            }
        }
        .safeAreaInset(edge: .top) {
            // A contract payment billed by two invoices (made on two devices
            // before they synced): never removed by itself; said here, with
            // which one to take back.
            if ContractInstallments.hasDuplicate(proposal, among: allProposals),
               let other = ContractInstallments.otherInvoice(billing: proposal, among: allProposals) {
                VStack(alignment: .leading, spacing: 6) {
                    Label(ContractInstallments.duplicateAdvice(for: proposal, other: other),
                          systemImage: "exclamationmark.triangle.fill")
                        .foregroundStyle(PlowRColor.Status.owed.text)
                    NavigationLink { ProposalDetailView(proposal: other) } label: {
                        // Two sent copies can share a number: then by when it was made.
                        Text(other.invoiceNumber.isEmpty || other.invoiceNumber == proposal.invoiceNumber
                             ? "Open the other copy, made \(other.createdAt.formatted(date: .abbreviated, time: .shortened))"
                             : "Open \(other.invoiceNumber)")
                            .fontWeight(.semibold)
                            .frame(minHeight: 44)
                            .contentShape(Rectangle())
                    }
                }
                .font(.footnote)
                .padding(10)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(.ultraThinMaterial)
            } else if InvoiceRevisions.hasOtherRevision(proposal, among: allProposals),
                      let other = InvoiceRevisions.otherRevision(of: proposal, among: allProposals) {
                // One invoice revised on two devices before they synced: both
                // revisions bill it. Never taken back by itself; said here.
                VStack(alignment: .leading, spacing: 6) {
                    Label(InvoiceRevisions.advice(for: proposal, other: other),
                          systemImage: PlowRSymbol.warning.name)
                        .foregroundStyle(PlowRColor.Status.owed.text)
                    NavigationLink { ProposalDetailView(proposal: other) } label: {
                        Text(InvoiceRevisions.linkTitle(to: other, from: proposal))
                            .fontWeight(.semibold)
                            .frame(minHeight: 44)
                            .contentShape(Rectangle())
                    }
                }
                .font(.footnote)
                .padding(10)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(.ultraThinMaterial)
            } else if let banner = creditBanner {
                // The client's credit, offered (never applied by itself), or
                // said when more was used than given.
                HStack(spacing: PlowRLayout.space2) {
                    Label(banner.text, systemImage: banner.overUsed ? PlowRSymbol.warning.name : "creditcard")
                        .foregroundStyle(banner.overUsed ? PlowRColor.Status.overdue.text : PlowRColor.ink)
                    Spacer()
                    if banner.amount > 0 {
                        Button("Apply") {
                            if undoCenter.applyCredit(banner.amount, to: proposal) { Haptics.success() }
                            generatePDF()
                        }
                        .buttonStyle(.plowRRowAction())
                    }
                }
                .font(.footnote)
                .padding(10)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(.ultraThinMaterial)
            } else if InvoiceRecords.hasDuplicateNumber(proposal, among: allProposals) {
                // Two sent invoices with one number (made on two devices before
                // they synced): never renumbered, since the client has it; said here.
                Label("Another invoice also has the number \(proposal.invoiceNumber). They were made on two devices before they synced; revise or void one.",
                      systemImage: "exclamationmark.triangle.fill")
                    .font(.footnote)
                    .foregroundStyle(PlowRColor.Status.owed.text)
                    .padding(10)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(.ultraThinMaterial)
            }
        }
        .safeAreaInset(edge: .bottom) {
            actionBar
                .background(.ultraThinMaterial)
        }
        .proGateSheet($gate)
        .shareFileAlert($shareFailure)
        .onAppear { generatePDF() }
        .onChange(of: access.showsMadeWithPlowR) { _, _ in generatePDF() }
        .onChange(of: proposal.total) { _, _ in generatePDF() }
        .onChange(of: proposal.invoicePaidAt) { _, _ in generatePDF() }
        .onChange(of: proposal.amountPaid) { _, _ in generatePDF() }
        .onChange(of: proposal.invoiceSentAt) { _, _ in generatePDF() }
        .onChange(of: proposal.invoiceDate) { _, _ in generatePDF() }
        .onChange(of: proposal.voidedAt) { _, _ in generatePDF() }
        .onChange(of: proposal.creditApplied) { _, _ in generatePDF() }
        .alert(creditOffer?.question ?? "", isPresented: Binding(get: { creditOffer != nil },
                                                                 set: { if !$0 { creditOffer = nil } }),
               presenting: creditOffer) { offer in
            Button("Apply") {
                undoCenter.applyCredit(offer.amount, to: proposal)
                deliver(pendingSend)
            }
            Button("Not Now", role: .cancel) { deliver(pendingSend) }
        } message: { offer in
            Text("It comes off the balance before it's sent: \(Money.text(offer.amount)), after tax, like a payment.")
        }
        .onChange(of: allProfiles) { _, _ in generatePDF() }
        // Sent to the client from the share sheet (Mark Sent on): they're
        // awaiting a response.
        .sheet(isPresented: $showingShare) {
            if let url = shareURL {
                DocumentShareView(url: url, document: proposal, in: modelContext) { undoCenter.endCreditUndo() }
                    .presentationDetents([.medium, .large])
            }
        }
        // Email and Text: Mail or Messages with the PDF, or the share sheet
        // with the PDF and the message when they can't send here.
        .sheet(item: $composing) { compose in
            composer(compose)
        }
        .sheet(isPresented: $showingSends) {
            DocumentSendsView(document: proposal)
                .presentationDetents([.medium, .large])
        }
        .alert("Not Sent", isPresented: $sendFailed) {
            Button("OK", role: .cancel) {}
        } message: {
            Text("Mail or Messages couldn't send it, so it isn't marked sent. Try again, or use Share.")
        }
        .reminderComposer($reminder)
        .sheet(isPresented: Binding(get: { contractDraft != nil }, set: { if !$0 { contractDraft = nil } })) {
            if let client = proposalClient, let draft = contractDraft {
                ContractEditView(client: client, draft: draft)
            }
        }
        .sheet(isPresented: $showingPayments) {
            InvoicePaymentsView(invoice: proposal)
        }
        .sheet(isPresented: $showingEditView, onDismiss: { generatePDF() }) {
            ProposalEditView(proposal: proposal,
                             termsDays: DocumentEdits.termsDays(for: proposal, profiles: allProfiles),
                             client: proposalClient)
        }
        // An invoice that's out is a record: changed by a revision, or voided
        // (InvoiceRecords). Never edited under its number, never deleted.
        // A revision is made for a client on file: with theirs deleted (kept
        // records), Revise isn't offered and only Void is, saying why.
        .confirmationDialog(proposalClient == nil ? "Void \(proposal.invoiceNumber)"
                                                  : "Revise or Void \(proposal.invoiceNumber)",
                            isPresented: $showingReviseDialog, titleVisibility: .visible) {
            if proposalClient != nil { Button("Create Revision") { createRevision() } }
            Button("Void Invoice", role: .destructive) {
                InvoiceRecords.void(proposal, note: "Voided", in: modelContext)
                generatePDF()
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text(proposalClient == nil
                 ? "Its client was deleted, so it can't be revised. Void takes it back with no replacement: it stays on record and owes nothing, and if nothing was paid on it, its work can be billed again."
                 : "A revision is a new invoice that replaces this one: what was paid moves to it, and this one is kept as void. Void takes it back with no replacement: it stays on record and owes nothing, and if nothing was paid on it, its work can be billed again.")
        }
    }

    // MARK: - Action Bar

    /// One main action per status, in copper (`.plowRAction`), full width
    /// under the others: Convert to Invoice on a proposal (View Contract once it's one),
    /// Mark Sent a draft, Payments on one that's out. Paid and void have
    /// nothing left to do, so every button there is secondary, and a paid
    /// invoice's Revise takes the full-width row. Three buttons in one row
    /// wrapped their labels mid-word ("Conver/t").
    ///
    /// Above them, the latest send ("Emailed Nov 30"), which lists them all.
    /// The row above the main action holds at most three: when the labels
    /// don't fit across (large text), the same buttons show as icons only.
    private var actionBar: some View {
        VStack(spacing: PlowRLayout.space2) {
            sendHistoryLine
            lastRemindedLine
            ViewThatFits(in: .horizontal) {
                secondaryRow(labelled: true)
                secondaryRow(labelled: false)
            }
            mainAction
        }
        .padding(.horizontal, PlowRLayout.space4)
        .padding(.vertical, PlowRLayout.space3)
    }

    private func secondaryRow(labelled: Bool) -> some View {
        HStack(spacing: PlowRLayout.space2) {
            secondaryActions
        }
        .labelStyle(BarLabelStyle(labelled: labelled))
        .lineLimit(1)
    }

    /// The latest send, tappable for the list when sends are kept; an
    /// invoice sent before they were (or marked sent by hand) says "Sent
    /// <date>".
    @ViewBuilder
    private var sendHistoryLine: some View {
        if let line = DocumentSends.latestLine(for: proposal) {
            if DocumentSends.history(of: proposal).isEmpty {
                Label(line, systemImage: "clock")
                    .font(.footnote)
                    .foregroundStyle(PlowRColor.inkSecondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
            } else {
                Button { showingSends = true } label: {
                    HStack(spacing: PlowRLayout.space1) {
                        Label(line, systemImage: "clock")
                        Image(systemName: "chevron.right")
                            .font(.caption2.weight(.semibold))
                            .accessibilityHidden(true)
                    }
                    .font(.footnote)
                    .foregroundStyle(PlowRColor.inkSecondary)
                    .frame(maxWidth: .infinity, minHeight: PlowRLayout.minTapTarget, alignment: .leading)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityHint("Lists every time it was sent")
            }
        }
    }

    /// When the client was last reminded, while there's still something to
    /// remind them of. It's the client's, not this invoice's, and says so.
    @ViewBuilder
    private var lastRemindedLine: some View {
        if status == .sent || status == .overdue,
           let date = InvoiceReminders.lastReminded(clientTexts)[proposal.clientID] {
            Label("Client last reminded \(InvoiceReminders.day(date)) (any invoice)", systemImage: "bell")
                .font(.footnote)
                .foregroundStyle(PlowRColor.inkSecondary)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    @ViewBuilder
    private var mainAction: some View {
        switch status {
        case .proposal:
            // Agreed for a period, not a one-off: a contract. Once it is,
            // the proposal is spoken for: no second contract, no invoice.
            if let made = Contracts.madeFrom(proposal, among: allContracts) {
                NavigationLink { ContractDetailView(contract: made) } label: {
                    Label("View Contract", systemImage: PlowRSymbol.contract.name)
                }
                .buttonStyle(.plowRAction)
            } else {
                Button { $gate.unless(ProGate.edit(access)) { convertToInvoice() } } label: {
                    Label("Convert to Invoice", systemImage: "doc.badge.arrow.up")
                }
                .buttonStyle(.plowRAction)
            }

        case .draft:
            Button {
                // Sending an invoice still owed is how they get paid: open
                // read only, as sharing it is.
                $gate.unless(ProGate.shareDocument(access, proposal)) { markSent() }
            } label: {
                Label("Mark Sent", systemImage: "paperplane.fill")
            }
            .buttonStyle(.plowRAction)

        case .sent, .overdue:
            // All that's owed, or part of it (Payments).
            Button { showingPayments = true } label: {
                Label("Payments", systemImage: PlowRSymbol.payment.name)
            }
            .buttonStyle(.plowRAction)

        case .paid:
            Button { $gate.unless(ProGate.edit(access)) { showingReviseDialog = true } } label: {
                Label(proposalClient == nil ? "Void" : "Revise",
                      systemImage: proposalClient == nil ? "xmark.circle" : "doc.badge.plus")
            }
            .buttonStyle(.plowRSecondary)

        case .void:
            EmptyView()
        }
    }

    /// A secondary action that may be folded into More.
    private struct BarAction: Identifiable {
        let title: String
        let systemImage: String
        let action: () -> Void
        var id: String { title }
    }

    /// The actions beside Email and Text on a document that can still go
    /// out: one is a button of its own, two or more go in More.
    private var otherActions: [BarAction] {
        switch status {
        case .proposal:
            var actions = [BarAction(title: "Edit", systemImage: "pencil") { showingEditView = true }]
            if Contracts.madeFrom(proposal, among: allContracts) == nil, let client = proposalClient {
                actions.append(BarAction(title: "Contract", systemImage: PlowRSymbol.contract.name) {
                    $gate.unless(ProGate.edit(access)) {
                        contractDraft = Contracts.draft(from: proposal, client: client, catalog: allServiceItems)
                    }
                })
            }
            return actions
        case .draft:
            return [BarAction(title: "Edit", systemImage: "pencil") { showingEditView = true }]
        case .sent, .overdue:
            var actions = [BarAction(title: proposalClient == nil ? "Void" : "Revise",
                                     systemImage: proposalClient == nil ? "xmark.circle" : "doc.badge.plus") {
                $gate.unless(ProGate.edit(access)) { showingReviseDialog = true }
            }]
            if let client = proposalClient {
                for channel in InvoiceReminders.channels(for: client) {
                    actions.append(BarAction(title: channel.actionTitle, systemImage: channel.symbol.name) {
                        reminder = InvoiceReminders.draft(channel, to: client, about: [proposal],
                                                          profiles: allProfiles, methods: allPaymentMethods)
                        PlowRTips.reminderOpened()
                    })
                }
            }
            return actions
        case .paid, .void:
            return []
        }
    }

    private func barButton(_ action: BarAction) -> some View {
        Button(action: action.action) {
            Label(action.title, systemImage: action.systemImage)
        }
        .buttonStyle(.plowRSecondary)
    }

    @ViewBuilder
    private var secondaryActions: some View {
        switch status {
        case .proposal, .draft, .sent, .overdue:
            // Email and Text on anything that can still go to the client;
            // with two other actions or more, those go in More.
            let others = otherActions
            if others.count == 1, let only = others.first {
                barButton(only)
            }
            Button { startSend(.email) } label: {
                Label("Email", systemImage: PlowRSymbol.email.name)
            }
            .buttonStyle(.plowRSecondary)
            .accessibilityLabel(proposal.isInvoice ? "Email Invoice" : "Email Quote")
            Button { startSend(.text) } label: {
                Label("Text", systemImage: PlowRSymbol.text.name)
            }
            .buttonStyle(.plowRSecondary)
            .accessibilityLabel(proposal.isInvoice ? "Text Invoice" : "Text Quote")
            if others.count > 1 {
                Menu {
                    ForEach(others) { action in
                        Button(action: action.action) {
                            Label(action.title, systemImage: action.systemImage)
                        }
                    }
                } label: {
                    Label("More", systemImage: "ellipsis.circle")
                }
                .menuStyle(.button)
                .buttonStyle(.plowRSecondary)
                .accessibilityLabel("More Actions")
            }

        case .paid:
            // A revision of a paid invoice not yet sent: paid until its
            // lines change, and still edited in place.
            if InvoiceRecords.canEditInPlace(proposal) {
                Button { showingEditView = true } label: {
                    Label("Edit", systemImage: "pencil")
                }
                .buttonStyle(.plowRSecondary)
            }
            Button { showingPayments = true } label: {
                Label("Payments", systemImage: PlowRSymbol.payment.name)
            }
            .buttonStyle(.plowRSecondary)

        case .void:
            // Kept on record: its payments (if any) can still be seen.
            Button { showingPayments = true } label: {
                Label("Payments", systemImage: PlowRSymbol.payment.name)
            }
            .buttonStyle(.plowRSecondary)
        }
    }

    // MARK: - PDF

    private func generatePDF() {
        Task { @MainActor in
            await Task.yield()
            writePDF()
        }
    }

    /// Makes the PDF now and writes the copy the share sheet sends.
    private func writePDF() {
        let data = PDFGenerator.generate(
            proposal: proposal,
            profile: profile,
            paymentMethods: activePaymentMethods,
            forceIsInvoice: proposal.isInvoice,
            madeWithPlowR: access.showsMadeWithPlowR
        )
        pdfData = data
        let url = DocumentFile.url(for: proposal)
        switch ShareFile.write(data, to: url) {
        case .success(let url): shareURL = url
        case .failure(let failure):
            // Not the copy written before (a draft before Mark Sent).
            shareURL = nil
            shareFailure = failure
        }
    }

    // MARK: - Sending

    /// Share, Email or Text: through the Pro gate as sharing always was,
    /// then the date and credit preparation (DocumentSends.prepare), then
    /// the PDF written fresh and the sheet or composer opened (`deliver`).
    private func startSend(_ route: SendRoute) {
        $gate.unless(ProGate.shareDocument(access, proposal)) {
            pendingSend = route
            // Credit the client has is offered first, never applied unasked.
            if let offer = DocumentSends.prepare(proposal, in: modelContext) {
                creditOffer = offer
            } else {
                deliver(route)
            }
        }
    }

    /// The PDF written after the preparation, then shared, emailed or
    /// texted. Mail or Messages that can't send here (no mail account, no
    /// Messages, no attachments) give the share sheet with the PDF and the
    /// message, which records the send as sharing does.
    private func deliver(_ route: SendRoute) {
        writePDF()
        guard let url = shareURL, let data = pdfData else { return }
        switch route {
        case .share:
            showingShare = true
        case .email, .text:
            let message = DocumentMessage.make(for: proposal, companyName: profile?.companyName ?? "",
                                               payLink: PayLink.url(in: activePaymentMethods))
            let isEmail = route == .email
            let canSend = isEmail ? MailComposer.canSend : MessageComposer.canSendDocument
            let recipient = isEmail ? (proposalClient?.email ?? "")
                                    : DocumentSends.phone(onFile: proposalClient?.phone, copy: proposal.clientPhone)
            composing = Composing(kind: canSend ? (isEmail ? .mail : .messages) : .shareSheet,
                                  channel: isEmail ? .email : .text, url: url, data: data, message: message,
                                  recipient: recipient.trimmingCharacters(in: .whitespacesAndNewlines))
        }
    }

    @ViewBuilder
    private func composer(_ compose: Composing) -> some View {
        let recipients = compose.recipient.isEmpty ? [] : [compose.recipient]
        let attachment = ComposerAttachment(data: compose.data, fileName: compose.url.lastPathComponent)
        switch compose.kind {
        case .mail:
            MailComposer(to: recipients, subject: compose.message.subject, body: compose.message.body,
                         attachment: attachment) { result in finished(result, compose) }
                .ignoresSafeArea()
        case .messages:
            MessageComposer(recipients: recipients, body: compose.message.body,
                            attachment: attachment) { outcome in finished(ComposerResult(outcome), compose) }
                .ignoresSafeArea()
        case .shareSheet:
            // Standing in for Mail or Messages: a send to the client is kept
            // even on an invoice credit paid meanwhile (DocumentSent.sentToClient).
            // The plan was checked when Email or Text was tapped; not again here.
            DocumentShareView(url: compose.url, status: proposal.invoiceStatus, clientName: proposal.clientName,
                              message: compose.message) { toClient, activity in
                guard toClient else { return }
                DocumentSent.sentToClient(proposal, via: DocumentSends.channel(for: activity), recipient: "",
                                          in: modelContext)
                try? modelContext.save()
                undoCenter.endCreditUndo()
                generatePDF()
            }
            .presentationDetents([.medium, .large])
        }
    }

    /// Mail or Messages closed: only a sent one is recorded.
    private func finished(_ result: ComposerResult, _ compose: Composing) {
        composing = nil
        if DocumentSends.composerFinished(result, document: proposal, via: compose.channel,
                                          recipient: compose.recipient, body: compose.message.body,
                                          in: modelContext) {
            undoCenter.endCreditUndo()
            Haptics.success()
            generatePDF()
        } else if result == .failed {
            sendFailed = true
        }
    }

    // MARK: - Actions

    private func convertToInvoice() {
        guard InvoiceRecords.convertToInvoice(proposal, in: modelContext) else { return }
        generatePDF()
    }

    private func markSent() {
        DocumentSent.markSent(proposal, in: modelContext)
        Haptics.success()
        generatePDF()
    }

    private func createRevision() {
        guard let client = proposalClient else { return }
        ServiceLog.revise(proposal, client: client, in: modelContext)
        generatePDF()
    }
}

/// The action bar's labels: title and icon, or the icon alone when the
/// titles don't fit across (large text). The title stays the
/// accessibility label either way.
private struct BarLabelStyle: LabelStyle {
    let labelled: Bool

    func makeBody(configuration: Configuration) -> some View {
        if labelled {
            Label(configuration)
        } else {
            Label(configuration).labelStyle(.iconOnly)
        }
    }
}
