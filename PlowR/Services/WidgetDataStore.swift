import Foundation
import WidgetKit

/// Today's route as the home-screen widget shows it: written by the app into
/// the shared app group, read by the PlowRWidgets extension. This file is
/// compiled into both targets, so they can't disagree about the fields. The
/// widget used to declare its own copy, and renaming a field here would have
/// turned it into "No Active Route" with nothing to catch it.
///
/// `nonisolated`: plain values, read by the widget's timeline provider.
nonisolated struct TodayRouteWidgetData: Codable, Equatable {
    var routeName: String = ""
    var totalStops: Int = 0
    var completedStops: Int = 0
    /// The current stop's client: the one being driven to or worked at, not
    /// the one after. Kept under this name so data already written reads.
    var nextStopName: String = ""
    var nextStopAddress: String = ""
    var isActive: Bool = false
    var lastUpdated: Date = .distantPast
    /// The stop the widget shows. Optional, so data an older version wrote
    /// still reads.
    var currentStopID: UUID?

    /// The stop Control Center's Complete Stop shows and completes, with its
    /// client's name: the current stop, while a route is in progress. None
    /// once every stop is done. One value, so the name shown and the stop
    /// completed can't disagree.
    var shownStop: (id: UUID, name: String)? {
        guard isActive, let currentStopID else { return nil }
        return (currentStopID, nextStopName)
    }

    /// The route was ended with every stop done.
    var isComplete: Bool { !isActive && completedStops == totalStops && totalStops > 0 }
    /// The route was ended with stops left. Data written by 1.10 and earlier counted
    /// every stop as done when a route ended, so it reads as complete.
    var isEndedEarly: Bool { !isActive && totalStops > 0 && completedStops < totalStops }

    /// "Route Complete" when every stop was done, else "Route ended · 3 of 10".
    /// Shared by the widget and the Live Activity's final state.
    static func endedLine(completed: Int, total: Int) -> String {
        completed >= total ? "Route Complete" : "Route ended · \(max(0, completed)) of \(total)"
    }
    var progress: Double { totalStops > 0 ? min(1, Double(completedStops) / Double(totalStops)) : 0 }

    /// "Stop 4 of 8", or once every stop is done, "All 8 stops done". After the
    /// last stop it read "Stop 9 of 8" until the route was ended.
    var stopLine: String {
        if totalStops == 0 { return "No stops" }
        if completedStops >= totalStops { return "All \(totalStops) stops done" }
        return "Stop \(completedStops + 1) of \(totalStops)"
    }
}

enum WidgetDataStore {
    static let suiteName = "group.com.Scoops.PlowR"
    static let key = "todayRoute"
    /// The widget's kind. The widget declares itself with it and the app
    /// reloads it by it, so the two can't drift apart.
    static let widgetKind = "PlowRTodayRoute"
    /// Control Center's Complete Stop, which shows the current stop and
    /// completes the one it shows: reloaded with the widget, or it would
    /// show, and complete, a stop the route has moved past.
    static let controlKind = "com.Scoops.PlowR.CompleteStop"

    static func write(_ data: TodayRouteWidgetData) {
        if let encoded = try? JSONEncoder().encode(data) {
            UserDefaults(suiteName: suiteName)?.set(encoded, forKey: key)
        }
        reload()
    }

    private static func reload() {
        WidgetCenter.shared.reloadTimelines(ofKind: widgetKind)
        ControlCenter.shared.reloadControls(ofKind: controlKind)
    }

    static func read() -> TodayRouteWidgetData? {
        guard let data = UserDefaults(suiteName: suiteName)?.data(forKey: key) else { return nil }
        return try? JSONDecoder().decode(TodayRouteWidgetData.self, from: data)
    }

    static func clear() {
        UserDefaults(suiteName: suiteName)?.removeObject(forKey: key)
        reload()
    }
}
