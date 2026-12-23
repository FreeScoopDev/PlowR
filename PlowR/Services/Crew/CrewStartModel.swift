import Foundation
import SwiftData

/// Start Route on a route's page: what a tap asks, and what it comes to
/// (`CrewStart`). Nothing starts, and nothing is asked, once the page closed.
@MainActor
@Observable
final class CrewStartModel {
    private(set) var isChecking = false
    /// What is said, or asked, before the route starts.
    var question: CrewStart?
    var isShowingFirstRoute = false

    @ObservationIgnored private let sync: CrewHelperSync
    @ObservationIgnored private let routeID: UUID
    @ObservationIgnored private let stores: RouteStores?
    @ObservationIgnored private let refresh: () async -> Void
    @ObservationIgnored private var checking: Task<Void, Never>?

    init(sync: CrewHelperSync, routeID: UUID, stores: RouteStores? = nil, refresh: (() async -> Void)? = nil) {
        self.sync = sync
        self.routeID = routeID
        self.stores = stores
        self.refresh = refresh ?? { await sync.refreshBeforeStart() }
    }

    /// The crew's newest first, for a few seconds: someone may have started
    /// this route a minute ago.
    @discardableResult
    func check(_ onStarted: @escaping () -> Void) -> Task<Void, Never>? {
        guard !isChecking else { return nil }
        isChecking = true
        let task = Task {
            await refresh()
            // The page closed while iCloud was asked: this tap is over, and
            // a later one may be waiting by now.
            guard !Task.isCancelled else { return }
            isChecking = false
            act(startsAnyway: false, onStarted)
        }
        checking = task
        return task
    }

    /// The page went away: a check still waiting comes to nothing.
    func pageClosed() {
        checking?.cancel()
        checking = nil
        isChecking = false
    }

    func act(startsAnyway: Bool, _ onStarted: () -> Void) {
        // Read again: the route may have left while iCloud was asked.
        guard let context = sync.container?.mainContext,
              let route = try? context.fetch(FetchDescriptor<PlowRoute>()).first(where: { $0.id == routeID }) else { return }
        let facts = sync.startFacts(stopCount: route.stops?.count ?? 0, startsAnyway: startsAnyway, stores: stores)
        let decision = CrewStart.decide(route: routeID, facts, now: Date())
        switch decision {
        case .start:
            guard let store = sync.openRouteStore, store.start(route) else {
                question = .finishFirst(route: nil)
                return
            }
            onStarted()
        case .showFirstRoute: isShowingFirstRoute = true
        case .nothing: break
        case .proEnded, .finishFirst, .notKnownYet, .someoneElse, .ownElsewhere: question = decision
        }
    }

    /// Continue on the sheet before the first route: not shown again.
    func continueFirstRoute(askForLocation: () -> Void, _ onStarted: () -> Void) {
        sync.noteFirstRouteSeen()
        askForLocation()
        act(startsAnyway: true, onStarted)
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
        case .notAMember, .reading, .unread, .needsUpdate, .needsICloud, .endingPending, .ended: facts.canRun = false
        }
        if routeStore.isActive {
            facts.runningRoute = routeStore.progress.routeName
        } else if stores.isAnotherRunning(than: routeStore) {
            facts.runningRoute = stores.business.isActive ? stores.business.progress.routeName : ""
        }
        return facts
    }
}
