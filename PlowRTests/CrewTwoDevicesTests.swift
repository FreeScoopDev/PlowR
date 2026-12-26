import Foundation
import SwiftData
import Testing
@testable import PlowR

/// One helper's report taken in on two of the owner's devices before either
/// heard of the other, and two people's work under one visit.
@MainActor
struct CrewTwoDevicesTests {
    private typealias Crew = CrewImporterTests.Crew

    /// Two devices of one business: the same client and service.
    private func devices() async throws -> (Crew, Crew) {
        let phone = try await Crew(), tablet = try await Crew()
        tablet.pat.id = phone.pat.id
        tablet.mowing.id = phone.mowing.id
        try tablet.harness.context.save()
        return (phone, tablet)
    }

    /// iCloud brings what `other` has to `crew`.
    private func join(_ crew: Crew, _ other: Crew) throws -> ModelContext { try join(crew, other.jobs()) }

    private func join(_ crew: Crew, _ records: [ServiceRecord]) throws -> ModelContext {
        let context = crew.fresh()
        for record in records {
            let copy = ServiceRecord(operatorID: "op", sourceKey: "", source: .route)
            copy.id = record.id
            ServiceRecord.Fields(of: record).restore(to: copy)
            context.insert(copy)
        }
        try context.save()
        return context
    }

    private func jobs(_ context: ModelContext) throws -> [ServiceRecord] {
        try context.fetch(FetchDescriptor<ServiceRecord>(sortBy: [SortDescriptor(\.createdAt)]))
    }

    // MARK: Copies of one report

    /// A passed stop's client is chosen on the phone, which leaves the visit
    /// due, and Bill It tapped on the tablet, where the job has no client yet.
    /// Once they are one job it has the visit, done once.
    @Test func aVisitLeftDueIsTakenOnceTheCopiesAreOne() async throws {
        let (phone, tablet) = try await devices()
        defer { phone.finish(); tablet.finish() }
        let due = try phone.visit()
        due.isRecurring = true
        try phone.harness.context.save()
        let report = phone.report { ($0.clientID, $0.clientName) = ("", "Corner Lot") }
        var pass = report
        (pass.revision, pass.outcome) = (2, .belowTrigger)
        for device in [phone, tablet] {
            await device.arrive([report])
            await device.arrive([pass])
        }
        let here = phone.fresh(), there = tablet.fresh()
        let client = try #require(try here.fetch(FetchDescriptor<Client>()).first { $0.name == "Pat Doe" })
        #expect(CrewWork.chooseClient(client, at: Place.main(of: client), for: try #require(try jobs(here).first), in: here) == nil)
        #expect(CrewWork.answer(.billIt, to: .becamePass, on: try #require(try jobs(there).first), in: there) == nil)
        try #require(try phone.job().visitID.isEmpty && tablet.job().isBillable)

        let context = try join(phone, tablet)
        CrewTwoPeople.keep(in: context)
        #expect(try phone.visits().map(\.status) == [.scheduled])
        #expect(ServiceLog.mergeDuplicates(in: context, now: .now + 90_000) == 1)
        for _ in 0..<2 { CrewTwoPeople.keep(in: context) }
        let job = try phone.job()
        #expect(job.clientID == phone.pat.id.uuidString && job.isBillable && job.visitID == due.id.uuidString)
        #expect(job.sourceKey == ServiceLog.visitKey(due.id) && job.visitLeftDue == nil)
        #expect(try phone.visits().map(\.status) == [.completed, .scheduled])
        #expect(WorkBilling.unbilledWork(in: nil, operatorID: "op", in: context).map(\.total) == [40])
    }

    enum Chosen: CaseIterable { case one, comped, notBilled, onHold, invoiced, visitHere, both }

    /// The client is chosen on the device whose copy is younger: the job has
    /// them, priced, billed, and held as there, with its photos. The merge takes no
    /// visit, and makes none: every device merges.
    /// One chosen on each: the survivor's stays.
    @Test(arguments: Chosen.allCases)
    func aClientChosenOnTheYoungerCopyStays(_ chosen: Chosen) async throws {
        let (phone, tablet) = try await devices()
        defer { phone.finish(); tablet.finish() }
        if chosen == .comped {
            tablet.pat.isComped = true
            try tablet.harness.context.save()
        }
        let due = chosen == .visitHere ? try phone.visit() : nil
        due?.isRecurring = true
        try phone.harness.context.save()
        let report = phone.report { ($0.clientID, $0.clientName) = ("", "Corner Lot") }
        await phone.arrive([report])
        await tablet.arrive([report])
        let there = tablet.fresh(), theirs = try #require(try jobs(there).first)
        let pat = try #require(try there.fetch(FetchDescriptor<Client>()).first { $0.name == "Pat Doe" })
        #expect(CrewWork.chooseClient(pat, at: Place.main(of: pat), for: theirs, in: there) == nil)
        if chosen == .notBilled {
            theirs.answerAll(bill: false)
            try there.save()
        }
        if chosen == .onHold {
            theirs.addReviews(["otherHand"])
            theirs.holdBillingIfNeeded()
            try there.save()
            try #require(theirs.isOnHold && !theirs.isBillable)
        }
        if chosen == .both {
            let here = phone.fresh(), dana = Client(name: "Dana", phone: "", address: "1 Elm", operatorID: "op")
            here.insert(dana)
            #expect(CrewWork.chooseClient(dana, at: Place.main(of: dana), for: try #require(try jobs(here).first), in: here) == nil)
        }
        let context = try join(phone, tablet)
        for job in try jobs(context) { job.createdAt = Date.now + (job.id == theirs.id ? 5 : 0) }
        let older = try #require(try jobs(context).first)
        let photo = StopPhoto(operatorID: "op", clientID: "", routeID: "", isBefore: false, imageData: Data([1]))
        photo.recordID = older.id.uuidString
        context.insert(photo)
        try context.save()
        try #require(older.id != theirs.id && older.clientID.isEmpty == (chosen != .both))
        var invoice: Proposal?
        if chosen == .invoiced {
            let younger = try #require(try jobs(context).last)
            let work = WorkBilling.ClientWork(client: try #require(try context.fetch(FetchDescriptor<Client>()).first { $0.name == "Pat Doe" }),
                                              records: [younger])
            let made: Proposal = try #require(WorkBilling.invoice(work, operatorID: "op", in: context))
            // As it comes from the tablet, which didn't have the other copy.
            older.invoiceID = ""
            try context.save()
            try #require(younger.id == theirs.id && younger.invoiceID == made.id.uuidString)
            invoice = made
        }

        #expect(ServiceLog.mergeDuplicates(in: context, now: .now + 90_000) == 1)
        let job = try phone.job()
        #expect(job.id == older.id && job.crewReportID == report.recordName)
        guard chosen != .both else {
            #expect(job.clientName == "Dana")
            return
        }
        #expect(job.clientID == phone.pat.id.uuidString && job.clientName == "Pat Doe" && job.propertyID == theirs.propertyID)
        #expect(job.lines.map(\.price) == [40] && !job.lines.contains { $0.needsPrice == true })
        #expect(photo.clientID == job.clientID)
        #expect(job.isBillable == ![.comped, .notBilled, .onHold].contains(chosen) && job.isOnHold == (chosen == .onHold))
        #expect(job.crewReviews == (chosen == .onHold ? [.otherHand] : []))
        #expect(job.visitID.isEmpty)
        #expect(try phone.visits().map(\.status) == (due == nil ? [] : [.scheduled]))
        #expect(job.invoiceID == (invoice?.id.uuidString ?? ""))
        #expect(WorkBilling.unbilledWork(in: nil, operatorID: "op", in: context).map(\.total)
            == (job.isBillable && invoice == nil ? [40] : []))
        if let invoice {
            #expect(invoice.subtotal == 40)
            return
        }
        // What the helper changes next isn't taken for something the owner set.
        var next = report
        (next.revision, next.quantities) = (2, ["2"])
        await phone.arrive([next])
        #expect(try phone.job().crewReviews.contains(.changed) == false)
    }

    /// One device had the day's visit and the other didn't, so their keys
    /// differ: one job at once, billed once, and one record a day later.
    @Test(arguments: [false, true])
    func copiesOfOneReportAreOneJob(_ visitCopyIsOlder: Bool) async throws {
        let (phone, tablet) = try await devices()
        defer { phone.finish(); tablet.finish() }
        let due = try phone.visit()
        let report = phone.report()
        await phone.arrive([report])
        await tablet.arrive([report])
        let context = try join(phone, tablet)
        let both = try jobs(context)
        try #require(both.count == 2 && Set(both.map(\.sourceKey)).count == 2)
        let now = Date.now
        for job in both { job.createdAt = now + (job.visitID.isEmpty == visitCopyIsOlder ? 1 : 0) }
        try context.save()

        let work = WorkBilling.unbilledWork(in: nil, operatorID: "op", in: context)
        #expect(work.map(\.total) == [40] && work.first?.records.count == 1)
        let client = try #require(try context.fetch(FetchDescriptor<Client>()).first { $0.name == "Pat Doe" })
        #expect(ProofOfService.visits(of: client, placeID: client.id.uuidString, from: phone.start, to: phone.start, in: context).count == 1)

        #expect(ServiceLog.mergeDuplicates(in: context, now: now + 3_600) == 0)
        #expect(ServiceLog.mergeDuplicates(in: context, now: now + 90_000) == 1)
        let job = try #require(try jobs(context).first)
        #expect(job.sourceKey == ServiceLog.visitKey(due.id) && job.visitID == due.id.uuidString)
        #expect(job.lines.map(\.price) == [40] && job.crewReportID == report.recordName && job.crewReviews.isEmpty)
        // Ticking the visit off finds it.
        let visit = try #require(try context.fetch(FetchDescriptor<ScheduledVisit>()).first { $0.id == due.id })
        ServiceLog.complete(visit, among: [visit], in: context)
        #expect(try jobs(context).count == 1)
    }

    /// Billing one copy bills the job. One copy on an invoice, or on hold,
    /// keeps the other off a bill.
    @Test(arguments: ["billed here", "invoiced", "on hold"])
    func noCopyIsBilledBesideAnother(_ what: String) async throws {
        let (phone, tablet) = try await devices()
        defer { phone.finish(); tablet.finish() }
        _ = try phone.visit()
        let report = phone.report()
        await phone.arrive([report])
        await tablet.arrive([report])
        let context = try join(phone, tablet)
        let both = try jobs(context)
        switch what {
        case "invoiced":
            let invoice = ServiceLog.newDraftInvoice(for: try phone.client(), items: [], operatorID: "op", now: phone.start, in: context)
            both[1].invoiceID = invoice.id.uuidString
        case "on hold":
            both[1].addReviews(["otherHand"])
            both[1].holdBillingIfNeeded()
        default:
            let work = WorkBilling.unbilledWork(in: nil, operatorID: "op", in: context)
            let invoice = try #require(WorkBilling.invoiceAll(work, operatorID: "op", in: context).invoices.first)
            #expect(invoice.subtotal == 40 && both.allSatisfy { $0.invoiceID == invoice.id.uuidString })
        }
        #expect(WorkBilling.unbilledWork(in: nil, operatorID: "op", in: context).isEmpty)
        // Nor one listed before the other came.
        let listed = WorkBilling.ClientWork(client: try phone.client(), records: [both[0]])
        #expect(WorkBilling.invoice(listed, operatorID: "op", in: context) == nil)
    }

    /// The client came from the first device before its job did: the second
    /// doesn't count the visit again. Other work is still counted.
    @Test func theClientsVisitsAreCountedOnce() async throws {
        let (phone, tablet) = try await devices()
        defer { phone.finish(); tablet.finish() }
        let report = phone.report()
        await phone.arrive([report])
        let counted = try phone.client()
        try #require(counted.totalVisits == 1)
        (tablet.pat.totalVisits, tablet.pat.totalServiceMinutes, tablet.pat.lastServiceDate)
            = (counted.totalVisits, counted.totalServiceMinutes, counted.lastServiceDate)
        try tablet.harness.context.save()
        await tablet.arrive([report])
        #expect(try tablet.job().crewReportID == report.recordName)
        #expect(try tablet.client().totalVisits == 1 && tablet.client().totalServiceMinutes == 10)
        await tablet.arrive([phone.report(after: 30)])
        #expect(try tablet.client().totalVisits == 2 && tablet.client().totalServiceMinutes == 20)
    }

    // MARK: Two people's work

    private func record(_ id: String, key: String = "visit:v", report: String = "", run: String = "", price: Double = 40,
                        at offset: Double, _ crew: Crew) -> ServiceRecord {
        let record = ServiceRecord(operatorID: "op", sourceKey: key, source: .route)
        (record.clientID, record.clientName, record.crewReportID, record.runID) = (crew.pat.id.uuidString, id, report, run)
        (record.propertyID, record.performedAt, record.createdAt) = (record.clientID, crew.start, crew.start + offset)
        record.lines = [ServiceRecord.Line(serviceID: "", name: id, unitType: "flat", price: price)]
        return record
    }

    /// The business's own priced job and a helper's, under one visit, brought
    /// together by iCloud: one is offered, the helper's waits for the owner,
    /// and the visit stays with the business's.
    @Test func twoPeoplesJobsUnderOneVisitAreEachTheirOwn() async throws {
        let crew = try await Crew()
        defer { crew.finish() }
        let context = crew.fresh()
        let own = record("own", run: "a", price: 60, at: 1, crew), mikes = record("mike", report: "m", run: "b", price: 40, at: 0, crew)
        (mikes.performedByID, mikes.performedByName, mikes.stopID, mikes.visitID) = ("_mike", "Mike", "s", "v")
        [own, mikes].forEach { context.insert($0) }
        try context.save()
        CrewTwoPeople.keep(in: context)
        #expect(!context.hasChanges)
        #expect(mikes.sourceKey == "stop:b:s" && mikes.visitID.isEmpty && own.sourceKey == "visit:v")
        #expect(mikes.isOnHold && mikes.crewReviews == [.twoPeople] && own.isBillable && own.crewReviewRaw.isEmpty)
        let work = try #require(WorkBilling.unbilledWork(in: nil, operatorID: "op", in: context).first)
        #expect(work.records.map(\.clientName) == ["own"] && work.total == 60)
        let invoice = try #require(WorkBilling.invoice(work, operatorID: "op", in: context))
        #expect(invoice.subtotal == 60 && own.invoiceID == invoice.id.uuidString && mikes.invoiceID.isEmpty)
        #expect(WorkBilling.unbilledWork(in: nil, operatorID: "op", in: context).isEmpty)
        // The merge leaves both, and undoes nothing.
        #expect(ServiceLog.mergeDuplicates(in: context, now: crew.start + 200_000) == 0)
        #expect(try !CrewTwoPeople.settle(in: context) && mikes.isOnHold)
    }

    /// The two reports came in one order on one device and the other way round
    /// on the other, so each held another job. Together, both hold the same one.
    @Test(arguments: [false, true])
    func twoDevicesHoldTheSameJob(_ tabletIsFirst: Bool) async throws {
        let (phone, tablet) = try await devices()
        defer { phone.finish(); tablet.finish() }
        let mikes = phone.report(), danas = phone.report(after: 60) { $0.memberName = "Dana" }
        for device in tabletIsFirst ? [tablet, phone] : [phone, tablet] {
            let danaIsFirst = device === tablet
            await device.arrive([danaIsFirst ? danas : mikes], by: danaIsFirst ? "_dana" : "_mike")
            await device.arrive([danaIsFirst ? mikes : danas], by: danaIsFirst ? "_mike" : "_dana")
        }
        let onPhone = try phone.jobs(), onTablet = try tablet.jobs()
        try #require(onPhone.filter(\.isOnHold).map(\.performedByName) == ["Dana"])
        try #require(onTablet.filter(\.isOnHold).map(\.performedByName) == ["Mike"])

        for context in [try join(phone, onTablet), try join(tablet, onPhone)] {
            CrewTwoPeople.keep(in: context)
            let held = tabletIsFirst ? "Mike" : "Dana"
            let all = try jobs(context)
            #expect(all.count == 4 && all.allSatisfy { $0.isOnHold == ($0.performedByName == held) })
            #expect(all.allSatisfy { $0.isBillable != $0.isOnHold })
            #expect(WorkBilling.unbilledWork(in: nil, operatorID: "op", in: context).map(\.total) == [40])
            #expect(try !CrewTwoPeople.settle(in: context))
            // The merge copies no hold onto the other.
            #expect(ServiceLog.mergeDuplicates(in: context, now: .now + 90_000) == 2)
            #expect(try jobs(context).filter(\.isOnHold).map(\.performedByName) == [held])
        }
    }

    /// The business's own job of the day before is near both helpers' jobs, and
    /// each device held another of the two: only one stays held, the same one.
    @Test func workTheDayBeforeHoldsNeitherOfTwo() async throws {
        let (phone, tablet) = try await devices()
        defer { phone.finish(); tablet.finish() }
        let mikes = phone.report(), danas = phone.report(after: 60) { $0.memberName = "Dana" }, id = UUID()
        for device in [phone, tablet] {
            let own = record("own", key: "stop:own:s", run: "own", price: 60, at: -90_000, device)
            (own.id, own.performedAt, own.runDay) = (id, device.start - 86_400, device.start - 90_000)
            device.harness.context.insert(own)
            try device.harness.context.save()
            await device.arrive([device === phone ? mikes : danas], by: device === phone ? "_mike" : "_dana")
            await device.arrive([device === phone ? danas : mikes], by: device === phone ? "_dana" : "_mike")
        }
        let onPhone = try phone.jobs(), onTablet = try tablet.jobs()
        try #require(onPhone.filter(\.isOnHold).map(\.performedByName) == ["Dana"])
        try #require(onTablet.filter(\.isOnHold).map(\.performedByName) == ["Mike"])
        for context in [try join(phone, onTablet.filter { $0.id != id }), try join(tablet, onPhone.filter { $0.id != id })] {
            CrewTwoPeople.keep(in: context)
            let all = try jobs(context)
            #expect(all.count == 5 && all.allSatisfy { $0.isOnHold == ($0.performedByName == "Dana") && $0.isBillable != $0.isOnHold })
            let held = try #require(all.first { $0.isOnHold })
            #expect(CrewTwoPeople.others(of: held, in: context).map(\.performedByName) == ["Mike"])
            #expect(try !CrewTwoPeople.settle(in: context))
        }
    }

    /// The helper's job needs a price: the business's own isn't held up by it,
    /// and it is listed once the owner has said to bill it.
    @Test func anUnpricedJobHoldsUpNoOther() async throws {
        let crew = try await Crew()
        defer { crew.finish() }
        let context = crew.fresh()
        let own = record("own", run: "a", price: 60, at: 0, crew), mikes = record("mike", report: "m", run: "b", at: 1, crew)
        (mikes.performedByID, mikes.performedByName, mikes.stopID) = ("_mike", "Mike", "s")
        mikes.lines = [ServiceRecord.Line(serviceID: "", name: "x", unitType: "flat", price: 0, needsPrice: true)]
        [own, mikes].forEach { context.insert($0) }
        try context.save()
        func offered() -> [Double] { WorkBilling.unbilledWork(in: nil, operatorID: "op", in: context).map(\.total) }
        func awaiting() -> [String] { WorkBilling.jobsAwaitingAPrice(in: nil, operatorID: "op", in: context).map(\.clientName) }
        #expect(offered() == [60] && awaiting() == ["mike"])
        CrewTwoPeople.keep(in: context)
        #expect(mikes.isOnHold && offered() == [60] && awaiting().isEmpty)
        #expect(CrewTwoPeople.answer(.billToo, for: mikes, in: context))
        #expect(offered() == [60] && awaiting() == ["mike"])
    }

    /// Two reports are two jobs, whatever a third record shares with both.
    @Test func jobsFromTwoReportsAreNeverPutTogether() async throws {
        let crew = try await Crew()
        defer { crew.finish() }
        let context = crew.fresh()
        let all = [record("ticked", at: 0, crew),
                   record("mike", key: "stop:m", report: "m", run: "a", at: 1, crew),   // no visit on that device
                   record("pat", report: "p", run: "b", at: 2, crew),
                   record("mike2", report: "m", run: "a", at: 3, crew),
                   record("own", run: "c", at: 4, crew),
                   record("pat2", key: "stop:p", report: "p", run: "b", at: 5, crew),
                   record("alone", key: "", at: 6, crew), record("alone2", key: "", at: 7, crew)]
        all.forEach { context.insert($0) }
        try context.save()
        func groups(_ records: [ServiceRecord]) -> Set<Set<String>> {
            Set(ServiceLog.jobs(records).map { Set($0.map(\.clientName)) })
        }
        let expected: Set<Set<String>> = [["ticked", "pat", "pat2"], ["mike", "mike2"], ["own"], ["alone"], ["alone2"]]
        #expect(groups(all) == expected && groups(all.reversed()) == expected)
        #expect(ServiceLog.mergeDuplicates(in: context, now: crew.start + 200_000) == 3)
        #expect(Set(try jobs(context).map(\.crewReportID)) == ["", "m", "p"])
        #expect(try jobs(context).count == 5)
    }

    /// The visit ticked off on one device, the report on another with no
    /// visit, and the copy that knows both: all one job.
    @Test func aTickedVisitJoinsBothCopies() async throws {
        let crew = try await Crew()
        defer { crew.finish() }
        let context = crew.fresh()
        let all = [record("Mowing", at: 0, crew), record("Mowing", key: "stop:m", report: "m", run: "a", at: 1, crew),
                   record("Mowing", report: "m", run: "a", at: 2, crew)]
        all.forEach { context.insert($0) }
        #expect(ServiceLog.jobs(all).count == 1)
        #expect(WorkBilling.unbilledWork(in: nil, operatorID: "op", in: context).map(\.total) == [40])
    }

    // MARK: What folding keeps

    private func line(_ name: String, _ price: Double? = 10, amount: String? = nil) -> ServiceRecord.Line {
        ServiceRecord.Line(serviceID: "id-" + name, name: name, unitType: "flat", price: price ?? 0,
                           needsPrice: price == nil ? true : nil, quantity: amount)
    }

    private func fold(_ first: ServiceRecord, _ second: ServiceRecord, _ crew: Crew, _ context: ModelContext) throws -> ServiceRecord {
        [first, second].forEach { context.insert($0) }
        try context.save()
        #expect(ServiceLog.mergeDuplicates(in: context, now: crew.start + 200_000) == 1)
        return try #require(try jobs(context).first)
    }

    /// A service the report has and the folded job doesn't is listed and
    /// pointed out: it would be nowhere else.
    @Test(arguments: ["billed copy", "later version", "later, billed", "both have it", "owner took it off"])
    func aServiceLeftOutByTheFoldIsPointedOut(_ what: String) async throws {
        let crew = try await Crew()
        defer { crew.finish() }
        let context = crew.fresh()
        let mowing = line("Mowing"), salt = line("Salt", amount: "3")
        let mikes = record("mike", report: "m", run: "a", at: 0, crew)
        mikes.lines = [mowing, salt]
        mikes.takenIn = CrewTakenIn(revision: 1, lines: [mowing, salt])
        let other = record("other", report: "m", run: "a", at: 1, crew)
        other.takenIn = CrewTakenIn(revision: 1, lines: [mowing, salt])
        switch what {
        case "billed copy":
            // Ticked off and invoiced elsewhere: the bill's services stand.
            let invoice = ServiceLog.newDraftInvoice(for: try crew.client(), items: [], operatorID: "op", now: crew.start, in: context)
            (other.crewReportID, other.crewReportData, other.runID, other.invoiceID) = ("", Data(), "", invoice.id.uuidString)
            other.lines = [mowing]
        case "later version", "later, billed":
            // The later one added the salt: taken in, but never on a bill.
            if what == "later, billed" { mikes.invoiceID = "x" }
            mikes.lines = [mowing]
            mikes.takenIn = CrewTakenIn(revision: 1, lines: [mowing])
            other.lines = [mowing, salt]
            other.takenIn = CrewTakenIn(revision: 2, lines: [mowing, salt])
        case "both have it": other.lines = [mowing, salt]
        default:
            mikes.lines = [mowing]
            other.lines = [mowing, salt]
        }
        let job = try fold(mikes, other, crew, context)
        let isLeftOut = what == "billed copy" || what == "later, billed"
        #expect(job.crewReportID == "m" && job.lines == (["both have it", "later version"].contains(what) ? [mowing, salt] : [mowing]))
        #expect(job.takenIn?.notApplied == (isLeftOut ? [salt] : []) && job.crewReviews == (isLeftOut ? [.changed] : []))
    }

    /// Listed already on the copy that goes: still listed.
    @Test func whatWasPointedOutStaysSo() async throws {
        let crew = try await Crew()
        defer { crew.finish() }
        let context = crew.fresh()
        let mowing = line("Mowing"), salt = line("Salt")
        let ticked = record("ticked", at: 0, crew), mikes = record("mike", report: "m", run: "a", at: 1, crew)
        ticked.lines = [mowing]
        mikes.lines = [mowing]
        mikes.takenIn = CrewTakenIn(revision: 1, lines: [mowing, salt], notApplied: [salt])
        mikes.addReviews(["changed"])
        let job = try fold(ticked, mikes, crew, context)
        #expect(job.takenIn?.notApplied == [salt] && job.crewReviews == [.changed])
    }

    /// The owner priced one copy: the price isn't lost with it. On a bill
    /// already, the job stays as billed.
    @Test(arguments: [false, true])
    func aPriceSetOnOneCopyIsKept(_ isBilled: Bool) async throws {
        let crew = try await Crew()
        defer { crew.finish() }
        let context = crew.fresh()
        let first = record("mike", report: "m", run: "a", at: 0, crew), second = record("mike", report: "m", run: "a", at: 1, crew)
        first.lines = [line("Salt", nil, amount: "a few"), line("Sand", nil)]
        second.lines = [line("Salt", 25, amount: "a few"), line("Sand", nil)]
        for copy in [first, second] { copy.takenIn = CrewTakenIn(revision: 1, lines: first.lines) }
        if isBilled {
            first.invoiceID = ServiceLog.newDraftInvoice(for: try crew.client(), items: [], operatorID: "op", now: crew.start, in: context).id.uuidString
        }
        // Until then they differ, and neither is offered.
        [first, second].forEach { context.insert($0) }
        #expect(WorkBilling.unbilledWork(in: nil, operatorID: "op", in: context).isEmpty)
        let job = try fold(first, second, crew, context)
        #expect(job.lines.map(\.needsPrice) == (isBilled ? [true, true] : [nil, true]))
        #expect(job.lines.map(\.price) == (isBilled ? [0, 0] : [25, 0]) && job.crewReviews.isEmpty)
    }
}
