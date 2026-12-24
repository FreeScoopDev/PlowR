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

    private func calendar(_ zone: String) throws -> Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try #require(TimeZone(identifier: zone))
        return calendar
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
        let today = CrewHoldDay(of: crew.start - 3_600, calendar: .current)
        #expect(Set(job.crewReviewRaw.split(separator: ",").map(String.init)) == ["twoPeople", today.stored])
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
        #expect(own.holdText.hasPrefix("You and Mike both recorded") && own.holdText.hasSuffix("Your job won't be billed until you choose. "
            + "Mike's is on invoice \(made.invoices[0].invoiceNumber)."))
        #expect(CrewTwoPeople.answers(for: own, in: crew.harness.context) == [.billToo, .dontBill])
        #expect(!CrewTwoPeople.answer(.billInstead, for: own, in: crew.harness.context) && own.isOnHold)
    }

    /// The invoice gone, the one that was asked about still waits, and the
    /// other isn't held too. Answered, neither is asked about.
    @Test(arguments: [false, true])
    func anInvoiceDeletedHoldsNoSecondJob(_ isAnswered: Bool) async throws {
        let crew = try await Crew()
        defer { crew.finish() }
        await crew.arrive([crew.report()])
        let own = try ownJob(crew), context = crew.harness.context
        let mikes = try helpers(crew, in: context)
        let invoice = ServiceLog.newDraftInvoice(for: crew.pat, items: [], operatorID: "op", now: crew.start, in: context)
        mikes.invoiceID = invoice.id.uuidString
        CrewTwoPeople.keep(in: context)
        try #require(own.isOnHold)
        if isAnswered { #expect(CrewTwoPeople.answer(.billToo, for: own, in: context)) }
        ServiceLog.delete(invoice, in: context)
        try context.save()
        CrewTwoPeople.keep(in: context)
        #expect(mikes.isBillable && mikes.crewReviewRaw.isEmpty && own.isOnHold == !isAnswered)
        #expect(offered(crew) == [isAnswered ? 100 : 40])
        #expect(try !CrewTwoPeople.settle(in: context))
    }

    /// Bill This Job Too, then an invoice of the helper's alone: the
    /// business's own isn't asked about after all.
    @Test func anAnswerIsForBothJobs() async throws {
        let crew = try await Crew()
        defer { crew.finish() }
        let own = try ownJob(crew)
        await crew.arrive([crew.report()])
        let context = crew.harness.context, mikes = try helpers(crew, in: context)
        try #require(CrewTwoPeople.answer(.billToo, for: mikes, in: context))
        let listed = WorkBilling.ClientWork(client: crew.pat, records: [mikes])
        try #require(WorkBilling.invoice(listed, operatorID: "op", in: context) != nil)
        try context.save()
        #expect(try !CrewTwoPeople.settle(in: context))
        #expect(own.isBillable && own.crewReviewRaw.isEmpty && offered(crew) == [60])
        // Someone the answer wasn't about is still asked about.
        await crew.arrive([crew.report(after: 60) { $0.memberName = "Dana" }], by: "_dana")
        #expect(try crew.jobs().filter(\.isOnHold).map(\.performedByName) == ["Dana"])
    }

    /// Billed beside the business's own job, which is then deleted: a third
    /// person's job is still asked about, whichever of the two came first, and
    /// another of the business's own isn't. No charge asks nothing more.
    @Test(arguments: ["button", "page", "no charge"], [false, true])
    func anAnswerIsAboutThePersonItNames(_ how: String, _ laterIsOwn: Bool) async throws {
        let crew = try await Crew()
        defer { crew.finish() }
        let own = try ownJob(crew)
        await crew.arrive([crew.report { $0.memberName = "Mike, Jr." }])
        let context = crew.harness.context, mikes = try helpers(crew, in: context)
        try #require(mikes.isOnHold)
        if how == "page" {
            ServiceLog.update(mikes, lines: mikes.lines, notes: "", performedAt: mikes.performedAt, minutes: 10, isBillable: true,
                              opened: ServiceRecord.Fields(of: mikes), in: context)
        } else {
            #expect(CrewTwoPeople.answer(how == "button" ? .billToo : .dontBill, for: mikes, in: context))
        }
        #expect(mikes.isBillable == (how != "no charge") && mikes.crewReviews.isEmpty && !mikes.isOnHold)
        context.delete(own)
        try context.save()
        let later = try ownJob(crew) {
            $0.createdAt = .distantPast
            if !laterIsOwn { ($0.performedByID, $0.performedByName) = ("_dana", "Dana") }
        }
        CrewTwoPeople.keep(in: context)
        #expect(later.isOnHold == (how != "no charge" && !laterIsOwn) && mikes.crewReviews.isEmpty)
        #expect(mikes.isBillable == (how != "no charge"))
        #expect(try !CrewTwoPeople.settle(in: context))
    }

    /// Answered beside the business's own job, and then changed to a pass: no
    /// charge is still about everyone, and Bill This Job Too about that one.
    @Test(arguments: [CrewTwoPeople.Answer.dontBill, .billToo])
    func aPassLaterLeavesTheAnswerAsItWas(_ answer: CrewTwoPeople.Answer) async throws {
        let crew = try await Crew()
        defer { crew.finish() }
        let own = try ownJob(crew), report = crew.report()
        await crew.arrive([report])
        let context = crew.harness.context
        #expect(CrewTwoPeople.answer(answer, for: try helpers(crew, in: context), in: context))
        try context.save()
        var pass = report
        (pass.revision, pass.outcome, pass.completedServiceIDs, pass.quantities) = (2, .belowTrigger, [], [])
        await crew.arrive([pass])
        try #require(try helpers(crew).crewReviews == [.undone])
        context.delete(own)
        try context.save()
        await crew.arrive([crew.report(after: 60) { $0.memberName = "Dana" }], by: "_dana")
        let danas = try #require(try crew.jobs().first { $0.performedByName == "Dana" })
        #expect(danas.isOnHold == (answer == .billToo) && danas.isBillable == (answer == .dontBill))
    }

    /// The job it was held beside is deleted: billable again, if it was. Not
    /// while iCloud may still be bringing the other.
    @Test(arguments: ["the helper's", "their own", "no charge"])
    func aHoldGoesWithTheOtherJob(_ held: String) async throws {
        let crew = try await Crew()
        defer { crew.finish() }
        let context = crew.harness.context
        await crew.arrive([crew.report()])
        let mikes = try helpers(crew, in: context)
        if held == "no charge" {
            mikes.isBillable = false
            mikes.addReviews(["undone"])
        }
        if held == "their own" { mikes.invoiceID = "x" }
        let own = try ownJob(crew)
        CrewTwoPeople.keep(in: context)
        let (waits, other) = held == "their own" ? (own, mikes) : (mikes, own)
        try #require(waits.isOnHold && waits.crewReviews.contains(.twoPeople) && !other.isOnHold)
        other.invoiceID = ""
        #expect(ServiceLog.deleteRecord(other, in: context))
        try context.save()
        #expect(try !CrewTwoPeople.settle(isAllHere: false, in: context))
        CrewTwoPeople.keep(in: context)
        #expect(!context.hasChanges && !waits.crewReviews.contains(.twoPeople))
        #expect(waits.isBillable == (held != "no charge") && waits.isOnHold == (held == "no charge"))
        #expect(offered(crew) == ["the helper's": [40], "their own": [60]][held, default: []])
    }

    /// The business's own job was no charge on one of its two copies: it
    /// stays so when the hold goes.
    @Test func aCopyThatWasNoChargeStaysSo() async throws {
        let crew = try await Crew()
        defer { crew.finish() }
        let context = crew.harness.context
        await crew.arrive([crew.report()])
        let mikes = try helpers(crew, in: context)
        mikes.invoiceID = "x"
        let own = try ownJob(crew) { $0.sourceKey = "stop:own" }
        let copy = try ownJob(crew) { ($0.sourceKey, $0.isBillable) = ("stop:own", false) }
        CrewTwoPeople.keep(in: context)
        try #require(own.isOnHold)
        context.delete(mikes)
        try context.save()
        CrewTwoPeople.keep(in: context)
        #expect(own.isBillable && !copy.isBillable && copy.crewReviewRaw.isEmpty)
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

    /// The business's own run began 11:30 PM Eastern and the helper's an hour
    /// later: one day for a phone on Central time, two for one on Eastern. Once
    /// held, neither takes the hold off or adds one, and both know beside whom.
    @Test(arguments: [false, true])
    func twoTimeZonesDontUndoEachOther(_ easternIsFirst: Bool) async throws {
        let eastern = try calendar("America/New_York"), central = try calendar("America/Chicago")
        let crew = try await Crew()
        defer { crew.finish() }
        await crew.arrive([crew.report()])
        let context = crew.harness.context, mikes = try helpers(crew, in: context)
        let midnight = eastern.startOfDay(for: crew.start)
        mikes.runDay = midnight + 1_800
        let own = try ownJob(crew) { $0.runDay = midnight - 1_800 }

        if easternIsFirst { #expect(try !CrewTwoPeople.settle(in: context, calendar: eastern)) }
        #expect(try CrewTwoPeople.settle(in: context, calendar: central))
        for calendar in [eastern, central, eastern, central] {
            #expect(try !CrewTwoPeople.settle(in: context, calendar: calendar))
            #expect(mikes.isOnHold && own.isBillable && own.crewReviewRaw.isEmpty)
            #expect(CrewTwoPeople.others(of: mikes, in: context, calendar: calendar).map(\.id) == [own.id])
        }
        // The owner's answer on the phone that sees two days is about that job.
        #expect(CrewTwoPeople.answer(.billInstead, for: mikes, in: context, calendar: eastern))
        #expect(mikes.isBillable && !own.isBillable)
        for calendar in [eastern, central] { #expect(try !CrewTwoPeople.settle(in: context, calendar: calendar)) }
    }

    /// Only a job of the day it was held by keeps a hold, whether it says
    /// which that was or this device's day has to do.
    @Test(arguments: [(1.0, true), (3, false), (24, false), (24.5, false)], [true, false])
    func aJobOfAnotherDayKeepsNoHold(_ held: (hours: Double, isKept: Bool), _ saysItsDay: Bool) async throws {
        let crew = try await Crew(), eastern = try calendar("America/New_York")
        defer { crew.finish() }
        await crew.arrive([crew.report()])
        let context = crew.harness.context, mikes = try helpers(crew, in: context)
        let day = eastern.startOfDay(for: crew.start) + 7_200
        mikes.runDay = day
        let own = try ownJob(crew) { $0.runDay = day }
        #expect(try CrewTwoPeople.settle(in: context, calendar: eastern) && mikes.isOnHold)
        if !saysItsDay { mikes.crewReviewRaw = "twoPeople" }
        own.runDay = day - held.hours * 3_600
        #expect(try CrewTwoPeople.settle(in: context, calendar: eastern) == !held.isKept)
        #expect(mikes.isOnHold == held.isKept && mikes.isBillable != held.isKept)
        #expect(try !CrewTwoPeople.settle(in: context, calendar: eastern))
    }

    /// The business does the place every day. Its job of the day both were
    /// there is deleted: the hold goes, and is never about the day before.
    @Test func workTheDayBeforeKeepsNoHold() async throws {
        let crew = try await Crew()
        defer { crew.finish() }
        let context = crew.harness.context
        let before = try ownJob(crew, day: -1), own = try ownJob(crew)
        await crew.arrive([crew.report()])
        let mikes = try helpers(crew, in: context)
        try #require(mikes.isOnHold && CrewTwoPeople.others(of: mikes, in: context).map(\.id) == [own.id])
        context.delete(own)
        try context.save()
        #expect(try !CrewTwoPeople.settle(isAllHere: false, in: context) && mikes.isOnHold)
        #expect(mikes.holdText == "Mike's job won't be billed until you choose.")
        #expect(CrewTwoPeople.others(of: mikes, in: context).isEmpty)
        CrewTwoPeople.keep(in: context)
        #expect(mikes.isBillable && mikes.crewReviewRaw.isEmpty && before.isBillable && before.crewReviewRaw.isEmpty)
        #expect(offered(crew) == [100])
        #expect(try !CrewTwoPeople.settle(in: context))
    }

    /// Held by Central's day for a job that is then deleted, on a device that
    /// has it on one day with another: it is held for that one, all at once.
    @Test func aHoldLetGoIsPlacedAgainByThisDay() async throws {
        let crew = try await Crew()
        defer { crew.finish() }
        await crew.arrive([crew.report()])
        let eastern = try calendar("America/New_York"), central = try calendar("America/Chicago")
        let context = crew.harness.context, mikes = try helpers(crew, in: context)
        let midnight = eastern.startOfDay(for: crew.start)
        mikes.runDay = midnight + 1_800
        let late = try ownJob(crew) { $0.runDay = midnight - 1_800 }
        let morning = try ownJob(crew) { $0.runDay = midnight + 36_000 }
        #expect(try CrewTwoPeople.settle(in: context, calendar: central))
        #expect(mikes.holdDays == [CrewHoldDay(of: midnight + 1_800, calendar: central)])
        context.delete(late)
        try context.save()
        #expect(try CrewTwoPeople.settle(in: context, calendar: eastern))
        #expect(mikes.isOnHold && mikes.holdDays == [CrewHoldDay(of: midnight + 1_800, calendar: eastern)])
        for calendar in [eastern, central, eastern] {
            #expect(try !CrewTwoPeople.settle(in: context, calendar: calendar))
            #expect(CrewTwoPeople.others(of: mikes, in: context, calendar: calendar).map(\.id) == [morning.id])
        }
    }

    /// Two copies of the held job, each held on a device in another time zone
    /// beside another job: the hold stays while either is there, and is about
    /// one of the two at a time, the same on every device.
    @Test(arguments: [false, true])
    func twoCopiesHeldByTwoDays(_ isMerged: Bool) async throws {
        let crew = try await Crew()
        defer { crew.finish() }
        await crew.arrive([crew.report()])
        let eastern = try calendar("America/New_York"), central = try calendar("America/Chicago")
        let context = crew.harness.context, mikes = try helpers(crew, in: context)
        let midnight = eastern.startOfDay(for: crew.start)
        mikes.runDay = midnight + 1_800
        mikes.addReviews(["twoPeople", "utcOffset.-18000"])
        mikes.holdBillingIfNeeded()
        let copy = ServiceRecord(operatorID: "op", sourceKey: "", source: .route)
        ServiceRecord.Fields(of: mikes).restore(to: copy)
        (copy.createdAt, copy.crewReviewRaw) = (mikes.createdAt + 1, "twoPeople,utcOffset.-21600")
        context.insert(copy)
        let late = try ownJob(crew) { $0.runDay = midnight - 1_800 }
        let morning = try ownJob(crew) { $0.runDay = midnight + 36_000 }
        if isMerged {
            #expect(ServiceLog.mergeDuplicates(in: context, now: copy.createdAt + 90_000) == 1)
            #expect(mikes.crewReviewRaw == "twoPeople,utcOffset.-18000,utcOffset.-21600")
        }
        func expectHeld(beside own: ServiceRecord) throws {
            for calendar in [eastern, central] {
                #expect(try !CrewTwoPeople.settle(in: context, calendar: calendar))
                #expect(mikes.isOnHold && CrewTwoPeople.others(of: mikes, in: context, calendar: calendar).map(\.id) == [own.id])
            }
        }
        try expectHeld(beside: late)
        context.delete(late)
        try context.save()
        try expectHeld(beside: morning)
        context.delete(morning)
        try context.save()
        #expect(try CrewTwoPeople.settle(in: context, calendar: central))
        #expect(mikes.isBillable && mikes.crewReviewRaw.isEmpty)
    }

    /// The day the clocks go back has 25 hours, all of them that day's, on
    /// whichever device it is looked at next.
    @Test(arguments: [(0.5, 11.0), (11, 0.5), (24.5, 11), (0.5, 24.5), (24.5, 0.5)])
    func aDayOf25HoursIsSettledAtOnce(_ ownHour: Double, _ hour: Double) async throws {
        let crew = try await Crew(), eastern = try calendar("America/New_York"), central = try calendar("America/Chicago")
        defer { crew.finish() }
        await crew.arrive([crew.report()])
        let context = crew.harness.context, mikes = try helpers(crew, in: context)
        let day = try #require(eastern.date(from: DateComponents(year: 2026, month: 11, day: 1)))
        try #require(eastern.isDate(day + 24.5 * 3_600, inSameDayAs: day))
        mikes.runDay = day + hour * 3_600
        try ownJob(crew) { $0.runDay = day + ownHour * 3_600 }
        #expect(try CrewTwoPeople.settle(in: context, calendar: eastern))
        for calendar in [eastern, central, eastern] {
            #expect(try !CrewTwoPeople.settle(in: context, calendar: calendar) && mikes.isOnHold)
        }
    }

    /// The day the clocks go forward has 23: the first hour of the day after is
    /// not on it. The page doesn't name that job, no answer changes it, and it
    /// keeps no hold.
    @Test(arguments: ["named", "answered", "gone"])
    func aDayOf23HoursTakesInNoOther(_ then: String) async throws {
        let crew = try await Crew(), eastern = try calendar("America/New_York")
        defer { crew.finish() }
        await crew.arrive([crew.report()])
        let context = crew.harness.context, mikes = try helpers(crew, in: context)
        let day = try #require(eastern.date(from: DateComponents(year: 2026, month: 3, day: 8)))
        try #require(!eastern.isDate(day + 23.5 * 3_600, inSameDayAs: day))
        mikes.runDay = day + 3_600
        let after = try ownJob(crew) { ($0.runDay, $0.createdAt) = (day + 23.5 * 3_600, .distantPast) }
        let own = try ownJob(crew) { $0.runDay = day + 8 * 3_600 }
        #expect(try CrewTwoPeople.settle(in: context, calendar: eastern) && mikes.isOnHold)
        #expect(CrewTwoPeople.others(of: mikes, in: context, calendar: eastern).map(\.id) == [own.id])
        if then == "answered" {
            #expect(CrewTwoPeople.answer(.billInstead, for: mikes, in: context, calendar: eastern))
            #expect(!own.isBillable && after.isBillable && after.crewReviewRaw.isEmpty)
        }
        if then == "gone" {
            context.delete(own)
            try context.save()
            #expect(try CrewTwoPeople.settle(in: context, calendar: eastern) && !mikes.isOnHold && mikes.isBillable)
        }
    }

    @Test func aHoldsDayIsReadAsItWasKept() {
        for day in [CrewHoldDay.offset(-18_000), .span(from: 1_772_946_000, to: 1_773_028_800)] {
            #expect(CrewHoldDay(stored: day.stored) == day)
        }
        for other in ["twoPeople", "beside.RGFuYQ==", "day.1", "utcOffset.x"] { #expect(CrewHoldDay(stored: other) == nil) }
    }

    /// An import from iCloud that worked is looked at after a moment, never as
    /// its notice comes: the app's own context takes the changes in later.
    @Test func anImportIsLookedAtAfterAMoment() async throws {
        let crew = try await Crew()
        defer { crew.finish() }
        await crew.arrive([crew.report()])
        try ownJob(crew)
        let watch = CloudImportWatch(health: SyncHealth(defaults: UserDefaults(suiteName: "crew-\(UUID())") ?? .standard))
        var heard = 0
        ClientStops.Sweep(container: crew.harness.container, delay: .milliseconds(50)).follow(watch) { heard += 1 }
        watch.record(SyncEvent(kind: .importing, started: .now, ended: .now, succeeded: true))
        #expect(try heard == 1 && !helpers(crew).isOnHold)
        for _ in 0..<500 where try !helpers(crew).isOnHold { try await Task.sleep(for: .milliseconds(10)) }
        #expect(try helpers(crew).isOnHold)
    }

    /// With iCloud, everything is here only once an import has worked: signed
    /// out, none does. Without it, there is nothing to wait for.
    @Test(arguments: [(true, false, false), (true, true, true), (false, false, true), (false, true, true)])
    func whenEverythingIsHere(_ syncs: Bool, _ importSucceeded: Bool, _ isAllHere: Bool) {
        #expect(CrewTwoPeople.isAllHere(syncs: syncs, importSucceeded: importSucceeded) == isAllHere)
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

    /// Years of one client's work: only jobs of one place and day are compared.
    @Test func onlyJobsOfOneDayAreCompared() async throws {
        let crew = try await Crew()
        defer { crew.finish() }
        let jobs = try [0, 1, 2, 2.01, 3].map { day in
            CrewTwoPeople.Job([try ownJob(crew, day: day)], calendar: .current)
        } + [CrewTwoPeople.Job([try ownJob(crew, day: 1) { $0.propertyID = "rental" }], calendar: .current)]
        #expect(CrewTwoPeople.togetherOnADay(jobs).map(\.count).sorted() == [1, 1, 1, 1, 2])
    }

    /// A log with no helper's work is left exactly as it is.
    @Test func ownWorkIsNeverHeld() async throws {
        let crew = try await Crew()
        defer { crew.finish() }
        let jobs = [try ownJob(crew), try ownJob(crew) { $0.runID = "second" }]
        #expect(try !CrewTwoPeople.settle(in: crew.harness.context))
        #expect(jobs.allSatisfy { $0.isBillable && $0.crewReviewRaw.isEmpty } && offered(crew) == [120])
    }

    /// The job's page works its text out when it opens, not at every keystroke:
    /// it reads the client's other jobs.
    @Test func theJobsPageReadsTheHoldOnce() throws {
        let file = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .appending(path: "PlowR/Views/ServiceLog/ServiceRecordDetailView.swift")
        let lines = try String(contentsOf: file, encoding: .utf8).components(separatedBy: .newlines)
        // Again when it is put on hold or taken off, whichever of the two
        // values it goes by comes first.
        for value in ["crewReviewRaw", "isOnHold"] {
            #expect(lines.contains { $0.contains(".onChange(of: record.\(value)) { loadReasons() }") })
        }
        let reads = lines.filter { $0.contains("CrewWork.reasons(for: record") }
        #expect(reads.count == 1 && !lines.contains { $0.contains("record.holdText") })
        #expect(lines.contains { $0.contains("private func loadReasons()") })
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

    /// The business's own job, put on hold while its page was open, with Bill
    /// for This Work turned off there: no charge, also once the other is gone.
    @Test func turnedOffLateStaysOff() async throws {
        let crew = try await Crew()
        defer { crew.finish() }
        await crew.arrive([crew.report()])
        let context = crew.harness.context, mikes = try helpers(crew, in: context)
        mikes.invoiceID = "x"
        let own = try ownJob(crew), opened = ServiceRecord.Fields(of: own)
        CrewTwoPeople.keep(in: context)
        try #require(own.isOnHold)
        ServiceLog.update(own, lines: own.lines, notes: "", performedAt: own.performedAt, minutes: 10, isBillable: false,
                          opened: opened, in: context)
        #expect(!own.isBillable && !own.isOnHold && own.hasAnswered(.twoPeople))
        context.delete(mikes)
        try context.save()
        CrewTwoPeople.keep(in: context)
        #expect(!own.isBillable && offered(crew).isEmpty)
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

    /// Two copies of the business's own job, merged before anything else looked
    /// at them: the one that goes takes no answer or hold with it. One that was
    /// no charge here takes no hold, which would say that it was billable.
    @Test(arguments: [("", true, "answered.twoPeople", false, "answered.twoPeople", false),
                      ("twoPeople", false, "answered.twoPeople", true, "answered.twoPeople", true),
                      ("answered.twoPeople", true, "twoPeople", false, "answered.twoPeople", true),
                      ("", true, "twoPeople", false, "twoPeople", false),
                      ("", false, "twoPeople", false, "", false),
                      ("", true, "", false, "", true),
                      ("", true, "answered.twoPeople,beside.RGFuYQ==", true, "answered.twoPeople,beside.RGFuYQ==", true),
                      ("twoPeople,utcOffset.-18000", false, "answered.twoPeople,beside.RGFuYQ==", true,
                       "answered.twoPeople,beside.RGFuYQ==,utcOffset.-18000", true),
                      ("", true, "twoPeople,utcOffset.-18000", false, "twoPeople,utcOffset.-18000", false),
                      ("twoPeople,utcOffset.-21600", false, "twoPeople,utcOffset.-18000", false,
                       "twoPeople,utcOffset.-18000,utcOffset.-21600", false)])
    func aMergeOfOwnCopiesKeepsTheAnswer(_ raw: String, _ bills: Bool, _ copysRaw: String, _ copyBills: Bool,
                                         _ expected: String, _ isBilled: Bool) async throws {
        let crew = try await Crew()
        defer { crew.finish() }
        let context = crew.harness.context
        let own = try ownJob(crew) { ($0.sourceKey, $0.crewReviewRaw, $0.isBillable) = ("stop:own", raw, bills) }
        try ownJob(crew) {
            ($0.sourceKey, $0.crewReviewRaw, $0.isBillable) = ("stop:own", copysRaw, copyBills)
            $0.createdAt = own.createdAt + 1
        }
        #expect(ServiceLog.mergeDuplicates(in: context, now: own.createdAt + 90_000) == 1)
        #expect(own.crewReviewRaw == expected && own.isBillable == isBilled)
    }

    /// The copy that goes is on an invoice that hasn't come from iCloud yet: the
    /// job stays on it, with what it billed. Work with nothing of a crew's
    /// merges as it always has.
    @Test(arguments: [true, false])
    func aMergeKeepsAnInvoiceStillOnItsWay(_ isHelpers: Bool) async throws {
        let crew = try await Crew()
        defer { crew.finish() }
        let context = crew.harness.context
        if isHelpers { await crew.arrive([crew.report()]) }
        let job = isHelpers ? try helpers(crew, in: context) : try ownJob(crew)
        let before = job.lines, invoice = UUID().uuidString
        let copy = ServiceRecord(operatorID: "op", sourceKey: "", source: .route)
        ServiceRecord.Fields(of: job).restore(to: copy)
        (copy.createdAt, copy.invoiceID) = (job.createdAt + 1, invoice)
        copy.lines = before.map { var line = $0; line.price = 55; return line }
        let billed = copy.lines
        context.insert(copy)
        #expect(ServiceLog.mergeDuplicates(in: context, now: copy.createdAt + 90_000) == 1)
        #expect(job.invoiceID == (isHelpers ? invoice : "") && job.lines == (isHelpers ? billed : before))
    }

    /// Two copies of the held job, answered on one device: the answer is the
    /// job's, before the merge and after, and so is whom it names.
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
        answered.nameAnswer(beside: "_dana")
        let named = ServiceRecord.beside("_dana")
        try CrewTwoPeople.settle(in: context)
        #expect(asked.isBillable == bills && asked.crewReviews.isEmpty && asked.crewReviewRaw.contains(named))
        #expect(asked.billedBeside == (bills ? [named] : []))
        (asked.isBillable, asked.crewReviewRaw) = (false, "twoPeople")
        #expect(ServiceLog.mergeDuplicates(in: context, now: copy.createdAt + 90_000) == 1)
        #expect(try helpers(crew, in: context).isBillable == bills && helpers(crew, in: context).crewReviews.isEmpty)
        #expect(try helpers(crew, in: context).crewReviewRaw.contains(named))
    }
}
