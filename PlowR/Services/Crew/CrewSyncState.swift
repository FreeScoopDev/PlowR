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
    /// The crew's own records (runs, stop reports, photos) fetched and not
    /// imported yet, by name. Nothing reads them into the business's data
    /// in this version.
    var inbox: [String: CrewStoredRecord] = [:]
    /// The zone was deleted (Delete Everything or Stop Sharing on another
    /// device, or in iCloud's settings): nothing is published until crew
    /// sharing is turned on again, or the zone would come back.
    var stoppedAfterZoneDelete = false
    /// Owner records whose delete iCloud refused (not one it retries by
    /// itself): asked again at the next pass. They are no longer in `sent`.
    var pendingDeletes: Set<String> = []
    /// The owner asked for crew sharing to start on this device (Continue
    /// on What Helpers See) and the zone's save isn't confirmed yet. Only
    /// while it is set may this device make the zone.
    var setupRequested = false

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
        inbox = try container.decodeIfPresent([String: CrewStoredRecord].self, forKey: .inbox) ?? [:]
        stoppedAfterZoneDelete = try container.decodeIfPresent(Bool.self, forKey: .stoppedAfterZoneDelete) ?? false
        pendingDeletes = try container.decodeIfPresent(Set<String>.self, forKey: .pendingDeletes) ?? []
        setupRequested = try container.decodeIfPresent(Bool.self, forKey: .setupRequested) ?? false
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
    func load(for operatorID: String) -> CrewSyncState {
        guard let data = try? Data(contentsOf: stateFile(for: operatorID)),
              let state = try? JSONDecoder().decode(CrewSyncState.self, from: data) else { return CrewSyncState() }
        return state
    }

    func save(_ state: CrewSyncState, for operatorID: String) throws {
        try prepare(folder(for: operatorID))
        let data = try JSONEncoder().encode(state)
        try data.write(to: stateFile(for: operatorID),
                       options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
    }

    /// Keeps a fetched photo's picture (iCloud's file goes when the fetch
    /// ends). Returns where it was kept.
    @discardableResult
    func keepPhoto(from file: URL, named name: String, for operatorID: String) throws -> URL {
        let folder = photosFolder(for: operatorID)
        try prepare(folder)
        let destination = folder.appending(path: name)
        if fileManager.fileExists(atPath: destination.path) { try fileManager.removeItem(at: destination) }
        try fileManager.copyItem(at: file, to: destination)
        try fileManager.setAttributes([.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication],
                                      ofItemAtPath: destination.path)
        return destination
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
