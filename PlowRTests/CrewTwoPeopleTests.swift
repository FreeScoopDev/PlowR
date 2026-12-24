import CoreData
import Foundation
import SwiftData
import Testing
@testable import PlowR

/// Two people's jobs at one place on one day: both are kept, and one stays off
/// every bill until the owner has chosen.
@MainActor
struct CrewTwoPeopleTests {
    private typealias Crew = CrewImporterTests.Crew

    /// The business's own route at Pat's, recorded and saved.
    @discardableResult
    private func ownJob(_ crew: Crew, day: Double = 0, price: Double = 60, change: (ServiceRecord) -> Void = { _ in }) throws -> ServiceRecord {
        let context = crew.harness.context
        let job = ServiceRecord(operatorID: "op", sourceKey: "stop:own:\(UUID())", source: .route)
        (job.clientID, job.propertyID, job.clientName) = (crew.pat.id.uuidString, crew.pat.id.uuidString, crew.pat.name)
        (job.runID, job.stopID, job.runDay) = ("own", "s", crew.start - 3_600 + day * 86_400)
        (job.startedAt, job.performedAt) = (crew.start + day * 86_400, crew.start + day * 86_400 + 600)
        job.lines = [ServiceRecord.Line(serviceID: "", name: "Mine", unitType: "flat", price: price)]
        change(job)
        context.insert(job)
        try context.save()
        return job
    }

    private func offered(_ crew: Crew) -> [Double] {
        WorkBilling.unbilledWork(in: nil, operatorID: "op", in: crew.fresh()).map(\.total)
    }

    private func helpers(_ crew: Crew, in context: ModelContext? = nil) throws -> ServiceRecord {
        try #require(try (context ?? crew.fresh()).fetch(FetchDescriptor<ServiceRecord>()).first { !$0.crewReportID.isEmpty })
    }

    // MARK: At import

    @Test func theLaterImportIsHeld() async throws {
        let crew = try await Crew()
        defer { crew.finish() }
        try ownJob(crew)
        await crew.arrive([crew.report()])
        let job = try helpers(crew)
        // An older PlowR goes by `isBillable` alone.
        #expect(job.crewReviews == [.twoPeople] && !job.isBillable && job.isOnHold)
        #expect(ServiceLog.billingStatus(of: job, in: crew.fresh()) == .onHold)
        #expect(offered(crew) == [60] && job.lines.map(\.price) == [40] && job.crewReportID.isEmpty == false)
        let day = WorkBilling.day(crew.start - 3_600, now: .now)
        #expect(job.holdText == "You and Mike both recorded Pat Doe on \(day). Mike's job won't be billed until you choose.")
        // Listed already, it isn't billed either.
        let listed = WorkBilling.ClientWork(client: try crew.client(), records: [job])
        #expect(WorkBilling.invoice(listed, operatorID: "op", in: crew.fresh()) == nil)
    }

    /// Two helpers: the first one in is billed. A second pass of one person's
    /// is work of its own.
    @Test(arguments: ["_dana", "_mike"])
    func twoHelpers(_ second: String) async throws {
        let crew = try await Crew()
        defer { crew.finish() }
        await crew.arrive([crew.report()])
        await crew.arrive([crew.report(after: 60) { $0.memberName = second == "_mike" ? "Mike" : "Dana" }], by: second)
        let jobs = try crew.jobs()
        #expect(jobs.map(\.isOnHold) == [false, second == "_dana"])
        #expect(offered(crew) == [second == "_dana" ? 40 : 80])
        if second == "_dana" {
            #expect(jobs[1].holdText.hasPrefix("Mike and Dana both recorded") && jobs[1].holdText.contains("Dana's job won't"))
        }
    }

    @Test(arguments: ["another day", "another place", "another client", "before the log"])
    func otherWorkHoldsNothing(_ what: String) async throws {
        let crew = try await Crew()
        defer { crew.finish() }
        try ownJob(crew, day: what == "another day" ? 1 : 0) { job in
            if what == "another place" { job.propertyID = "rental" }
            if what == "another client" { (job.clientID, job.propertyID) = ("else", "else") }
            if what == "before the log" { job.source = .beforeLog }
        }
        await crew.arrive([crew.report()])
        #expect(try helpers(crew).crewReviews.isEmpty && helpers(crew).isBillable)
    }

    /// Past midnight, the day is the one the run began.
    @Test func theDayIsTheRunsOwn() async throws {
        let crew = try await Crew()
        defer { crew.finish() }
        try ownJob(crew)
        await crew.arrive([crew.report(after: 24 * 60)])
        #expect(try helpers(crew).isOnHold)
    }

    /// A job that would charge nothing isn't asked about.
    @Test(arguments: ["season", "comped", "perVisit"])
    func aJobThatChargesNothingIsntHeld(_ why: String) async throws {
        let crew = try await Crew()
        defer { crew.finish() }
        if why == "comped" {
            crew.pat.isComped = true
        } else {
            let contract = Contract(name: "Season", startDate: crew.start - 86_400, endDate: crew.start + 86_400, operatorID: "op")
            (contract.clientID, contract.placeIDs) = (crew.pat.id.uuidString, [crew.pat.id.uuidString])
            (contract.pricingRaw, contract.price, contract.signedAt) = (why, 75, crew.start - 86_400)
            contract.serviceIDs = [crew.mowing.id.uuidString]
            crew.harness.context.insert(contract)
        }
        try ownJob(crew)
        await crew.arrive([crew.report()], changedBy: why == "comped" ? "_dana" : nil)
        let isAsked = why == "perVisit"
        #expect(try helpers(crew).crewReviews.contains(.twoPeople) == isAsked)
        #expect(try CrewTwoPeople.others(of: helpers(crew), in: crew.fresh()).map(\.clientName) == ["Pat Doe"])
    }

    // MARK: On an invoice

    /// One that is billed is never the one that waits.
    @Test func theOneOnAnInvoiceIsNotHeld() async throws {
        let crew = try await Crew()
        defer { crew.finish() }
        await crew.arrive([crew.report()])
        let context = crew.fresh()
        let made = WorkBilling.invoiceAll(WorkBilling.unbilledWork(in: nil, operatorID: "op", in: context), operatorID: "op", in: context)
        try #require(made.invoices.count == 1)
        let own = try ownJob(crew)
        CrewTwoPeople.keep(in: crew.harness.context)
        #expect(own.isOnHold && offered(crew).isEmpty)
        #expect(try helpers(crew).isBillable && helpers(crew).crewReviewRaw.isEmpty)
        #expect(own.holdText.hasPrefix("You and Mike both recorded") && own.holdText.hasSuffix("Your job won't be billed until you choose."))
        #expect(CrewTwoPeople.answers(for: own, in: crew.harness.context) == [.billToo, .dontBill])
        #expect(!CrewTwoPeople.answer(.billInstead, for: own, in: crew.harness.context) && own.isOnHold)
    }

    // MARK: Found together

    /// Each device made its own job and hadn't heard of the other's. The
    /// business's own stands, whichever is older, and looking again changes nothing.
    @Test(arguments: [false, true])
    func jobsBroughtTogetherAreHeld(_ ownIsLater: Bool) async throws {
        let crew = try await Crew()
        defer { crew.finish() }
        await crew.arrive([crew.report()])
        #expect(offered(crew) == [40])
        let own = try ownJob(crew) { $0.createdAt = ownIsLater ? .now + 60 : .distantPast }
        let context = crew.harness.context
        CrewTwoPeople.keep(in: context)
        #expect(!context.hasChanges && own.isBillable && own.crewReviewRaw.isEmpty)
        #expect(try helpers(crew).isOnHold && offered(crew) == [60])
        #expect(try !CrewTwoPeople.settle(in: context))
    }

    /// iCloud bringing them is enough.
    @Test func aSyncHoldsThem() async throws {
        let crew = try await Crew()
        defer { crew.finish() }
        await crew.arrive([crew.report()])
        try ownJob(crew)
        let center = NotificationCenter()
        let observer = ClientStops.followRemoteChanges(of: crew.harness.container, center: center, after: .zero)
        defer { center.removeObserver(observer) }
        center.post(name: .NSPersistentStoreRemoteChange, object: nil)
        for _ in 0..<200 where try !helpers(crew).isOnHold { try await Task.sleep(for: .milliseconds(10)) }
        #expect(try helpers(crew).isOnHold)
    }

    /// Two devices each gave the visit to another report of the same person:
    /// each has its own key, and neither is held.
    @Test func oneVisitIsOneJobs() async throws {
        let crew = try await Crew()
        defer { crew.finish() }
        await crew.arrive([crew.report(), crew.report(after: 60)])
        let context = crew.fresh()
        let jobs = try context.fetch(FetchDescriptor<ServiceRecord>(sortBy: [SortDescriptor(\.createdAt)]))
        for job in jobs { (job.sourceKey, job.visitID) = ("visit:v", "v") }
        #expect(try CrewTwoPeople.settle(in: context))
        #expect(jobs.map(\.visitID) == ["v", ""] && jobs[1].sourceKey == "stop:\(jobs[1].runID):\(jobs[1].stopID)")
        #expect(jobs.allSatisfy { $0.isBillable && !$0.crewReviews.contains(.twoPeople) })
    }

    /// A log with no helper's work is left exactly as it is.
    @Test func ownWorkIsNeverHeld() async throws {
        let crew = try await Crew()
        defer { crew.finish() }
        let jobs = [try ownJob(crew), try ownJob(crew) { $0.runID = "second" }]
        #expect(try !CrewTwoPeople.settle(in: crew.harness.context))
        #expect(jobs.allSatisfy { $0.isBillable && $0.crewReviewRaw.isEmpty } && offered(crew) == [120])
    }

    // MARK: The owner's answer

    @Test(arguments: CrewTwoPeople.Answer.allCases)
    func theAnswerStands(_ answer: CrewTwoPeople.Answer) async throws {
        let crew = try await Crew()
        defer { crew.finish() }
        try ownJob(crew)
        await crew.arrive([crew.report()])
        let context = crew.fresh()
        let job = try helpers(crew, in: context)
        #expect(CrewTwoPeople.answers(for: job, in: context) == CrewTwoPeople.Answer.allCases)
        #expect(CrewTwoPeople.answer(answer, for: job, in: context))
        try context.save()
        let expected: [CrewTwoPeople.Answer: [Double]] = [.billToo: [100], .dontBill: [60], .billInstead: [40]]
        #expect(offered(crew) == expected[answer] && job.crewReviews.isEmpty && !job.isOnHold)
        #expect(ServiceLog.billingStatus(of: job, in: context) == (answer == .dontBill ? .noCharge : .notBilled))
        // Not asked again, by a sync or by the same report.
        #expect(try !CrewTwoPeople.settle(in: context))
        #expect(offered(crew) == expected[answer])
    }

    /// The switch on the job's page is an answer too.
    @Test func turningBillingOnAnswers() async throws {
        let crew = try await Crew()
        defer { crew.finish() }
        try ownJob(crew)
        await crew.arrive([crew.report()], changedBy: "_dana")
        let context = crew.fresh()
        let job = try helpers(crew, in: context), opened = ServiceRecord.Fields(of: job)
        #expect(job.crewReviews == [.twoPeople, .otherHand])
        ServiceLog.update(job, lines: job.lines, notes: "Seen", performedAt: job.performedAt, minutes: 10, isBillable: false,
                          opened: opened, in: context)
        #expect(job.isOnHold && job.notes == "Seen")
        ServiceLog.update(job, lines: job.lines, notes: "Seen", performedAt: job.performedAt, minutes: 10, isBillable: true,
                          opened: ServiceRecord.Fields(of: job), in: context)
        #expect(job.isBillable && job.crewReviews.isEmpty)
        #expect(try !CrewTwoPeople.settle(in: context) && job.isBillable)
    }

    /// One answer doesn't answer the other question.
    @Test func eachReasonIsAnsweredApart() async throws {
        let crew = try await Crew()
        defer { crew.finish() }
        try ownJob(crew)
        await crew.arrive([crew.report()], changedBy: "_dana")
        let context = crew.fresh(), job = try helpers(crew, in: context)
        #expect(CrewTwoPeople.answer(.billToo, for: job, in: context) && job.isOnHold && job.crewReviews == [.otherHand])
        job.answerToBill(.otherHand)
        #expect(job.isBillable && !job.isOnHold)
    }

    /// Two copies of the held job, answered on one device: the answer is the
    /// job's, before the merge and after.
    @Test(arguments: [true, false], [true, false])
    func anAnswerReachesEveryCopy(_ bills: Bool, _ olderIsAnswered: Bool) async throws {
        let crew = try await Crew()
        defer { crew.finish() }
        try ownJob(crew)
        await crew.arrive([crew.report()])
        let context = crew.fresh(), job = try helpers(crew, in: context)
        let copy = ServiceRecord(operatorID: "op", sourceKey: "", source: .route)
        ServiceRecord.Fields(of: job).restore(to: copy)
        copy.createdAt = job.createdAt + 1
        context.insert(copy)
        let (answered, asked) = olderIsAnswered ? (job, copy) : (copy, job)
        answered.answerAll(bill: bills)
        try CrewTwoPeople.settle(in: context)
        #expect(asked.isBillable == bills && asked.crewReviews.isEmpty)
        (asked.isBillable, asked.crewReviewRaw) = (false, "twoPeople")
        #expect(ServiceLog.mergeDuplicates(in: context, now: copy.createdAt + 90_000) == 1)
        #expect(try helpers(crew, in: context).isBillable == bills && helpers(crew, in: context).crewReviews.isEmpty)
    }
}
