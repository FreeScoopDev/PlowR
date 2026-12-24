import SwiftData
import SwiftUI

/// A business's start of a route. **Every screen that starts one goes through
/// `begin`**, after the plan's check (`ProGate.startRoute`), and shows what it
/// gives back with `asksBeforeRouteStart`: while a helper is running the route
/// the owner is asked, and the ask alone starts nothing.
@MainActor
struct RouteStart {
    let title: String
    let message: String
    fileprivate let route: PlowRoute
    fileprivate let skipping: Set<UUID>
    fileprivate let store: ActiveRouteStore
    fileprivate let started: () -> Void

    /// Starts `route`, or gives back the question to ask first. `started` runs
    /// once it was started, now or by Start Anyway.
    static func begin(_ route: PlowRoute, skipping: Set<UUID>, in store: ActiveRouteStore, crew: CrewSync? = nil,
                      started: @escaping () -> Void = {}) -> RouteStart? {
        let crew = crew ?? .shared
        let running = CrewProgress.running(route.id, crew.helperRuns, at: crew.now)
        let start = RouteStart(title: CrewProgress.title(running), message: CrewProgress.startMessage(running, at: crew.now),
                               route: route, skipping: skipping, store: store, started: started)
        guard running.isEmpty else { return start }
        start.startAnyway()
        return nil
    }

    /// The route may have been deleted on another device while this asked.
    func startAnyway() {
        guard !route.isDeleted, route.modelContext != nil else { return }
        store.start(route, skipping: skipping)
        started()
    }
}

extension View {
    func asksBeforeRouteStart(_ question: Binding<RouteStart?>) -> some View {
        alert(question.wrappedValue?.title ?? "", isPresented: Binding(
            get: { question.wrappedValue != nil }, set: { if !$0 { question.wrappedValue = nil } }
        ), presenting: question.wrappedValue) { start in
            Button("Start Anyway") { start.startAnyway() }
            Button("Cancel", role: .cancel) {}
        } message: { start in
            Text(start.message)
        }
    }
}
