import SwiftUI

/// What VoiceOver reads for a visit row that opens the visit's sheet, the
/// same on every screen (Home, Schedule, Past Due, a client's page): one
/// button, read as its client, date and time.
enum VisitRowAccessibility {
    static func label(for visit: ScheduledVisit) -> String {
        label(client: visit.clientName, date: visit.scheduledDate)
    }

    static func label(client: String, date: Date) -> String {
        let day = date.formatted(.dateTime.weekday(.wide).month(.wide).day())
        let time = date.formatted(date: .omitted, time: .shortened)
        return "\(client.isEmpty ? "Visit" : client), \(day), \(time)"
    }
}

extension View {
    /// On a visit row's Button: read as one button, client, date, time,
    /// and that it opens the visit. The label replaces the row's own text;
    /// a status, when the row shows one, is its value.
    func visitRowAccessibility(_ visit: ScheduledVisit, status: String? = nil) -> some View {
        accessibilityLabel(VisitRowAccessibility.label(for: visit))
            .accessibilityValue(status ?? "")
            .accessibilityHint("Opens the visit")
    }
}
