import CloudKit
import Foundation
import SwiftData
import Testing
@testable import PlowR

/// Stop Sharing takes in what the crew sent before the zone goes, and asks when
/// something can't be. Through `CrewModel`, `CrewSync`, and a fake engine:
/// nothing reaches iCloud.
@MainActor
struct CrewStopSharingTests {
    private typealias Crew = CrewImporterTests.Crew

    private func model(_ crew: Crew) -> CrewModel {
        let sync = crew.sync
        return CrewModel(sync: sync, makeStore: { FakeCrewShareStore() }, waitTries: 1, pause: {})
    }

    private func engine(_ crew: Crew) throws -> FakeCrewEngine { try #require(crew.harness.engine) }

    private func records(_ records: [CrewRecord], _ crew: Crew) -> [CKRecord] {
        records.map { CrewCloudRecordTests.Saved.make($0, by: "_mike", changedBy: "_mike", at: crew.start + 700) }
    }

    /// `records`, as the fetch that Stop Sharing asks for brings them.
    private func bring(_ records: [CKRecord], _ crew: Crew) throws {
        let engine = try engine(crew)
        engine.onFetchNow = { [weak crew] in
            crew?.sync.handle(.fetched(records: records, deletions: []))
        }
    }

    /// From a format this PlowR can't read.
    private func newer(_ record: CrewRecord) -> CrewRecord {
        var newer = record
        newer.fields[CrewFormat.field] = .whole(99)
        return newer
    }

    private func photo(of report: String, _ crew: Crew) -> CrewPhoto {
        CrewPhoto(photoID: UUID().uuidString, reportID: report, isBefore: false, takenAt: crew.start)
    }

    /// `photo` as iCloud has it, with its picture.
    private func record(of photo: CrewPhoto, _ crew: Crew, picture data: Data? = nil) throws -> CKRecord {
        let record = records([photo.record], crew)[0]
        let file = crew.harness.files.root.appending(path: "incoming-\(UUID().uuidString).jpg")
        try (data ?? TestPicture.data(width: 40, height: 20, properties: [:])).write(to: file)
        record[CrewSchema.imageField] = CKAsset(fileURL: file)
        return record
    }

    private func confirmStop(_ model: CrewModel) async { await model.confirm(model.askToStopSharing()) }

    /// The first question alone fetches nothing, and stops nothing.
    @Test func askingFetchesAndStopsNothing() async throws {
        let crew = try await Crew()
        defer { crew.finish() }
        let model = model(crew), engine = try engine(crew)
        _ = model.askToStopSharing()
        for _ in 0..<20 { await Task.yield() }
        #expect(engine.fetchesNow == 0 && engine.deleteZoneCalls == 0 && engine.stops == 0 && crew.sync.knowsZone)
    }

    @Test func withNothingAtRiskNothingMoreIsAsked() async throws {
        let crew = try await Crew()
        defer { crew.finish() }
        let model = model(crew), engine = try engine(crew)
        // Done with nothing entered, at a stop with no client: nothing to lose.
        try bring(records([crew.theRun.record, crew.report {
            ($0.clientID, $0.completedServiceIDs, $0.quantities, $0.serviceNames) = ("", [], [], [])
        }.record], crew), crew)
        await confirmStop(model)
        #expect(crew.sync.heldReports.map(\.hold) == [.nothingEntered])
        #expect(model.question == nil && model.problem == nil && model.progress == nil && !model.isWorking)
        #expect(engine.fetchesNow == 1 && engine.deleteZoneCalls == 1 && crew.sync.status == .notSetUp && !model.knowsZone)
    }

    /// What iCloud had and this phone hadn't is in the Service Log before the zone goes.
    @Test func workThatComesWithTheFetchIsSavedFirst() async throws {
        let crew = try await Crew()
        defer { crew.finish() }
        let model = model(crew), engine = try engine(crew)
        let work = records([crew.theRun.record, crew.report().record], crew)
        var said: String?
        engine.onFetchNow = { [weak crew, weak model] in
            said = model?.progress
            crew?.sync.handle(.fetched(records: work, deletions: []))
        }
        var jobsBefore: Int?
        engine.onZoneDelete = { [weak crew] in jobsBefore = try? crew?.jobs().count }
        await confirmStop(model)
        #expect(jobsBefore == 1 && engine.deleteZoneCalls == 1 && model.question == nil)
        #expect(said == "Saving your crew's work…" && model.progress == nil)
        #expect(try crew.job().performedByName == "Mike")
    }

    enum Failure: CaseIterable { case refused, zoneFailed, cutShort, silent, signedOut }

    /// iCloud couldn't be asked, or not all of it came: nothing is stopped, and it says so.
    @Test(arguments: Failure.allCases)
    func aFetchThatFailsStopsNothing(_ failure: Failure) async throws {
        let crew = try await Crew()
        defer { crew.finish() }
        let model = model(crew), engine = try engine(crew)
        let work = records([crew.report().record], crew)
        switch failure {
        case .refused: engine.fetchNowError = CKError(.networkUnavailable)
        case .zoneFailed:
            engine.onFetchNow = { [weak crew] in crew?.sync.handle(.zoneFetchEnded(zoneName: CrewSync.zoneName, failed: true)) }
        case .cutShort:
            engine.fetchNowError = CKError(.networkFailure)
            try bring(work, crew)
        case .silent:
            crew.harness.quiet = {}
            engine.onFetchNow = { try? await Task.sleep(for: .milliseconds(300)) }
        case .signedOut:
            // Opened again since, and iCloud says there is no account.
            crew.harness.prepareEngine = { $0.account = .unavailable }
            crew.sync = crew.harness.makeSync()
            let model = self.model(crew)
            await confirmStop(model)
            #expect(crew.harness.engines.count == 2 && crew.harness.engines.allSatisfy { $0.deleteZoneCalls == 0 } && crew.sync.knowsZone)
            return #expect(model.problem == CrewCopy.couldNotStop && model.question == nil)
        }
        await confirmStop(model)
        #expect(model.problem == CrewCopy.couldNotStop && model.question == nil && model.progress == nil)
        #expect(engine.deleteZoneCalls == 0 && engine.stops == 0 && crew.sync.knowsZone && crew.harness.saved().zoneSaved)
        #expect(model.knowsZone && crew.sync.status == .idle)
        if failure == .silent { try await Task.sleep(for: .milliseconds(400)) }
    }

    /// iCloud goes on handing things over: slow isn't silent.
    @Test func aSlowFetchIsWaitedFor() async throws {
        let crew = try await Crew()
        defer { crew.finish() }
        let model = model(crew), engine = try engine(crew)
        crew.harness.quiet = { try? await Task.sleep(for: .milliseconds(250)) }
        engine.onFetchNow = { [weak crew] in
            for index in 0..<12 {
                try? await Task.sleep(for: .milliseconds(50))
                crew?.sync.handle(.stateUpdate(Data([UInt8(index)])))
            }
        }
        await confirmStop(model)
        #expect(model.problem == nil && engine.deleteZoneCalls == 1)
    }

    /// iCloud has something new each time, and is still handing it over at the end:
    /// that isn't all of it.
    @Test func workStillComingStopsNothing() async throws {
        let crew = try await Crew()
        defer { crew.finish() }
        let model = model(crew), engine = try engine(crew)
        engine.onFetchNow = { [weak crew, weak engine] in
            guard let crew, let engine else { return }
            let report = crew.report(after: Double(engine.fetchesNow) * 20)
            crew.sync.handle(.fetched(records: records([crew.theRun.record, report.record], crew), deletions: []))
        }
        // Another fetch begins as each is saved.
        crew.harness.saveJob = { [weak crew] in
            try $0.save()
            crew?.sync.handle(.willFetch)
            // And its first of them is here before the fetch is over.
            crew?.sync.handle(.fetched(records: [], deletions: []))
        }
        await confirmStop(model)
        #expect(engine.fetchesNow == 3 && engine.deleteZoneCalls == 0 && crew.sync.knowsZone)
        #expect(model.problem == CrewCopy.stillArriving && model.question == nil)
    }

    /// Two that can't be read, one that can't be made a job, one that won't save, a
    /// photo with no report: each is counted, once, and nothing is stopped by asking.
    @Test func whatCantBeSavedIsCountedAndAskedAbout() async throws {
        let crew = try await Crew()
        defer { crew.finish() }
        let model = model(crew), engine = try engine(crew)
        let unusable = crew.report { $0.finishedAt = nil }, unsaved = crew.report(after: 20)
        let unread = [newer(crew.report(after: 40).record), newer(photo(of: "report-x", crew).record)]
        let noPicture = photo(of: "report-y", crew)
        crew.harness.saveJob = { _ in throw CocoaError(.fileWriteOutOfSpace) }
        try bring(records([crew.theRun.record, unusable.record, unsaved.record, noPicture.record] + unread, crew), crew)
        let names = Set([unusable.recordName, unsaved.recordName, noPicture.recordName] + unread.map(\.name))
        await confirmStop(model)
        let question = try #require(model.question)
        #expect(question == .stopSharingAnyway(losing: names))
        #expect(question.title == "5 items can't be saved to your records")
        #expect(question.message == "Stopping now deletes them from iCloud.")
        #expect(question.button == "Stop Anyway" && question.keepButton == "Keep Sharing")
        #expect(model.problem == nil && !model.isWorking && model.progress == nil)

        // Keep Sharing is no call at all: the question is put away, and all is as it was.
        model.question = nil
        for _ in 0..<20 { await Task.yield() }
        #expect(engine.deleteZoneCalls == 0 && engine.stops == 0 && crew.sync.knowsZone && crew.harness.saved().zoneSaved)
        #expect(Set(crew.sync.unread.map(\.name) + crew.reportsHere) == names && crew.sync.status == .idle)
    }

    @Test func stopAnywayStops() async throws {
        let crew = try await Crew()
        defer { crew.finish() }
        let model = model(crew), engine = try engine(crew)
        try bring(records([newer(crew.report().record)], crew), crew)
        await confirmStop(model)
        let question = try #require(model.question)
        #expect(question.title == "1 item can't be saved to your records" && question.message == "Stopping now deletes it from iCloud.")
        #expect(engine.deleteZoneCalls == 0)
        await model.confirm(question)
        #expect(engine.deleteZoneCalls == 1 && model.question == nil && model.problem == nil && crew.sync.status == .notSetUp)
    }

    /// More came while the owner was deciding: what can be saved is, and what can't
    /// wasn't in the answer, so it is asked about.
    @Test func stopAnywayCoversOnlyWhatItNamed() async throws {
        let crew = try await Crew()
        defer { crew.finish() }
        let model = model(crew), engine = try engine(crew)
        let first = newer(crew.report().record), second = newer(crew.report(after: 20).record)
        try bring(records([first], crew), crew)
        await confirmStop(model)
        let question = try #require(model.question)
        try bring(records([crew.theRun.record, crew.report(after: 40).record, second], crew), crew)
        await model.confirm(question)
        #expect(engine.deleteZoneCalls == 0 && crew.sync.knowsZone)
        #expect(model.question == .stopSharingAnyway(losing: [first.name, second.name]))
        #expect(try crew.jobs().count == 1)
    }

    /// The count is of what isn't here: not a photo another device could read.
    @Test func aPhotoInTheRecordsIsNotCounted() async throws {
        let crew = try await Crew()
        defer { crew.finish() }
        let model = model(crew), engine = try engine(crew)
        let id = UUID()
        let here = StopPhoto(operatorID: "op", clientID: crew.pat.id.uuidString, routeID: "", isBefore: false, imageData: Data([1]))
        here.id = id
        crew.harness.context.insert(here)
        try crew.harness.context.save()
        let photo = CrewPhoto(photoID: id.uuidString, reportID: "report-x", isBefore: false, takenAt: crew.start)
        try bring(records([photo.record], crew), crew)
        await confirmStop(model)
        #expect(crew.sync.status == .notSetUp && model.question == nil && engine.deleteZoneCalls == 1)
    }

    /// A photo whose picture came damaged is fetched again before it is given up.
    @Test func aPictureIsFetchedAgainFirst() async throws {
        let crew = try await Crew()
        defer { crew.finish() }
        let model = model(crew), engine = try engine(crew)
        let report = crew.report(), photo = photo(of: report.recordName, crew)
        engine.answer = CrewRecordsAgain(records: [try record(of: photo, crew)])
        try bring(records([crew.theRun.record, report.record], crew) + [try record(of: photo, crew, picture: Data("no picture".utf8))], crew)
        await confirmStop(model)
        #expect(engine.asked == [[photo.recordName]] && model.question == nil && engine.deleteZoneCalls == 1)
        #expect(try crew.fresh().fetch(FetchDescriptor<StopPhoto>()).map(\.id.uuidString) == [photo.photoID])
    }

    enum Gone: CaseIterable { case deleted, notFound, otherBusiness, switchedAccounts }

    /// The zone went while it was asked about, or another's is there: there is
    /// nothing of this business's to delete, and no failure to tell of, though the
    /// fetch was cancelled. What was here is still made a job. Only a change of
    /// Apple Account is told: Stop Sharing can be tapped again for the one here now.
    @Test(arguments: Gone.allCases)
    func aZoneGoneMeanwhileIsNotDeleted(_ gone: Gone) async throws {
        let crew = try await Crew()
        defer { crew.finish() }
        let model = model(crew), engine = try engine(crew)
        let work = records([crew.theRun.record, crew.report().record], crew)
        let theirs = CKRecord(recordType: CrewRecordType.business.rawValue,
                              recordID: CKRecord.ID(recordName: CrewBusiness.recordName,
                                                    zoneID: CKRecordZone.ID(zoneName: CrewSync.zoneName, ownerName: CKCurrentUserDefaultName)))
        theirs["businessID"] = "another"
        engine.onFetchNow = { [weak crew] in
            crew?.sync.handle(.fetched(records: work, deletions: []))
            switch gone {
            case .deleted: crew?.sync.handle(.zoneDeleted(zoneName: CrewSync.zoneName))
            case .notFound: break
            case .otherBusiness: crew?.sync.handle(.fetched(records: [theirs], deletions: []))
            case .switchedAccounts: crew?.sync.handle(.switchedAccounts)
            }
        }
        if gone == .notFound { engine.fetchNowError = CKError(.zoneNotFound) }
        await confirmStop(model)
        #expect(crew.harness.engines.allSatisfy { $0.deleteZoneCalls == 0 } && engine.stops == 1)
        #expect(model.question == nil && !model.knowsZone)
        #expect(model.problem == (gone == .switchedAccounts ? CrewCopy.accountChanged : nil))
        if gone == .deleted || gone == .notFound {
            #expect(crew.sync.status == .problem(.zoneDeleted))
            #expect(try crew.jobs().count == 1 && crew.reportsHere.isEmpty)
        }
    }

    @Test func aZoneGoneIsToldFromOtherFailures() {
        let zone = CKRecordZone.ID(zoneName: CrewSync.zoneName, ownerName: CKCurrentUserDefaultName)
        func partial(_ id: CKRecordZone.ID) -> CKError {
            CKError(.partialFailure, userInfo: [CKPartialErrorsByItemIDKey: [id: CKError(.userDeletedZone)]])
        }
        let gone = [CKError(.zoneNotFound), CKError(.userDeletedZone), partial(zone)]
        #expect(gone.allSatisfy { CloudCrewEngine.saysZoneIsGone($0) })
        let not = [CKError(.networkFailure), CKError(.unknownItem), partial(CKRecordZone.ID(zoneName: "another"))]
        #expect(!not.contains { CloudCrewEngine.saysZoneIsGone($0) })
    }

    enum Replacement: CaseIterable { case fetches, fails, replacedToo }

    /// Another Apple Account, with a zone of this business's too, came in the middle
    /// of a fetch that then ended well: that zone isn't the one the owner said to stop,
    /// whatever its own engine would fetch.
    @Test(arguments: Replacement.allCases)
    func aFetchCountsOnlyForItsOwnEngine(_ replacement: Replacement) async throws {
        let crew = try await Crew()
        defer { crew.finish() }
        let model = model(crew), first = try engine(crew)
        let work = records([crew.theRun.record, crew.report().record], crew)
        crew.harness.look = .zone(business: nil)
        let replace: () async -> Void = { [weak crew] in
            crew?.sync.handle(.switchedAccounts)
            await crew?.sync.publishNow()
        }
        first.stoppedFetchEndsWell = true
        first.onFetchNow = replace
        crew.harness.prepareEngine = { [weak crew] engine in
            engine.stoppedFetchEndsWell = true
            switch replacement {
            case .fetches: engine.onFetchNow = { crew?.sync.handle(.fetched(records: work, deletions: [])) }
            case .fails: engine.fetchNowError = CKError(.networkUnavailable)
            case .replacedToo: engine.onFetchNow = replace
            }
        }
        await confirmStop(model)
        #expect(first.fetchesNow == 1 && model.question == nil)
        #expect(crew.harness.engines.count == 2 && crew.harness.engines.allSatisfy { $0.deleteZoneCalls == 0 })
        #expect(model.problem == CrewCopy.accountChanged && crew.sync.knowsZone)
        // Tapped again, it is about the zone here now.
        guard replacement == .fetches else { return }
        model.problem = nil
        await confirmStop(model)
        #expect(crew.harness.engines.map(\.deleteZoneCalls) == [0, 1] && model.problem == nil)
        #expect(try crew.jobs().count == 1)
    }

    enum Account: CaseIterable { case isAnother, isNotKnownAfter, isNeverKnown }

    /// iCloud already says it is another account, or can't say, and the engine has
    /// told of nothing yet.
    @Test(arguments: Account.allCases)
    func anotherAccountByICloudsWordStopsNothing(_ account: Account) async throws {
        let crew = try await Crew()
        defer { crew.finish() }
        let model = model(crew), engine = try engine(crew)
        let work = records([crew.theRun.record, crew.report().record], crew)
        if account == .isNeverKnown { engine.accountIDs = { nil } }
        engine.onFetchNow = { [weak crew, weak engine] in
            crew?.sync.handle(.fetched(records: work, deletions: []))
            if account != .isNeverKnown { engine?.accountIDs = { account == .isAnother ? "_somebodyElse" : nil } }
        }
        await confirmStop(model)
        #expect(engine.deleteZoneCalls == 0 && model.question == nil && crew.sync.knowsZone)
        #expect(model.problem == (account == .isAnother ? CrewCopy.accountChanged : CrewCopy.couldNotStop))
        engine.accountIDs = { "_owner" }
        engine.onFetchNow = nil
        model.problem = nil
        await confirmStop(model)
        #expect(engine.deleteZoneCalls == 1 && model.problem == nil)
    }

    enum OldEngine: CaseIterable { case replacedInImport, findsNoZone, isCancelled }

    /// The engine is replaced as its work is made jobs of, or its fetch ends badly once
    /// it has been, by a change of Apple Account: the new one's zone isn't stopped.
    @Test(arguments: OldEngine.allCases)
    func aNewAccountsZoneIsNotStopped(_ old: OldEngine) async throws {
        let crew = try await Crew()
        defer { crew.finish() }
        let model = model(crew), first = try engine(crew)
        let work = records([crew.theRun.record, crew.report().record], crew)
        let more = records([crew.theRun.record, crew.report(after: 20).record], crew)
        crew.harness.look = .zone(business: nil)
        crew.harness.prepareEngine = { [weak crew] engine in
            engine.onFetchNow = { crew?.sync.handle(.fetched(records: more, deletions: [])) }
        }
        switch old {
        case .replacedInImport:
            try bring(work, crew)
            var isReplaced = false
            crew.harness.saveJob = { [weak crew] in
                try $0.save()
                guard !isReplaced else { return }
                isReplaced = true
                crew?.sync.handle(.switchedAccounts)
                Task { await crew?.sync.publishNow() }
            }
        case .findsNoZone, .isCancelled:
            first.stoppedFetchEndsWell = old == .findsNoZone
            if old == .findsNoZone { first.fetchNowError = CKError(.zoneNotFound) }
            first.onFetchNow = { [weak crew] in
                crew?.sync.handle(.switchedAccounts)
                await crew?.sync.publishNow()
            }
        }
        await confirmStop(model)
        #expect(first.fetchesNow == 1 && crew.harness.engines.allSatisfy { $0.deleteZoneCalls == 0 })
        #expect(model.problem == CrewCopy.accountChanged && model.question == nil)
    }

    /// Held here with nothing entered, then filled in by the helper, while what is changed
    /// on screen can't be saved, so nothing is made a job: the new version is asked about.
    @Test func aChangedReportIsNotJudgedByTheOneBefore() async throws {
        let crew = try await Crew()
        defer { crew.finish() }
        let model = model(crew), engine = try engine(crew), context = crew.harness.context
        let filledIn = crew.report { $0.revision = 2 }
        var empty = filledIn
        (empty.clientID, empty.completedServiceIDs, empty.quantities, empty.serviceNames, empty.revision) = ("", [], [], [], 1)
        await crew.arrive([empty])
        #expect(crew.holds == [.nothingEntered])

        // Changed again as each save ends: there is always something not saved.
        let mowing = crew.mowing
        let observer = NotificationCenter.default.addObserver(forName: ModelContext.didSave, object: context, queue: nil) { _ in
            MainActor.assumeIsolated { mowing.name += "." }
        }
        defer { NotificationCenter.default.removeObserver(observer) }
        mowing.name += "."
        try bring(records([filledIn.record], crew), crew)
        await confirmStop(model)
        #expect(context.hasChanges && engine.fetchesNow == 3)
        #expect(try crew.jobs().isEmpty)
        #expect(model.question == .stopSharingAnyway(losing: [filledIn.recordName]))
        #expect(engine.deleteZoneCalls == 0 && crew.sync.knowsZone)
    }

    /// Something is changed on screen and not saved, before or as iCloud answers:
    /// the import waits for that, so it is saved first, each time.
    @Test(arguments: [false, true])
    func whatIsChangedOnScreenIsSavedFirst(_ isDuringFetch: Bool) async throws {
        let crew = try await Crew()
        defer { crew.finish() }
        let model = model(crew), engine = try engine(crew)
        let work = records([crew.theRun.record, crew.report().record], crew)
        engine.onFetchNow = { [weak crew, weak engine] in
            crew?.sync.handle(.fetched(records: work, deletions: []))
            if isDuringFetch { crew?.mowing.name = "Mowing \(engine?.fetchesNow ?? 0)" }
        }
        if !isDuringFetch { crew.mowing.name = "Mowing 1" }
        #expect(crew.harness.context.hasChanges == !isDuringFetch)
        await confirmStop(model)
        #expect(model.question == nil && model.problem == nil && engine.deleteZoneCalls == 1)
        #expect(try crew.jobs().count == 1)
        #expect(try crew.fresh().fetch(FetchDescriptor<ServiceItem>()).map(\.name) == ["Mowing 1"])
    }

    /// Said to be received, by a device that may be lost, and nowhere here: it
    /// would go with the zone, as would its photo. One received just now is on its
    /// way, and its photo with it.
    @Test(arguments: [false, true])
    func workReceivedAndNotFoundIsCounted(_ isOld: Bool) async throws {
        let crew = try await Crew()
        defer { crew.finish() }
        let model = model(crew), engine = try engine(crew)
        let report = crew.report(), photo = photo(of: report.recordName, crew)
        crew.harness.now = crew.start + 10 * 24 * 60 * 60
        let receipt = CrewReceipt(reportID: report.recordName, importedAt: crew.start + (isOld ? 0 : 10 * 24 * 60 * 60 - 60),
                                  serviceRecordID: "elsewhere", problem: "", revision: 1)
        let owners = CrewCloudRecordTests.Saved.make(receipt.record, by: CKCurrentUserDefaultName, changedBy: CKCurrentUserDefaultName,
                                                     at: crew.start)
        try bring(records([crew.theRun.record, report.record], crew) + [owners, try record(of: photo, crew)], crew)
        crew.sync.ownImportSucceeded()
        await confirmStop(model)
        #expect(crew.sync.heldReports.map(\.hold) == [.receivedElsewhere])
        #expect(model.question == (isOld ? .stopSharingAnyway(losing: [report.recordName, photo.recordName]) : nil))
        #expect(engine.deleteZoneCalls == (isOld ? 0 : 1))
    }

    /// PlowR has just opened, and its first pass is still asking iCloud: Stop Sharing
    /// waits for it to be over.
    @Test func aPassAlreadyRunningIsWaitedFor() async throws {
        let crew = try await Crew()
        defer { crew.finish() }
        let work = records([crew.theRun.record, crew.report().record], crew)
        crew.harness.prepareEngine = { [weak crew] engine in
            engine.onAccountStatus = { try? await Task.sleep(for: .milliseconds(150)) }
            engine.onFetchNow = { crew?.sync.handle(.fetched(records: work, deletions: [])) }
        }
        crew.sync = crew.harness.makeSync()
        let model = model(crew), sync = crew.sync
        let pass = Task { await sync.publishNow() }
        while crew.harness.engines.count < 2 { await Task.yield() }
        await confirmStop(model)
        await pass.value
        #expect(sync.status == .notSetUp && model.problem == nil)
        #expect(try crew.jobs().count == 1 && crew.harness.engine?.deleteZoneCalls == 1)
    }
}
