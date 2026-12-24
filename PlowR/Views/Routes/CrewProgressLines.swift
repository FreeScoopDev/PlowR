import SwiftUI

/// Where helpers are on a route, for its row and its page: nothing at all with
/// nothing to say. Read again each minute, as a position gets old.
struct CrewProgressLines: View {
    let routeID: UUID

    static func hasAny(for routeID: UUID) -> Bool {
        !CrewProgress.lines(for: routeID, CrewSync.shared.helperRuns, at: .now).isEmpty
    }

    var body: some View {
        if Self.hasAny(for: routeID) {
            let runs = CrewSync.shared.helperRuns
            TimelineView(.everyMinute) { timeline in
                VStack(alignment: .leading, spacing: 2) {
                    // Now, if later: the schedule says when the minute began.
                    ForEach(CrewProgress.lines(for: routeID, runs, at: max(timeline.date, .now)), id: \.self) { Text($0) }
                }
            }
        }
    }
}
