import SwiftData
import SwiftUI

/// Crew mode: a helper's phone running a business's shared routes, read
/// only. Two tabs, Routes and Settings. Every screen below reads only the
/// helper's own store (`CrewHelperSync.container`), set on the subtree
/// here; the business's container is never handed to them, and a screen
/// that would query is built only when the helper's store is open. No
/// price, plan, or paywall anywhere.
struct CrewModeView: View {
    private let sync = CrewHelperSync.shared

    var body: some View {
        TabView {
            CrewRoutesTab(sync: sync)
                .tabItem { Label("Routes", systemImage: PlowRSymbol.route.name) }
            CrewSettingsTab()
                .tabItem { Label("Settings", systemImage: PlowRSymbol.settings.name) }
        }
    }
}

/// The Routes tab: the routes, or why there are none to show.
struct CrewRoutesTab: View {
    let sync: CrewHelperSync

    private var company: String? { sync.membership?.companyName }

    /// How many routes the copy holds. Reads `copyRevision`, so a change to
    /// the copy redraws.
    private var routeCount: Int {
        _ = sync.copyRevision
        guard let context = sync.container?.mainContext else { return 0 }
        return (try? context.fetchCount(FetchDescriptor<PlowRoute>())) ?? 0
    }

    private var screen: CrewRoutesScreen {
        CrewRoutesScreen.make(status: sync.status, routeCount: routeCount,
                              crewActive: sync.membership?.crewActive ?? true,
                              storeOpen: sync.container != nil, reading: sync.isReading)
    }

    var body: some View {
        let screen = screen
        if let container = sync.container, screen.main == .routes || screen.main == .empty {
            CrewRoutesStack(sync: sync, screen: screen, company: company)
                .modelContainer(container)
                // A store opened afresh (after an account change) starts its screens afresh.
                .id(ObjectIdentifier(container))
        } else {
            NavigationStack {
                CrewRoutesState(sync: sync, screen: screen, company: company)
                    .navigationTitle(CrewCompany.capitalized(company))
            }
        }
    }
}

/// The routes, with the screens they open. A route or stop that leaves the
/// copy while open closes, with an alert naming the route.
private struct CrewRoutesStack: View {
    let sync: CrewHelperSync
    let screen: CrewRoutesScreen
    let company: String?
    @Environment(\.modelContext) private var modelContext
    @State private var path: [CrewDestination] = []
    @State private var goneRoute: String?

    var body: some View {
        NavigationStack(path: $path) {
            CrewRouteList(sync: sync, screen: screen, company: company)
                .navigationTitle(CrewCompany.capitalized(company))
                .navigationDestination(for: CrewDestination.self) { destination in
                    switch destination {
                    case .route(let id, let name): CrewRouteView(routeID: id, routeName: name)
                    case .stop(let id, let routeName): CrewStopView(stopID: id, routeName: routeName)
                    }
                }
        }
        .onChange(of: sync.copyRevision) { closeWhatLeft() }
        .alert(goneRoute.map { CrewModeCopy.gone(route: $0) } ?? "",
               isPresented: Binding(get: { goneRoute != nil }, set: { if !$0 { goneRoute = nil } })) {
            Button("OK", role: .cancel) {}
        }
    }

    private func closeWhatLeft() {
        let context = modelContext
        let after = CrewOpenScreens.afterChange(path, routeExists: { id in
            ((try? context.fetchCount(FetchDescriptor<PlowRoute>(predicate: #Predicate { $0.id == id }))) ?? 0) > 0
        }, stopExists: { id in
            ((try? context.fetchCount(FetchDescriptor<RouteStop>(predicate: #Predicate { $0.id == id }))) ?? 0) > 0
        })
        guard let gone = after.goneRoute else { return }
        path = after.path
        goneRoute = gone
    }
}

/// The list itself: the routes, or that the business shares none yet.
private struct CrewRouteList: View {
    let sync: CrewHelperSync
    let screen: CrewRoutesScreen
    let company: String?
    @Query(sort: \PlowRoute.name) private var routes: [PlowRoute]

    var body: some View {
        List {
            let lines = screen.topLines(company: company)
            if !lines.isEmpty {
                Section {
                    ForEach(lines, id: \.self) { line in
                        Label(line, systemImage: PlowRSymbol.warning.name)
                            .foregroundStyle(PlowRColor.ink)
                    }
                }
                .listRowBackground(PlowRColor.surface)
            }
            if screen.main == .empty {
                Section {
                    ContentUnavailableView {
                        Text(CrewModeCopy.empty(company: company))
                    } description: {
                        Text(CrewModeCopy.emptyDetail)
                    }
                }
                .listRowBackground(PlowRColor.surface)
            } else {
                Section {
                    ForEach(routes) { route in
                        NavigationLink(value: CrewDestination.route(id: route.id, name: route.name)) {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(route.name).font(.headline).foregroundStyle(PlowRColor.ink)
                                Text(CrewModeCopy.stops(route.stops?.count ?? 0))
                                    .font(.subheadline).foregroundStyle(PlowRColor.inkSecondary)
                            }
                        }
                    }
                } footer: {
                    if let upToDate = screen.upToDateAt { SectionNote(verbatim: CrewModeCopy.upToDate(asOf: upToDate)) }
                }
                .listRowBackground(PlowRColor.surface)
            }
        }
        .plowRGrouped()
        .refreshable { await sync.refresh() }
    }
}

/// Every state with no routes to list: reading, couldn't read, an update
/// needed, iCloud needed.
private struct CrewRoutesState: View {
    let sync: CrewHelperSync
    let screen: CrewRoutesScreen
    let company: String?
    @Environment(\.openURL) private var openURL

    var body: some View {
        Group {
            switch screen.main {
            case .none, .routes, .empty:
                // Nothing to say yet (routes and empty show only with the
                // store open, in the stack above).
                Color.clear
            case .reading:
                VStack(spacing: PlowRLayout.space3) {
                    ProgressView()
                    Text(CrewModeCopy.reading(company: company)).foregroundStyle(PlowRColor.inkSecondary)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            case .unread:
                ContentUnavailableView {
                    Image(systemName: PlowRSymbol.warning.name)
                } description: {
                    Text(screen.storeProblem ? CrewModeCopy.storeProblem(company: company)
                                             : CrewModeCopy.unread(company: company))
                } actions: {
                    Button(CrewModeCopy.tryAgain) { Task { await sync.refresh() } }
                        .buttonStyle(.plowRAction)
                }
            case .needsUpdate:
                ContentUnavailableView {
                    Label(CrewModeCopy.needsUpdateTitle, systemImage: "arrow.down.app")
                } description: {
                    Text(CrewModeCopy.needsUpdate(company: company))
                } actions: {
                    Button(CrewUpdateCopy.openAppStore) {
                        if let url = CrewUpdateCopy.appStoreURL { openURL(url) }
                    }
                    .buttonStyle(.plowRAction)
                }
            case .needsICloud:
                ContentUnavailableView {
                    Image(systemName: "icloud.slash")
                } description: {
                    Text(CrewModeCopy.needsICloud(company: company))
                }
            }
        }
        .background(PlowRColor.ground)
    }
}

/// A route: its stops in order, read only. No Start Route, no edit.
struct CrewRouteView: View {
    let routeName: String
    @Query private var routes: [PlowRoute]

    init(routeID: UUID, routeName: String) {
        self.routeName = routeName
        _routes = Query(filter: #Predicate<PlowRoute> { $0.id == routeID })
    }

    var body: some View {
        List {
            if let route = routes.first {
                Section {
                    ForEach(Array(route.sortedStops.enumerated()), id: \.element.id) { index, stop in
                        NavigationLink(value: CrewDestination.stop(id: stop.id, routeName: routeName)) {
                            HStack(alignment: .firstTextBaseline, spacing: PlowRLayout.space3) {
                                Text(verbatim: "\(index + 1)")
                                    .font(PlowRFont.number)
                                    .foregroundStyle(PlowRColor.brand)
                                    .frame(minWidth: 24, alignment: .trailing)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(stop.clientName).font(.headline).foregroundStyle(PlowRColor.ink)
                                    if !stop.clientAddress.isEmpty {
                                        Text(stop.clientAddress).font(.subheadline)
                                            .foregroundStyle(PlowRColor.inkSecondary)
                                    }
                                }
                            }
                        }
                    }
                }
                .listRowBackground(PlowRColor.surface)
            }
        }
        .plowRGrouped()
        .navigationTitle(routeName)
    }
}

/// A stop: where, how to reach them, the notes, and the services expected.
/// No price, no times recorded, no history, no photos.
struct CrewStopView: View {
    let routeName: String
    @Query private var stops: [RouteStop]
    @Query(sort: \ServiceItem.sortOrder) private var services: [ServiceItem]
    @Environment(\.openURL) private var openURL

    init(stopID: UUID, routeName: String) {
        self.routeName = routeName
        _stops = Query(filter: #Predicate<RouteStop> { $0.id == stopID })
    }

    var body: some View {
        List {
            if let stop = stops.first {
                content(CrewStopFacts(stop, services: services, canCall: { MapLinks.canCall(phone: $0) },
                                      canText: MessageComposer.canSendText))
            }
        }
        .plowRGrouped()
        .navigationTitle(stops.first?.clientName ?? "")
        .navigationBarTitleDisplayMode(.inline)
    }

    @ViewBuilder
    private func content(_ stop: CrewStopFacts) -> some View {
        Section {
            VStack(alignment: .leading, spacing: 2) {
                Text(stop.name).font(PlowRFont.title).foregroundStyle(PlowRColor.ink)
                if !stop.address.isEmpty {
                    Text(stop.address).foregroundStyle(PlowRColor.inkSecondary)
                }
            }
            if let maps = stop.mapsURL {
                Button { openURL(maps) } label: {
                    Label("Open in Maps", systemImage: PlowRSymbol.navigate.name)
                }
            }
            if let call = stop.callURL {
                Button { openURL(call) } label: { Label("Call", systemImage: PlowRSymbol.call.name) }
            }
            if let message = stop.messageURL {
                Button { openURL(message) } label: { Label("Message", systemImage: PlowRSymbol.text.name) }
            }
        }
        .listRowBackground(PlowRColor.surface)

        if !stop.notes.isEmpty {
            Section(title: "Notes") {
                ForEach(stop.notes, id: \.label) { note in
                    VStack(alignment: .leading, spacing: PlowRLayout.space1) {
                        Label(note.label, systemImage: note.symbol)
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(PlowRColor.inkSecondary)
                        Text(note.text).foregroundStyle(PlowRColor.ink)
                    }
                }
            }
            .listRowBackground(PlowRColor.surface)
        }

        if !stop.serviceNames.isEmpty {
            Section(title: "Services") {
                ForEach(stop.serviceNames, id: \.self) { name in
                    Label(name, systemImage: PlowRSymbol.services.name).foregroundStyle(PlowRColor.ink)
                }
            }
            .listRowBackground(PlowRColor.surface)
        }
    }
}

/// What a crew stop's screen shows, as plain values.
struct CrewStopFacts {
    struct Note {
        let label: String
        let symbol: String
        let text: String
    }

    let name: String
    let address: String
    let mapsURL: URL?
    let callURL: URL?
    let messageURL: URL?
    /// Stop notes, the place's notes, and equipment notes: each only when it
    /// has text, under the labels the business's stop screen uses.
    let notes: [Note]
    /// The expected services' names, in the catalog's order.
    let serviceNames: [String]

    /// `canCall` and `canText` say what this device can do, as the
    /// business's screens ask it: Call only where a call can be placed,
    /// Message only where a text can be sent.
    init(_ stop: RouteStop, services: [ServiceItem], canCall: (String) -> Bool, canText: Bool) {
        name = stop.clientName
        address = stop.clientAddress
        mapsURL = stop.clientAddress.isEmpty && stop.latitude == 0 && stop.longitude == 0 ? nil : stop.appleMapsDirectionsURL
        callURL = canCall(stop.clientPhone) ? MapLinks.callLink(stop.clientPhone) : nil
        messageURL = canText ? MapLinks.textLink(stop.clientPhone) : nil
        let candidates = [
            Note(label: "Stop Notes", symbol: PlowRSymbol.stopNote.name, text: stop.stopNotes),
            Note(label: "Route Notes", symbol: PlowRSymbol.routeNotes.name, text: stop.placeNotes),
            Note(label: "Equipment", symbol: PlowRSymbol.equipment.name, text: stop.equipmentNotes)
        ]
        notes = candidates.filter { !$0.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
        let expected = Set(StopServices.expected(for: stop, client: nil))
        serviceNames = services.filter { expected.contains($0.id.uuidString) }.map(\.name)
    }
}

/// Crew mode's Settings. Its rows come with the next part of crew sharing;
/// until then, in Debug, the Developer section's crew rows (Leave among
/// them).
struct CrewSettingsTab: View {
    var body: some View {
        NavigationStack {
            List {
                #if DEBUG
                Section(title: "Developer") {
                    CrewHelperDebugRows()
                }
                .listRowBackground(PlowRColor.surface)
                #endif
            }
            .plowRGrouped()
            .navigationTitle("Settings")
        }
    }
}
