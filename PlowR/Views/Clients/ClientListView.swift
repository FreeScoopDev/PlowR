import SwiftUI
import SwiftData
import CoreData
import Combine
import TipKit

struct ClientListView: View {
    @Environment(\.modelContext) private var modelContext
    @Environment(AuthManager.self) private var authManager
    @Environment(\.access) private var access
    @Query private var allClients: [Client]
    @Query private var allProposals: [Proposal]
    @Query private var allRecords: [ServiceRecord]
    @Query private var allVisits: [ScheduledVisit]
    /// A visit a delete is holding back for its Undo doesn't count (UndoCenter).
    @Environment(UndoCenter.self) private var undoCenter
    @Query private var allStops: [RouteStop]
    @State private var showingAddClient = false
    @State private var showingContactScanner = false
    @State private var showingImport = false
    /// One tip at a time on the list, whichever's ready (the Pipeline first
    /// when both are): not `.ordered`, which would hold Import behind a
    /// Pipeline tip that a business with no leads never sees.
    @State private var tips = TipGroup(.firstAvailable) {
        PipelineTip()
        ImportClientsTip()
    }
    @State private var gate: ProGate?
    @State private var clientToDelete: Client?
    @State private var clientToDeactivate: Client?
    /// What deleting or deactivating the client above touches, worked out
    /// when its prompt opens.
    @State private var removalFootprint = ClientRemoval.Footprint()
    @State private var statsClient: Client?
    /// Kept between launches (ClientListPrefs).
    @AppStorage(ClientListPrefs.sortKey) private var sortOption: ClientSortOption = .name
    @AppStorage(ClientListPrefs.filterKey) private var filterOption: ClientFilterOption = .all
    @AppStorage(ClientListPrefs.tagKey) private var storedTag = ""
    /// What's typed in the search field.
    @State private var searchText = ""
    /// The search the list is filtered by: `searchText` once typing has
    /// stopped (ClientListSearch).
    @State private var appliedSearch = ""
    /// Each client's balance and overdue flag, worked out again only when the
    /// documents may have changed (ClientMoneyMemo).
    @State private var moneyMemo = ClientMoneyMemo()
    /// Counts the database's saves and synced changes, for `moneyMemo`.
    @State private var dataVersion = 0

    private var availableTags: [String] {
        let mine = allClients.filter { $0.operatorID == authManager.userID }
        return Array(Set(mine.flatMap { $0.tags })).sorted()
    }

    /// The tag filter in force: none once no client has the kept tag.
    private var activeTagFilter: String? { ClientListPrefs.tag(storedTag, among: availableTags) }

    private var isFiltered: Bool { sortOption != .name || filterOption != .all || activeTagFilter != nil || !searchText.isEmpty }

    /// Client ID to what they owe and whether it's late: one pass over the
    /// documents, not one per row (ClientMoney).
    private var money: [String: ClientMoney.Figures] {
        let key = ClientMoneyMemo.Key(operatorID: authManager.userID, documentCount: allProposals.count,
                                      day: Calendar.current.startOfDay(for: .now), dataVersion: dataVersion)
        return moneyMemo.figures(for: key) {
            ClientMoney.byClient(allProposals, operatorID: authManager.userID)
        }
    }

    private func sortedClients(from base: [Client]) -> [Client] {
        base.sorted { a, b in
            switch sortOption {
            case .name:        return ClientSearch.byName(a, b)
            case .lastService:
                guard let aDate = a.lastServiceDate else { return false }
                guard let bDate = b.lastServiceDate else { return true }
                return aDate > bDate
            case .mostVisits:  return a.totalVisits > b.totalVisits
            }
        }
    }

    private var filteredClients: [Client] {
        let base = allClients.filter { $0.operatorID == authManager.userID }

        let filtered: [Client]
        switch filterOption {
        case .all:       filtered = base
        case .hasVisits: filtered = base.filter { $0.totalVisits > 0 }
        case .noHistory: filtered = base.filter { $0.totalVisits == 0 }
        case .owesMoney:
            let money = money
            filtered = base.filter { ClientMoney.figures(for: $0.id.uuidString, in: money).owed > 0 }
        }

        let tagFiltered = activeTagFilter.map { tag in filtered.filter { $0.tags.contains(tag) } } ?? filtered

        return ClientSearch.filter(tagFiltered, query: appliedSearch)
    }

    var activeClients: [Client] {
        sortedClients(from: filteredClients.filter { $0.isActive })
    }

    var inactiveClients: [Client] {
        sortedClients(from: filteredClients.filter { !$0.isActive })
    }

    var clients: [Client] { activeClients + inactiveClients }

    private var myClients: [Client] {
        allClients.filter { $0.operatorID == authManager.userID }
    }

    private var totalOutstanding: Double {
        Payments.owed(allProposals.filter { $0.operatorID == authManager.userID })
    }

    private var totalCollected: Double {
        Payments.received(allProposals.filter { $0.operatorID == authManager.userID })
    }

    /// Leads and quotes (Pipeline), worked out once per render for the row and its tip.
    private var pipelineEntries: [Pipeline.Entry] {
        Pipeline.entries(allClients, operatorID: authManager.userID,
                         facts: Pipeline.Facts(documents: allProposals, records: allRecords,
                                               visits: allVisits, stops: allStops,
                                               hiding: undoCenter.pendingDeletions))
    }

    /// The Pipeline row, when there are leads or quotes.
    @ViewBuilder
    private func pipelineLink(_ entries: [Pipeline.Entry]) -> some View {
        // Shown while anyone's in it, lost too: the Pipeline is where they're reopened.
        if !entries.isEmpty {
            Section {
                NavigationLink { PipelineView() } label: {
                    let followUps = entries.filter(\.needsFollowUp).count
                    LabeledContent {
                        if followUps > 0 { StatusChip("\(followUps) to follow up", status: .owed) }
                    } label: {
                        Label("Pipeline", systemImage: "person.crop.circle.badge.plus")
                        let leads = entries.filter { $0.stage == .lead }.count
                        let quoted = entries.filter { $0.stage == .quoted }.count
                        Text("\(leads) \(leads == 1 ? "lead" : "leads") · \(quoted) quoted")
                            .foregroundStyle(PlowRColor.inkSecondary)
                    }
                }
            }
            .listRowBackground(PlowRColor.surface)
        }
    }

    /// Nothing to list, and why: the one decision behind the empty screen and
    /// the no-matches row.
    private var listState: FirstRunOffers.ClientListState {
        FirstRunOffers.clientListState(clientCount: myClients.count, shownCount: clients.count, search: appliedSearch)
    }

    /// What to say when clients exist but the search or filter shows none:
    /// a search says it as every searched list does (`NoSearchMatches`).
    @ViewBuilder private var noMatchesMessage: some View {
        switch listState {
        case let .noMatchesForSearch(searched):
            Section { NoSearchMatches(query: searched) }
                .listRowBackground(PlowRColor.surface)
        case .noMatchesForFilter:
            Section { Text("No clients match this filter.") }
                .listRowBackground(PlowRColor.surface)
        case .noClients, .showing:
            EmptyView()
        }
    }

    var body: some View {
        let entries = pipelineEntries
        Group {
            if listState == .noClients {
                ContentUnavailableView {
                    Label(isFiltered ? "No Clients Match" : "No Clients Yet",
                          systemImage: isFiltered ? "line.3.horizontal.decrease.circle" : "person.badge.plus")
                } description: {
                    Text(isFiltered
                        ? "Try adjusting your filter or search."
                        : "Add your first client to get started, or bring in your client list from a spreadsheet.")
                } actions: {
                    if !isFiltered {
                        Button("New Client") { addClient() }
                            .plowRProminent()
                        Button { importClients() } label: {
                            HStack(spacing: PlowRLayout.space2) {
                                Text("Import from Spreadsheet")
                                if FirstRunOffers.showsProMark(access) { ProMark() }
                            }
                        }
                    }
                }
            } else {
                List {
                    if let tip = tips.currentTip {
                        Section {
                            TipView(tip)
                        }
                        .listRowBackground(PlowRColor.surface)
                    }
                    if !myClients.isEmpty {
                        clientSummarySection
                        pipelineLink(entries)
                    }
                    noMatchesMessage
                    ForEach(activeClients) { client in
                        clientRow(client)
                    }
                    .listRowBackground(PlowRColor.surface)
                    if !inactiveClients.isEmpty {
                        Section(title: "Inactive") {
                            ForEach(inactiveClients) { client in
                                clientRow(client)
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
        .navigationTitle("Clients")
        // The Pipeline's tip waits for its row: whether there is one, not
        // whether it's scrolled into view.
        .onChange(of: entries.isEmpty, initial: true) { _, empty in
            PlowRTips.update { PlowRTips.hasPipeline = !empty }
        }
        .onAppear { PlowRTips.update { PlowRTips.hasPipeline = !entries.isEmpty } }   // back from a client
        .onDisappear { PlowRTips.update { PlowRTips.hasPipeline = false } }
        .searchable(text: $searchText, prompt: "Search Clients")
        // Filters once typing stops; cleared, at once (ClientListSearch).
        .task(id: searchText) {
            if let settled = await ClientListSearch.settled(searchText, sleep: { try await Task.sleep(for: $0) }) {
                appliedSearch = settled
            }
        }
        // The money figures are worked out again after the database changes
        // (here or synced), not on every redraw. Queued on the main queue, as
        // the route screen's, so whoever saved never waits for this screen.
        .onReceive(NotificationCenter.default.publisher(for: ModelContext.didSave)
            .merge(with: NotificationCenter.default.publisher(for: .NSPersistentStoreRemoteChange))
            .receive(on: DispatchQueue.main)) { _ in dataVersion &+= 1 }
        // Back from a client's page: anything changed there is counted.
        .onAppear { dataVersion &+= 1 }
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Menu {
                    Button {
                        addClient()
                    } label: {
                        Label("New Client", systemImage: "person.badge.plus")
                    }
                    Button {
                        importClients()
                    } label: {
                        Label("Import from Spreadsheet", systemImage: "square.and.arrow.down.on.square")
                    }
                    if CameraPicker.isAvailable {
                        Button {
                            $gate.unless(ProGate.addClient(access)) { showingContactScanner = true }
                        } label: {
                            Label("Scan with Camera", systemImage: "camera.viewfinder")
                        }
                    }
                } label: {
                    Image(systemName: "plus")
                }
                .accessibilityLabel("Add Clients")
            }
            ToolbarItem(placement: .topBarTrailing) {
                HelpToolbarButton(screen: .clients)
            }
            ToolbarItem(placement: .topBarLeading) {
                Menu {
                    Section("Sort") {
                        ForEach(ClientSortOption.allCases, id: \.self) { option in
                            Button {
                                sortOption = option
                            } label: {
                                if sortOption == option {
                                    Label(option.rawValue, systemImage: "checkmark")
                                } else {
                                    Text(option.rawValue)
                                }
                            }
                        }
                    }
                    Section("Show") {
                        ForEach(ClientFilterOption.allCases, id: \.self) { option in
                            Button {
                                filterOption = option
                            } label: {
                                if filterOption == option {
                                    Label(option.rawValue, systemImage: "checkmark")
                                } else {
                                    Text(option.rawValue)
                                }
                            }
                        }
                    }
                    if !availableTags.isEmpty {
                        Section("Tag") {
                            Button {
                                storedTag = ""
                            } label: {
                                if activeTagFilter == nil {
                                    Label("All Tags", systemImage: "checkmark")
                                } else {
                                    Text("All Tags")
                                }
                            }
                            ForEach(availableTags, id: \.self) { tag in
                                Button {
                                    storedTag = activeTagFilter == tag ? "" : tag
                                } label: {
                                    if activeTagFilter == tag {
                                        Label(tag, systemImage: "checkmark")
                                    } else {
                                        Text(tag)
                                    }
                                }
                            }
                        }
                    }
                } label: {
                    Image(systemName: isFiltered
                          ? "line.3.horizontal.decrease.circle.fill"
                          : "line.3.horizontal.decrease.circle")
                }
                .accessibilityLabel("Filter")
                .accessibilityValue(isFiltered ? "On" : "Off")
            }
        }
        .sheet(isPresented: $showingAddClient) {
            AddClientView()
        }
        .proGateSheet($gate)
        .sheet(isPresented: $showingContactScanner) {
            ContactScannerView()
        }
        .sheet(isPresented: $showingImport) {
            NavigationStack { ImportClientsView(isSheet: true) }
        }
        .sheet(item: $statsClient) { client in
            ClientVisitSummaryView(client: client)
        }
        .confirmationDialog(
            "Delete \(clientToDelete?.name ?? "this client")?",
            isPresented: Binding(
                get: { clientToDelete != nil },
                set: { if !$0 { clientToDelete = nil } }
            ),
            titleVisibility: .visible
        ) {
            if let client = clientToDelete {
                if removalFootprint.hasRecords {
                    Button("Delete, Keep Records") { delete(client, keepingRecords: true) }
                    Button("Delete Everything", role: .destructive) { delete(client, keepingRecords: false) }
                } else {
                    // Nothing was listed to keep; anything that turns up meanwhile stays.
                    Button("Delete", role: .destructive) { delete(client, keepingRecords: true) }
                }
                if client.isActive {
                    Button("Mark Inactive Instead") {
                        ClientRemoval.setActive(false, for: client, in: modelContext)
                        clientToDelete = nil
                    }
                }
            }
            Button("Cancel", role: .cancel) { clientToDelete = nil }
        } message: {
            Text(ClientRemoval.deleteMessage(for: removalFootprint, isActive: clientToDelete?.isActive ?? false))
        }
        .confirmationDialog(
            "Mark \(clientToDeactivate?.name ?? "this client") Inactive?",
            isPresented: Binding(
                get: { clientToDeactivate != nil },
                set: { if !$0 { clientToDeactivate = nil } }
            ),
            titleVisibility: .visible
        ) {
            if let client = clientToDeactivate {
                Button("Mark Inactive", role: .destructive) {
                    ClientRemoval.setActive(false, for: client, in: modelContext)
                    clientToDeactivate = nil
                }
            }
            Button("Cancel", role: .cancel) { clientToDeactivate = nil }
        } message: {
            Text(ClientRemoval.deactivateMessage(for: removalFootprint))
        }
    }

    // MARK: - Summary Section

    private var clientSummarySection: some View {
        Section {
            StatTileRow {
                StatTile(
                    value: "\(myClients.filter { $0.isActive }.count)",
                    label: "Active"
                )
                if totalOutstanding > 0 {
                    StatTile(
                        value: Money.whole(totalOutstanding),
                        label: "Outstanding",
                        status: .owed
                    )
                }
                if totalCollected > 0 {
                    StatTile(
                        value: Money.whole(totalCollected),
                        label: "Collected",
                        status: .done
                    )
                }
            }
            .listRowBackground(Color.clear)
            .listRowInsets(EdgeInsets())
        }
        .listRowBackground(PlowRColor.surface)
    }

    // MARK: - Client Row

    @ViewBuilder
    private func clientRow(_ client: Client) -> some View {
        let figures = ClientMoney.figures(for: client.id.uuidString, in: money)
        NavigationLink {
            EditClientView(client: client)
        } label: {
            ClientRowView(
                client: client,
                outstandingBalance: figures.owed,
                isOverdue: figures.isOverdue,
                onVisitTap: { statsClient = client }
            )
        }
        .contextMenu {
            Button {
                statsClient = client
            } label: {
                Label("View Visit History", systemImage: "chart.bar.fill")
            }
            Button {
                toggleActive(client)
            } label: {
                Label(client.isActive ? "Mark Inactive" : "Mark Active",
                      systemImage: client.isActive ? "archivebox" : "person.crop.circle.badge.checkmark")
            }
            Divider()
            Button(role: .destructive) {
                askToDelete(client)
            } label: {
                Label("Delete Client", systemImage: "trash")
            }
        }
        .swipeActions(edge: .trailing) {
            Button(role: .destructive) {
                askToDelete(client)
            } label: {
                Label("Delete", systemImage: "trash")
            }
        }
        .swipeActions(edge: .leading) {
            Button {
                toggleActive(client)
            } label: {
                Label(client.isActive ? "Inactive" : "Active",
                      systemImage: client.isActive ? "archivebox" : "person.crop.circle")
            }
            .tint(client.isActive ? .secondary : .blue)
        }
    }
}

// MARK: - Deleting and deactivating

extension ClientListView {
    private func addClient() {
        $gate.unless(ProGate.addClient(access)) { showingAddClient = true }
    }

    /// Import from Spreadsheet is a Pro tool.
    private func importClients() {
        $gate.unless(ProGate.proFeature("Import from Spreadsheet", access)) { showingImport = true }
    }

    private func askToDelete(_ client: Client) {
        removalFootprint = ClientRemoval.footprint(of: client, in: modelContext)
        clientToDelete = client
    }

    private func delete(_ client: Client, keepingRecords: Bool) {
        ClientRemoval.delete(client, keepingRecords: keepingRecords, in: modelContext)
        clientToDelete = nil
    }

    /// Mark Inactive takes the client off their routes, so it asks first
    /// when they're on one. Mark Active just does it: it doesn't put them
    /// back on routes.
    private func toggleActive(_ client: Client) {
        guard client.isActive else {
            if let blocked = ProGate.bringBack(client, access) {
                gate = blocked
                return
            }
            ClientRemoval.setActive(true, for: client, in: modelContext)
            return
        }
        removalFootprint = ClientRemoval.footprint(of: client, in: modelContext)
        if removalFootprint.routeNames.isEmpty {
            ClientRemoval.setActive(false, for: client, in: modelContext)
        } else {
            clientToDeactivate = client
        }
    }
}

// MARK: - Client Row

struct ClientRowView: View {
    @Environment(\.dynamicTypeSize) private var typeSize
    let client: Client
    var outstandingBalance: Double = 0
    var isOverdue: Bool = false
    var onVisitTap: (() -> Void)? = nil

    /// Late money red, money owed amber, a comped client plain, otherwise
    /// the brand (`PlowRColor.Status`).
    private var accentStatus: PlowRColor.Status? {
        if isOverdue { return .overdue }
        if outstandingBalance > 0 { return .owed }
        if client.isComped { return .neutral }
        return nil
    }

    var body: some View {
        // Large text: the name, then its details, then the badges and the
        // address under them (`AdaptiveRow`).
        let large = typeSize.isAccessibilitySize
        AdaptiveRow {
            AccentBar(status: accentStatus)
        } main: {
            VStack(alignment: .leading, spacing: 3) {
                Text(client.name)
                    .font(.subheadline.weight(.semibold))
                    .lineLimit(large ? nil : 1)
                    // The list measures the row at a width where the name wraps
                    // to two lines but lays it out where it fits on one, leaving
                    // a blank line and a clipped name: take the height it needs.
                    .fixedSize(horizontal: false, vertical: large)
                if client.anyAddressNeedsFix {
                    AddressNotFoundLabel()
                        .font(.caption2)
                }
                if !client.phone.isEmpty {
                    Text(client.phone)
                        .font(.caption)
                        .foregroundStyle(PlowRColor.inkSecondary)
                        .wholeValue()
                }
                if client.totalVisits > 0 {
                    Button {
                        onVisitTap?()
                    } label: {
                        // Large text: the last visit's date, then the count
                        // under it.
                        AdaptiveDetails {
                            HStack(spacing: 4) {
                                Image(systemName: "checkmark.circle.fill")
                                    .font(.caption2)
                                    .foregroundStyle(PlowRColor.Status.done.text)
                                if let last = client.lastServiceDate {
                                    Text(last, format: .dateTime.month(.abbreviated).day())
                                        .font(.caption2)
                                        .foregroundStyle(PlowRColor.inkSecondary)
                                }
                            }
                            HStack(spacing: 4) {
                                Text("\(typeSize.detailSeparator)\(client.totalVisits) visit\(client.totalVisits == 1 ? "" : "s")")
                                    .font(.caption2)
                                    .foregroundStyle(PlowRColor.inkSecondary)
                                Image(systemName: "chevron.right")
                                    .font(.system(size: 8, weight: .semibold))
                                    .foregroundStyle(.tertiary)
                            }
                        }
                    }
                    .buttonStyle(.plain)
                }
            }
        } trailing: {
            VStack(alignment: typeSize.trailingColumnAlignment, spacing: 4) {
                badgeRow
                if !client.address.isEmpty {
                    Text(client.address)
                        .font(.caption2)
                        .foregroundStyle(PlowRColor.inkSecondary)
                        .lineLimit(large ? nil : 1)
                        .multilineTextAlignment(large ? .leading : .trailing)
                }
            }
        }
        .padding(.vertical, 4)
    }

    @ViewBuilder
    private var badgeRow: some View {
        AdaptiveDetails {
            if client.isComped {
                badge("COMP", status: .neutral)
            }
            if !client.preferredPayment.isEmpty {
                badge(client.preferredPayment.capitalized, status: .neutral)
            }
            if client.skipNotificationPrompt {
                Image(systemName: "bell.slash.fill")
                    .font(.caption2)
                    .foregroundStyle(PlowRColor.inkSecondary)
            }
            if isOverdue {
                badge("Overdue", status: .overdue)
            } else if outstandingBalance > 0 {
                badge("\(Money.whole(outstandingBalance)) due", status: .owed)
            }
        }
    }

    private func badge(_ label: String, status: PlowRColor.Status) -> some View {
        StatusChip(label, status: status)
    }
}

#Preview {
    ClientListView()
        .environment(AuthManager())
        .environment(UndoCenter.shared)
        .modelContainer(for: Client.self, inMemory: true)
}
