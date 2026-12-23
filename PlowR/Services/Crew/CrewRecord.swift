import Foundation

/// One record of a business's crew zone, as a plain value: its type, its
/// name and its fields. The crew sync maps it to and from iCloud; nothing
/// here knows about iCloud, so the format, the projector and its tests run
/// anywhere.
///
/// What goes in a crew record is decided in one place: the typed values in
/// `CrewRecords.swift`, written for the owner's side only by `CrewProjector`.
/// Money never does: no price, rate, tax, discount or payment is ever a field
/// (`CrewProjectorTests` pins every owner type's field names).
///
/// Every date in a record is a whole millisecond, as iCloud keeps it: set
/// here, the one place every record (owner and crew, built or fetched)
/// passes, so a record compares equal to iCloud's copy of it.
nonisolated struct CrewRecord: Equatable, Hashable {
    let type: String
    let name: String
    var fields: [String: CrewValue] {
        didSet { fields = Self.wholeMilliseconds(fields) }
    }

    init(type: String, name: String, fields: [String: CrewValue] = [:]) {
        self.type = type
        self.name = name
        self.fields = Self.wholeMilliseconds(fields)
    }

    /// The same record, whether a text list is empty or absent: which of
    /// the two iCloud gives back for an empty list is unverified, and both
    /// read as empty (`textList(_:)` callers default to `[]`).
    static func == (lhs: CrewRecord, rhs: CrewRecord) -> Bool {
        lhs.type == rhs.type && lhs.name == rhs.name && lhs.comparedFields == rhs.comparedFields
    }

    func hash(into hasher: inout Hasher) {
        hasher.combine(type)
        hasher.combine(name)
        hasher.combine(comparedFields)
    }

    /// Whether `other`, a copy that came back from iCloud, is this record:
    /// as `==`, except that two dates within a millisecond are the same.
    /// How iCloud turns a date into its milliseconds (from 1970 or from
    /// 2001) isn't known, and one way gives back a cut date a millisecond
    /// low. Only for comparing with iCloud's copy: not transitive, so never
    /// for sets, dictionaries or `CrewDiff`, which use `==`.
    func matchesServerCopy(_ other: CrewRecord) -> Bool {
        guard type == other.type, name == other.name else { return false }
        let mine = comparedFields, theirs = other.comparedFields
        guard mine.count == theirs.count else { return false }
        for (key, value) in mine {
            guard let copy = theirs[key], CrewValue.sameAsServerCopy(value, copy) else { return false }
        }
        return true
    }

    /// As `matchesServerCopy`, whatever the two are numbered: a report's
    /// `revision` says which version it is, not what it says.
    func saysTheSame(as other: CrewRecord) -> Bool {
        var mine = self, theirs = other
        mine.fields["revision"] = nil
        theirs.fields["revision"] = nil
        return mine.matchesServerCopy(theirs)
    }

    private var comparedFields: [String: CrewValue] {
        fields.filter { $0.value != .textList([]) }
    }

    private static func wholeMilliseconds(_ fields: [String: CrewValue]) -> [String: CrewValue] {
        guard fields.values.contains(where: { if case .date = $0 { true } else { false } }) else { return fields }
        return fields.mapValues { value in
            if case .date(let date) = value { return .date(CrewValue.wholeMilliseconds(date)) }
            return value
        }
    }

    init(type: CrewRecordType, name: String, fields: [String: CrewValue] = [:]) {
        self.init(type: type.rawValue, name: name, fields: fields)
    }

    /// The format the record was written in. A record without one is the
    /// first format; one that holds anything but a whole number is refused,
    /// never read as the first.
    func format() throws -> Int {
        switch fields[CrewFormat.field] {
        case nil: return 1
        case .whole(let format): return format
        case .some(let other): throw CrewDecodeError.unknownValue(field: CrewFormat.field, value: "\(other)")
        }
    }

    // MARK: Reading a field
    // A missing field, or one of another kind, reads as nil: the typed value
    // then uses its default (or refuses, for an ID it can't do without).

    func text(_ key: String) -> String? {
        if case .text(let value) = fields[key] { return value }
        return nil
    }

    func whole(_ key: String) -> Int? {
        if case .whole(let value) = fields[key] { return value }
        return nil
    }

    /// A decimal, or a whole number read as one.
    func decimal(_ key: String) -> Double? {
        switch fields[key] {
        case .decimal(let value): value
        case .whole(let value): Double(value)
        default: nil
        }
    }

    func bool(_ key: String) -> Bool? {
        if case .bool(let value) = fields[key] { return value }
        return nil
    }

    func date(_ key: String) -> Date? {
        if case .date(let value) = fields[key] { return value }
        return nil
    }

    func textList(_ key: String) -> [String]? {
        if case .textList(let value) = fields[key] { return value }
        return nil
    }
}

/// The kinds of value a crew record's field can hold. Closed on purpose:
/// each maps to one iCloud field type, and a file (a photo) is not a field.
nonisolated enum CrewValue: Equatable, Hashable {
    case text(String)
    case whole(Int)
    case decimal(Double)
    case bool(Bool)
    case date(Date)
    case textList([String])
}

extension CrewValue {
    /// `date` cut to the whole millisecond, as iCloud keeps a date. The
    /// hundredth of a millisecond added first keeps a date that is already
    /// whole (read back from iCloud, a little under in floating point) on
    /// its own millisecond, so cutting it again changes nothing.
    nonisolated static func wholeMilliseconds(_ date: Date) -> Date {
        let milliseconds = (date.timeIntervalSince1970 * 1000 + 0.01).rounded(.down)
        return Date(timeIntervalSince1970: milliseconds / 1000)
    }

    /// Equal, or two dates less than 1.5 ms apart (whole milliseconds at
    /// most one apart): `CrewRecord.matchesServerCopy` only.
    nonisolated static func sameAsServerCopy(_ lhs: CrewValue, _ rhs: CrewValue) -> Bool {
        if case .date(let left) = lhs, case .date(let right) = rhs {
            return abs(left.timeIntervalSince(right)) < 0.0015
        }
        return lhs == rhs
    }
}

/// The record types of the crew zone. The owner's devices write the first
/// five; a crew member writes the rest, each only their own.
nonisolated enum CrewRecordType: String, CaseIterable {
    case business = "CrewBusiness"
    case route = "CrewRoute"
    case stop = "CrewStop"
    case service = "CrewService"
    case receipt = "CrewReceipt"
    case run = "CrewRun"
    case stopReport = "CrewStopReport"
    case photo = "CrewPhoto"

    /// Written only by the business's own devices.
    static let ownerTypes: [CrewRecordType] = [.business, .route, .stop, .service, .receipt]

    /// The types `CrewProjector` writes, and so the only ones `CrewDiff`
    /// saves or deletes. Receipts are written one at a time as reports are
    /// imported, and crew types by crew: neither is ever projected.
    static let projectedTypes: Set<String> = [business.rawValue, route.rawValue, stop.rawValue, service.rawValue]

    /// The start of every record name of this type: `"<prefix>-<ID>"`. The
    /// business has one record, named just `business`.
    var namePrefix: String {
        switch self {
        case .business: "business"
        case .route: "route"
        case .stop: "stop"
        case .service: "service"
        case .receipt: "receipt"
        case .run: "run"
        case .stopReport: "report"
        case .photo: "photo"
        }
    }

    /// `"<prefix>-<id>"`.
    func name(_ id: String) -> String { "\(namePrefix)-\(id)" }

    /// The ID in a record name of this type, or nil if the name isn't one.
    func id(fromName name: String) -> String? {
        let prefix = namePrefix + "-"
        guard name.hasPrefix(prefix), name.count > prefix.count else { return nil }
        return String(name.dropFirst(prefix.count))
    }
}

/// The crew format's version. Every record carries it (`format`). A newer
/// PlowR that changes what a field means raises it; an older one that finds
/// a higher number never guesses at the record and asks for an update
/// (`CrewDecodeError.needsNewerPlowR`). Adding a field doesn't need a raise:
/// unknown fields are ignored.
nonisolated enum CrewFormat {
    static let field = "format"
    /// The format this build writes and reads.
    static let current = 1
}

/// Why a crew record couldn't be read as a typed value.
nonisolated enum CrewDecodeError: Error, Equatable {
    /// Written in a later format than this build knows: PlowR needs updating.
    case needsNewerPlowR(format: Int)
    /// Not a record of the expected type.
    case wrongType(String)
    /// A field the value can't do without (an ID) is missing or of another
    /// kind, or the record's name isn't one of its type's.
    case missingField(String)
    /// A field holds a value this format doesn't have (an unknown outcome).
    case unknownValue(field: String, value: String)
}

/// A typed crew record value: turns into a `CrewRecord` and back.
nonisolated protocol CrewRecordValue: Equatable {
    static var recordType: CrewRecordType { get }
    /// The record's name in the zone.
    var recordName: String { get }
    /// The fields, without `format` (`record` adds it).
    var fieldValues: [String: CrewValue] { get }
    /// From a record already checked for its type and format.
    init(checked record: CrewRecord) throws
}

nonisolated extension CrewRecordValue {
    var record: CrewRecord {
        var fields = fieldValues
        fields[CrewFormat.field] = .whole(CrewFormat.current)
        return CrewRecord(type: Self.recordType, name: recordName, fields: fields)
    }

    /// The typed value of `record`. Throws, never crashes: a record of a
    /// later format is `needsNewerPlowR`, a missing optional field takes its
    /// default and an unknown extra field is ignored.
    init(record: CrewRecord) throws {
        guard record.type == Self.recordType.rawValue else { throw CrewDecodeError.wrongType(record.type) }
        let format = try record.format()
        guard format <= CrewFormat.current else { throw CrewDecodeError.needsNewerPlowR(format: format) }
        try self.init(checked: record)
    }
}

nonisolated extension CrewRecord {
    /// A text field the value can't do without.
    func requiredText(_ key: String) throws -> String {
        guard let value = text(key), !value.isEmpty else { throw CrewDecodeError.missingField(key) }
        return value
    }
}
