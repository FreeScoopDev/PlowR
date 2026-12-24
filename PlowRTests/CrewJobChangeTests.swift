import Foundation
import SwiftData
import Testing
@testable import PlowR

/// A later version of a helper's report, and the job made from the earlier
/// one: only what the helper changed is written, never over what the owner
/// changed, and never on an invoice.
@MainActor
struct CrewJobChangeTests {
    private typealias Crew = CrewImporterTests.Crew

    // MARK: The services

    private func line(_ name: String, _ price: Double? = 10, amount: String? = nil) -> ServiceRecord.Line {
        ServiceRecord.Line(serviceID: name == "Typed" ? "" : "id-" + name, name: name, unitType: "flat", price: price ?? 0,
                           needsPrice: price == nil ? true : nil, quantity: amount)
    }

    @Test func eachChangeOfTheServices() {
        let mow = line("Mow"), salt = line("Salt", 30, amount: "3"), more = line("Salt", 50, amount: "5"), typed = line("Typed", nil)
        func change(_ job: [ServiceRecord.Line], _ old: [ServiceRecord.Line], _ new: [ServiceRecord.Line],
                    fixed: Bool = false) -> CrewJobChange.Lines {
            CrewJobChange.lines(of: job, from: old, to: new, isFixed: fixed)
        }
        // Added, taken off, and another amount.
        #expect(change([mow], [mow], [mow, salt]) == .init(job: [mow, salt], report: [mow, salt]))
        #expect(change([mow, typed], [mow, typed], [mow]) == .init(job: [mow], report: [mow]))
        #expect(change([salt, mow], [mow, salt], [mow, more]) == .init(job: [more, mow], report: [mow, more]))
        // On an invoice, none of them.
        #expect(change([mow], [mow], [mow, salt], fixed: true) == .init(job: [mow], report: [mow, salt], refused: [salt]))
        #expect(change([mow, salt], [mow, salt], [mow], fixed: true) == .init(job: [mow, salt], report: [mow], kept: [salt]))
        #expect(change([salt], [salt], [more], fixed: true) == .init(job: [salt], report: [more], refused: [more]))
        // The owner priced the line: it stays.
        let owners = line("Salt", 45, amount: "3")
        #expect(change([owners], [salt], []) == .init(job: [owners], kept: [owners]))
        #expect(change([owners], [salt], [more]) == .init(job: [owners], report: [more], refused: [more]))
        #expect(change([line("Typed", 5)], [typed], []) == .init(job: [line("Typed", 5)], kept: [line("Typed", 5)]))
        // The owner took it off: it doesn't come back, and a new amount is said.
        #expect(change([mow], [mow, salt], [mow, salt]) == .init(job: [mow], report: [mow, salt]))
        #expect(change([mow], [mow, salt], [mow, more]) == .init(job: [mow], report: [mow, more], refused: [more]))
        // The owner had added it by hand, with the amount or without.
        #expect(change([mow, salt], [mow], [mow, salt]) == .init(job: [mow, salt], report: [mow, salt]))
        #expect(change([mow, line("Salt", 9)], [mow], [mow, salt]) == .init(job: [mow, line("Salt", 9)], report: [mow, salt], refused: [salt]))
        // A price that went up since is not the job's.
        #expect(change([mow], [mow], [line("Mow", 99)]) == .init(job: [mow], report: [mow]))
        // Two of one name are two.
        #expect(change([typed, typed], [typed, typed], [typed]) == .init(job: [typed], report: [typed]))
    }

    // MARK: Through the import

    private struct Setup {
        let crew: Crew
        var report: CrewStopReport
        let salt: ServiceItem
    }

    private func setup(_ change: (inout CrewStopReport) -> Void = { _ in }) async throws -> Setup {
        let crew = try await Crew()
        let salt = crew.harness.service("Salt")
        (salt.unitType, salt.unitLabel, salt.pricePerUnit) = ("perUnit", "bags", 10)
        try crew.harness.context.save()
        let report = crew.report { report in
            report.completedServiceIDs = [crew.mowing.id.uuidString, salt.id.uuidString]
            (report.quantities, report.serviceNames, report.notes) = (["", "3"], ["Mowing", "Salt"], "Ice")
            change(&report)
        }
        await crew.arrive([report])
        return Setup(crew: crew, report: report, salt: salt)
    }

    /// Version 2: an amount, a service typed in, the notes, the times, and the departure.
    private func second(_ setup: Setup) -> CrewStopReport {
        var next = setup.report
        next.revision = 2
        (next.quantities, next.customItemNames, next.notes) = (["", "5"], ["Raked"], "Ice by the door")
        (next.finishedAt, next.minutes) = (setup.crew.start + 660, 11)
        next.leftAt = setup.crew.start + 700
        return next
    }

    @discardableResult
    private func edit(_ crew: Crew, _ change: (ServiceRecord, ModelContext) throws -> Void) throws -> ServiceRecord {
        let context = crew.fresh()
        let job = try #require(try context.fetch(FetchDescriptor<ServiceRecord>()).first)
        try change(job, context)
        try context.save()
        return job
    }

    @Test func aChangeIsTakenIn() async throws {
        let setup = try await setup(), crew = setup.crew
        defer { crew.finish() }
        crew.mowing.pricePerUnit = 99   // since: the mowing keeps its price
        try crew.harness.context.save()
        await crew.arrive([second(setup)])
        let job = try crew.job()
        #expect(job.lines.map(\.name) == ["Mowing", "Salt (5 bags)", "Raked"] && job.lines.map(\.price) == [40, 50, 0])
        #expect(job.lines.last?.needsPrice == true && job.notes == "Ice by the door")
        #expect(job.performedAt == crew.start + 660 && job.minutes == 11 && job.leftAt == crew.start + 700)
        #expect(job.crewReviews.isEmpty && job.isBillable && job.takenIn?.revision == 2 && crew.reportsHere.isEmpty)
        #expect(try crew.client().totalVisits == 1)
        // Again, and the first again: nothing.
        let before = ServiceRecord.Fields(of: job)
        await crew.arrive([second(setup)])
        await crew.arrive([setup.report])
        #expect(try ServiceRecord.Fields(of: crew.job()) == before)
        // Taken off again.
        var third = second(setup)
        (third.revision, third.customItemNames, third.quantities, third.completedServiceIDs) = (3, [], [""], [crew.mowing.id.uuidString])
        await crew.arrive([third])
        #expect(try crew.job().lines.map(\.name) == ["Mowing"] && crew.job().crewReviews.isEmpty)
    }

    @Test func theOwnersEditsStand() async throws {
        let setup = try await setup(), crew = setup.crew
        defer { crew.finish() }
        try edit(crew) { job, context in
            var lines = job.lines
            lines[1].price = 45
            ServiceLog.update(job, lines: lines, notes: "Call first", performedAt: crew.start + 30, minutes: 25, isBillable: true,
                              now: crew.start + 90_000, in: context)
        }
        await crew.arrive([second(setup)])
        let job = try crew.job()
        #expect(job.lines.map(\.price) == [40, 45, 0] && job.lines[1].quantity == "3" && job.lines[2].name == "Raked")
        #expect(job.notes == "Call first\nIce by the door" && job.performedAt == crew.start + 30 && job.minutes == 25)
        #expect(job.leftAt == crew.start + 700)
        #expect(job.crewReviews == [.changed] && job.isBillable && job.takenIn?.notApplied.map(\.name) == ["Salt (5 bags)"])
        #expect(job.takenIn?.timesNotApplied == true)
        // The helper takes the salt off: the owner's line stays, and is named.
        var third = second(setup)
        (third.revision, third.quantities, third.completedServiceIDs) = (3, [""], [crew.mowing.id.uuidString])
        await crew.arrive([third])
        #expect(try crew.job().lines.map(\.price) == [40, 45, 0] && crew.job().takenIn?.notRemoved?.map(\.price) == [45])
        #expect(try crew.job().takenIn?.notApplied == [])
    }

    /// An invoice, its total, and the job's services, times, and billing stay.
    /// Notes and the departure aren't on the bill.
    @Test(arguments: [false, true])
    func anInvoiceIsNeverChanged(_ isPass: Bool) async throws {
        let setup = try await setup(), crew = setup.crew
        defer { crew.finish() }
        let context = crew.fresh()
        let invoice = try #require(WorkBilling.invoiceAll(WorkBilling.unbilledWork(in: nil, operatorID: "op", in: context),
                                                          operatorID: "op", in: context).invoices.first)
        let before = try crew.job()
        var next = second(setup)
        if isPass { next.outcome = .belowTrigger }
        await crew.arrive([next])
        let job = try crew.job()
        #expect(job.lines == before.lines && job.isBillable && job.performedAt == before.performedAt && job.minutes == 10)
        #expect(job.invoiceID == invoice.id.uuidString && job.crewReviews == [isPass ? .undone : .changed])
        let after = try #require(try crew.fresh().fetch(FetchDescriptor<Proposal>()).first)
        #expect(after.total == invoice.total && after.lineItems?.count == 2)
        if isPass {
            // The invoice deleted, the job waits for the owner.
            let context = crew.fresh()
            ServiceLog.delete(try #require(try context.fetch(FetchDescriptor<Proposal>()).first), in: context)
            CrewTwoPeople.keep(in: context)
            #expect(try crew.job().isOnHold)
        } else {
            #expect(job.takenIn?.notApplied.map(\.name) == ["Salt (5 bags)", "Raked"] && job.takenIn?.timesNotApplied == true)
            #expect(job.notes == "Ice by the door" && job.leftAt == crew.start + 700)
        }
    }

    /// Billed on an invoice another device made, which isn't here yet, before
    /// this launch's first import from iCloud and after. Nor is it held.
    @Test(arguments: [false, true])
    func anInvoiceStillOnItsWayCounts(_ importSucceeded: Bool) async throws {
        let setup = try await setup(), crew = setup.crew
        defer { crew.finish() }
        try edit(crew) { job, _ in job.invoiceID = UUID().uuidString }
        crew.harness.ownImportSucceeded = importSucceeded
        await crew.arrive([second(setup)])
        #expect(try crew.job().lines.map(\.price) == [40, 30] && crew.job().crewReviews == [.changed])
        await crew.arrive([crew.report(after: 60) { $0.memberName = "Dana" }], by: "_dana")
        try edit(crew) { job, context in
            job.createdAt = .now + 60   // the later one, but on a bill
            try context.fetch(FetchDescriptor<ServiceRecord>()).filter { $0.performedByName == "Dana" }.forEach { $0.crewReviewRaw = ""; $0.isBillable = true }
            CrewTwoPeople.keep(in: context)
        }
        #expect(try crew.jobs().map(\.isOnHold) == [false, true])
    }

    /// A visit ticked off before the report: its services are the business's,
    /// at whatever price, and no version takes them off.
    @Test func aTickedVisitsServicesStay() async throws {
        let crew = try await Crew()
        defer { crew.finish() }
        let due = try crew.visit(services: [crew.mowing.id.uuidString])
        ServiceLog.complete(due, among: [due], in: crew.harness.context, now: crew.start + 60)
        try crew.harness.context.save()
        let report = crew.report()
        await crew.arrive([report])
        try #require(try crew.job().crewReviews.isEmpty)
        var next = report
        (next.revision, next.completedServiceIDs, next.quantities, next.customItemNames) = (2, [], [], ["Raked"])
        await crew.arrive([next])
        let job = try crew.job()
        #expect(job.lines.map(\.name) == ["Mowing"] && job.crewReviews == [.changed])
        #expect(job.takenIn?.notApplied.map(\.name) == ["Raked"] && job.takenIn?.notRemoved?.map(\.name) == ["Mowing"])
    }

    // MARK: Done, then passed

    @Test(arguments: [CrewStopReport.Outcome.belowTrigger, .cantService])
    func aJobThatBecomesAPassIsHeld(_ outcome: CrewStopReport.Outcome) async throws {
        let setup = try await setup(), crew = setup.crew
        defer { crew.finish() }
        var pass = setup.report
        (pass.revision, pass.outcome, pass.notes, pass.completedServiceIDs, pass.quantities) = (2, outcome, "", [], [])
        if outcome == .cantService { pass.cantServiceReason = "Gate locked" }
        await crew.arrive([pass])
        let job = try crew.job()
        #expect(job.isOnHold && job.crewReviews == [.undone] && job.lines.map(\.price) == [40, 30] && job.notes == "Ice")
        #expect(WorkBilling.unbilledWork(in: nil, operatorID: "op", in: crew.fresh()).isEmpty)
        #expect(job.takenIn?.passNote == (outcome == .cantService ? "Gate locked" : nil))
        #expect(job.holdText == "Mike changed this job to \(outcome == .cantService ? "couldn't service" : "below trigger"). "
            + "It won't be billed until you choose.")
        // Done again after all: billed, with what changed since.
        var again = second(setup)
        again.revision = 3
        await crew.arrive([again])
        let after = try crew.job()
        #expect(after.isBillable && after.crewReviews.isEmpty && after.takenIn?.passedAs == nil)
        #expect(after.lines.map(\.price) == [40, 50, 0])
    }

    /// Done again never turns billing on for a job the owner had as no charge,
    /// or one held for something else. One they took off the bill for the pass
    /// is pointed out.
    @Test(arguments: ["no charge", "other hand", "answered no", "answered yes", "turned off", "turned off late"])
    func doneAgainKeepsTheOwnersWord(_ what: String) async throws {
        let setup = try await setup(), crew = setup.crew
        defer { crew.finish() }
        if what == "no charge" { try edit(crew) { job, _ in job.isBillable = false } }
        func save(_ job: ServiceRecord, isBillable: Bool, opened: ServiceRecord.Fields, _ context: ModelContext) {
            ServiceLog.update(job, lines: job.lines, notes: job.notes, performedAt: job.performedAt, minutes: job.minutes,
                              isBillable: isBillable, opened: opened, now: crew.start + 90_000, in: context)
        }
        // Held once and billable again, then turned off on its page.
        if what == "turned off" {
            try edit(crew) { job, context in
                job.addReviews(["otherHand"])
                job.holdBillingIfNeeded()
                job.answerToBill(.otherHand)
                try #require(job.isBillable && job.takenIn?.billsOnceAnswered == true)
                save(job, isBillable: false, opened: ServiceRecord.Fields(of: job), context)
            }
        }
        let opened = ServiceRecord.Fields(of: try crew.job())
        var pass = setup.report
        (pass.revision, pass.outcome) = (2, .belowTrigger)
        await crew.arrive([pass], changedBy: what == "other hand" ? "_dana" : nil)
        try edit(crew) { job, context in
            // The page was open since before the pass.
            if what == "turned off late" { save(job, isBillable: false, opened: opened, context) }
            if what == "answered no" { job.answerAll(bill: false) }
            if what == "answered yes" { job.answerToBill(.undone) }
        }
        var again = setup.report
        again.revision = 3
        await crew.arrive([again])
        let job = try crew.job()
        #expect(job.isBillable == (what == "answered yes"))
        #expect(job.crewReviews == ["other hand": [.otherHand], "answered no": [.changed]][what, default: []])
        #expect(job.isOnHold == (what == "other hand"))
    }

    /// The job as another device has it: of version 3, done again, and never
    /// of the pass before it.
    private func doneAgainElsewhere(_ first: ServiceRecord.Fields, isOlder: Bool, _ context: ModelContext) throws -> ServiceRecord {
        let copy = ServiceRecord(operatorID: "op", sourceKey: "", source: .route)
        first.restore(to: copy)
        copy.takenIn?.revision = 3
        copy.createdAt += isOlder ? -5 : 5
        context.insert(copy)
        return copy
    }

    /// The same by a merge, whichever copy stays: what the owner said of the
    /// pass, or before it, isn't undone by a copy that hadn't heard of it.
    @Test(arguments: ["held", "no charge", "answered no", "answered yes", "off elsewhere"], [false, true])
    func doneAgainInAMergeKeepsTheOwnersWord(_ what: String, _ laterStays: Bool) async throws {
        let setup = try await setup(), crew = setup.crew
        defer { crew.finish() }
        let first = ServiceRecord.Fields(of: try crew.job())
        if what == "no charge" { try edit(crew) { job, _ in job.isBillable = false } }
        var pass = setup.report
        (pass.revision, pass.outcome) = (2, .belowTrigger)
        await crew.arrive([pass])
        try edit(crew) { job, context in
            if what == "answered no" { job.answerAll(bill: false) }
            if what == "answered yes" { job.answerToBill(.undone) }
            let copy = try doneAgainElsewhere(first, isOlder: laterStays, context)
            if what == "off elsewhere" { copy.isBillable = false }
        }
        let context = crew.fresh()
        #expect(ServiceLog.mergeDuplicates(in: context, now: .now + 90_000) == 1)
        let job = try crew.job()
        #expect(job.isBillable == ["held", "answered yes"].contains(what) && !job.isOnHold)
        #expect(job.crewReviews == (what == "answered no" ? [.changed] : []) && !job.hasAnswered(.undone))
        #expect(job.takenIn?.revision == 3 && job.takenIn?.passedAs == nil)
    }

    /// The one done again is on an invoice: the owner had said not to bill it,
    /// so the job says that it changed, whichever copy stays. The bill is as it was.
    @Test(arguments: ["answered no", "answered yes"], [false, true])
    func doneAgainOnAnInvoiceInAMergeTellsTheOwner(_ what: String, _ laterStays: Bool) async throws {
        let setup = try await setup(), crew = setup.crew
        defer { crew.finish() }
        let first = ServiceRecord.Fields(of: try crew.job())
        var pass = setup.report
        (pass.revision, pass.outcome) = (2, .belowTrigger)
        await crew.arrive([pass])
        let context = crew.fresh()
        let invoice = ServiceLog.newDraftInvoice(for: try crew.client(), items: [], operatorID: "op", now: crew.start, in: context)
        let mine = try #require(try context.fetch(FetchDescriptor<ServiceRecord>()).first)
        if what == "answered no" { mine.answerAll(bill: false) } else { mine.answerToBill(.undone) }
        let copy = try doneAgainElsewhere(first, isOlder: laterStays, context)
        copy.invoiceID = invoice.id.uuidString
        let lines = copy.lines
        try context.save()
        #expect(ServiceLog.mergeDuplicates(in: context, now: .now + 90_000) == 1)
        let after = crew.fresh()
        let job = try #require(try after.fetch(FetchDescriptor<ServiceRecord>()).first)
        #expect(job.crewReviews == (what == "answered no" ? [.changed] : []) && !job.hasAnswered(.undone))
        #expect(job.takenIn?.billsOnceAnswered == (what == "answered yes") && job.isBillable == (laterStays || what == "answered yes"))
        #expect(job.lines == lines && job.invoiceID == invoice.id.uuidString)
        #expect(ServiceLog.billingStatus(of: job, in: after) == .invoiced)
    }

    /// Held for a pass here, and done again on an invoice: once that is voided
    /// the job is as billable as it was, not a No Charge nobody chose.
    @Test(arguments: ["merge", "import"])
    func aHeldJobDoneAgainOnAnInvoiceIsBillableAfterIt(_ how: String) async throws {
        let setup = try await setup(), crew = setup.crew
        defer { crew.finish() }
        let first = ServiceRecord.Fields(of: try crew.job())
        var next = setup.report
        (next.revision, next.outcome) = (2, .belowTrigger)
        await crew.arrive([next])
        try #require(try crew.job().isOnHold)
        let context = crew.fresh()
        let invoice = ServiceLog.newDraftInvoice(for: try crew.client(), items: [], operatorID: "op", now: crew.start, in: context)
        if how == "merge" {
            try doneAgainElsewhere(first, isOlder: false, context).invoiceID = invoice.id.uuidString
            try context.save()
            #expect(ServiceLog.mergeDuplicates(in: context, now: .now + 90_000) == 1)
        } else {
            try #require(try context.fetch(FetchDescriptor<ServiceRecord>()).first).invoiceID = invoice.id.uuidString
            try context.save()
            (next.revision, next.outcome) = (3, .done)
            await crew.arrive([next])
        }
        let after = crew.fresh()
        let job = try #require(try after.fetch(FetchDescriptor<ServiceRecord>()).first)
        #expect(job.invoiceID == invoice.id.uuidString && ServiceLog.billingStatus(of: job, in: after) == .invoiced)
        ServiceLog.releaseBilling(of: try #require(ServiceLog.invoice(of: job, in: after)), in: after)
        #expect(ServiceLog.billingStatus(of: job, in: after) == .notBilled && job.crewReviews.isEmpty)
    }

    // MARK: Two copies, and an open page

    /// Both devices' copies are here: each takes the change by what it had,
    /// also when the other has it already.
    @Test(arguments: [false, true])
    func everyCopyTakesTheChange(_ oneHasIt: Bool) async throws {
        let setup = try await setup(), crew = setup.crew
        defer { crew.finish() }
        let first = ServiceRecord.Fields(of: try crew.job())
        if oneHasIt { await crew.arrive([second(setup)]) }
        try edit(crew) { _, context in
            let copy = ServiceRecord(operatorID: "op", sourceKey: "", source: .route)
            first.restore(to: copy)
            context.insert(copy)
        }
        await crew.arrive([second(setup)])
        let jobs = try crew.jobs()
        #expect(jobs.count == 2 && jobs.allSatisfy { $0.lines.map(\.price) == [40, 50, 0] && $0.takenIn?.revision == 2 })
    }

    /// The copy that stays has the earlier version: the merge brings it the
    /// later one as an import would, never over the owner's price or a bill.
    @Test(arguments: ["untouched", "priced", "invoiced"])
    func aMergeTakesInTheLaterVersion(_ what: String) async throws {
        let setup = try await setup(), crew = setup.crew
        defer { crew.finish() }
        let context = crew.fresh()
        let job = try #require(try context.fetch(FetchDescriptor<ServiceRecord>()).first), had = try #require(job.takenIn)
        let copy = ServiceRecord(operatorID: "op", sourceKey: "", source: .route)
        ServiceRecord.Fields(of: job).restore(to: copy)
        // The salt taken off, and other notes and times.
        var taken = had
        (taken.revision, taken.lines, taken.notes) = (2, [had.lines[0]], "Ice by the door")
        (taken.finishedAt, taken.minutes) = (crew.start + 660, 11)
        copy.takeWork(taken, over: had, isBilled: false)
        (copy.createdAt, copy.leftAt) = (job.createdAt + 1, crew.start + 700)
        context.insert(copy)
        if what == "priced" { job.lines[1].price = 45 }
        // The invoice itself hasn't come from iCloud yet.
        if what == "invoiced" { job.invoiceID = UUID().uuidString }
        let before = job.lines
        #expect(ServiceLog.mergeDuplicates(in: context, now: copy.createdAt + 90_000) == 1)

        let keepsSalt = what != "untouched", isBilled = what == "invoiced"
        #expect(job.lines == (keepsSalt ? before : [had.lines[0]]) && job.isBillable)
        #expect(job.takenIn?.revision == 2 && job.takenIn?.notRemoved == (keepsSalt ? [before[1]] : nil))
        #expect(job.crewReviews == (keepsSalt ? [.changed] : []))
        #expect(job.notes == "Ice by the door" && job.leftAt == crew.start + 700)
        #expect(job.minutes == (isBilled ? 10 : 11) && job.performedAt == crew.start + (isBilled ? 600 : 660))
        #expect(job.takenIn?.timesNotApplied == (isBilled ? true : nil))
    }

    /// The owner had the job's page open as a version came in. Saved, what
    /// they typed stands, what they left alone is as it came, and what they
    /// overrode is pointed out.
    @Test func anOpenPageDoesntPutTheOldVersionBack() async throws {
        let setup = try await setup(), crew = setup.crew
        defer { crew.finish() }
        let page = crew.fresh()
        let shown = try #require(try page.fetch(FetchDescriptor<ServiceRecord>()).first)
        let opened = ServiceRecord.Fields(of: shown)
        var lines = shown.lines
        lines[1].price = 45

        await crew.arrive([second(setup)])
        let now = crew.fresh(), job = try #require(try now.fetch(FetchDescriptor<ServiceRecord>()).first)
        try #require(job.takenIn?.revision == 2)
        ServiceLog.update(job, lines: lines, notes: "Ice", performedAt: opened.performedAt, minutes: opened.minutes,
                          isBillable: true, opened: opened, now: crew.start + 90_000, in: now)
        #expect(job.lines.map(\.price) == [40, 45, 0] && job.lines[2].name == "Raked")
        #expect(job.notes == "Ice by the door" && job.minutes == 11 && job.performedAt == crew.start + 660)
        #expect(job.crewReviews == [.changed] && job.takenIn?.notApplied.map(\.name) == ["Salt (5 bags)"])
        // Saved again with nothing new, as typed.
        ServiceLog.update(job, lines: job.lines, notes: "Mine", performedAt: job.performedAt, minutes: 5, isBillable: true,
                          opened: ServiceRecord.Fields(of: job), now: crew.start + 90_000, in: now)
        #expect(job.notes == "Mine" && job.minutes == 5)
    }

    /// The same on a job whose invoice hasn't come from iCloud yet: saving the
    /// page doesn't bring the change onto it.
    @Test func anOpenPageDoesntChangeABilledJob() async throws {
        let setup = try await setup(), crew = setup.crew
        defer { crew.finish() }
        let opened = ServiceRecord.Fields(of: try edit(crew) { job, _ in job.invoiceID = UUID().uuidString })
        let lines = try crew.job().lines
        await crew.arrive([second(setup)])
        try edit(crew) { job, context in
            ServiceLog.update(job, lines: lines, notes: "Ice", performedAt: opened.performedAt, minutes: opened.minutes,
                              isBillable: true, opened: opened, now: crew.start + 90_000, in: context)
        }
        let job = try crew.job()
        #expect(job.lines == lines && job.minutes == 10 && job.crewReviews == [.changed])
        #expect(job.takenIn?.notApplied.map(\.name) == ["Salt (5 bags)", "Raked"] && job.takenIn?.timesNotApplied == true)
    }

    /// Put on hold while the page was open: saving something else, or turning
    /// billing on before the reason could be seen, doesn't take it off.
    @Test(arguments: [true, false])
    func anOpenPageDoesntAnswerAHold(_ wasBillable: Bool) async throws {
        let setup = try await setup(), crew = setup.crew
        defer { crew.finish() }
        let job = try edit(crew) { job, _ in job.isBillable = wasBillable }
        let opened = ServiceRecord.Fields(of: job)
        job.addReviews(["undone"])
        job.holdBillingIfNeeded()
        ServiceLog.update(job, lines: job.lines, notes: "Typed", performedAt: job.performedAt, minutes: 10, isBillable: true,
                          opened: opened, now: crew.start + 90_000, in: try #require(job.modelContext))
        #expect(job.isOnHold && job.notes == "Typed")
    }

    /// What came while the page was open holds nothing: turning billing on
    /// counts, and answers the hold that could be seen.
    @Test(arguments: [false, true])
    func turningBillingOnCountsBesideAChange(_ wasHeld: Bool) async throws {
        let setup = try await setup(), crew = setup.crew
        defer { crew.finish() }
        let job = try edit(crew) { job, _ in
            job.isBillable = false
            if wasHeld { job.addReviews(["undone"]) }
        }
        let opened = ServiceRecord.Fields(of: job)
        job.addReviews(["changed", "clock"])
        ServiceLog.update(job, lines: job.lines, notes: "Ice", performedAt: job.performedAt, minutes: 10, isBillable: true,
                          opened: opened, now: crew.start + 90_000, in: try #require(job.modelContext))
        #expect(job.isBillable && !job.isOnHold && job.crewReviews == [.changed, .clock])
    }

    /// Opened on a visit ticked off, before the first version came.
    @Test func aPageOpenOnATickedVisitKeepsTheReport() async throws {
        let crew = try await Crew()
        defer { crew.finish() }
        let due = try crew.visit(services: [crew.mowing.id.uuidString])
        ServiceLog.complete(due, among: [due], in: crew.harness.context, now: crew.start + 60)
        try crew.harness.context.save()
        let opened = ServiceRecord.Fields(of: try crew.job()), lines = try crew.job().lines
        await crew.arrive([crew.report { $0.notes = "Ice"; $0.customItemNames = ["Raked"] }])
        try edit(crew) { job, context in
            ServiceLog.update(job, lines: lines, notes: "Side gate", performedAt: opened.performedAt, minutes: opened.minutes,
                              isBillable: true, opened: opened, now: crew.start + 90_000, in: context)
        }
        let job = try crew.job()
        #expect(job.notes == "Side gate\nIce" && job.performedAt == crew.start + 600 && job.minutes == 10)
        #expect(job.lines == lines && job.takenIn?.notApplied.map(\.name) == ["Raked"] && job.crewReviews == [.changed])
    }

    // MARK: The helper's clock

    @Test(arguments: [(-3_000.0, true), (-500, false), (6 * 86_400, false), (8 * 86_400, true)])
    func aClockThatIsWrongIsPointedOut(_ savedAfter: Double, _ isDoubtful: Bool) async throws {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        #expect(CrewImportRules.isClockDoubtful(finishedAt: now, savedAt: now + savedAfter) == isDoubtful)
        #expect(!CrewImportRules.isClockDoubtful(finishedAt: now, savedAt: nil))
        let crew = try await Crew()
        defer { crew.finish() }
        // iCloud has it 700 seconds after the start.
        await crew.arrive([crew.report(after: (700 - 600 - savedAfter) / 60)])
        let job = try crew.job()
        #expect(job.crewReviews == (isDoubtful ? [.clock] : []) && job.isBillable)
    }

    /// Stored before the later fields were there.
    @Test func whatWasStoredBeforeStillReads() throws {
        let stored = Data(#"{"revision":1,"lines":[],"notes":"Ice","minutes":10,"notApplied":[]}"#.utf8)
        #expect(ServiceRecord.takenIn(stored) == CrewTakenIn(revision: 1, notes: "Ice", minutes: 10))
    }
}
