import SwiftUI

/// Where helpers are on a route, for its row and its page. While on screen it
/// moves `checked` each minute, for whoever shows it to read `lines` again: a
/// position gets old, and a run left running is no longer said. With no lines
/// it isn't shown at all, and nothing is scheduled.
struct CrewProgressLines: View {
    let lines: [String]
    @Binding var checked: Date

    /// Now, if later than `checked`: a run may have come since.
    static func lines(for routeID: UUID, checked: Date) -> [String] {
        CrewProgress.lines(for: routeID, CrewSync.shared.helperRuns, at: max(checked, .now))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            ForEach(lines, id: \.self) { Text($0) }
        }
        .task {
            // Back on screen, what it last said may be old.
            checked = .now
            // Gone from the screen, the sleep throws, and that ends it.
            while (try? await Task.sleep(for: .seconds(60))) != nil { checked = .now }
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
                    CrewProgressLines(lines: lines, checked: $checked).foregroundStyle(PlowRColor.ink)
                } icon: {
                    Image(systemName: "person.2").foregroundStyle(PlowRColor.brand)
                }
            }
            .listRowBackground(PlowRColor.surface)
        }
    }
}
