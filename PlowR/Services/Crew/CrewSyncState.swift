import Foundation

/// What `CrewSync` keeps between launches for one business on this device:
/// the sync engine's own saved state, the records last handed to it, the
/// last copy iCloud sent back of each (only its system fields), and the
/// crew's records fetched for the import that comes later.
///
/// Kept in a file, never in the SwiftData store: the store syncs to the
/// app's own iCloud container and this must not.
nonisolated struct CrewSyncState: Codable, Equatable {
    /// `CKSyncEngine`'s state, as it last gave it.
    var engineState: Data?
    /// iCloud confirmed the `PlowRCrew` zone was saved.
    var zoneSaved = false
    /// The owner records last handed to the engine, by name: what
    /// `CrewDiff` compares the projector's records with.
    var sent: [String: CrewStoredRecord] = [:]
    /// The system fields of iCloud's last copy of each owner record, by
    /// name, to re-save it from (`CrewCloudRecord.ckRecord(from:base:)`).
    var serverFields: [String: Data] = [:]
    /// The crew's own records (runs, stop reports, photos) fetched, by name.
    /// A report leaves once its job is saved (`CrewImporter`), a photo once it
    /// is with it (`CrewPhotoImporter`); one that can't be yet stays, and
    /// `CrewSync.heldReports` or `heldPhotos` says why.
    var inbox: [String: CrewInboxRecord] = [:]
    /// The crew's records this PlowR couldn't read, by name: listed, and
    /// fetched again (`CrewSync.readAgain`), since iCloud's change token has
    /// moved past them and they aren't offered twice.
    var unread: [String: CrewUnreadRecord] = [:]
    /// The zone was deleted (Delete Everything or Stop Sharing on another
    /// device, or in iCloud's settings): nothing is published until the
    /// owner starts sharing again, or the zone would come back.
    var stoppedAfterZoneDelete = false
    /// Owner records whose delete iCloud refused (not one it retries by
    /// itself): asked again at the next pass. They are no longer in `sent`.
    var pendingDeletes: Set<String> = []
    /// The owner asked for crew sharing to start on this device (Continue
    /// on What Helpers See) and the zone's save isn't confirmed yet. Only
    /// while it is set may this device make the zone.
    var setupRequested = false
    /// The name last seen on the share for each iCloud ID, so a helper who is
    /// gone keeps theirs.
    var names: [String: String] = [:]
    /// How many times in a row a report's job, or a photo, couldn't be saved,
    /// by name.
    var importFailures: [String: Int] = [:]
    /// The photos taken into the records here, by name, until iCloud's copy is
    /// gone: one the owner has deleted since doesn't come back with it.
    var photosTaken: Set<String> = []
    /// What the business has answered to each report, and which photos the
    /// owner has deleted, by the report's or photo's name. Never in `sent`.
    var receipts: [String: CrewKeptReceipt] = [:]
    /// What the owner is deleting, by name, until the records are seen not to
    /// have it (`CrewRemovals`).
    var removals: [String: CrewRemoval] = [:]
    /// When what was made of a report, a photo, or a delete of either was last
    /// saved here, or first seen here if another device saved it, by the
    /// report's or photo's name (`CrewCleanup`).
    var savedHere: [String: Date] = [:]
    /// The crew's records, and receipts, being deleted from iCloud
    /// (`CrewCleanup`): written down before the engine is told. Apart from
    /// `pendingDeletes`, which are the business's own and are asked again.
    var crewDeletes: Set<String> = []
    /// What is still of use of the runs that have left iCloud, by run ID.
    var runsGone: [String: CrewRunGone] = [:]
    /// Who has joined, as the share last said; nil: not heard yet.
    var joined: [CrewPerson]?
    /// Who left the crew by themselves, until the owner dismisses it.
    var left: [CrewPerson] = []
    /// The last run of each person whose runs have left iCloud, by iCloud ID.
    var lastRuns: [String: CrewLastRun] = [:]
    /// The runs here, by record name, from a zone that is gone.
    var runsOver: Set<String> = []
    /// iCloud has begun to hand over changes and hasn't come to the end: a
    /// report can be here before the receipt that says the owner deleted its
    /// job, which was written after it.
    var isFetchPartial = false

    /// The records last sent, as crew records.
    var sentRecords: [CrewRecord] { sent.values.map(\.record) }
}

/// Read field by field, each missing one at its default: a file written
/// before a field was added keeps everything else (whether the zone was
/// confirmed, whether publishing stopped after a zone delete).
extension CrewSyncState {
    nonisolated init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        engineState = try container.decodeIfPresent(Data.self, forKey: .engineState)
        zoneSaved = try container.decodeIfPresent(Bool.self, forKey: .zoneSaved) ?? false
        sent = try container.decodeIfPresent([String: CrewStoredRecord].self, forKey: .sent) ?? [:]
        serverFields = try container.decodeIfPresent([String: Data].self, forKey: .serverFields) ?? [:]
        inbox = try container.decodeIfPresent([String: CrewInboxRecord].self, forKey: .inbox) ?? [:]
        unread = try container.decodeIfPresent([String: CrewUnreadRecord].self, forKey: .unread) ?? [:]
        stoppedAfterZoneDelete = try container.decodeIfPresent(Bool.self, forKey: .stoppedAfterZoneDelete) ?? false
        pendingDeletes = try container.decodeIfPresent(Set<String>.self, forKey: .pendingDeletes) ?? []
        setupRequested = try container.decodeIfPresent(Bool.self, forKey: .setupRequested) ?? false
        names = try container.decodeIfPresent([String: String].self, forKey: .names) ?? [:]
        importFailures = try container.decodeIfPresent([String: Int].self, forKey: .importFailures) ?? [:]
        photosTaken = try container.decodeIfPresent(Set<String>.self, forKey: .photosTaken) ?? []
        receipts = try container.decodeIfPresent([String: CrewKeptReceipt].self, forKey: .receipts) ?? [:]
        removals = try container.decodeIfPresent([String: CrewRemoval].self, forKey: .removals) ?? [:]
        savedHere = try container.decodeIfPresent([String: Date].self, forKey: .savedHere) ?? [:]
        crewDeletes = try container.decodeIfPresent(Set<String>.self, forKey: .crewDeletes) ?? []
        runsGone = try container.decodeIfPresent([String: CrewRunGone].self, forKey: .runsGone) ?? [:]
        joined = try container.decodeIfPresent([CrewPerson].self, forKey: .joined)
        left = try container.decodeIfPresent([CrewPerson].self, forKey: .left) ?? []
        lastRuns = try container.decodeIfPresent([String: CrewLastRun].self, forKey: .lastRuns) ?? [:]
        runsOver = try container.decodeIfPresent(Set<String>.self, forKey: .runsOver) ?? []
        isFetchPartial = try container.decodeIfPresent(Bool.self, forKey: .isFetchPartial) ?? false
    }
}

/// What a report that comes after its run was deleted from iCloud needs of it:
/// the day a stop counts for is its run's (`ServiceLog.matchDay`), and the route
/// may be called something else by now, or be gone.
nonisolated struct CrewRunGone: Codable, Equatable {
    var startedAt: Date
    var routeName: String
    var goneAt: Date

    /// A phone may be put away for the season with a job on it.
    static let keptFor: TimeInterval = 365 * 86_400

    func run(id: String) -> CrewRun {
        CrewRun(runID: id, routeID: "", routeName: routeName, memberID: "", memberName: "", startedAt: startedAt, updatedAt: startedAt)
    }
}

/// A `CrewRecord` as it is kept in the state file.
nonisolated struct CrewStoredRecord: Codable, Equatable {
    var type: String
    var name: String
    var fields: [String: CrewStoredValue]

    init(_ record: CrewRecord) {
        type = record.type
        name = record.name
        fields = record.fields.mapValues { CrewStoredValue($0) }
    }

    var record: CrewRecord {
        CrewRecord(type: type, name: name, fields: fields.mapValues(\.value))
    }
}

/// A crew member's record as the inbox keeps it, with what iCloud says of it.
/// In the file the two are side by side, so an inbox from before the origin
/// was kept still reads, with none.
nonisolated struct CrewInboxRecord: Codable, Equatable {
    var stored: CrewStoredRecord
    var origin: CrewRecordOrigin

    init(_ record: CrewRecord, origin: CrewRecordOrigin) {
        stored = CrewStoredRecord(record)
        self.origin = origin
    }

    init(from decoder: any Decoder) throws {
        stored = try CrewStoredRecord(from: decoder)
        origin = try CrewRecordOrigin(from: decoder)
    }

    func encode(to encoder: any Encoder) throws {
        try stored.encode(to: encoder)
        try origin.encode(to: encoder)
    }

    var record: CrewRecord { stored.record }
}

/// A crew member's record that is in iCloud and couldn't be kept here.
nonisolated struct CrewUnreadRecord: Codable, Equatable {
    enum Reason: String, Codable {
        /// Written in a later format: a newer PlowR reads it.
        case newerFormat
        /// It holds a value this PlowR doesn't have (an outcome).
        case unknownValue
        /// Something it can't do without is missing.
        case incomplete
        /// The photo is there and its picture couldn't be copied.
        case noPicture
        /// The picture is here and can't be read as one.
        case badPicture

        var isOfPicture: Bool { self == .noPicture || self == .badPicture }
    }

    var type: String
    var name: String
    var reason: Reason
    /// The build that couldn't read it: another one may.
    var build: String
    /// A photo's report, if it says.
    var report: String?
    /// It was fetched again, and still couldn't be read.
    var isReadAgain: Bool?
    /// Who made it and when it was saved, of a report: all there is to say of it.
    var origin: CrewRecordOrigin?
    /// A report's version, if it says.
    var revision: Int?

    /// The owner dismissed it while an earlier version of the report waits here
    /// for something else: no longer listed, and its receipt is written once
    /// that one has gone, or the receipt would answer for it too.
    var isDismissed: Bool?

    /// A report without what every report has, in a format this PlowR knows: a
    /// newer one won't read it either.
    var isBrokenReport: Bool { type == CrewRecordType.stopReport.rawValue && reason == .incomplete }

    /// Whether to fetch it again in `build`. A picture may copy the next time,
    /// and one that can't be read may have been damaged on its way, once;
    /// anything else reads the same until PlowR is another build.
    func isWorthReading(in build: String) -> Bool {
        reason == .noPicture || reason == .badPicture && isReadAgain != true || self.build != build
    }
}

nonisolated extension CrewUnreadRecord.Reason {
    init(_ error: any Error) {
        self = switch error as? CrewDecodeError {
        case .needsNewerPlowR: .newerFormat
        case .unknownValue: .unknownValue
        case .missingField, .wrongType: .incomplete
        case nil: .noPicture
        }
    }
}

/// A `CrewValue` as it is kept in the state file.
nonisolated enum CrewStoredValue: Codable, Equatable {
    case text(String)
    case whole(Int)
    case decimal(Double)
    case bool(Bool)
    case date(Date)
    case textList([String])

    init(_ value: CrewValue) {
        switch value {
        case .text(let text): self = .text(text)
        case .whole(let whole): self = .whole(whole)
        case .decimal(let decimal): self = .decimal(decimal)
        case .bool(let bool): self = .bool(bool)
        case .date(let date): self = .date(date)
        case .textList(let list): self = .textList(list)
        }
    }

    var value: CrewValue {
        switch self {
        case .text(let text): .text(text)
        case .whole(let whole): .whole(whole)
        case .decimal(let decimal): .decimal(decimal)
        case .bool(let bool): .bool(bool)
        case .date(let date): .date(date)
        case .textList(let list): .textList(list)
        }
    }
}

/// Where `CrewSyncState` lives: one folder for crew sharing on this device,
/// in it one folder per business (named by a hash of its ID, never the ID),
/// holding `state.json` and the crew's fetched photos. Data protected
/// (readable after the first unlock, for a sync in the background), and
/// left out of device backups: the engine's state belongs to this install.
nonisolated struct CrewSyncFiles {
    /// The folder for every business.
    let root: URL
    var fileManager: FileManager = .default

    /// The app's: Application Support/CrewSync.
    static var app: CrewSyncFiles {
        let support = (try? FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask,
                                                     appropriateFor: nil, create: true))
            ?? FileManager.default.temporaryDirectory
        return CrewSyncFiles(root: support.appending(path: "CrewSync", directoryHint: .isDirectory))
    }

    func folder(for operatorID: String) -> URL {
        root.appending(path: CrewBusiness.id(for: operatorID), directoryHint: .isDirectory)
    }

    func stateFile(for operatorID: String) -> URL {
        folder(for: operatorID).appending(path: "state.json")
    }

    func photosFolder(for operatorID: String) -> URL {
        folder(for: operatorID).appending(path: "photos", directoryHint: .isDirectory)
    }

    /// Whether any business has state here.
    var hasAny: Bool {
        let folders = (try? fileManager.contentsOfDirectory(at: root, includingPropertiesForKeys: nil)) ?? []
        return !folders.isEmpty
    }

    /// The business's state, or a fresh one when there is none or it can't
    /// be read (the engine then fetches everything again, which is safe).
    func load(for operatorID: String) -> CrewSyncState { read(for: operatorID).state }

    enum Found { case state, nothing, unreadable }

    /// As `load`, with whether a file is there and can't be read (damaged, or
    /// written by a newer PlowR), now or before a new one took its place; and
    /// what was found this time.
    func read(for operatorID: String) -> (state: CrewSyncState, isUnreadable: Bool, found: Found) {
        do {
            let data = try Data(contentsOf: stateFile(for: operatorID))
            return (try JSONDecoder().decode(CrewSyncState.self, from: data), !statesSetAside(for: operatorID).isEmpty, .state)
        } catch CocoaError.fileReadNoSuchFile {
            return (CrewSyncState(), !statesSetAside(for: operatorID).isEmpty, .nothing)
        } catch {
            return (CrewSyncState(), true, .unreadable)
        }
    }

    func save(_ state: CrewSyncState, for operatorID: String) throws {
        try prepare(folder(for: operatorID))
        let data = try JSONEncoder().encode(state)
        try data.write(to: stateFile(for: operatorID),
                       options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
    }

    /// Moves a state that can't be read out of the way of a new one, beside it:
    /// it may be all that names the pictures here.
    func setStateAside(for operatorID: String) throws {
        let file = stateFile(for: operatorID)
        guard fileManager.fileExists(atPath: file.path) else { return }
        let aside = folder(for: operatorID).appending(path: Self.asidePrefix + UUID().uuidString + ".json")
        try fileManager.moveItem(at: file, to: aside)
    }

    private static let asidePrefix = "state-unreadable-"

    private func statesSetAside(for operatorID: String) -> [String] {
        ((try? fileManager.contentsOfDirectory(atPath: folder(for: operatorID).path)) ?? []).filter { $0.hasPrefix(Self.asidePrefix) }
    }

    /// Those that can be read by now.
    func readStatesSetAside(for operatorID: String) -> [CrewSyncState] {
        statesSetAside(for: operatorID).compactMap { name in
            (try? Data(contentsOf: folder(for: operatorID).appending(path: name))).flatMap { try? JSONDecoder().decode(CrewSyncState.self, from: $0) }
        }
    }

    /// Everything it named has come again.
    func removeStatesSetAside(for operatorID: String) {
        for name in statesSetAside(for: operatorID) { try? fileManager.removeItem(at: folder(for: operatorID).appending(path: name)) }
    }

    /// Keeps a fetched photo's picture (iCloud's file goes when the fetch
    /// ends). Returns where it was kept. One kept before stays until the new
    /// one is whole.
    @discardableResult
    func keepPhoto(from file: URL, named name: String, for operatorID: String) throws -> URL {
        let folder = photosFolder(for: operatorID)
        try prepare(folder)
        let destination = folder.appending(path: name), copy = folder.appending(path: name + ".new")
        if fileManager.fileExists(atPath: copy.path) { try fileManager.removeItem(at: copy) }
        do {
            try fileManager.copyItem(at: file, to: copy)
            try fileManager.setAttributes([.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication],
                                          ofItemAtPath: copy.path)
            if fileManager.fileExists(atPath: destination.path) { try fileManager.removeItem(at: destination) }
            try fileManager.moveItem(at: copy, to: destination)
        } catch {
            try? fileManager.removeItem(at: copy)
            throw error
        }
        return destination
    }

    /// The names of the files in the photos folder.
    func photoNames(for operatorID: String) -> [String] {
        (try? fileManager.contentsOfDirectory(atPath: photosFolder(for: operatorID).path)) ?? []
    }

    func removePhoto(named name: String, for operatorID: String) {
        try? fileManager.removeItem(at: photosFolder(for: operatorID).appending(path: name))
    }

    /// Everything crew sharing keeps on this device, for every business.
    func eraseAll() throws {
        guard fileManager.fileExists(atPath: root.path) else { return }
        try fileManager.removeItem(at: root)
    }

    private func prepare(_ folder: URL) throws {
        guard !fileManager.fileExists(atPath: folder.path) else { return }
        try fileManager.createDirectory(at: folder, withIntermediateDirectories: true,
                                        attributes: [.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication])
        var root = self.root
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try? root.setResourceValues(values)
    }
}
