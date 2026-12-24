import CloudKit
import CoreData
import Foundation
import SwiftData
import Testing
import UniformTypeIdentifiers
@testable import PlowR

/// A helper's photos in the business's records: each once, with what was made
/// of its report, whenever it comes. Driven through `CrewSync` and a fake
/// engine; nothing reaches iCloud.
@MainActor
struct CrewImportPhotoTests {
    private typealias Crew = CrewImporterTests.Crew

    private func photo(of report: CrewStopReport, _ id: UUID = UUID(), after seconds: Double = 0,
                       _ change: (inout CrewPhoto) -> Void = { _ in }) -> CrewPhoto {
        var photo = CrewPhoto(photoID: id.uuidString, reportID: report.recordName, isBefore: false,
                              takenAt: Self.taken + seconds, capturedAt: Self.taken + seconds - 5, captureSource: "camera", caption: "Damage")
        change(&photo)
        return photo
    }
    private static let taken = Date(timeIntervalSince1970: 1_800_000_300)

    private static func picture(side: Int = 40, hasLocation: Bool = false) throws -> Data {
        try TestPicture.data(width: side, height: side / 2, properties: hasLocation ? TestPicture.gps : [:])
    }

    private func records(_ photos: [CrewPhoto], _ picture: Data?, _ crew: Crew) throws -> [CKRecord] {
        try photos.map {
            let record = CrewCloudRecordTests.Saved.make($0.record, by: "_mike", changedBy: "_mike", at: crew.start + 700)
            let file = crew.harness.files.root.appending(path: "incoming-\(UUID().uuidString).jpg")
            try picture?.write(to: file)
            record[CrewSchema.imageField] = CKAsset(fileURL: file)
            return record
        }
    }

    /// A fetch that brings photos, and the pass after it, with what it fetches again.
    private func arrive(_ photos: [CrewPhoto], picture: Data? = nil, _ crew: Crew) async throws {
        crew.sync.handle(.fetched(records: try records(photos, try picture ?? Self.picture(), crew), deletions: []))
        await crew.arrive([])
        await crew.sync.readingAgain?.value
    }

    private func stored(_ crew: Crew) throws -> [StopPhoto] {
        try crew.fresh().fetch(FetchDescriptor<StopPhoto>(sortBy: [SortDescriptor(\.capturedAt), SortDescriptor(\.takenAt)]))
    }
    private func photosHere(_ crew: Crew) -> [String] { crew.sync.received.filter { $0.type == "CrewPhoto" }.map(\.name) }
    private func files(_ crew: Crew) -> [String] {
        (try? FileManager.default.contentsOfDirectory(atPath: crew.harness.files.photosFolder(for: "op").path)) ?? []
    }

    private func pass(_ crew: Crew, _ outcome: CrewStopReport.Outcome, stop: UUID = UUID(), revision: Int = 1) -> CrewStopReport {
        crew.report(stop: stop) {
            ($0.outcome, $0.revision, $0.cantServiceReason) = (outcome, revision, outcome == .cantService ? "Gate locked" : "")
            ($0.completedServiceIDs, $0.quantities, $0.serviceNames) = ([], [], [])
        }
    }

    // MARK: With its job

    @Test func sevenPhotosOfOneJobAllAttach() async throws {
        let crew = try await Crew()
        defer { crew.finish() }
        let report = crew.report()
        let photos = (0..<7).map { index in photo(of: report, after: Double(index)) { $0.isBefore = index < 3 } }
        crew.sync.handle(.fetched(records: try records(photos, try Self.picture(), crew), deletions: []))
        var saves = 0
        crew.harness.saveJob = {
            saves += 1
            try $0.save()
        }
        await crew.arrive([report])

        let job = try crew.job(), all = try stored(crew)
        #expect(all.map(\.id.uuidString) == photos.map(\.photoID) && saves == 8)
        #expect(all.allSatisfy { $0.recordID == job.id.uuidString && $0.checkID.isEmpty && $0.crewReportID == report.recordName })
        #expect(all.allSatisfy { $0.operatorID == "op" && $0.clientID == crew.pat.id.uuidString && $0.routeID == report.routeID })
        #expect(all.map(\.isBefore) == [true, true, true, false, false, false, false])
        #expect(all.allSatisfy { $0.caption == "Damage" && $0.captureSource == .camera })
        #expect(all.map(\.capturedAt) == photos.map(\.capturedAt))
        // The minute it was saved; where in it is this device's own.
        #expect(all.allSatisfy { (Self.taken..<Self.taken + 60).contains($0.takenAt) })
        #expect(ServiceLog.photos(of: job, in: crew.fresh()).count == 7)
        // Nothing is left here but the run.
        #expect(photosHere(crew).isEmpty && files(crew).isEmpty && crew.sync.heldPhotos.isEmpty)
        #expect(crew.harness.saved().inbox.count == 1 && crew.harness.saved().photosTaken.count == 7)
    }

    /// As small as the business's own, and never where it was taken.
    @Test func aPictureIsStoredAsTheBusinesssOwn() async throws {
        let crew = try await Crew()
        defer { crew.finish() }
        let report = crew.report()
        await crew.arrive([report])
        let large = try Self.picture(side: 3_000, hasLocation: true), small = try Self.picture(hasLocation: true)
        try #require(PhotoCapture.hasLocation(large) && PhotoCapture.hasLocation(small))
        try await arrive([photo(of: report)], picture: large, crew)
        try await arrive([photo(of: report, after: 5)], picture: small, crew)
        let sizes = try stored(crew).map { PhotoSize.pixelSize(of: $0.imageData)?.width }
        #expect(sizes == [2_000, 40])
        #expect(try stored(crew).allSatisfy { !PhotoCapture.hasLocation($0.imageData) })
    }

    /// Before its report it waits, through a relaunch, and is listed as having
    /// no job after a week.
    @Test func aPhotoWaitsForItsReport() async throws {
        let crew = try await Crew()
        defer { crew.finish() }
        let report = crew.report(), early = photo(of: report)
        try await arrive([early], crew)
        await crew.relaunch()
        #expect(try stored(crew).isEmpty && files(crew) == [early.recordName])
        let held = try #require(crew.sync.heldPhotos.first)
        #expect(held == CrewHeldPhoto(name: early.recordName, report: report.recordName, hold: .waitingForReport, arrivedAt: crew.start + 700))
        #expect(!held.hasNoJob(at: crew.start + 700 + 7 * 86_400 - 1) && held.hasNoJob(at: crew.start + 700 + 7 * 86_400))
        await crew.arrive([report])
        #expect(try stored(crew).map(\.recordID) == [crew.job().id.uuidString])
        #expect(crew.sync.heldPhotos.isEmpty && files(crew).isEmpty)
    }

    /// Its report is here and can't be a job yet: the photo waits with it.
    @Test func aPhotoWaitsWithItsReport() async throws {
        let crew = try await Crew()
        defer { crew.finish() }
        crew.harness.ownImportSucceeded = false
        let report = crew.report { $0.clientID = UUID().uuidString }
        await crew.arrive([report])
        try await arrive([photo(of: report)], crew)
        #expect(crew.holds == [.waitingForClient] && crew.sync.heldPhotos.map(\.hold) == [.waitingForReport])
        crew.harness.ownImportSucceeded = true
        crew.sync.ownImportSucceeded()
        await crew.sync.publishNow()
        #expect(try stored(crew).map(\.recordID) == [crew.job().id.uuidString] && crew.sync.heldPhotos.isEmpty)
    }

    /// After the job is on an invoice: attached, and nothing else moves.
    @Test func aLatePhotoAttachesToAnInvoicedJob() async throws {
        let crew = try await Crew()
        defer { crew.finish() }
        let report = crew.report()
        await crew.arrive([report])
        let context = crew.fresh()
        let made = WorkBilling.invoiceAll(WorkBilling.unbilledWork(in: nil, operatorID: "op", in: context), operatorID: "op", in: context)
        try #require(made.invoices.count == 1)
        let before = ServiceRecord.Fields(of: try crew.job())
        try await arrive([photo(of: report)], crew)
        #expect(try stored(crew).map(\.recordID) == [crew.job().id.uuidString] && ServiceRecord.Fields(of: crew.job()) == before)
        #expect(try crew.fresh().fetch(FetchDescriptor<Proposal>()).map(\.total) == [40])
    }

    /// The job lost whose it is (put back from an older backup): it is found
    /// by its run and stop.
    @Test func aPhotoFindsAJobByItsRunAndStop() async throws {
        let crew = try await Crew()
        defer { crew.finish() }
        let report = crew.report()
        await crew.arrive([report])
        let context = crew.fresh()
        try #require(try context.fetch(FetchDescriptor<ServiceRecord>()).first).crewReportID = ""
        try context.save()
        try await arrive([photo(of: report)], crew)
        #expect(try stored(crew).map(\.recordID) == [crew.job().id.uuidString])
    }

    // MARK: With a passed stop

    /// With the check or the missed stop, and then with the job, also one that
    /// comes after the stop was done after all.
    @Test(arguments: [CrewStopReport.Outcome.belowTrigger, .cantService])
    func aPhotoOfAPassFollowsIt(_ outcome: CrewStopReport.Outcome) async throws {
        let crew = try await Crew()
        defer { crew.finish() }
        let stop = UUID(), first = pass(crew, outcome, stop: stop)
        await crew.arrive([first])
        try await arrive([photo(of: first)], crew)
        let checkID = try crew.fresh().fetch(FetchDescriptor<TriggerCheck>()).first?.id.uuidString ?? ""
        #expect(checkID.isEmpty == (outcome == .cantService))
        let kept = try #require(try stored(crew).first)
        #expect(kept.checkID == checkID && kept.recordID.isEmpty && kept.crewReportID == first.recordName)
        #expect(kept.clientID == crew.pat.id.uuidString && crew.sync.heldPhotos.isEmpty)
        await crew.arrive([crew.report(stop: stop) { $0.revision = 2 }])
        try await arrive([photo(of: first, after: 9)], crew)
        let job = try crew.job().id.uuidString
        #expect(try stored(crew).map(\.recordID) == [job, job] && stored(crew).allSatisfy(\.checkID.isEmpty))
    }

    // MARK: Once

    /// Arriving again: on a phone that remembers, on one whose crew state was
    /// erased, and on one that stopped after the save.
    @Test(arguments: ["again", "erased", "stopped"])
    func aPhotoIsAttachedOnce(_ how: String) async throws {
        let crew = try await Crew()
        defer { crew.finish() }
        let report = crew.report(), one = photo(of: report)
        await crew.arrive([report])
        crew.sync.handle(.fetched(records: try records([one], try Self.picture(), crew), deletions: []))
        let before = crew.harness.saved(), picture = try Data(contentsOf: try #require(crew.sync.photoFile(named: one.recordName)))
        try await arrive([], crew)
        try #require(try stored(crew).count == 1)
        switch how {
        case "erased":
            try crew.harness.files.eraseAll()
            try crew.harness.knowZone()
            await crew.relaunch()
        case "stopped":
            try crew.harness.files.save(before, for: "op")
            try picture.write(to: crew.harness.files.photosFolder(for: "op").appending(path: one.recordName))
            await crew.relaunch()
        default: break
        }
        if how != "stopped" { try await arrive([one], crew) }
        #expect(try stored(crew).count == 1 && photosHere(crew).isEmpty && files(crew).isEmpty)
    }

    /// Deleted by the owner, and sent again by iCloud, also once they have
    /// signed out and in again. Forgotten with iCloud's own copy.
    @Test(arguments: [false, true])
    func aPhotoTheOwnerDeletedStaysDeleted(_ signsOut: Bool) async throws {
        let crew = try await Crew()
        defer { crew.finish() }
        let report = crew.report(), one = photo(of: report)
        await crew.arrive([report])
        try await arrive([one], crew)
        let context = crew.fresh()
        try context.fetch(FetchDescriptor<StopPhoto>()).forEach { context.delete($0) }
        try context.save()
        if signsOut {
            crew.sync.handle(.signedOut)
            crew.sync.handle(.zoneSaved(zoneName: CrewSync.zoneName))
        }
        await crew.relaunch()
        try await arrive([one], crew)
        #expect(try stored(crew).isEmpty && photosHere(crew).isEmpty && files(crew).isEmpty && crew.sync.heldPhotos.isEmpty)
        #expect(crew.harness.saved().photosTaken == [one.recordName])
        crew.sync.handle(.fetched(records: [], deletions: [
            CrewDeletedRecord(zoneName: CrewSync.zoneName, name: one.recordName, type: "CrewPhoto")
        ]))
        #expect(crew.harness.saved().photosTaken.isEmpty)
    }

    /// A save that fails leaves the photo and its picture, and it is tried
    /// again. So does a state file that can't be written.
    @Test(arguments: ["save", "file"])
    func aPhotoLeavesOnlyOnceItIsSaved(_ what: String) async throws {
        let crew = try await Crew()
        defer { crew.finish() }
        let report = crew.report(), one = photo(of: report), folder = crew.harness.files.folder(for: "op").path
        await crew.arrive([report])
        func lock(_ isLocked: Bool) throws {
            try FileManager.default.setAttributes([.posixPermissions: isLocked ? 0o500 : 0o700], ofItemAtPath: folder)
        }
        defer { try? lock(false) }
        crew.harness.saveJob = {
            if what == "save" { throw CocoaError(.fileWriteOutOfSpace) }
            try $0.save()
            try lock(true)
        }
        try await arrive([one], crew)
        #expect(photosHere(crew) == [one.recordName] && files(crew) == [one.recordName])
        #expect(try stored(crew).count == (what == "save" ? 0 : 1))
        if what == "save" { #expect(crew.sync.heldPhotos.map(\.hold) == [.notSaved] && crew.sync.heldPhotos.map(\.failures) == [1]) }
        try lock(false)
        crew.harness.saveJob = { try $0.save() }
        await crew.relaunch()
        #expect(try stored(crew).count == 1 && photosHere(crew).isEmpty && files(crew).isEmpty && crew.sync.heldPhotos.isEmpty)
    }

    // MARK: Two devices

    /// Each device took the photo in. Together one copy is left, the same one
    /// whichever way round they are read, and it is with the job that stays.
    @Test(arguments: ["job", "belowTrigger", "cantService"], [false, true])
    func ofTwoDevicesCopiesOneIsKept(_ what: String, _ isReversed: Bool) async throws {
        let crew = try await Crew()
        defer { crew.finish() }
        let report = what == "job" ? crew.report() : pass(crew, try #require(CrewStopReport.Outcome(rawValue: what)))
        await crew.arrive([report])
        try await arrive([photo(of: report)], crew)
        let context = crew.fresh()
        let mine = try #require(try context.fetch(FetchDescriptor<StopPhoto>()).first)
        try #require(mine.takenAt > Self.taken)
        // The other device's: alike but for its own time, and with a job or
        // check of that device's which isn't here any more.
        let theirs = StopPhoto(operatorID: "op", clientID: mine.clientID, routeID: mine.routeID, isBefore: false, imageData: mine.imageData)
        (theirs.id, theirs.crewReportID, theirs.capturedAt) = (mine.id, mine.crewReportID, mine.capturedAt)
        if what == "job" { theirs.recordID = UUID().uuidString }
        if what == "belowTrigger" { theirs.checkID = UUID().uuidString }
        theirs.takenAt = mine.takenAt + (isReversed ? -0.001 : 0.001)
        // The business's own photo, and one of another report, are none of this.
        let own = StopPhoto(operatorID: "op", clientID: mine.clientID, routeID: "", isBefore: true, imageData: Data([1]))
        own.id = mine.id
        [theirs, own].forEach { context.insert($0) }
        try context.save()
        let first = min(mine.takenAt, theirs.takenAt)

        CrewPhotos.keep(in: crew.fresh())
        let left = try stored(crew).filter { !$0.crewReportID.isEmpty }
        #expect(try left.map(\.takenAt) == [first] && stored(crew).count == 2)
        let job = try crew.jobs().first?.id.uuidString ?? ""
        let check = try crew.fresh().fetch(FetchDescriptor<TriggerCheck>()).first?.id.uuidString ?? ""
        #expect(left.map(\.recordID) == [job] && left.map(\.checkID) == [check])
        #expect(try !CrewPhotos.settle(in: crew.fresh()))
    }

    /// Two that can't be told apart both stay: another device could keep the
    /// one this deletes. A restored copy is one of these.
    @Test func copiesThatCantBeToldApartBothStay() async throws {
        let crew = try await Crew()
        defer { crew.finish() }
        let report = crew.report()
        await crew.arrive([report])
        try await arrive([photo(of: report)], crew)
        let context = crew.fresh()
        let mine = try #require(try context.fetch(FetchDescriptor<StopPhoto>()).first)
        let twin = StopPhoto(operatorID: "op", clientID: mine.clientID, routeID: "", isBefore: false, imageData: mine.imageData)
        (twin.id, twin.crewReportID, twin.takenAt, twin.recordID) = (mine.id, mine.crewReportID, mine.takenAt, mine.recordID)
        context.insert(twin)
        try context.save()
        #expect(try !CrewPhotos.settle(in: crew.fresh()) && stored(crew).count == 2)
        // Two rows of a list, though they share an ID.
        #expect(try Set(stored(crew).map(\.id)).count == 1 && Set(stored(crew).map(\.rowID)).count == 2)
    }

    /// The time shown keeps its second. One that isn't shown keeps its minute,
    /// and so its day, and is spread over all of it.
    @Test func aPhotosTimeKeepsWhatIsShown() {
        let minute = Self.taken.timeIntervalSince1970
        for time in [minute + 59.999, minute + 59] {
            let shown = Set((0..<50).map { _ in CrewPhotos.signed(Date(timeIntervalSince1970: time), isShown: true) })
            #expect(shown.allSatisfy { Int($0.timeIntervalSince1970) == Int(minute) + 59 } && shown.count > 10)
        }
        for time in [minute, minute + 59.999] {
            let hidden = (0..<200).map { _ in CrewPhotos.signed(Date(timeIntervalSince1970: time), isShown: false).timeIntervalSince1970 }
            #expect(hidden.allSatisfy { $0 > minute && $0 < minute + 60 })
            #expect(Set(hidden.map { Int($0) }).count > 30)
        }
    }

    /// Which of the two it is goes by whether the photo says when it was taken.
    @Test func aPhotoWithNoTimeOfItsOwnKeepsItsSecond() async throws {
        let crew = try await Crew()
        defer { crew.finish() }
        let report = crew.report()
        await crew.arrive([report])
        let photos = (0..<8).map { index in photo(of: report, after: Double(index)) { $0.capturedAt = nil } }
        try await arrive(photos, crew)
        #expect(try stored(crew).map { Int($0.displayTime.timeIntervalSince(Self.taken)) } == Array(0..<8))
    }

    /// The owner deleted the job: its photos stay in the client's gallery.
    @Test func aDeletedJobsPhotosStayInTheGallery() async throws {
        let crew = try await Crew()
        defer { crew.finish() }
        let report = crew.report()
        await crew.arrive([report])
        try await arrive([photo(of: report)], crew)
        let context = crew.fresh()
        ServiceLog.deleteRecord(try #require(try context.fetch(FetchDescriptor<ServiceRecord>()).first), in: context)
        try context.save()
        #expect(try !CrewPhotos.settle(in: crew.fresh()))
        #expect(try stored(crew).map(\.recordID) == [""] && stored(crew).map(\.clientID) == [crew.pat.id.uuidString])
    }

    /// iCloud bringing the other device's copy is enough.
    @Test func aSyncKeepsOne() async throws {
        let crew = try await Crew()
        defer { crew.finish() }
        let report = crew.report()
        await crew.arrive([report])
        try await arrive([photo(of: report)], crew)
        let context = crew.fresh()
        let mine = try #require(try context.fetch(FetchDescriptor<StopPhoto>()).first)
        let twin = StopPhoto(operatorID: "op", clientID: mine.clientID, routeID: "", isBefore: false, imageData: mine.imageData)
        (twin.id, twin.crewReportID, twin.takenAt, twin.recordID) = (mine.id, mine.crewReportID, mine.takenAt + 0.5, mine.recordID)
        context.insert(twin)
        try context.save()
        let center = NotificationCenter()
        let observer = ClientStops.followRemoteChanges(of: crew.harness.container, center: center, after: .zero)
        defer { center.removeObserver(observer) }
        center.post(name: .NSPersistentStoreRemoteChange, object: nil)
        for _ in 0..<200 where try stored(crew).count > 1 { try await Task.sleep(for: .milliseconds(10)) }
        #expect(try stored(crew).count == 1)
    }

    // MARK: What can't be read

    /// Fetched again once. Then its job says so, or has it.
    @Test(arguments: [false, true])
    func aPictureThatCantBeReadIsFetchedAgainOnce(_ isBetterThen: Bool) async throws {
        let crew = try await Crew()
        defer { crew.finish() }
        let report = crew.report(), one = photo(of: report), name = report.recordName
        await crew.arrive([report])
        let engine = try #require(crew.harness.engine)
        let bad = Data("not a picture".utf8)
        engine.answer = CrewRecordsAgain(records: try records([one], isBetterThen ? try Self.picture() : bad, crew))
        try await arrive([one], picture: bad, crew)
        #expect(engine.asked == [[one.recordName]])
        // Come again, and not looked at yet: nothing is said of it.
        #expect(crew.sync.unreadablePhotoCount(ofReport: name) == 0 && photosHere(crew) == [one.recordName])
        await crew.sync.publishNow()
        #expect(try stored(crew).count == (isBetterThen ? 1 : 0) && photosHere(crew).isEmpty && files(crew).isEmpty)
        #expect(crew.sync.unreadablePhotoCount(ofReport: name) == (isBetterThen ? 0 : 1))
        #expect(crew.sync.unread.map(\.reason) == (isBetterThen ? [] : [.badPicture]))
        // Not asked for a third time, and still said after a relaunch.
        crew.sync.appBecameActive()
        await crew.sync.publishNow()
        await crew.sync.readingAgain?.value
        #expect(engine.asked.count == 1)
        await crew.relaunch()
        await crew.sync.readingAgain?.value
        #expect(crew.sync.unreadablePhotoCount(ofReport: name) == (isBetterThen ? 0 : 1))
        #expect(crew.sync.unreadablePhotoCount(ofReport: "another") == 0 && crew.harness.engine?.asked.isEmpty == true)
    }

    /// Another of the business's devices could read it, and its photo is here.
    @Test(arguments: [false, true])
    func aPhotoAnotherDeviceReadIsntSaidToBeUnreadable(_ isZoneGone: Bool) async throws {
        let crew = try await Crew()
        defer { crew.finish() }
        let report = crew.report(), one = photo(of: report), other = photo(of: report, after: 5), bad = Data("bad".utf8)
        await crew.arrive([report])
        crew.harness.engine?.answer = CrewRecordsAgain(records: try records([one, other], bad, crew))
        crew.sync.handle(.fetched(records: try records([one, other], bad, crew), deletions: []))
        if isZoneGone { crew.sync.handle(.zoneDeleted(zoneName: CrewSync.zoneName)) }
        crew.sync.appBecameActive()
        await crew.sync.publishNow()
        await crew.sync.readingAgain?.value
        await crew.sync.publishNow()
        try #require(crew.sync.unreadablePhotoCount(ofReport: report.recordName) == 2)
        let context = crew.fresh()
        let theirs = StopPhoto(operatorID: "op", clientID: crew.pat.id.uuidString, routeID: "", isBefore: false, imageData: try Self.picture())
        theirs.id = try #require(UUID(uuidString: one.photoID))
        (theirs.crewReportID, theirs.recordID) = (report.recordName, try crew.job().id.uuidString)
        context.insert(theirs)
        try context.save()
        #expect(crew.sync.unreadablePhotoCount(ofReport: report.recordName) == 1)
    }

    /// Cut short, with a good header: ImageIO makes a picture of it, part grey.
    @Test(arguments: [UTType.jpeg, .png, .heic], [800, 2_000, 3_000])
    func aPictureCutShortCantBeRead(_ type: UTType, _ width: Int) throws {
        let whole = try TestPicture.data(width: width, height: width / 2, type: type)
        #expect(CrewPhotoImporter.readable(whole) != nil)
        for part in [0.98, 0.6] {
            let cut = Data(whole.prefix(Int(Double(whole.count) * part)))
            if type == .jpeg { try #require(PhotoSize.pixelSize(of: cut) != nil) }
            #expect(CrewPhotoImporter.readable(cut) == nil, "\(part)")
        }
    }

    /// The end mark of a preview inside the file isn't the picture's.
    @Test func aPreviewsEndIsntThePictures() throws {
        let whole = try TestPicture.data(width: 800, height: 400)
        let preview = try TestPicture.data(width: 40, height: 20)
        let length = preview.count + 2
        var file = Data([0xFF, 0xD8, 0xFF, 0xED, UInt8(length >> 8), UInt8(length & 0xFF)])
        file.append(preview)
        file.append(whole.dropFirst(2))
        #expect(CrewPhotoImporter.readable(file) != nil)
        #expect(CrewPhotoImporter.readable(Data(file.dropLast(40))) == nil)
    }

    // MARK: Pictures left behind

    /// The app stopped before it deleted them. One that something here still
    /// names stays, and so do all while the state can't be written.
    @Test func aPictureNothingNamesIsDeleted() async throws {
        let crew = try await Crew()
        defer { crew.finish() }
        let report = crew.report(), waits = photo(of: report), unread = photo(of: report)
        try await arrive([waits], crew)
        var state = crew.harness.saved()
        state.unread[unread.recordName] = CrewUnreadRecord(type: "CrewPhoto", name: unread.recordName, reason: .badPicture,
                                                           build: "1", report: report.recordName, isReadAgain: true)
        try crew.harness.files.save(state, for: "op")
        let folder = crew.harness.files.photosFolder(for: "op"), named = Set([waits.recordName, unread.recordName])
        let strays: Set = [photo(of: report).recordName, waits.recordName + ".new"]
        for name in strays.union([unread.recordName]) { try Self.picture().write(to: folder.appending(path: name)) }
        func lock(_ isLocked: Bool) throws {
            try FileManager.default.setAttributes([.posixPermissions: isLocked ? 0o500 : 0o700],
                                                  ofItemAtPath: crew.harness.files.folder(for: "op").path)
        }
        defer { try? lock(false) }
        try lock(true)
        await crew.relaunch()
        #expect(Set(files(crew)) == named.union(strays))
        try lock(false)
        await crew.relaunch()
        #expect(Set(files(crew)) == named)
        await crew.arrive([report])
        #expect(try stored(crew).map(\.id.uuidString) == [waits.photoID])
    }

    /// The file that names the pictures can't be read, and there is no zone
    /// to bring them again: both stay. Another business's are its own matter.
    @Test func aPictureStaysWhileTheStateCantBeRead() async throws {
        let crew = try await Crew()
        defer { crew.finish() }
        let harness = crew.harness, name = photo(of: crew.report()).recordName
        let garbage = Data("{\"inbox\": 1".utf8), picture = try Self.picture()
        for business in ["op", "op2"] {
            let folder = harness.files.photosFolder(for: business)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try picture.write(to: folder.appending(path: name))
        }
        try garbage.write(to: harness.files.stateFile(for: "op"))
        func expectUnchanged() throws {
            #expect(try Data(contentsOf: harness.files.stateFile(for: "op")) == garbage)
            #expect(try Data(contentsOf: harness.files.photosFolder(for: "op").appending(path: name)) == picture)
        }
        await crew.relaunch()
        try expectUnchanged()
        crew.sync.operatorID = "op2"
        await crew.sync.publishNow()
        #expect(harness.files.photoNames(for: "op2").isEmpty)
        crew.sync.operatorID = "op"
        await crew.sync.publishNow()
        try expectUnchanged()
    }

    /// The zone is there and brings everything again: a new state takes the
    /// unreadable one's place, and pictures are tidied up as before.
    @Test func aPictureNothingNamesIsDeletedOnceTheZoneIsFound() async throws {
        let crew = try await Crew()
        defer { crew.finish() }
        let folder = crew.harness.files.photosFolder(for: "op")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try Self.picture().write(to: folder.appending(path: photo(of: crew.report()).recordName))
        try Data("bad".utf8).write(to: crew.harness.files.stateFile(for: "op"))
        crew.harness.look = .zone(business: nil)
        await crew.relaunch()
        #expect(crew.harness.saved().zoneSaved && files(crew).isEmpty)
    }

    /// iCloud couldn't be asked: nothing is said yet. A picture that never
    /// copied is said of its job once it has failed again.
    @Test func aPictureNotFetchedAgainYetIsntSaidToBeUnreadable() async throws {
        let crew = try await Crew()
        defer { crew.finish() }
        let report = crew.report(), one = photo(of: report)
        await crew.arrive([report])
        crew.sync.handle(.fetched(records: try records([one], nil, crew), deletions: []))
        crew.sync.appBecameActive()
        await crew.sync.publishNow()
        await crew.sync.readingAgain?.value
        #expect(crew.sync.unread.map(\.reason) == [.noPicture] && crew.sync.unreadablePhotoCount(ofReport: report.recordName) == 0)
        crew.harness.engine?.answer = CrewRecordsAgain(records: try records([one], nil, crew))
        crew.sync.appBecameActive()
        await crew.sync.publishNow()
        await crew.sync.readingAgain?.value
        #expect(crew.sync.unreadablePhotoCount(ofReport: report.recordName) == 1)
    }

    /// With the zone gone there is no other copy: what is here stays.
    @Test func anUnreadablePictureStaysWhenTheZoneIsGone() async throws {
        let crew = try await Crew()
        defer { crew.finish() }
        let report = crew.report(), one = photo(of: report)
        await crew.arrive([report])
        crew.sync.handle(.fetched(records: try records([one], Data("bad".utf8), crew), deletions: []))
        crew.sync.handle(.zoneDeleted(zoneName: CrewSync.zoneName))
        crew.sync.appBecameActive()
        await crew.sync.publishNow()
        #expect(crew.sync.heldPhotos.map(\.hold) == [.unreadable] && files(crew) == [one.recordName])
        #expect(crew.sync.unreadablePhotoCount(ofReport: report.recordName) == 1)
    }

    @Test func whatTheJobSays() {
        #expect(CrewPhotos.unreadableText(1) == "1 photo couldn't be read.")
        #expect(CrewPhotos.unreadableText(2) == "2 photos couldn't be read.")
    }
}
