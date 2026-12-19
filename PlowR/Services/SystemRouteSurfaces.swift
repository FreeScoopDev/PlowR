import ActivityKit
import Foundation

/// The real Live Activity and home-screen widget behind `ActiveRouteStore`.
/// Moved here from `ActiveRouteView`, which used to own the Activity handle
/// and lose it whenever the view went away.
final class SystemRouteSurfaces: RouteSurfaces {
    private var activity: Activity<PlowRRouteAttributes>?

    func start(_ progress: RouteProgress) {
        writeWidget(progress, isActive: true)
        requestActivity(progress)
    }

    /// A new Live Activity for `progress`, ending any other first (one route
    /// Live Activity at a time). A request that fails (Live Activities off,
    /// the app not in front) leaves none, silently: the next update tries again.
    ///
    /// No `staleDate`: the content isn't out of date by the clock. A stop can
    /// rightly take hours, and the store updates the activity on every
    /// change, so a set time would only grey out a correct "current stop".
    private func requestActivity(_ progress: RouteProgress) {
        for stray in Activity<PlowRRouteAttributes>.activities {
            Task { await stray.end(nil, dismissalPolicy: .immediate) }
        }
        activity = nil
        guard ActivityAuthorizationInfo().areActivitiesEnabled else { return }
        activity = try? Activity<PlowRRouteAttributes>.request(
            attributes: PlowRRouteAttributes(routeID: progress.routeID.uuidString, routeName: progress.routeName),
            content: .init(state: state(progress), staleDate: nil)
        )
    }

    /// Updates the Live Activity, or starts a new one when it's gone: the
    /// system ends one after about 8 hours, and the user can dismiss it from
    /// the Lock Screen. It used to keep updating that ended one, and the
    /// Lock Screen froze for the rest of the route.
    func update(_ progress: RouteProgress) {
        writeWidget(progress, isActive: true)
        guard let activity, !LiveActivityCandidate.needsReplacing(activity.activityState) else {
            requestActivity(progress)
            return
        }
        let content = ActivityContent(state: state(progress), staleDate: nil)
        Task { await activity.update(content) }
    }

    func resume(_ progress: RouteProgress) {
        // After a relaunch this route's Activity may still be on the Lock
        // Screen: adopt it rather than start a second. Ended ones (the system
        // ends them after 8 hours but lists them for a while) don't count.
        let all = Activity<PlowRRouteAttributes>.activities
        let candidates = all.map {
            LiveActivityCandidate(id: $0.id, routeID: $0.attributes.routeID,
                                  isRunning: $0.activityState == .active || $0.activityState == .stale)
        }
        let adoptID = LiveActivityCandidate.toAdopt(from: candidates, routeID: progress.routeID.uuidString)
        activity = all.first { $0.id == adoptID }
        for other in all where other.id != adoptID {
            Task { await other.end(nil, dismissalPolicy: .immediate) }
        }
        if activity == nil {
            start(progress)
        } else {
            update(progress)
        }
    }

    func end(_ progress: RouteProgress) {
        writeWidget(progress, isActive: false)
        let content = ActivityContent(state: state(Self.finalProgress(progress)), staleDate: nil)
        let ending = activity.map { [$0] } ?? Activity<PlowRRouteAttributes>.activities
            .filter { $0.attributes.routeID == progress.routeID.uuidString }
        activity = nil
        let policy: ActivityUIDismissalPolicy = Self.endedLinger(offlineDemo: PlowRApp.isOfflineDemo)
            .map { .after(.now + $0) } ?? .immediate
        for activity in ending {
            Task { await activity.end(content, dismissalPolicy: policy) }
        }
    }

    /// How many seconds an ended route's Live Activity stays up, saying how
    /// the route ended; nil for none. None in an offline demo launch (the UI
    /// tests and the QA pre-pass, Debug only): when the time is up and the
    /// app isn't running, iOS launches it in the background to say so, with
    /// none of the launch's arguments. An unsigned build then opens iCloud
    /// and is ended, and a check that launched the app at that moment got
    /// that one and failed with "crashed".
    static func endedLinger(offlineDemo: Bool) -> TimeInterval? {
        offlineDemo ? nil : 30
    }

    /// What the Live Activity shows once the route is ended: "Route Complete"
    /// only when every stop was done; ended early, "Route ended · 3 of 10".
    /// It said "Route Complete", with every stop counted, either way.
    static func finalProgress(_ progress: RouteProgress) -> RouteProgress {
        var final = progress
        final.currentStopName = TodayRouteWidgetData.endedLine(completed: progress.completedStops,
                                                               total: progress.totalStops)
        final.currentStopAddress = ""
        final.currentStopNumber = min(progress.completedStops, progress.totalStops)
        return final
    }

    func clear() {
        activity = nil
        for activity in Activity<PlowRRouteAttributes>.activities {
            Task { await activity.end(nil, dismissalPolicy: .immediate) }
        }
        // Only a widget still claiming a route is active is stale; a finished
        // route's summary is left for the widget to show.
        if WidgetDataStore.read()?.isActive == true {
            WidgetDataStore.clear()
        }
    }

    private func state(_ p: RouteProgress) -> PlowRRouteAttributes.ContentState {
        PlowRRouteAttributes.ContentState(
            currentStopName: p.currentStopName,
            currentStopAddress: p.currentStopAddress,
            currentStopNumber: p.currentStopNumber,
            totalStops: p.totalStops,
            routeName: p.routeName
        )
    }

    private func writeWidget(_ p: RouteProgress, isActive: Bool) {
        WidgetDataStore.write(Self.widgetData(p, isActive: isActive))
    }

    /// What the widget is given for `p`. Once every stop is done there is no
    /// next stop: the widget showed "All stops complete" as the next client.
    /// Ended, the real count of stops done: it wrote every stop as done,
    /// and a route ended early read "Route Complete".
    static func widgetData(_ p: RouteProgress, isActive: Bool, now: Date = Date()) -> TodayRouteWidgetData {
        let working = isActive && p.completedStops < p.totalStops
        return TodayRouteWidgetData(
            routeName: p.routeName,
            totalStops: p.totalStops,
            completedStops: min(p.completedStops, p.totalStops),
            nextStopName: working ? p.currentStopName : "",
            nextStopAddress: working ? p.currentStopAddress : "",
            isActive: isActive,
            lastUpdated: now,
            currentStopID: working ? p.currentStopID : nil
        )
    }
}

/// A Live Activity as `resume` sees it, so the choice of which one to adopt can
/// be tested without ActivityKit.
nonisolated struct LiveActivityCandidate: Equatable {
    var id: String
    var routeID: String
    var isRunning: Bool

    /// Whether an activity in `state` must be replaced by a new one to keep
    /// showing the route: ended (the system's limit of about 8 hours),
    /// dismissed from the Lock Screen, or stale. Not one still pending.
    static func needsReplacing(_ state: ActivityState) -> Bool {
        switch state {
        case .active, .pending: false
        case .ended, .dismissed, .stale: true
        @unknown default: true
        }
    }

    /// The first still-running activity for `routeID`, or nil.
    static func toAdopt(from candidates: [LiveActivityCandidate], routeID: String) -> String? {
        candidates.first { $0.routeID == routeID && $0.isRunning }?.id
    }
}
