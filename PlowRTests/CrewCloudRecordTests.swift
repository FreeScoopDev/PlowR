import CloudKit
import Foundation
import Testing
@testable import PlowR

/// A crew record and its iCloud record, both ways (`CrewCloudRecord`), and
/// the crew container's schema (`CrewSchema`). No iCloud: a `CKRecord` is
/// made and read in memory.
struct CrewCloudRecordTests {
    static let zone = CKRecordZone.ID(zoneName: "PlowRCrew", ownerName: CKCurrentUserDefaultName)

    /// One of each type, every optional field set.
    static let samples: [CrewRecord] = [
        CrewRecordTests.business.record, CrewRecordTests.route.record, CrewRecordTests.stop.record,
        CrewRecordTests.service.record, CrewRecordTests.receipt.record, CrewRecordTests.run.record,
        CrewRecordTests.report.record, CrewRecordTests.photo.record
    ]

    private func roundTrip(_ record: CrewRecord) throws -> CrewRecord {
        let ck = CrewCloudRecord.ckRecord(from: record, zoneID: Self.zone)
        return try #require(CrewCloudRecord.crewRecord(from: ck)).record
    }

    @Test func everyTypeRoundTrips() throws {
        #expect(Self.samples.count == CrewRecordType.allCases.count)
        for record in Self.samples {
            let back = try roundTrip(record)
            #expect(back == record, "\(record.type)")
        }
        let stop = try CrewStop(record: try roundTrip(CrewRecordTests.stop.record))
        #expect(stop == CrewRecordTests.stop)
    }

    @Test func theICloudRecordHoldsExactlyTheRecordsFields() throws {
        for record in Self.samples {
            let ck = CrewCloudRecord.ckRecord(from: record, zoneID: Self.zone)
            #expect(Set(ck.allKeys()) == Set(record.fields.keys), "\(record.type)")
            #expect(ck.recordType == record.type)
            #expect(ck.recordID.recordName == record.name)
            #expect(ck.recordID.zoneID == Self.zone)
        }
    }

    /// iCloud gives every number back as an `NSNumber` of a whole number
    /// when the field is INT64, a yes/no included.
    @Test func numbersAreReadByTheirField() throws {
        let ck = CKRecord(recordType: CrewRecordType.service.rawValue,
                          recordID: CKRecord.ID(recordName: "service-1", zoneID: Self.zone))
        ck["format"] = NSNumber(value: Int64(1))
        ck["serviceID"] = "1"
        ck["isActive"] = NSNumber(value: Int64(1))
        ck["sortOrder"] = NSNumber(value: Int64(7))
        let record = try #require(CrewCloudRecord.crewRecord(from: ck)).record
        #expect(record.fields["format"] == .whole(1))
        #expect(record.fields["isActive"] == .bool(true))
        #expect(record.fields["sortOrder"] == .whole(7))
        let service = try CrewService(record: record)
        #expect(service.isActive)
        #expect(service.sortOrder == 7)
    }

    @Test func aWholeLatitudeIsStillADecimal() throws {
        var stop = CrewRecordTests.stop
        stop.latitude = 43
        let ck = CrewCloudRecord.ckRecord(from: stop.record, zoneID: Self.zone)
        ck["longitude"] = NSNumber(value: Int64(-71))
        let record = try #require(CrewCloudRecord.crewRecord(from: ck)).record
        #expect(record.fields["latitude"] == .decimal(43))
        #expect(record.fields["longitude"] == .decimal(-71))
    }

    /// A `format` that isn't a whole number is refused, never read as 1.
    @Test func aFormatThatIsntAWholeNumberIsRefused() throws {
        let ck = CrewCloudRecord.ckRecord(from: CrewRecordTests.route.record, zoneID: Self.zone)
        ck["format"] = NSNumber(value: 2.5)
        let fraction = try #require(CrewCloudRecord.crewRecord(from: ck)).record
        #expect(throws: CrewDecodeError.self) { try CrewRoute(record: fraction) }
        ck["format"] = "1"
        let text = try #require(CrewCloudRecord.crewRecord(from: ck)).record
        #expect(throws: CrewDecodeError.self) { try CrewRoute(record: text) }
        ck["format"] = NSNumber(value: 2.0)
        let whole = try #require(CrewCloudRecord.crewRecord(from: ck)).record
        #expect(whole.fields["format"] == .whole(2))
    }

    @Test func unknownFieldsAndTypesAreIgnored() throws {
        let ck = CrewCloudRecord.ckRecord(from: CrewRecordTests.route.record, zoneID: Self.zone)
        ck["addedLater"] = "something new"
        let record = try #require(CrewCloudRecord.crewRecord(from: ck)).record
        #expect(record.fields["addedLater"] == nil)
        #expect(try CrewRoute(record: record) == CrewRecordTests.route)
        let other = CKRecord(recordType: "CD_Client", recordID: CKRecord.ID(recordName: "x", zoneID: Self.zone))
        #expect(CrewCloudRecord.crewRecord(from: other) == nil)
    }

    @Test func aPhotosPictureTravelsAsAFile() throws {
        let file = FileManager.default.temporaryDirectory.appending(path: "crew-photo-\(UUID().uuidString).jpg")
        try Data([1, 2, 3]).write(to: file)
        defer { try? FileManager.default.removeItem(at: file) }
        let ck = CrewCloudRecord.ckRecord(from: CrewRecordTests.photo.record, zoneID: Self.zone, imageFile: file)
        #expect((ck[CrewSchema.imageField] as? CKAsset)?.fileURL == file)
        let back = try #require(CrewCloudRecord.crewRecord(from: ck))
        #expect(back.imageFile == file)
        #expect(back.record == CrewRecordTests.photo.record)
    }

    /// A record as iCloud gives it back: only iCloud can set these.
    final class Saved: CKRecord, @unchecked Sendable {
        var creator: String?, changer: String?, time: Date?
        override var creatorUserRecordID: CKRecord.ID? { creator.map { CKRecord.ID(recordName: $0) } }
        override var lastModifiedUserRecordID: CKRecord.ID? { changer.map { CKRecord.ID(recordName: $0) } }
        override var modificationDate: Date? { time }

        static func make(_ record: CrewRecord, by creator: String, changedBy changer: String, at time: Date) -> Saved {
            let saved = Saved(recordType: record.type, recordID: CKRecord.ID(recordName: record.name, zoneID: CrewCloudRecordTests.zone))
            let plain = CrewCloudRecord.ckRecord(from: record, zoneID: CrewCloudRecordTests.zone)
            for key in plain.allKeys() { saved[key] = plain[key] }
            (saved.creator, saved.changer, saved.time) = (creator, changer, time)
            return saved
        }
    }

    /// iCloud says who made a record; its fields are only what a phone said.
    @Test func whoMadeARecordComesFromICloud() throws {
        let time = Date(timeIntervalSince1970: 1_800_000_000.123)
        let ck = Saved.make(CrewRecordTests.report.record, by: "_maker", changedBy: "_changer", at: time)
        let back = try #require(CrewCloudRecord.crewRecord(from: ck))
        #expect(back.origin == CrewRecordOrigin(createdBy: "_maker", changedBy: "_changer", savedAt: time))
        #expect(back.record == CrewRecordTests.report.record)
        // One iCloud never saved says nothing.
        let own = CrewCloudRecord.ckRecord(from: CrewRecordTests.report.record, zoneID: Self.zone)
        #expect(try #require(CrewCloudRecord.crewRecord(from: own)).origin == CrewRecordOrigin())
    }

    /// Re-saving starts from iCloud's copy; a field the record lost goes.
    @Test func aResaveUsesTheServerCopy() throws {
        var run = CrewRecordTests.run
        let base = CrewCloudRecord.ckRecord(from: run.record, zoneID: Self.zone)
        run.endedAt = nil
        let resave = CrewCloudRecord.ckRecord(from: run.record, zoneID: Self.zone, base: base)
        #expect(resave === base)
        #expect(resave["endedAt"] == nil)
        // Another record's copy is never a base.
        let other = CrewCloudRecord.ckRecord(from: CrewRecordTests.route.record, zoneID: Self.zone, base: base)
        #expect(other !== base)
    }

    /// A base kept as system fields says nothing of the fields iCloud holds:
    /// one the record lost is still said to be gone.
    @Test func aFieldTheRecordLostIsClearedOnAKeptBase() throws {
        var report = CrewRecordTests.report
        #expect(report.arrivedAt != nil)
        report.arrivedAt = nil
        let sent = CrewCloudRecord.ckRecord(from: CrewRecordTests.report.record, zoneID: Self.zone)
        let base = try #require(CrewCloudRecord.record(fromSystemFields: CrewCloudRecord.systemFields(of: sent)))
        #expect(base.changedKeys().isEmpty)
        let resave = CrewCloudRecord.ckRecord(from: report.record, zoneID: Self.zone, base: base)
        #expect(resave === base)
        #expect(resave.changedKeys().contains("arrivedAt") && resave["arrivedAt"] == nil)
    }

    /// A business's records always write every field, so saving one again
    /// sends those and clears none.
    @Test func aBusinesssRecordSavedAgainClearsNothing() throws {
        for type in CrewRecordType.ownerTypes {
            let record = try #require(Self.samples.first { $0.type == type.rawValue })
            let sent = CrewCloudRecord.ckRecord(from: record, zoneID: Self.zone)
            let base = try #require(CrewCloudRecord.record(fromSystemFields: CrewCloudRecord.systemFields(of: sent)))
            let resave = CrewCloudRecord.ckRecord(from: record, zoneID: Self.zone, base: base)
            #expect(Set(resave.changedKeys()) == Set(record.fields.keys))
            #expect(resave.changedKeys().allSatisfy { resave[$0] != nil }, "\(type)")
        }
    }

    @Test func systemFieldsComeBackAsTheSameRecord() throws {
        let ck = CrewCloudRecord.ckRecord(from: CrewRecordTests.route.record, zoneID: Self.zone)
        let data = CrewCloudRecord.systemFields(of: ck)
        let back = try #require(CrewCloudRecord.record(fromSystemFields: data))
        #expect(back.recordID == ck.recordID)
        #expect(back.recordType == ck.recordType)
        #expect(back.allKeys().isEmpty)
    }

    // MARK: The schema

    /// Every field a typed record writes is in the schema with its kind,
    /// and the schema has nothing the records don't write.
    @Test func theSchemaMatchesTheRecords() throws {
        #expect(Set(CrewSchema.fields.keys) == Set(CrewRecordType.allCases.map(\.rawValue)))
        for record in Self.samples {
            let kinds = try #require(CrewSchema.fields[record.type])
            var expected = kinds
            expected[CrewSchema.imageField] = nil
            #expect(Set(expected.keys) == Set(record.fields.keys), "\(record.type)")
            for (key, value) in record.fields {
                let kind: CrewSchema.Kind = switch value {
                case .text: .text
                case .whole: .whole
                case .decimal: .decimal
                case .bool: .bool
                case .date: .date
                case .textList: .textList
                }
                #expect(kinds[key] == kind, "\(record.type).\(key)")
            }
        }
    }

    @Test func theSchemaFileIsTheSchema() throws {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        let file = try String(contentsOf: root.appending(path: "cloudkit/crew-schema.ckdb"), encoding: .utf8)
        #expect(file == CrewSchema.ckdb())
        #expect(!file.contains("QUERYABLE"))
        #expect(!file.contains("SEARCHABLE"))
        #expect(!file.contains("SORTABLE"))
    }
}
