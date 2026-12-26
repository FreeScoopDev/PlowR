import CloudKit
import Foundation
import SwiftData
import Testing
import UIKit
@testable import PlowR

/// Crew Work: every reason a helper's work needs the owner, with its words,
/// its buttons, and what each does; Home's number; and what is listed.
@MainActor
struct CrewWorkTests {
    private typealias Crew = CrewImporterTests.Crew
    typealias Action = CrewLookReason.Action

    private func looks(_ crew: Crew, in context: ModelContext? = nil) -> [CrewLook] {
        CrewWork.needsALook(operatorID: "op", waiting: crew.sync.waitingWork, now: crew.start, in: context ?? crew.fresh())
    }

    private func reasons(_ crew: Crew) throws -> [CrewLookReason] {
        let looks = looks(crew)
        try #require(looks.count == 1, "\(looks.map(\.id))")
        return looks[0].reasons
    }

    /// As the button does it, then read from what was saved.
    private func tap(_ action: Action, _ kind: CrewLookReason.Kind, _ crew: Crew) throws {
        let context = crew.fresh()
        let look = try #require(looks(crew, in: context).first { $0.reasons.contains { $0.kind == kind } })
        guard case .job(let job) = look.subject else { throw CocoaError(.featureUnsupported) }
        #expect(CrewWork.answer(action, to: kind, on: job, in: context) == nil)
    }

    private func edit(_ crew: Crew, _ change: (ServiceRecord) throws -> Void) throws {
        let context = crew.fresh()
        for job in try context.fetch(FetchDescriptor<ServiceRecord>()) where !job.crewReportID.isEmpty { try change(job) }
        try context.save()
    }

    private func offered(_ crew: Crew) -> [Double] {
        WorkBilling.unbilledWork(in: nil, operatorID: "op", in: crew.fresh()).map(\.total)
    }

    private func bill(_ crew: Crew) throws {
        let context = crew.fresh()
        let work = try #require(WorkBilling.unbilledWork(in: nil, operatorID: "op", in: context).first)
        _ = try #require(WorkBilling.invoice(work, operatorID: "op", in: context))
        try context.save()
    }

    private func ownJob(_ crew: Crew) throws {
        let context = crew.fresh(), job = ServiceRecord(operatorID: "op", sourceKey: "stop:own:1", source: .route)
        (job.clientID, job.propertyID, job.clientName) = (crew.pat.id.uuidString, crew.pat.id.uuidString, crew.pat.name)
        (job.runID, job.stopID, job.runDay) = ("own", "s", crew.start - 3_600)
        (job.startedAt, job.performedAt) = (crew.start, crew.start + 600)
        job.lines = [ServiceRecord.Line(serviceID: "", name: "Mine", unitType: "flat", price: 60)]
        context.insert(job)
        try context.save()
    }

    private func pass(_ report: CrewStopReport, _ outcome: CrewStopReport.Outcome = .belowTrigger, revision: Int = 2) -> CrewStopReport {
        var pass = report
        (pass.revision, pass.outcome) = (revision, outcome)
        if outcome == .cantService { pass.cantServiceReason = "Gate locked" }
        return pass
    }

    // MARK: Each reason

    @Test func plainWorkNeedsNothing() async throws {
        let crew = try await Crew()
        defer { crew.finish() }
        await crew.arrive([crew.report()])
        #expect(looks(crew).isEmpty && offered(crew) == [40])
        #expect(try CrewWork.reasons(for: crew.job(), isAvailable: true, in: crew.fresh()).isEmpty)
    }

    /// A held job's page says why with crew sharing on, and nothing with it off.
    @Test(arguments: [true, false])
    func aJobsPageAsksOnlyWithTheSwitchOn(_ isOn: Bool) async throws {
        let crew = try await Crew()
        defer { crew.finish() }
        let report = crew.report()
        await crew.arrive([report])
        await crew.arrive([pass(report)])
        let context = crew.fresh(), job = try #require(try context.fetch(FetchDescriptor<ServiceRecord>()).first)
        #expect(job.isOnHold && CrewWork.reasons(for: job, isAvailable: isOn, in: context).map(\.kind) == (isOn ? [.becamePass] : []))
    }

    @Test(arguments: [Action.billToo, .dontBillThis, .billInstead], [false, true])
    func twoPeople(_ action: Action, ownIsInvoiced: Bool) async throws {
        let crew = try await Crew()
        defer { crew.finish() }
        try ownJob(crew)
        if ownIsInvoiced { try bill(crew) }
        await crew.arrive([crew.report()])
        let reason = try #require(try reasons(crew).first)
        #expect(reason.kind == .twoPeople && reason.text.hasPrefix("You and Mike both recorded Pat Doe on"))
        #expect(reason.text.contains("Mike's job won't be billed until you choose."))
        #expect(reason.text.contains("Yours is on invoice") == ownIsInvoiced)
        #expect(reason.actions == [.billToo, .dontBillThis] + (ownIsInvoiced ? [] : [.billInstead]))
        guard reason.actions.contains(action) else {
            // Not offered, so it does nothing.
            try tap(action, .twoPeople, crew)
            #expect(looks(crew).count == 1)
            return
        }
        try tap(action, .twoPeople, crew)
        let own: Double = ownIsInvoiced ? 0 : 60
        let owed: [Action: Double] = [.billToo: own + 40, .dontBillThis: own, .billInstead: 40]
        #expect(looks(crew).isEmpty && offered(crew).reduce(0, +) == owed[action])
        #expect(try crew.jobs().allSatisfy { !$0.isOnHold })
    }

    @Test(arguments: [Action.billIt, .dontBillIt, .deleteJob], [CrewStopReport.Outcome.belowTrigger, .cantService])
    func becameAPass(_ action: Action, _ outcome: CrewStopReport.Outcome) async throws {
        let crew = try await Crew()
        defer { crew.finish() }
        let report = crew.report()
        await crew.arrive([report])
        await crew.arrive([pass(report, outcome)])
        let what = outcome == .cantService ? "couldn't service" : "below trigger"
        #expect(try reasons(crew) == [.init(kind: .becamePass, text: "Mike changed this job to \(what). It won't be billed until you choose.",
                                            actions: [.billIt, .dontBillIt, .deleteJob])])
        try tap(action, .becamePass, crew)
        #expect(looks(crew).isEmpty && offered(crew) == (action == .billIt ? [40] : []))
        #expect(try crew.jobs().count == (action == .deleteJob ? 0 : 1))
        guard action == .deleteJob else { return }
        // Deleted for good, and said so: a later change asks first.
        await crew.arrive([pass(report, outcome, revision: 3)])
        #expect(try crew.jobs().isEmpty && crew.holds == [.changedAfterDelete])
    }

    @Test(arguments: [Action.isRight, .dontBillIt], [false, true])
    func changedByAnother(_ action: Action, wasNoCharge: Bool) async throws {
        let crew = try await Crew()
        defer { crew.finish() }
        let report = crew.report()
        await crew.arrive([report])
        if wasNoCharge { try edit(crew) { $0.isBillable = false } }
        var again = report
        again.revision = 2
        await crew.arrive([again], changedBy: "_dana")
        #expect(try reasons(crew) == [.init(kind: .otherHand, text: "This job was recorded by Mike and changed from someone else's phone. "
            + "Check it before you bill it.", actions: [.isRight, .dontBillIt])])
        try tap(action, .otherHand, crew)
        // Right isn't billable: a job that was no charge stays so.
        #expect(looks(crew).isEmpty && offered(crew) == (action == .isRight && !wasNoCharge ? [40] : []))
    }

    /// With something else still holding it, It's Right bills nothing.
    @Test func rightIsOnlyAboutItsOwnReason() async throws {
        let crew = try await Crew()
        defer { crew.finish() }
        let report = crew.report()
        await crew.arrive([report])
        await crew.arrive([pass(report)], changedBy: "_dana")
        #expect(try reasons(crew).map(\.kind) == [.becamePass, .otherHand])
        try tap(.isRight, .otherHand, crew)
        #expect(try reasons(crew).map(\.kind) == [.becamePass] && offered(crew).isEmpty && !crew.job().isBillable)
        try tap(.billIt, .becamePass, crew)
        #expect(looks(crew).isEmpty && offered(crew) == [40])
    }

    /// Held on two devices by two days: the question is about one of them, so
    /// the answer that takes the other job off the bill isn't offered.
    @Test func heldForTwoDaysOffersNoInstead() async throws {
        let crew = try await Crew()
        defer { crew.finish() }
        try ownJob(crew)
        await crew.arrive([crew.report()])
        #expect(try reasons(crew).first?.actions == [.billToo, .dontBillThis, .billInstead])
        try edit(crew) { job in
            let day = try #require(job.holdDays.first), before = CrewHoldDay(of: crew.start - 90_000, calendar: .current)
            try #require(day != before)
            job.addReviews([CrewReview.twoPeople.rawValue, before.stored])
        }
        #expect(try reasons(crew).first?.actions == [.billToo, .dontBillThis])
        try tap(.billInstead, .twoPeople, crew)
        #expect(offered(crew) == [60])
        try tap(.billToo, .twoPeople, crew)
        #expect(offered(crew) == [100])
    }

    /// Only what is charged needs a price: not what a contract covers.
    @Test func aCoveredServiceNeedsNoPrice() async throws {
        let crew = try await Crew()
        defer { crew.finish() }
        let contract = Contract(name: "Season", startDate: crew.start - 86_400, endDate: crew.start + 86_400, operatorID: "op")
        (contract.clientID, contract.placeIDs) = (crew.pat.id.uuidString, [crew.pat.id.uuidString])
        (contract.pricingRaw, contract.price, contract.signedAt) = ("season", 75, crew.start - 86_400)
        contract.serviceIDs = [crew.mowing.id.uuidString]
        crew.harness.context.insert(contract)
        try crew.harness.context.save()
        await crew.arrive([crew.report { $0.customItemNames = ["Raked"] }])
        try edit(crew) { job in
            job.lines = job.lines.map { line in
                var line = line
                (line.price, line.needsPrice) = (0, true)
                return line
            }
        }
        #expect(try crew.job().lines.count == 2)
        #expect(try reasons(crew).map(\.text) == ["1 service needs a price before this job can be billed."])
    }

    @Test func aServiceWithNoPrice() async throws {
        let crew = try await Crew()
        defer { crew.finish() }
        await crew.arrive([crew.report {
            $0.completedServiceIDs.append("gone")
            ($0.quantities, $0.serviceNames) = (["", ""], ["Mowing", "Raking"])
        }])
        #expect(try reasons(crew) == [.init(kind: .needsPrice, text: "1 service needs a price before this job can be billed.", actions: [.openJob])])
        #expect(offered(crew).isEmpty)
        try edit(crew) { job in
            job.lines = job.lines.map { line in
                var line = line
                if line.needsPrice == true { (line.price, line.needsPrice) = (5, nil) }
                return line
            }
        }
        #expect(looks(crew).isEmpty && offered(crew) == [45])
    }

    /// What was kept apart is seen, and Keep Mine or Dismiss ends the asking
    /// without touching the job.
    @Test(arguments: [false, true])
    func changedAfterTheOwner(isInvoiced: Bool) async throws {
        let crew = try await Crew()
        defer { crew.finish() }
        let report = crew.report()
        await crew.arrive([report])
        if isInvoiced { try bill(crew) } else {
            try edit(crew) { job in
                let opened = ServiceRecord.Fields(of: job)
                var lines = job.lines
                lines[0].price = 55
                ServiceLog.update(job, lines: lines, notes: job.notes, performedAt: job.performedAt, minutes: job.minutes,
                                  isBillable: true, opened: opened, in: job.modelContext!)
            }
        }
        var again = report
        (again.revision, again.minutes, again.finishedAt) = (2, 30, report.finishedAt?.addingTimeInterval(1_200))
        again.completedServiceIDs.append("raking")
        (again.quantities, again.serviceNames) = (["", ""], ["Mowing", "Raking"])
        await crew.arrive([again])
        let before = try crew.job().lines
        let text = isInvoiced ? "Mike changed this job after it was invoiced. The invoice was not changed."
            : "Mike changed this job after you edited it. Your version was kept."
        let end: Action = isInvoiced ? .dismiss : .keepMine, kind: CrewLookReason.Kind = isInvoiced ? .changedAfterInvoice : .changed
        let found = try #require(try reasons(crew).first { $0.kind == kind })
        #expect(found.text == text && found.actions == [.seeChanges, end])
        let locked = try ServiceLog.servicesLocked(crew.job(), in: crew.fresh())
        #expect(CrewWork.changesNote(isLocked: locked) == "Your job is as you left it. " + (isInvoiced
            ? "It's on an invoice, so its services are fixed. To change them, edit the invoice."
            : "To use any of this, change it on the job's page."))
        try tap(end, kind, crew)
        #expect(!looks(crew).contains { $0.reasons.contains { $0.kind == kind } })
        #expect(try crew.job().lines == before && crew.job().takenIn?.notApplied.isEmpty == true)
    }

    /// The invoice doesn't follow a pass, and nothing can be billed twice.
    @Test func aPassAfterTheInvoiceIsOnlyPointedOut() async throws {
        let crew = try await Crew()
        defer { crew.finish() }
        let report = crew.report()
        await crew.arrive([report])
        try bill(crew)
        await crew.arrive([pass(report)])
        #expect(try reasons(crew).map(\.kind) == [.changedAfterInvoice])
        try tap(.dismiss, .changedAfterInvoice, crew)
        #expect(looks(crew).isEmpty && offered(crew).isEmpty)
        #expect(try !crew.job().invoiceID.isEmpty)
    }

    @Test(arguments: [Action.add, .dismiss])
    func aVisitAlreadyTickedOff(_ action: Action) async throws {
        let crew = try await Crew()
        defer { crew.finish() }
        await crew.arrive([crew.report()])
        let salting = ServiceRecord.Line(serviceID: "", name: "Salting", unitType: "flat", price: 25)
        try edit(crew) { job in
            var taken = try #require(job.takenIn)
            (taken.keepsVisitsLines, taken.notApplied) = (true, [salting])
            job.takenIn = taken
            job.addReviews(["changed"])
        }
        #expect(try reasons(crew) == [.init(kind: .alreadyTicked, text: "Mike also recorded: Salting.", actions: [.add, .dismiss])])
        try tap(action, .alreadyTicked, crew)
        #expect(looks(crew).isEmpty && offered(crew) == [action == .add ? 65 : 40])
    }

    @Test func aClockThatMayBeWrong() async throws {
        let crew = try await Crew()
        defer { crew.finish() }
        await crew.arrive([crew.report()])
        try edit(crew) { $0.addReviews(["clock"]) }
        #expect(try reasons(crew) == [.init(kind: .clock, text: "The clock on Mike's phone may be wrong. Check this job's date and time.",
                                            actions: [.openJob, .isRight])])
        #expect(offered(crew) == [40])   // it holds nothing
        try tap(.isRight, .clock, crew)
        #expect(looks(crew).isEmpty && offered(crew) == [40])
    }

    // MARK: No client

    private func strayReport(_ crew: Crew) -> CrewStopReport {
        crew.report { ($0.clientID, $0.clientName) = ("", "Corner Lot") }
    }

    private func facts(_ crew: Crew) -> CrewWork.Facts { CrewWork.Facts(in: crew.fresh()) }

    @Test func aStopWithNoClientIsAskedAboutOnce() async throws {
        let crew = try await Crew()
        defer { crew.finish() }
        await crew.arrive([strayReport(crew)])
        let job = try crew.job()
        let reason = try #require(CrewWork.reasons(for: [job], facts: facts(crew), in: crew.fresh()).first)
        #expect(reason == .init(kind: .noClient, text: "This stop isn't linked to a client, so the job can't be billed.",
                                actions: [.chooseClient, .dismiss]))
        try edit(crew) { $0.needsNoClient() }
        #expect(try !CrewWork.reasons(for: [crew.job()], facts: facts(crew), in: crew.fresh()).contains { $0.kind == .noClient })
    }

    /// Dismissed, it is asked about nowhere, and its own page still has Choose
    /// Client, until it has one.
    @Test func aDismissedStopCanStillBeGivenAClient() async throws {
        let crew = try await Crew()
        defer { crew.finish() }
        await crew.arrive([strayReport(crew)])
        func onItsPage() throws -> [[Action]] {
            let context = crew.fresh(), job = try #require(try context.fetch(FetchDescriptor<ServiceRecord>()).first)
            return CrewWork.reasons(for: job, isAvailable: true, in: context).filter { $0.kind == .noClient }.map(\.actions)
        }
        #expect(try onItsPage() == [[.chooseClient, .dismiss]] && CrewWork.jobCount(looks(crew)) == 1)
        try tap(.dismiss, .noClient, crew)
        #expect(try looks(crew).isEmpty && onItsPage() == [[.chooseClient]])
        #expect(try choose(crew) == nil)
        #expect(try looks(crew).isEmpty && onItsPage().isEmpty && offered(crew) == [40])
    }

    /// A deleted client's kept job that wasn't billed is asked about, and not
    /// while clients may still be on their way. One that was, or is no charge,
    /// has nothing to ask.
    @Test(arguments: ["unbilled", "billed", "no charge"])
    func aDeletedClientsKeptJob(_ what: String) async throws {
        let crew = try await Crew()
        defer { crew.finish() }
        await crew.arrive([crew.report()])
        if what == "billed" { try bill(crew) }
        if what == "no charge" { try edit(crew) { $0.isBillable = false } }
        let context = crew.fresh()
        let client = try #require(try context.fetch(FetchDescriptor<Client>()).first { $0.name == "Pat Doe" })
        ClientRemoval.delete(client, keepingRecords: true, in: context)
        let kinds = looks(crew).flatMap(\.reasons).map(\.kind)
        #expect(try crew.jobs().count == 1 && kinds == (what == "unbilled" ? [.noClient] : []))
        let early = CrewWork.Facts(in: crew.fresh(), clientsAreHere: false)
        #expect(try CrewWork.reasons(for: [crew.job()], facts: early, in: crew.fresh()).isEmpty)
    }

    /// Choose Client: priced from the catalog, on the client's page, in their
    /// totals, and billable. A failed save leaves all of it as it was.
    @Test(arguments: [false, true])
    func chooseClient(fails: Bool) async throws {
        let crew = try await Crew()
        defer { crew.finish() }
        // Priced by the area, which only the place knows.
        let zone = PropertyZone(label: "Front")
        zone.areaSquareFeet = 2_000
        crew.harness.context.insert(zone)
        zone.client = crew.pat
        (crew.mowing.unitType, crew.mowing.pricePerUnit) = ("perSqFt", 0.02)
        try crew.harness.context.save()
        await crew.arrive([strayReport(crew)])
        #expect(try offered(crew).isEmpty && crew.job().lines.map(\.needsPrice) == [true])
        let context = crew.fresh()
        let client = try #require(try context.fetch(FetchDescriptor<Client>()).first { $0.name == "Pat Doe" })
        let job = try #require(try context.fetch(FetchDescriptor<ServiceRecord>()).first), visits = client.totalVisits
        let failure = CrewWork.chooseClient(client, at: Place.main(of: client), for: job, in: context) {
            if fails { throw CocoaError(.fileWriteOutOfSpace) }
            try $0.save()
        }
        #expect((failure != nil) == fails)
        let after = try crew.job()
        #expect(after.clientID == (fails ? "" : client.id.uuidString) && job.clientID == after.clientID)
        #expect(offered(crew) == (fails ? [] : [40]))
        #expect(try crew.client().totalVisits == visits + (fails ? 0 : 1))
        #expect(!after.lines.contains { $0.needsPrice == true } || fails)
    }

    /// Choose Client, Pat, for the job that came with none.
    @discardableResult
    private func choose(_ crew: Crew, property: String = "") throws -> SaveOrAlert.Failure? {
        let context = crew.fresh()
        let client = try #require(try context.fetch(FetchDescriptor<Client>()).first { $0.name == "Pat Doe" })
        let job = try #require(try context.fetch(FetchDescriptor<ServiceRecord>()).first { !$0.crewReportID.isEmpty })
        return CrewWork.chooseClient(client, at: try #require(Place.of(client, propertyID: property)), for: job, in: context)
    }

    /// The day's visit is the job's, as for any helper's job: on the invoice
    /// made ahead for it, and done.
    @Test(arguments: [false, true])
    func aChosenClientsVisitIsTaken(isInvoicedAhead: Bool) async throws {
        let crew = try await Crew()
        defer { crew.finish() }
        let due = try crew.visit(), context = crew.harness.context
        var number = ""
        if isInvoicedAhead {
            let invoice = ServiceLog.newDraftInvoice(for: crew.pat, items: [], operatorID: "op", now: crew.start, in: context)
            ServiceLog.link(due, to: invoice, in: context)
            try context.save()
            number = invoice.id.uuidString
        }
        await crew.arrive([strayReport(crew)])
        #expect(try crew.visits().map(\.status) == [.scheduled] && crew.job().visitID.isEmpty)
        #expect(try choose(crew) == nil)
        let job = try crew.job(), visit = try #require(try crew.visits().first)
        #expect(job.invoiceID == number && offered(crew) == (isInvoicedAhead ? [] : [40]))
        #expect(job.visitID == due.id.uuidString && job.sourceKey == ServiceLog.visitKey(due.id))
        #expect(visit.status == .completed && visit.completedAt == job.performedAt && visit.serviceLogged)
        // Complete on a screen still open, or Past Due's Done: no second job.
        for isPastDue in [false, true] {
            let context = crew.fresh(), visits = try context.fetch(FetchDescriptor<ScheduledVisit>())
            let visit = try #require(visits.first)
            ServiceLog.complete(visit, among: visits, in: context, linking: isPastDue ? ServiceLog.routeJob(for: visit, in: context) : nil)
            try context.save()
            #expect(try crew.jobs().count == 1 && offered(crew) == (isInvoicedAhead ? [] : [40]))
        }
    }

    /// The other device's copy of the one job there is.
    private func addCopy(_ crew: Crew, _ change: (inout ServiceRecord.Line) -> Void = { _ in }) throws {
        let context = crew.fresh(), job = try #require(try context.fetch(FetchDescriptor<ServiceRecord>()).first)
        let copy = ServiceRecord(operatorID: "op", sourceKey: job.sourceKey, source: job.source)
        (copy.clientID, copy.propertyID, copy.clientName) = (job.clientID, job.propertyID, job.clientName)
        (copy.runID, copy.stopID, copy.runDay, copy.performedAt) = (job.runID, job.stopID, job.runDay, job.performedAt)
        (copy.crewReportID, copy.performedByID, copy.performedByName) = (job.crewReportID, job.performedByID, job.performedByName)
        copy.lines = job.lines.map { line in
            var line = line
            change(&line)
            return line
        }
        context.insert(copy)
        try context.save()
    }

    /// The helper has since passed the stop: its client's visit stays due, and
    /// the invoice made ahead isn't the job's, whether the owner has said not
    /// to bill it or not yet. Billed after all, by their answer, on the job's
    /// page, or because the helper says done again, it takes the visit, once.
    @Test(arguments: ["Bill It", "its page", "done again"], [false, true])
    func aPassedStopTakesNoVisitUntilItIsBilled(_ how: String, isInvoicedAhead: Bool) async throws {
        let crew = try await Crew()
        defer { crew.finish() }
        let due = try crew.visit(), context = crew.harness.context
        due.isRecurring = true
        var number = ""
        if isInvoicedAhead {
            let invoice = ServiceLog.newDraftInvoice(for: crew.pat, items: [], operatorID: "op", now: crew.start, in: context)
            ServiceLog.link(due, to: invoice, in: context)
            number = invoice.id.uuidString
        }
        try context.save()
        let report = strayReport(crew)
        await crew.arrive([report])
        await crew.arrive([pass(report, .cantService)])
        if how == "its page" { try tap(.dontBillIt, .becamePass, crew) }
        #expect(try choose(crew) == nil)
        let passed = try crew.job()
        #expect(passed.clientID == crew.pat.id.uuidString && passed.visitID.isEmpty && passed.invoiceID.isEmpty)
        #expect(passed.visitLeftDue == due.id.uuidString)
        #expect(try crew.visits().map(\.status) == [.scheduled] && offered(crew).isEmpty)
        try await billAfterAll(how, report, crew)
        let job = try crew.job()
        #expect(job.isBillable && job.visitID == due.id.uuidString && job.invoiceID == number && job.visitLeftDue == nil)
        #expect(try crew.visits().map(\.status) == [.completed, .scheduled] && offered(crew) == (isInvoicedAhead ? [] : [40]))
    }

    /// The job of `report`, passed since, is billed after all.
    private func billAfterAll(_ how: String, _ report: CrewStopReport, _ crew: Crew) async throws {
        switch how {
        case "Bill It": try tap(.billIt, .becamePass, crew)
        case "its page": try edit(crew) { try turnBilling(on: true, $0) }
        default:
            var again = report
            again.revision = 3
            await crew.arrive([again])
        }
    }

    /// Bill for This Work, on the job's page.
    private func turnBilling(on isOn: Bool, _ job: ServiceRecord) throws {
        ServiceLog.update(job, lines: job.lines, notes: job.notes, performedAt: job.performedAt, minutes: job.minutes,
                          isBillable: isOn, in: try #require(job.modelContext))
    }

    /// No visit was there to leave due. One booked since, to go back that
    /// afternoon, is work still to be done, whatever is billed for the trip.
    @Test(arguments: ["Bill It", "its page", "done again"], [false, true])
    func aVisitBookedAfterAPassStaysDue(_ how: String, isChosen: Bool) async throws {
        let crew = try await Crew()
        defer { crew.finish() }
        let report = isChosen ? strayReport(crew) : crew.report(), context = crew.harness.context
        await crew.arrive([report])
        await crew.arrive([pass(report, .cantService)])
        if isChosen { #expect(try choose(crew) == nil) }
        let back = try crew.visit(at: crew.start + 10_800)
        back.isRecurring = true
        ServiceLog.link(back, to: ServiceLog.newDraftInvoice(for: crew.pat, items: [], operatorID: "op", now: crew.start, in: context), in: context)
        try context.save()
        if how == "its page" { try tap(.dontBillIt, .becamePass, crew) }
        try await billAfterAll(how, report, crew)
        CrewTwoPeople.keep(in: crew.fresh())
        let job = try crew.job()
        #expect(job.isBillable && job.visitID.isEmpty && job.invoiceID.isEmpty && offered(crew) == [40])
        #expect(try crew.visits().map(\.status) == [.scheduled])
        // Done in Past Due, later: the visit's work is a job of its own. (Done
        // again, the helper's job is an ordinary one, and may be the visit's.)
        guard how != "done again" else { return }
        let later = crew.fresh(), visits = try later.fetch(FetchDescriptor<ScheduledVisit>())
        let visit = try #require(visits.first)
        ServiceLog.complete(visit, among: visits, in: later, now: crew.start, linking: ServiceLog.routeJob(for: visit, in: later))
        try later.save()
        let jobs = try crew.jobs()
        #expect(jobs.count == 2 && jobs.contains { $0.crewReportID.isEmpty && $0.sourceKey == ServiceLog.visitKey(back.id) })
        #expect(jobs.allSatisfy { $0.crewReportID.isEmpty || $0.visitID.isEmpty })
    }

    /// The visit left due is the one taken, though another was booked since.
    /// Moved to another day, or done by now, it isn't the job's any more.
    @Test(arguments: ["beside another", "passed again", "moved", "done", "canceled"])
    func onlyTheVisitLeftDueIsTaken(_ what: String) async throws {
        let crew = try await Crew()
        defer { crew.finish() }
        let due = try crew.visit(), report = strayReport(crew)
        await crew.arrive([report])
        await crew.arrive([pass(report)])
        #expect(try choose(crew) == nil)
        let context = crew.fresh(), visits = try context.fetch(FetchDescriptor<ScheduledVisit>())
        let visit = try #require(visits.first)
        switch what {
        case "beside another": _ = try crew.visit(at: crew.start + 10_800)
        case "moved": visit.scheduledDate = crew.start + 3 * 86_400
        case "passed again": break
        case "done": ServiceLog.complete(visit, among: visits, in: context, now: crew.start)
        default: visit.status = .cancelled
        }
        try context.save()
        if what == "passed again" { await crew.arrive([pass(report, .cantService, revision: 3)]) }
        try tap(.billIt, .becamePass, crew)
        let job = try #require(try crew.jobs().first { !$0.crewReportID.isEmpty }), statuses = try crew.visits().map(\.status)
        #expect(job.visitLeftDue == nil && job.visitID == (["beside another", "passed again"].contains(what) ? due.id.uuidString : ""))
        let expected: [String: [VisitStatus]] = ["beside another": [.completed, .scheduled], "passed again": [.completed], "moved": [.scheduled], "done": [.completed]]
        #expect(statuses == expected[what] ?? [.cancelled])
    }

    /// Not billed, the passed stop isn't the visit's work: Past Due's Done
    /// records the owner's own.
    @Test func aPassedStopIsntTheWorkOfAVisitDoneLater() async throws {
        let crew = try await Crew()
        defer { crew.finish() }
        let due = try crew.visit(services: [crew.mowing.id.uuidString]), report = strayReport(crew)
        await crew.arrive([report])
        await crew.arrive([pass(report, .cantService)])
        #expect(try choose(crew) == nil)
        try tap(.dontBillIt, .becamePass, crew)
        let context = crew.fresh(), visits = try context.fetch(FetchDescriptor<ScheduledVisit>())
        let visit = try #require(visits.first)
        #expect(visit.status == .scheduled)
        ServiceLog.complete(visit, among: visits, in: context, now: crew.start, linking: ServiceLog.routeJob(for: visit, in: context))
        try context.save()
        let jobs = try crew.jobs(), own = try #require(jobs.first { $0.crewReportID.isEmpty })
        #expect(jobs.count == 2 && own.isBillable && own.sourceKey == ServiceLog.visitKey(due.id) && offered(crew) == [40])
        #expect(jobs.allSatisfy { $0.crewReportID.isEmpty || !$0.isBillable && $0.visitID.isEmpty })
    }

    /// A helper's job that was never passed takes no visit booked after it:
    /// not when its billing is turned off and on, nor with a later version.
    @Test(arguments: ["its page", "a later version"])
    func anOrdinaryJobTakesNoLaterVisit(_ how: String) async throws {
        let crew = try await Crew()
        defer { crew.finish() }
        let report = crew.report()
        await crew.arrive([report])
        _ = try crew.visit()
        if how == "its page" {
            for isOn in [false, true] { try edit(crew) { try turnBilling(on: isOn, $0) } }
        } else {
            var later = report
            (later.revision, later.notes) = (2, "Gate was open")
            await crew.arrive([later])
            #expect(try crew.job().notes == "Gate was open")
        }
        let job = try crew.job()
        #expect(try job.isBillable && job.visitID.isEmpty && crew.visits().map(\.status) == [.scheduled])
    }

    /// Billing turned on, on the page of one of two copies. The other is on an
    /// invoice already: the visit stays due. It waits for the same answer:
    /// both have the visit.
    @Test(arguments: [false, true])
    func aJobsPageGoesByEveryCopy(isOtherInvoiced: Bool) async throws {
        let crew = try await Crew()
        defer { crew.finish() }
        let due = try crew.visit(), report = strayReport(crew)
        await crew.arrive([report])
        await crew.arrive([pass(report)])
        #expect(try choose(crew) == nil)
        try addCopy(crew)
        let context = crew.fresh(), jobs = try context.fetch(FetchDescriptor<ServiceRecord>())
        let mine = try #require(jobs.first { $0.takenIn != nil }), other = try #require(jobs.first { $0.takenIn == nil })
        (other.crewReportData, other.crewReviewRaw, other.isBillable) = (mine.crewReportData, mine.crewReviewRaw, false)
        if isOtherInvoiced { other.invoiceID = "made" }
        try turnBilling(on: true, mine)
        try context.save()
        #expect(try crew.visits().map(\.status) == [isOtherInvoiced ? .scheduled : .completed])
        #expect(try crew.jobs().allSatisfy { $0.visitID == (isOtherInvoiced ? "" : due.id.uuidString) })
    }

    /// The visit hadn't reached the device whose copy stays, so only the other
    /// copy says which one was left due.
    @Test func aMergeKeepsWhichVisitWasLeftDue() async throws {
        let crew = try await Crew()
        defer { crew.finish() }
        let due = try crew.visit(), report = strayReport(crew)
        await crew.arrive([report])
        await crew.arrive([pass(report)])
        #expect(try choose(crew) == nil)
        try addCopy(crew)
        let context = crew.fresh(), jobs = try context.fetch(FetchDescriptor<ServiceRecord>())
        let mine = try #require(jobs.first { $0.takenIn != nil }), other = try #require(jobs.first { $0.takenIn == nil })
        (other.crewReportData, other.crewReviewRaw, other.isBillable) = (mine.crewReportData, mine.crewReviewRaw, false)
        mine.setVisitLeftDue(nil)
        mine.answerToBill(.undone)
        #expect(ServiceLog.mergeDuplicates(in: context, now: .now + 90_000) == 1)
        #expect(try crew.job().id == mine.id && crew.job().visitLeftDue == due.id.uuidString)
        CrewTwoPeople.keep(in: context)
        #expect(try crew.job().visitID == due.id.uuidString && crew.visits().map(\.status) == [.completed])
    }

    /// The client chosen on one device and Bill It tapped on another, and
    /// iCloud has brought both to the one job. While there may be more to
    /// come, such as the job that has the visit, it waits.
    @Test func aPassedStopBilledOnAnotherDeviceTakesItsVisit() async throws {
        let crew = try await Crew()
        defer { crew.finish() }
        let due = try crew.visit(), report = strayReport(crew)
        await crew.arrive([report])
        await crew.arrive([pass(report)])
        #expect(try choose(crew) == nil)
        try edit(crew) { $0.answerToBill(.undone) }
        let context = crew.fresh()
        #expect(try !CrewTwoPeople.settle(isAllHere: false, in: context))
        #expect(try CrewTwoPeople.settle(in: context) && !CrewTwoPeople.settle(in: context))
        try context.save()
        let job = try crew.job()
        #expect(job.sourceKey == ServiceLog.visitKey(due.id) && job.visitID == due.id.uuidString && job.visitLeftDue == nil)
        #expect(try crew.visits().map(\.status) == [.completed] && offered(crew) == [40])
    }

    /// Told to bill it first, and whose it is afterwards.
    @Test func aPassedStopBilledFirstTakesItsClientsVisit() async throws {
        let crew = try await Crew()
        defer { crew.finish() }
        _ = try crew.visit()
        let report = strayReport(crew)
        await crew.arrive([report])
        await crew.arrive([pass(report)])
        try tap(.billIt, .becamePass, crew)
        #expect(try crew.visits().map(\.status) == [.scheduled] && choose(crew) == nil)
        #expect(try crew.visits().map(\.status) == [.completed] && offered(crew) == [40])
    }

    /// A run that went past midnight: the visit of the day it began, not of
    /// the day the work was done.
    @Test func aChosenClientsVisitIsOfTheRunsDay() async throws {
        let crew = try await Crew()
        defer { crew.finish() }
        let before = try #require(Calendar.current.date(byAdding: .day, value: -1, to: crew.start))
        let night = try crew.visit(at: before)
        _ = try crew.visit()
        await crew.arrive([strayReport(crew)])
        try edit(crew) { $0.runDay = before }
        #expect(try choose(crew) == nil)
        #expect(try crew.job().visitID == night.id.uuidString && crew.visits().map(\.status) == [.completed, .scheduled])
    }

    @Test func everyCopyOfAChosenClientsJobHasTheVisit() async throws {
        let crew = try await Crew()
        defer { crew.finish() }
        let due = try crew.visit()
        await crew.arrive([strayReport(crew)])
        try addCopy(crew)
        #expect(try choose(crew) == nil)
        let jobs = try crew.jobs()
        #expect(jobs.count == 2 && jobs.allSatisfy { $0.sourceKey == ServiceLog.visitKey(due.id) && $0.visitID == due.id.uuidString })
    }

    /// Two visits there that day: which one can't be told. One at their other
    /// place is another place's work.
    @Test(arguments: [false, true])
    func aVisitThatMayNotBeTheJobsStaysDue(isOtherPlace: Bool) async throws {
        let crew = try await Crew()
        defer { crew.finish() }
        if isOtherPlace {
            let context = crew.harness.context, rental = Property(label: "Rental", address: "4 Lake Road", operatorID: "op")
            context.insert(rental)
            rental.client = crew.pat
            _ = try crew.visit(propertyID: rental.id.uuidString)
        } else {
            _ = try crew.visit()
            _ = try crew.visit()
        }
        await crew.arrive([strayReport(crew)])
        #expect(try choose(crew) == nil)
        #expect(try crew.job().visitID.isEmpty && crew.visits().allSatisfy { $0.status == .scheduled } && offered(crew) == [40])
    }

    /// The next visit of a series is booked, as after any visit.
    @Test func aChosenClientsSeriesGoesOn() async throws {
        let crew = try await Crew()
        defer { crew.finish() }
        let due = try crew.visit()
        due.isRecurring = true
        try crew.harness.context.save()
        await crew.arrive([strayReport(crew)])
        #expect(try choose(crew) == nil)
        #expect(try crew.visits().map(\.status) == [.completed, .scheduled])
    }

    /// A visit with a job of its own keeps it, and the helper's waits.
    @Test func aVisitAlreadyDoneKeepsItsOwnJob() async throws {
        let crew = try await Crew()
        defer { crew.finish() }
        let due = try crew.visit(services: [crew.mowing.id.uuidString]), context = crew.harness.context
        ServiceLog.complete(due, among: [due], in: context, now: crew.start)
        try context.save()
        await crew.arrive([strayReport(crew)])
        #expect(try choose(crew) == nil)
        let jobs = try crew.jobs()
        #expect(jobs.count == 2 && jobs.count { $0.visitID == due.id.uuidString } == 1)
        #expect(jobs.filter(\.isOnHold).map(\.performedByName) == ["Mike"] && offered(crew) == [40])
    }

    /// Kept as every other job keeps it, so a visit there finds it.
    @Test(arguments: [false, true])
    func aChosenPlaceIsKeptByItsID(isSecondPlace: Bool) async throws {
        let crew = try await Crew()
        defer { crew.finish() }
        let context = crew.harness.context
        #expect(CrewWork.onlyPlace(of: crew.pat)?.id == crew.pat.id.uuidString)
        let rental = Property(label: "Rental", address: "4 Lake Road", operatorID: "op")
        context.insert(rental)
        rental.client = crew.pat
        try context.save()
        // Several places: which one has to be asked.
        #expect(CrewWork.onlyPlace(of: crew.pat) == nil)
        await crew.arrive([strayReport(crew)])
        #expect(try choose(crew, property: isSecondPlace ? rental.id.uuidString : "") == nil)
        let job = try crew.job()
        #expect(job.propertyID == (isSecondPlace ? rental.id.uuidString : crew.pat.id.uuidString))
        #expect(job.propertyAddress == (isSecondPlace ? "4 Lake Road" : crew.pat.address) && !crew.pat.address.isEmpty)
        // One that only reaches this device afterwards.
        let late = try crew.visit(propertyID: isSecondPlace ? rental.id.uuidString : "")
        #expect(ServiceLog.routeJob(for: late, in: context)?.id == job.id)
    }

    @Test func aChosenClientHasThePhotos() async throws {
        let crew = try await Crew()
        defer { crew.finish() }
        await crew.arrive([strayReport(crew)])
        let context = crew.fresh(), id = try crew.job().id.uuidString
        for record in [id, "another"] {
            let image = try #require(UIImage(data: TestPicture.data(width: 40, height: 20, properties: [:])))
            context.insert(try #require(StopPhoto.make(from: CapturedPhoto(image: image, capturedAt: crew.start, source: .camera),
                                                       isBefore: false, operatorID: "op", clientID: "", routeID: "", recordID: record)))
        }
        try context.save()
        #expect(try choose(crew) == nil)
        let photos = try crew.fresh().fetch(FetchDescriptor<StopPhoto>())
        #expect(photos.count == 2 && photos.allSatisfy { $0.clientID == ($0.recordID == id ? crew.pat.id.uuidString : "") })
    }

    @Test func aChosenClientWhoIsNoChargeIsntBilled() async throws {
        let crew = try await Crew()
        defer { crew.finish() }
        crew.pat.isComped = true
        try crew.harness.context.save()
        await crew.arrive([strayReport(crew)])
        #expect(try crew.job().isBillable && choose(crew) == nil)
        #expect(try !crew.job().isBillable && offered(crew).isEmpty && looks(crew).isEmpty)
        #expect(try ServiceLog.billingStatus(of: crew.job(), in: crew.fresh()) == .noCharge)
    }

    /// Someone did the place that day already: it is held like any other.
    @Test func aChosenClientsJobCanBeTheSecondThatDay() async throws {
        let crew = try await Crew()
        defer { crew.finish() }
        try ownJob(crew)
        await crew.arrive([strayReport(crew)])
        let context = crew.fresh()
        let client = try #require(try context.fetch(FetchDescriptor<Client>()).first { $0.name == "Pat Doe" })
        let job = try #require(try context.fetch(FetchDescriptor<ServiceRecord>()).first { !$0.crewReportID.isEmpty })
        #expect(CrewWork.chooseClient(client, at: Place.main(of: client), for: job, in: context) == nil)
        #expect(looks(crew).flatMap(\.reasons).map(\.kind) == [.twoPeople] && offered(crew) == [60])
    }

    // MARK: Saving, counting, and reading only

    @Test func anAnswerThatIsntSavedChangesNothing() async throws {
        let crew = try await Crew()
        defer { crew.finish() }
        let report = crew.report()
        await crew.arrive([report])
        await crew.arrive([pass(report)])
        let context = crew.fresh(), job = try #require(try context.fetch(FetchDescriptor<ServiceRecord>()).first)
        let failure = CrewWork.answer(.billIt, to: .becamePass, on: job, in: context) { _ in throw CocoaError(.fileWriteOutOfSpace) }
        #expect(failure != nil && job.isOnHold && !job.isBillable && !context.hasChanges)
        #expect(try reasons(crew).map(\.kind) == [.becamePass])
    }

    /// Every copy of the job is answered, and it is one item however many
    /// copies and reasons it has. Home counts it once.
    @Test func homeCountsJobs() async throws {
        let crew = try await Crew()
        defer { crew.finish() }
        let report = crew.report(), other = crew.report(after: -60)
        await crew.arrive([report, other])
        await crew.arrive([pass(report)], changedBy: "_dana")
        #expect(looks(crew).map(\.reasons.count) == [2] && CrewWork.jobCount(looks(crew)) == 1)
        await crew.arrive([pass(other)])
        #expect(CrewWork.jobCount(looks(crew)) == 2)
        let context = crew.fresh()
        for job in try context.fetch(FetchDescriptor<ServiceRecord>()) { job.answerAll(bill: false) }
        try context.save()
        #expect(CrewWork.jobCount(looks(crew)) == 0)
        // Photos and lines with nothing to do are in Crew Work, and aren't jobs.
        let waiting = CrewWaitingWork(reports: [.init(id: "r", standing: .missing), .init(id: "l", standing: .listed)],
                                      photos: [.init(id: "p", names: ["a", "b"], performer: "Mike")], unread: 2, isNotSaving: true)
        let more = CrewWork.needsALook(operatorID: "op", waiting: waiting, in: crew.fresh())
        #expect(CrewWork.jobCount(more) == 1 && more.count(where: \.asks) == 2)
        #expect(more.flatMap(\.reasons).map(\.text) == [
            "This job was received on another of your devices, but it isn't in Jobs.",
            "2 photos from Mike arrived without a job.",
            "2 items from your crew need a newer PlowR. Update PlowR to see them.",
            "Some crew work couldn't be saved on this device. Check that it has free space. PlowR keeps trying."
        ])
        func attention(_ jobs: Int) -> [DashboardAttention.Kind] {
            DashboardToday.attention(overdue: (0, 0), paymentsDue: (0, 0), readyToSend: (0, 0), crewJobs: jobs, followUps: 0,
                                     billedTwice: 0, revisedTwice: 0, overpaid: 0).map(\.kind)
        }
        #expect(attention(0).isEmpty && attention(1) == [.crewWork])
        #expect(DashboardAttention(kind: .crewWork, count: 1, amount: nil).title == "1 crew job needs a look")
        #expect(DashboardAttention(kind: .crewWork, count: 3, amount: nil).title == "3 crew jobs need a look")
    }

    /// Looking is free; every answer is an edit.
    @Test func onlyLookingIsFree() {
        let all: [Action] = [.billToo, .dontBillThis, .billInstead, .openJob, .chooseClient, .seeChanges, .keepMine, .add, .dismiss,
                             .billIt, .dontBillIt, .deleteJob, .isRight, .addToLog, .dontAdd, .savePhotos, .deletePhotos]
        let look = CrewLook(id: "", subject: .note, title: "", detail: "", reasons: [])
        let free = all.filter { CrewAsk(look: look, reason: .changed, action: $0).gate(Access(plan: .lapsed, clientCount: 99)) == nil }
        #expect(free == [.openJob, .seeChanges])
        #expect(all.allSatisfy { CrewAsk(look: look, reason: .changed, action: $0).gate(Access(plan: .pro, clientCount: 99)) == nil })
        #expect(CrewLookReason.title(of: .seeChanges, performer: "Mike") == "See Mike's Changes")
    }

    // MARK: Work that isn't in the records

    @Test(arguments: [false, true])
    func changedAfterItWasDeleted(adds: Bool) async throws {
        let crew = try await Crew()
        defer { crew.finish() }
        let report = crew.report()
        await crew.arrive([report])
        await crew.arrive([pass(report)])
        try tap(.deleteJob, .becamePass, crew)
        var again = report
        again.revision = 3
        let revision = crew.sync.workRevision
        await crew.arrive([again])
        #expect(crew.sync.workRevision > revision)
        let look = try #require(looks(crew).first)
        #expect(look.title == "Pat Doe" && look.isJob && look.detail.hasPrefix("Mike · "))
        #expect(look.reasons == [.init(kind: .changedAfterDelete, text: "Mike changed a job you deleted.", actions: [.addToLog, .dontAdd])])
        if adds { #expect(await crew.sync.addToLog(report: report.recordName)) } else { crew.sync.dontAdd(report: report.recordName) }
        #expect(try looks(crew).isEmpty && crew.jobs().count == (adds ? 1 : 0))
    }

    enum Broken: CaseIterable { case noTimes, badStop, notAReport }

    /// A report that nothing can be made of is a row, with what is known of
    /// it, until dismissed: after a relaunch and a refetch too, and on the
    /// owner's other device. It makes no job.
    @Test(arguments: Broken.allCases)
    func aReportThatCanNotBeReadIsListedUntilDismissed(_ broken: Broken) async throws {
        let crew = try await Crew(), tablet = try await Crew()
        defer { crew.finish(); tablet.finish() }
        for device in [crew, tablet] {
            device.sync.hearShare([CrewParticipant(id: "p-mike", acceptance: .accepted, name: "Mike", userRecordID: "_mike")])
        }
        let report = crew.report {
            if broken == .noTimes { ($0.startedAt, $0.finishedAt) = (nil, nil); $0.leftAt = crew.start + 60 }
            if broken == .badStop { $0.stopID = "corner" }
        }
        var record = report.record
        if broken == .notAReport { record.fields["outcome"] = nil }
        func arrive(_ device: Crew, _ record: CrewRecord) async {
            device.sync.handle(.fetched(records: [CrewCloudRecordTests.Saved.make(record, by: "_mike", changedBy: "_mike", at: crew.start + 700)],
                                        deletions: []))
            await device.arrive([])
        }
        for device in [crew, tablet] { await arrive(device, record) }
        for time in ["at once", "after a relaunch"] {
            if time != "at once" { await crew.relaunch() }
            let look = try #require(looks(crew).first)
            #expect(looks(crew).count == 1 && CrewWork.jobCount(looks(crew)) == 1 && look.isJob, "\(time)")
            #expect(look.reasons == [.init(kind: .unreadable, text: "This report couldn't be read. Ask Mike what they did, and add the job yourself.",
                                           actions: [.dismiss])])
            #expect(look.title == (broken == .notAReport ? "Crew Job" : "Pat Doe") && look.detail.hasPrefix("Mike · "), "\(look.detail)")
        }
        crew.sync.dismiss(report: report.recordName)
        #expect(looks(crew).isEmpty && crew.sync.waitingWork.unread == 0)
        await crew.relaunch()
        await arrive(crew, record)
        #expect(try looks(crew).isEmpty && crew.jobs().isEmpty && crew.reportsHere.isEmpty && crew.sync.unread.isEmpty)
        let receipt = try CrewReceipt(record: try #require(crew.harness.saved().receipts[report.recordName]).receipt.record)
        #expect(receipt.problem == "unreadable" && receipt.revision == 1 && receipt.serviceRecordID.isEmpty)
        // The owner's other device hears it from the receipt.
        tablet.sync.handle(.fetched(records: [CrewReceiptTests.fromOwner(receipt)], deletions: []))
        await tablet.arrive([])
        #expect(try looks(tablet).isEmpty && tablet.jobs().isEmpty && tablet.reportsHere.isEmpty && tablet.sync.unread.isEmpty)
        // Changed, and still nothing can be made of it: the same row, not one that offers to add it.
        record.fields["revision"] = .whole(2)
        await arrive(crew, record)
        #expect(looks(crew).flatMap(\.reasons).map(\.kind) == [.unreadable])
        crew.sync.dismiss(report: report.recordName)
        #expect(looks(crew).isEmpty)
        // Put right by the helper since: asked, as the owner may have added it.
        guard broken != .badStop else { return }
        await crew.arrive([crew.report(stop: UUID(uuidString: report.stopID) ?? UUID()) { $0.revision = 3 }])
        #expect(looks(crew).flatMap(\.reasons) == [.init(kind: .changedAfterDismiss, text: "Mike changed a report you dismissed.",
                                                         actions: [.addToLog, .dontAdd])])
        #expect(await crew.sync.addToLog(report: report.recordName))
        #expect(try crew.jobs().count == 1 && looks(crew).isEmpty)
        #expect(crew.harness.saved().receipts[report.recordName]?.isRemoved == false)
    }

    /// `report` as version `revision`, without its outcome: nothing reads it.
    private func arriveBroken(_ report: CrewStopReport, _ revision: Int, format: Int? = nil, _ crew: Crew) async {
        var record = report.record
        record.fields["outcome"] = nil
        record.fields["revision"] = .whole(revision)
        if let format { record.fields[CrewFormat.field] = .whole(format) }
        crew.sync.handle(.fetched(records: [CrewCloudRecordTests.Saved.make(record, by: "_mike", changedBy: "_mike", at: crew.start + 700)],
                                  deletions: []))
        await crew.arrive([])
    }
    private func hearMike(_ crew: Crew) {
        crew.sync.hearShare([CrewParticipant(id: "p-mike", acceptance: .accepted, name: "Mike", userRecordID: "_mike")])
    }
    private func receipt(_ report: CrewStopReport, _ crew: Crew) throws -> CrewReceipt {
        try CrewReceipt(record: try #require(crew.harness.saved().receipts[report.recordName]).receipt.record)
    }

    /// Dismissed while a version only a newer PlowR reads waits too: that one
    /// wasn't dismissed, and is asked about once it can be read.
    @Test func dismissingDoesNotAnswerForANewerFormat() async throws {
        let crew = try await Crew()
        defer { crew.finish() }
        let report = crew.report()
        var broken = report
        (broken.startedAt, broken.finishedAt) = (nil, nil)
        await crew.arrive([broken])
        await arriveBroken(report, 2, format: 99, crew)
        #expect(looks(crew).flatMap(\.reasons).map(\.kind) == [.unreadable, .needsNewerPlowR])
        crew.sync.dismiss(report: report.recordName)
        #expect(try receipt(report, crew).revision == 1)
        #expect(looks(crew).flatMap(\.reasons).map(\.kind) == [.needsNewerPlowR])
        // As an updated PlowR reads it.
        await crew.arrive([crew.report(stop: UUID(uuidString: report.stopID) ?? UUID()) { $0.revision = 2 }])
        #expect(looks(crew).flatMap(\.reasons).map(\.kind) == [.changedAfterDismiss])
        #expect(await crew.sync.addToLog(report: report.recordName))
        #expect(try crew.jobs().count == 1)
    }

    /// A later version of a job in Jobs that can't be read: dismissing it is this
    /// device's own affair. The job and its receipt stay as they are, and nothing
    /// is sent.
    @Test func aChangeThatCanNotBeReadLeavesTheJob() async throws {
        let crew = try await Crew()
        defer { crew.finish() }
        hearMike(crew)
        let report = crew.report(), name = report.recordName
        await crew.arrive([report])
        let job = try crew.job().id, before = crew.harness.saved().receipts[name]
        func queued() -> Int { crew.harness.engines.flatMap(\.allSaves).count }
        await arriveBroken(report, 2, crew)
        let look = try #require(looks(crew).first)
        #expect(looks(crew).count == 1 && look.title == "Pat Doe" && look.reasons == [.init(kind: .changeUnreadable, text:
            "Mike changed this job, but the change couldn't be read. Your job hasn't changed. Ask Mike what changed.",
                                                                                         actions: [.dismiss])])
        let sent = queued()
        crew.sync.dismiss(report: name)
        #expect(looks(crew).isEmpty && queued() == sent && crew.harness.saved().receipts[name] == before)
        await crew.relaunch()
        await arriveBroken(report, 2, crew)
        #expect(try looks(crew).isEmpty && crew.job().id == job && crew.harness.saved().receipts[name] == before)
        // Broken again is said again; one that reads changes the job as any would.
        await arriveBroken(report, 3, crew)
        #expect(looks(crew).flatMap(\.reasons).map(\.kind) == [.changeUnreadable])
        var next = report
        (next.revision, next.finishedAt, next.minutes) = (4, crew.start + 1_200, 20)
        await crew.arrive([next])
        #expect(try looks(crew).isEmpty && crew.job().id == job && crew.job().takenIn?.revision == 4 && crew.job().minutes == 20)
        #expect(try receipt(report, crew).problem.isEmpty && receipt(report, crew).revision == 4)
    }

    /// An earlier version waits with a question of its own: two rows, and
    /// Dismiss answers only for the one that can't be read.
    @Test(arguments: [true, false])
    func dismissingLeavesTheVersionThatWaits(_ adds: Bool) async throws {
        let crew = try await Crew()
        defer { crew.finish() }
        let report = crew.report(), name = report.recordName
        await crew.arrive([report])
        await crew.arrive([pass(report)])
        try tap(.deleteJob, .becamePass, crew)
        var again = report
        again.revision = 3
        await crew.arrive([again])
        await arriveBroken(report, 4, crew)
        #expect(Set(looks(crew).flatMap(\.reasons).map(\.kind)) == [.changedAfterDelete, .unreadable])
        #expect(Set(looks(crew).map(\.id)).count == 2)
        crew.sync.dismiss(report: name)
        for time in ["at once", "after a relaunch and a refetch"] {
            if time != "at once" {
                await crew.relaunch()
                await arriveBroken(report, 4, crew)
            }
            #expect(looks(crew).flatMap(\.reasons).map(\.kind) == [.changedAfterDelete], "\(time)")
        }
        if adds { #expect(await crew.sync.addToLog(report: name)) } else { crew.sync.dontAdd(report: name) }
        #expect(try looks(crew).isEmpty && crew.jobs().count == (adds ? 1 : 0))
        // Of a job, its receipt says nothing of the one that can't be read.
        #expect(try receipt(report, crew).revision == (adds ? 3 : 4) && receipt(report, crew).isRemoved == !adds)
    }

    /// The phone took the job in, or its owner has deleted it since. The tablet has
    /// neither the job nor its receipt, only a later version it can't read: nothing
    /// is said until a whole fetch. If it is dismissed even so, and each receipt is
    /// saved before the other device hears of it, the phone's stands on both.
    @Test(arguments: [true, false], [true, false])
    func aDismissalNeverUndoesWhatAnotherDeviceKnows(_ isDeleted: Bool, _ tabletHearsFirst: Bool) async throws {
        let phone = try await Crew(), tablet = try await Crew()
        defer { phone.finish(); tablet.finish() }
        let report = phone.report(), name = report.recordName
        func kept(_ crew: Crew) -> CrewKeptReceipt? { crew.harness.saved().receipts[name] }
        func iCloudSaves(_ crew: Crew) throws -> CKRecord {
            let saved = try #require(crew.sync.record(named: "receipt-" + name))
            crew.sync.handle(.sent(saved: [saved], failed: [], deleted: [], failedDeletes: [:]))
            #expect(kept(crew)?.isWaiting == false && kept(crew)?.isConfirmed == true)
            return CrewReceiptTests.fromOwner(try receipt(report, crew))
        }
        await phone.arrive([report])
        if isDeleted {
            await phone.arrive([pass(report)])
            try tap(.deleteJob, .becamePass, phone)
            await phone.arrive([])
        }
        let theirs = try iCloudSaves(phone), said = try receipt(report, phone)
        #expect(said.isRemoved == isDeleted && !said.isUnreadable)

        var broken = report.record
        broken.fields["outcome"] = nil
        broken.fields["revision"] = .whole(3)
        tablet.sync.handle(.willFetch)
        tablet.sync.handle(.fetched(records: [CrewCloudRecordTests.Saved.make(broken, by: "_mike", changedBy: "_mike", at: phone.start + 700)],
                                    deletions: []))
        tablet.sync.handle(.zoneFetchEnded(zoneName: CrewSync.zoneName, failed: true))
        tablet.sync.handle(.didFetch)
        await tablet.sync.publishNow()
        #expect(looks(tablet).isEmpty && tablet.sync.unread.count == 1)
        // Whole, and still without the phone's receipt.
        await tablet.arrive([])
        #expect(looks(tablet).flatMap(\.reasons).map(\.kind) == [.unreadable])
        tablet.sync.dismiss(report: name)
        let dismissed = try iCloudSaves(tablet)
        try #require(try receipt(report, tablet).isUnreadable)

        for device in tabletHearsFirst ? [tablet, phone] : [phone, tablet] {
            device.sync.handle(.fetched(records: [device === phone ? dismissed : theirs], deletions: []))
            #expect(try receipt(report, device) == said)
            // The one that lost writes nothing; the other puts its own back.
            #expect(kept(device)?.isWaiting == (device === phone))
        }
        tablet.sync.handle(.fetched(records: [try iCloudSaves(phone)], deletions: []))
        #expect(kept(tablet)?.isWaiting == false && kept(phone)?.isWaiting == false)

        // A later version that reads: as of any job another device has, or deleted.
        var next = report
        (next.revision, next.finishedAt, next.minutes) = (4, phone.start + 1_200, 20)
        for device in [phone, tablet] { await device.arrive([next]) }
        #expect(tablet.holds == [isDeleted ? .changedAfterDelete : .receivedElsewhere] && tablet.sync.isDismissed(report: name) == false)
        #expect(phone.holds == (isDeleted ? [.changedAfterDelete] : []))
        #expect(try phone.jobs().map(\.minutes) == (isDeleted ? [] : [20]) && tablet.jobs().isEmpty)
    }

    /// The phone holds a version that reads, or hasn't fetched it yet, when it hears
    /// that the tablet dismissed a later one that doesn't: the one that reads still
    /// waits for what it waited for, and is then a job on both.
    @Test(arguments: [true, false], [1, 2])
    func aDismissalDoesNotAnswerForAVersionThatReads(_ isHereFirst: Bool, _ revision: Int) async throws {
        let phone = try await Crew(), tablet = try await Crew()
        defer { phone.finish(); tablet.finish() }
        phone.harness.ownImportSucceeded = false
        let report = phone.report { ($0.clientID, $0.revision) = (UUID().uuidString, revision) }, name = report.recordName
        if isHereFirst {
            await phone.arrive([report])
            await arriveBroken(report, 2, phone)
        }
        await arriveBroken(report, 2, tablet)
        tablet.sync.dismiss(report: name)
        phone.sync.handle(.fetched(records: [CrewReceiptTests.fromOwner(try receipt(report, tablet))], deletions: []))
        #expect(try receipt(report, phone).isUnreadable)
        await phone.arrive(isHereFirst ? [] : [report])
        await phone.relaunch()
        await phone.arrive([])
        #expect(try phone.holds == [.waitingForClient] && phone.reportsHere.count == 1 && phone.jobs().isEmpty)

        phone.harness.ownImportSucceeded = true
        phone.sync.ownImportSucceeded()
        await phone.sync.publishNow()
        // Its job, which asks whose it is, and no row for a report.
        #expect(try phone.job().takenIn?.revision == revision && phone.holds.isEmpty)
        #expect(looks(phone).flatMap(\.reasons).map(\.kind) == [.noClient])
        let taken = try receipt(report, phone)
        #expect(taken.problem.isEmpty && taken.revision == revision && phone.harness.saved().receipts[name]?.isWaiting == true)
        tablet.sync.handle(.fetched(records: [CrewReceiptTests.fromOwner(taken)], deletions: []))
        #expect(try receipt(report, tablet) == taken && tablet.harness.saved().receipts[name]?.isWaiting == false)
    }

    /// One that reads was asked about, and declined: it isn't asked about again.
    @Test func whatIsNotAddedAfterADismissalStaysAway() async throws {
        let crew = try await Crew()
        defer { crew.finish() }
        let report = crew.report { $0.revision = 2 }
        await arriveBroken(report, 1, crew)
        crew.sync.dismiss(report: report.recordName)
        await crew.arrive([report])
        #expect(looks(crew).flatMap(\.reasons).map(\.kind) == [.changedAfterDismiss])
        crew.sync.dontAdd(report: report.recordName)
        await crew.arrive([report])
        #expect(try looks(crew).isEmpty && crew.jobs().isEmpty && crew.reportsHere.isEmpty)
        #expect(try receipt(report, crew).problem == CrewReceipt.removed && receipt(report, crew).revision == 2)
        var next = report
        next.revision = 3
        await crew.arrive([next])
        #expect(looks(crew).flatMap(\.reasons).map(\.text) == ["Mike changed a job you deleted."])
    }

    /// Its job came from another device while it was asked about: Don't Add says
    /// nothing of that job, and the version is a change to it.
    @Test func dontAddLeavesAJobThatHasCome() async throws {
        let crew = try await Crew()
        defer { crew.finish() }
        let first = crew.report()
        var report = first
        (report.revision, report.minutes) = (3, 20)
        await arriveBroken(first, 2, crew)
        crew.sync.dismiss(report: first.recordName)
        await crew.arrive([report])
        try #require(crew.holds == [.changedAfterDelete])
        let context = crew.fresh(), job = ServiceRecord(operatorID: "op", sourceKey: "a", source: .route)
        (job.crewReportID, job.takenIn) = (first.recordName, CrewTakenIn(first, lines: []))
        context.insert(job)
        try context.save()
        let before = try receipt(report, crew)
        crew.sync.dontAdd(report: first.recordName)
        #expect(try receipt(report, crew) == before)
        await crew.sync.publishNow()
        #expect(try crew.holds.isEmpty && crew.job().takenIn?.revision == 3)
        #expect(try receipt(report, crew).problem.isEmpty && receipt(report, crew).revision == 3)
    }

    /// The job itself comes to a device that dismissed a version of it, before its
    /// receipt does: what the helper changes next is a change to the job. One with
    /// no times isn't taken in, and only this device notes that it was dismissed.
    @Test(arguments: [2, 3])
    func aChangeWithNoTimesIsNotTakenIn(_ revision: Int) async throws {
        let crew = try await Crew()
        defer { crew.finish() }
        let report = crew.report(), name = report.recordName
        await crew.arrive([report])
        let other = CrewReceipt(reportID: name, importedAt: crew.start, serviceRecordID: "", problem: CrewReceipt.unreadable, revision: 2)
        var state = crew.harness.saved()
        state.receipts[name] = CrewKeptReceipt(fromICloud: other, systemFields: Data([1]))
        try crew.harness.files.save(state, for: "op")
        await crew.relaunch()
        var broken = report
        (broken.revision, broken.finishedAt) = (revision, nil)
        await crew.arrive([broken])
        #expect(looks(crew).flatMap(\.reasons).map(\.kind) == [.changeUnreadable])
        crew.sync.dismiss(report: name)
        await crew.relaunch()
        await crew.arrive([broken])
        #expect(try looks(crew).isEmpty && crew.job().takenIn?.revision == 1)
        #expect(try receipt(report, crew) == other)
    }

    /// The same of a change that can't be read at all, and one that can.
    @Test func aJobThatIsHereIsNeverADismissedReport() async throws {
        let crew = try await Crew()
        defer { crew.finish() }
        let report = crew.report()
        await crew.arrive([report])
        let other = CrewReceipt(reportID: report.recordName, importedAt: crew.start, serviceRecordID: "", problem: CrewReceipt.unreadable, revision: 2)
        var state = crew.harness.saved()
        state.receipts[report.recordName] = CrewKeptReceipt(fromICloud: other, systemFields: Data([1]))
        try crew.harness.files.save(state, for: "op")
        await crew.relaunch()
        await arriveBroken(report, 3, crew)
        #expect(looks(crew).flatMap(\.reasons).map(\.kind) == [.changeUnreadable])
        var next = report
        (next.revision, next.finishedAt, next.minutes) = (4, crew.start + 1_200, 20)
        await crew.arrive([next])
        #expect(try looks(crew).isEmpty && crew.job().minutes == 20)
        #expect(try receipt(report, crew).problem.isEmpty && receipt(report, crew).revision == 4)
    }

    /// The job never comes, and iCloud has only the change that can't be read:
    /// adding it isn't offered. Once a version that reads is here, it is.
    @Test func whatCanNotBeAddedIsNotOffered() async throws {
        let crew = try await Crew()
        defer { crew.finish() }
        let report = crew.report(), name = report.recordName
        let theirs = CrewReceipt(reportID: name, importedAt: crew.start, serviceRecordID: "x", revision: 1)
        crew.sync.handle(.fetched(records: [CrewReceiptTests.fromOwner(theirs)], deletions: []))
        await arriveBroken(report, 2, crew)
        crew.sync.dismiss(report: name)
        crew.harness.now = crew.start + 4 * 86_400
        crew.sync.ownImportSucceeded()
        #expect(looks(crew).flatMap(\.reasons).map(\.actions) == [[.dontAdd]])
        await crew.arrive([crew.report(stop: UUID(uuidString: report.stopID) ?? UUID()) { $0.revision = 3 }])
        #expect(looks(crew).flatMap(\.reasons).map(\.actions) == [[.addToLog, .dontAdd]])
        #expect(await crew.sync.addToLog(report: name))
        #expect(try crew.jobs().map(\.crewReportID) == [name] && crew.job().takenIn?.revision == 3 && looks(crew).isEmpty)
    }

    /// A later version, and nothing here tells of the first: another device may
    /// have made it a job.
    @Test(arguments: [1, 2], [true, false])
    func aLaterVersionWithNoReceiptSaysToCheckJobsFirst(_ revision: Int, _ parses: Bool) async throws {
        let crew = try await Crew()
        defer { crew.finish() }
        hearMike(crew)
        let report = crew.report { ($0.revision, $0.startedAt, $0.finishedAt) = (revision, nil, nil) }
        if parses { await crew.arrive([report]) } else { await arriveBroken(report, revision, crew) }
        let early = "Ask Mike what they did, and add the job yourself."
        let later = "Check Jobs first: an earlier version may be on another of your devices. "
            + "Then ask Mike what they did, and add the job if it's missing."
        #expect(looks(crew).flatMap(\.reasons).map(\.text) == ["This report couldn't be read. " + (revision == 1 ? early : later)])
    }

    /// Of a job the owner deleted, a change that can't be read leaves it deleted.
    @Test func dismissingAChangeToADeletedJobKeepsItDeleted() async throws {
        let crew = try await Crew()
        defer { crew.finish() }
        let report = crew.report()
        await crew.arrive([report])
        await crew.arrive([pass(report)])
        try tap(.deleteJob, .becamePass, crew)
        await arriveBroken(report, 3, crew)
        crew.sync.dismiss(report: report.recordName)
        #expect(try receipt(report, crew).problem == CrewReceipt.removed && receipt(report, crew).revision == 3 && looks(crew).isEmpty)
    }

    /// After a change that couldn't be read, one that can still doesn't replace
    /// what the owner edited.
    @Test func aLaterChangeStillKeepsTheOwnersEdit() async throws {
        let crew = try await Crew()
        defer { crew.finish() }
        let report = crew.report()
        await crew.arrive([report])
        try edit(crew) { $0.minutes = 45 }
        await arriveBroken(report, 2, crew)
        crew.sync.dismiss(report: report.recordName)
        var next = report
        (next.revision, next.minutes) = (3, 30)
        await crew.arrive([next])
        #expect(try crew.job().minutes == 45 && crew.job().takenIn?.revision == 3)
        #expect(looks(crew).flatMap(\.reasons).map(\.kind) == [.changed])
    }

    /// Another device has the job, which is on its way here, as is this version.
    @Test func dismissingAChangeWhileTheJobIsOnItsWay() async throws {
        let crew = try await Crew()
        defer { crew.finish() }
        let report = crew.report(), name = report.recordName
        let theirs = CrewReceipt(reportID: name, importedAt: crew.start, serviceRecordID: "x", revision: 1)
        crew.sync.handle(.fetched(records: [CrewReceiptTests.fromOwner(theirs)], deletions: []))
        await crew.arrive([report])
        try #require(crew.holds == [.receivedElsewhere])
        await arriveBroken(report, 2, crew)
        #expect(looks(crew).flatMap(\.reasons).map(\.kind) == [.changeUnreadable])
        crew.sync.dismiss(report: name)
        #expect(try looks(crew).isEmpty && crew.holds == [.receivedElsewhere] && receipt(report, crew).problem.isEmpty)
    }

    @Test func aReportFromNobodyKnownSaysYourHelper() async throws {
        let crew = try await Crew()
        defer { crew.finish() }
        for performer in ["", CrewImportRules.unnamedHelper] {
            let waiting = CrewWaitingWork(reports: [.init(id: "r", standing: .unreadable, performer: performer)])
            #expect(CrewWork.needsALook(operatorID: "op", waiting: waiting, in: crew.fresh()).flatMap(\.reasons).map(\.text)
                == ["This report couldn't be read. Ask your helper what they did, and add the job yourself."])
            let later = CrewWaitingWork(reports: [.init(id: "r", standing: .unreadable, performer: performer, mayBeElsewhere: true)])
            #expect(CrewWork.needsALook(operatorID: "op", waiting: later, in: crew.fresh()).flatMap(\.reasons).map(\.text)
                == ["This report couldn't be read. Check Jobs first: an earlier version may be on another of your devices. "
                    + "Then ask your helper what they did, and add the job if it's missing."])
            let change = CrewWaitingWork(reports: [.init(id: "r", standing: .changeUnreadable, performer: performer)])
            #expect(CrewWork.needsALook(operatorID: "op", waiting: change, in: crew.fresh()).flatMap(\.reasons).map(\.text)
                == ["Your helper changed this job, but the change couldn't be read. Your job hasn't changed. Ask them what changed."])
        }
    }

    private func strayPhotos(_ crew: Crew, readable: Bool = true) async throws -> [CrewPhoto] {
        let report = crew.report()
        let photos = (0..<2).map { index in
            CrewPhoto(photoID: UUID().uuidString, reportID: report.recordName, isBefore: false, takenAt: crew.start + Double(index),
                      capturedAt: crew.start, captureSource: "camera", caption: "")
        }
        let records = try photos.map { photo in
            let record = CrewCloudRecordTests.Saved.make(photo.record, by: "_mike", changedBy: "_mike", at: crew.start + 700)
            let file = crew.harness.files.root.appending(path: "incoming-\(UUID().uuidString).jpg")
            try TestPicture.data(width: 40, height: 20, properties: [:]).write(to: file)
            record[CrewSchema.imageField] = CKAsset(fileURL: file)
            return record
        }
        crew.sync.handle(.fetched(records: records, deletions: []))
        await crew.arrive([])
        await crew.sync.readingAgain?.value
        crew.harness.now = crew.start + 700 + 7 * 86_400
        return photos
    }

    @Test(arguments: [false, true])
    func photosWithNoJob(saves: Bool) async throws {
        let crew = try await Crew()
        defer { crew.finish() }
        let photos = try await strayPhotos(crew), names = photos.map(\.recordName)
        let look = try #require(looks(crew).first)
        guard case .photos(let kept) = look.subject else { throw CocoaError(.featureUnsupported) }
        #expect(!look.isJob && Set(kept.names) == Set(names))
        #expect(look.reasons.first?.text.hasSuffix(" arrived without a job.") == true)
        #expect(look.reasons.first?.text.hasPrefix("2 photos from ") == true && look.reasons.first?.actions == [.savePhotos, .deletePhotos])
        if saves { #expect(await crew.sync.savePhotos(kept.names, toClient: crew.pat.id.uuidString) == 0) } else { crew.sync.deletePhotos(kept.names) }
        let stored = try crew.fresh().fetch(FetchDescriptor<StopPhoto>())
        #expect(stored.count == (saves ? 2 : 0) && stored.allSatisfy { $0.clientID == crew.pat.id.uuidString })
        #expect(looks(crew).isEmpty && crew.sync.heldPhotos.isEmpty)
    }

    /// One that can't be saved is still here, and is said.
    @Test func aPhotoThatIsntSavedStays() async throws {
        let crew = try await Crew()
        defer { crew.finish() }
        let photos = try await strayPhotos(crew)
        try FileManager.default.removeItem(at: crew.harness.files.photosFolder(for: "op").appending(path: photos[0].recordName))
        #expect(await crew.sync.savePhotos(photos.map(\.recordName), toClient: crew.pat.id.uuidString) == 1)
        #expect(try crew.fresh().fetch(FetchDescriptor<StopPhoto>()).count == 1 && crew.sync.heldPhotos.map(\.name) == [photos[0].recordName])
    }

    // MARK: The last 30 days

    @Test func whatHelpersDidByDay() async throws {
        let crew = try await Crew()
        defer { crew.finish() }
        func passed(_ outcome: CrewStopReport.Outcome, after minutes: Double, client: Bool = true) -> CrewStopReport {
            crew.report(after: minutes) {
                ($0.outcome, $0.completedServiceIDs, $0.quantities, $0.serviceNames) = (outcome, [], [], [])
                if outcome == .cantService { $0.cantServiceReason = "Gate locked" }
                if !client { ($0.clientID, $0.clientName) = ("", "Corner Lot") }
            }
        }
        await crew.arrive([crew.report(), passed(.belowTrigger, after: 20), passed(.cantService, after: 40),
                           passed(.belowTrigger, after: 60, client: false), crew.report(after: -31 * 1_440)])
        func rows(_ now: Date) -> [CrewWorkRow] {
            CrewWork.days(operatorID: "op", waiting: crew.sync.waitingWork, now: now, in: crew.fresh()).flatMap(\.rows)
        }
        let time = { (minutes: Double) in (crew.start + minutes * 60 + 600).formatted(date: .omitted, time: .shortened) }
        let shown = rows(crew.start + 7_200)
        #expect(Set(shown.map(\.detail)) == ["Mike · \(time(0)) · Done · 10 min", "Mike · \(time(20)) · Below trigger",
                                             "Mike · \(time(40)) · Couldn't service: Gate locked", "Mike · \(time(60)) · Below trigger"])
        #expect(shown.map(\.at) == shown.map(\.at).sorted(by: >) && shown.count(where: { $0.job != nil }) == 1)
        #expect(shown.contains { $0.title == "Corner Lot" })
        #expect(rows(crew.start + 60 * 86_400).isEmpty)
        #expect(CrewWork.hasAny(operatorID: "op", in: crew.fresh()) && !CrewWork.hasAny(operatorID: "other", in: crew.fresh()))
    }

    // MARK: What clients get, and money that isn't known

    /// A helper's name is the business's to know. Its own export has it.
    @Test func noHelpersNameReachesAClient() async throws {
        let crew = try await Crew()
        defer { crew.finish() }
        await crew.arrive([crew.report { ($0.memberName, $0.notes) = ("Zebediah", "Gate open") }])
        let context = crew.fresh(), job = try #require(try context.fetch(FetchDescriptor<ServiceRecord>()).first)
        #expect(job.performedByName == "Zebediah" && job.doneByText == "Done by Zebediah")
        let client = try #require(try context.fetch(FetchDescriptor<Client>()).first { $0.id.uuidString == job.clientID })
        let from = crew.start - 86_400, to = crew.start + 86_400
        let visits = ProofOfService.visits(of: client, placeID: job.propertyID, from: from, to: to, in: context)
        #expect(!visits.isEmpty)
        for visit in visits {
            #expect(!ProofOfService.lines(of: visit, placeAddress: "").joined().contains("Zebediah"))
        }
        #expect(!ProofOfService.source(of: job).contains("Zebediah"))
        try bill(crew)
        let invoices = try crew.fresh().fetch(FetchDescriptor<Proposal>())
        #expect(!invoices.isEmpty && !invoices.contains { "\($0.notes) \(($0.lineItems ?? []).map { "\($0.serviceName) \($0.zoneLabel) \($0.itemNotes)" })".contains("Zebediah") })
    }

    /// $0 on a line with no price isn't what it costs.
    @Test func anUnpricedLineHasNoTotal() {
        let priced = ServiceRecord.Line(serviceID: "", name: "Mowing", unitType: "flat", price: 40)
        var unpriced = ServiceRecord.Line(serviceID: "", name: "Raking", unitType: "flat", price: 0)
        #expect(ServiceLog.knownTotal(of: [priced, unpriced]) == 40)
        unpriced.needsPrice = true
        #expect(ServiceLog.knownTotal(of: [priced, unpriced]) == nil)
    }

    /// Not Billed lists it, with no value, and neither the list's total nor the
    /// export takes its $0 for one. The export says who did it.
    @Test func anUnpricedJobIsListedAndNotAddedUp() async throws {
        let crew = try await Crew()
        defer { crew.finish() }
        await crew.arrive([crew.report { $0.customItemNames = ["Raked"] }])
        let context = crew.fresh(), jobs = try context.fetch(FetchDescriptor<ServiceRecord>())
        let shown = WorkLog.filter(jobs, operatorID: "op", service: nil, billing: .notBilled, invoiceIDs: [], contracts: [])
        #expect(shown.count == 1 && WorkLog.shownValue(of: jobs[0], service: nil) == nil)
        let totals = WorkLog.Totals(shown, service: nil, billing: .notBilled, invoiceIDs: [])
        #expect(totals.unpriced == 1 && totals.unpricedNote == "1 service has no price yet, and isn't in the value.")
        let file = CSVExport.serviceHistory(jobs, operatorID: "op", in: context).components(separatedBy: "\r\n")
        #expect(file[0].hasSuffix(",Done By") && file[1].hasSuffix(",Mike") && !file[1].contains("40.00") && !file[1].contains(",0.00"))
        // A business with no helpers has the file it always had.
        jobs[0].performedByName = ""
        #expect(!CSVExport.serviceHistory(jobs, operatorID: "op", in: context).contains("Done By"))
    }

    /// A job on hold is listed as not billed, and not in that value, as Bill
    /// Unbilled Work leaves it out. On an invoice, it is worth what it is.
    /// Under All it counts, as it does once the answer is not to bill it.
    @Test func aHeldJobIsListedAndNotAddedUp() async throws {
        let crew = try await Crew()
        defer { crew.finish() }
        try ownJob(crew)
        await crew.arrive([crew.report()])
        let jobs = try crew.jobs()
        let shown = WorkLog.filter(jobs, operatorID: "op", service: nil, billing: .notBilled, invoiceIDs: [], contracts: [])
        let totals = WorkLog.Totals(shown, service: nil, billing: .notBilled, invoiceIDs: [])
        #expect(totals.count == 2 && totals.value == 60 && [totals.value] == offered(crew))
        let held = try #require(jobs.first { $0.isOnHold })
        held.invoiceID = "made"
        #expect(WorkLog.Totals(jobs, service: nil, billing: .notBilled, invoiceIDs: ["made"]).value == 100)
        #expect(WorkLog.Totals(jobs, service: nil, billing: .notBilled, invoiceIDs: []).value == 60)   // that invoice is gone
        #expect(WorkLog.Totals(jobs, service: nil, billing: .all, invoiceIDs: []).value == 100)
        held.answerAll(bill: false)
        #expect(WorkLog.Totals(jobs, service: nil, billing: .all, invoiceIDs: []).value == 100)
    }

    /// Priced on one device and not yet on the other: billed, at the prices.
    @Test func onePricedCopyIsEnough() async throws {
        let crew = try await Crew()
        defer { crew.finish() }
        await crew.arrive([crew.report { $0.customItemNames = ["Raked"] }])
        try addCopy(crew) { line in
            if line.needsPrice == true { (line.price, line.needsPrice) = (15, nil) }
        }
        #expect(offered(crew) == [55] && looks(crew).isEmpty)
    }

    /// Record Services was open while the helper's change came in: what the
    /// sheet saved stands, and the change is pointed out instead of lost.
    @Test func recordServicesKeepsWhatCameInMeanwhile() async throws {
        let crew = try await Crew()
        defer { crew.finish() }
        let due = try crew.visit(), report = crew.report()
        await crew.arrive([report])
        let context = crew.fresh()
        let visit = try #require(try context.fetch(FetchDescriptor<ScheduledVisit>()).first { $0.id == due.id })
        let client = try #require(try context.fetch(FetchDescriptor<Client>()).first { $0.name == "Pat Doe" })
        let before = try #require(try context.fetch(FetchDescriptor<ServiceRecord>()).first)
        var page = StopRecording.loading(before.lines, services: ServiceLog.activeServices([crew.mowing], operatorID: "op"), zones: [])
        page.customItems.append(.init(name: "Edging", price: "12"))
        let opened = ServiceLog.Opened(before)
        var again = report
        (again.revision, again.customItemNames) = (2, ["Raked"])
        await crew.arrive([again])
        _ = StopRecordingSave.saveVisit(page, notes: "", photos: [], invoice: .none, contract: nil, for: visit, of: client,
                                        operatorID: "op", opened: opened, in: context)
        let job = try crew.job()
        #expect(job.lines.contains { $0.name == "Edging" })
        #expect(job.lines.contains { $0.name == "Raked" } || job.takenIn?.notApplied.contains { $0.name == "Raked" } == true)
    }

    /// Put on hold while Record Services was open: the work is saved, nothing is
    /// invoiced, and why is said. One on hold when it opened was seen.
    @Test(arguments: ["came since", "seen", "not there", "nothing"], [false, true])
    func recordServicesInvoicesNothingPutOnHold(_ hold: String, isVisit: Bool) async throws {
        let crew = try await Crew()
        defer { crew.finish() }
        let context = crew.harness.context, route = try #require(crew.route), stop = try #require(route.stops?.first { $0.clientID == crew.pat.id })
        let due = try crew.visit(), run = UUID()
        var page = StopRecording(services: ServiceLog.activeServices([crew.mowing], operatorID: "op"), zones: [])
        page.selectedIDs = [crew.mowing.id.uuidString]
        func save(_ invoice: StopRecordingSave.Invoice, _ opened: ServiceLog.Opened) -> (record: ServiceRecord, isHeld: Bool, failed: Bool) {
            if isVisit {
                let saved = StopRecordingSave.saveVisit(page, notes: "Gate open", photos: [], invoice: invoice, contract: nil, for: due,
                                                        of: crew.pat, operatorID: "op", opened: opened, in: context)
                #expect(!saved.nothingToBill)
                return (saved.record, saved.isHeld, saved.failure != nil)
            }
            let saved = StopRecordingSave.save(page, notes: "Gate open", photos: [], invoice: invoice, contract: nil, for: stop, of: crew.pat,
                                               run: run, operatorID: "op", startedAt: crew.start, runDay: crew.start, opened: opened, in: context)
            return (saved.record, saved.isHeld, saved.failure != nil)
        }
        let record = save(.none, .notThere).record
        func holdIt() {
            record.addReviews([CrewReview.twoPeople.rawValue])
            record.holdBillingIfNeeded()
        }
        if hold == "seen" { holdIt() }
        let opened = hold == "not there" ? ServiceLog.Opened.notThere : ServiceLog.Opened(record)
        if hold == "came since" || hold == "not there" { holdIt() }
        page.customItems = [.init(name: "Edging", price: "12")]
        let saved = save(.draft, opened), isHeld = hold == "came since" || hold == "not there"
        #expect(saved.record.id == record.id && !saved.failed && saved.isHeld == isHeld)
        #expect(record.invoiceID.isEmpty == isHeld && record.isOnHold == (hold != "nothing"))
        #expect(record.lines.map(\.name).contains("Edging") && record.notes == "Gate open")
        #expect(try crew.fresh().fetch(FetchDescriptor<Proposal>()).count == (isHeld ? 0 : 1))
    }

    @Test func whatIsSaidOnceItIsSaved() {
        typealias Sheet = StopServiceRecorderView
        #expect(Sheet.closingNotice(hold: nil, photosNotAdded: 0) == nil)
        #expect(Sheet.closingNotice(hold: nil, photosNotAdded: 1)
            == .init(title: PhotoNotice.message(notAdded: 1), message: "The rest of what you recorded is saved."))
        #expect(Sheet.closingNotice(hold: "Why.", photosNotAdded: 0) == .init(title: "Job Saved", message: "Why."))
        #expect(Sheet.closingNotice(hold: "Why.", photosNotAdded: 2)?.message == "Why. \(PhotoNotice.message(notAdded: 2)).")
    }

    /// With crew sharing off, as in a release, there is nothing to show it from.
    @Test func everyWayInIsBehindTheSwitch() throws {
        let root = URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent().appending(path: "PlowR")
        func source(_ path: String) throws -> String { try String(contentsOf: root.appending(path: path), encoding: .utf8) }
        #expect(try source("Views/Settings/Crew/CrewAnswers.swift").contains("if CrewFeature.isAvailable {\n            content\n                .onAppear"))
        #expect(try source("Services/Crew/CrewWork.swift").contains("guard record.hasCrewData, isAvailable ?? CrewFeature.isAvailable else { return [] }"))
        // Home's row has a number only from there, and Settings' only entry is inside its check.
        let home = try source("Views/DashboardView.swift"), settings = try source("Views/SettingsView.swift")
        #expect(home.contains(".followsCrewWork {\n            crewJobs = CrewWork.jobCount("))
        #expect(home.components(separatedBy: "crewJobs = ").count == 3 && home.contains("@State private var crewJobs = 0\n"))
        let gated = settings.components(separatedBy: "\n                if crew.isAvailable {\n")
        try #require(gated.count == 2)
        let inside = gated[1].components(separatedBy: "\n                }\n")[0]
        #expect(inside.contains("CrewView()") && settings.components(separatedBy: "CrewView()").count == 2)
        #expect(try source("Services/Crew/CrewModel.swift").contains("var isAvailable: Bool { sync.mayUseICloud }"))
        #expect(try source("Services/Crew/CrewWaitingWork.swift").contains("guard isAvailable else { return CrewWaitingWork() }"))
    }
}
