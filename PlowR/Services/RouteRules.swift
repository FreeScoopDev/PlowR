import CoreLocation
import Foundation

/// A route still running long after it started: left running by mistake, or
/// a long night that really did go on. Either way the route screen asks before
/// anything more is completed, so a stop's timer never counts hours of a
/// phone sitting on the dash as service time. Joe's call (2026-11-30): ask
/// after 12 hours, always let the driver carry on, never end a route by itself.
nonisolated enum LongRun {
    /// How long after the run started (or after the driver last said
    /// Continue) the route screen asks.
    static let askAfter: TimeInterval = 12 * 60 * 60

    /// Whether to ask now: more than `askAfter` since the run started, or
    /// since the driver last answered Continue. A run whose start isn't
    /// known is never asked about.
    static func needsAsking(runStartedAt: Date?, continuedAt: Date?, now: Date) -> Bool {
        guard let runStartedAt else { return false }
        let since = max(runStartedAt, continuedAt ?? runStartedAt)
        return now.timeIntervalSince(since) > askAfter
    }

    /// "Tuesday 10:00 PM": when the run started, as the question says it.
    static func startText(_ date: Date) -> String {
        date.formatted(.dateTime.weekday(.wide).hour().minute())
    }

    /// The question on the route screen.
    static func question(runStartedAt: Date) -> String {
        "This route started \(startText(runStartedAt)). Continue it or end it?"
    }

    /// What Siri says while the question is open: nothing was completed.
    static func siriReply(runStartedAt: Date?) -> String {
        let started = runStartedAt.map { "This route started \(startText($0)). " } ?? ""
        return started + "Open PlowR to continue it or end it. No stop was marked complete."
    }
}

/// When the route screen works out the "min away" number again while it's in
/// front: at most every `interval`, and only once the phone has moved
/// `distance` since the last one. Each estimate is a request to Apple's
/// directions service, and the screen redraws on every GPS fix.
nonisolated enum ETARefresh {
    static let interval: TimeInterval = 90
    static let distance: CLLocationDistance = 300

    /// Whether to ask again now. `lastAt`/`lastFrom`: when and where the
    /// stop's last estimate was asked for. Before there is one (no fix yet),
    /// not: the screen asks for a stop's first estimate itself, when the stop
    /// becomes current or the first fix arrives. In the background
    /// (`isActive` false), never.
    static func isDue(lastAt: Date?, lastFrom: CLLocation?, now: Date, location: CLLocation?,
                      isActive: Bool) -> Bool {
        guard isActive, let location, let lastAt, let lastFrom else { return false }
        return now.timeIntervalSince(lastAt) >= interval && location.distance(from: lastFrom) >= distance
    }
}

/// When finishing a route counts towards asking for an App Store review: a
/// route of `minimumStops` or more that really ended, every stop completed,
/// passed or marked can't-service, and once per run. Opening the recap with
/// End Route tapped by mistake, or going Back, used to count and ask.
nonisolated enum ReviewPrompt {
    static let minimumStops = 5
    /// Finished routes counted before asking.
    static let askAfterRoutes = 2

    static func counts(stopCount: Int, allStopsDone: Bool, runID: UUID?, lastCountedRunID: String) -> Bool {
        guard let runID, stopCount >= minimumStops, allStopsDone else { return false }
        return runID.uuidString != lastCountedRunID
    }
}
