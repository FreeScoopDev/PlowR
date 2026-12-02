import CryptoKit
import Foundation
import UniformTypeIdentifiers

/// A PlowR backup: one file, saved anywhere and loaded back (Settings →
/// Tools → Back Up to a File, Restore from a File). It's an Apple Archive
/// (LZFSE) of a few entries:
/// - `manifest.json`: the format, the PlowR that made it, when, under which
///   sign-in, how many records of each kind, whether photos are in it, and
///   a SHA-256 of every other entry, so a damaged file is caught before
///   anything is written.
/// - `records.json`: one list per model in `PlowRApp.models`, each record
///   an object with every stored property by its Swift name (BackupTables),
///   and each relationship as the other record's `id`.
/// - `photos/<id>`, `receipts/<id>` and `logo`: the pictures, as files.
///
/// The file isn't encrypted: it holds the client list, and Help says so.
/// Nothing in it is a preference, the route in progress, the sign-in or the
/// subscription.
nonisolated enum Backup {
    /// The format this PlowR writes and the newest it reads. A file with a
    /// higher one was made by a newer PlowR and is refused. A field added
    /// later (optional or defaulted, as CloudKit requires) doesn't change
    /// it: a missing key takes the model's default and an unknown key is
    /// ignored. A change that can't work that way raises it, with a
    /// converter from the old one.
    static let format = 1
    static let fileExtension = "plowrbackup"
    static let manifestEntry = "manifest.json"
    static let recordsEntry = "records.json"
    static let logoEntry = "logo"
    static let photosFolder = "photos"
    static let receiptsFolder = "receipts"

    /// "PlowR Backup 2026-11-30.plowrbackup", dated in the user's own time zone.
    static func fileName(on date: Date, calendar: Calendar = .current) -> String {
        let day = calendar.dateComponents([.year, .month, .day], from: date)
        let text = String(format: "%04d-%02d-%02d", day.year ?? 0, day.month ?? 0, day.day ?? 0)
        return "PlowR Backup \(text).\(fileExtension)"
    }

    /// Where PlowR keeps its own copies while it works: the backup being
    /// written, and a backup being read. Delete Account & Data and every
    /// launch remove the folder (AccountEraser.sharedFiles), with any
    /// `.plowrbackup` left at the top of the temporary folder.
    static let workFolderName = "PlowR Backup Work"

    static func workFolder(in temporary: URL = FileManager.default.temporaryDirectory) -> URL {
        temporary.appending(path: workFolderName, directoryHint: .isDirectory)
    }

    static func sha256(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    /// The entry a record's picture is kept in.
    static func entry(folder: String, id: UUID) -> String {
        folder == logoEntry ? logoEntry : "\(folder)/\(id.uuidString)"
    }

    /// What can go wrong, each said in one line.
    enum Problem: Error, Equatable {
        /// Made by a newer PlowR.
        case newerFormat
        /// Not a PlowR backup, or damaged: a checksum that doesn't match,
        /// a record that can't be read, a reference to a missing record.
        case damaged(String)
        case notEnoughSpace(needed: Int64)
        case cancelled
        case couldNotWrite
        /// The disk filled while a backup was read in.
        case diskFull
        /// A backup couldn't be read in, for another reason.
        case couldNotRead
        case couldNotSave
        /// The Keychain couldn't be read for this install's token (locked).
        case keychainLocked
        /// Start Fresh, but records arrived (from iCloud) since the choice.
        case noLongerEmpty
        /// Start Fresh, but nothing setup made here can be replaced by this backup.
        case nothingToStartFresh
        case routeRunning

        var message: String {
            switch self {
            case .newerFormat: "Made by a newer PlowR. Update PlowR, then try again."
            case .damaged: "This file isn't a PlowR backup, or it's damaged. Nothing was restored."
            case .notEnoughSpace(let needed):
                "Not enough free space: this needs about \(ByteCountFormatter.string(fromByteCount: needed, countStyle: .file)) free."
            case .cancelled: "Cancelled. Nothing was kept."
            case .couldNotWrite: "The backup couldn't be written. Try again."
            case .diskFull: "This phone ran out of space reading the backup, so nothing was restored. Free some space, then try again."
            case .keychainLocked: "Unlock your phone, then try again."
            case .nothingToStartFresh: "Nothing set up on this phone can be replaced by this backup, so nothing was changed. Use Keep Both instead."
            case .noLongerEmpty: "Records have arrived from iCloud since you chose Start Fresh, so nothing was changed. Choose the file again to add what's missing."
            case .couldNotRead: "The backup couldn't be read, so nothing was restored. Try again."
            case .couldNotSave: "The records couldn't be saved, so nothing was restored. Try again."
            case .routeRunning: "End the route first."
            }
        }
    }
}

extension UTType {
    /// A PlowR backup file (Info.plist's UTExportedTypeDeclarations): Files
    /// shows it as one, and Restore's file picker shows only these.
    nonisolated static let plowrBackup = UTType(exportedAs: "Scoops.PlowR.backup", conformingTo: .data)
}

// MARK: - The file's contents

/// What's said about the backup before anything changes, and checked
/// against what's in it.
nonisolated struct BackupManifest: Codable, Equatable, Sendable {
    var format: Int
    var appVersion: String
    var appBuild: String
    var madeAt: Date
    /// The sign-in the backup was made under.
    var operatorID: String
    /// Records of each model, by its name.
    var counts: [String: Int]
    var hasPhotos: Bool
    /// The SHA-256 (hex) of every entry but this one, by its path.
    var entries: [String: String]
    /// Photos and receipts that couldn't be read when it was made.
    var photosLeftOut: Int

    init(format: Int = Backup.format, appVersion: String, appBuild: String, madeAt: Date, operatorID: String,
         counts: [String: Int], hasPhotos: Bool, entries: [String: String], photosLeftOut: Int) {
        self.format = format
        self.appVersion = appVersion
        self.appBuild = appBuild
        self.madeAt = madeAt
        self.operatorID = operatorID
        self.counts = counts
        self.hasPhotos = hasPhotos
        self.entries = entries
        self.photosLeftOut = photosLeftOut
    }

    enum CodingKeys: String, CodingKey {
        case format, appVersion, appBuild, madeAt, operatorID, counts, hasPhotos, entries, photosLeftOut
    }

    /// A missing key takes its default; only `format` must be there.
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        format = try c.decode(Int.self, forKey: .format)
        appVersion = try c.decodeIfPresent(String.self, forKey: .appVersion) ?? ""
        appBuild = try c.decodeIfPresent(String.self, forKey: .appBuild) ?? ""
        madeAt = try c.decodeIfPresent(Date.self, forKey: .madeAt) ?? .distantPast
        operatorID = try c.decodeIfPresent(String.self, forKey: .operatorID) ?? ""
        counts = try c.decodeIfPresent([String: Int].self, forKey: .counts) ?? [:]
        hasPhotos = try c.decodeIfPresent(Bool.self, forKey: .hasPhotos) ?? false
        entries = try c.decodeIfPresent([String: String].self, forKey: .entries) ?? [:]
        photosLeftOut = try c.decodeIfPresent(Int.self, forKey: .photosLeftOut) ?? 0
    }

    static func encoded(_ manifest: BackupManifest) throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .prettyPrinted]
        encoder.dateEncodingStrategy = .iso8601
        return try encoder.encode(manifest)
    }

    /// The format alone is read first: a newer file is refused with the
    /// update message whatever else it changed.
    static func decoded(_ data: Data) throws -> BackupManifest {
        struct Format: Decodable { var format: Int }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        guard let format = try? decoder.decode(Format.self, from: data) else {
            throw Backup.Problem.damaged("manifest")
        }
        guard format.format <= Backup.format else { throw Backup.Problem.newerFormat }
        guard let manifest = try? decoder.decode(BackupManifest.self, from: data) else {
            throw Backup.Problem.damaged("manifest")
        }
        return manifest
    }
}

nonisolated extension Backup {
    typealias Manifest = BackupManifest

    /// records.json: each model's records by the model's name.
    typealias Record = [String: Value]
    typealias Records = [String: [Record]]

    static func encodedRecords(_ records: Records) throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        return try encoder.encode(records)
    }

    static func decodedRecords(_ data: Data) throws -> Records {
        do {
            return try JSONDecoder().decode(Records.self, from: data)
        } catch {
            throw Problem.damaged("records")
        }
    }

    /// One stored value in records.json. Numbers with a fraction and dates
    /// are written as text (Swift's shortest exact form), so money and times
    /// come back to the last bit: a JSON number would go through a
    /// conversion that needn't be exact.
    enum Value: Codable, Equatable, Sendable {
        case null
        case bool(Bool)
        case int(Int)
        case text(String)
        case list([Value])

        init(from decoder: Decoder) throws {
            let c = try decoder.singleValueContainer()
            if c.decodeNil() {
                self = .null
            } else if let value = try? c.decode(Bool.self) {
                self = .bool(value)
            } else if let value = try? c.decode(Int.self) {
                self = .int(value)
            } else if let value = try? c.decode(String.self) {
                self = .text(value)
            } else {
                self = .list(try c.decode([Value].self))
            }
        }

        func encode(to encoder: Encoder) throws {
            var c = encoder.singleValueContainer()
            switch self {
            case .null: try c.encodeNil()
            case .bool(let value): try c.encode(value)
            case .int(let value): try c.encode(value)
            case .text(let value): try c.encode(value)
            case .list(let value): try c.encode(value)
            }
        }
    }

    struct WrongValue: Error {}
}

/// A stored property's type, as it goes into records.json and back.
nonisolated protocol BackupStorable {
    var backupValue: Backup.Value { get }
    init(backupValue: Backup.Value) throws
}

nonisolated extension String: BackupStorable {
    var backupValue: Backup.Value { .text(self) }
    init(backupValue: Backup.Value) throws {
        guard case .text(let value) = backupValue else { throw Backup.WrongValue() }
        self = value
    }
}

nonisolated extension Int: BackupStorable {
    var backupValue: Backup.Value { .int(self) }
    init(backupValue: Backup.Value) throws {
        guard case .int(let value) = backupValue else { throw Backup.WrongValue() }
        self = value
    }
}

nonisolated extension Bool: BackupStorable {
    var backupValue: Backup.Value { .bool(self) }
    init(backupValue: Backup.Value) throws {
        guard case .bool(let value) = backupValue else { throw Backup.WrongValue() }
        self = value
    }
}

/// Written as text: `String(describing:)` is the shortest form that reads
/// back as the same Double, and `Double(_:)` reads it exactly.
nonisolated extension Double: BackupStorable {
    var backupValue: Backup.Value { .text(String(describing: self)) }
    init(backupValue: Backup.Value) throws {
        switch backupValue {
        case .text(let text):
            guard let value = Double(text) else { throw Backup.WrongValue() }
            self = value
        case .int(let value):
            self = Double(value)
        default:
            throw Backup.WrongValue()
        }
    }
}

/// Seconds since 2001 (Foundation's reference date), as exact text.
nonisolated extension Date: BackupStorable {
    var backupValue: Backup.Value { timeIntervalSinceReferenceDate.backupValue }
    init(backupValue: Backup.Value) throws {
        self.init(timeIntervalSinceReferenceDate: try Double(backupValue: backupValue))
    }
}

nonisolated extension Data: BackupStorable {
    var backupValue: Backup.Value { .text(base64EncodedString()) }
    init(backupValue: Backup.Value) throws {
        guard case .text(let text) = backupValue, let data = Data(base64Encoded: text) else { throw Backup.WrongValue() }
        self = data
    }
}

nonisolated extension UUID: BackupStorable {
    var backupValue: Backup.Value { .text(uuidString) }
    init(backupValue: Backup.Value) throws {
        guard case .text(let text) = backupValue, let id = UUID(uuidString: text) else { throw Backup.WrongValue() }
        self = id
    }
}

nonisolated extension Optional: BackupStorable where Wrapped: BackupStorable {
    var backupValue: Backup.Value { map(\.backupValue) ?? .null }
    init(backupValue: Backup.Value) throws {
        self = backupValue == .null ? nil : try Wrapped(backupValue: backupValue)
    }
}

nonisolated extension Array: BackupStorable where Element: BackupStorable {
    var backupValue: Backup.Value { .list(map(\.backupValue)) }
    init(backupValue: Backup.Value) throws {
        guard case .list(let items) = backupValue else { throw Backup.WrongValue() }
        self = try items.map { try Element(backupValue: $0) }
    }
}
