import SwiftUI
import TipKit
import SwiftData
import MapKit
import CoreLocation

struct RouteDetailView: View {
    let route: PlowRoute
    @Environment(ActiveRouteStore.self) private var activeRoute
    @Environment(UndoCenter.self) private var undoCenter
    @Environment(\.access) private var access
    @Environment(\.dynamicTypeSize) private var typeSize
    @Query private var allClients: [Client]
    /// Every route, for PlowR Pro's free-tier route (this business's oldest).
    @Query private var allRoutes: [PlowRoute]
    @State private var gate: ProGate?
    @State private var startQuestion: RouteStart?
    private let crew = CrewModel.shared
    @Query private var allServices: [ServiceItem]
    @Query private var allChecks: [TriggerCheck]

    @State private var showingEditRoute = false
    @State private var showingHelp = false
    /// The page's tips, one at a time (RouteTips).
    @State private var tips = TipGroup(.ordered) {
        StopServicesTip()
        SkipTodayTip()
        OptimizeOrderTip()
    }
    @State private var isOptimizing = false
    /// The driving-distance run, cancelled by Cancel or when the page goes away.
    @State private var optimizeTask: Task<Void, Never>?
    /// What the last driving-distance run has to say, if anything.
    @State private var optimizeNote: String?
    @State private var editingStop: RouteStop?
    @State private var showingMessageAll = false
    /// Stops left out of the run about to start (Skip Today). They stay on
    /// the route; nothing is saved until Start, and the choice is cleared
    /// then: this page stays alive under the route screen, and last week's
    /// skips mustn't quietly apply to the next run.
    @State private var skippedToday: Set<UUID> = []
    /// Stops marked below their contract's trigger today, included anyway.
    @State private var includedToday: Set<UUID> = []

    private var todaysRun: TodaysRun {
        TodaysRun(routeStops: route.sortedStops.map(\.id), skipped: skippedToday,
                  belowTrigger: belowTriggerToday, includedAnyway: includedToday)
    }

    /// Stops whose place is marked below its contract's trigger today
    /// (TriggerCheck): less fell there than the forecast said.
    private var belowTriggerToday: Set<UUID> {
        TodaysRun.opening(route, on: .now, checks: allChecks).belowTrigger
    }

    /// Today's stops, as models.
    private var todaysStops: [RouteStop] {
        route.sortedStops.filter { todaysRun.isIncluded($0.id) }
    }

    // MARK: - Derived

    private var geocodedStops: [(index: Int, stop: RouteStop)] {
        route.sortedStops.enumerated()
            .filter { $0.element.hasPin }
            .map { (index: $0.offset, stop: $0.element) }
    }

    private var mapCameraPosition: MapCameraPosition {
        guard !geocodedStops.isEmpty else { return .automatic }
        if geocodedStops.count == 1 {
            let s = geocodedStops[0].stop
            return .region(MKCoordinateRegion(
                center: CLLocationCoordinate2D(latitude: s.latitude, longitude: s.longitude),
                latitudinalMeters: 1200, longitudinalMeters: 1200
            ))
        }
        guard let bounds = CoordinateBounds(latitudes: geocodedStops.map(\.stop.latitude),
                                            longitudes: geocodedStops.map(\.stop.longitude)) else {
            return .automatic
        }
        return .region(bounds.region())
    }

    // MARK: - Body

    var body: some View {
        List {
            // Large text: the name wraps here; a large title cuts it to "Monday Nort…".
            if typeSize.isAccessibilitySize {
                Text(route.name)
                    .font(.largeTitle.bold())
                    .foregroundStyle(PlowRColor.ink)
                    .accessibilityAddTraits(.isHeader)
                    .listRowBackground(Color.clear)
                    .listRowSeparator(.hidden)
                    .listRowInsets(EdgeInsets(top: 0, leading: PlowRLayout.space4, bottom: 0, trailing: PlowRLayout.space4))
            }
            if CrewProgressLines.hasAny(for: route.id) {
                Section {
                    Label {
                        CrewProgressLines(routeID: route.id).foregroundStyle(PlowRColor.ink)
                    } icon: {
                        Image(systemName: "person.2").foregroundStyle(PlowRColor.brand)
                    }
                }
                .listRowBackground(PlowRColor.surface)
            }
            if !geocodedStops.isEmpty {
                mapSection
            }

            if !route.sortedStops.isEmpty {
                loadOutSection
            }

            if route.sortedStops.isEmpty {
                // The way forward on the page: the stop editor Edit Route opens.
                ContentUnavailableView {
                    Label("No Stops", systemImage: "mappin.slash")
                } description: {
                    Text("Add clients to this route.")
                } actions: {
                    Button("Add Stops") { showingEditRoute = true }
                        .plowRProminent()
                }
                .listRowBackground(Color.clear)   // the empty state sits on the page
            } else {
                if let tip = tips.currentTip {
                    Section {
                        TipView(tip)
                    }
                    .listRowBackground(PlowRColor.surface)
                }
                routeActionsSection
                // Only with crew sharing set up on this device (and in no
                // release build yet: CrewFeature).
                if crew.knowsZone {
                    Section {
                        SharedWithCrewToggle(route: route) {
                            Label("Shared with Crew", systemImage: "person.2")
                        }
                    }
                    .listRowBackground(PlowRColor.surface)
                }
                Section(title: "Stops") {
                    ForEach(Array(route.sortedStops.enumerated()), id: \.element.id) { index, stop in
                        let isSkipped = !todaysRun.isIncluded(stop.id)
                        // A stop opens its page: services, notes, equipment, target time.
                        Button { editingStop = stop } label: {
                            HStack {
                                // The skipped chip goes under the row: beside it (it
                                // never shrinks) the row's details got a one-letter column.
                                let row = stopRow(stop: stop, index: index)
                                    .opacity(isSkipped ? 0.4 : 1)
                                let chip = StatusChip(belowTriggerToday.contains(stop.id) ? "Below Trigger" : "Skipped Today",
                                                      status: .neutral)
                                // Can't Service on the latest run, until the next one clears it.
                                let cantService = CantService.routeLine(reason: stop.cantServiceReason,
                                                                        at: stop.cantServiceAt)
                                if isSkipped || cantService != nil {
                                    VStack(alignment: .leading, spacing: PlowRLayout.space2) {
                                        row
                                        if let cantService {
                                            Text(cantService)
                                                .font(.caption)
                                                .foregroundStyle(PlowRColor.inkSecondary)
                                        }
                                        if isSkipped { chip }
                                    }
                                } else {
                                    row
                                }
                                Image(systemName: "chevron.right")
                                    .font(.caption.weight(.semibold))
                                    .foregroundStyle(.tertiary)
                            }
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .swipeActions(edge: .leading) {
                            Button { toggleSkip(stop) } label: {
                                Label(isSkipped ? "Include Today" : "Skip Today",
                                      systemImage: isSkipped ? "arrow.uturn.backward" : "forward.end")
                            }
                            // As the Schedule's Skip (owed); Include Today puts it back (scheduled).
                            .tint(isSkipped ? PlowRColor.Status.scheduled.solid : PlowRColor.Status.owed.solid)
                        }
                        .contextMenu {
                            Button { start(from: index) } label: {
                                Label("Start From Here", systemImage: "play.fill")
                            }
                            // Not while optimizing: the order it starts from would change under it.
                            .disabled(isSkipped || isOptimizing)
                            Button { toggleSkip(stop) } label: {
                                Label(isSkipped ? "Include Today" : "Skip Today",
                                      systemImage: isSkipped ? "arrow.uturn.backward" : "forward.end")
                            }
                        }
                    }
                }
                .listRowBackground(PlowRColor.surface)
            }
        }
        .plowRGrouped()
        .navigationTitle(typeSize.isAccessibilitySize ? "" : route.name)
        .proGateSheet($gate)
        .asksBeforeRouteStart($startQuestion)
        .navigationBarTitleDisplayMode(typeSize.isAccessibilitySize ? .inline : .large)
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                // Edit Route and Optimize Order are buttons above the stops.
                Menu {
                    Button { showingMessageAll = true } label: {
                        Label("Message All Clients", systemImage: "bubble.left.and.bubble.right")
                    }
                    .disabled(!canMessage)
                    Button { showingHelp = true } label: {
                        Label("Help", systemImage: PlowRSymbol.help.name)
                    }
                } label: {
                    Image(systemName: "ellipsis.circle")
                }
                .accessibilityLabel("Route Options")
            }
        }
        .safeAreaInset(edge: .bottom) {
            VStack(spacing: 0) {
                if isOptimizing {
                    HStack(spacing: 8) {
                        ProgressView()
                        Text("Calculating driving distances…")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        // Stops the run; the order stays as it was.
                        Button("Cancel") { optimizeTask?.cancel() }
                            .buttonStyle(.plowRRowAction())
                            .accessibilityLabel("Cancel Optimize Order")
                    }
                    .padding(.vertical, 4)
                }
                Button {
                    $gate.unless(startGate) {
                        start(skipping: todaysRun.skippedOnRoute)
                    }
                } label: {
                    Text(todaysRun.startTitle)
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.plowRAction)
                .disabled(todaysRun.stops.isEmpty || isOptimizing)
                .padding(.horizontal)
                .padding(.vertical, 12)
                // The tab's Undo toast is drawn over this bar: Start Route stays clear of it.
                UndoToastSpace()
            }
            .background(.ultraThinMaterial)
        }
        .sheet(isPresented: $showingEditRoute) {
            EditRouteView(route: route)
        }
        // Who is invited, for the switch's question. Nothing is asked of
        // iCloud unless this device knows a crew zone.
        .task { if crew.isAvailable { await crew.refreshMembers() } }
        // Optimize Order needs two pinned stops; its tip waits for them.
        .onChange(of: canOptimize, initial: true) { _, ready in
            PlowRTips.update { PlowRTips.pinnedStopsReady = ready }
        }
        // Every route page starts from its own stops, not the last page's.
        .onDisappear {
            PlowRTips.update { PlowRTips.pinnedStopsReady = false }
            // A run finishing after the page has gone would reorder from a stale snapshot.
            optimizeTask?.cancel()
        }
        .alert("Optimize Order", isPresented: Binding(
            get: { optimizeNote != nil },
            set: { if !$0 { optimizeNote = nil } }
        )) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(optimizeNote ?? "")
        }
        .sheet(isPresented: $showingHelp) {
            HelpTopicsSheet(screen: .routeDetail)
        }
        .sheet(isPresented: $showingMessageAll) {
            // Today's clients: a skipped one mustn't be told "we'll be there today".
            MassMessageView(stops: todaysStops, allClients: allClients)
        }
        .sheet(item: $editingStop) { stop in
            StopDetailView(stop: stop, client: clientFor(stop))
        }
    }

    // MARK: - Edit Route and Optimize Order

    /// Edit Route and Optimize Order, side by side above the stops (stacked
    /// at accessibility sizes), where the ⋯ menu used to hide them.
    /// Optimize needs two pinned stops, and says so when it can't run.
    private var routeActionsSection: some View {
        Section {
            VStack(alignment: .leading, spacing: PlowRLayout.space2) {
                (typeSize.isAccessibilitySize ? AnyLayout(VStackLayout(spacing: PlowRLayout.space2))
                                              : AnyLayout(HStackLayout(spacing: PlowRLayout.space2))) {
                    Button { showingEditRoute = true } label: {
                        Label("Edit Route", systemImage: "pencil")
                    }
                    .buttonStyle(.plowRSecondary)
                    Button { $gate.unless(ProGate.edit(access)) { startOptimizing() } } label: {
                        Label("Optimize Order", systemImage: "arrow.triangle.swap")
                    }
                    .buttonStyle(.plowRSecondary)
                    .disabled(!canOptimize || isOptimizing)
                }
                if !canOptimize {
                    Text("Optimize Order needs two or more stops with a pin on the map.")
                        .font(.caption)
                        .foregroundStyle(PlowRColor.inkSecondary)
                }
            }
            .padding(.vertical, PlowRLayout.space1)
        }
        .listRowBackground(PlowRColor.surface)
    }

    // MARK: - Map Section

    private var mapSection: some View {
        Section {
            Map(position: .constant(mapCameraPosition)) {
                ForEach(geocodedStops, id: \.stop.id) { entry in
                    Annotation("", coordinate: CLLocationCoordinate2D(
                        latitude: entry.stop.latitude,
                        longitude: entry.stop.longitude
                    )) {
                        stopPin(number: entry.index + 1, isDone: entry.stop.actualMinutes > 0)
                    }
                }
            }
            .frame(height: 210)
            .clipShape(RoundedRectangle(cornerRadius: PlowRLayout.cornerMedium, style: .continuous))
            .allowsHitTesting(false)
            .listRowInsets(EdgeInsets(top: 10, leading: 16, bottom: 6, trailing: 16))
        }
        .listRowBackground(PlowRColor.surface)
    }

    // MARK: - Load-Out

    /// Before heading out: how many stops, about how long, what services to
    /// load for, the equipment notes, and a way to tell every client today's
    /// the day (the route screen's Message All, before the route starts).
    private var loadOutSection: some View {
        // Today's stops: skipped ones aren't loaded for.
        let stops = todaysStops
        let minutes = RouteFacts.estimatedMinutes(of: stops, clients: allClients)
        let lines = RouteFacts.loadOut(of: stops, clients: allClients,
                                       services: ServiceLog.activeServices(allServices, operatorID: route.operatorID))
        // Numbered as on this page's list of the route's stops.
        let equipment = Array(route.sortedStops.enumerated())
            .filter { !$0.element.equipmentNotes.isEmpty && todaysRun.isIncluded($0.element.id) }
        return Section {
            StatTileRow {
                StatTile(value: "\(stops.count)", label: stops.count == 1 ? "Stop" : "Stops")
                StatTile(value: minutes > 0 ? RouteFacts.duration(minutes) : "—", label: "About")
                StatTile(value: "\(lines.count)", label: lines.count == 1 ? "Service" : "Services")
            }
            .listRowBackground(Color.clear)
            .listRowInsets(EdgeInsets())

            ForEach(lines, id: \.name) { line in
                LabeledContent {
                    Text("\(line.stops) stop\(line.stops == 1 ? "" : "s")").monospacedDigit()
                } label: {
                    Label(line.name, systemImage: ServiceIcon.symbol(for: line.name))
                }
            }
            ForEach(equipment, id: \.element.id) { index, stop in
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Image(systemName: "wrench.and.screwdriver").foregroundStyle(PlowRColor.inkSecondary)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(stop.equipmentNotes).font(.subheadline)
                        Text("Stop \(index + 1) · \(stop.clientName)").font(.caption).foregroundStyle(PlowRColor.inkSecondary)
                    }
                }
            }
            if canMessage {
                Button { showingMessageAll = true } label: {
                    Label("Message All Clients", systemImage: "bubble.left.and.bubble.right")
                }
            }
        } header: {
            Text("Load-Out")
                .foregroundStyle(PlowRColor.inkSecondary)
        } footer: {
            if lines.isEmpty {
                SectionNote("Tap a stop to set the services it needs.")
            }
        }
        .listRowBackground(PlowRColor.surface)
    }

    // MARK: - Today's Run

    /// Optimize Order works on two or more pinned stops.
    private var canOptimize: Bool {
        route.sortedStops.filter { $0.hasPin }.count >= 2
    }

    private func toggleSkip(_ stop: RouteStop) {
        if todaysRun.isIncluded(stop.id) { PlowRTips.done(SkipTodayTip(), SkipTodayTip.stopSkipped) }
        var run = todaysRun
        run.toggle(stop.id)
        skippedToday = run.skippedByHand
        includedToday = run.includedAnyway
    }

    /// Starts at the stop at `index`: the ones before it are left out of
    /// today's run, as are any skipped.
    private func start(from index: Int) {
        $gate.unless(startGate) {
            start(skipping: todaysRun.skipping(from: index))
        }
    }

    /// Today's choices are for one run: they go once it starts.
    private func start(skipping: Set<UUID>) {
        startQuestion = RouteStart.begin(route, skipping: skipping, in: activeRoute) {
            skippedToday = []
            includedToday = []
        }
    }

    /// Why this route can't start on the plan, if it can't.
    private var startGate: ProGate? {
        ProGate.startRoute(route, access: access, routes: allRoutes, operatorID: route.operatorID)
    }

    /// Any of today's stops with a client and a phone to text.
    private var canMessage: Bool {
        todaysStops.contains { !$0.isCustomStop && !$0.clientPhone.isEmpty }
    }

    // MARK: - Stop Row

    @ViewBuilder
    private func stopRow(stop: RouteStop, index: Int) -> some View {
        // Large text: the name, then its details, then the done time or
        // visit count under them (`AdaptiveRow`).
        AdaptiveRow {
            stopBadge(number: index + 1, isDone: stop.actualMinutes > 0)
        } main: {
            VStack(alignment: .leading, spacing: 3) {
                Text(stop.clientName)
                    .font(.subheadline.weight(.semibold))
                if !stop.clientAddress.isEmpty {
                    Text(stop.clientAddress)
                        .font(.caption)
                        .foregroundStyle(PlowRColor.inkSecondary)
                }
                if let client = clientFor(stop), client.totalVisits > 0 {
                    AdaptiveDetails(spacing: 6) {
                        if let last = client.lastServiceDate {
                            Label(last.formatted(.dateTime.month(.abbreviated).day()),
                                  systemImage: "clock.arrow.circlepath")
                                .font(.caption2)
                                .foregroundStyle(PlowRColor.inkSecondary)
                        }
                        if client.averageServiceMinutes > 0 {
                            Text("\(typeSize.detailSeparator)avg \(Int(client.averageServiceMinutes))m")
                                .font(.caption2)
                                .foregroundStyle(PlowRColor.inkSecondary)
                        }
                    }
                }
                // The stop's target, or else its client's goal (RouteFacts).
                let target = RouteFacts.targetMinutes(of: stop, client: clientFor(stop))
                if target > 0 {
                    Label("Target \(RouteFacts.duration(target))", systemImage: "timer")
                        .font(.caption2)
                        .foregroundStyle(PlowRColor.brand)
                }
                // Expected service icons
                let icons = expectedServiceIcons(for: stop)
                if !icons.isEmpty {
                    HStack(spacing: 6) {
                        ForEach(icons, id: \.self) { icon in
                            Image(systemName: icon)
                                .font(.caption2)
                                .foregroundStyle(PlowRColor.brand.opacity(0.7))
                        }
                    }
                }
                // Notes / equipment badges
                if stop.hasNotesToShow || !stop.equipmentNotes.isEmpty {
                    AdaptiveDetails(spacing: 6) {
                        if stop.hasNotesToShow {
                            Label("Notes", systemImage: PlowRSymbol.stopNote.name)
                                .font(.caption2)
                                .foregroundStyle(PlowRColor.inkSecondary)
                        }
                        if !stop.equipmentNotes.isEmpty {
                            Label("Equipment", systemImage: "wrench.and.screwdriver")
                                .font(.caption2)
                                .foregroundStyle(PlowRColor.inkSecondary)
                        }
                    }
                }
            }
        } trailing: {
            VStack(alignment: typeSize.trailingColumnAlignment, spacing: 4) {
                if stop.actualMinutes > 0 {
                    Label("\(stop.actualMinutes)m", systemImage: "checkmark.circle.fill")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(PlowRColor.Status.done.text)
                } else if let client = clientFor(stop), client.totalVisits > 0 {
                    StatusChip("\(client.totalVisits)", status: .neutral)
                }
                if !stop.hasPin {
                    Image(systemName: "location.slash")
                        .font(.caption2)
                        .foregroundStyle(PlowRColor.inkSecondary)
                }
            }
        }
        .padding(.vertical, 2)
    }

    // MARK: - Subviews

    private func stopBadge(number: Int, isDone: Bool) -> some View {
        StopNumberBadge(number: number, isDone: isDone)
    }

    private func stopPin(number: Int, isDone: Bool) -> some View {
        ZStack {
            Circle()
                .fill(isDone ? PlowRColor.Status.done.fill : PlowRColor.brand)
                .frame(width: 26, height: 26)
                .shadow(color: .black.opacity(0.3), radius: 2, x: 0, y: 1)
            Text("\(number)")
                .font(.system(size: 10, weight: .bold))
                .foregroundStyle(PlowRColor.onBrand)
        }
    }

    // MARK: - Helpers

    private func expectedServiceIcons(for stop: RouteStop) -> [String] {
        StopServices.expected(for: stop, client: clientFor(stop)).compactMap { id in
            allServices.first { $0.id.uuidString == id && $0.isActive }.map { iconForService($0.name) }
        }
    }

    private func iconForService(_ name: String) -> String {
        ServiceIcon.symbol(for: name)
    }

    private func clientFor(_ stop: RouteStop) -> Client? {
        guard !stop.isCustomStop else { return nil }
        return allClients.first { $0.id == stop.clientID }
    }

    // MARK: - Route Optimization

    /// Optimize Order: driving distances at once, no question first. A leg
    /// MapKit doesn't answer within `RouteOptimizer.legTimeout` is scored by
    /// straight line, and the run says so after.
    private func startOptimizing() {
        PlowRTips.done(OptimizeOrderTip(), OptimizeOrderTip.routeOptimized)
        optimizeTask = Task { await optimizeWithDrivingDistances() }
    }

    /// Nearest-neighbour by MapKit driving times (RouteOptimizeRun).
    /// Nothing is saved if the run is cancelled or the stops changed under it.
    private func optimizeWithDrivingDistances() async {
        isOptimizing = true
        defer {
            isOptimizing = false
            optimizeTask = nil
        }
        let travelTime = RouteOptimizer.answering(within: RouteOptimizer.legTimeout) {
            await Self.mapKitTravelTime($0, $1)
        }
        switch await RouteOptimizeRun.run(route, travelTime: travelTime) {
        case .reordered(let before, let note):
            undoCenter.optimized(route, from: before)
            if let note { optimizeNote = note }
        case .stopsChanged:
            optimizeNote = "The route's stops changed while optimizing, so the order wasn't changed. Try again."
        case .cancelled, .nothingToOrder:
            break
        }
    }

    /// MapKit's driving time for one leg. `calculateETA` is lighter than
    /// full directions and gives the expected travel time.
    nonisolated private static func mapKitTravelTime(
        _ from: RouteOptimizer.Waypoint, _ to: RouteOptimizer.Waypoint
    ) async -> RouteOptimizer.TravelTime {
        let request = MKDirections.Request()
        request.source = MKMapItem(location: CLLocation(latitude: from.latitude, longitude: from.longitude), address: nil)
        request.destination = MKMapItem(location: CLLocation(latitude: to.latitude, longitude: to.longitude), address: nil)
        request.transportType = .automobile
        do {
            return .seconds(try await MKDirections(request: request).calculateETA().expectedTravelTime)
        } catch let error as MKError where error.code == .loadingThrottled {
            return .throttled
        } catch {
            return .unavailable
        }
    }
}
