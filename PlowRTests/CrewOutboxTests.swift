import Foundation
import Testing
import UIKit
@testable import PlowR

/// The work a helper records, on their phone until the business has it
/// (`CrewOutbox`). Files in a temporary folder; nothing reaches iCloud.
@MainActor
struct CrewOutboxTests {
    @MainActor
    final class Harness {
        let recorder = CrewHelperFilesTests.ProtectionRecorder()
        var files: CrewHelperFiles
        var now = Date(timeIntervalSince1970: 1_800_000_000)
        let writer = CrewWriter(zone: CrewHelperSyncTests.zone, memberID: "_me", memberName: "Mike")
        private(set) lazy var outbox = CrewOutbox(files: files, now: { [unowned self] in now })
        /// Refuses the next writes, as a full disk does.
        var isFull = false
        /// How many more writes there is room for; nil: any number.
        var roomFor: Int?
        /// The next writes that fail, with room again after them.
        var refusesNext = 0

        init() {
            files = CrewHelperFiles(root: FileManager.default.temporaryDirectory
                .appending(path: "CrewOutboxTests-\(UUID().uuidString)", directoryHint: .isDirectory), fileManager: recorder)
            let write = files.writeWork
            files.writeWork = { [unowned self] in
                if isFull || roomFor == 0 { throw CocoaError(.fileWriteOutOfSpace) }
                roomFor = roomFor.map { $0 - 1 }
                if refusesNext > 0 {
                    refusesNext -= 1
                    throw CocoaError(.fileWriteOutOfSpace)
                }
                try write($0, $1)
            }
        }

        /// With the number the outbox gives a new one.
        func report(_ stop: String = "s", run: String = "r", member: String = "_me") -> CrewStopReport {
            CrewStopReport(runID: run, stopID: stop, routeID: "route", clientID: "c", clientName: "Pat",
                           address: "1 Main St", outcome: .done, finishedAt: now, minutes: 10,
                           completedServiceIDs: ["a"], quantities: [""], notes: "", memberID: member,
                           memberName: "Mike", appVersion: "2.2.0", revision: 1)
        }

        func run(_ id: String = "r", ended: Bool = false) -> CrewRun {
            CrewRun(runID: id, routeID: "route", memberID: "_me", memberName: "Mike", startedAt: now,
                    endedAt: ended ? now : nil, updatedAt: now)
        }

        func photo(_ id: String = "p", report: String = "report-r-s") -> CrewPhoto {
            CrewPhoto(photoID: id, reportID: report, isBefore: false, takenAt: now, captureSource: "camera")
        }

        /// iCloud's answer: `name` saved as it is here now.
        func confirm(_ name: String) throws {
            let entry = try #require(outbox.entry(named: name))
            try outbox.confirm(entry.record.record, systemFields: Data([1]), as: writer)
        }

        func state(_ name: String) -> CrewOutboxEntry.State? { outbox.entry(named: name)?.state }
        func exists(_ url: URL) -> Bool { FileManager.default.fileExists(atPath: url.path) }
        func workFile(_ name: String) -> URL { files.outboxFolder.appending(path: name + ".json") }
        func finish() { try? FileManager.default.removeItem(at: files.root) }
    }

    // MARK: Recording

    @Test func workIsOnDiskAndSurvivesARelaunch() throws {
        let h = Harness()
        defer { h.finish() }
        try h.outbox.save(h.run(), by: h.writer)
        try h.outbox.save(h.report(), by: h.writer)
        try h.outbox.add(h.photo(), picture: Data([9]), by: h.writer)
        let reopened = CrewOutbox(files: CrewHelperFiles(root: h.files.root), now: { h.now })
        #expect(reopened.entries().count == 3)
        #expect(reopened.entry(named: "report-r-s")?.report == h.report())
        #expect(reopened.entry(named: "run-r")?.run == h.run())
        #expect(reopened.entry(named: "photo-p")?.photo == h.photo())
        #expect(try Data(contentsOf: h.files.pictureFile(photoID: "p")) == Data([9]))
    }

    /// Clients' addresses and photos of their places.
    @Test func theOutboxIsProtectedAndLeftOutOfBackupsAlsoAfterAWipe() throws {
        let h = Harness()
        defer { h.finish() }
        for _ in 0..<2 {
            try h.outbox.save(h.report(), by: h.writer)
            for folder in [h.files.root, h.files.outboxFolder, h.files.picturesFolder] {
                #expect(h.recorder.protects(folder), "\(folder.lastPathComponent)")
                #expect(try folder.resourceValues(forKeys: [.isExcludedFromBackupKey]).isExcludedFromBackup == true)
            }
            try h.files.eraseAll()
            try #require(!h.exists(h.files.root))
            h.recorder.asked = []
        }
    }

    @Test func aFailedWriteThrowsAndLeavesWhatWasThere() throws {
        let h = Harness()
        defer { h.finish() }
        try h.outbox.save(h.report(), by: h.writer)
        h.isFull = true
        var changed = h.report()
        changed.notes = "Ice"
        #expect(throws: (any Error).self) { try h.outbox.save(changed, by: h.writer) }
        #expect(throws: (any Error).self) { try h.outbox.edit(report: "report-r-s", by: h.writer) { $0.notes = "Ice" } }
        #expect(throws: (any Error).self) { try h.outbox.add(h.photo(), picture: Data([9]), by: h.writer) }
        #expect(h.outbox.entries().map(\.report) == [h.report()])
        #expect(!h.exists(h.files.pictureFile(photoID: "p")))
    }

    /// Before the first unlock a file can be there and unreadable: it may be
    /// work, and nothing replaces it or removes it.
    @Test func aFileThatCantBeReadNowIsNeverReplaced() throws {
        let h = Harness()
        defer { h.finish() }
        try h.outbox.save(h.report(), by: h.writer)
        var locked = h.files
        locked.readData = { _ in throw CocoaError(.fileReadNoPermission) }
        let outbox = CrewOutbox(files: locked, now: { h.now })
        #expect(throws: (any Error).self) { try outbox.save(h.report(), by: h.writer) }
        outbox.tidy()
        try locked.wipeCopy()
        #expect(h.outbox.entry(named: "report-r-s")?.report == h.report())
    }

    @Test func aDamagedFileCostsOnlyItself() throws {
        let h = Harness()
        defer { h.finish() }
        try h.outbox.save(h.report("a"), by: h.writer)
        try h.outbox.save(h.report("b"), by: h.writer)
        try Data("{".utf8).write(to: h.workFile("report-r-a"))
        #expect(h.outbox.entries().map(\.name) == ["report-r-b"])
        // Recorded again, it is whole again.
        try h.outbox.save(h.report("a"), by: h.writer)
        #expect(h.outbox.entries().count == 2)
    }

    /// A field added later is missing from the files already on the phone.
    @Test func aFileWithFieldsMissingIsStillAJob() throws {
        let h = Harness()
        defer { h.finish() }
        try h.outbox.save(h.report(), by: h.writer)
        let file = h.workFile("report-r-s")
        var fields = try #require(try JSONSerialization.jsonObject(with: Data(contentsOf: file)) as? [String: Any])
        for key in fields.keys where !["record", "zone", "memberID"].contains(key) { fields[key] = nil }
        try JSONSerialization.data(withJSONObject: fields).write(to: file)
        let entry = try #require(h.outbox.entry(named: "report-r-s"))
        #expect(entry.report == h.report() && entry.state == .waiting)
        #expect(h.outbox.toSend(as: h.writer).count == 1)
    }

    @Test func aNameThatIsAPathIsRefused() throws {
        let h = Harness()
        defer { h.finish() }
        #expect(throws: CrewOutboxRefusal.badName) { try h.outbox.save(h.report("../../x"), by: h.writer) }
    }

    @Test func onlyTheWritersOwnWorkIsTaken() throws {
        let h = Harness()
        defer { h.finish() }
        #expect(throws: CrewOutboxRefusal.notTheWritersOwn) { try h.outbox.save(h.report(member: "_you"), by: h.writer) }
        try h.outbox.save(h.report(), by: h.writer)
        let elsewhere = CrewWriter(zone: CrewHelperSyncTests.otherZone, memberID: "_me", memberName: "Mike")
        #expect(throws: CrewOutboxRefusal.notTheWritersOwn) { try h.outbox.save(h.report(), by: elsewhere) }
        #expect(throws: CrewOutboxRefusal.notTheWritersOwn) {
            try h.outbox.edit(report: "report-r-s", by: elsewhere) { $0.notes = "x" }
        }
        #expect(throws: CrewOutboxRefusal.notTheWritersOwn) {
            try h.outbox.edit(report: "report-r-s", by: h.writer) { $0.memberID = "_you" }
        }
        #expect(h.outbox.entries().map(\.report) == [h.report()])
    }

    // MARK: What may be sent

    @Test func runsAndReportsAreSentBeforePhotos() throws {
        let h = Harness()
        defer { h.finish() }
        try h.outbox.save(h.report("a"), by: h.writer)
        try h.outbox.add(h.photo(report: "report-r-a"), picture: Data([9]), by: h.writer)
        h.now += 1
        try h.outbox.save(h.run(), by: h.writer)
        #expect(h.outbox.toSend(as: h.writer).map(\.name) == ["report-r-a", "run-r", "photo-p"])
    }

    /// Work made on one crew, or as one person, never goes out as another's.
    @Test func workOfAnotherCrewOrPersonIsNeverSentAndIsKept() throws {
        let h = Harness()
        defer { h.finish() }
        try h.outbox.save(h.report(), by: h.writer)
        var membership = CrewMembership(zone: h.writer.zone, joinedAt: h.now)
        func status() -> CrewOutboxEntry.Status? {
            h.outbox.entry(named: "report-r-s")?.status(on: membership, at: h.now)
        }
        #expect(status() == .waiting)                    // who this is isn't known yet
        membership.memberID = "_me"
        #expect(status() == .waiting)
        membership.memberID = "_you"
        #expect(status() == .notSent)
        #expect(h.outbox.toSend(as: CrewWriter(zone: h.writer.zone, memberID: "_you", memberName: "")).isEmpty)
        membership = CrewMembership(zone: CrewHelperSyncTests.otherZone, joinedAt: h.now)
        membership.memberID = "_me"
        #expect(status() == .notSent)
        #expect(h.outbox.toSend(as: CrewWriter(zone: membership.zone, memberID: "_me", memberName: "")).isEmpty)
        #expect(h.outbox.entry(named: "report-r-s")?.status(on: nil, at: h.now) == .notSent)
        // Back on the crew as that person.
        #expect(h.outbox.toSend(as: h.writer).count == 1)
    }

    @Test func aHeldReportIsNotSentUntilUndoIsOver() throws {
        let h = Harness()
        defer { h.finish() }
        try h.outbox.save(h.report("a"), by: h.writer, heldUntil: h.now + 30)
        #expect(h.outbox.toSend(as: h.writer).isEmpty)
        h.now += 30
        #expect(h.outbox.toSend(as: h.writer).isEmpty)   // Undo still works in this second
        h.now += 1
        #expect(h.outbox.toSend(as: h.writer).count == 1)
        try h.outbox.save(h.report("b"), by: h.writer, heldUntil: h.now + 30)
        h.outbox.releaseHeld(except: ["report-r-b"])
        #expect(h.state("report-r-a") == .waiting && h.state("report-r-b") == .held)
        h.outbox.releaseHeld()
        #expect(h.state("report-r-b") == .waiting)
    }

    // MARK: Confirming and editing

    @Test func onlyICloudsOwnCopyMarksItSent() throws {
        let h = Harness()
        defer { h.finish() }
        try h.outbox.save(h.report(), by: h.writer)
        let sent = h.report().record
        // Edited while the save was on its way.
        try h.outbox.edit(report: "report-r-s", by: h.writer) { $0.notes = "Ice" }
        try h.outbox.confirm(sent, systemFields: Data([1]), as: h.writer)
        #expect(h.state("report-r-s") == .waiting)
        #expect(h.outbox.entry(named: "report-r-s")?.systemFields == Data([1]))
        try h.confirm("report-r-s")
        #expect(h.state("report-r-s") == .sent)
        #expect(h.outbox.toSend(as: h.writer).isEmpty)
    }

    @Test func anEditSendsAReportAgainAndNoChangeDoesNot() throws {
        let h = Harness()
        defer { h.finish() }
        try h.outbox.save(h.report(), by: h.writer)
        try h.confirm("report-r-s")
        try h.outbox.edit(report: "report-r-s", by: h.writer) { $0.notes = "" }
        #expect(h.state("report-r-s") == .sent)
        try h.outbox.edit(report: "report-r-s", by: h.writer) { $0.notes = "Ice" }
        #expect(h.state("report-r-s") == .waiting)
        #expect(h.outbox.entry(named: "report-r-s")?.systemFields == Data([1]))
    }

    @Test func aReceivedReportIsNotChangedAgain() throws {
        let h = Harness()
        defer { h.finish() }
        try h.outbox.save(h.report(), by: h.writer)
        try h.confirm("report-r-s")
        try h.outbox.markReceived(report: "report-r-s", as: h.writer)
        #expect(h.state("report-r-s") == .received)
        #expect(throws: CrewOutboxRefusal.received) {
            try h.outbox.edit(report: "report-r-s", by: h.writer) { $0.notes = "x" }
        }
        #expect(throws: CrewOutboxRefusal.received) { try h.outbox.save(h.report(), by: h.writer) }
        #expect(throws: CrewOutboxRefusal.received) {
            try h.outbox.add(h.photo(), picture: Data([9]), by: h.writer)
        }
        #expect(h.outbox.entries().map(\.report) == [h.report()])
    }

    /// The receipt is for the version before an edit still waiting here.
    @Test func aReceiptDoesNotDropAnEditStillWaiting() throws {
        let h = Harness()
        defer { h.finish() }
        try h.outbox.save(h.report(), by: h.writer)
        try h.confirm("report-r-s")
        try h.outbox.edit(report: "report-r-s", by: h.writer) { $0.notes = "Ice" }
        try h.outbox.markReceived(report: "report-r-s", in: h.writer.zone, revision: 1, importedAt: h.now)
        #expect(h.outbox.toSend(as: h.writer).count == 1)
        try h.confirm("report-r-s")
        #expect(h.state("report-r-s") == .sent && h.outbox.isDoneWithBusiness("report-r-s"))
        try h.outbox.markReceived(report: "report-r-s", in: h.writer.zone, revision: 2, importedAt: h.now)
        #expect(h.state("report-r-s") == .received)
    }

    // MARK: Undo

    /// Undo puts back the report a completion replaced, sent or not, with
    /// what iCloud and the business said of it meanwhile.
    @Test(arguments: [false, true])
    func undoPutsBackTheReportThatWasReplaced(_ wasSent: Bool) throws {
        let h = Harness()
        defer { h.finish() }
        try h.outbox.save(h.report(), by: h.writer)
        if wasSent { try h.confirm("report-r-s") }
        var changed = h.report()
        changed.notes = "Ice"
        let before = try #require(try h.outbox.save(changed, by: h.writer, heldUntil: h.now + 30))
        try h.outbox.confirm(h.report().record, systemFields: Data([2]), as: h.writer)
        if wasSent { try h.outbox.markReceived(report: "report-r-s", in: h.writer.zone, revision: 1, importedAt: h.now) }
        #expect(h.state("report-r-s") == .held)
        try h.outbox.withdraw(report: "report-r-s", restoring: before)
        let entry = try #require(h.outbox.entry(named: "report-r-s"))
        // The same words, as a version of their own.
        var again = h.report()
        again.revision = 3
        #expect(entry.report == again)
        #expect(entry.state == (wasSent ? .sent : .waiting) && entry.isWithBusiness == wasSent)
        #expect(entry.systemFields == Data([2]))
        #expect((entry.receivedAt != nil) == wasSent)
    }

    // MARK: Photos

    @Test func aPhotoNeedsItsReportAndComesOffOnlyBeforeItIsSent() throws {
        let h = Harness()
        defer { h.finish() }
        #expect(throws: CrewOutboxRefusal.notThere) { try h.outbox.add(h.photo(), picture: Data([9]), by: h.writer) }
        try h.outbox.save(h.report(), by: h.writer)
        try h.outbox.add(h.photo(), picture: Data([9]), by: h.writer)
        try h.outbox.removePhoto("p", by: h.writer)
        #expect(h.outbox.entries().count == 1)
        #expect(!h.exists(h.files.pictureFile(photoID: "p")))
        try h.outbox.add(h.photo(), picture: Data([9]), by: h.writer)
        try h.confirm("photo-p")
        #expect(throws: CrewOutboxRefusal.alreadySent) { try h.outbox.removePhoto("p", by: h.writer) }
        #expect(h.state("photo-p") == .sent)
    }

    // MARK: Tidying and endings

    @Test func confirmedWorkGoesAfterAWeekAndNothingElseDoes() throws {
        let h = Harness()
        defer { h.finish() }
        for stop in ["sent", "waiting", "owed"] { try h.outbox.save(h.report(stop), by: h.writer) }
        try h.outbox.add(h.photo(report: "report-r-owed"), picture: Data([9]), by: h.writer)
        try h.confirm("report-r-sent")
        try h.confirm("report-r-owed")
        h.now += CrewOutbox.keepsSentWork
        h.outbox.tidy(afterRead: true)
        #expect(h.outbox.entries().count == 4)
        h.now += 1
        // Not before iCloud was read: it may have lost what no receipt covers.
        h.outbox.tidy()
        #expect(h.outbox.entries().count == 4)
        h.outbox.tidy(afterRead: true)
        // A report stays while a photo of it is this phone's only copy.
        #expect(Set(h.outbox.entries().map(\.name)) == ["report-r-waiting", "report-r-owed", "photo-p"])
        #expect(h.exists(h.files.pictureFile(photoID: "p")))
    }

    /// The business has it: it goes with no read, and its photo with it.
    @Test func whatAReceiptCoversGoesAfterAWeekWithNoRead() throws {
        let h = Harness()
        defer { h.finish() }
        try h.outbox.save(h.report(), by: h.writer)
        try h.outbox.add(h.photo(), picture: Data([9]), by: h.writer)
        try h.confirm("report-r-s")
        try h.confirm("photo-p")
        h.now += CrewOutbox.keepsSentWork + 1
        h.outbox.tidy()
        #expect(h.outbox.entries().count == 2)
        try h.outbox.markReceived(report: "report-r-s", as: h.writer)
        h.outbox.tidy()
        #expect(h.outbox.entries().isEmpty)
    }

    @Test func aSentPhotosPictureGoesWhenItsRunIsOver() throws {
        let h = Harness()
        defer { h.finish() }
        try h.outbox.save(h.run(), by: h.writer)
        try h.outbox.save(h.report(), by: h.writer)
        try h.outbox.add(h.photo(), picture: Data([9]), by: h.writer)
        try h.outbox.add(h.photo("q"), picture: Data([8]), by: h.writer)
        try h.confirm("photo-p")
        h.outbox.tidy()
        #expect(h.exists(h.files.pictureFile(photoID: "p")))
        try h.outbox.save(h.run(ended: true), by: h.writer)
        h.outbox.tidy()
        #expect(!h.exists(h.files.pictureFile(photoID: "p")))
        #expect(h.exists(h.files.pictureFile(photoID: "q")))
        #expect(h.state("photo-p") == .sent)
    }

    /// An ending never deletes work iCloud hasn't confirmed.
    @Test func anEndingKeepsOnlyWorkNotConfirmed() throws {
        let h = Harness()
        defer { h.finish() }
        try h.files.save(CrewMembership(zone: h.writer.zone, joinedAt: h.now))
        try Data([1]).write(to: h.files.storeFile)
        try Data("[]".utf8).write(to: h.files.runsFile)
        for stop in ["sent", "waiting"] { try h.outbox.save(h.report(stop), by: h.writer) }
        try h.outbox.add(h.photo("p", report: "report-r-sent"), picture: Data([9]), by: h.writer)
        try h.outbox.add(h.photo("q", report: "report-r-waiting"), picture: Data([8]), by: h.writer)
        try h.confirm("report-r-sent")
        try h.confirm("photo-p")
        try h.files.wipeCopy()
        #expect(!h.files.hasStore && !h.exists(h.files.runsFile) && !h.exists(h.files.membershipFile))
        #expect(Set(h.outbox.entries().map(\.name)) == ["report-r-waiting", "photo-q"])
        #expect(!h.exists(h.files.pictureFile(photoID: "p")))
        #expect(h.exists(h.files.pictureFile(photoID: "q")))
    }

    /// The picture is written first: ended between the two, it has no record.
    @Test func aPictureWithNoRecordIsTidiedAway() throws {
        let h = Harness()
        defer { h.finish() }
        try h.outbox.save(h.report(), by: h.writer)
        try Data([9]).write(to: h.files.pictureFile(photoID: "stray"))
        h.outbox.tidy()
        #expect(!h.exists(h.files.pictureFile(photoID: "stray")))
    }

    /// A file PlowR didn't name is a stray too, and never stops an ending.
    @Test func anUnexpectedFileAmongThePicturesDoesNotStopAnEnding() throws {
        let h = Harness()
        defer { h.finish() }
        try h.files.save(CrewMembership(zone: h.writer.zone, joinedAt: h.now))
        try h.outbox.save(h.report(), by: h.writer)
        try h.outbox.add(h.photo(), picture: Data([9]), by: h.writer)
        let stray = h.files.picturesFolder.appending(path: ".tmp.x")
        try Data([1]).write(to: stray)
        try h.files.wipeCopy()
        #expect(!h.exists(h.files.membershipFile))
        #expect(!h.exists(stray))
        #expect(h.outbox.entries().count == 2 && h.exists(h.files.pictureFile(photoID: "p")))
    }

    /// A photo given up on goes nowhere, so its report doesn't wait for it.
    @Test func aPhotoGivenUpDoesNotKeepItsReport() throws {
        let h = Harness()
        defer { h.finish() }
        try h.outbox.save(h.report(), by: h.writer)
        try h.outbox.add(h.photo(), picture: Data([9]), by: h.writer)
        try h.confirm("report-r-s")
        h.now += CrewOutbox.keepsSentWork + 1
        h.outbox.tidy(afterRead: true)
        #expect(h.state("report-r-s") == .sent)
        // Not a picture that can be made smaller: given up at once.
        #expect(try !h.outbox.shrinkRefusedPhoto(named: "photo-p", as: h.writer))
        h.outbox.tidy(afterRead: true)
        // Not told yet: both stay, so the photo's row can name the client.
        #expect(h.outbox.entry(named: "report-r-s") != nil)
        h.outbox.noteToldNotSent(of: ["report-r-other"])
        h.outbox.tidy(afterRead: true)
        #expect(h.outbox.entry(named: "report-r-s") != nil)
        h.outbox.noteToldNotSent(of: ["report-r-s"])
        h.outbox.tidy(afterRead: true)
        #expect(h.outbox.entries().isEmpty)
        #expect(!h.exists(h.files.pictureFile(photoID: "p")))
    }

    @Test func aJobTakesSixPhotosAtMost() throws {
        let h = Harness()
        defer { h.finish() }
        try h.outbox.save(h.report(), by: h.writer)
        for i in 1...6 { try h.outbox.add(h.photo("p\(i)"), picture: Data([9]), by: h.writer) }
        #expect(throws: CrewOutboxRefusal.tooManyPhotos) { try h.outbox.add(h.photo("p7"), picture: Data([9]), by: h.writer) }
        #expect(!h.exists(h.files.pictureFile(photoID: "p7")))
        try h.outbox.removePhoto("p1", by: h.writer)
        try h.outbox.add(h.photo("p7"), picture: Data([9]), by: h.writer)
        #expect(h.outbox.photos(of: "report-r-s").count == 6)
    }

    @Test func aLargePictureIsStoredNoLargerThanAJobPhoto() throws {
        let h = Harness()
        defer { h.finish() }
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        let large = UIGraphicsImageRenderer(size: CGSize(width: 3_000, height: 1_500), format: format).image {
            UIColor.brown.setFill()
            $0.fill(CGRect(x: 0, y: 0, width: 3_000, height: 1_500))
        }
        try h.outbox.save(h.report(), by: h.writer)
        try h.outbox.add(h.photo(), picture: try #require(large.jpegData(compressionQuality: 0.9)), by: h.writer)
        let stored = try Data(contentsOf: h.files.pictureFile(photoID: "p"))
        #expect(PhotoSize.pixelSize(of: stored) == CGSize(width: 2_000, height: 1_000))
    }

    /// With its report damaged it never can go, so it doesn't say it waits.
    @Test func aPhotoWithNoReadableReportIsNotWaiting() throws {
        let h = Harness()
        defer { h.finish() }
        var membership = CrewMembership(zone: h.writer.zone, joinedAt: h.now)
        membership.memberID = "_me"
        try h.outbox.save(h.report(), by: h.writer)
        try h.outbox.add(h.photo(), picture: Data([9]), by: h.writer)
        let photo = try #require(h.outbox.entry(named: "photo-p"))
        #expect(h.outbox.status(of: photo, on: membership) == .waiting)
        try Data("{".utf8).write(to: h.workFile("report-r-s"))
        #expect(h.outbox.status(of: photo, on: membership) == .notSent)
        #expect(h.outbox.toSend(as: h.writer).isEmpty)
    }
}
