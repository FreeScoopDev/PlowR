import Foundation
import SwiftData
import Testing
@testable import PlowR

/// Past Due's "Did this happen?" (the 3-day rule, Done taking a route's job
/// already on file rather than recording a second, Didn't Happen with Undo),
/// and Optimize Order's per-leg timeout and Cancel.
@MainActor
struct VisitRowsAndNavTests {
    typealias Harness = ActiveRouteStoreTests.Harness

    private var calendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "America/New_York") ?? .current
        return calendar
    }

    /// 2 PM on a fixed Thursday, New York.
    private var now: Date {
        calendar.date(from: DateComponents(year: 2026, month: 12, day: 3, hour: 14)) ?? .distantPast
    }

    private func visit(daysBefore days: Int, hour: Int = 9) -> ScheduledVisit {
        let day = calendar.date(byAdding: .day, value: -days, to: calendar.startOfDay(for: now)) ?? now
        let date = calendar.date(byAdding: .hour, value: hour, to: day) ?? day
        return ScheduledVisit(operatorID: "op", clientID: "c", clientName: "Pat", clientAddress: "", scheduledDate: date)
    }

    // MARK: - The 3-day rule

    @Test func aVisitTwoDaysLateKeepsPlainComplete() {
        // Late evening two days back: over 2 × 24 hours ago is still 2 days.
        let late = visit(daysBefore: 2, hour: 23)
        #expect(PastDueList.isPastDue(late, now: now))
        #expect(!PastDueList.asksIfItHappened(late, now: now, calendar: calendar))
    }

    @Test func aVisitThreeDaysLateAsksIfItHappened() {
        // Late evening three days back: under 3 × 24 hours, but 3 calendar days.
        let late = visit(daysBefore: 3, hour: 23)
        #expect(now.timeIntervalSince(late.scheduledDate) < 3 * 86_400)
        #expect(PastDueList.asksIfItHappened(late, now: now, calendar: calendar))
        #expect(PastDueList.asksIfItHappened(visit(daysBefore: 10), now: now, calendar: calendar))
    }

    @Test func aVisitLaterTodayIsntPastDue() {
        let later = visit(daysBefore: 0, hour: 17)
        #expect(!PastDueList.isPastDue(later, now: now))
        #expect(!PastDueList.asksIfItHappened(later, now: now, calendar: calendar))
        // Earlier today is past due, but a day or two late it isn't asking.
        let earlier = visit(daysBefore: 0, hour: 8)
        #expect(PastDueList.isPastDue(earlier, now: now))
        #expect(!PastDueList.asksIfItHappened(earlier, now: now, calendar: calendar))
    }

    @Test func aVisitNoLongerScheduledIsntAsked() {
        let skipped = visit(daysBefore: 5)
        skipped.status = .skipped
        #expect(!PastDueList.isPastDue(skipped, now: now))
        #expect(!PastDueList.asksIfItHappened(skipped, now: now, calendar: calendar))
    }

    // MARK: - Done and Didn't Happen

    private func center(_ h: Harness) -> UndoCenter {
        let center = UndoCenter(now: { h.clock }, sleep: nil, announce: { _ in })
        center.configure(context: h.context)
        return center
    }

    private func records(_ h: Harness) throws -> [ServiceRecord] {
        try h.context.fetch(FetchDescriptor<ServiceRecord>())
    }

    /// A route ran client 0's stop days ago, before the visit for that day
    /// reached this device, so its job is under the stop's key and the visit
    /// was left due. Returns the visit and the job.
    private func routeRanBeforeTheVisitArrived(_ h: Harness) throws -> (ScheduledVisit, ServiceRecord) {
        let stop = try #require(h.route.sortedStops.first)
        // Mid-morning four days back, in the device's own time zone, so the
        // run and the visit are on one day wherever the test runs.
        let day = Calendar.current.startOfDay(for: h.clock.addingTimeInterval(-4 * 86_400))
        let ranAt = day.addingTimeInterval(11 * 3_600)
        let job = ServiceLog.recordStop(stop, of: h.client, run: UUID(), operatorID: "op", startedAt: ranAt,
                                        finishedAt: ranAt.addingTimeInterval(900), minutes: 15, in: h.context)
        #expect(job.visitID.isEmpty)
        let visit = ScheduledVisit(operatorID: "op", clientID: h.client.id.uuidString, clientName: h.client.name,
                                   clientAddress: h.client.address, scheduledDate: day.addingTimeInterval(10 * 3_600))
        h.context.insert(visit)
        try h.context.save()
        return (visit, job)
    }

    @Test func doneOnADayARouteRecordedTheJobMakesNoSecondJob() throws {
        let h = try Harness(stopCount: 1)
        let center = center(h)
        let (visit, job) = try routeRanBeforeTheVisitArrived(h)
        let jobBefore = ServiceRecord.Fields(of: job)

        center.complete(visit, among: [visit], now: h.clock, linkingRouteJob: true)

        #expect(visit.status == .completed && visit.serviceLogged)
        #expect(try records(h).map(\.id) == [job.id])                          // still one job
        #expect(job.visitID == visit.id.uuidString)
        #expect(job.sourceKey == ServiceLog.visitKey(visit.id))
        #expect(ServiceLog.record(forKey: ServiceLog.visitKey(visit.id), in: h.context)?.id == job.id)
        #expect(job.runID == jobBefore.runID && job.minutes == 15)              // the route's times kept
        #expect(visit.completedAt == job.performedAt)

        // Undo puts the route's job back as it was: never deletes it.
        #expect(center.undo() == .undone)
        #expect(visit.status == .scheduled && !visit.serviceLogged)
        #expect(try records(h).map(\.id) == [job.id])
        #expect(ServiceRecord.Fields(of: job) == jobBefore)
    }

    /// What Done guards against: the plain Complete records a second job.
    @Test func completeWithoutLinkingRecordsItsOwnJob() throws {
        let h = try Harness(stopCount: 1)
        let center = center(h)
        let (visit, job) = try routeRanBeforeTheVisitArrived(h)
        center.complete(visit, among: [visit], now: h.clock)
        #expect(try records(h).count == 2)
        #expect(job.visitID.isEmpty)
    }

    /// Two route jobs that day: which one was it? Neither is taken.
    @Test func twoRouteJobsThatDayAreNeitherTaken() throws {
        let h = try Harness(stopCount: 1)
        let (visit, _) = try routeRanBeforeTheVisitArrived(h)
        let stop = try #require(h.route.sortedStops.first)
        let again = visit.scheduledDate.addingTimeInterval(3 * 3_600)
        ServiceLog.recordStop(stop, of: h.client, run: UUID(), operatorID: "op", startedAt: again,
                              finishedAt: again.addingTimeInterval(600), minutes: 10, in: h.context)
        #expect(ServiceLog.routeJob(for: visit, in: h.context) == nil)
    }

    /// A job on another day, or one a visit already has, isn't this visit's.
    @Test func aJobOnAnotherDayOrAnotherVisitsIsntTaken() throws {
        let h = try Harness(stopCount: 1)
        let (visit, job) = try routeRanBeforeTheVisitArrived(h)
        #expect(ServiceLog.routeJob(for: visit, in: h.context)?.id == job.id)
        job.visitID = UUID().uuidString
        #expect(ServiceLog.routeJob(for: visit, in: h.context) == nil)
        job.visitID = ""
        visit.scheduledDate = visit.scheduledDate.addingTimeInterval(-86_400)
        #expect(ServiceLog.routeJob(for: visit, in: h.context) == nil)
    }

    @Test func didntHappenSkipsAndUndoPutsItBack() throws {
        let h = try Harness(stopCount: 0)
        let center = center(h)
        let visit = ScheduledVisit(operatorID: "op", clientID: h.client.id.uuidString, clientName: h.client.name,
                                   clientAddress: h.client.address, scheduledDate: h.clock.addingTimeInterval(-4 * 86_400))
        h.context.insert(visit)
        try h.context.save()
        center.skip(visit)
        #expect(visit.status == .skipped)
        #expect(try records(h).isEmpty)
        #expect(center.undo() == .undone)
        #expect(visit.status == .scheduled)
    }

    // MARK: - Optimize Order

    private typealias WP = RouteOptimizer.Waypoint

    /// A provider that never answers and ignores cancellation, as a request
    /// lost in a dead zone. Its continuations are kept, to end them after.
    private final class NeverAnswers: @unchecked Sendable {
        private let lock = NSLock()
        private var held: [CheckedContinuation<RouteOptimizer.TravelTime, Never>] = []

        func ask() async -> RouteOptimizer.TravelTime {
            await withCheckedContinuation { continuation in
                lock.lock()
                held.append(continuation)
                lock.unlock()
            }
        }

        func release() {
            lock.lock()
            let all = held
            held = []
            lock.unlock()
            for continuation in all { continuation.resume(returning: .seconds(1)) }
        }
    }

    @Test func aLegThatNeverAnswersCountsAsUnavailable() async {
        let never = NeverAnswers()
        defer { never.release() }
        let timed = RouteOptimizer.answering(within: .milliseconds(50)) { _, _ in await never.ask() }
        let started = Date()
        let answer = await timed(WP(latitude: 1, longitude: 0), WP(latitude: 1, longitude: 1))
        #expect(answer == .unavailable)
        #expect(Date().timeIntervalSince(started) < 2)
    }

    @Test func aLegThatAnswersInTimeKeepsItsAnswer() async {
        let timed = RouteOptimizer.answering(within: .seconds(5)) { _, _ in .seconds(42) }
        #expect(await timed(WP(latitude: 1, longitude: 0), WP(latitude: 1, longitude: 1)) == .seconds(42))
    }

    /// The whole run finishes with every leg estimated, rather than waiting.
    @Test func aRunWhoseLegsNeverAnswerFallsBackToStraightLines() async throws {
        let never = NeverAnswers()
        defer { never.release() }
        let timed = RouteOptimizer.answering(within: .milliseconds(50)) { _, _ in await never.ask() }
        let stops = [WP(latitude: 1, longitude: 0), WP(latitude: 1, longitude: 3), WP(latitude: 1, longitude: 1)]
        let result = try await RouteOptimizer.drivingOrder(of: stops) { await timed($0, $1) }
        #expect(result.order == [0, 2, 1])
        #expect(result.estimatedLegs == result.legs && result.legs == 2)
    }

    @Test func theAppsLegTimeoutIsFiveSeconds() {
        #expect(RouteOptimizer.legTimeout == .seconds(5))
    }

    /// Cancel mid-run: the stops keep their order, though the answers so far
    /// would have reordered them.
    @Test func aCancelledOptimizeChangesNoOrder() async throws {
        let h = try Harness(stopCount: 3)
        let pins = [(1.0, 0.0), (1.0, 3.0), (1.0, 1.0)]                      // optimized: 0, 2, 1
        for (stop, pin) in zip(h.route.sortedStops, pins) {
            stop.latitude = pin.0
            stop.longitude = pin.1
        }
        try h.context.save()
        let before = h.route.sortedStops.map { ($0.id, $0.order) }
        let box = RunBox()
        let route = h.route
        box.task = Task {
            await RouteOptimizeRun.run(route) { from, to in
                box.asked += 1
                box.task?.cancel()                                              // Cancel, while it asks
                return .seconds(RouteOptimizer.estimatedSeconds(from, to))
            }
        }
        let task = try #require(box.task)
        let outcome = await task.value
        #expect(box.asked >= 1)
        #expect(outcome == .cancelled)
        #expect(h.route.sortedStops.map { ($0.id, $0.order) }.elementsEqual(before) { $0 == $1 })
    }

    @MainActor
    private final class RunBox {
        var task: Task<RouteOptimizeRun.Outcome, Never>?
        var asked = 0
    }

    /// The same run, not cancelled, does reorder: so the test above is about Cancel.
    @Test func anOptimizeLeftToFinishReorders() async throws {
        let h = try Harness(stopCount: 3)
        let pins = [(1.0, 0.0), (1.0, 3.0), (1.0, 1.0)]
        let ids = h.route.sortedStops.map(\.id)
        for (stop, pin) in zip(h.route.sortedStops, pins) {
            stop.latitude = pin.0
            stop.longitude = pin.1
        }
        try h.context.save()
        let outcome = await RouteOptimizeRun.run(h.route) { .seconds(RouteOptimizer.estimatedSeconds($0, $1)) }
        guard case .reordered = outcome else {
            Issue.record("Expected a reorder, got \(outcome)")
            return
        }
        #expect(h.route.sortedStops.map(\.id) == [ids[0], ids[2], ids[1]])
    }
}

/// Settings → Delete Account & Data: every fact the old action sheet gave
/// is still said on its own screen.
@MainActor
struct DeleteDataCopyTests {
    private var syncOn: String {
        (DeleteDataCopy.exportLines + DeleteDataCopy.removeLines(syncOff: false)
            + DeleteDataCopy.deleteEverythingLines + [DeleteDataCopy.subscriptionNote]).joined(separator: " ")
    }

    private var syncOff: String {
        (DeleteDataCopy.exportLines + DeleteDataCopy.removeLines(syncOff: true)
            + [DeleteDataCopy.subscriptionNoteOne]).joined(separator: " ")
    }

    @Test(arguments: [
        "clients, proposals, invoices, payments, contracts, schedule, Service History, expenses and mileage",
        "can't be loaded back into PlowR",
        "Routes, photos and settings aren't in them",
        "share photos from each client's Photos page",
        "off this device only and turns iCloud sync off here",
        "Your iCloud and your other devices keep it",
        "hasn't sent to iCloud yet is lost, so be online and give it a minute first",
        "Permanently removes all your PlowR data: clients, routes, jobs, documents, contracts, photos and settings",
        "from your iCloud, so also from your other devices",
        "Stay online with PlowR open for a minute afterwards",
        "Neither cancels a PlowR Pro subscription",
        "Apple keeps billing it until you cancel it in Settings → PlowR Pro → Manage Subscription",
    ])
    func withSyncOnEveryFactIsSaid(_ fact: String) {
        #expect(syncOn.contains(fact), "\(fact)")
    }

    @Test(arguments: [
        "can't be loaded back into PlowR",
        "iCloud sync is off on this device, so this is the only way to delete here",
        "permanently removes what's on this device, which isn't in iCloud",
        "turn sync back on",
        "reopen PlowR, then choose Delete Everything, or do it from another device",
        "Removing your data doesn't cancel a PlowR Pro subscription",
        "Apple keeps billing it until you cancel it in Settings → PlowR Pro → Manage Subscription",
    ])
    func withSyncOffEveryFactIsSaid(_ fact: String) {
        #expect(syncOff.contains(fact), "\(fact)")
    }

    @Test func eachDestructiveChoiceAsksPlainly() {
        #expect(DeleteDataCopy.deleteEverythingTitle(device: "iPhone")
                == "Delete everything from this iPhone, iCloud and your other devices?")
        #expect(DeleteDataCopy.removeTitle(device: "iPad") == "Remove PlowR's data from this iPad?")
    }
}
