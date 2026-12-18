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

    /// A job at the client's rental isn't the main house's visit.
    @Test func aJobAtAnotherPropertyIsntTaken() throws {
        let h = try Harness(stopCount: 1)
        let stop = try #require(h.route.sortedStops.first)
        stop.propertyID = UUID().uuidString                                     // the rental
        let (visit, job) = try routeRanBeforeTheVisitArrived(h)
        #expect(job.propertyID == stop.propertyID)
        #expect(ServiceLog.routeJob(for: visit, in: h.context) == nil)
    }

    /// Work logged by hand that day isn't a route's job.
    @Test func aHandLoggedJobIsntTaken() throws {
        let h = try Harness(stopCount: 1)
        let (visit, job) = try routeRanBeforeTheVisitArrived(h)
        job.runID = ""
        job.stopID = ""
        #expect(ServiceLog.routeJob(for: visit, in: h.context) == nil)
    }

    /// A visit with a record of its own (Record Services before Done):
    /// completing fills that one, and the route's job is left alone.
    @Test func aVisitWithItsOwnRecordTakesNoJob() throws {
        let h = try Harness(stopCount: 1)
        let center = center(h)
        let (visit, job) = try routeRanBeforeTheVisitArrived(h)
        let own = ServiceRecord(operatorID: "op", sourceKey: ServiceLog.visitKey(visit.id), source: .visit)
        own.clientID = h.client.id.uuidString
        h.context.insert(own)
        try h.context.save()
        #expect(ServiceLog.routeJob(for: visit, in: h.context) == nil)
        center.complete(visit, among: [visit], now: h.clock, linkingRouteJob: true)
        #expect(job.visitID.isEmpty && job.sourceKey != ServiceLog.visitKey(visit.id))
        #expect(own.visitID == visit.id.uuidString)
    }

    /// The visit was invoiced ahead: the job it takes goes on that invoice,
    /// once, adding nothing to it; Undo takes it off again.
    @Test func doneBillsTheLinkedJobOnTheVisitsInvoiceOnce() throws {
        let h = try Harness(stopCount: 1)
        let center = center(h)
        let (visit, job) = try routeRanBeforeTheVisitArrived(h)
        let invoice = Proposal(operatorID: "op", client: h.client)
        invoice.invoiceNumber = "INV-0001"
        h.context.insert(invoice)
        let line = ProposalLineItem(serviceName: "Service", zoneLabel: "", quantity: 1, unitType: "flat", unitPrice: 50)
        line.proposal = invoice
        h.context.insert(line)
        visit.proposalID = invoice.id.uuidString
        try h.context.save()
        let jobBefore = ServiceRecord.Fields(of: job)

        center.complete(visit, among: [visit], now: h.clock, linkingRouteJob: true)
        let records = try records(h)
        #expect(records.map(\.id) == [job.id])
        #expect(records.filter { $0.invoiceID == invoice.id.uuidString }.count == 1)
        #expect(invoice.lineItems?.count == 1)

        #expect(center.undo() == .undone)
        #expect(ServiceRecord.Fields(of: job) == jobBefore && job.invoiceID.isEmpty)
        #expect(try h.context.fetch(FetchDescriptor<Proposal>()).map(\.id) == [invoice.id])
        #expect(invoice.lineItems?.count == 1)
    }

    // MARK: - A night run past midnight

    /// A run started at 23:20: stop 0 at 23:30, stop 1 at 00:30 the next
    /// day. Neither visit had reached the device, so both jobs are the
    /// stops' own. The route matches work by the day the run started.
    /// `keepsDay` false: records from before they kept their run's day, read
    /// by the run's earliest start.
    private func nightRun(_ h: Harness, keepsDay: Bool = false) throws -> (night: Date, jobs: [ServiceRecord]) {
        let night = Calendar.current.startOfDay(for: h.clock.addingTimeInterval(-4 * 86_400))
        let runStart = night.addingTimeInterval(23 * 3_600 + 20 * 60)
        let run = UUID()
        let jobs = zip(h.route.sortedStops, [runStart.addingTimeInterval(600), runStart.addingTimeInterval(4_200)])
            .map { stop, at in
                ServiceLog.recordStop(stop, of: h.clients[stop.order], run: run, operatorID: "op", startedAt: at,
                                      runDay: runStart, finishedAt: at.addingTimeInterval(600),
                                      minutes: 10, in: h.context)
            }
        #expect(!Calendar.current.isDate(jobs[1].startedAt ?? .distantPast, inSameDayAs: night))
        #expect(jobs.allSatisfy { $0.runDay == runStart })
        if !keepsDay { jobs.forEach { $0.runDay = nil } }
        try h.context.save()
        return (night, jobs)
    }

    private func visit(_ h: Harness, client: Int, on date: Date) throws -> ScheduledVisit {
        let visit = ScheduledVisit(operatorID: "op", clientID: h.clients[client].id.uuidString,
                                   clientName: h.clients[client].name, clientAddress: h.clients[client].address,
                                   scheduledDate: date)
        h.context.insert(visit)
        try h.context.save()
        return visit
    }

    @Test func doneOnTheNightsVisitTakesTheJobPastMidnight() throws {
        let h = try Harness(stopCount: 2)
        let center = center(h)
        let (night, jobs) = try nightRun(h)
        let visit = try visit(h, client: 1, on: night.addingTimeInterval(20 * 3_600))
        let before = ServiceRecord.Fields(of: jobs[1])
        #expect(ServiceLog.routeJob(for: visit, in: h.context)?.id == jobs[1].id)

        center.complete(visit, among: [visit], now: h.clock, linkingRouteJob: true)
        #expect(try records(h).count == 2)                                      // one job a stop, no third
        #expect(jobs[1].visitID == visit.id.uuidString)

        #expect(center.undo() == .undone)
        #expect(ServiceRecord.Fields(of: jobs[1]) == before)
        #expect(visit.status == .scheduled)
    }

    @Test func theNextDaysVisitDoesntTakeTheNightsJob() throws {
        let h = try Harness(stopCount: 2)
        let (night, _) = try nightRun(h)
        let nextDay = try visit(h, client: 1, on: night.addingTimeInterval(34 * 3_600))
        #expect(ServiceLog.routeJob(for: nextDay, in: h.context) == nil)
    }

    /// The client has a visit on both days: which one was the job past
    /// midnight? Neither takes it.
    @Test func aNightJobWithAVisitOnEachDayIsntTaken() throws {
        let h = try Harness(stopCount: 2)
        let (night, _) = try nightRun(h)
        let first = try visit(h, client: 1, on: night.addingTimeInterval(20 * 3_600))
        _ = try visit(h, client: 1, on: night.addingTimeInterval(34 * 3_600))
        #expect(ServiceLog.routeJob(for: first, in: h.context) == nil)
    }

    /// A job that keeps its run's day isn't in doubt: the night's visit takes
    /// it, and the next day's doesn't.
    @Test func aNightJobThatKeepsItsDayGoesToThatDaysVisit() throws {
        let h = try Harness(stopCount: 2)
        let (night, jobs) = try nightRun(h, keepsDay: true)
        let first = try visit(h, client: 1, on: night.addingTimeInterval(20 * 3_600))
        let second = try visit(h, client: 1, on: night.addingTimeInterval(34 * 3_600))
        #expect(ServiceLog.routeJob(for: second, in: h.context) == nil)
        #expect(ServiceLog.routeJob(for: first, in: h.context)?.id == jobs[1].id)
    }

    /// The next day's visit already has its own work on file, so the job
    /// past midnight can only be the night's: the night's visit takes it.
    @Test func aNextDaysVisitWithItsOwnRecordDoesntHoldTheNightsJob() throws {
        let h = try Harness(stopCount: 2)
        let (night, jobs) = try nightRun(h)
        let first = try visit(h, client: 1, on: night.addingTimeInterval(20 * 3_600))
        let second = try visit(h, client: 1, on: night.addingTimeInterval(34 * 3_600))
        let own = ServiceRecord(operatorID: "op", sourceKey: ServiceLog.visitKey(second.id), source: .visit)
        own.clientID = h.clients[1].id.uuidString
        h.context.insert(own)
        try h.context.save()
        #expect(ServiceLog.routeJob(for: first, in: h.context)?.id == jobs[1].id)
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

    @Test(.timeLimit(.minutes(1)))
    func aLegThatNeverAnswersCountsAsUnavailable() async {
        let never = NeverAnswers()
        defer { never.release() }
        let timed = RouteOptimizer.answering(within: .milliseconds(50)) { _, _ in await never.ask() }
        let started = Date()
        let answer = await timed(WP(latitude: 1, longitude: 0), WP(latitude: 1, longitude: 1))
        #expect(answer == .unavailable)
        #expect(Date().timeIntervalSince(started) < 2)
    }

    /// Cancel while a leg is held: it answers at once, not at the timeout.
    @Test(.timeLimit(.minutes(1)))
    func cancellingWhileALegIsHeldAnswersAtOnce() async {
        let never = NeverAnswers()
        defer { never.release() }
        let timed = RouteOptimizer.answering(within: .seconds(30)) { _, _ in await never.ask() }
        let started = Date()
        let leg = Task { await timed(WP(latitude: 1, longitude: 0), WP(latitude: 1, longitude: 1)) }
        leg.cancel()
        #expect(await leg.value == .unavailable)
        #expect(Date().timeIntervalSince(started) < 2)
    }

    @Test func aLegThatAnswersInTimeKeepsItsAnswer() async {
        let timed = RouteOptimizer.answering(within: .seconds(5)) { _, _ in .seconds(42) }
        #expect(await timed(WP(latitude: 1, longitude: 0), WP(latitude: 1, longitude: 1)) == .seconds(42))
    }

    /// The whole run finishes with every leg estimated, rather than waiting.
    @Test(.timeLimit(.minutes(1)))
    func aRunWhoseLegsNeverAnswerFallsBackToStraightLines() async throws {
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
        (DeleteDataCopy.exportLines + DeleteDataCopy.backupLines + DeleteDataCopy.removeLines(syncOff: false)
            + DeleteDataCopy.deleteEverythingLines(crewZoneKnown: false) + [DeleteDataCopy.subscriptionNote]).joined(separator: " ")
    }

    private var syncOff: String {
        (DeleteDataCopy.exportLines + DeleteDataCopy.backupLines + DeleteDataCopy.removeLines(syncOff: true)
            + [DeleteDataCopy.subscriptionNoteOne]).joined(separator: " ")
    }

    @Test(arguments: [
        "clients, quotes, invoices, payments, contracts, schedule, jobs, expenses and mileage",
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
