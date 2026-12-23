import CloudKit
import Foundation

/// A crew record and its iCloud record, both ways. Pure: making a `CKRecord`
/// asks nothing of iCloud, so the mapping is tested anywhere.
///
/// Out, it writes exactly the fields the record holds (the projector's, for
/// an owner record): nothing is added, and a field the record no longer has
/// is removed from the iCloud copy. In, it reads only the fields
/// `CrewSchema` lists for the type, so a field a later PlowR added is
/// ignored, and a record of a type it doesn't know is no record at all.
nonisolated enum CrewCloudRecord {
    /// The iCloud record for `record`, in `zoneID`. With `base` (the last
    /// copy iCloud sent back, for the same name) it is that copy with the
    /// fields put back: re-saving a record iCloud has must start from its
    /// copy, or iCloud refuses it as a new record with a name already taken.
    static func ckRecord(from record: CrewRecord, zoneID: CKRecordZone.ID, base: CKRecord? = nil,
                         imageFile: URL? = nil) -> CKRecord {
        let ck: CKRecord
        if let base, base.recordType == record.type, base.recordID.recordName == record.name,
           base.recordID.zoneID == zoneID {
            ck = base
        } else {
            ck = CKRecord(recordType: record.type, recordID: CKRecord.ID(recordName: record.name, zoneID: zoneID))
        }
        // Fields the record no longer has are cleared by name: a base kept as
        // system fields doesn't say which ones iCloud holds, and a field left
        // unset isn't sent, so iCloud would keep its old value.
        if ck === base {
            let known = Set(ck.allKeys()).union(CrewSchema.fields[record.type, default: [:]].keys)
            for key in known where record.fields[key] == nil && key != CrewSchema.imageField {
                ck[key] = nil
            }
        }
        for (key, value) in record.fields {
            set(value, for: key, on: ck)
        }
        if record.type == CrewRecordType.photo.rawValue {
            ck[CrewSchema.imageField] = imageFile.map { CKAsset(fileURL: $0) }
        }
        return ck
    }

    /// The crew record in `ck`, and a photo's picture file (iCloud's copy,
    /// good only until the fetch that brought it ends), and what iCloud
    /// itself says of the record. Nil for a type that isn't a crew type.
    static func crewRecord(from ck: CKRecord) -> (record: CrewRecord, imageFile: URL?, origin: CrewRecordOrigin)? {
        guard let kinds = CrewSchema.fields[ck.recordType] else { return nil }
        var fields: [String: CrewValue] = [:]
        for (key, kind) in kinds where kind != .asset {
            if let object = ck[key], let value = value(of: object, kind: kind) { fields[key] = value }
        }
        let image = (ck[CrewSchema.imageField] as? CKAsset)?.fileURL
        return (CrewRecord(type: ck.recordType, name: ck.recordID.recordName, fields: fields), image, CrewRecordOrigin(ck))
    }

    /// Only the system fields of `ck` (its name, zone and change tag): what
    /// is kept to re-save it later.
    static func systemFields(of ck: CKRecord) -> Data {
        let coder = NSKeyedArchiver(requiringSecureCoding: true)
        ck.encodeSystemFields(with: coder)
        coder.finishEncoding()
        return coder.encodedData
    }

    /// A record with only the system fields kept by `systemFields(of:)`.
    static func record(fromSystemFields data: Data) -> CKRecord? {
        guard let coder = try? NSKeyedUnarchiver(forReadingFrom: data) else { return nil }
        coder.requiresSecureCoding = true
        defer { coder.finishDecoding() }
        return CKRecord(coder: coder)
    }

    private static func set(_ value: CrewValue, for key: String, on ck: CKRecord) {
        switch value {
        case .text(let text): ck[key] = text
        case .whole(let whole): ck[key] = whole
        case .decimal(let decimal): ck[key] = decimal
        case .bool(let bool): ck[key] = bool
        case .date(let date): ck[key] = date
        case .textList(let list): ck[key] = list
        }
    }

    /// The value as a crew record holds it. A number takes the field's kind;
    /// anything else keeps its own, so a field of the wrong kind reads as
    /// missing in the typed value, and a `format` that isn't a whole number
    /// is still refused (`CrewRecord.format()`).
    static func value(of object: Any, kind: CrewSchema.Kind) -> CrewValue? {
        switch object {
        case let text as String: return .text(text)
        case let date as Date: return .date(date)
        case let list as [String]: return .textList(list)
        case let number as NSNumber: return numberValue(number, kind: kind)
        default: return nil
        }
    }

    /// iCloud keeps a yes/no as a whole number and gives every number back as
    /// an `NSNumber`: only the field says which it was. A whole number is
    /// never read as a decimal, and a decimal with a fraction is never read
    /// as a whole number.
    private static func numberValue(_ number: NSNumber, kind: CrewSchema.Kind) -> CrewValue {
        let isFloat = CFNumberIsFloatType(number)
        let double = number.doubleValue
        switch kind {
        case .decimal:
            return .decimal(double)
        case .bool where double == 0 || double == 1:
            return .bool(double == 1)
        default:
            if isFloat && double.rounded() != double { return .decimal(double) }
            return .whole(number.intValue)
        }
    }
}

/// Who made a record, who changed it last, and when iCloud saved that. Set by
/// iCloud, never by the phone that wrote the record: a `memberID` field is
/// only what that phone said. An ID is iCloud's for the person in the crew
/// container (`CKCurrentUserDefaultName` for the account signed in here), and
/// nil where iCloud didn't say.
nonisolated struct CrewRecordOrigin: Codable, Equatable {
    var createdBy: String?
    var changedBy: String?
    var savedAt: Date?
}

nonisolated extension CrewRecordOrigin {
    init(_ ck: CKRecord) {
        self.init(createdBy: ck.creatorUserRecordID?.recordName, changedBy: ck.lastModifiedUserRecordID?.recordName,
                  savedAt: ck.modificationDate)
    }
}
