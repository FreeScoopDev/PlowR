import CoreData
import Foundation
import SwiftData
import UIKit
import UserNotifications

/// PlowR's pending notifications as iOS holds them. A protocol so a test can
/// check a rebuild without scheduling anything real.
protocol NotificationScheduling: AnyObject {
    /// The identifiers of every pending request, PlowR's own or not.
    func pendingIdentifiers() async -> [String]
    func removePending(_ identifiers: [String])
    /// The identifiers of what's in Notification Center now.
    func deliveredIdentifiers() async -> [String]
    func removeDelivered(_ identifiers: [String])
    func schedule(_ request: UNNotificationRequest) async
    /// Notifications are allowed (asked only from setup and Get Started).
    func canNotify() async -> Bool
}

extension UNUserNotificationCenter: NotificationScheduling {
    func pendingIdentifiers() async -> [String] {
        await pendingNotificationRequests().map(\.identifier)
    }

    func removePending(_ identifiers: [String]) {
        removePendingNotificationRequests(withIdentifiers: identifiers)
    }

    func deliveredIdentifiers() async -> [String] {
        await deliveredNotifications().map(\.request.identifier)
    }

    func removeDelivered(_ identifiers: [String]) {
        removeDeliveredNotifications(withIdentifiers: identifiers)
    }

    func schedule(_ request: UNNotificationRequest) async {
        try? await add(request)
    }

    func canNotify() async -> Bool {
        switch await notificationSettings().authorizationStatus {
        case .authorized, .provisional, .ephemeral: true
        default: false
        }
    }
}

/// The follow-up and overdue reminders, worked out afresh from what's on
/// file for the signed-in business and put in place as a set (`rebuild`):
/// what's pending is never older than the last rebuild, so an invoice paid
/// since isn't counted and one that falls due while PlowR is closed is.
/// The weather alert isn't the planner's: the forecast feeds it
/// (`NotificationService.scheduleWeatherAlert`), and a rebuild leaves it.
enum NotificationPlanner {
    /// Mornings ahead that get an overdue reminder of their own.
    static let overdueMorningCount = 7
    /// What PlowR keeps pending at most: iOS keeps only 64 per app.
    static let pendingBudget = 60
    /// The hour of the overdue reminders (and of the follow-ups, Pipeline).
    static let overdueHour = 9
    nonisolated static let overduePrefix = "overdue_"
    /// The repeating reminder before this planner: removed at the first rebuild.
    nonisolated static let legacyOverdueID = "overdue_invoices"
    nonisolated static let weatherAlertID = "weather_alert"

    /// Whether the planner owns `identifier`: a rebuild removes it unless
    /// it's still wanted. The weather alert is not the planner's.
    nonisolated static func isPlanned(_ identifier: String) -> Bool {
        identifier.hasPrefix(FollowUpReminders.prefix) || identifier.hasPrefix(overduePrefix)
    }

    /// Whether `identifier` is one of PlowR's, planned or the weather alert.
    nonisolated static func isPlowR(_ identifier: String) -> Bool {
        isPlanned(identifier) || identifier == weatherAlertID
    }

    // MARK: - Overdue

    /// One morning's overdue reminder.
    struct OverdueMorning: Equatable {
        let date: Date
        let count: Int
        let identifier: String
    }

    /// The next `overdueMorningCount` mornings at 9 AM after `now`, each with
    /// how many of `operatorID`'s invoices will be overdue then
    /// (`Proposal.invoiceStatus(now:)` with that morning as now); only those
    /// with any. Paid, void and draft invoices are never overdue; a deleted
    /// one isn't counted.
    static func overdueMornings(_ proposals: [Proposal], operatorID: String, now: Date,
                                calendar: Calendar = .current) -> [OverdueMorning] {
        guard !operatorID.isEmpty else { return [] }
        let invoices = proposals.filter { $0.operatorID == operatorID && $0.isInvoice && !$0.isDeleted }
        let today = calendar.startOfDay(for: now)
        var mornings: [Date] = []
        var offset = 0
        while mornings.count < overdueMorningCount, offset <= overdueMorningCount {
            if let day = calendar.date(byAdding: .day, value: offset, to: today),
               let morning = calendar.date(bySettingHour: overdueHour, minute: 0, second: 0, of: day),
               morning > now {
                mornings.append(morning)
            }
            offset += 1
        }
        return mornings.compactMap { morning in
            let count = invoices.filter { $0.invoiceStatus(now: morning, calendar: calendar) == .overdue }.count
            guard count > 0 else { return nil }
            return OverdueMorning(date: morning, count: count, identifier: overdueIdentifier(for: morning, calendar: calendar))
        }
    }

    /// `overdue_2026-12-03`: the day it's for.
    static func overdueIdentifier(for morning: Date, calendar: Calendar = .current) -> String {
        let day = calendar.dateComponents([.year, .month, .day], from: morning)
        return overduePrefix + String(format: "%04d-%02d-%02d", day.year ?? 0, day.month ?? 0, day.day ?? 0)
    }

    /// A one-off notification for each morning.
    static func overdueRequests(_ mornings: [OverdueMorning], calendar: Calendar = .current) -> [UNNotificationRequest] {
        mornings.map { morning in
            let content = UNMutableNotificationContent()
            content.title = "Overdue Invoices"
            content.body = NotificationService.overdueBody(count: morning.count)
            content.sound = .default
            let when = calendar.dateComponents([.year, .month, .day, .hour, .minute], from: morning.date)
            return UNNotificationRequest(identifier: morning.identifier, content: content,
                                         trigger: UNCalendarNotificationTrigger(dateMatching: when, repeats: false))
        }
    }

    // MARK: - The set

    /// Everything wanted, within `pendingBudget`: every overdue morning, a
    /// place kept for the weather alert, and the soonest follow-ups (one
    /// per client) in the rest.
    static func requests(followUps: [(client: Client, date: Date)], overdue: [OverdueMorning],
                         calendar: Calendar = .current) -> [UNNotificationRequest] {
        let room = max(0, pendingBudget - overdue.count - 1)
        var seen: Set<UUID> = []
        let soonest = followUps.sorted { $0.date < $1.date }.filter { seen.insert($0.client.id).inserted }
        return overdueRequests(overdue, calendar: calendar)
            + FollowUpReminders.requests(Array(soonest.prefix(room)), calendar: calendar)
    }

    /// What `operatorID`'s business wants pending now (none when empty).
    static func wanted(operatorID: String, in context: ModelContext, now: Date = .now,
                       calendar: Calendar = .current) -> [UNNotificationRequest] {
        guard !operatorID.isEmpty else { return [] }
        // Only this business's: during an iCloud import this runs every few
        // seconds on the main thread. Route stops carry no business, but a
        // stop counts only for its own client, so another's never matter.
        let clients = ((try? context.fetch(FetchDescriptor<Client>(
            predicate: #Predicate { $0.operatorID == operatorID }))) ?? []).filter { !$0.isDeleted }
        // Sample clients (SampleData.isSample) never send a reminder.
        let sample = Set(clients.filter { SampleData.isSample($0) }.map(\.id.uuidString))
        let real = clients.filter { !SampleData.isSample($0) }
        let proposals = (try? context.fetch(FetchDescriptor<Proposal>(
            predicate: #Predicate { $0.operatorID == operatorID }))) ?? []
        let records = (try? context.fetch(FetchDescriptor<ServiceRecord>(
            predicate: #Predicate { $0.operatorID == operatorID }))) ?? []
        let visits = (try? context.fetch(FetchDescriptor<ScheduledVisit>(
            predicate: #Predicate { $0.operatorID == operatorID }))) ?? []
        let stops = (try? context.fetch(FetchDescriptor<RouteStop>())) ?? []
        let facts = Pipeline.Facts(documents: proposals, records: records, visits: visits, stops: stops)
        let entries = Pipeline.entries(real, operatorID: operatorID, facts: facts, now: now)
        return requests(followUps: Pipeline.followUpDates(entries, now: now, calendar: calendar),
                        overdue: overdueMornings(proposals.filter { !sample.contains($0.clientID) },
                                                 operatorID: operatorID, now: now, calendar: calendar),
                        calendar: calendar)
    }

    /// The planner's pending requests that aren't wanted any more. A wanted
    /// one is added whether or not it's pending: adding replaces a request
    /// with the same identifier, so its count and time are always fresh.
    static func stale(pending: [String], wanted: [UNNotificationRequest]) -> [String] {
        let keep = Set(wanted.map(\.identifier))
        return pending.filter { isPlanned($0) && !keep.contains($0) }
    }

    /// Puts `wanted` in place of the planner's pending requests on `center`.
    /// Nothing is added when notifications aren't allowed; everything the
    /// planner had pending goes then too. Other requests (the weather alert)
    /// are left. `signedOut` (no business: signed out, another role, data
    /// being removed): the planner's delivered ones go from Notification
    /// Center too, since they name clients.
    static func apply(_ wanted: [UNNotificationRequest], signedOut: Bool = false,
                      to center: any NotificationScheduling) async {
        let allowed = await center.canNotify()
        let wanted = allowed ? wanted : []
        let pending = await center.pendingIdentifiers()
        center.removePending(stale(pending: pending, wanted: wanted))
        if signedOut {
            center.removeDelivered(await center.deliveredIdentifiers().filter { isPlanned($0) })
        }
        for request in wanted { await center.schedule(request) }
    }
}

/// When the planner runs: the app becoming active or going to the
/// background, a business signing in or out, and iCloud bringing changes
/// (at most once every few seconds). Rebuilds run one after another, never
/// interleaved, so the last one's set is what stays.
/// Also sets the notification delegate (`NotificationTaps`) at launch.
final class AppNotifications {
    static let shared = AppNotifications()

    /// Waited after iCloud's last change before rebuilding.
    static let remoteChangeDelay: Duration = .seconds(3)

    private var context: ModelContext?
    private var center: (any NotificationScheduling)?
    /// Whose reminders, from the last `rebuild(for:)`; nil until the
    /// sign-in check has answered.
    private var operatorID: String?
    private var running: Task<Void, Never>?
    private var debounce: Task<Void, Never>?
    private var observer: NSObjectProtocol?

    /// Before launch finishes (PlowRApp.init): taps on a notification are
    /// told to the delegate set here, and iCloud's changes are followed.
    func start(context: ModelContext, center: UNUserNotificationCenter = .current(),
               notices: NotificationCenter = .default) {
        center.delegate = NotificationTaps.shared
        self.context = context
        self.center = center
        // Never making the poster wait (MainActorNotice).
        observer = notices.addObserver(forName: .NSPersistentStoreRemoteChange, object: nil, queue: nil) { _ in
            MainActorNotice.run { AppNotifications.shared.remoteChange() }
        }
    }

    /// Rebuilds for whoever `auth` says is signed in. While the sign-in is
    /// still being checked nothing changes: an empty ID then isn't signed out.
    /// `role`: the stored role, unless a role change passes the new one.
    func rebuild(for auth: AuthManager, role: String? = UserDefaults.standard.string(forKey: UserRole.key)) {
        guard let operatorID = Self.operatorID(
            isChecking: auth.isChecking, isSignedIn: auth.isSignedIn, userID: auth.userID,
            role: role, removalPending: DeviceSync.isRemovalPending()) else { return }
        self.operatorID = operatorID
        enqueue()
    }

    /// Tests: plans into `center` from `context`, with no delegate and no
    /// iCloud notices.
    func use(context: ModelContext, center: any NotificationScheduling) {
        self.context = context
        self.center = center
    }

    /// Returns once the rebuilds asked for so far are done (tests).
    func finished() async { await running?.value }

    /// Whose reminders a rebuild makes: nil while the sign-in is still being
    /// checked (nothing changes), empty where no business is signed in here
    /// (signed out, another role, data being removed: the planner's go).
    nonisolated static func operatorID(isChecking: Bool, isSignedIn: Bool, userID: String, role: String?,
                                       removalPending: Bool) -> String? {
        if isChecking { return nil }
        return isSignedIn && role == UserRole.business && !removalPending ? userID : ""
    }

    private func remoteChange() {
        guard debounce == nil else { return }
        debounce = Task { [weak self] in
            try? await Task.sleep(for: Self.remoteChangeDelay)
            self?.debounce = nil
            self?.enqueue()
        }
    }

    private func enqueue() {
        guard let context, let center, let operatorID else { return }
        let previous = running
        // Going to the background: iOS is asked for the moment it takes.
        let app = UIApplication.shared
        let assertion = app.beginBackgroundTask(withName: "PlowR reminders")
        running = Task {
            await previous?.value
            let wanted = NotificationPlanner.wanted(operatorID: operatorID, in: context)
            await NotificationPlanner.apply(wanted, signedOut: operatorID.isEmpty, to: center)
            if assertion != .invalid { app.endBackgroundTask(assertion) }
        }
    }
}
