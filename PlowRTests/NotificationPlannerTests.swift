import Testing
import Foundation
import SwiftData
import UserNotifications
@testable import PlowR

/// Stands in for the notification centre: tests never schedule anything real.
@MainActor
final class FakeNotificationCenter: NotificationScheduling {
    var pending: [String]
    /// What's in Notification Center.
    var delivered: [String]
    var allowed: Bool
    private(set) var removed: [String] = []
    private(set) var added: [String] = []

    init(pending: [String], delivered: [String] = [], allowed: Bool = true) {
        self.pending = pending
        self.delivered = delivered
        self.allowed = allowed
    }

    func pendingIdentifiers() async -> [String] { pending }

    func deliveredIdentifiers() async -> [String] { delivered }

    func removeDelivered(_ identifiers: [String]) {
        delivered.removeAll { identifiers.contains($0) }
    }

    func removePending(_ identifiers: [String]) {
        removed += identifiers
        pending.removeAll { identifiers.contains($0) }
    }

    func schedule(_ request: UNNotificationRequest) async {
        added.append(request.identifier)
        if !pending.contains(request.identifier) { pending.append(request.identifier) }
    }

    func canNotify() async -> Bool { allowed }
}

@MainActor
struct NotificationPlannerTests {
    private let calendar: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "America/New_York") ?? .gmt
        return calendar
    }()

    private func date(_ day: Int, hour: Int = 12, month: Int = 12) throws -> Date {
        try #require(calendar.date(from: DateComponents(year: 2026, month: month, day: day, hour: hour)))
    }

    private func invoice(due: Date?, sent: Bool = true, paid: Bool = false, void: Bool = false,
                         operatorID: String = "op") -> Proposal {
        let client = Client(name: "Pat", phone: "", address: "", operatorID: operatorID)
        let proposal = Proposal(operatorID: operatorID, client: client)
        proposal.invoiceNumber = "INV-\(Int.random(in: 1...99_999))"
        proposal.invoiceDueDate = due
        proposal.invoiceSentAt = sent ? due?.addingTimeInterval(-7 * 86_400) : nil
        proposal.invoicePaidAt = paid ? due : nil
        proposal.voidedAt = void ? due : nil
        return proposal
    }

    // MARK: - The overdue day list

    // Tuesday 1 Dec, 2 PM: today's 9 AM has passed, so the seven mornings
    // are 2-8 Dec. One invoice is overdue all week; one falls due on the
    // 4th and counts from the 5th, its first overdue morning; paid, void,
    // draft and another business's never count.
    @Test func eachMorningCountsWhatWillBeOverdueThen() throws {
        let now = try date(1, hour: 14)
        let proposals = [
            invoice(due: try date(25, month: 11)),
            invoice(due: try date(4)),
            invoice(due: try date(20, month: 11), paid: true),
            invoice(due: try date(20, month: 11), void: true),
            invoice(due: try date(20, month: 11), sent: false),
            invoice(due: try date(20, month: 11), operatorID: "someone else"),
        ]
        let mornings = NotificationPlanner.overdueMornings(proposals, operatorID: "op", now: now, calendar: calendar)
        let ids = mornings.map(\.identifier)
        let counts = mornings.map(\.count)
        #expect(ids == ["overdue_2026-12-02", "overdue_2026-12-03", "overdue_2026-12-04", "overdue_2026-12-05",
                        "overdue_2026-12-06", "overdue_2026-12-07", "overdue_2026-12-08"])
        #expect(counts == [1, 1, 1, 2, 2, 2, 2])
        let first = try #require(mornings.first)
        let nineOnTheSecond = try date(2, hour: 9)
        #expect(first.date == nineOnTheSecond)
    }

    // Before 9 AM, this morning is the first of the seven.
    @Test func beforeNineThisMorningIsTheFirst() throws {
        let now = try date(1, hour: 8)
        let proposals = [invoice(due: try date(25, month: 11))]
        let mornings = NotificationPlanner.overdueMornings(proposals, operatorID: "op", now: now, calendar: calendar)
        #expect(mornings.count == NotificationPlanner.overdueMorningCount)
        #expect(mornings.first?.identifier == "overdue_2026-12-01")
        #expect(mornings.last?.identifier == "overdue_2026-12-07")
    }

    // Nothing due in the week (or due later): no reminder at all, never a
    // "0 invoices past due".
    @Test func nothingDueMeansNoMornings() throws {
        let now = try date(1, hour: 14)
        let later = invoice(due: try date(20))
        let draft = invoice(due: try date(20, month: 11), sent: false)
        let none = NotificationPlanner.overdueMornings([later, draft], operatorID: "op", now: now, calendar: calendar)
        #expect(none.isEmpty)
        let signedOut = NotificationPlanner.overdueMornings([invoice(due: try date(20, month: 11))], operatorID: "",
                                                            now: now, calendar: calendar)
        #expect(signedOut.isEmpty)
    }

    // A one-off notification at 9 AM on its day, saying the count.
    @Test func eachMorningIsAOneOffAtNine() throws {
        let morning = NotificationPlanner.OverdueMorning(date: try date(3, hour: 9), count: 2,
                                                         identifier: "overdue_2026-12-03")
        let request = try #require(NotificationPlanner.overdueRequests([morning], calendar: calendar).first)
        let trigger = try #require(request.trigger as? UNCalendarNotificationTrigger)
        #expect(!trigger.repeats)
        #expect(trigger.dateComponents.day == 3)
        #expect(trigger.dateComponents.hour == 9)
        #expect(trigger.dateComponents.minute == 0)
        #expect(request.identifier == "overdue_2026-12-03")
        #expect(request.content.body == "2 invoices past due — follow up in PlowR.")
    }

    // MARK: - The budget

    // Seven overdue mornings, a place for the weather alert, and the 52
    // soonest follow-ups: 60 at most, one per client.
    @Test func followUpsFillOnlyTheRestOfTheBudget() throws {
        let start = try date(2, hour: 9)
        var followUps: [(client: Client, date: Date)] = (0..<100).map { index in
            (Client(name: "C\(index)", phone: "", address: "", operatorID: "op"),
             start.addingTimeInterval(Double(99 - index) * 3600))
        }
        let repeated = try #require(followUps.first)
        followUps.append((repeated.client, start))         // the same client twice
        let overdue = (0..<7).map {
            NotificationPlanner.OverdueMorning(date: start, count: 1, identifier: "overdue_\($0)")
        }
        let requests = NotificationPlanner.requests(followUps: followUps, overdue: overdue, calendar: calendar)
        let followUpIDs = requests.map(\.identifier).filter { $0.hasPrefix(FollowUpReminders.prefix) }
        #expect(requests.count == NotificationPlanner.pendingBudget - 1)
        #expect(followUpIDs.count == 52)
        #expect(Set(followUpIDs).count == followUpIDs.count)
        // The soonest: C99 (and C0, listed twice, once as soonest) first,
        // down to C49; C47 and later wait.
        let c99 = try #require(followUps.first { $0.client.name == "C99" }).client
        let c47 = try #require(followUps.first { $0.client.name == "C47" }).client
        #expect(followUpIDs.contains(FollowUpReminders.prefix + c99.id.uuidString))
        #expect(!followUpIDs.contains(FollowUpReminders.prefix + c47.id.uuidString))
    }

    // MARK: - The rebuild

    // Only the planner's own identifiers go: the weather alert and anything
    // else stay; the old repeating reminder goes at the first rebuild.
    @Test func aRebuildReplacesOnlyPlowRsPlannedRequests() async throws {
        let client = Client(name: "Pat", phone: "", address: "", operatorID: "op")
        let center = FakeNotificationCenter(pending: [
            "weather_alert", "overdue_invoices", "overdue_2026-11-30", "follow_up_gone", "someone_elses",
        ])
        let wanted = NotificationPlanner.requests(
            followUps: [(client, try date(3, hour: 9))],
            overdue: [NotificationPlanner.OverdueMorning(date: try date(2, hour: 9), count: 1,
                                                         identifier: "overdue_2026-12-02")],
            calendar: calendar)
        await NotificationPlanner.apply(wanted, to: center)
        let removed = Set(center.removed)
        let pending = Set(center.pending)
        #expect(removed == ["overdue_invoices", "overdue_2026-11-30", "follow_up_gone"])
        #expect(pending == ["weather_alert", "someone_elses", "overdue_2026-12-02",
                            FollowUpReminders.prefix + client.id.uuidString])
        // Run again: nothing more removed, the same set re-added in place.
        await NotificationPlanner.apply(wanted, to: center)
        #expect(Set(center.pending) == pending)
        #expect(center.removed.count == 3)
    }

    // Notifications not allowed (or signed out: nothing wanted): the
    // planner's requests go and none are added; the weather alert stays.
    @Test func notAllowedRemovesThePlannersAndAddsNone() async throws {
        let center = FakeNotificationCenter(pending: ["weather_alert", "overdue_2026-12-02", "follow_up_x"],
                                            allowed: false)
        let wanted = NotificationPlanner.overdueRequests(
            [NotificationPlanner.OverdueMorning(date: try date(2, hour: 9), count: 1, identifier: "overdue_2026-12-02")],
            calendar: calendar)
        await NotificationPlanner.apply(wanted, to: center)
        #expect(center.added.isEmpty)
        #expect(center.pending == ["weather_alert"])

        let signedOut = FakeNotificationCenter(pending: ["weather_alert", "follow_up_x"])
        await NotificationPlanner.apply([], to: signedOut)
        #expect(signedOut.pending == ["weather_alert"])
    }

    // No business here (signed out, a business switch): what's already in
    // Notification Center goes too, since it names clients; the weather
    // alert and others' stay. Signed in, nothing delivered is touched.
    @Test func signedOutAlsoClearsDeliveredReminders() async {
        let delivered = ["weather_alert", "follow_up_x", "overdue_2026-12-02", "overdue_invoices", "someone_elses"]
        let signedIn = FakeNotificationCenter(pending: [], delivered: delivered)
        await NotificationPlanner.apply([], to: signedIn)
        #expect(signedIn.delivered == delivered)

        let signedOut = FakeNotificationCenter(pending: ["weather_alert", "follow_up_x"], delivered: delivered)
        await NotificationPlanner.apply([], signedOut: true, to: signedOut)
        #expect(signedOut.delivered == ["weather_alert", "someone_elses"])
        #expect(signedOut.pending == ["weather_alert"])
    }

    // Whose reminders a rebuild makes: nobody's (all go) unless a business
    // is signed in here; nothing at all while the sign-in is being checked.
    @Test func aRebuildIsForTheSignedInBusinessOnly() {
        let business = UserRole.business
        let signedIn = AppNotifications.operatorID(isChecking: false, isSignedIn: true, userID: "op",
                                                   role: business, removalPending: false)
        let checking = AppNotifications.operatorID(isChecking: true, isSignedIn: false, userID: "",
                                                   role: business, removalPending: false)
        let signedOut = AppNotifications.operatorID(isChecking: false, isSignedIn: false, userID: "",
                                                    role: business, removalPending: false)
        let clientRole = AppNotifications.operatorID(isChecking: false, isSignedIn: true, userID: "op",
                                                     role: UserRole.client, removalPending: false)
        let noRole = AppNotifications.operatorID(isChecking: false, isSignedIn: true, userID: "op",
                                                 role: nil, removalPending: false)
        let removing = AppNotifications.operatorID(isChecking: false, isSignedIn: true, userID: "op",
                                                   role: business, removalPending: true)
        #expect(signedIn == "op")
        #expect(checking == nil)
        #expect(signedOut == "")
        #expect(clientRole == "")
        #expect(noRole == "")
        #expect(removing == "")
    }

    // From the store: this business's quote waiting for an answer and its
    // overdue invoice; a deleted client and another business's never.
    @Test func wantedIsThisBusinesssOnlyAndLeavesOutDeletedClients() throws {
        let container = try ModelContainer(for: Schema(PlowRApp.models),
                                           configurations: ModelConfiguration(isStoredInMemoryOnly: true,
                                                                              cloudKitDatabase: .none))
        container.mainContext.autosaveEnabled = false   // see ActiveRouteStoreTests.Harness
        let context = container.mainContext
        let now = try date(1, hour: 14)
        func quoted(_ name: String, operatorID: String = "op") -> Client {
            let client = Client(name: name, phone: "", address: "", operatorID: operatorID)
            client.lastMessageSentAt = now.addingTimeInterval(-7 * 86_400)
            context.insert(client)
            context.insert(Proposal(operatorID: operatorID, client: client))
            return client
        }
        let kept = quoted("Kept")
        let deleted = quoted("Deleted")
        let others = quoted("Other", operatorID: "someone else")
        context.insert(invoice(due: try date(20, month: 11)))
        context.insert(invoice(due: try date(20, month: 11), operatorID: "someone else"))
        try context.save()
        context.delete(deleted)

        let wanted = NotificationPlanner.wanted(operatorID: "op", in: context, now: now, calendar: calendar)
        let ids = Set(wanted.map(\.identifier))
        let overdueCount = ids.filter { $0.hasPrefix(NotificationPlanner.overduePrefix) }.count
        let bodies = Set(wanted.filter { $0.identifier.hasPrefix(NotificationPlanner.overduePrefix) }
            .map(\.content.body))
        #expect(ids.contains(FollowUpReminders.prefix + kept.id.uuidString))
        #expect(!ids.contains(FollowUpReminders.prefix + deleted.id.uuidString))
        #expect(!ids.contains(FollowUpReminders.prefix + others.id.uuidString))
        #expect(overdueCount == NotificationPlanner.overdueMorningCount)
        #expect(bodies == [NotificationService.overdueBody(count: 1)])
        let none = NotificationPlanner.wanted(operatorID: "", in: context, now: now, calendar: calendar)
        #expect(none.isEmpty)
    }

    @Test func onlyPlowRsOwnShowInFront() {
        #expect(NotificationTaps.presentation(for: "weather_alert") == [.banner, .list, .sound])
        #expect(NotificationTaps.presentation(for: "overdue_2026-12-02") == [.banner, .list, .sound])
        #expect(NotificationTaps.presentation(for: "follow_up_\(UUID().uuidString)") == [.banner, .list, .sound])
        #expect(NotificationTaps.presentation(for: "something_else").isEmpty)
    }
}

@MainActor
struct IncomingDestinationsTests {

    // MARK: - Identifier to destination

    @Test func eachIdentifierLeadsWhereItsAbout() throws {
        let id = UUID()
        #expect(AppDestination.forNotification("follow_up_\(id.uuidString)") == .client(id))
        #expect(AppDestination.forNotification("follow_up_not-an-id") == nil)
        #expect(AppDestination.forNotification("overdue_2026-12-03") == .overdueInvoices)
        #expect(AppDestination.forNotification("overdue_invoices") == .overdueInvoices)   // one delivered before
        #expect(AppDestination.forNotification("weather_alert") == .home)
        #expect(AppDestination.forNotification("anything") == nil)
    }

    // MARK: - The visit link

    @Test func aVisitLinkRoundTrips() throws {
        let id = UUID()
        let url = try #require(PlowRLink.visit(id).url)
        #expect(url.absoluteString == "plowr://visit/\(id.uuidString)")
        #expect(PlowRLink(url) == .visit(id))
        // The calendar's link and the app's parser are the same.
        #expect(VisitCalendar.link(for: id) == url)
        #expect(VisitCalendar.visitID(fromLink: url) == id)
    }

    @Test func aBadVisitLinkIsRejected() throws {
        #expect(PlowRLink(try #require(URL(string: "plowr://visit/not-a-uuid"))) == nil)
        #expect(PlowRLink(try #require(URL(string: "plowr://visit"))) == nil)
        #expect(PlowRLink(try #require(URL(string: "plowr://visit/\(UUID().uuidString)/more"))) == nil)
        #expect(PlowRLink(try #require(URL(string: "plowr://visit/more/\(UUID().uuidString)"))) == nil)
        #expect(PlowRLink(try #require(URL(string: "https://example.com/visit/\(UUID().uuidString)"))) == nil)
        #expect(VisitCalendar.visitID(fromLink: URL(string: "plowr://visit/not-a-uuid")) == nil)
    }

    // MARK: - Deciding

    private func decide(_ destination: AppDestination, age: TimeInterval = 0, role: String = UserRole.business,
                        isChecking: Bool = false, isSignedIn: Bool = true, removalPending: Bool = false,
                        showsTabs: Bool = true, routeActive: Bool = false, windowShowing: Bool = false,
                        exists: Bool = true, pending: IncomingDestinations.Pending? = nil)
        -> IncomingDestinations.Decision {
        let now = Date()
        let pending = pending
            ?? IncomingDestinations.Pending(destination: destination, receivedAt: now.addingTimeInterval(-age))
        return IncomingDestinations.decide(pending, now: now, role: role, isChecking: isChecking,
                                           isSignedIn: isSignedIn, removalPending: removalPending,
                                           showsTabs: showsTabs, routeActive: routeActive,
                                           windowShowing: windowShowing) { _ in exists }
    }

    // A visit (or "no longer exists") opened before, or a lead request, is
    // still up: the next waits for it to close instead of being lost behind
    // it, then opens; a missing one waits too, and says so then.
    @Test func aDestinationWaitsWhileAWindowIsUp() {
        let visit = AppDestination.visit(UUID())
        #expect(decide(visit, windowShowing: true) == .wait)
        #expect(decide(visit, windowShowing: true, exists: false) == .wait)
        #expect(decide(visit, isSignedIn: false, windowShowing: true) == .wait)
        #expect(decide(visit) == .open(visit))
    }

    // The same link tapped again is a new arrival, decided afresh: it opens
    // again (once the first has closed).
    @Test func theSameLinkTappedAgainOpensAgain() {
        let destinations = IncomingDestinations()
        let visit = AppDestination.visit(UUID())
        destinations.receive(visit)
        let first = destinations.pending
        destinations.pending = nil      // opened
        destinations.receive(visit)
        let second = destinations.pending
        #expect(first != nil)
        #expect(second != nil)
        #expect(first?.id != second?.id)
        if let second {
            #expect(decide(visit, windowShowing: true, pending: second) == .wait)
            #expect(decide(visit, pending: second) == .open(visit))
        }
    }

    @Test func aMissingVisitOrClientSaysItNoLongerExists() {
        let visit = AppDestination.visit(UUID())
        let client = AppDestination.client(UUID())
        #expect(decide(visit) == .open(visit))
        #expect(decide(client) == .open(client))
        #expect(decide(visit, exists: false) == .missing(.visit))
        #expect(decide(client, exists: false) == .missing(.client))
        #expect(IncomingDestinations.Missing.visit.message
            == "This visit no longer exists. It may have been deleted on another device.")
        #expect(IncomingDestinations.Missing.client.message == "This client no longer exists.")
    }

    // Signed out, client mode, or data being removed: a visit link says
    // it can't open; a reminder's tap just opens the app.
    @Test func whereNoBusinessIsSignedInAVisitSaysSoAndOpensNothing() {
        let visit = AppDestination.visit(UUID())
        #expect(decide(visit, isSignedIn: false) == .missing(.visit))
        #expect(decide(visit, role: UserRole.client) == .missing(.visit))
        #expect(decide(visit, removalPending: true) == .missing(.visit))
        #expect(decide(.overdueInvoices, isSignedIn: false) == .drop)
        #expect(decide(.client(UUID()), role: UserRole.client) == .drop)
        // The sign-in still being checked: wait for its answer.
        #expect(decide(visit, isChecking: true, isSignedIn: false) == .wait)
    }

    // A route running: kept, and opened when it ends unless over an hour old.
    @Test func aRouteInProgressIsNeverCovered() {
        #expect(decide(.overdueInvoices, routeActive: true) == .wait)
        #expect(decide(.visit(UUID()), routeActive: true, exists: false) == .wait)
        #expect(decide(.home, age: 3000) == .open(.home))
        #expect(decide(.home, age: 3700) == .drop)
        // Setup still up: kept too.
        #expect(decide(.home, showsTabs: false) == .wait)
    }
}
