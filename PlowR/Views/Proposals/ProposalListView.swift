import SwiftUI
import SwiftData
import TipKit

struct ProposalListView: View {
    @Environment(\.modelContext) private var modelContext
    @Environment(\.access) private var access
    @State private var gate: ProGate?
    @Environment(AuthManager.self) private var authManager
    @Query private var allClients: [Client]
    @Query(sort: \Proposal.createdAt, order: .reverse) private var allProposals: [Proposal]
    @Query private var allContracts: [Contract]

    @State private var showingClientPicker = false
    @State private var showingBillWork = false
    @State private var pendingIsInvoice = false
    @State private var creationContext: ProposalCreationContext?
    @State private var proposalToDelete: Proposal?
    /// An issued invoice is voided, never deleted (InvoiceRecords).
    @State private var proposalToVoid: Proposal?
    @State private var filterStatus: FilterStatus = .all
    /// A reminder written, open in Messages or Mail.
    @State private var reminder: InvoiceReminders.Draft?
    @State private var searchText = ""
    /// The order chosen in the filter menu, kept between launches.
    @AppStorage(DocumentSort.storageKey) private var sort: DocumentSort = .newest
    /// Mark Paid was chosen: asked first (markPaidConfirmation).
    @State private var invoiceToMarkPaid: Proposal?
    @Query private var allPaymentMethods: [PaymentMethod]
    @Query private var allProfiles: [BusinessProfile]
    /// One money tip at a time, whichever's ready.
    @State private var tips = TipGroup(.firstAvailable) {
        BillWorkTip()
        ReminderTip()
        PaymentMethodsTip()
    }

    enum FilterStatus: String, CaseIterable {
        case all = "All"
        case proposals = "Quotes"
        case invoices = "Invoices"
        case overdue = "Overdue"
        case draft = "Draft"

        /// What the list says with nothing under this filter.
        var emptyState: DocumentsEmptyState {
            switch self {
            case .all:
                DocumentsEmptyState(title: "No Documents Yet",
                                    message: "Quotes and invoices you make show here, each a PDF you can share with the client.",
                                    startsInvoice: false)
            case .proposals:
                DocumentsEmptyState(title: "No Quotes Yet",
                                    message: "Create a quote to send a client your price as a PDF.",
                                    startsInvoice: false)
            case .invoices:
                DocumentsEmptyState(title: "No Invoices Yet",
                                    message: "Invoices still to be paid show here. Create one to bill a client for work done.",
                                    startsInvoice: true)
            case .overdue:
                DocumentsEmptyState(title: "No Overdue Invoices",
                                    message: "Invoices past their due date and still owed show here.",
                                    startsInvoice: nil)
            case .draft:
                DocumentsEmptyState(title: "No Draft Invoices",
                                    message: "Invoices you haven't sent yet show here.",
                                    startsInvoice: true)
            }
        }
    }

    /// Set to show the Overdue filter (a tapped overdue reminder); cleared
    /// once shown.
    @Binding var showOverdue: Bool

    init(initialFilter: FilterStatus = .all, showOverdue: Binding<Bool> = .constant(false)) {
        _filterStatus = State(initialValue: initialFilter)
        _showOverdue = showOverdue
    }

    // MARK: - Computed Properties

    private var base: [Proposal] {
        allProposals.filter { $0.operatorID == authManager.userID }
    }

    private var myProposals: [Proposal] {
        switch filterStatus {
        case .all:       return base.filter { $0.invoicePaidAt == nil }
        case .proposals: return base.filter { !$0.isInvoice }
        case .invoices:  return base.filter { $0.isInvoice && $0.invoicePaidAt == nil && $0.voidedAt == nil }
        case .overdue:   return base.filter { $0.invoiceStatus == .overdue }
        case .draft:     return base.filter { $0.isInvoice && $0.invoiceStatus == .draft }
        }
    }

    private var archivedProposals: [Proposal] {
        guard filterStatus == .all else { return [] }
        return base.filter { $0.invoicePaidAt != nil }.sorted { ($0.invoicePaidAt ?? .distantPast) > ($1.invoicePaidAt ?? .distantPast) }
    }

    /// Whether anything is typed in the search: the summary hides then.
    private var isSearching: Bool { !ClientSearch.words(searchText).isEmpty }

    /// The list as shown: searched, then in the chosen order.
    private var shownProposals: [Proposal] {
        DocumentList.sorted(myProposals.filter { DocumentList.matches($0, query: searchText) }, by: sort)
    }

    private var shownArchived: [Proposal] {
        DocumentList.sorted(archivedProposals.filter { DocumentList.matches($0, query: searchText) }, by: sort)
    }

    private var outstandingTotal: Double {
        Payments.owed(base)
    }

    private var documentsState: PlowRTips.DocumentsState {
        PlowRTips.documentsState(invoices: base,
                                 activePaymentMethods: allPaymentMethods.filter {
                                     $0.operatorID == authManager.userID && $0.isActive
                                 }.count,
                                 remindable: Set(myClients.filter { !InvoiceReminders.channels(for: $0).isEmpty }
                                     .map(\.id.uuidString)))
    }

    /// Changes when invoices are made or voided: when unbilled work can change.
    private var billingKey: [Int] {
        [base.count, base.filter { $0.voidedAt != nil }.count]
    }

    private var overdueCount: Int { base.filter { $0.invoiceStatus == .overdue }.count }

    /// Clients Send Reminders lists: its button shows only with one.
    private var overdueClientCount: Int {
        InvoiceReminders.rows(base, clients: myClients, sent: [], operatorID: authManager.userID).count
    }

    private var draftCount: Int { base.filter { $0.isInvoice && $0.invoiceStatus == .draft }.count }

    private var myClients: [Client] {
        allClients.filter { $0.operatorID == authManager.userID }.sorted { ClientSearch.byName($0, $1) }
    }

    // MARK: - Body

    var body: some View {
        let shown = shownProposals
        let archived = shownArchived
        Group {
            if myProposals.isEmpty && archivedProposals.isEmpty {
                // Work done but nothing billed yet: the tip shows here too.
                VStack(spacing: 0) {
                    if let tip = tips.currentTip {
                        TipView(tip)
                            .padding(.horizontal)
                            .padding(.top, PlowRLayout.space3)
                    }
                    emptyState
                }
            } else if shown.isEmpty && archived.isEmpty {
                // Documents exist, but the search finds none.
                NoSearchMatches(query: searchText)
            } else {
                List {
                    if let tip = tips.currentTip {
                        Section {
                            TipView(tip)
                        }
                        .listRowBackground(PlowRColor.surface)
                    }
                    if filterStatus == .all && !isSearching && (outstandingTotal > 0 || overdueCount > 0 || draftCount > 0) {
                        summarySection
                    }
                    if filterStatus == .overdue && !isSearching {
                        let count = overdueClientCount
                        if count > 0 {
                            Section {
                                SendRemindersLink(clientCount: count)
                            }
                            .listRowBackground(PlowRColor.surface)
                        }
                    }
                    ForEach(shown) { proposal in
                        proposalRow(proposal)
                    }
                    .listRowBackground(PlowRColor.surface)
                    if !archived.isEmpty {
                        Section(title: "Archived — Paid") {
                            ForEach(archived) { proposal in
                                proposalRow(proposal)
                            }
                        }
                        .listRowBackground(PlowRColor.surface)
                    }
                }
                .plowRGrouped()
            }
        }
        // The empty state too, so the page doesn't change colour with the
        // first item.
        .background(PlowRColor.ground)
        .navigationTitle(filterStatus == .all ? "Documents" : filterStatus.rawValue)
        .searchable(text: $searchText, prompt: "Search Documents")
        // A tapped overdue reminder: the invoices it's about.
        .onChange(of: showOverdue, initial: true) {
            guard showOverdue else { return }
            searchText = ""
            filterStatus = .overdue
            showOverdue = false
        }
        .proGateSheet($gate)
        .markPaidConfirmation($invoiceToMarkPaid)
        // What the money tips wait on.
        .onChange(of: documentsState, initial: true) { _, state in
            PlowRTips.update {
                PlowRTips.hasOverdue = state.hasOverdue
                PlowRTips.needsPaymentMethod = state.needsPaymentMethod
            }
        }
        // Unbilled work, looked for only while its tip can still show (the
        // look reads every job), again when invoices are made or voided.
        .task(id: billingKey) {
            guard PlowRTips.wantsUnbilledWork else { return }
            let unbilled = !WorkBilling.unbilledWork(in: nil, operatorID: authManager.userID, in: modelContext).isEmpty
            PlowRTips.update { PlowRTips.hasUnbilledWork = unbilled }
        }
        // Back from an invoice or another tab: onChange doesn't fire again.
        .onAppear {
            let state = documentsState
            PlowRTips.update {
                PlowRTips.hasOverdue = state.hasOverdue
                PlowRTips.needsPaymentMethod = state.needsPaymentMethod
            }
        }
        .onDisappear {
            PlowRTips.update {
                PlowRTips.hasOverdue = false
                PlowRTips.needsPaymentMethod = false
                PlowRTips.hasUnbilledWork = false
            }
        }
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Menu {
                    Button {
                        startDocument(isInvoice: false)
                    } label: {
                        Label("New Quote", systemImage: "doc.text")
                    }
                    Button {
                        startDocument(isInvoice: true)
                    } label: {
                        Label("New Invoice", systemImage: "doc.badge.arrow.up")
                    }
                    Divider()
                    Button {
                        showingBillWork = true
                    } label: {
                        Label("Bill Unbilled Work", systemImage: PlowRSymbol.billWork.name)
                    }
                } label: {
                    Image(systemName: "plus")
                }
                .accessibilityLabel("New Document")
            }
            ToolbarItem(placement: .topBarTrailing) {
                HelpToolbarButton(screen: .documents)
            }
            ToolbarItem(placement: .topBarLeading) {
                Menu {
                    Section("Show") {
                        Picker("Filter", selection: $filterStatus) {
                            ForEach(FilterStatus.allCases, id: \.self) { status in
                                Text(status.rawValue).tag(status)
                            }
                        }
                    }
                    Section("Sort") {
                        Picker("Sort", selection: $sort) {
                            ForEach(DocumentSort.allCases, id: \.self) { option in
                                Text(option.rawValue).tag(option)
                            }
                        }
                    }
                } label: {
                    Image(systemName: "line.3.horizontal.decrease.circle")
                        .accessibilityLabel("Filter and Sort")
                }
                .accessibilityValue(filterStatus.rawValue)
            }
        }
        .confirmationDialog(
            InvoiceRecords.deleteQuestion(for: proposalToDelete),
            isPresented: Binding(get: { proposalToDelete != nil }, set: { if !$0 { proposalToDelete = nil } }),
            titleVisibility: .visible
        ) {
            Button("Delete", role: .destructive) {
                if let p = proposalToDelete { ServiceLog.delete(p, in: modelContext); proposalToDelete = nil }
            }
            Button("Cancel", role: .cancel) { proposalToDelete = nil }
        }
        .confirmationDialog(
            "Void \(proposalToVoid?.invoiceNumber ?? "this invoice")?",
            isPresented: Binding(get: { proposalToVoid != nil }, set: { if !$0 { proposalToVoid = nil } }),
            titleVisibility: .visible
        ) {
            Button("Void Invoice", role: .destructive) {
                if let p = proposalToVoid { InvoiceRecords.void(p, note: "Voided", in: modelContext); proposalToVoid = nil }
            }
            Button("Cancel", role: .cancel) { proposalToVoid = nil }
        } message: {
            Text("It was sent or paid toward, so it stays on record: marked void, owing nothing, its number never used again. Its payments stay with it; if there are none, its work can be billed again.")
        }
        .sheet(isPresented: $showingBillWork) {
            BillWorkView()
        }
        .sheet(isPresented: $showingClientPicker) {
            ClientPickerForProposalView(newClientKind: pendingIsInvoice ? .existingCustomer : .newLead) { client in
                // Bake isInvoice into the context at selection time — eliminates stale-capture bug
                creationContext = ProposalCreationContext(client: client, isInvoice: pendingIsInvoice)
            }
        }
        .sheet(item: $creationContext) { ctx in
            ProposalBuilderView(client: ctx.client, isInvoiceMode: ctx.isInvoice)
        }
        .reminderComposer($reminder)
    }

    // MARK: - Empty State

    /// Nothing under this filter: says so for the filter, and starts the
    /// matching document as the toolbar's + does.
    private var emptyState: some View {
        let state = filterStatus.emptyState
        return ContentUnavailableView {
            Label(state.title, systemImage: "doc.text")
        } description: {
            Text(state.message)
        } actions: {
            if let isInvoice = state.startsInvoice {
                Button(isInvoice ? "New Invoice" : "New Quote") {
                    startDocument(isInvoice: isInvoice)
                }
                .plowRProminent()
            }
        }
    }

    // MARK: - Summary Section

    private var summarySection: some View {
        Section {
            StatTileRow {
                if outstandingTotal > 0 {
                    StatTile(
                        value: Money.whole(outstandingTotal),
                        label: "Outstanding",
                        status: .owed
                    )
                }
                if overdueCount > 0 {
                    StatTile(value: "\(overdueCount)", label: "Overdue", status: .overdue)
                }
                if draftCount > 0 {
                    StatTile(value: "\(draftCount)", label: "Drafts")
                }
            }
            .listRowBackground(Color.clear)
            .listRowInsets(EdgeInsets())
        }
        .listRowBackground(PlowRColor.surface)
    }

    // MARK: - Proposal Row

    @ViewBuilder
    private func proposalRow(_ proposal: Proposal) -> some View {
        NavigationLink {
            ProposalDetailView(proposal: proposal)
        } label: {
            ProposalRowView(proposal: proposal)
        }
        .contextMenu {
            proposalContextActions(for: proposal)
            Divider()
            Button {
                $gate.unless(ProGate.edit(access)) { duplicateProposal(proposal) }
            } label: {
                Label("Duplicate", systemImage: "doc.on.doc")
            }
            Divider()
            removeButton(for: proposal)
        }
        .swipeActions(edge: .trailing) {
            removeButton(for: proposal)
        }
    }

    /// Delete for a proposal or a draft never sent; Void for an invoice
    /// that's out.
    @ViewBuilder
    private func removeButton(for proposal: Proposal) -> some View {
        if InvoiceRecords.canDelete(proposal) {
            Button(role: .destructive) {
                proposalToDelete = proposal
            } label: {
                Label("Delete", systemImage: "trash")
            }
        } else if InvoiceRecords.canVoid(proposal) {
            Button(role: .destructive) {
                $gate.unless(ProGate.edit(access)) { proposalToVoid = proposal }
            } label: {
                Label("Void", systemImage: "xmark.circle")
            }
        }
    }

    // MARK: - Context Menu Actions

    @ViewBuilder
    private func proposalContextActions(for proposal: Proposal) -> some View {
        if !proposal.isInvoice {
            // Not for one made into a contract: its payments bill it.
            if InvoiceRecords.canConvert(proposal, among: allContracts) {
                Button {
                    $gate.unless(ProGate.edit(access)) { InvoiceRecords.convertToInvoice(proposal, in: modelContext) }
                } label: {
                    Label("Convert to Invoice", systemImage: "doc.badge.arrow.up")
                }
            }
        } else if proposal.invoiceStatus == .draft {
            Button {
                // As sharing it: an invoice still owed can be sent, read only.
                $gate.unless(ProGate.shareDocument(access, proposal)) {
                    DocumentSent.markSent(proposal, in: modelContext)
                    Haptics.success()
                }
            } label: {
                Label("Mark Sent", systemImage: "paperplane.fill")
            }
        } else if proposal.invoiceStatus == .sent || proposal.invoiceStatus == .overdue {
            Button {
                invoiceToMarkPaid = proposal
            } label: {
                Label("Mark Paid", systemImage: "checkmark.seal.fill")
            }
            if let client = myClients.first(where: { $0.id.uuidString == proposal.clientID }) {
                ForEach(InvoiceReminders.channels(for: client)) { channel in
                    Button {
                        reminder = InvoiceReminders.draft(channel, to: client, about: [proposal],
                                                          profiles: allProfiles, methods: allPaymentMethods)
                        PlowRTips.reminderOpened()
                    } label: {
                        Label(channel.actionTitle, systemImage: channel.symbol.name)
                    }
                }
            }
        }
    }

    // MARK: - Actions

    /// New Proposal or New Invoice: pick the client, then the builder (its
    /// editor shows why when the plan is read only, `.editsNeedPro()`).
    private func startDocument(isInvoice: Bool) {
        pendingIsInvoice = isInvoice
        showingClientPicker = true
    }

    private func duplicateProposal(_ proposal: Proposal) {
        guard let client = myClients.first(where: { $0.id.uuidString == proposal.clientID }) else { return }
        ServiceLog.duplicate(proposal, for: client, in: modelContext)
    }
}

// MARK: - Supporting Types

/// What the Documents list says with nothing under a filter, and which
/// document its button starts (none: nothing to start).
struct DocumentsEmptyState: Equatable {
    let title: String
    let message: String
    /// The button's document: an invoice, a proposal, or no button.
    let startsInvoice: Bool?
}

struct ProposalCreationContext: Identifiable {
    let id = UUID()
    let client: Client
    let isInvoice: Bool
}

/// Select Client, then on to what it was opened for (a new document, Log
/// Work): picking a client, or adding one with New Client, goes straight on.
struct ClientPickerForProposalView: View {
    /// What New Client's form opens on.
    var newClientKind: NewClientDraft.Kind = .newLead
    /// What the empty list says, for what the client is being picked for.
    var emptyMessage = "Add a client to create a quote or invoice."
    let onSelect: (Client) -> Void
    @Environment(AuthManager.self) private var authManager
    @Environment(\.dismiss) private var dismiss
    @Query private var allClients: [Client]
    @Environment(\.access) private var access
    @State private var showingAddClient = false
    /// Saved from New Client: picked once its form has closed.
    @State private var addedClient: Client?
    @State private var gate: ProGate?

    private var myClients: [Client] {
        allClients.filter { $0.operatorID == authManager.userID }.sorted { ClientSearch.byName($0, $1) }
    }

    var body: some View {
        NavigationStack {
            Group {
                if myClients.isEmpty {
                    ContentUnavailableView(
                        "No Clients Yet",
                        systemImage: "person.badge.plus",
                        description: Text(emptyMessage)
                    )
                } else {
                    // Picking one closes this sheet (ClientSearchList).
                    ClientSearchList(clients: myClients) { client in
                        onSelect(client)
                    }
                }
            }
            .background(PlowRColor.ground)
            .navigationTitle("Select Client")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .primaryAction) {
                    Button {
                        $gate.unless(ProGate.addClient(access)) { showingAddClient = true }
                    } label: {
                        Label("New Client", systemImage: "person.badge.plus")
                    }
                }
            }
            .sheet(isPresented: $showingAddClient, onDismiss: pickAddedClient) {
                // From Documents, someone added here is being quoted: a lead
                // until they're won.
                AddClientView(kind: newClientKind) { addedClient = $0 }
            }
            .proGateSheet($gate)
        }
    }

    /// New Client's form closed: a client it saved is the one picked.
    private func pickAddedClient() {
        guard let client = addedClient else { return }
        addedClient = nil
        onSelect(client)
        dismiss()
    }
}
