import SwiftUI
import SwiftData

struct RouteListView: View {
    @Environment(\.modelContext) private var modelContext
    @Environment(AuthManager.self) private var authManager
    @Environment(\.access) private var access
    @Environment(\.dynamicTypeSize) private var typeSize
    @State private var gate: ProGate?
    @Query private var allRoutes: [PlowRoute]
    @Query private var allClients: [Client]
    @Query private var records: [ServiceRecord]
    @State private var showingCreateRoute = false
    @State private var routeToDelete: PlowRoute?
    private let crew = CrewModel.shared

    /// The delete question's wording. With crew sharing on and anyone
    /// invited or joined, a shared route also leaves their phones, and the
    /// question says so before the owner answers.
    static func deleteMessage(reachesHelpers: Bool) -> String {
        let base = "This will permanently delete the route and all its stops."
        return reachesHelpers ? "\(base) \(CrewCopy.deleteRouteLine)" : base
    }

    var routes: [PlowRoute] {
        allRoutes
            .filter { $0.operatorID == authManager.userID }
            .sorted { $0.createdAt > $1.createdAt }
    }

    var body: some View {
        Group {
            if routes.isEmpty {
                ContentUnavailableView {
                    Label("No Routes Yet", systemImage: PlowRSymbol.route.name)
                } description: {
                    Text("Create a route to organize your stops.")
                } actions: {
                    Button("New Route") { newRoute() }
                        .plowRProminent()
                }
            } else {
                let lastRuns = RouteFacts.lastRuns(in: records)
                List {
                    ForEach(routes) { route in
                        NavigationLink {
                            RouteDetailView(route: route)
                        } label: {
                            // The chip goes under the row at accessibility sizes:
                            // beside it, the route's name broke ("Mon- / day").
                            let rowLayout = typeSize.isAccessibilitySize
                                ? AnyLayout(VStackLayout(alignment: .leading, spacing: PlowRLayout.space2))
                                : AnyLayout(HStackLayout())
                            rowLayout {
                                RouteRowView(route: route, clients: allClients,
                                             lastRun: lastRuns[route.id.uuidString])
                                // The free tier runs one route: it says Free, the others Pro.
                                if access.tier == .free {
                                    if Access.freeRoute(in: allRoutes, operatorID: authManager.userID)?.id == route.id {
                                        StatusChip("Free", status: .done)
                                    } else {
                                        ProMark()
                                    }
                                }
                            }
                        }
                        .contextMenu {
                            Button {
                                $gate.unless(ProGate.createRoute(access, routes: allRoutes,
                                                                 operatorID: authManager.userID)) {
                                    duplicateRoute(route)
                                }
                            } label: {
                                Label("Duplicate Route", systemImage: "doc.on.doc")
                            }
                            Divider()
                            Button(role: .destructive) {
                                routeToDelete = route
                            } label: {
                                Label("Delete Route", systemImage: "trash")
                            }
                        }
                        .swipeActions(edge: .trailing) {
                            Button(role: .destructive) {
                                routeToDelete = route
                            } label: {
                                Label("Delete", systemImage: "trash")
                            }
                        }
                    }
                    .listRowBackground(PlowRColor.surface)
                }
                .plowRGrouped()
            }
        }
        // The empty state too, so the page doesn't change colour with the
        // first item.
        .background(PlowRColor.ground)
        .navigationTitle("Routes")
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Button { newRoute() } label: {
                    Label("New Route", systemImage: "plus")
                }
            }
            ToolbarItem(placement: .topBarTrailing) {
                HelpToolbarButton(screen: .routes)
            }
        }
        .sheet(isPresented: $showingCreateRoute) {
            CreateRouteView()
        }
        .proGateSheet($gate)
        // Who is invited, for the delete question. Nothing is asked of
        // iCloud unless this device knows a crew zone.
        .task { if crew.isAvailable { await crew.refreshMembers() } }
        .confirmationDialog(
            "Delete \"\(routeToDelete?.name ?? "this route")\"?",
            isPresented: Binding(
                get: { routeToDelete != nil },
                set: { if !$0 { routeToDelete = nil } }
            ),
            titleVisibility: .visible
        ) {
            Button("Delete", role: .destructive) {
                if let route = routeToDelete {
                    modelContext.delete(route)
                    routeToDelete = nil
                }
            }
            Button("Cancel", role: .cancel) { routeToDelete = nil }
        } message: {
            Text(Self.deleteMessage(reachesHelpers: routeToDelete.map { crew.deletingReachesHelpers($0) } ?? false))
        }
    }

    /// New Route: the empty page's button and the toolbar's +, one gate.
    private func newRoute() {
        $gate.unless(ProGate.createRoute(access, routes: allRoutes, operatorID: authManager.userID)) {
            showingCreateRoute = true
        }
    }

    private func duplicateRoute(_ route: PlowRoute) {
        ClientStops.duplicate(route, clients: allClients, in: modelContext)
    }
}

/// A route in the list: a map icon coloured by how its run stands, its
/// name, its stops and about how long they take, and when it last ran.
/// It used to be a name, a stop count and a grey bar.
struct RouteRowView: View {
    let route: PlowRoute
    let clients: [Client]
    let lastRun: Date?
    @Environment(ActiveRouteStore.self) private var activeRoute
    @Environment(\.dynamicTypeSize) private var typeSize
    /// When where helpers are was last looked at.
    @State private var checked = Date.now

    private var run: RouteRunSummary {
        RouteRunSummary(route: route, store: activeRoute)
    }

    /// The brand while running (with the filled map), done green, else
    /// plain: no status's colour stands in for "running".
    private var status: PlowRColor.Status? {
        run.isRunning ? nil : (run.isDone ? .done : .neutral)
    }

    private var stopsText: String {
        let count = run.total
        var text = RouteFacts.stopsText(count)
        guard count > 0 else { return text }
        // The same stops as the count: this run's while it's running.
        let minutes = RouteFacts.estimatedMinutes(of: RouteRunSummary.stops(of: route, store: activeRoute),
                                                  clients: clients)
        if minutes > 0 { text += " · about \(RouteFacts.duration(minutes))" }
        return text
    }

    private var statusText: String {
        if run.isRunning { return "Running · \(run.done) of \(run.total) done" }
        guard let lastRun else { return "Not run yet" }
        return RouteFacts.lastRunText(lastRun)
    }

    var body: some View {
        let crewLines = CrewProgressLines.lines(for: route.id, checked: checked)
        IconRow(spacing: 12) {
            IconBadge(systemImage: run.isRunning ? "map.fill" : "map", status: status)
        } content: {
            VStack(alignment: .leading, spacing: 2) {
                Text(route.name)
                    .font(.subheadline.weight(.semibold))
                    .lineLimit(typeSize.isAccessibilitySize ? nil : 1)
                Text(stopsText)
                    .font(.caption)
                    .foregroundStyle(PlowRColor.inkSecondary)
                // Its first run may be the one a helper is on: not "Not run yet".
                if run.isRunning || lastRun != nil || crewLines.isEmpty {
                    Text(statusText)
                        .font(.caption)
                        .foregroundStyle(run.isRunning ? PlowRColor.brand : PlowRColor.inkSecondary)
                }
                if !crewLines.isEmpty {
                    CrewProgressLines(lines: crewLines)
                        .font(.caption)
                        .foregroundStyle(PlowRColor.brand)
                }
            }
        }
        .padding(.vertical, 4)
        .onReceive(CrewProgressLines.minute) { checked = $0 }
    }
}

#Preview {
    RouteListView()
        .environment(AuthManager())
        .environment(ActiveRouteStore.shared)
        .modelContainer(for: [PlowRoute.self, RouteStop.self, Client.self], inMemory: true)
}
