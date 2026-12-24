import CloudKit
import Foundation
import SwiftData
import Testing
@testable import PlowR

/// What the business's phone keeps of the records its crew sends: who made
/// each, and the ones it can't read, which are listed and fetched again. A
/// fake engine: nothing reaches iCloud.
@MainActor
struct CrewInboxTests {
    typealias Harness = CrewSyncTests.Harness
    private typealias Saved = CrewCloudRecordTests.Saved
    private static let zone = CrewCloudRecordTests.zone
    private static let time = Date(timeIntervalSince1970: 1_800_000_000.123)
    private static let report = CrewRecordTests.report.record
    private static let photo = CrewPhoto(photoID: "p", reportID: "report-r-s", isBefore: true, takenAt: time).record

    /// A device whose zone is there, with its engine running.
    private func started(_ harness: Harness) async throws -> CrewSync {
        try harness.business()
        try harness.knowZone()
        let sync = harness.makeSync()
        await sync.publishNow()
        await sync.readingAgain?.value
        return sync
    }

    /// The app comes to the front, or opens again: a pass, and what it fetches.
    private func pass(_ sync: CrewSync) async {
        await sync.publishNow()
        await sync.readingAgain?.value
    }

    private func newer(_ record: CrewRecord) -> CrewRecord {
        var newer = record
        newer.fields[CrewFormat.field] = .whole(CrewFormat.current + 1)
        return newer
    }

    private func picture(_ harness: Harness) throws -> URL {
        let file = harness.files.root.appending(path: "incoming-\(UUID().uuidString).jpg")
        try Data([0xFF, 0xD8]).write(to: file)
        return file
    }

    // MARK: Who made it

    @Test func theInboxKeepsWhoMadeARecordAcrossARelaunch() async throws {
        let harness = try Harness()
        defer { harness.removeFiles() }
        let sync = try await started(harness)
        sync.handle(.fetched(records: [Saved.make(Self.report, by: "_maker", changedBy: "_maker", at: Self.time)], deletions: []))
        // Changed by somebody else: the maker stays, and the rest follows.
        sync.handle(.fetched(records: [Saved.make(Self.report, by: "_maker", changedBy: "_other", at: Self.time + 60)], deletions: []))
        let expected = CrewRecordOrigin(createdBy: "_maker", changedBy: "_other", savedAt: Self.time + 60)
        #expect(sync.origin(of: Self.report.name) == expected)
        let after = harness.makeSync()
        #expect(after.origin(of: Self.report.name) == expected && after.received == [Self.report])
    }

    // MARK: Records that can't be read

    /// Listed, fetched by name once PlowR is another build, and then kept as
    /// any other. The same build doesn't ask again.
    @Test func aRecordOfALaterFormatIsListedAndReadAfterAnUpdate() async throws {
        let harness = try Harness()
        defer { harness.removeFiles() }
        let sync = try await started(harness)
        var unknown = CrewRecordTests.report
        unknown.stopID = "t"
        var record = unknown.record
        record.fields["outcome"] = .text("somethingLater")
        sync.handle(.fetched(records: [CrewCloudRecord.ckRecord(from: newer(Self.report), zoneID: Self.zone),
                                       CrewCloudRecord.ckRecord(from: record, zoneID: Self.zone)], deletions: []))
        #expect(sync.unread.map(\.name) == ["report-r-s", "report-r-t"] && sync.received.isEmpty)
        #expect(sync.unread.map(\.reason) == [.newerFormat, .unknownValue])
        #expect(sync.unread.allSatisfy { $0.type == "CrewStopReport" })

        // Opened again, the same PlowR.
        let same = harness.makeSync()
        await pass(same)
        #expect(same.unread.count == 2 && harness.engine?.asked.isEmpty == true)

        // Updated: this PlowR reads the one, and still not the other.
        harness.build = "2.3.0 2"
        let updated = harness.makeSync()
        // The engine is made by the pass, so its answer is given at the next.
        await pass(updated)
        #expect(harness.engine?.asked == [["report-r-s", "report-r-t"]] && updated.unread.count == 2)
        harness.engine?.answer = CrewRecordsAgain(records: [
            Saved.make(Self.report, by: "_maker", changedBy: "_maker", at: Self.time),
            CrewCloudRecord.ckRecord(from: record, zoneID: Self.zone)
        ])
        // Not at every store save.
        await pass(updated)
        #expect(harness.engine?.asked.count == 1)
        updated.appBecameActive()
        await pass(updated)
        #expect(updated.received == [Self.report] && updated.origin(of: "report-r-s")?.createdBy == "_maker")
        #expect(updated.unread.map(\.name) == ["report-r-t"])
        // This build has tried that one now.
        updated.appBecameActive()
        await pass(updated)
        #expect(harness.engine?.asked.count == 2)
        #expect(harness.makeSync().unread.map(\.build) == ["2.3.0 2"])
    }

    /// A picture may copy the next time, in the same PlowR.
    @Test(arguments: [true, false])
    func aPictureThatCouldntBeCopiedIsFetchedAgain(_ isRelaunched: Bool) async throws {
        let harness = try Harness()
        defer { harness.removeFiles() }
        var sync = try await started(harness)
        let missing = harness.files.root.appending(path: "gone.jpg")
        sync.handle(.fetched(records: [CrewCloudRecord.ckRecord(from: Self.photo, zoneID: Self.zone, imageFile: missing)], deletions: []))
        #expect(sync.unread.map(\.reason) == [.noPicture] && sync.received.isEmpty)
        if isRelaunched { sync = harness.makeSync() } else { sync.appBecameActive() }
        await pass(sync)
        #expect(harness.engine?.asked == [["photo-p"]] && sync.unread.count == 1)
        harness.engine?.answer = CrewRecordsAgain(records: [
            CrewCloudRecord.ckRecord(from: Self.photo, zoneID: Self.zone, imageFile: try picture(harness))
        ])
        sync.appBecameActive()
        await pass(sync)
        #expect(sync.unread.isEmpty && sync.received == [Self.photo])
        let kept = try #require(sync.photoFile(named: "photo-p"))
        #expect(try Data(contentsOf: kept) == Data([0xFF, 0xD8]))
    }

    /// A later copy that fails takes nothing away that was here.
    @Test func aFailedCopyLeavesThePictureKeptBefore() async throws {
        let harness = try Harness()
        defer { harness.removeFiles() }
        let sync = try await started(harness)
        sync.handle(.fetched(records: [CrewCloudRecord.ckRecord(from: Self.photo, zoneID: Self.zone, imageFile: try picture(harness))],
                             deletions: []))
        let missing = harness.files.root.appending(path: "gone.jpg")
        sync.handle(.fetched(records: [CrewCloudRecord.ckRecord(from: Self.photo, zoneID: Self.zone, imageFile: missing)], deletions: []))
        #expect(sync.photoFile(named: "photo-p") != nil && sync.received.count == 1 && sync.unread.count == 1)
    }

    /// One that went from iCloud isn't waited for, however that is heard.
    @Test(arguments: [true, false])
    func anUnreadRecordGoneFromICloudIsNoLongerListed(_ isHeard: Bool) async throws {
        let harness = try Harness()
        defer { harness.removeFiles() }
        let sync = try await started(harness)
        sync.handle(.fetched(records: [CrewCloudRecord.ckRecord(from: newer(Self.report), zoneID: Self.zone)], deletions: []))
        #expect(sync.unread.count == 1)
        if isHeard {
            sync.handle(.fetched(records: [], deletions: [CrewDeletedRecord(zoneName: CrewSync.zoneName, name: "report-r-s",
                                                                            type: "CrewStopReport")]))
        } else {
            harness.build = "2.3.0 2"
            harness.engine?.answer = CrewRecordsAgain(gone: ["report-r-s"])
            sync.appBecameActive()
            await pass(sync)
        }
        #expect(sync.unread.isEmpty && harness.makeSync().unread.isEmpty)
    }

    /// The list only points into the zone; what was read is the business's.
    @Test func theUnreadListGoesWithItsZoneAndTheInboxStays() async throws {
        let harness = try Harness()
        defer { harness.removeFiles() }
        let sync = try await started(harness)
        var other = CrewRecordTests.report
        other.stopID = "t"
        sync.handle(.fetched(records: [CrewCloudRecord.ckRecord(from: Self.report, zoneID: Self.zone),
                                       CrewCloudRecord.ckRecord(from: newer(other.record), zoneID: Self.zone)], deletions: []))
        try #require(sync.unread.map(\.name) == ["report-r-t"] && sync.received == [Self.report])
        sync.handle(.zoneDeleted(zoneName: CrewSync.zoneName))
        #expect(sync.unread.isEmpty && sync.received == [Self.report])
        #expect(harness.saved().unread.isEmpty && harness.saved().inbox.count == 1)
    }

    // MARK: The state file

    /// Written before the origin and the unread list were kept.
    @Test func aStateFileFromBeforeStillLoads() async throws {
        let harness = try Harness()
        defer { harness.removeFiles() }
        let engineState = Data("engine".utf8)
        let sent = CrewStoredRecord(CrewRecordTests.route.record)
        let old = CrewSyncState(engineState: engineState, zoneSaved: true, sent: [sent.name: sent],
                                pendingDeletes: ["stop-x"])
        try harness.files.save(old, for: "op")
        let file = harness.files.stateFile(for: "op")
        var json = try #require(try JSONSerialization.jsonObject(with: Data(contentsOf: file)) as? [String: Any])
        for key in ["unread", "names", "importFailures"] { json[key] = nil }
        json["inbox"] = [Self.report.name: try JSONSerialization.jsonObject(with: JSONEncoder().encode(CrewStoredRecord(Self.report)))]
        try JSONSerialization.data(withJSONObject: json).write(to: file)

        let state = harness.saved()
        #expect(state.engineState == engineState && state.zoneSaved && state.sent == old.sent && state.pendingDeletes == ["stop-x"])
        #expect(state.inbox.values.map(\.record) == [Self.report] && state.unread.isEmpty)
        #expect(state.inbox[Self.report.name]?.origin == CrewRecordOrigin())
        #expect(harness.makeSync().received == [Self.report])
    }

    /// The file can't be written: the one before it has iCloud's older token
    /// too, so what came since is offered again.
    @Test func recordsThatCouldntBeKeptComeAgain() async throws {
        let harness = try Harness()
        defer { harness.removeFiles() }
        let sync = try await started(harness)
        sync.handle(.stateUpdate(Data("before".utf8)))
        let folder = harness.files.folder(for: "op")
        try FileManager.default.setAttributes([.posixPermissions: 0o500], ofItemAtPath: folder.path)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: folder.path) }
        let fetched = CrewEngineEvent.fetched(records: [CrewCloudRecord.ckRecord(from: Self.report, zoneID: Self.zone)], deletions: [])
        sync.handle(fetched)
        sync.handle(.stateUpdate(Data("after".utf8)))
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: folder.path)

        let after = harness.makeSync()
        await pass(after)
        #expect(after.received.isEmpty && harness.engine?.startedWith == [Data("before".utf8)])
        after.handle(fetched)
        #expect(after.received == [Self.report])
    }
}
