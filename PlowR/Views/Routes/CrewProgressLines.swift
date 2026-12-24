import Combine
import SwiftUI

/// Where helpers are on a route, for its row and its page. Whoever shows them
/// reads `lines` again each `minute`, and shows nothing at all when there are
/// none: a position gets old, and a run left running is no longer said.
struct CrewProgressLines: View {
    let lines: [String]

    static let minute = Timer.publish(every: 60, on: .main, in: .common).autoconnect()

    /// Now, if later than `checked`: a run may have come since.
    static func lines(for routeID: UUID, checked: Date) -> [String] {
        CrewProgress.lines(for: routeID, CrewSync.shared.helperRuns, at: max(checked, .now))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            ForEach(lines, id: \.self) { Text($0) }
        }
    }
}

/// The card on a route's page: gone with its last line.
struct CrewProgressSection: View {
    let routeID: UUID
    @State private var checked = Date.now

    var body: some View {
        let lines = CrewProgressLines.lines(for: routeID, checked: checked)
        if !lines.isEmpty {
            Section {
                Label {
                    CrewProgressLines(lines: lines).foregroundStyle(PlowRColor.ink)
                } icon: {
                    Image(systemName: "person.2").foregroundStyle(PlowRColor.brand)
                }
                .onReceive(CrewProgressLines.minute) { checked = $0 }
            }
            .listRowBackground(PlowRColor.surface)
        }
    }
}
