import CoreData
import Foundation
import SwiftData
import Testing
@testable import PlowR

/// A stop a helper passed: a check below trigger, or a missed stop, in the
/// business's records, and never a job or a visit. Driven through `CrewSync`
/// and a fake engine; nothing reaches iCloud.
@MainActor
struct CrewPassTests {
    private typealias Crew = CrewImporterTests.Crew

    private func pass(_ crew: Crew, _ outcome: CrewStopReport.Outcome, stop: UUID = UUID(), revision: Int = 1,
                      after minutes: Double = 0, _ change: (inout CrewStopReport) -> Void = { _ in }) -> CrewStopReport {
        crew.report(stop: stop, after: minutes) {
            ($0.outcome, $0.revision, $0.notes) = (outcome, revision, "Under an inch")
            ($0.completedServiceIDs, $0.quantities, $0.serviceNames) = ([], [], [])
            if outcome == .cantService { ($0.cantServiceReason, $0.notes) = ("Gate locked", "Called them") }
            $0.arrivedAt = $0.startedAt
            change(&$0)
        }
    }

    private func checks(_ crew: Crew) throws -> [TriggerCheck] { try crew.fresh().fetch(FetchDescriptor<TriggerCheck>()) }
    private func missed(_ crew: Crew) throws -> [MissedStop] { try crew.fresh().fetch(FetchDescriptor<MissedStop>()) }

    // MARK: One report, one check or missed stop

    @Test func belowTriggerIsOneCheck() async throws {
        let crew = try await Crew()
        defer { crew.finish() }
        let due = try crew.visit()
        let report = pass(crew, .belowTrigger)
        await crew.arrive([report])
        await crew.arrive([report])
        try #require(try checks(crew).count == 1)
        let check = try checks(crew)[0]
        #expect(check.isFromStop && check.operatorID == "op" && check.note == "Under an inch")
        #expect(check.clientID == crew.pat.id.uuidString && check.clientName == "Pat Doe" && check.placeID == crew.pat.id.uuidString)
        #expect(check.runID == report.runID && check.stopID == report.stopID && check.routeName == "Monday early")
        #expect(check.checkedAt == crew.start + 600 && check.arrivedAt == crew.start)
        #expect(check.day == Calendar.current.startOfDay(for: crew.start - 3_600))
        #expect(check.performedByID == "_mike" && check.performedByName == "Mike")
        // No work: no job, no missed stop, and the visit and totals as they were.
        #expect(try crew.jobs().isEmpty && missed(crew).isEmpty)
        #expect(try crew.visits().map(\.status) == [.scheduled] && crew.visits().map(\.id) == [due.id])
        #expect(try crew.client().totalVisits == 0 && crew.client().lastServiceDate == nil)
        #expect(crew.reportsHere.isEmpty && crew.sync.heldReports.isEmpty)
        // The Service Report has it, as it has the business's own, and no name.
        let shown = ProofOfService.checks(of: try crew.client(), placeID: crew.pat.id.uuidString, from: crew.start - 86_400,
                                          to: crew.start, in: crew.fresh())
        try #require(shown.count == 1)
        #expect(!ProofOfService.lines(of: shown[0]).joined().contains("Mike"))
    }

    @Test func couldntServiceIsOneMissedStop() async throws {
        let crew = try await Crew()
        defer { crew.finish() }
        _ = try crew.visit()
        let report = pass(crew, .cantService) { $0.propertyID = "rental" }
        await crew.arrive([report])
        await crew.arrive([report])
        try #require(try missed(crew).count == 1)
        let stop = try missed(crew)[0]
        #expect(stop.operatorID == "op" && stop.clientID == crew.pat.id.uuidString && stop.clientName == "Pat Doe")
        #expect(stop.placeID == "rental" && stop.address == "9 Side Street")
        #expect(stop.reason == "Gate locked" && stop.note == "Called them")
        #expect(stop.runID == report.runID && stop.stopID == report.stopID && stop.routeID == report.routeID)
        #expect(stop.routeName == "Monday early" && stop.performedByID == "_mike" && stop.performedByName == "Mike")
        #expect(stop.reportedAt == crew.start + 600 && stop.arrivedAt == crew.start)
        #expect(stop.day == Calendar.current.startOfDay(for: crew.start - 3_600))
        #expect(try crew.jobs().isEmpty && checks(crew).isEmpty && crew.visits().map(\.status) == [.scheduled])
        #expect(try crew.client().totalVisits == 0 && crew.client().lastServiceDate == nil)
        // Nothing on the route's own stop, which the owner may be running.
        #expect(try crew.fresh().fetch(FetchDescriptor<RouteStop>()).allSatisfy { $0.cantServiceReason.isEmpty })
        #expect(crew.reportsHere.isEmpty && crew.sync.heldReports.isEmpty)
        #expect(ProofOfService.checks(of: try crew.client(), placeID: "rental", from: crew.start - 86_400, to: crew.start,
                                      in: crew.fresh()).isEmpty)
    }

    /// Both are on the client's timeline with who it was. The business's own
    /// check isn't, as before.
    @Test func theTimelineShowsBoth() async throws {
        let crew = try await Crew()
        defer { crew.finish() }
        let own = TriggerCheck(operatorID: "op", clientID: crew.pat.id.uuidString, clientName: "Pat Doe",
                               placeID: crew.pat.id.uuidString, day: crew.start)
        crew.harness.context.insert(own)
        try crew.harness.context.save()
        await crew.arrive([pass(crew, .belowTrigger), pass(crew, .cantService, after: 30),
                           pass(crew, .cantService, after: 60) { $0.cantServiceReason = "" }])
        let events = ClientTimeline.events(for: try crew.client(), now: crew.start, in: crew.fresh())
        #expect(events.map(\.title) == ["Couldn't service", "Couldn't service", "Below trigger"])
        #expect(events.map(\.detail) == ["Mike", "Mike: Gate locked", "Mike"])
        #expect(events.map(\.kind) == [.missedStop, .missedStop, .belowTrigger])
    }

    // MARK: Waiting, and what can't be kept

    /// Nobody to keep it with: listed, and still here after a relaunch.
    @Test(arguments: [true, false])
    func aPassWithNoClientIsListed(_ isDeletedClient: Bool) async throws {
        let crew = try await Crew()
        defer { crew.finish() }
        let gone = isDeletedClient ? UUID().uuidString : ""
        crew.harness.ownImportSucceeded = !isDeletedClient
        await crew.arrive([pass(crew, .cantService) { $0.clientID = gone }])
        #expect(crew.holds == [isDeletedClient ? .waitingForClient : .passed])
        crew.harness.ownImportSucceeded = true
        await crew.relaunch()
        #expect(crew.holds == [.passed] && crew.reportsHere.count == 1)
        #expect(try missed(crew).isEmpty && crew.jobs().isEmpty)
    }

    @Test func aPassWaitsForItsRun() async throws {
        let crew = try await Crew()
        defer { crew.finish() }
        await crew.arrive([pass(crew, .belowTrigger)], run: false, failed: true)
        #expect(try crew.holds == [.waitingForRun] && checks(crew).isEmpty)
        await crew.arrive([])
        #expect(try crew.holds.isEmpty && checks(crew).map(\.routeName) == ["Monday early"])
    }

    @Test(arguments: ["run", "stop", "finish"])
    func aPassThatDoesntSayWhichStopIsListed(_ missing: String) async throws {
        let crew = try await Crew()
        defer { crew.finish() }
        await crew.arrive([pass(crew, .belowTrigger) {
            switch missing {
            case "run": $0.runID = "r"
            case "stop": $0.stopID = "s"
            default: $0.finishedAt = nil
            }
        }])
        #expect(try crew.holds == [.unusable] && checks(crew).isEmpty && crew.reportsHere.count == 1)
    }

    // MARK: What a later version makes of it

    private func photo(_ crew: Crew, check: String = "", report: String = "") throws -> UUID {
        let photo = StopPhoto(operatorID: "op", clientID: crew.pat.id.uuidString, routeID: "", isBefore: true, imageData: Data([1]))
        (photo.checkID, photo.crewReportID) = (check, report)
        crew.harness.context.insert(photo)
        try crew.harness.context.save()
        return photo.id
    }
    private func photos(_ crew: Crew) throws -> [StopPhoto] { try crew.fresh().fetch(FetchDescriptor<StopPhoto>()) }

    /// In one save: a save that fails leaves the pass and its photo as they
    /// were, and no job.
    @Test(arguments: [CrewStopReport.Outcome.belowTrigger, .cantService])
    func aDoneReportReplacesAPass(_ outcome: CrewStopReport.Outcome) async throws {
        let crew = try await Crew()
        defer { crew.finish() }
        let stop = UUID(), first = pass(crew, outcome, stop: stop)
        await crew.arrive([first])
        let checkID = try checks(crew).first?.id.uuidString ?? ""
        let taken = try photo(crew, check: checkID, report: checkID.isEmpty ? first.recordName : "")
        let others = try photo(crew, report: "another-report")
        let done = crew.report(stop: stop) { $0.revision = 2 }

        var saves = 0
        crew.harness.saveJob = { _ in
            saves += 1
            throw CocoaError(.fileWriteOutOfSpace)
        }
        await crew.arrive([done])
        #expect(try saves == 1 && crew.holds == [.notSaved] && crew.jobs().isEmpty)
        #expect(try checks(crew).count + missed(crew).count == 1)
        #expect(try photos(crew).first { $0.id == taken }?.checkID == checkID)

        crew.harness.saveJob = {
            saves += 1
            try $0.save()
        }
        crew.sync.appBecameActive()
        await crew.sync.publishNow()
        let job = try crew.job()
        #expect(saves == 2 && job.isBillable && job.lines.map(\.price) == [40])
        #expect(try checks(crew).isEmpty && missed(crew).isEmpty && photos(crew).count == 2)
        let moved = try #require(try photos(crew).first { $0.id == taken })
        #expect(moved.recordID == job.id.uuidString && moved.checkID.isEmpty)
        #expect(try photos(crew).first { $0.id == others }?.recordID == "")
        #expect(try crew.client().totalVisits == 1)
    }

    /// Below trigger, then couldn't service, then below trigger again: one of
    /// them at a time, and the photo with it.
    @Test func aPassReplacesTheOther() async throws {
        let crew = try await Crew()
        defer { crew.finish() }
        let stop = UUID()
        await crew.arrive([pass(crew, .belowTrigger, stop: stop)])
        let first = try #require(try checks(crew).first?.id)
        _ = try photo(crew, check: first.uuidString)
        await crew.arrive([pass(crew, .cantService, stop: stop, revision: 2, after: 5)])
        #expect(try checks(crew).isEmpty && missed(crew).map(\.reason) == ["Gate locked"])
        let name = CrewStopReport.recordName(runID: crew.run.uuidString, stopID: stop.uuidString)
        #expect(try photos(crew).map(\.checkID) == [""] && photos(crew).map(\.crewReportID) == [name])
        await crew.arrive([pass(crew, .belowTrigger, stop: stop, revision: 3, after: 10)])
        let last = try #require(try checks(crew).first)
        #expect(try missed(crew).isEmpty && checks(crew).count == 1)
        #expect(try photos(crew).map(\.checkID) == [last.id.uuidString])
        // The same kind again changes the one there is.
        await crew.arrive([pass(crew, .belowTrigger, stop: stop, revision: 4, after: 10) { $0.notes = "Half an inch" }])
        #expect(try checks(crew).map(\.note) == ["Half an inch"] && checks(crew).map(\.id) == [last.id])
        #expect(try crew.jobs().isEmpty)
    }

    // MARK: Two devices

    private func copy(_ check: TriggerCheck, at time: Date, made: Date) -> TriggerCheck {
        let copy = TriggerCheck(operatorID: "op", clientID: check.clientID, clientName: check.clientName, placeID: check.placeID, day: check.day)
        (copy.sourceRaw, copy.checkedAt, copy.createdAt) = ("stop", time, made)
        (copy.runID, copy.stopID, copy.performedByName) = (check.runID, check.stopID, "Mike")
        copy.crewReportRevision = check.crewReportRevision
        return copy
    }

    /// What the records have of a passed stop, and which record it is.
    private func passes(_ crew: Crew) throws -> [String] {
        try checks(crew).map { "\($0.id) \($0.crewReportRevision) \($0.note) \($0.checkedAt)" }
            + missed(crew).map { "\($0.id) \($0.crewReportRevision) \($0.reason) \($0.note) \($0.reportedAt)" }
    }

    /// Another device took a later version in, and it came through iCloud while
    /// this one still had the earlier one waiting: that one changes nothing.
    @Test(arguments: [CrewStopReport.Outcome.belowTrigger, .cantService], CrewStopReport.Outcome.allCases)
    func anEarlierVersionNeverReplacesAPass(_ stored: CrewStopReport.Outcome, _ late: CrewStopReport.Outcome) async throws {
        let crew = try await Crew()
        defer { crew.finish() }
        let stop = UUID()
        await crew.arrive([pass(crew, stored, stop: stop, revision: 2, after: 30)])
        let before = try passes(crew)
        try #require(before.count == 1)
        let earlier = late == .done ? crew.report(stop: stop) : pass(crew, late, stop: stop) { $0.notes = "Said before" }
        await crew.arrive([earlier])
        #expect(try passes(crew) == before && crew.jobs().isEmpty && crew.client().totalVisits == 0)
        #expect(crew.reportsHere.isEmpty && crew.sync.heldReports.isEmpty)
    }

    /// A later version that says the same still counts as one taken in.
    @Test func aPassKnowsALaterVersionThatSaysTheSame() async throws {
        let crew = try await Crew()
        defer { crew.finish() }
        let stop = UUID()
        await crew.arrive([pass(crew, .cantService, stop: stop)])
        await crew.arrive([pass(crew, .cantService, stop: stop, revision: 3)])
        #expect(try missed(crew).map(\.crewReportRevision) == [3])
        await crew.arrive([crew.report(stop: stop) { $0.revision = 2 }])
        #expect(try missed(crew).count == 1 && crew.jobs().isEmpty)
    }

    /// One put back from a backup that didn't keep the version: any is later.
    @Test func aPassThatDoesntSayItsVersionIsReplaced() async throws {
        let crew = try await Crew()
        defer { crew.finish() }
        let stop = UUID()
        await crew.arrive([pass(crew, .cantService, stop: stop, revision: 2)])
        let context = crew.fresh()
        for stop in try context.fetch(FetchDescriptor<MissedStop>()) { stop.crewReportRevision = 0 }
        try context.save()
        await crew.arrive([crew.report(stop: stop)])
        #expect(try missed(crew).isEmpty && crew.jobs().count == 1)
    }

    /// Each device made its own of one report, or of two versions of it: the
    /// later stays, with every photo. The second time nothing changes.
    @Test(arguments: [0.0, 300, -300])
    func ofTwoDevicesPassesOneIsKept(_ later: Double) async throws {
        let crew = try await Crew()
        defer { crew.finish() }
        await crew.arrive([pass(crew, .belowTrigger)])
        let context = crew.fresh()
        let mine = try #require(try context.fetch(FetchDescriptor<TriggerCheck>()).first)
        let theirs = copy(mine, at: mine.checkedAt + later, made: mine.createdAt + 5)
        context.insert(theirs)
        // The business's own, by hand and at a stop, are none of this.
        let own = copy(mine, at: mine.checkedAt, made: mine.createdAt)
        own.performedByName = ""
        context.insert(own)
        try context.save()
        _ = try photo(crew, check: mine.id.uuidString)
        _ = try photo(crew, check: theirs.id.uuidString)

        let after = crew.fresh()
        #expect(try CrewPasses.settle(in: after))
        try after.save()
        let kept = later < 0 ? mine.id : theirs.id
        #expect(try Set(checks(crew).map(\.id)) == [kept, own.id])
        #expect(try photos(crew).map(\.checkID) == [kept.uuidString, kept.uuidString])
        #expect(try !CrewPasses.settle(in: after))
    }

    /// A later version is kept though the phone's clock was set back since.
    @Test func ofTwoVersionsTheLaterIsKeptWhateverItsTime() async throws {
        let crew = try await Crew()
        defer { crew.finish() }
        await crew.arrive([pass(crew, .belowTrigger)])
        let context = crew.fresh()
        let mine = try #require(try context.fetch(FetchDescriptor<TriggerCheck>()).first)
        let theirs = copy(mine, at: mine.checkedAt - 3_600, made: mine.createdAt - 5)
        theirs.crewReportRevision = 2
        context.insert(theirs)
        #expect(try CrewPasses.settle(in: context))
        try context.save()
        #expect(try checks(crew).map(\.id) == [theirs.id])
    }

    /// With two devices' checks here, a new version goes on the one every
    /// device keeps, in whichever order they are read; and a missed stop is
    /// never put on an older one of its kind that others delete.
    @Test(arguments: [true, false], [CrewStopReport.Outcome.belowTrigger, .cantService])
    func anImportKeepsTheSamePassAsSettling(_ latestIsFirst: Bool, _ next: CrewStopReport.Outcome) async throws {
        let crew = try await Crew()
        defer { crew.finish() }
        let stop = UUID()
        await crew.arrive([pass(crew, .belowTrigger, stop: stop)])
        let context = crew.fresh()
        let first = try #require(try context.fetch(FetchDescriptor<TriggerCheck>()).first)
        let older = copy(first, at: first.checkedAt, made: first.createdAt), latest = copy(first, at: first.checkedAt + 300, made: first.createdAt)
        let olderMissed = MissedStop(operatorID: "op", clientID: first.clientID, clientName: "Pat Doe", placeID: first.placeID, day: first.day)
        (olderMissed.runID, olderMissed.stopID, olderMissed.reportedAt) = (first.runID, first.stopID, first.checkedAt)
        olderMissed.crewReportRevision = 1
        context.delete(first)
        try context.save()
        for check in latestIsFirst ? [latest, older] : [older, latest] {
            context.insert(check)
            try context.save()
        }
        context.insert(olderMissed)
        try context.save()
        let kept = CrewPasses.latest(of: try CrewPasses.of(run: crew.run, stop: stop, in: crew.fresh()))
        #expect(kept?.id == latest.id)
        let olderID = olderMissed.id, latestID = latest.id

        await crew.arrive([pass(crew, next, stop: stop, revision: 2, after: 60) { $0.notes = "Half an inch" }])
        if next == .belowTrigger {
            #expect(try checks(crew).map(\.id) == [latestID] && checks(crew).map(\.note) == ["Half an inch"] && missed(crew).isEmpty)
        } else {
            #expect(try missed(crew).map(\.note) == ["Half an inch"] && missed(crew).map(\.id) != [olderID] && checks(crew).isEmpty)
        }
    }

    /// iCloud bringing the other device's is enough.
    @Test func aSyncKeepsOne() async throws {
        let crew = try await Crew()
        defer { crew.finish() }
        await crew.arrive([pass(crew, .belowTrigger)])
        let context = crew.fresh()
        let mine = try #require(try context.fetch(FetchDescriptor<TriggerCheck>()).first)
        let theirs = copy(mine, at: mine.checkedAt + 300, made: mine.createdAt + 5)
        context.insert(theirs)
        try context.save()
        #expect(try checks(crew).count == 2)
        let center = NotificationCenter()
        let observer = ClientStops.followRemoteChanges(of: crew.harness.container, center: center, after: .zero)
        defer { center.removeObserver(observer) }
        center.post(name: .NSPersistentStoreRemoteChange, object: nil)
        for _ in 0..<200 where try checks(crew).count > 1 { try await Task.sleep(for: .milliseconds(10)) }
        #expect(try checks(crew).map(\.id) == [theirs.id])
    }

    /// One device had the pass, the other the done job: the job stands. One
    /// that hadn't heard of a later pass is held, as an import would hold it,
    /// and an invoice stays as it is. Later is by version, else by time.
    @Test(arguments: [(0, 0.0, false), (0, 7_200, true), (1, 7_200, false), (3, 0, true), (3, 7_200, true)], [false, true])
    func aJobTakesInAPassFromAfterIt(_ pass: (revision: Int, after: Double, isLater: Bool), _ isBilled: Bool) async throws {
        let crew = try await Crew()
        defer { crew.finish() }
        let stop = UUID(), done = crew.report(stop: stop) { $0.revision = 2 }
        await crew.arrive([done])
        let context = crew.fresh()
        if isBilled {
            let made = WorkBilling.invoiceAll(WorkBilling.unbilledWork(in: nil, operatorID: "op", in: context), operatorID: "op", in: context)
            try #require(made.invoices.count == 1)
        }
        let check = TriggerCheck(operatorID: "op", clientID: crew.pat.id.uuidString, clientName: "Pat Doe", placeID: "", day: crew.start)
        (check.sourceRaw, check.runID, check.stopID, check.performedByName) = ("stop", done.runID, done.stopID, "Mike")
        (check.checkedAt, check.crewReportRevision, check.note) = (crew.start + pass.after, pass.revision, "Under an inch")
        context.insert(check)
        try context.save()
        _ = try photo(crew, check: check.id.uuidString)

        CrewPasses.keep(in: crew.fresh())
        let job = try crew.job()
        #expect(try checks(crew).isEmpty && photos(crew).map(\.recordID) == [job.id.uuidString])
        #expect(job.crewReviews == (pass.isLater ? [.undone] : []))
        #expect(job.isOnHold == (pass.isLater && !isBilled) && job.isBillable == !job.isOnHold)
        #expect(job.takenIn?.passedAs == (pass.isLater ? "belowTrigger" : nil))
        #expect(job.takenIn?.passNote == (pass.isLater ? "Under an inch" : nil))
        #expect(job.takenIn?.revision == max(2, pass.revision) && job.lines.map(\.price) == [40])
        // The report itself comes here too, and there is nothing more to say.
        await crew.arrive([self.pass(crew, .belowTrigger, stop: stop, revision: 3, after: 110)])
        #expect(try crew.job().crewReviews == [.undone] && crew.job().isOnHold == !isBilled && checks(crew).isEmpty)
    }

    /// The same of a missed stop, with why; and with another device's copy of
    /// the job on an invoice, neither copy is held.
    @Test(arguments: [false, true])
    func aJobTakesInAMissedStopFromAfterIt(_ hasInvoicedCopy: Bool) async throws {
        let crew = try await Crew()
        defer { crew.finish() }
        let done = crew.report()
        await crew.arrive([done])
        let context = crew.fresh()
        if hasInvoicedCopy {
            let copy = ServiceRecord(operatorID: "op", sourceKey: "", source: .route)
            ServiceRecord.Fields(of: try #require(try context.fetch(FetchDescriptor<ServiceRecord>()).first)).restore(to: copy)
            copy.invoiceID = UUID().uuidString
            context.insert(copy)
        }
        try insertMissedStop(of: done, revision: 2, crew, context)

        CrewPasses.keep(in: crew.fresh())
        let jobs = try crew.jobs()
        #expect(try missed(crew).isEmpty && jobs.count == (hasInvoicedCopy ? 2 : 1))
        for job in jobs {
            #expect(job.takenIn?.passedAs == "cantService" && job.takenIn?.passNote == "Gate locked\nCalled them")
            #expect(job.crewReviews == [.undone] && job.takenIn?.revision == 2)
            #expect(job.isOnHold == !hasInvoicedCopy && job.isBillable == hasInvoicedCopy)
        }
    }

    /// A job that lost what it had of its report can't say it has heard of the
    /// pass, so it is held as for one it hasn't.
    @Test func aJobThatLostWhatItHadIsHeldForAPass() async throws {
        let crew = try await Crew()
        defer { crew.finish() }
        let done = crew.report()
        await crew.arrive([done])
        let context = crew.fresh()
        try #require(try context.fetch(FetchDescriptor<ServiceRecord>()).first).crewReportData = Data("?".utf8)
        try insertMissedStop(of: done, revision: 2, crew, context)
        CrewPasses.keep(in: crew.fresh())
        let job = try crew.job()
        #expect(try missed(crew).isEmpty && job.isOnHold && job.crewReviews == [.undone])
        #expect(job.takenIn?.passedAs == "cantService" && job.takenIn?.revision == 2 && job.lines.map(\.price) == [40])
    }

    private func insertMissedStop(of report: CrewStopReport, revision: Int, _ crew: Crew, _ context: ModelContext) throws {
        let stop = MissedStop(operatorID: "op", clientID: crew.pat.id.uuidString, clientName: "Pat Doe", placeID: "", day: crew.start)
        (stop.runID, stop.stopID, stop.performedByName) = (report.runID, report.stopID, "Mike")
        (stop.reason, stop.note, stop.reportedAt, stop.crewReportRevision) = ("Gate locked", "Called them", crew.start + 900, revision)
        context.insert(stop)
        try context.save()
    }

    // MARK: With their client

    @Test(arguments: [true, false])
    func aMissedStopGoesWithTheClientsRecords(_ keepingRecords: Bool) async throws {
        let crew = try await Crew()
        defer { crew.finish() }
        await crew.arrive([pass(crew, .cantService)])
        ClientRemoval.delete(crew.pat, keepingRecords: keepingRecords, in: crew.harness.context)
        #expect(try missed(crew).count == (keepingRecords ? 1 : 0))
    }
}
