import CloudKit
import Foundation
import SwiftData
import Testing
@testable import PlowR

/// What is deleted from the business's zone in iCloud, and when: nothing that
/// isn't safely in the records, and nothing on a guess. Driven through
/// `CrewSync` and a fake engine; nothing reaches iCloud.
@MainActor
struct CrewCleanupTests {
    private typealias Crew = CrewImporterTests.Crew
    private static let day: TimeInterval = 86_400

    /// iCloud takes every receipt waiting to go.
    private func iCloudSaves(_ crew: Crew) {
        let saved = crew.harness.saved().receipts.filter(\.value.isWaiting).keys.sorted()
            .compactMap { crew.sync.record(named: "receipt-" + $0) }
        crew.sync.handle(.sent(saved: saved, failed: [], deleted: [], failedDeletes: [:]))
    }
    private func fromHelper(_ record: CrewRecord, at time: Date) -> CKRecord {
        CrewCloudRecordTests.Saved.make(record, by: "_mike", changedBy: "_mike", at: time)
    }
    private func kept(_ name: String, _ crew: Crew) -> CrewKeptReceipt? { crew.harness.saved().receipts[name] }
    private func receipt(_ name: String, _ crew: Crew, by writer: String = CKCurrentUserDefaultName) throws -> CKRecord {
        let receipt = try CrewReceipt(record: try #require(kept(name, crew)).receipt.record)
        return CrewReceiptTests.fromOwner(receipt, by: writer)
    }

    /// A job received at `start`, whose upload began a minute later, a week on.
    private func received(_ report: ((Crew) -> CrewStopReport)? = nil) async throws -> (crew: Crew, report: CrewStopReport) {
        let crew = try await Crew()
        let report = report?(crew) ?? crew.report()
        crew.harness.now = crew.start
        await crew.arrive([report])
        iCloudSaves(crew)
        crew.harness.uploadBegan = crew.start + 60
        crew.harness.now = crew.start + 7 * Self.day
        return (crew, report)
    }

    /// iCloud has `records`, and every receipt as it is here unless told
    /// otherwise. A fetch that brings nothing ends, and what follows from it.
    private func cleanUp(_ crew: Crew, iCloudHas records: [CKRecord], bringing: [CKRecord] = [], failed: Bool = false) async throws {
        let told = Set(records.map(\.recordID.recordName))
        let receipts = try crew.harness.saved().receipts.keys.filter { !told.contains("receipt-" + $0) }.map { try receipt($0, crew) }
        crew.harness.engine?.answer = CrewRecordsAgain(records: records + receipts)
        await fetch(crew, bringing: bringing, failed: failed)
    }
    private func fetch(_ crew: Crew, bringing: [CKRecord] = [], failed: Bool = false) async {
        crew.sync.handle(.willFetch)
        if !bringing.isEmpty { crew.sync.handle(.fetched(records: bringing, deletions: [])) }
        crew.sync.handle(.zoneFetchEnded(zoneName: CrewSync.zoneName, failed: failed))
        crew.sync.handle(.didFetch)
        await crew.sync.publishNow()
        await crew.sync.cleaningUp?.value
    }
    private func deleted(_ crew: Crew) -> [String] { crew.harness.engines.flatMap(\.allDeletes).sorted() }
    private func iCloudDeletes(_ names: [String], _ crew: Crew) {
        crew.sync.handle(.sent(saved: [], failed: [], deleted: names, failedDeletes: [:]))
    }
    private func lock(_ file: URL, _ permissions: Int) throws {
        try FileManager.default.setAttributes([.posixPermissions: permissions], ofItemAtPath: file.path)
    }

    private func photo(of report: CrewStopReport, _ crew: Crew) -> CrewPhoto {
        CrewPhoto(photoID: UUID().uuidString, reportID: report.recordName, isBefore: false, takenAt: crew.start + 300)
    }
    private func arrive(_ photo: CrewPhoto, _ crew: Crew, picture: Data? = nil) async throws {
        let file = crew.harness.files.root.appending(path: "incoming-\(UUID().uuidString).jpg")
        try (picture ?? TestPicture.data(width: 40, height: 20)).write(to: file)
        await fetch(crew, bringing: [CrewCloudRecord.ckRecord(from: photo.record, zoneID: CrewCloudRecordTests.zone, imageFile: file)])
    }

    // MARK: A report

    enum Missing: String, CaseIterable {
        case nothing
        case aWeek, theReceiptInICloud, theOwnersHand, aReceiptAsItIsHere, theOwnersHandInICloud, aReceiptThere, theReceiptsDate
        case theJob, thisVersionOfTheJob, itsVersion
        case anUpload, aLaterUpload, whenItWasSaved
        case itsImport, itsReading, itsDeletesSave
        case aWholeFetch, anAnswerFromICloud, itsReportInTheAnswer, theLatestVersion
        case aSavedState, aReadableState
    }

    /// Dismissed by the owner because it couldn't be read: it goes a week later
    /// as any other, and a later version of it stays.
    @Test(arguments: [true, false], [1, 2])
    func aDismissedReportGoesAfterAWeek(_ parses: Bool, _ inICloud: Int) async throws {
        let crew = try await Crew()
        defer { crew.finish() }
        let report = crew.report { ($0.startedAt, $0.finishedAt) = (nil, nil) }
        var record = report.record
        if !parses { record.fields["outcome"] = nil }
        crew.harness.now = crew.start
        await fetch(crew, bringing: [fromHelper(record, at: crew.start)])
        crew.sync.dismiss(report: report.recordName)
        iCloudSaves(crew)
        crew.harness.uploadBegan = crew.start + 60
        record.fields["revision"] = .whole(inICloud)
        crew.harness.now = crew.start + 7 * Self.day - 1
        try await cleanUp(crew, iCloudHas: [fromHelper(record, at: crew.start)])
        #expect(deleted(crew).isEmpty)
        crew.harness.now = crew.start + 7 * Self.day + 600
        try await cleanUp(crew, iCloudHas: [fromHelper(record, at: crew.start)])
        #expect(deleted(crew) == (inICloud == 1 ? [report.recordName] : []))
        #expect(try crew.jobs().isEmpty)
    }

    /// iCloud has a version that reads, which this device hasn't fetched: nobody
    /// dismissed that one.
    @Test func aVersionThatReadsOutlivesADismissal() async throws {
        let crew = try await Crew()
        defer { crew.finish() }
        let report = crew.report()
        var broken = report.record
        broken.fields["outcome"] = nil
        crew.harness.now = crew.start
        await fetch(crew, bringing: [fromHelper(broken, at: crew.start)])
        crew.sync.dismiss(report: report.recordName)
        iCloudSaves(crew)
        crew.harness.uploadBegan = crew.start + 60
        crew.harness.now = crew.start + 7 * Self.day + 600
        try await cleanUp(crew, iCloudHas: [fromHelper(report.record, at: crew.start)])
        #expect(deleted(crew).isEmpty)
        try await cleanUp(crew, iCloudHas: [fromHelper(broken, at: crew.start)])
        #expect(deleted(crew) == [report.recordName])
    }

    /// The same of a change to a job the owner deleted. Of one that is here, the
    /// change was never taken in, so it stays.
    @Test(arguments: [false, true])
    func aChangeThatCanNotBeReadGoesOnlyIfTheJobIsDeleted(_ isDeleted: Bool) async throws {
        let crew = try await Crew()
        defer { crew.finish() }
        let report = crew.report()
        crew.harness.now = crew.start
        await crew.arrive([report])
        if isDeleted {
            let context = crew.fresh()
            ServiceLog.deleteRecord(try #require(try context.fetch(FetchDescriptor<ServiceRecord>()).first), in: context)
            try context.save()
            await crew.sync.publishNow()
        }
        var record = report.record
        record.fields["outcome"] = nil
        record.fields["revision"] = .whole(2)
        await fetch(crew, bringing: [fromHelper(record, at: crew.start)])
        crew.sync.dismiss(report: report.recordName)
        iCloudSaves(crew)
        crew.harness.uploadBegan = crew.start + 60
        crew.harness.now = crew.start + 7 * Self.day + 600
        try await cleanUp(crew, iCloudHas: [fromHelper(record, at: crew.start)])
        #expect(try deleted(crew) == (isDeleted ? [report.recordName] : []) && crew.jobs().count == (isDeleted ? 0 : 1))
    }

    /// Everything but one of the conditions: the report stays.
    @Test(arguments: Missing.allCases)
    func aReportGoesOnlyWithEveryCondition(_ missing: Missing) async throws {
        let (crew, report) = try await received()
        defer { crew.finish() }
        let name = report.recordName, context = crew.fresh(), folder = crew.harness.files.folder(for: "op")
        let job = try #require(try context.fetch(FetchDescriptor<ServiceRecord>()).first)
        defer { try? lock(folder, 0o700) }
        var iCloudHas = [fromHelper(report.record, at: crew.start)], bringing: [CKRecord] = [], failed = false
        var later = report
        later.revision = 2
        let theirs = try CrewReceipt(record: try #require(kept(name, crew)).receipt.record)

        switch missing {
        case .nothing: break
        case .aWeek: crew.harness.now = crew.start + 7 * Self.day - 1
        case .theReceiptInICloud, .itsVersion, .whenItWasSaved, .aReceiptThere, .theReceiptsDate:
            var state = crew.harness.saved()
            if missing == .theReceiptInICloud { state.receipts[name]?.isWaiting = true }
            if missing == .aReceiptThere { state.receipts[name]?.systemFields = nil }
            if missing == .theReceiptsDate {
                var undated = theirs
                undated.importedAt = .distantPast
                state.receipts[name]?.receipt = CrewStoredRecord(undated.record)
            }
            if missing == .whenItWasSaved { state.savedHere = [:] }
            if missing == .itsVersion {
                // The report's second version was received, and this job is of the first.
                var second = theirs
                second.revision = 2
                state.receipts[name]?.receipt = CrewStoredRecord(second.record)
                iCloudHas = [fromHelper(later.record, at: crew.start)]
            }
            try crew.harness.files.save(state, for: "op")
            await crew.relaunch()
        case .theOwnersHand:
            // Written over by a helper, put right, and written over again.
            crew.sync.handle(.fetched(records: [CrewReceiptTests.fromOwner(theirs, by: "_mike")], deletions: []))
            iCloudSaves(crew)
            bringing = [CrewReceiptTests.fromOwner(theirs, by: "_mike")]
        case .theOwnersHandInICloud: iCloudHas.append(CrewReceiptTests.fromOwner(theirs, by: "_mike"))
        case .aReceiptAsItIsHere:
            var other = theirs
            other.problem = "removed"
            iCloudHas.append(CrewReceiptTests.fromOwner(other))
        case .theJob:
            context.delete(job)
            try context.save()
        case .thisVersionOfTheJob:
            // Put back from an older backup.
            job.crewReportData = Data()
            try context.save()
        case .anUpload: crew.harness.uploadBegan = nil
        case .aLaterUpload: crew.harness.uploadBegan = crew.start
        case .itsImport:
            crew.harness.saveJob = { _ in throw CocoaError(.fileWriteOutOfSpace) }
            bringing = [fromHelper(later.record, at: crew.start)]
        case .itsReading:
            let newer = fromHelper(report.record, at: crew.start)
            newer["format"] = 2
            bringing = [newer]
        case .itsDeletesSave: ServiceLog.deleteRecord(job, in: context)
        case .aWholeFetch: failed = true
        case .anAnswerFromICloud: break
        case .itsReportInTheAnswer: iCloudHas = []
        case .theLatestVersion: iCloudHas = [fromHelper(later.record, at: crew.start)]
        case .aSavedState: try lock(folder, 0o500)
        case .aReadableState: break
        }
        if missing == .anAnswerFromICloud {
            await fetch(crew)
            #expect(crew.harness.engine?.asked.last == ["receipt-" + name, name])
        } else if missing != .aReadableState {
            try await cleanUp(crew, iCloudHas: iCloudHas, bringing: bringing, failed: failed)
        } else {
            // The file can't be read, nor set aside; what iCloud says is heard again.
            let file = crew.harness.files.stateFile(for: "op")
            let ours = try receipt(name, crew)
            try lock(file, 0o000)
            try lock(folder, 0o500)
            crew.harness.look = .zone(business: nil)
            await crew.relaunch()
            await fetch(crew, bringing: [ours])
            // Set aside now, and still all that says what was known.
            try lock(folder, 0o700)
            crew.harness.engine?.answer = CrewRecordsAgain(records: iCloudHas + [ours])
            for days in [8.0, 9, 10] {
                crew.harness.now = crew.start + days * Self.day
                await fetch(crew, bringing: [ours])
                crew.harness.uploadBegan = crew.harness.now.map { $0 + 60 }
            }
        }
        #expect(deleted(crew) == (missing == .nothing ? [name] : []))
        #expect(crew.sync.mayDelete(named: name) == (missing == .nothing))
    }

    /// Below trigger and couldn't service, by their checks and missed stops.
    @Test(arguments: [CrewStopReport.Outcome.belowTrigger, .cantService], [false, true])
    func aPassedStopsReportGoes(_ outcome: CrewStopReport.Outcome, _ hasLost: Bool) async throws {
        let (crew, report) = try await received { crew in
            crew.report {
                ($0.outcome, $0.cantServiceReason) = (outcome, "Gate locked")
                ($0.completedServiceIDs, $0.quantities, $0.serviceNames) = ([], [], [])
            }
        }
        defer { crew.finish() }
        if hasLost {
            let context = crew.fresh()
            for check in try context.fetch(FetchDescriptor<TriggerCheck>()) { context.delete(check) }
            for missed in try context.fetch(FetchDescriptor<MissedStop>()) { context.delete(missed) }
            try context.save()
        }
        try await cleanUp(crew, iCloudHas: [fromHelper(report.record, at: crew.start)])
        #expect(deleted(crew) == (hasLost ? [] : [report.recordName]))
    }

    /// The owner deleted the job: a week from then, and an upload from then.
    @Test func aRemovedJobsReportGoes() async throws {
        let (crew, report) = try await received()
        defer { crew.finish() }
        let context = crew.fresh(), name = report.recordName, there = [fromHelper(report.record, at: crew.start)]
        crew.harness.now = crew.start + 6 * Self.day
        ServiceLog.deleteRecord(try #require(try context.fetch(FetchDescriptor<ServiceRecord>()).first), in: context)
        try context.save()
        await crew.sync.publishNow()
        crew.harness.now = crew.start + 14 * Self.day
        crew.harness.uploadBegan = crew.start + 10 * Self.day
        // Not until iCloud knows it was deleted.
        try await cleanUp(crew, iCloudHas: there)
        #expect(deleted(crew).isEmpty)
        iCloudSaves(crew)
        crew.harness.now = crew.start + 12 * Self.day
        try await cleanUp(crew, iCloudHas: there)
        #expect(deleted(crew).isEmpty)
        crew.harness.now = crew.start + 13 * Self.day
        crew.harness.uploadBegan = crew.start + 5 * Self.day
        try await cleanUp(crew, iCloudHas: there)
        #expect(deleted(crew).isEmpty)
        crew.harness.uploadBegan = crew.start + 10 * Self.day
        try await cleanUp(crew, iCloudHas: there)
        #expect(deleted(crew) == [name])
    }

    /// Another of the business's devices took it in. Here the week counts from
    /// its receipt, and the upload from when the job was first seen.
    @Test func whatAnotherDeviceTookInWaitsForAnUploadFromHere() async throws {
        let (crew, report) = try await received()
        defer { crew.finish() }
        let there = [fromHelper(report.record, at: crew.start)], ours = try receipt(report.recordName, crew)
        try crew.harness.files.eraseAll()
        try crew.harness.knowZone()
        await crew.relaunch()
        try await cleanUp(crew, iCloudHas: there + [ours], bringing: [ours])
        try await cleanUp(crew, iCloudHas: there)
        #expect(deleted(crew).isEmpty && crew.harness.saved().savedHere[report.recordName] == crew.harness.now)
        crew.harness.uploadBegan = crew.start + 7 * Self.day + 60
        try await cleanUp(crew, iCloudHas: there)
        #expect(deleted(crew) == [report.recordName])
    }

    /// This phone's clock went back between an upload and the save after it.
    @Test func anUploadFromBeforeTheSaveNeverCounts() async throws {
        let crew = try await Crew()
        defer { crew.finish() }
        let report = crew.report()
        crew.harness.uploadBegan = crew.start + 3_600
        crew.harness.now = crew.start
        await crew.arrive([report])
        iCloudSaves(crew)
        crew.harness.now = crew.start + 7 * Self.day
        try await cleanUp(crew, iCloudHas: [fromHelper(report.record, at: crew.start)])
        #expect(deleted(crew).isEmpty)
    }

    /// The clock went back while an upload was running: it had begun without this
    /// job, however late its start reads.
    @Test func anUploadRunningAtTheSaveNeverCounts() async throws {
        let crew = try await Crew()
        defer { crew.finish() }
        let report = crew.report(), there = [fromHelper(report.record, at: crew.start)]
        crew.harness.uploadBegan = crew.start - 60
        crew.harness.runningUploadBegan = crew.start + 3_600
        crew.harness.now = crew.start
        await crew.arrive([report])
        iCloudSaves(crew)
        (crew.harness.uploadBegan, crew.harness.runningUploadBegan) = (crew.start + 3_600, nil)
        crew.harness.now = crew.start + 7 * Self.day
        try await cleanUp(crew, iCloudHas: there)
        #expect(deleted(crew).isEmpty)
        crew.harness.uploadBegan = crew.start + 3_601
        try await cleanUp(crew, iCloudHas: there)
        #expect(deleted(crew) == [report.recordName])
    }

    /// With no word of when it was saved, it is said to be seen, and no more.
    @Test func whatWasJustSeenDeletesNothing() async throws {
        let (crew, report) = try await received()
        defer { crew.finish() }
        var state = crew.harness.saved()
        func look() throws -> CrewCleanup.Found {
            try CrewCleanup(state: state, records: crew.fresh(), now: crew.start + 7 * Self.day, uploadBegan: crew.start + 60).look()
        }
        #expect(try look().deletes == [report.recordName: "receipt-" + report.recordName] && look().firstSeen.isEmpty)
        state.savedHere = [:]
        #expect(try look().deletes.isEmpty && look().firstSeen == [report.recordName])
    }

    // MARK: The queue

    /// It is written down, asked for once, and over once iCloud says so.
    @Test func aDeleteIsAskedForOnce() async throws {
        let (crew, report) = try await received()
        defer { crew.finish() }
        let name = report.recordName, there = [fromHelper(report.record, at: crew.start)]
        try await cleanUp(crew, iCloudHas: there)
        #expect(crew.harness.saved().crewDeletes == [name] && crew.harness.saved().pendingDeletes.isEmpty)
        for _ in 0..<3 { await crew.sync.publishNow() }
        #expect(deleted(crew) == [name])
        iCloudDeletes([name], crew)
        #expect(crew.harness.saved().crewDeletes.isEmpty && kept(name, crew)?.isReportGone == true)
        try await cleanUp(crew, iCloudHas: [])
        await crew.relaunch()
        try await cleanUp(crew, iCloudHas: [])
        #expect(deleted(crew) == [name] && kept(name, crew) != nil)
        #expect(try crew.jobs().count == 1)
    }

    /// PlowR stopped before iCloud answered. The engine still has the delete,
    /// and it waits for a fetch, as does any while a fetch is going on.
    @Test func aDeleteFromBeforeWaitsForAFetch() async throws {
        let (crew, report) = try await received()
        defer { crew.finish() }
        let name = report.recordName, there = [fromHelper(report.record, at: crew.start)]
        try await cleanUp(crew, iCloudHas: there)
        #expect(crew.sync.mayDelete(named: name))
        crew.sync.handle(.willFetch)
        #expect(!crew.sync.mayDelete(named: name))
        await crew.relaunch()
        #expect(!crew.sync.mayDelete(named: name) && crew.harness.saved().crewDeletes == [name])
        // The fetch alone isn't enough: iCloud couldn't be asked.
        await fetch(crew)
        #expect(!crew.sync.mayDelete(named: name) && crew.harness.engine?.asked.count == 1)
        try await cleanUp(crew, iCloudHas: there)
        #expect(crew.sync.mayDelete(named: name) && crew.harness.engine?.allDeletes == [name])
        // The routes' own go as they always have.
        #expect(crew.sync.mayDelete(named: "route-x") && crew.sync.mayDelete(named: "stop-x") && !crew.sync.mayDelete(named: "photo-x"))
    }

    /// What iCloud said is good for two minutes: the engine may send much later,
    /// and the helper may have changed the job by then.
    @Test func anOldAnswerDeletesNothing() async throws {
        let (crew, report) = try await received()
        defer { crew.finish() }
        let name = report.recordName, there = [fromHelper(report.record, at: crew.start)], week = crew.start + 7 * Self.day
        try await cleanUp(crew, iCloudHas: there)
        for (seconds, may) in [(0.0, true), (120, true), (121, false), (600, false)] {
            (crew.harness.now, crew.harness.elapsed) = (week + seconds, .seconds(seconds))
            #expect(crew.sync.mayDelete(named: name) == may, "\(seconds)")
        }
        // It took its time to answer: that counts too.
        crew.harness.engine?.onFetch = { (crew.harness.now, crew.harness.elapsed) = (week + 1_200, .seconds(1_200)) }
        try await cleanUp(crew, iCloudHas: there)
        #expect(!crew.sync.mayDelete(named: name) && crew.harness.engine?.asked.count == 2)
        crew.harness.engine?.onFetch = nil
        // A fetch, and it is asked again.
        try await cleanUp(crew, iCloudHas: there)
        #expect(crew.sync.mayDelete(named: name) && crew.harness.engine?.asked.count == 3)
        #expect(deleted(crew) == [name, name, name])
        // The helper changed it meanwhile.
        var later = report
        later.revision = 2
        (crew.harness.now, crew.harness.elapsed) = (week + 3_600, .seconds(3_600))
        try await cleanUp(crew, iCloudHas: [fromHelper(later.record, at: crew.start)])
        #expect(!crew.sync.mayDelete(named: name) && deleted(crew).count == 3)
    }

    /// The phone's clock, set back by as long as was waited or anything else, says
    /// nothing of how old iCloud's answer is.
    @Test func aClockSetBackMakesNoAnswerNew() async throws {
        let (crew, report) = try await received()
        defer { crew.finish() }
        let name = report.recordName, week = crew.start + 7 * Self.day
        try await cleanUp(crew, iCloudHas: [fromHelper(report.record, at: crew.start)])
        crew.harness.now = week - 60
        #expect(crew.sync.mayDelete(named: name))
        crew.harness.elapsed = .seconds(50 * 60)
        for seconds in [-60.0, 0, 60] {
            crew.harness.now = week + seconds
            #expect(!crew.sync.mayDelete(named: name), "\(seconds)")
        }
    }

    enum Off: CaseIterable { case sync, crewSharing }

    /// Turned off here, with no pass since to stop the engine: what was asked
    /// for doesn't leave, and nothing is asked for on iCloud's answer.
    @Test(arguments: Off.allCases, [false, true])
    func nothingGoesOnceItIsTurnedOff(_ what: Off, _ whileAsking: Bool) async throws {
        let (crew, report) = try await received()
        defer { crew.finish() }
        let there = [fromHelper(report.record, at: crew.start)]
        func turn(on: Bool) {
            switch what {
            case .sync: crew.harness.syncOff = !on
            case .crewSharing: crew.harness.defaults.set(on, forKey: CrewSync.switchKey)
            }
        }
        if whileAsking { crew.harness.engine?.onFetch = { turn(on: false) } }
        try await cleanUp(crew, iCloudHas: there)
        #expect(crew.harness.engine?.asked.count == 1 && deleted(crew).isEmpty == whileAsking)
        if !whileAsking {
            #expect(crew.sync.mayDelete(named: report.recordName))
            turn(on: false)
        }
        #expect(!crew.sync.mayDelete(named: report.recordName))
        turn(on: true)
        #expect(crew.sync.mayDelete(named: report.recordName) == !whileAsking)
    }

    enum End: CaseIterable { case deleteEverything, signedOut, switchedAccounts, zoneDeleted, stopSharing }

    /// The zone is gone, or another account's: no delete is owed there.
    @Test(arguments: End.allCases)
    func theQueueEndsWithTheZone(_ end: End) async throws {
        let (crew, report) = try await received()
        defer { crew.finish() }
        try await cleanUp(crew, iCloudHas: [fromHelper(report.record, at: crew.start)])
        try #require(crew.harness.saved().crewDeletes == [report.recordName])
        switch end {
        case .deleteEverything:
            try await crew.sync.deleteZone()
            try crew.sync.eraseLocalState()
        case .signedOut: crew.sync.handle(.signedOut)
        case .switchedAccounts: crew.sync.handle(.switchedAccounts)
        case .zoneDeleted: crew.sync.handle(.zoneDeleted(zoneName: CrewSync.zoneName))
        case .stopSharing: try await crew.sync.stopSharing()
        }
        #expect(!crew.sync.mayDelete(named: report.recordName) && crew.harness.saved().crewDeletes.isEmpty)
        // Nor once there is a zone again, and what is kept in memory is written down.
        crew.harness.look = .zone(business: nil)
        crew.sync.setSwitch(true)
        await crew.sync.startSharing()
        await fetch(crew)
        #expect(crew.sync.knowsZone && crew.harness.saved().zoneSaved)
        #expect(crew.harness.saved().crewDeletes.isEmpty && !crew.sync.mayDelete(named: report.recordName))
    }

    /// The engine's own check, as it is about to send.
    @Test func theEngineSendsOnlyTheDeletesThatMayGo() async throws {
        let (crew, report) = try await received()
        defer { crew.finish() }
        try await cleanUp(crew, iCloudHas: [fromHelper(report.record, at: crew.start)])
        func id(_ name: String) -> CKRecord.ID { CKRecord.ID(recordName: name, zoneID: CrewCloudRecordTests.zone) }
        let route = id("route-gone"), allowed = id(report.recordName), refused = id("photo-x"), business = id(CrewBusiness.recordName)
        let changes: [CKSyncEngine.PendingRecordZoneChange] = [
            .deleteRecord(route), .deleteRecord(allowed), .deleteRecord(refused), .saveRecord(business), .saveRecord(id("stop-gone"))
        ]
        let now = CloudCrewEngine.split(changes, by: crew.sync)
        #expect(now.sendable == [.deleteRecord(route), .deleteRecord(allowed), .saveRecord(business)])
        #expect(now.unwanted == [.deleteRecord(refused), .saveRecord(id("stop-gone"))])
        #expect(now.records.keys.map(\.recordName) == [CrewBusiness.recordName])
        // PlowR was opened again: the engine still has them all.
        await crew.relaunch()
        let relaunched = CloudCrewEngine.split(changes, by: crew.sync)
        #expect(relaunched.sendable == [.deleteRecord(route), .saveRecord(business)])
        #expect(relaunched.unwanted.contains(.deleteRecord(allowed)))
        let nobody = CloudCrewEngine.split(changes, by: nil)
        #expect(nobody.sendable.isEmpty && nobody.records.isEmpty && nobody.unwanted == changes)
    }

    /// The helper changed the job as its delete was on its way: the delete is
    /// withdrawn, and if it had gone, what came stays here to be taken in.
    @Test func aChangeOnTheWayWithdrawsTheDelete() async throws {
        let (crew, report) = try await received()
        defer { crew.finish() }
        let name = report.recordName
        try await cleanUp(crew, iCloudHas: [fromHelper(report.record, at: crew.start)])
        var later = report
        (later.revision, later.notes) = (2, "Went back")
        crew.harness.saveJob = { _ in throw CocoaError(.fileWriteOutOfSpace) }
        await fetch(crew, bringing: [fromHelper(later.record, at: crew.start)])
        #expect(!crew.sync.mayDelete(named: name) && crew.harness.saved().crewDeletes.isEmpty)
        iCloudDeletes([name], crew)
        #expect(crew.reportsHere == [name])
        crew.harness.saveJob = { try $0.save() }
        await fetch(crew)
        #expect(try crew.job().takenIn?.revision == 2 && kept(name, crew)?.revision == 2)
    }

    /// The owner deletes the job as its report's delete is on its way.
    @Test func theOwnersDeleteWithdrawsTheReports() async throws {
        let (crew, report) = try await received()
        defer { crew.finish() }
        try await cleanUp(crew, iCloudHas: [fromHelper(report.record, at: crew.start)])
        let context = crew.fresh()
        ServiceLog.deleteRecord(try #require(try context.fetch(FetchDescriptor<ServiceRecord>()).first), in: context)
        #expect(!crew.sync.mayDelete(named: report.recordName) && crew.harness.saved().crewDeletes.isEmpty)
    }

    /// Refused: not again in this launch, whatever is fetched. Nothing is said
    /// of it but what the owner can do something about.
    @Test(arguments: [CrewSendProblem.other(code: 10), .quotaExceeded, .serverRecordChanged])
    func aRefusedDeleteDoesntGoRound(_ problem: CrewSendProblem) async throws {
        let (crew, report) = try await received()
        defer { crew.finish() }
        let name = report.recordName, there = [fromHelper(report.record, at: crew.start)]
        try await cleanUp(crew, iCloudHas: there)
        crew.sync.handle(.sent(saved: [], failed: [], deleted: [], failedDeletes: [name: problem]))
        #expect(crew.sync.status == (problem == .quotaExceeded ? .problem(.iCloudFull) : .idle))
        for _ in 0..<3 { try await cleanUp(crew, iCloudHas: there) }
        #expect(deleted(crew) == [name] && !crew.sync.mayDelete(named: name))
        #expect(kept(name, crew)?.isReportGone != true && crew.harness.saved().pendingDeletes.isEmpty)
        await crew.relaunch()
        try await cleanUp(crew, iCloudHas: there)
        #expect(deleted(crew) == [name, name])
        // Not there: that is what was asked.
        crew.sync.handle(.sent(saved: [], failed: [], deleted: [], failedDeletes: [name: .unknownItem]))
        #expect(kept(name, crew)?.isReportGone == true)
    }

    /// The helper's phone sends it again: the same job, and it goes again only
    /// after another upload.
    @Test func aReportSentAgainMakesNothingNew() async throws {
        let (crew, report) = try await received()
        defer { crew.finish() }
        let name = report.recordName, there = [fromHelper(report.record, at: crew.start)]
        try await cleanUp(crew, iCloudHas: there)
        iCloudDeletes([name], crew)
        try await cleanUp(crew, iCloudHas: there, bringing: there)
        #expect(try crew.jobs().count == 1 && crew.reportsHere.isEmpty && deleted(crew) == [name])
        #expect(kept(name, crew)?.isReportGone == nil)
        crew.harness.uploadBegan = crew.start + 7 * Self.day + 60
        try await cleanUp(crew, iCloudHas: there)
        #expect(deleted(crew) == [name, name])
    }

    // MARK: Photos

    enum MissingOfPhoto: CaseIterable { case nothing, theReportsReceipt, theReportsImport, thePhoto, anUpload, aPicture }

    @Test(arguments: MissingOfPhoto.allCases)
    func aPhotoGoesOnlyWithEveryCondition(_ missing: MissingOfPhoto) async throws {
        let crew = try await Crew()
        defer { crew.finish() }
        let report = crew.report(), one = photo(of: report, crew), name = one.recordName
        crew.harness.now = crew.start
        await crew.arrive([report])
        iCloudSaves(crew)
        crew.harness.uploadBegan = crew.start + 60
        // It comes after its job's upload began.
        crew.harness.now = crew.start + 3_600
        try await arrive(one, crew, picture: missing == .aPicture ? Data("cut".utf8) : nil)
        crew.harness.now = crew.start + 7 * Self.day
        if missing != .anUpload { crew.harness.uploadBegan = crew.start + 7_200 }
        var iCloudHas = [fromHelper(report.record, at: crew.start)]
        if missing == .theReportsReceipt {
            iCloudHas.append(try receipt(report.recordName, crew, by: "_mike"))
        }
        var bringing: [CKRecord] = []
        if missing == .theReportsImport {
            var later = report
            later.revision = 2
            crew.harness.saveJob = { _ in throw CocoaError(.fileWriteOutOfSpace) }
            bringing = [fromHelper(later.record, at: crew.start)]
        }
        if missing == .thePhoto {
            let context = crew.fresh()
            for photo in try context.fetch(FetchDescriptor<StopPhoto>()) { context.delete(photo) }
            try context.save()
        }
        try await cleanUp(crew, iCloudHas: iCloudHas, bringing: bringing)
        let expected = switch missing {
        case .nothing: [name, report.recordName]
        case .theReportsReceipt, .theReportsImport: [String]()
        case .thePhoto, .anUpload, .aPicture: [report.recordName]
        }
        #expect(deleted(crew) == expected.sorted())
        // A photo isn't asked for: that would download it.
        #expect(crew.harness.engine?.asked.last?.contains(name) != true || missing == .aPicture)
        guard missing == .nothing else { return }
        iCloudDeletes(expected, crew)
        #expect(crew.harness.saved().photosTaken.isEmpty && crew.harness.saved().crewDeletes.isEmpty)
        #expect(try crew.fresh().fetchCount(FetchDescriptor<StopPhoto>()) == 1)
        // Sent again, it is known by its ID.
        try await arrive(one, crew)
        #expect(try crew.fresh().fetchCount(FetchDescriptor<StopPhoto>()) == 1)
    }

    /// It comes once its report has gone from iCloud.
    @Test func aLatePhotoGoesToo() async throws {
        let (crew, report) = try await received()
        defer { crew.finish() }
        try await cleanUp(crew, iCloudHas: [fromHelper(report.record, at: crew.start)])
        iCloudDeletes([report.recordName], crew)
        let one = photo(of: report, crew)
        try await arrive(one, crew)
        try await cleanUp(crew, iCloudHas: [])
        #expect(try crew.fresh().fetchCount(FetchDescriptor<StopPhoto>()) == 1 && deleted(crew) == [report.recordName])
        crew.harness.uploadBegan = crew.start + 7 * Self.day + 60
        try await cleanUp(crew, iCloudHas: [])
        #expect(deleted(crew) == [one.recordName, report.recordName].sorted())
    }

    /// The owner deleted the photo: by its own receipt, a week from then.
    @Test func aDeletedPhotoGoesByItsOwnReceipt() async throws {
        let crew = try await Crew()
        defer { crew.finish() }
        let report = crew.report(), one = photo(of: report, crew), name = one.recordName
        crew.harness.now = crew.start
        await crew.arrive([report])
        try await arrive(one, crew)
        crew.harness.now = crew.start + Self.day
        let context = crew.fresh(), photos = try context.fetch(FetchDescriptor<StopPhoto>())
        CrewRemovals.note(photos, in: context)
        for photo in photos { context.delete(photo) }
        try context.save()
        await crew.sync.publishNow()
        iCloudSaves(crew)
        let there = [fromHelper(report.record, at: crew.start)]
        crew.harness.uploadBegan = crew.start + 2 * Self.day
        crew.harness.now = crew.start + 7 * Self.day
        try await cleanUp(crew, iCloudHas: there)
        #expect(deleted(crew) == [report.recordName])
        crew.harness.now = crew.start + 8 * Self.day
        try await cleanUp(crew, iCloudHas: there)
        #expect(deleted(crew).contains(name))
        iCloudDeletes([name, report.recordName], crew)
        #expect(kept(name, crew)?.isRemoved == true && kept(name, crew)?.isReportGone == true)
        // The receipt goes in its own time.
        crew.harness.now = crew.start + 91 * Self.day
        try await cleanUp(crew, iCloudHas: [])
        #expect(Set(deleted(crew).filter { $0.hasPrefix("receipt-") }) == ["receipt-" + name, "receipt-" + report.recordName])
    }

    // MARK: Runs

    enum RunCase: CaseIterable {
        case endedAWeekAgo, endedLater, savedLater, hasAReport, reportWaits, open, openAMonth, openAMonthReportWaits, unread, changedInICloud
    }

    @Test(arguments: RunCase.allCases)
    func aRunGoesOnceItIsOver(_ what: RunCase) async throws {
        let crew = try await Crew()
        defer { crew.finish() }
        let days: Double = switch what {
        case .endedLater, .open: 6.9
        case .openAMonth, .openAMonthReportWaits: 30
        default: 7
        }
        var run = crew.theRun
        if ![.open, .openAMonth, .openAMonthReportWaits].contains(what) { run.endedAt = crew.start }
        crew.harness.now = crew.start
        let ck = fromHelper(run.record, at: what == .savedLater ? crew.start + 60 : crew.start)
        await fetch(crew, bringing: [ck])
        if [.hasAReport, .reportWaits, .openAMonthReportWaits].contains(what) {
            if what != .hasAReport { crew.harness.saveJob = { _ in throw CocoaError(.fileWriteOutOfSpace) } }
            await crew.arrive([crew.report()], run: false)
            iCloudSaves(crew)
        }
        var bringing: [CKRecord] = [], there = ck
        if what == .unread {
            let newer = fromHelper(run.record, at: crew.start)
            newer["format"] = 2
            bringing = [newer]
        }
        if what == .changedInICloud {
            run.completedCount = 9
            there = fromHelper(run.record, at: crew.start)
        }
        crew.harness.now = crew.start + days * Self.day
        try await cleanUp(crew, iCloudHas: [there], bringing: bringing)
        let goes = what == .endedAWeekAgo || what == .openAMonth
        #expect(deleted(crew) == (goes ? [run.recordName] : []))
        guard goes else { return }
        iCloudDeletes([run.recordName], crew)
        #expect(crew.sync.received.isEmpty && crew.harness.saved().crewDeletes.isEmpty)
    }

    /// A stop done after midnight, on a run that is no longer in iCloud: it counts
    /// for the run's day, and has the route's name from then.
    @Test(arguments: [false, true])
    func aLateReportStillHasItsRunsDay(_ isCleanedUpElsewhere: Bool) async throws {
        let crew = try await Crew()
        defer { crew.finish() }
        let midnight = Calendar.current.startOfDay(for: crew.start)
        let visit = try crew.visit(at: midnight - 7_200)
        var run = crew.theRun
        (run.startedAt, run.endedAt, run.routeName) = (midnight - 3_600, crew.start, "Night route")
        crew.harness.now = crew.start
        let ck = fromHelper(run.record, at: crew.start)
        await fetch(crew, bringing: [ck])
        crew.harness.now = crew.start + 7 * Self.day
        if isCleanedUpElsewhere {
            crew.sync.handle(.fetched(records: [], deletions: [
                CrewDeletedRecord(zoneName: CrewSync.zoneName, name: run.recordName, type: "CrewRun")
            ]))
        } else {
            try await cleanUp(crew, iCloudHas: [ck])
            iCloudDeletes([run.recordName], crew)
        }
        try #require(crew.sync.received.isEmpty)
        await crew.relaunch()
        await crew.arrive([crew.report { ($0.startedAt, $0.finishedAt) = (midnight + 3_600, midnight + 4_200) }], run: false)
        let job = try crew.job()
        #expect(job.visitID == visit.id.uuidString && job.routeName == "Night route")
        #expect(try crew.visits().map(\.status) == [.completed])
    }

    // MARK: Receipts

    private func deletion(_ name: String) -> CrewDeletedRecord {
        CrewDeletedRecord(zoneName: CrewSync.zoneName, name: name, type: name.hasPrefix("receipt-") ? "CrewReceipt" : "CrewStopReport")
    }

    /// The owner deleted the job, and its report has gone. As the old receipt goes
    /// too, a fetch brings the report again, or a photo of it: the receipt stays,
    /// and goes back to iCloud, or the job would be made again.
    @Test(arguments: ["report", "newerReport", "photo"])
    func aReceiptStillNeededGoesBack(_ comes: String) async throws {
        let (crew, report) = try await received()
        defer { crew.finish() }
        let context = crew.fresh(), name = report.recordName, there = fromHelper(report.record, at: crew.start)
        ServiceLog.deleteRecord(try #require(try context.fetch(FetchDescriptor<ServiceRecord>()).first), in: context)
        try context.save()
        await crew.sync.publishNow()
        iCloudSaves(crew)
        crew.harness.uploadBegan = crew.start + 8 * Self.day
        crew.harness.now = crew.start + 14 * Self.day
        try await cleanUp(crew, iCloudHas: [there])
        iCloudDeletes([name], crew)
        crew.harness.now = crew.start + 97 * Self.day
        try await cleanUp(crew, iCloudHas: [])
        try #require(deleted(crew) == ["receipt-" + name, name])

        let file = crew.harness.files.root.appending(path: "incoming.jpg")
        try TestPicture.data(width: 40, height: 20).write(to: file)
        let newer = fromHelper(report.record, at: crew.start)
        newer["format"] = 2
        let brought = switch comes {
        case "report": there
        case "newerReport": newer
        default: CrewCloudRecord.ckRecord(from: photo(of: report, crew).record, zoneID: CrewCloudRecordTests.zone, imageFile: file)
        }
        crew.sync.handle(.willFetch)
        crew.sync.handle(.fetched(records: [brought], deletions: []))
        iCloudDeletes(["receipt-" + name], crew)
        #expect(kept(name, crew)?.isRemoved == true && kept(name, crew)?.isWaiting == true && kept(name, crew)?.systemFields == nil)
        crew.sync.handle(.zoneFetchEnded(zoneName: CrewSync.zoneName, failed: false))
        crew.sync.handle(.didFetch)
        await crew.sync.publishNow()
        #expect(try crew.jobs().isEmpty && kept(name, crew)?.isRemoved == true)
        #expect(crew.sync.record(named: "receipt-" + name) != nil)
    }

    /// Another device cleaned both up. Here the report still waits for the job that
    /// device made: it isn't made here without the owner's word.
    @Test func aReceiptDeletedElsewhereStaysForAReportThatWaits() async throws {
        let crew = try await Crew()
        defer { crew.finish() }
        let report = crew.report(), name = report.recordName
        crew.harness.now = crew.start
        crew.sync.handle(.fetched(records: [CrewReceiptTests.fromOwner(CrewReceipt(reportID: name, importedAt: crew.start, serviceRecordID: "x",
                                                                                    revision: 1))], deletions: []))
        await crew.arrive([report])
        try #require(crew.holds == [.receivedElsewhere])
        crew.harness.now = crew.start + 91 * Self.day
        crew.sync.handle(.fetched(records: [], deletions: [deletion(name)]))
        crew.sync.handle(.fetched(records: [], deletions: [deletion("receipt-" + name)]))
        await fetch(crew)
        #expect(try crew.jobs().isEmpty && crew.holds == [.receivedElsewhere])
        #expect(kept(name, crew)?.isWaiting == true)
    }

    /// Its receipt is forgotten with the report, in whichever order iCloud says
    /// so, and never while the report may still be there.
    @Test(arguments: [false, true])
    func anOldReceiptDeletedElsewhereIsForgottenWithItsReport(_ isReportGone: Bool) async throws {
        let (crew, report) = try await received()
        defer { crew.finish() }
        let name = report.recordName
        crew.harness.now = crew.start + 91 * Self.day
        crew.sync.handle(.fetched(records: [], deletions: [deletion("receipt-" + name)] + (isReportGone ? [deletion(name)] : [])))
        #expect((kept(name, crew) == nil) == isReportGone)
        #expect(kept(name, crew)?.isWaiting == (isReportGone ? nil : true))
    }

    /// Ninety days, and only once its report is gone and nothing waits for it.
    @Test(arguments: ["old", "young", "reportThere", "photoWaits", "photoThere", "rewritten"])
    func aReceiptGoesLast(_ what: String) async throws {
        let (crew, report) = try await received()
        defer { crew.finish() }
        let name = report.recordName, there = [fromHelper(report.record, at: crew.start)]
        if what == "photoThere" {
            try await arrive(photo(of: report, crew), crew)
        }
        if what != "reportThere" {
            try await cleanUp(crew, iCloudHas: there)
            iCloudDeletes([name], crew)
        } else {
            crew.harness.uploadBegan = nil
        }
        if what == "photoWaits" {
            crew.harness.saveJob = { _ in throw CocoaError(.fileWriteOutOfSpace) }
            try await arrive(photo(of: report, crew), crew)
        }
        let before = deleted(crew)
        crew.harness.now = crew.start + 90 * Self.day - (what == "young" ? 1 : 0)
        try await cleanUp(crew, iCloudHas: there + (what == "rewritten" ? [try receipt(name, crew, by: "_mike")] : []))
        let goes = what == "old"
        #expect(deleted(crew) == (before + (goes ? ["receipt-" + name] : [])).sorted())
        #expect(kept(name, crew) != nil)
        guard goes else { return }
        #expect(crew.sync.mayDelete(named: "receipt-" + name))
        iCloudDeletes(["receipt-" + name], crew)
        let state = crew.harness.saved()
        #expect(state.receipts.isEmpty && state.savedHere.isEmpty && state.crewDeletes.isEmpty)
        #expect(try crew.jobs().count == 1)
    }

    /// The owner deletes the job as its old receipt is going: it has more to
    /// say, and goes back.
    @Test func aReceiptWithMoreToSayGoesBack() async throws {
        let (crew, report) = try await received()
        defer { crew.finish() }
        let name = report.recordName
        try await cleanUp(crew, iCloudHas: [fromHelper(report.record, at: crew.start)])
        iCloudDeletes([name], crew)
        crew.harness.now = crew.start + 90 * Self.day
        try await cleanUp(crew, iCloudHas: [])
        try #require(crew.sync.mayDelete(named: "receipt-" + name))
        let context = crew.fresh()
        ServiceLog.deleteRecord(try #require(try context.fetch(FetchDescriptor<ServiceRecord>()).first), in: context)
        try context.save()
        await crew.sync.publishNow()
        #expect(!crew.sync.mayDelete(named: "receipt-" + name))
        iCloudDeletes(["receipt-" + name], crew)
        #expect(kept(name, crew)?.isRemoved == true && kept(name, crew)?.isWaiting == true)
        #expect(crew.sync.record(named: "receipt-" + name) != nil)
    }

    /// Another device took a report in and cleaned up, and its job never came
    /// here. The report waiting here can still be added by hand.
    @Test func aWaitingReportIsListedOnceItsOwnIsGone() async throws {
        let crew = try await Crew()
        defer { crew.finish() }
        let report = crew.report(), name = report.recordName
        crew.harness.now = crew.start
        crew.sync.handle(.fetched(records: [CrewReceiptTests.fromOwner(CrewReceipt(reportID: name, importedAt: crew.start, serviceRecordID: "x",
                                                                                    revision: 1))], deletions: []))
        await crew.arrive([report])
        crew.harness.uploadBegan = crew.start + 60
        crew.harness.now = crew.start + 7 * Self.day
        try await cleanUp(crew, iCloudHas: [fromHelper(report.record, at: crew.start)])
        #expect(try crew.jobs().isEmpty && deleted(crew).isEmpty && crew.holds == [.receivedElsewhere])
        crew.sync.handle(.fetched(records: [], deletions: [CrewDeletedRecord(zoneName: CrewSync.zoneName, name: name, type: "CrewStopReport")]))
        crew.sync.ownImportSucceeded()
        #expect(crew.sync.missingReports == [name])
        #expect(await crew.sync.addToLog(report: name))
        #expect(try crew.jobs().count == 1 && crew.sync.missingReports.isEmpty)
    }

    // MARK: Nothing to do with crew

    /// With nothing from a crew, a fetch starts no pass and asks nothing.
    @Test func aBusinessWithNoCrewWorkIsAskedNothing() async throws {
        let crew = try await Crew()
        defer { crew.finish() }
        let passes = crew.harness.passes, pass = crew.sync.scheduledPass
        crew.sync.handle(.willFetch)
        crew.sync.handle(.zoneFetchEnded(zoneName: CrewSync.zoneName, failed: false))
        crew.sync.handle(.didFetch)
        #expect(crew.sync.scheduledPass == pass && crew.harness.passes == passes)
        await crew.sync.publishNow()
        #expect(crew.sync.cleaningUp == nil && crew.harness.engine?.asked.isEmpty == true && deleted(crew).isEmpty)
    }

    @Test func aDebugLaunchCanShortenTheWeek() {
        func kept(_ arguments: String...) -> TimeInterval { CrewFeature.keepsWork(arguments: ["PlowR"] + arguments) }
        #expect(kept("-PlowRCrewCleanupMinutes", "5") == 300)
        #expect(kept() == 7 * Self.day && CrewCleanup.keepsWork == 7 * Self.day)
        for value in ["0", "-5", "", "five", "1.5", "999999999"] {
            #expect(kept("-PlowRCrewCleanupMinutes", value) == 7 * Self.day, "\(value)")
        }
        #expect(kept("-PlowRCrewCleanupMinutes") == 7 * Self.day)
    }

    @Test func aStateFromBeforeCleanupLoads() throws {
        let state = try JSONDecoder().decode(CrewSyncState.self, from: Data(#"{"zoneSaved": true, "photosTaken": ["photo-1"]}"#.utf8))
        #expect(state.zoneSaved && state.photosTaken == ["photo-1"] && state.savedHere.isEmpty && state.crewDeletes.isEmpty
            && state.runsGone.isEmpty)
    }

    /// The state's file can be read only once iCloud has deleted the zone:
    /// sharing was stopped here, not somewhere else.
    @Test func stopSharingReadsTheStateAgainAtTheEnd() async throws {
        let crew = try await Crew()
        defer { crew.finish() }
        let file = crew.harness.files.stateFile(for: "op"), folder = crew.harness.files.folder(for: "op")
        await crew.arrive([crew.report()])
        // Nor can it be set aside, so it is still the state once it can be read.
        try lock(file, 0o000)
        try lock(folder, 0o500)
        defer { try? lock(folder, 0o700) }
        crew.sync = crew.harness.makeSync()
        crew.harness.look = .zone(business: nil)
        crew.harness.onZoneDelete = {
            for (url, permissions) in [(folder, 0o700), (file, 0o600)] {
                try? FileManager.default.setAttributes([.posixPermissions: permissions], ofItemAtPath: url.path)
            }
        }
        #expect(try await crew.sync.stopSharing() == .stopped)
        #expect(crew.sync.status == .notSetUp && !crew.sync.knowsZone && !crew.harness.saved().zoneSaved)
        await crew.sync.publishNow()
        #expect(crew.sync.status == .notSetUp)
        #expect(crew.harness.saved().stoppedAfterZoneDelete == false)
    }
}
