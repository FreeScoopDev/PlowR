import Foundation
import UserNotifications

/// Reminders to follow up on quotes with no reply (Pipeline.followUpDates):
/// one notification per client, at 9 AM on the day the quote has waited
/// long enough. Put in place with the overdue reminders by
/// `NotificationPlanner`, which replaces them as a set from what's on file.
enum FollowUpReminders {
    nonisolated static let prefix = "follow_up_"

    /// The notifications for `dates`.
    static func requests(_ dates: [(client: Client, date: Date)], calendar: Calendar = .current)
        -> [UNNotificationRequest] {
        dates.map { client, date in
            let content = UNMutableNotificationContent()
            content.title = "Follow Up with \(client.name)"
            content.body = "No reply to your proposal in \(Pipeline.followUpDays) days."
            content.sound = .default
            let when = calendar.dateComponents([.year, .month, .day, .hour, .minute], from: date)
            return UNNotificationRequest(identifier: prefix + client.id.uuidString, content: content,
                                         trigger: UNCalendarNotificationTrigger(dateMatching: when, repeats: false))
        }
    }
}
