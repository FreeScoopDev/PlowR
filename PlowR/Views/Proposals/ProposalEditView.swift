import SwiftUI
import SwiftData

struct ProposalEditView: View {
    @Bindable var proposal: Proposal
    @Environment(\.dismiss) private var dismiss
    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.modelContext) private var modelContext

    /// The discount, tax and due date typed here. Only the ones changed are saved.
    @State private var edits: DocumentEdits

    /// `termsDays`: the business's terms (`DocumentEdits.termsDays`), from
    /// the presenting screen's profiles: this init runs on every redraw of
    /// that screen, so it reads nothing from the database.
    /// `client`: the document's, nil when deleted: their Default Discount
    /// can follow the lines (DocumentEdits.followedPercent).
    init(proposal: Proposal, termsDays: Int, client: Client?) {
        self.proposal = proposal
        _edits = State(initialValue: DocumentEdits(editing: proposal, termsDays: termsDays, client: client))
    }

    // Done, Mark Sent and a swipe down all save, so the total shown is the
    // total the document will have.
    private func applyEdits() { edits.apply(to: proposal, in: modelContext) }

    // MARK: - Body

    // PlowR Pro: read only, this editor shows why instead (EditsNeedPro).
    var body: some View { editor.editsNeedPro() }

    @ViewBuilder private var editor: some View {
        NavigationStack {
            Form {
                clientSection
                lineItemsSection
                invoiceDetailsSection
                if proposal.invoiceStatus == .draft {
                    markSentSection
                }
            }
            .plowRGrouped()
            .navigationTitle(proposal.invoiceNumber)
            .navigationBarTitleDisplayMode(.inline)
            // A swipe down must keep the line amounts, discount, tax and due
            // date changed here too, not just Done.
            .onDisappear { applyEdits() }
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") {
                        applyEdits()
                        dismiss()
                    }
                    .disabled(!edits.unreadableFields.isEmpty)
                }
            }
        }
    }

    // MARK: - Sections

    private var clientSection: some View {
        Section(title: "Client") {
            LabeledContent("Name", value: proposal.clientName)
            if !proposal.clientAddress.isEmpty {
                LabeledContent("Address", value: proposal.clientAddress)
            }
        }
        .listRowBackground(PlowRColor.surface)
    }

    private var lineItemsSection: some View {
        Section {
            ForEach(proposal.sortedLineItems) { item in
                @Bindable var item = item
                // Large text: the amount under the service name, not beside it.
                let lineLayout = typeSize.isAccessibilitySize
                    ? AnyLayout(VStackLayout(alignment: .leading, spacing: 4))
                    : AnyLayout(HStackLayout())
                lineLayout {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(item.serviceName)
                            .font(.subheadline)
                        if !item.zoneLabel.isEmpty {
                            Text(item.zoneLabel)
                                .font(.caption)
                                .foregroundStyle(PlowRColor.inkSecondary)
                        }
                    }
                    if !typeSize.isAccessibilitySize { Spacer() }
                    HStack(spacing: 2) {
                        Text("$").foregroundStyle(PlowRColor.inkSecondary).font(.subheadline)
                        // Read as the other money fields are (DocumentEdits.lineTexts):
                        // what can't be read is said, and the Total follows while typing.
                        TextField("0.00", text: Binding(get: { edits.lineTexts[item.id.uuidString] ?? "" },
                                                        set: { edits.lineTexts[item.id.uuidString] = $0 }))
                            .keyboardType(.decimalPad)
                            .multilineTextAlignment(typeSize.isAccessibilitySize ? .leading : .trailing)
                            .frame(width: typeSize.isAccessibilitySize ? nil : 72)
                            .font(.subheadline.weight(.semibold))
                    }
                }
            }
            LabeledContent("Total") {
                Text(Money.text(edits.total(of: proposal)))
                    .fontWeight(.bold)
            }
        } header: {
            Text("Line Items")
                .foregroundStyle(PlowRColor.inkSecondary)
        } footer: {
            SectionNote("Tap an amount to edit it.")
        }
        .listRowBackground(PlowRColor.surface)
    }

    private var invoiceDetailsSection: some View {
        Section {
            if proposal.isInvoice, InvoiceRecords.canEditInPlace(proposal) {
                DatePicker("Invoice Date", selection: $edits.invoiceDate, displayedComponents: .date)
            }
            if proposal.isInvoice {
                DatePicker("Due Date", selection: $edits.dueDate, displayedComponents: .date)
            }
            HStack {
                Text("Discount $")
                Spacer()
                TextField("0.00", text: discountField)
                    .keyboardType(.decimalPad)
                    .multilineTextAlignment(.trailing)
                    .frame(width: 80)
            }
            if let percent = edits.followedPercent, edits.followsLines {
                Text("\(Proposal.percentText(percent))% client discount")
                    .font(.caption)
                    .foregroundStyle(PlowRColor.inkSecondary)
            }
            HStack {
                Text("Tax")
                Spacer()
                TextField("0.0", text: $edits.taxRateText)
                    .keyboardType(.decimalPad)
                    .multilineTextAlignment(.trailing)
                    .frame(width: 60)
                Text("%").foregroundStyle(PlowRColor.inkSecondary)
            }
            TextField("Notes", text: $proposal.notes, axis: .vertical)
                .lineLimit(3...)
        } header: {
            Text("Invoice")
                .foregroundStyle(PlowRColor.inkSecondary)
        } footer: {
            if !edits.unreadableFields.isEmpty {
                Text(DocumentDraft.unreadableMessage(edits.unreadableFields, taxUnreadable: edits.taxUnreadable)
                     + " Until then, what was saved stays.")
                    .foregroundStyle(PlowRColor.Status.overdue.text)
            } else if proposal.isInvoice, edits.dueBeforeInvoiceDate() {
                SectionNote("The due date is before the invoice date.")
            }
        }
        .listRowBackground(PlowRColor.surface)
    }

    /// The Discount field: while a client discount follows the lines it
    /// shows what it comes to now; typing in it makes it the user's.
    private var discountField: Binding<String> {
        Binding(get: {
            guard edits.followsLines else { return edits.discountText }
            return String(format: "%.2f", edits.discount(of: proposal))
        }, set: { text in
            if edits.followsLines, text == String(format: "%.2f", edits.discount(of: proposal)) { return }
            edits.discountTyped = true
            edits.discountText = text
        })
    }

    private var markSentSection: some View {
        Section {
            Button {
                // Keep the discount and tax typed on this screen: only Done saved them.
                applyEdits()
                if let context = proposal.modelContext {
                    DocumentSent.markSent(proposal, in: context)
                } else {
                    // Not in a database: the same rule as markSent's.
                    if InvoiceDates.followsSendDay(proposal) { proposal.invoiceDate = Date() }
                    proposal.invoiceSentAt = Date()
                }
                Haptics.success()
                dismiss()
            } label: {
                Label("Mark Sent", systemImage: "paperplane.fill")
                    .foregroundStyle(PlowRColor.Status.owed.text)
            }
            .disabled(!edits.unreadableFields.isEmpty)
        } footer: {
            SectionNote("Records the send date and starts the due date countdown.")
        }
        .listRowBackground(PlowRColor.surface)
    }
}
