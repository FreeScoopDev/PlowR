import Foundation
import Observation
import SwiftData
import UserNotifications

/// Where a tapped notification or a visit link (`plowr://visit/<id>`) leads.
nonisolated enum AppDestination: Equatable, Sendable {
    /// The Clients tab with this client's page open.
    case client(UUID)
    /// The Documents tab, showing its Overdue filter.
    case overdueInvoices
    /// Home.
    case home
    /// The visit's sheet.
    case visit(UUID)

    /// What a tapped notification is about, from its identifier; nil for
    /// anything else, which just opens the app.
    static func forNotification(_ identifier: String) -> AppDestination? {
        if identifier.hasPrefix(FollowUpReminders.prefix) {
            return UUID(uuidString: String(identifier.dropFirst(FollowUpReminders.prefix.count))).map { .client($0) }
        }
        if identifier.hasPrefix(NotificationPlanner.overduePrefix) { return .overdueInvoices }
        if identifier == NotificationPlanner.weatherAlertID { return .home }
        return nil
    }
}

/// A destination, kept until it can be opened: at launch the sign-in check
/// answers after the tap arrives, a route in progress isn't covered or
/// navigated under (it opens when the route screen closes, if it's still
/// under an hour old), and one waits while a window of PlowR's own is up
/// (a visit opened before, a lead request). Decided by `decide` whenever
/// what it depends on changes (ContentView). A visit, and a "no longer
/// exists", show in `DestinationWindow`, over any sheet already open.
@MainActor
@Observable
final class IncomingDestinations {
    static let shared = IncomingDestinations()

    /// A destination kept longer than this (behind a route) is dropped.
    static let maxWait: TimeInterval = 3600

    struct Pending: Equatable {
        let id = UUID()
        let destination: AppDestination
        let receivedAt: Date
    }

    var pending: Pending?

    /// What MainTabView opens, set from ContentView once decided.
    var clientToOpen: Client?
    /// Show the Documents tab's Overdue filter (cleared once shown).
    var showOverdue = false

    func receive(_ destination: AppDestination, now: Date = .now) {
        pending = Pending(destination: destination, receivedAt: now)
    }

    /// What can't be opened, and why.
    enum Missing: Equatable {
        case visit, client

        var title: String {
            switch self {
            case .visit: "Visit Not Found"
            case .client: "Client Not Found"
            }
        }

        var message: String {
            switch self {
            case .visit: "This visit no longer exists. It may have been deleted on another device."
            case .client: "This client no longer exists."
            }
        }
    }

    enum Decision: Equatable {
        /// Not yet: the sign-in is being checked, setup is up, a route is
        /// running, or one of PlowR's own windows is up.
        case wait
        /// Nothing to open (and nothing to say): it goes.
        case drop
        case open(AppDestination)
        /// Gone, not this business's, or nowhere to open it: say so. A
        /// missing client still shows the Clients tab.
        case missing(Missing)
    }

    /// What to do with `pending` now. `exists` says whether a client or
    /// visit is the signed-in business's and still on file. `windowShowing`:
    /// `DestinationWindow` or `LeadRequestWindow` is up; what's decided now
    /// could only show behind it, so it waits for it to close.
    static func decide(_ pending: Pending, now: Date, role: String, isChecking: Bool, isSignedIn: Bool,
                       removalPending: Bool, showsTabs: Bool, routeActive: Bool, windowShowing: Bool,
                       exists: (AppDestination) -> Bool) -> Decision {
        if windowShowing { return .wait }
        let destination = pending.destination
        // A visit link that can't open here says so; a tap on a reminder
        // that can't just opens the app.
        let cannotOpen: Decision = if case .visit = destination { .missing(.visit) } else { .drop }
        if removalPending || role != UserRole.business { return cannotOpen }
        guard isSignedIn else { return isChecking ? .wait : cannotOpen }
        guard showsTabs, !routeActive else { return .wait }
        guard now.timeIntervalSince(pending.receivedAt) <= maxWait else { return .drop }
        switch destination {
        case .client:
            return exists(destination) ? .open(destination) : .missing(.client)
        case .visit:
            return exists(destination) ? .open(destination) : .missing(.visit)
        case .overdueInvoices, .home:
            return .open(destination)
        }
    }

    /// The signed-in business's client `id`, if still on file.
    static func client(_ id: UUID, operatorID: String, in context: ModelContext) -> Client? {
        let clients = (try? context.fetch(FetchDescriptor<Client>(predicate: #Predicate { $0.id == id }))) ?? []
        return clients.first { $0.operatorID == operatorID && !$0.isDeleted }
    }

    /// The signed-in business's visit `id`, if still on file (not deleted,
    /// nor held back by a Delete that Undo can still take back).
    static func visit(_ id: UUID, operatorID: String, in context: ModelContext) -> ScheduledVisit? {
        let visits = (try? context.fetch(FetchDescriptor<ScheduledVisit>(predicate: #Predicate { $0.id == id }))) ?? []
        return visits.first {
            $0.operatorID == operatorID && !$0.isGoneHere && !UndoCenter.shared.isPendingDeletion($0)
        }
    }
}

/// The notification delegate, set at launch (AppNotifications.start): a
/// tap opens what the notification is about, and PlowR's own show while
/// PlowR is in front.
final class NotificationTaps: NSObject, UNUserNotificationCenterDelegate {
    static let shared = NotificationTaps()

    /// How one of PlowR's notifications shows with PlowR in front; others not at all.
    nonisolated static func presentation(for identifier: String) -> UNNotificationPresentationOptions {
        NotificationPlanner.isPlowR(identifier) ? [.banner, .list, .sound] : []
    }

    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification,
                                            withCompletionHandler completionHandler:
                                            @escaping (UNNotificationPresentationOptions) -> Void) {
        completionHandler(Self.presentation(for: notification.request.identifier))
    }

    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter,
                                            didReceive response: UNNotificationResponse,
                                            withCompletionHandler completionHandler: @escaping () -> Void) {
        let destination = response.actionIdentifier == UNNotificationDefaultActionIdentifier
            ? AppDestination.forNotification(response.notification.request.identifier) : nil
        if let destination {
            MainActorNotice.run { IncomingDestinations.shared.receive(destination) }
        }
        completionHandler()
    }
}
