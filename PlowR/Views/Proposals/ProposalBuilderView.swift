import SwiftUI
import SwiftData

struct ProposalBuilderView: View {
    let client: Client
    var isInvoiceMode: Bool = false
    var linkedVisitID: String = ""        // set when opened from a ScheduledVisit
    var afterHoursMultiplier: Double = 1.0
    /// The client page's Tax Exempt switch, saved or not: started from that
    /// page right after turning it on, the saved client still says no.
    var taxExempt: Bool?
    /// The client page's Default Discount and Comped switch, saved or not,
    /// as with `taxExempt`.
    var discountPercent: Double?
    var comped: Bool?
    @Environment(\.modelContext) private var modelContext
    @Environment(\.access) private var access
    @Environment(\.dismiss) private var dismiss
    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(AuthManager.self) private var authManager
    @Query private var allServices: [ServiceItem]
    @Query private var allProfiles: [BusinessProfile]
    @Query private var allPaymentMethods: [PaymentMethod]

    // Per-service, per-zone selection: key = "serviceID|zoneIndex"
    @State private var selections: Set<String> = []
    @State private var amounts:    [String: String] = [:]
    @State private var lineNotes:  [String: String] = [:]
    @State private var notes = ""
    @State private var discountAmount = ""
    @State private var taxRateString = ""
    @State private var disclaimer = ""
    @State private var customItems: [CustomLineItem] = []
    @State private var validUntilEnabled = false
    @State private var validUntil = Date().addingTimeInterval(14 * 86400)
    @State private var invoiceDueDate = InvoiceTerms.dueDate(from: Date())
    /// The document being previewed, not saved yet, and its PDF. The sheet
    /// is handed it (`.sheet(item:)`): with the PDF in a state only the
    /// sheet read, the first preview opened without it, blank.
    @State private var preview: Preview?
    /// The document the preview shared to the client before it was saved,
    /// and the number on it: saved as shared (a draft invoice, as sent) if
    /// it's still that document with that number
    /// (DocumentSent.wasSharedBeforeSave).
    @State private var sharedProposalID: UUID?
    @State private var sharedNumber = ""
    /// How and when the preview shared it (kept as its first send).
    @State private var sharedVia: DocumentSendChannel = .share
    @State private var sharedAt: Date?
    @State private var grouped = false
    /// The business's tax rate and disclaimer filled in, once: a row's own
    /// onAppear waits for it to scroll into view, and runs again after it
    /// was cleared on purpose.
    @State private var seeded = false
    /// What the form held once filled in: Cancel asks only if it differs.
    @State private var openedFields: ProposalFields?

    private struct Preview: Identifiable {
        let proposal: Proposal
        let pdf: Data
        var id: UUID { proposal.id }
    }

    private struct CustomLineItem: Identifiable {
        let id = UUID()
        var name: String = ""
        var amount: String = ""
        var notes: String = ""
    }

    // MARK: - Computed Properties

    private var myServices: [ServiceItem] {
        var seen = Set<String>()
        return allServices
            .filter { $0.operatorID == authManager.userID && $0.isActive }
            .sorted { ServiceLog.catalogOrder($0, $1) }
            .filter { seen.insert($0.id.uuidString).inserted }
    }

    private var zones: [PropertyZone] { client.sortedZones }
    private var hasZones: Bool { !zones.isEmpty }

    private var profile: BusinessProfile? {
        BusinessProfiles.current(allProfiles, operatorID: authManager.userID)
    }

    private var activePaymentMethods: [PaymentMethod] {
        allPaymentMethods
            .filter { $0.operatorID == authManager.userID && $0.isActive }
            .sorted { $0.sortOrder < $1.sortOrder }
    }

    private var fields: ProposalFields {
        ProposalFields(selections: selections, amounts: amounts, lineNotes: lineNotes,
                       customLines: customItems.map { .init(name: $0.name, amount: $0.amount, notes: $0.notes) },
                       notes: notes, discount: discountAmount, taxRate: taxRateString, disclaimer: disclaimer,
                       validUntilEnabled: validUntilEnabled, validUntil: validUntil,
                       invoiceDueDate: invoiceDueDate, grouped: grouped)
    }

    private var hasChanges: Bool { openedFields.map { $0 != fields } ?? false }

    private var hasContent: Bool {
        !selections.isEmpty || customItems.contains { !$0.name.isEmpty }
    }

    // MARK: - Body

    // PlowR Pro: read only, this editor shows why instead (EditsNeedPro).
    var body: some View { editor.editsNeedPro() }

    @ViewBuilder private var editor: some View {
        NavigationStack {
            Form {
                if case let fields = draft.unreadableFields, !fields.isEmpty {
                    Section {
                        Label(DocumentDraft.unreadableMessage(fields, taxUnreadable: draft.taxUnreadable),
                              systemImage: "exclamationmark.triangle.fill")
                            .foregroundStyle(PlowRColor.Status.overdue.text)
                    }
                    .listRowBackground(PlowRColor.surface)
                }
                clientSection
                servicesSection
                customItemsSection
                optionsSection
            }
            .plowRGrouped()
            .onAppear {
                guard !seeded else { return }
                seeded = true
                taxRateString = DocumentDraft.startingTaxText(
                    rate: profile?.defaultTaxRate,
                    taxExempt: DocumentDraft.isTaxExempt(onScreen: taxExempt, saved: client.taxExempt))
                disclaimer = profile?.defaultDisclaimer ?? ""
                invoiceDueDate = InvoiceTerms.dueDate(from: Date(), profile: profile)
                openedFields = fields
            }
            .navigationTitle(isInvoiceMode ? "New Invoice" : "New Quote")
            .navigationBarTitleDisplayMode(.inline)
            .asksBeforeDiscarding(hasChanges: hasChanges) { dismiss() }
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Menu {
                        Button { buildAndPreview() } label: {
                            Label("Preview PDF", systemImage: "doc.richtext")
                        }
                        Button { buildAndSaveDraft() } label: {
                            Label("Save Draft", systemImage: "tray.and.arrow.down")
                        }
                    } label: {
                        Text(isInvoiceMode ? "Save Invoice" : "Save")
                            .fontWeight(.semibold)
                    }
                    .disabled(!hasContent || !draft.unreadableFields.isEmpty)
                }
            }
            .sheet(item: $preview) { preview in
                let proposal = preview.proposal
                ProposalPreviewView(pdfData: preview.pdf, client: client, isInvoice: isInvoiceMode,
                                    documentNumber: proposal.invoiceNumber,
                                    documentID: proposal.id,
                                    onShared: { channel in
                                        sharedProposalID = proposal.id
                                        sharedNumber = proposal.invoiceNumber
                                        sharedVia = channel
                                        sharedAt = .now
                                    }) {
                    saveProposal(proposal)
                    dismiss()
                }
            }
        }
    }

    // MARK: - Sections

    private var clientSection: some View {
        Section(title: "Client") {
            LabeledContent("Name", value: client.name)
            LabeledContent("Address", value: client.address)
            if zones.isEmpty {
                HStack {
                    Image(systemName: "exclamationmark.triangle")
                        .foregroundStyle(PlowRColor.Status.owed.text)
                    Text("No measured area: services priced by the square foot need a price entered.")
                        .font(.caption)
                        .foregroundStyle(PlowRColor.inkSecondary)
                }
            }
            if afterHoursMultiplier > 1.0 {
                HStack(spacing: 8) {
                    Image(systemName: "moon.fill").foregroundStyle(PlowRColor.inkSecondary)
                    Text("After hours — \(Money.multiplier(afterHoursMultiplier)) multiplier applied to service prices.")
                        .font(.caption)
                        .foregroundStyle(PlowRColor.inkSecondary)
                }
            }
        }
        .listRowBackground(PlowRColor.surface)
    }

    private var servicesSection: some View {
        Section {
            if myServices.isEmpty {
                StandardServicesOffer(operatorID: authManager.userID)
            }
            ForEach(myServices) { service in
                if hasZones && service.unitType == "perSqFt" {
                    DisclosureGroup {
                        ForEach(Array(zones.enumerated()), id: \.element.id) { index, zone in
                            let key = selectionKey(service: service, zoneIndex: index)
                            let defaultAmt = draft.defaultAmount(serviceID: service.id.uuidString, zoneIndex: index) ?? 0
                            VStack(alignment: .leading, spacing: 0) {
                                selectionToggle(key: key, defaultAmount: defaultAmt, title: zone.label) {
                                    Text(Money.text(defaultAmt))
                                        .foregroundStyle(PlowRColor.inkSecondary)
                                }
                                if selections.contains(key) {
                                    itemEditFields(key: key, defaultAmount: defaultAmt)
                                    // A zone drawn but not measured: nothing to price it by.
                                    if zone.areaSquareFeet <= 0, InvoiceLines.price(typed: amounts[key], default: 0) <= 0 {
                                        Text("This zone has no measured area: enter the price.")
                                            .font(.caption)
                                            .foregroundStyle(PlowRColor.Status.owed.text)
                                            .padding(.leading, 8)
                                            .padding(.top, 4)
                                    }
                                }
                            }
                        }
                    } label: {
                        serviceRowLabel(service)
                    }
                } else {
                    let key = selectionKey(service: service, zoneIndex: -1)
                    let defaultAmt = draft.defaultAmount(serviceID: service.id.uuidString, zoneIndex: -1) ?? 0
                    VStack(alignment: .leading, spacing: 0) {
                        selectionToggle(key: key, defaultAmount: defaultAmt, title: service.name) {
                            servicePrice(service)
                        }
                        if selections.contains(key) {
                            itemEditFields(key: key, defaultAmount: defaultAmt)
                            // No measured zones to price it by.
                            if InvoiceLines.needsPrice(unitType: service.unitType, zones: []),
                               InvoiceLines.price(typed: amounts[key], default: 0) <= 0 {
                                Text("Priced by the square foot, and there's no measured area: enter the price.")
                                    .font(.caption)
                                    .foregroundStyle(PlowRColor.Status.owed.text)
                                    .padding(.leading, 8)
                                    .padding(.top, 4)
                            }
                        }
                    }
                }
            }
        } header: {
            Text("Services")
                .foregroundStyle(PlowRColor.inkSecondary)
        } footer: {
            if !selections.isEmpty {
                SectionNote("Estimated total: \(estimatedTotalString)")
            }
        }
        .listRowBackground(PlowRColor.surface)
    }

    @ViewBuilder
    private func itemEditFields(key: String, defaultAmount: Double) -> some View {
        HStack(spacing: 6) {
            Text("$").foregroundStyle(PlowRColor.inkSecondary)
            TextField("Amount", text: Binding(
                get: { amounts[key] ?? String(format: "%.2f", defaultAmount) },
                set: { amounts[key] = $0 }
            ))
            .keyboardType(.decimalPad)
        }
        .font(.subheadline)
        .padding(.leading, 8)
        .padding(.top, 6)

        TextField("Note for this line (optional)", text: Binding(
            get: { lineNotes[key] ?? "" },
            set: { lineNotes[key] = $0 }
        ))
        .font(.caption)
        .foregroundStyle(PlowRColor.inkSecondary)
        .padding(.leading, 8)
        .padding(.top, 4)
        .padding(.bottom, 6)
    }

    private var customItemsSection: some View {
        Section {
            ForEach($customItems) { $item in
                VStack(alignment: .leading, spacing: 6) {
                    // Large text: the description on its own line, the amount
                    // and the remove button under it.
                    let lineLayout = typeSize.isAccessibilitySize
                        ? AnyLayout(VStackLayout(alignment: .leading, spacing: 8))
                        : AnyLayout(HStackLayout(spacing: 8))
                    lineLayout {
                        GrowingTextField("Description", text: $item.name)
                        if !typeSize.isAccessibilitySize { Spacer() }
                        HStack(spacing: 8) {
                            Text("$").foregroundStyle(PlowRColor.inkSecondary)
                            TextField("0.00", text: $item.amount)
                                .keyboardType(.decimalPad)
                                .frame(width: typeSize.isAccessibilitySize ? nil : 70)
                            if typeSize.isAccessibilitySize { Spacer() }
                            Button {
                                customItems.removeAll { $0.id == item.id }
                            } label: {
                                Image(systemName: "minus.circle.fill")
                                    .foregroundStyle(.red)
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel(item.name.isEmpty ? "Remove Line" : "Remove \(item.name)")
                        }
                    }
                    TextField("Note for this line (optional)", text: $item.notes)
                        .font(.caption)
                        .foregroundStyle(PlowRColor.inkSecondary)
                }
            }
            Button {
                customItems.append(CustomLineItem())
            } label: {
                Label("Add Custom Item", systemImage: "plus.circle")
            }
        } header: {
            Text("Custom Line Items")
                .foregroundStyle(PlowRColor.inkSecondary)
        }
        .listRowBackground(PlowRColor.surface)
    }

    private var optionsSection: some View {
        Group {
            Section(title: "Options") {
                Toggle("Group line items by service", isOn: $grouped)
                if isInvoiceMode {
                    DatePicker("Due Date", selection: $invoiceDueDate, displayedComponents: .date)
                } else {
                    Toggle("Include validity date", isOn: $validUntilEnabled)
                    if validUntilEnabled {
                        DatePicker("Valid until", selection: $validUntil, displayedComponents: .date)
                    }
                }
            }
            .listRowBackground(PlowRColor.surface)
            Section {
                HStack {
                    Text("Discount $")
                    TextField(clientDiscountPercent > 0 ? String(format: "%.2f", draft.clientDiscount) : "0.00",
                              text: $discountAmount)
                        .keyboardType(.decimalPad)
                }
                HStack {
                    Text("Tax")
                    TextField("0.0", text: $taxRateString)
                        .keyboardType(.decimalPad)
                    Text("%")
                }
            } header: {
                Text("Discount & Tax")
                    .foregroundStyle(PlowRColor.inkSecondary)
            } footer: {
                if clientDiscountPercent > 0 {
                    SectionNote("\(Proposal.percentText(clientDiscountPercent))% client discount while the field is empty. Type an amount, or 0, to change it.")
                }
            }
            .listRowBackground(PlowRColor.surface)
            Section(title: "Disclaimer") {
                TextEditor(text: $disclaimer)
                    .frame(minHeight: 60)
                    .foregroundStyle(disclaimer.isEmpty ? PlowRColor.inkSecondary : Color.primary)
            }
            .listRowBackground(PlowRColor.surface)
            Section(title: "Notes") {
                TextEditor(text: $notes)
                    .frame(minHeight: 80)
            }
            .listRowBackground(PlowRColor.surface)
        }
    }

    // MARK: - Helpers

    @ViewBuilder
    private func serviceRowLabel(_ service: ServiceItem) -> some View {
        // Large text: the price under the name, not squeezed beside it.
        if typeSize.isAccessibilitySize {
            VStack(alignment: .leading, spacing: 2) {
                Text(service.name)
                servicePrice(service)
            }
        } else {
            HStack {
                Text(service.name)
                Spacer()
                servicePrice(service)
            }
        }
    }

    private func servicePrice(_ service: ServiceItem) -> some View {
        Text(service.unitType == "flat"
             ? Money.text(service.pricePerUnit)
             : Money.rate(service.pricePerUnit) + "/sqft")
            .font(.caption)
            .foregroundStyle(PlowRColor.inkSecondary)
    }

    /// A service (or one of its zones) with its price and the switch that
    /// picks it. Large text: the name on its own line over the price and
    /// the switch, so neither squeezes it.
    @ViewBuilder
    private func selectionToggle<Price: View>(key: String, defaultAmount: Double, title: String,
                                              @ViewBuilder price: () -> Price) -> some View {
        let isOn = Binding(
            get: { selections.contains(key) },
            set: {
                if $0 {
                    selections.insert(key)
                    if amounts[key] == nil {
                        amounts[key] = String(format: "%.2f", defaultAmount)
                    }
                } else { selections.remove(key) }
            }
        )
        if typeSize.isAccessibilitySize {
            VStack(alignment: .leading, spacing: PlowRLayout.space2) {
                // The switch already carries the name for VoiceOver.
                Text(title).accessibilityHidden(true)
                HStack {
                    price().wholeValue()
                    Spacer(minLength: PlowRLayout.space3)
                    Toggle(title, isOn: isOn).labelsHidden()
                }
            }
            // One element, as at default size: the name, the price, the switch.
            .accessibilityElement(children: .combine)
        } else {
            Toggle(isOn: isOn) {
                HStack {
                    Text(title)
                    Spacer()
                    price()
                }
            }
        }
    }

    private func selectionKey(service: ServiceItem, zoneIndex: Int) -> String {
        "\(service.id.uuidString)|\(zoneIndex)"
    }

    private var estimatedTotalString: String {
        Money.text(calculateTotal())
    }

    /// Everything chosen on this screen, priced the one way both the estimate
    /// and the saved document use (see DocumentDraft).
    private var draft: DocumentDraft {
        DocumentDraft(
            services: myServices.map { .init(id: $0.id.uuidString, name: $0.name,
                                             unitType: $0.unitType, pricePerUnit: $0.pricePerUnit) },
            zones: zones.map { .init(label: $0.label, areaSquareFeet: $0.areaSquareFeet) },
            afterHoursMultiplier: afterHoursMultiplier,
            selections: selections,
            amounts: amounts,
            lineNotes: lineNotes,
            customLines: customItems.map { .init(name: $0.name, amount: $0.amount, notes: $0.notes) },
            discount: discountAmount,
            taxRate: taxRateString,
            clientDiscountPercent: clientDiscountPercent
        )
    }

    /// The client's Default Discount, the starting discount (DocumentDraft).
    private var clientDiscountPercent: Double {
        DocumentDraft.clientDiscountPercent(onScreen: discountPercent, onScreenComped: comped,
                                            saved: client.defaultDiscountPercent, savedComped: client.isComped)
    }

    /// The estimate is the total of the document Save would make.
    private func calculateTotal() -> Double { draft.total }

    // MARK: - Build

    /// The document Save makes, before its lines: an invoice gets its
    /// number, its date (InvoiceDates.dateNew) and due date; a proposal its
    /// expiry, if any.
    static func newDocument(operatorID: String, client: Client, isInvoice: Bool, number: () -> String,
                            dueDate: Date, validUntil: Date?, now: Date = .now) -> Proposal {
        let proposal = Proposal(operatorID: operatorID, client: client)
        if isInvoice {
            proposal.invoiceNumber = number()
            InvoiceDates.dateNew(proposal, now: now)
            proposal.invoiceDueDate = dueDate
        } else if let validUntil {
            proposal.validUntil = validUntil
        }
        return proposal
    }

    private func buildProposalObject() -> Proposal {
        let proposal = Self.newDocument(
            operatorID: authManager.userID, client: client, isInvoice: isInvoiceMode,
            number: { InvoiceNumbering.next(operatorID: authManager.userID, in: modelContext) },
            dueDate: invoiceDueDate, validUntil: validUntilEnabled ? validUntil : nil)
        proposal.notes = notes
        proposal.disclaimer = disclaimer

        // Priced by the same draft that gives the estimate, so the two agree.
        draft.apply(to: proposal, grouped: grouped)
        return proposal
    }

    private func buildAndPreview() {
        let proposal = buildProposalObject()
        let pdf = PDFGenerator.generate(
            proposal: proposal,
            zones: zones,
            profile: profile,
            paymentMethods: activePaymentMethods,
            forceIsInvoice: isInvoiceMode,
            madeWithPlowR: access.showsMadeWithPlowR
        )
        preview = Preview(proposal: proposal, pdf: pdf)
    }

    private func buildAndSaveDraft() {
        let proposal = buildProposalObject()
        saveProposal(proposal)
        dismiss()
    }

    private func saveProposal(_ proposal: Proposal) {
        proposal.visitID = linkedVisitID
        DocumentSent.saveBuilt(proposal, sharedID: sharedProposalID, sharedNumber: sharedNumber,
                               sharedVia: sharedVia, sharedAt: sharedAt, in: modelContext)
        // Write proposal ID back to the originating scheduled visit
        if !linkedVisitID.isEmpty, let uuid = UUID(uuidString: linkedVisitID) {
            let descriptor = FetchDescriptor<ScheduledVisit>(predicate: #Predicate { $0.id == uuid })
            if let visit = try? modelContext.fetch(descriptor).first {
                visit.proposalID = proposal.id.uuidString
            }
            // The visit's work, once done, is billed on this invoice.
            if proposal.isInvoice {
                ServiceLog.markVisitInvoiced(visitID: linkedVisitID, invoice: proposal, in: modelContext)
            }
        }
    }
}
