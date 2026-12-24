import CloudKit
import Foundation
import SwiftData
import Testing
@testable import PlowR

/// What an arriving report does, for everything it can find here: each event
/// against each state, twice, as anything from iCloud can come again. The
/// app stopping between a save and its receipt is in `CrewReceiptTests`.
@MainActor
struct CrewImportRulesTests {
    enum State: String, CaseIterable, CustomTestStringConvertible {
        case nothing, check, missedStop, job, billed
        /// The owner deleted the job; or a receipt says it's in, and it isn't here.
        case removed, elsewhere
        var testDescription: String { rawValue }
        var isPass: Bool { self == .check || self == .missedStop }
        var isJob: Bool { self == .job || self == .billed }
    }

    enum Event: String, CaseIterable, CustomTestStringConvertible {
        case sameVersion, olderVersion, newerDone, newerPass, deletedInICloud, otherDevice, otherPerson, clientDeleted, photo
        var testDescription: String { rawValue }
    }

    // MARK: The decision

    @Test func whatIsMadeOfAReport() {
        func report(_ outcome: CrewStopReport.Outcome, client: String = "c", services: [String] = ["s"], revision: Int = 2) -> CrewStopReport {
            CrewStopReport(runID: "r", stopID: "s", routeID: "", clientID: client, clientName: "", address: "", outcome: outcome,
                           completedServiceIDs: services, memberID: "", memberName: "", appVersion: "", revision: revision)
        }
        #expect(CrewImportRules.decide(report(.done), jobRevision: nil) == .makeJob)
        #expect(CrewImportRules.decide(report(.done, services: []), jobRevision: nil) == .makeJob)
        #expect(CrewImportRules.decide(report(.done, client: ""), jobRevision: nil) == .makeJob)
        #expect(CrewImportRules.decide(report(.done, client: "", services: []), jobRevision: nil) == .hold(.nothingEntered))
        for pass in [CrewStopReport.Outcome.belowTrigger, .cantService] {
            #expect(CrewImportRules.decide(report(pass), jobRevision: nil) == .makePass)
            #expect(CrewImportRules.decide(report(pass, client: ""), jobRevision: nil) == .hold(.passed))
        }
        for outcome in CrewStopReport.Outcome.allCases {
            #expect(CrewImportRules.decide(report(outcome), jobRevision: 1) == .changeJob)
            #expect(CrewImportRules.decide(report(outcome), jobRevision: 2) == .alreadyIn)
            #expect(CrewImportRules.decide(report(outcome), jobRevision: 3) == .alreadyIn)
            // Passed, and no job. One that doesn't say its version is 0.
            let made: CrewImportRules.Decision = outcome == .done ? .makeJob : .makePass
            for (stored, expected) in [(0, made), (1, made), (2, made), (3, .alreadyIn)] {
                #expect(CrewImportRules.decide(report(outcome), jobRevision: nil, passRevision: stored) == expected)
            }
            #expect(CrewImportRules.decide(report(outcome), jobRevision: 1, passRevision: 3) == .changeJob)
            // With a receipt: the owner's delete goes before what is here.
            #expect(CrewImportRules.decide(report(outcome), jobRevision: nil, receipt: .taken) == .hold(.receivedElsewhere))
            #expect(CrewImportRules.decide(report(outcome), jobRevision: 1, receipt: .taken) == .changeJob)
            #expect(CrewImportRules.decide(report(outcome), jobRevision: nil, hasPass: true, receipt: .taken) == made)
            for job in [nil, 1] {
                #expect(CrewImportRules.decide(report(outcome), jobRevision: job, receipt: .removed(2)) == .alreadyIn)
                #expect(CrewImportRules.decide(report(outcome), jobRevision: job, receipt: .removed(1)) == .hold(.changedAfterDelete))
            }
        }
    }

    // MARK: The table

    /// What the records have, whatever its order.
    private struct Records: Equatable {
        var jobs: [ServiceRecord.Fields]
        var checks: [String]
        var missed: [String]
        var invoiced: [Double]
        var visits: Int
        var photos: [String]

        @MainActor init(_ crew: CrewImporterTests.Crew) throws {
            let context = crew.fresh()
            jobs = try crew.jobs().map { ServiceRecord.Fields(of: $0) }
            checks = try context.fetch(FetchDescriptor<TriggerCheck>()).map { "\($0.id) \($0.crewReportRevision) \($0.note) \($0.checkedAt) \($0.day)" }.sorted()
            missed = try context.fetch(FetchDescriptor<MissedStop>())
                .map { "\($0.id) \($0.crewReportRevision) \($0.reason) \($0.note) \($0.reportedAt) \($0.day)" }.sorted()
            invoiced = try context.fetch(FetchDescriptor<Proposal>()).map(\.total)
            visits = try context.fetch(FetchDescriptor<Client>()).reduce(0) { $0 + $1.totalVisits }
            photos = try context.fetch(FetchDescriptor<StopPhoto>()).map { "\($0.id) \($0.recordID) \($0.checkID) \($0.crewReportID)" }
        }
        var passes: Int { checks.count + missed.count }
    }

    private func report(_ crew: CrewImporterTests.Crew, _ stop: UUID, _ outcome: CrewStopReport.Outcome, revision: Int,
                        after minutes: Double = 0) -> CrewStopReport {
        crew.report(stop: stop, after: minutes) {
            ($0.outcome, $0.revision) = (outcome, revision)
            guard outcome != .done else { return }
            ($0.completedServiceIDs, $0.quantities, $0.serviceNames) = ([], [], [])
            if outcome == .cantService { $0.cantServiceReason = "Gate locked" }
        }
    }

    @Test(arguments: State.allCases, Event.allCases)
    func eachEventInEachState(_ state: State, _ event: Event) async throws {
        let crew = try await CrewImporterTests.Crew()
        defer { crew.finish() }
        let stop = UUID()
        let outcome: CrewStopReport.Outcome = switch state {
        case .check: .belowTrigger
        case .missedStop: .cantService
        case .nothing, .job, .billed, .removed, .elsewhere: .done
        }
        let base = report(crew, stop, outcome, revision: 2)
        if state == .elsewhere {
            crew.sync.handle(.fetched(records: [CrewReceiptTests.fromOwner(CrewReceipt(
                reportID: base.recordName, importedAt: crew.start + 900, serviceRecordID: "x", revision: 2))], deletions: []))
        } else if state != .nothing {
            await crew.arrive([base])
        }
        if state == .removed {
            let context = crew.fresh()
            ServiceLog.deleteRecord(try #require(try context.fetch(FetchDescriptor<ServiceRecord>()).first), in: context)
            try context.save()
            await crew.sync.publishNow()
        }
        if state == .billed {
            let context = crew.fresh()
            let made = WorkBilling.invoiceAll(WorkBilling.unbilledWork(in: nil, operatorID: "op", in: context), operatorID: "op", in: context)
            try #require(made.invoices.count == 1)
        }
        let before = try Records(crew)
        try #require(before.jobs.count == (state.isJob ? 1 : 0) && before.passes == (state.isPass ? 1 : 0))

        try await happen(event, state, base, crew)
        let after = try Records(crew)
        try expect(after, since: before, event, state, crew, of: base)
        // Nothing is gone unsaid: in the records, or still here and listed. But
        // for what the owner deleted, and what hasn't come to this device.
        let isKnown = state == .removed || state == .elsewhere && event == .deletedInICloud || state == .elsewhere && event == .otherDevice
        #expect(isKnown || after.jobs.count + after.passes + crew.sync.heldReports.count + crew.sync.heldPhotos.count >= 1)
        #expect(crew.sync.heldReports.count == crew.reportsHere.count)
        // Never a second job to bill.
        #expect(WorkBilling.unbilledWork(in: nil, operatorID: "op", in: crew.fresh()).flatMap(\.records).count <= (state == .billed ? 0 : 1))
        #expect(after.invoiced == before.invoiced)
        try expectReceipts(crew, state, base)

        try await happen(event, state, base, crew, again: true)
        #expect(try Records(crew) == after)
    }

    /// A receipt for whatever is in the records, and none for what isn't.
    private func expectReceipts(_ crew: CrewImporterTests.Crew, _ state: State, _ base: CrewStopReport) throws {
        let context = crew.fresh(), receipts = crew.harness.saved().receipts
        for (name, kept) in receipts where !kept.isRemoved && !(state == .elsewhere && name == base.recordName) {
            #expect(try CrewPhotos.home(ofReport: name, in: context) != nil, "Said to be received, and isn't here")
        }
        let passes = try context.fetch(FetchDescriptor<TriggerCheck>()).map(CrewPass.check) + context.fetch(FetchDescriptor<MissedStop>()).map(CrewPass.missed)
        for name in try crew.jobs().map(\.crewReportID) + passes.map(\.reportName) { #expect(receipts[name]?.isRemoved == false) }
        #expect(receipts[base.recordName]?.isRemoved == (state == .removed ? true : receipts[base.recordName].map { _ in false }))
    }

    private func happen(_ event: Event, _ state: State, _ base: CrewStopReport, _ crew: CrewImporterTests.Crew,
                        again: Bool = false) async throws {
        let stop = try #require(UUID(uuidString: base.stopID))
        switch event {
        case .sameVersion:
            await crew.arrive([base])
        case .olderVersion:
            var older = base
            older.revision = 1
            // Not what is here, or it would change nothing whatever its version.
            older.notes = "Said before"
            await crew.arrive([older])
        case .newerDone:
            var next = report(crew, stop, .done, revision: 3, after: 5)
            next.customItemNames = ["Raked"]
            await crew.arrive([next])
        case .newerPass:
            // The other kind, of a pass.
            await crew.arrive([report(crew, stop, state == .check ? .cantService : .belowTrigger, revision: 3, after: 5)])
        case .deletedInICloud:
            // Not yet taken in, where there is nothing: its client was awaited.
            let isNew = state == .nothing && !again
            if isNew {
                crew.harness.ownImportSucceeded = false
                var waiting = base
                waiting.clientID = UUID().uuidString
                await crew.arrive([waiting])
                #expect(crew.holds == [.waitingForClient])
            }
            crew.sync.handle(.fetched(records: [], deletions: [
                CrewDeletedRecord(zoneName: CrewSync.zoneName, name: base.recordName, type: "CrewStopReport")
            ]))
            crew.harness.ownImportSucceeded = true
            crew.sync.ownImportSucceeded()
            await crew.sync.publishNow()
        case .otherDevice:
            if !again { try addTheOtherDevices(crew) }
            let context = crew.fresh()
            ServiceLog.mergeDuplicates(in: context, now: .now + 90_000)
            CrewTwoPeople.keep(in: context)
            CrewPasses.keep(in: context)
            if state == .nothing { await crew.arrive([base]) }
        case .otherPerson:
            await crew.arrive([crew.report(stop: stop, after: 60) {
                ($0.runID, $0.memberName) = (Self.danasRun, "Dana")
            }], by: "_dana")
        case .clientDeleted:
            if !again { ClientRemoval.delete(crew.pat, keepingRecords: true, in: crew.harness.context) }
            await crew.arrive([base])
        case .photo:
            let photo = CrewPhoto(photoID: Self.photoID, reportID: base.recordName, isBefore: true, takenAt: crew.start)
            let file = crew.harness.files.root.appending(path: "incoming.jpg")
            try TestPicture.data(width: 40, height: 20).write(to: file)
            crew.sync.handle(.fetched(records: [
                CrewCloudRecord.ckRecord(from: photo.record, zoneID: CrewCloudRecordTests.zone, imageFile: file)
            ], deletions: []))
            await crew.arrive([])
        }
    }

    private static let photoID = UUID().uuidString
    private static let danasRun = UUID().uuidString

    /// What another of the owner's devices made of the same report.
    private func addTheOtherDevices(_ crew: CrewImporterTests.Crew) throws {
        let context = crew.fresh()
        for job in try context.fetch(FetchDescriptor<ServiceRecord>()) {
            let copy = ServiceRecord(operatorID: "op", sourceKey: "", source: .route)
            var fields = ServiceRecord.Fields(of: job)
            fields.invoiceID = ""
            fields.restore(to: copy)
            copy.createdAt = job.createdAt + 5
            context.insert(copy)
        }
        for check in try context.fetch(FetchDescriptor<TriggerCheck>()) {
            let copy = TriggerCheck(operatorID: "op", clientID: check.clientID, clientName: check.clientName, placeID: check.placeID, day: check.day)
            (copy.sourceRaw, copy.checkedAt, copy.createdAt) = ("stop", check.checkedAt, check.createdAt + 5)
            (copy.runID, copy.stopID, copy.performedByName) = (check.runID, check.stopID, "Mike")
            copy.crewReportRevision = check.crewReportRevision
            context.insert(copy)
        }
        for missed in try context.fetch(FetchDescriptor<MissedStop>()) {
            let copy = MissedStop(operatorID: "op", clientID: missed.clientID, clientName: missed.clientName, placeID: missed.placeID, day: missed.day)
            (copy.reason, copy.reportedAt, copy.createdAt) = (missed.reason, missed.reportedAt, missed.createdAt + 5)
            (copy.runID, copy.stopID, copy.performedByName) = (missed.runID, missed.stopID, "Mike")
            copy.crewReportRevision = missed.crewReportRevision
            context.insert(copy)
        }
        try context.save()
        // Both are there, and the job is offered once at most already.
        #expect(WorkBilling.unbilledWork(in: nil, operatorID: "op", in: context).flatMap(\.records).count <= 1)
    }

    private func expect(_ after: Records, since before: Records, _ event: Event, _ state: State,
                        _ crew: CrewImporterTests.Crew, of report: CrewStopReport) throws {
        let jobs = try crew.jobs(), mine = jobs.first { $0.performedByName == "Mike" }
        if event != .photo { #expect(after.photos.isEmpty) }
        switch (event, state) {
        case (.otherPerson, .removed), (.otherPerson, .elsewhere):
            #expect(jobs.map(\.performedByName) == ["Dana"] && jobs[0].isBillable && crew.sync.heldReports.isEmpty)
        case (.photo, .removed):
            #expect(jobs.isEmpty && after.photos == ["\(Self.photoID)   \(report.recordName)"] && crew.sync.heldPhotos.isEmpty)
        case (.newerDone, .removed), (.newerPass, .removed):
            #expect(after == before && crew.holds == [.changedAfterDelete])
        case (.clientDeleted, .removed):
            #expect(jobs.isEmpty && after.passes == 0 && crew.sync.heldReports.isEmpty)
        case (_, .removed):
            #expect(after == before && crew.sync.heldReports.isEmpty)
        case (.photo, .elsewhere):
            #expect(after == before && crew.sync.heldPhotos.map(\.hold) == [.waitingForReport])
        case (.deletedInICloud, .elsewhere), (.otherDevice, .elsewhere):
            #expect(after == before && crew.sync.heldReports.isEmpty)
        case (_, .elsewhere):
            #expect(after == before && crew.holds == [.receivedElsewhere])

        case (.photo, .nothing):
            #expect(jobs.isEmpty && after.passes == 0 && after.photos.isEmpty && crew.sync.heldPhotos.map(\.hold) == [.waitingForReport])
        case (.photo, _):
            #expect(after.jobs == before.jobs && after.checks == before.checks && after.missed == before.missed && after.visits == before.visits)
            let check = after.checks.first.map { String($0.prefix(36)) } ?? ""
            #expect(after.photos == ["\(Self.photoID) \(mine?.id.uuidString ?? "") \(check) \(report.recordName)"] && crew.sync.heldPhotos.isEmpty)

        case (.sameVersion, .nothing), (.olderVersion, .nothing), (.newerDone, .nothing), (.otherDevice, .nothing):
            #expect(jobs.count == 1 && after.passes == 0 && after.visits == 1 && mine?.isBillable == true)
        case (.newerPass, .nothing):
            #expect(jobs.isEmpty && after.checks.count == 1 && after.missed.isEmpty && after.visits == 0)
        case (.deletedInICloud, .nothing), (.clientDeleted, .nothing):
            #expect(jobs.count == 1 && after.passes == 0 && crew.sync.heldReports.isEmpty)
        case (.otherPerson, .nothing):
            #expect(jobs.map(\.performedByName) == ["Dana"] && jobs[0].isBillable)

        case (.sameVersion, _), (.olderVersion, _), (.deletedInICloud, _), (.clientDeleted, _):
            #expect(after.jobs == before.jobs && after.checks == before.checks && after.missed == before.missed)
            if event != .clientDeleted { #expect(after.visits == before.visits) }

        case (.newerDone, .check), (.newerDone, .missedStop):
            #expect(jobs.count == 1 && after.passes == 0 && after.visits == 1 && mine?.isBillable == true)
        case (.newerDone, .job):
            #expect(jobs.count == 1 && mine?.lines.map(\.name) == ["Mowing", "Raked"] && mine?.crewReviews == [] && after.visits == 1)
        case (.newerDone, .billed):
            #expect(jobs.count == 1 && mine?.servicesData == before.jobs[0].servicesData && mine?.crewReviews == [.changed])

        case (.newerPass, .check):
            #expect(jobs.isEmpty && after.checks.isEmpty && after.missed.count == 1)
        case (.newerPass, .missedStop):
            #expect(jobs.isEmpty && after.checks.count == 1 && after.missed.isEmpty)
        case (.newerPass, .job):
            #expect(jobs.count == 1 && after.passes == 0 && mine?.isOnHold == true && mine?.crewReviews == [.undone])
        case (.newerPass, .billed):
            #expect(jobs.count == 1 && after.passes == 0 && mine?.crewReviews == [.undone])
            #expect(mine?.isBillable == true && mine?.servicesData == before.jobs[0].servicesData)

        case (.otherDevice, _):
            #expect(jobs.count == before.jobs.count && after.passes == before.passes)
            if state == .billed { #expect(mine?.invoiceID.isEmpty == false) }

        case (.otherPerson, .check), (.otherPerson, .missedStop):
            #expect(after.checks == before.checks && after.missed == before.missed)
            #expect(jobs.map(\.performedByName) == ["Dana"] && jobs[0].isBillable)
        case (.otherPerson, .job), (.otherPerson, .billed):
            #expect(jobs.count == 2 && mine.map { ServiceRecord.Fields(of: $0) } == before.jobs[0])
            #expect(jobs.first { $0.performedByName == "Dana" }?.isOnHold == true)
        }
    }
}
