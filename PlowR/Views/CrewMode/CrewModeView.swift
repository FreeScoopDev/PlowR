import SwiftData
import SwiftUI

/// Crew mode: a helper's phone running a business's shared routes. Two
/// tabs, Routes and Settings. Every screen below reads only the
/// helper's own store (`CrewHelperSync.container`), set on the subtree
/// here; the business's container is never handed to them, and a screen
/// that would query is built only when the helper's store is open. No
/// price, plan, or paywall anywhere.
struct CrewModeView: View {
    private let sync = CrewHelperSync.shared
    @State private var tab = Self.firstTab

    var body: some View {
        TabView(selection: $tab) {
            CrewRoutesTab(sync: sync)
                .tabItem { Label("Routes", systemImage: PlowRSymbol.route.name) }
                .tag(0)
            CrewSettingsTab(sync: sync)
                .tabItem { Label("Settings", systemImage: PlowRSymbol.settings.name) }
                .tag(1)
        }
    }

    /// Routes, or in a Debug sample state about Settings, Settings.
    private static var firstTab: Int {
        #if DEBUG
        if CrewHelperDemo.current?.startsInSettings == true { return 1 }
        #endif
        return 0
    }
}

/// The Routes tab: the routes, or why there are none to show.
struct CrewRoutesTab: View {
    let sync: CrewHelperSync

    private var company: String? { sync.membership?.companyName }
    /// The recap is up: it stays until Done, whatever the routes come to.
    @State private var isInRecap = false
    /// A run goes on while there are no routes to list (an update is needed,
    /// or nobody is signed in to iCloud).
    private var isRunning: Bool { sync.openRouteStore?.isActive == true }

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
        if let container = sync.container, screen.main == .routes || screen.main == .empty || isRunning || isInRecap {
            CrewRoutesStack(sync: sync, screen: screen, company: company, isInRecap: $isInRecap)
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
    @Binding var isInRecap: Bool
    @Environment(\.modelContext) private var modelContext
    @State private var path: [CrewDestination]
    @State private var goneRoute: String?
    /// The run in progress as last seen, to name it once its route has gone.
    @State private var runningRoute: String?
    /// A route that left while it was being run.
    @State private var unsharedRoute: String?
    /// Asks iOS's question about location, and stays while it is up.
    @State private var location: LocationManager?

    init(sync: CrewHelperSync, screen: CrewRoutesScreen, company: String?, isInRecap: Binding<Bool>) {
        self.sync = sync
        self.screen = screen
        self.company = company
        _isInRecap = isInRecap
        // PlowR opened again mid-run: at the run.
        let store = sync.openRouteStore
        _path = State(initialValue: store?.isActive == true ? [.run] : [])
        _runningRoute = State(initialValue: store?.isActive == true ? store?.progress.routeName : nil)
    }

    /// Whether there is a list to go back to.
    private var hasList: Bool { screen.main == .routes || screen.main == .empty }

    var body: some View {
        NavigationStack(path: $path) {
            Group {
                if hasList {
                    CrewRouteList(sync: sync, screen: screen, company: company)
                } else {
                    CrewRoutesState(sync: sync, screen: screen, company: company)
                }
            }
                .navigationTitle(CrewCompany.capitalized(company))
                .navigationDestination(for: CrewDestination.self) { destination in
                    switch destination {
                    case .route(let id, let name):
                        CrewRouteView(sync: sync, routeID: id, routeName: name, company: company,
                                      askForLocation: askForLocation) { path = [.run] }
                    case .stop(let id, let routeName): CrewStopView(stopID: id, routeName: routeName)
                    case .run:
                        if let store = sync.openRouteStore {
                            CrewRunView(sync: sync, store: store, company: company, onEnd: { endRun() })
                                .navigationBarBackButtonHidden(!hasList)
                        }
                    case .recap(let recap):
                        CrewRecapView(sync: sync, recap: recap, company: company) { path = [] }
                    case .sentWork: CrewSentWorkView(sync: sync, company: company)
                    }
                }
        }
        .onChange(of: sync.copyRevision) { closeWhatLeft() }
        .onChange(of: path) { isInRecap = path.contains { if case .recap = $0 { true } else { false } } }
        .onChange(of: sync.openRouteStore?.runID) { runChanged() }
        #if DEBUG
        .task { await showSampleState() }
        #endif
        .alert(unsharedRoute.map { CrewRunCopy.unshared(route: $0) } ?? "",
               isPresented: Binding(get: { unsharedRoute != nil }, set: { if !$0 { unsharedRoute = nil } })) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(CrewRunCopy.unsharedText)
        }
        .alert(goneRoute.map { CrewModeCopy.gone(route: $0) } ?? "",
               isPresented: Binding(get: { goneRoute != nil }, set: { if !$0 { goneRoute = nil } })) {
            Button("OK", role: .cancel) {}
        }
    }

    /// The recap needs the run's stops, so it is taken before the run goes.
    @discardableResult
    private func endRun() -> CrewRecap? {
        guard let store = sync.openRouteStore, let recap = CrewRecap(store) else { return nil }
        isInRecap = true
        runningRoute = nil
        path = [.recap(recap)]
        store.end()
        return recap
    }

    /// A run began, came back, or is over. Over with no End Route here, its
    /// route has left: the crew itself is still there, and nothing is saved
    /// to come back (as it is when only the copy closes).
    private func runChanged() {
        guard let store = sync.openRouteStore else { return }
        if store.isActive {
            runningRoute = store.progress.routeName
            return
        }
        guard let route = runningRoute, !store.hasRun, sync.membership != nil else { return }
        runningRoute = nil
        path.removeAll { $0 == .run }
        unsharedRoute = route
    }

    private func askForLocation() {
        let manager = location ?? LocationManager()
        location = manager
        manager.requestPermission()
    }

    #if DEBUG
    private func showSampleState() async {
        if let sample = await CrewHelperDemo.current?.sampleScreen(sync, endRun: endRun) { path = sample }
    }
    #endif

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

    /// Where the run is, for its route's row.
    private var running: RouteProgress? {
        guard let store = sync.openRouteStore, store.isActive else { return nil }
        return store.progress
    }

    private var waiting: CrewJobCounts {
        CrewJobCounts(sync.outbox.entries(), outbox: sync.outbox, membership: sync.membership, isSignedOut: false)
    }

    var body: some View {
        List {
            if sync.isRunWaitingForWho {
                Section {
                    Label(CrewRunCopy.runWaits, systemImage: PlowRSymbol.warning.name).foregroundStyle(PlowRColor.ink)
                    Button(CrewModeCopy.tryAgain) { Task { await sync.refresh() } }
                }
                .listRowBackground(PlowRColor.surface)
            }
            jobsWaiting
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
                        let run = running.flatMap { $0.routeID == route.id ? $0 : nil }
                        NavigationLink(value: run == nil ? CrewDestination.route(id: route.id, name: route.name) : .run) {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(route.name).font(.headline).foregroundStyle(PlowRColor.ink)
                                Text(CrewModeCopy.stops(route.stops?.count ?? 0))
                                    .font(.subheadline).foregroundStyle(PlowRColor.inkSecondary)
                                if let run {
                                    Text(run.currentStopID == nil ? CrewRunCopy.runningAllDone
                                         : CrewRunCopy.running(stop: run.currentStopNumber, of: run.totalStops))
                                        .font(.subheadline.weight(.semibold)).foregroundStyle(PlowRColor.brand)
                                }
                            }
                        }
                    }
                } footer: {
                    if let upToDate = screen.upToDateAt { SectionNote(verbatim: CrewModeCopy.upToDate(asOf: upToDate)) }
                }
                .listRowBackground(PlowRColor.surface)
            }
            Section {
                NavigationLink(value: CrewDestination.sentWork) {
                    Label(CrewRunCopy.sentWork, systemImage: PlowRSymbol.workLog.name).foregroundStyle(PlowRColor.ink)
                }
            }
            .listRowBackground(PlowRColor.surface)
        }
        .plowRGrouped()
        .refreshable { await sync.refresh() }
    }

    /// How many jobs wait, and why when something but the connection is in
    /// the way. Send Now only where another try may do.
    @ViewBuilder
    private var jobsWaiting: some View {
        let counts = waiting
        if let line = counts.line(company: company) {
            Section {
                if counts.hasProblem {
                    Label(line, systemImage: PlowRSymbol.warning.name).foregroundStyle(PlowRColor.ink)
                    if counts.problem == .couldNotSend { CrewSendNowRow(sync: sync) }
                } else {
                    NavigationLink(value: CrewDestination.sentWork) {
                        Text(line).foregroundStyle(PlowRColor.ink)
                    }
                }
            }
            .listRowBackground(PlowRColor.surface)
        }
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
                    VStack(spacing: PlowRLayout.space3) {
                        Text(CrewModeCopy.needsICloud(company: company))
                        // Jobs recorded before wait for it too.
                        if let line = CrewJobCounts(sync.outbox.entries(), outbox: sync.outbox, membership: sync.membership,
                                                    isSignedOut: true).line(company: company) {
                            Text(line)
                        }
                    }
                }
            }
        }
        .background(PlowRColor.ground)
    }
}

/// A route: its stops in order, and Start Route. No edit.
struct CrewRouteView: View {
    let sync: CrewHelperSync
    let routeID: UUID
    let routeName: String
    let company: String?
    let askForLocation: () -> Void
    let onStarted: () -> Void
    @Query private var routes: [PlowRoute]
    @State private var isChecking = false
    @State private var question: CrewStart?
    @State private var showingFirstRoute = false

    init(sync: CrewHelperSync, routeID: UUID, routeName: String, company: String?,
         askForLocation: @escaping () -> Void, onStarted: @escaping () -> Void) {
        self.sync = sync
        self.routeID = routeID
        self.routeName = routeName
        self.company = company
        self.askForLocation = askForLocation
        self.onStarted = onStarted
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
        .safeAreaInset(edge: .bottom) { startButton }
        .alert(question?.title ?? "", isPresented: Binding(get: { question != nil }, set: { if !$0 { question = nil } }),
               presenting: question) { asked in
            if let goOn = asked.goOn {
                Button(goOn) {
                    if asked == .notKnownYet { check() } else { act(startsAnyway: true) }
                }
                Button("Cancel", role: .cancel) {}
            } else {
                Button("OK", role: .cancel) {}
            }
        } message: { asked in
            if let text = asked.text(company: company, now: Date()) { Text(text) }
        }
        .sheet(isPresented: $showingFirstRoute) {
            CrewFirstRouteView(company: company) {
                sync.noteFirstRouteSeen()
                askForLocation()
                act(startsAnyway: true)
            }
        }
        #if DEBUG
        .task {
            if CrewHelperDemo.current?.takeStart() == true { check() }
        }
        #endif
    }

    private var startButton: some View {
        VStack(spacing: PlowRLayout.space2) {
            let hasStops = routes.first?.stops?.isEmpty == false
            if !hasStops { Text(CrewRunCopy.noStops).foregroundStyle(PlowRColor.inkSecondary) }
            Button { check() } label: {
                if isChecking {
                    ProgressView()
                } else {
                    Label(CrewRunCopy.startRoute, systemImage: PlowRSymbol.route.name)
                }
            }
            .buttonStyle(.plowRAction)
            .accessibilityLabel(CrewRunCopy.startRoute)
            .disabled(!hasStops || isChecking)
        }
        .padding(.horizontal, PlowRLayout.space4)
        .padding(.vertical, PlowRLayout.space3)
        .background(PlowRColor.ground)
    }

    /// The crew's newest first, for a few seconds: someone may have started
    /// this route a minute ago.
    private func check() {
        guard !isChecking else { return }
        isChecking = true
        Task {
            await sync.refreshBeforeStart()
            isChecking = false
            act(startsAnyway: false)
        }
    }

    private func act(startsAnyway: Bool) {
        // Read again: the route may have left while iCloud was asked.
        guard let context = sync.container?.mainContext,
              let route = try? context.fetch(FetchDescriptor<PlowRoute>()).first(where: { $0.id == routeID }) else { return }
        let decision = CrewStart.decide(route: routeID, sync.startFacts(stopCount: route.stops?.count ?? 0,
                                                                       startsAnyway: startsAnyway), now: Date())
        switch decision {
        case .start:
            guard let store = sync.openRouteStore, store.start(route) else {
                question = .finishFirst(route: nil)
                return
            }
            onStarted()
        case .showFirstRoute: showingFirstRoute = true
        case .nothing: break
        case .proEnded, .finishFirst, .notKnownYet, .someoneElse, .ownElsewhere: question = decision
        }
    }
}

extension CrewHelperSync {
    /// What Start Route needs to know, as things stand now.
    func startFacts(stopCount: Int, startsAnyway: Bool, stores: RouteStores? = nil) -> CrewStart.Facts {
        let stores = stores ?? .shared
        let runs = openRuns()
        var facts = CrewStart.Facts(stopCount: stopCount, crewActive: membership?.crewActive ?? true,
                                    knowsWho: knowsWho && openRouteStore != nil, others: runs.others,
                                    ownElsewhere: runs.ownElsewhere, startsAnyway: startsAnyway,
                                    firstRouteSeen: membership?.firstRouteSeen ?? false)
        switch status {
        case .upToDate, .stale: facts.canRun = true
        case .notAMember, .reading, .unread, .needsUpdate, .needsICloud, .ended: facts.canRun = false
        }
        if routeStore.isActive {
            facts.runningRoute = routeStore.progress.routeName
        } else if stores.isAnotherRunning(than: routeStore) {
            facts.runningRoute = stores.business.isActive ? stores.business.progress.routeName : ""
        }
        return facts
    }
}

/// A stop: where, how to reach them, the notes, and the services expected.
/// No price, no times recorded, no history, no photos.
struct CrewStopView: View {
    let routeName: String
    @Query private var stops: [RouteStop]
    @Query(sort: \ServiceItem.sortOrder) private var services: [ServiceItem]

    init(stopID: UUID, routeName: String) {
        self.routeName = routeName
        _stops = Query(filter: #Predicate<RouteStop> { $0.id == stopID })
    }

    var body: some View {
        List {
            if let stop = stops.first {
                CrewStopSections(stop: CrewStopFacts(stop, services: services, canCall: { MapLinks.canCall(phone: $0) },
                                                     canText: MessageComposer.canSendText))
            }
        }
        .plowRGrouped()
        .navigationTitle(stops.first?.clientName ?? "")
        .navigationBarTitleDisplayMode(.inline)
    }
}

/// The sections about a stop: its own page's, and the run screen's.
struct CrewStopSections: View {
    let stop: CrewStopFacts
    @Environment(\.openURL) private var openURL

    var body: some View {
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

