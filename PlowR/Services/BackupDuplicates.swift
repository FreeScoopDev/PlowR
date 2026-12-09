import Foundation
import SwiftData

/// iCloud can't make `id` unique, so a restored record and the same record
/// arriving from iCloud would both stay. A restore keeps a list of the
/// objects it inserted in a file in Application Support (BackupLedger;
/// Delete Account & Data removes it) for 30 days, and `sweep` deletes a
/// restored object when another object of its model with the same `id`,
/// one that didn't come from a restore here, is there.
///
/// Parents go first. Before a restored parent goes, every child of it that
/// has no same-id twin (a payment recorded after the restore, a restored
/// payment iCloud had lost) moves to the copy that's kept, cascaded and
/// nullified children alike; only children with a twin go with the
/// cascade, or (a contract, whose client is nullified) are swept as
/// duplicates in their own turn. Nothing else is ever deleted, and with no
/// restore in the last 30 days it does nothing. It runs after every
/// restore, and where ServiceLog.mergeDuplicates does (launch, and when
/// iCloud brings changes).
///
/// Two devices restoring the same file before either's upload arrived
/// would each find the other's copies and delete their own, and both
/// deletes would sync. So each restore leaves a marker in iCloud's
/// key-value storage, and a device that knows of another's restore of the
/// business deletes only when the rule there says it's the one to
/// (BackupMarkers.mayDelete): for any two, at most one deletes, and the
/// other's copies stay.
nonisolated enum BackupDuplicates {
    static let keptFor: TimeInterval = 30 * 24 * 60 * 60

    /// An identifier as text that's the same however it was got: a decoded
    /// `PersistentIdentifier` equals the live one but needn't hash the
    /// same, so a set of them can miss.
    static func key(_ id: PersistentIdentifier) -> String? {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        return (try? encoder.encode(id)).flatMap { String(bytes: $0, encoding: .utf8) }
    }

    /// Deletes restored copies of records that are here from elsewhere too.
    /// Returns how many objects it deleted itself (not their cascades).
    @discardableResult
    static func sweep(in context: ModelContext, ledger: BackupLedger = .app, now: Date = .now) -> Int {
        guard let list = ledger.list(now: now) else {
            // No list at all (a reinstall keeps the Keychain's token, not the
            // file), not just one unreadable before the first unlock: this
            // install won't sweep that restore again, so its marker mustn't
            // hold another device back.
            if !FileManager.default.fileExists(atPath: ledger.file.path), case .found(let token) = ledger.tokens.read() {
                ledger.markers.set(nil, forKey: BackupMarkers.key(token: token))
            }
            return 0
        }
        // Fresh from iCloud before deciding: another device's restore of
        // this business may have arrived since.
        ledger.markers.synchronize()
        let others = BackupMarkers.others(in: ledger.markers, operatorID: list.operatorID, token: list.token, now: now)
        // Tells the others this device knows of their restores, whatever
        // happens next: a device that has restored first waits for it.
        BackupMarkers.update(list, in: ledger.markers) {
            $0.seen = Array(Set($0.seen ?? []).union(others.map(\.token))).sorted()
        }
        guard !list.ids.isEmpty else { return 0 }
        guard BackupMarkers.mayDelete(firstRestoredAt: list.firstRestoredAt, latestRestoredAt: list.restoredAt,
                                      token: list.token, others: others, now: now) else {
            return 0
        }
        var claimed = false
        let restored = Set(list.ids)
        let isRestored: (PersistentIdentifier) -> Bool = { id in key(id).map { restored.contains($0) } ?? false }
        let tables = Backup.tables
        var removed = 0
        for table in tables {
            do {
                let pairs = try table.duplicates(in: context, isRestored: isRestored)
                guard !pairs.isEmpty else { continue }
                var keepFor: [PersistentIdentifier: any PersistentModel] = [:]
                for pair in pairs { keepFor[pair.remove.persistentModelID] = pair.keep }
                // Children without a twin move to the kept copy first.
                for child in tables where child.parentModels.values.contains(table.name) {
                    try child.adopt(childrenOf: keepFor, parentModel: table.name, in: context)
                }
                // Said before the first delete: a device that hadn't heard of
                // this one (and so deleted unasked) is never answered by
                // the other deleting too.
                if !claimed {
                    BackupMarkers.update(list, in: ledger.markers) { $0.deletingSince = now }
                    claimed = true
                }
                for pair in pairs { delete(pair.remove, from: context) }
                // Saved before the children are looked at: a parent's
                // delete reaches its cascaded children on save.
                try context.save()
                removed += pairs.count
            } catch {
                context.rollback()
                return removed
            }
        }
        return removed
    }

    private static func delete<M: PersistentModel>(_ model: M, from context: ModelContext) {
        context.delete(model)
    }
}

/// What a device keeps about its own restores: the list of objects they
/// inserted, with the business, this install's token and when, as one
/// file in Application Support (not preferences: a few seasons' records
/// are megabytes of identifiers).
nonisolated struct BackupRestoredList: Codable, Equatable, Sendable {
    var operatorID: String
    /// This install's token (BackupMarkers.token), as in its marker.
    var token: String
    /// The first restore of these 30 days: the order between devices
    /// (BackupMarkers.mayDelete) doesn't move when this one restores again.
    var firstRestoredAt: Date
    /// The latest restore: the list lasts 30 days from it.
    var restoredAt: Date
    /// When the backup restored last was made (for the marker).
    var madeAt: Date
    /// BackupDuplicates.key of every object restores inserted.
    var ids: [String]
}

/// Where the restore's bookkeeping lives: the list file, this install's
/// token (in the Keychain, so it outlives a wipe of preferences or a
/// reinstall), and iCloud's key-value storage for the markers. Tests pass a
/// file and in-memory stores of their own; nothing under tests reaches the
/// Keychain or iCloud (BackupMarkers.appStore, appTokens).
nonisolated struct BackupLedger: Sendable {
    var file: URL
    var tokens: any BackupTokenStore
    var markers: any BackupMarkerStore

    static let fileName = "PlowR Restored Records.json"
    static var appFile: URL { URL.applicationSupportDirectory.appending(path: fileName) }
    static var app: BackupLedger {
        BackupLedger(file: appFile, tokens: BackupMarkers.appTokens, markers: BackupMarkers.appStore)
    }

    /// This install's restores of the last 30 days; nil (and the file
    /// removed) after that, or when there was none.
    func list(now: Date) -> BackupRestoredList? {
        guard let data = try? Data(contentsOf: file) else { return nil }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        guard let list = try? decoder.decode(BackupRestoredList.self, from: data),
              now.timeIntervalSince(list.restoredAt) < BackupDuplicates.keptFor else {
            try? FileManager.default.removeItem(at: file)
            return nil
        }
        return list
    }

    /// The list as a restore at `now` for `operatorID` starts it: the
    /// earlier one's ids and first time if it's still current and for the
    /// same business, otherwise a new one. Nil when this install's token
    /// can't be read or made (the Keychain refused).
    func starting(operatorID: String, now: Date) -> BackupRestoredList? {
        guard let token = BackupMarkers.token(in: tokens) else { return nil }
        if var list = list(now: now), list.operatorID == operatorID, list.token == token {
            list.restoredAt = now
            return list
        }
        return BackupRestoredList(operatorID: operatorID, token: token, firstRestoredAt: now, restoredAt: now,
                                  madeAt: .distantPast, ids: [])
    }

    /// The list file as it is now, to put back (`restore(_:)`).
    func saved() -> Data? { try? Data(contentsOf: file) }

    /// Puts the list file back as `saved()` found it (none: removed).
    func restore(_ saved: Data?) {
        if let saved { try? saved.write(to: file, options: .atomic) } else { try? FileManager.default.removeItem(at: file) }
    }

    /// Writes the list, whole.
    func write(_ list: BackupRestoredList) throws {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try encoder.encode(list).write(to: file, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
    }
}

// MARK: - This install's token

/// Where this install's token is kept: the Keychain, or a stand-in for tests.
nonisolated protocol BackupTokenStore: Sendable {
    func read() -> KeychainItem.Read
    /// Whether it was written.
    func save(_ token: String) -> Bool
    func delete()
}

/// The Keychain: a generic password on this device only (not iCloud
/// Keychain), readable after the first unlock.
nonisolated struct KeychainTokenStore: BackupTokenStore {
    private let item = KeychainItem(account: "backupInstallToken", afterFirstUnlock: true)

    func read() -> KeychainItem.Read { item.read() }
    func save(_ token: String) -> Bool { item.save(token) }
    func delete() { item.delete() }
}

/// In memory: the app's under tests, and tests' own.
nonisolated final class MemoryTokenStore: BackupTokenStore, @unchecked Sendable {
    private let lock = NSLock()
    private var token: String?

    init(_ token: String? = nil) { self.token = token }

    func read() -> KeychainItem.Read { lock.withLock { token.map { .found($0) } ?? .missing } }
    func save(_ token: String) -> Bool { lock.withLock { self.token = token }; return true }
    func delete() { lock.withLock { token = nil } }
}

// MARK: - The marker in iCloud

/// iCloud's key-value storage, or a stand-in for tests.
nonisolated protocol BackupMarkerStore: AnyObject, Sendable {
    /// Asks for what iCloud has; returns at once (iCloud answers later).
    func synchronize()
    func data(forKey key: String) -> Data?
    /// nil removes the key.
    func set(_ data: Data?, forKey key: String)
    var keys: [String] { get }
}

/// The app's iCloud key-value storage (entitlement
/// `com.apple.developer.ubiquity-kvstore-identifier`).
nonisolated final class ICloudMarkerStore: BackupMarkerStore, @unchecked Sendable {
    private let store = NSUbiquitousKeyValueStore.default

    func synchronize() { store.synchronize() }
    func data(forKey key: String) -> Data? { store.data(forKey: key) }
    func set(_ data: Data?, forKey key: String) {
        if let data { store.set(data, forKey: key) } else { store.removeObject(forKey: key) }
        store.synchronize()
    }
    var keys: [String] { Array(store.dictionaryRepresentation.keys) }
}

/// An in-memory store: the app's under tests, and tests' own.
nonisolated final class MemoryMarkerStore: BackupMarkerStore, @unchecked Sendable {
    private let lock = NSLock()
    private var values: [String: Data] = [:]

    init() {}

    func synchronize() {}
    func data(forKey key: String) -> Data? { lock.withLock { values[key] } }
    func set(_ data: Data?, forKey key: String) { lock.withLock { values[key] = data } }
    var keys: [String] { lock.withLock { Array(values.keys) } }
}

/// One device's restore of one business, as other devices see it.
nonisolated struct BackupRestoreMarker: Codable, Equatable, Sendable {
    var operatorID: String
    /// The install that restored (BackupMarkers.token).
    var token: String
    /// Its first restore of these 30 days.
    var firstRestoredAt: Date
    /// Its latest restore.
    var restoredAt: Date
    /// When the backup it restored was made.
    var madeAt: Date
    /// The other installs whose markers for this business it has read.
    var seen: [String]?
    /// When it last deleted restored copies (written just before): a
    /// device that deleted without knowing of this one's. It holds the
    /// first restorer back only for `settleTime` after.
    var deletingSince: Date?
}

/// The shared marker (Joe, 2026-12-02): every restore writes one under
/// `backupRestore.<this install's token>`, and
/// - Restore refuses while another install's restore of this business is
///   under a day old (`restoredElsewhere`): its records are on their way.
/// - The sweep (`mayDelete`): with no other install's restore of this
///   business in the 30 days, it deletes only once this install's first
///   restore is `settleTime` old, so another device's marker has had a day
///   to arrive. With others, only the install that restored first may
///   delete, and only once every other has said it knows of that one
///   (`seen`) and none has deleted on its own in the last `settleTime`
///   (`deletingSince`). A later install always keeps its copies. So of any
///   two, at most one deletes, also when only one of them has the other's
///   marker yet: the one without it deletes (after a day), and the one with
///   it keeps. What remains: two installs that each sweep a day or more
///   after restoring while neither has yet had the other's marker, though
///   each has the other's records, both delete.
/// - The token is in the Keychain, so a wipe of preferences or a reinstall
///   keeps it: the install's own marker is never taken for another's.
/// Delete Everything removes every PlowR marker and the token (`eraseAll`);
/// Remove from This Device removes this install's own (`eraseOwn`).
nonisolated enum BackupMarkers {
    static let prefix = "backupRestore."
    /// A day: how long the gate makes another device wait after a restore,
    /// how old a restore must be before a device that knows of no other
    /// deletes, and how long a blind delete holds the first restorer back.
    static let settleTime: TimeInterval = 24 * 60 * 60

    /// iCloud's store in the app; under tests (and a launch kept off iCloud), memory only.
    static let appStore: any BackupMarkerStore = PlowRApp.skipsCloudKit ? MemoryMarkerStore() : ICloudMarkerStore()
    /// The Keychain in the app; under tests, memory only.
    static let appTokens: any BackupTokenStore = PlowRApp.isRunningUnderTests ? MemoryTokenStore() : KeychainTokenStore()

    static func key(token: String) -> String { prefix + token }

    /// This install's random token, made the first time it's asked for.
    /// Nil when the Keychain can't be read (locked) or won't keep a new one:
    /// a token made up then would be taken for another device's.
    static func token(in tokens: any BackupTokenStore) -> String? {
        switch tokens.read() {
        case .found(let token): return token
        case .unreadable: return nil
        case .missing:
            let token = UUID().uuidString
            guard tokens.save(token), tokens.read() == .found(token) else { return nil }
            return token
        }
    }

    static func encoded(_ marker: BackupRestoreMarker) -> Data? {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.sortedKeys]
        return try? encoder.encode(marker)
    }

    static func decoded(_ data: Data) -> BackupRestoreMarker? {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return try? decoder.decode(BackupRestoreMarker.self, from: data)
    }

    static func all(in store: any BackupMarkerStore) -> [BackupRestoreMarker] {
        store.keys.filter { $0.hasPrefix(prefix) }.compactMap { store.data(forKey: $0).flatMap(decoded) }
    }

    /// Other installs' restores of `operatorID` in the last 30 days.
    static func others(in store: any BackupMarkerStore, operatorID: String, token: String,
                       now: Date) -> [BackupRestoreMarker] {
        all(in: store).filter {
            $0.operatorID == operatorID && $0.token != token
                && now.timeIntervalSince($0.restoredAt) < BackupDuplicates.keptFor
        }
    }

    /// When another install restored this business, if that was under a
    /// day ago (the latest such).
    static func restoredElsewhere(_ others: [BackupRestoreMarker], now: Date) -> Date? {
        others.map(\.restoredAt).filter { now.timeIntervalSince($0) < settleTime }.max()
    }

    /// `restoredElsewhere` read fresh from the ledger's store. This
    /// install's own markers never count: the token's, and the list's.
    static func restoredElsewhere(_ ledger: BackupLedger, operatorID: String, now: Date) -> Date? {
        ledger.markers.synchronize()
        let mine = Set([token(in: ledger.tokens), ledger.list(now: now)?.token].compactMap { $0 })
        let elsewhere = all(in: ledger.markers).filter {
            $0.operatorID == operatorID && !mine.contains($0.token)
                && now.timeIntervalSince($0.restoredAt) < BackupDuplicates.keptFor
        }
        return restoredElsewhere(elsewhere, now: now)
    }

    /// Whether this install may delete its restored copies: no other
    /// install has restored this business in the 30 days and its own first
    /// restore is a day old; or this one restored first (earlier first
    /// restore, the smaller token on a tie; every install works it out the
    /// same way), every other knows it, and none has deleted in the last day.
    /// The age is the latest restore's (its copies need the day too); who
    /// restored first goes by the first.
    static func mayDelete(firstRestoredAt: Date, latestRestoredAt: Date? = nil, token: String,
                          others: [BackupRestoreMarker], now: Date) -> Bool {
        guard !others.isEmpty else {
            return now.timeIntervalSince(latestRestoredAt ?? firstRestoredAt) >= settleTime
        }
        return others.allSatisfy { other in
            (firstRestoredAt, token) < (other.firstRestoredAt, other.token)
                && (other.seen ?? []).contains(token)
                && (other.deletingSince.map { now.timeIntervalSince($0) >= settleTime } ?? true)
        }
    }

    /// Changes this install's marker (made again from `list` if it's gone),
    /// writing it only if it changed.
    static func update(_ list: BackupRestoredList, in store: any BackupMarkerStore,
                       _ change: (inout BackupRestoreMarker) -> Void) {
        let key = key(token: list.token)
        let current = store.data(forKey: key).flatMap(decoded)
        var marker = current ?? BackupRestoreMarker(operatorID: list.operatorID, token: list.token,
                                                    firstRestoredAt: list.firstRestoredAt,
                                                    restoredAt: list.restoredAt, madeAt: list.madeAt)
        change(&marker)
        if marker != current { store.set(encoded(marker), forKey: key) }
    }

    /// Writes this install's marker for `list`, and drops markers whose
    /// restore is over 30 days old. Returns what was there before, for
    /// `undo` if the records can't be saved.
    @discardableResult
    static func record(_ list: BackupRestoredList, in store: any BackupMarkerStore, now: Date) -> Data? {
        let key = key(token: list.token)
        let before = store.data(forKey: key)
        let earlier = before.flatMap(decoded)
        for key in store.keys where key.hasPrefix(prefix) {
            if let marker = store.data(forKey: key).flatMap(decoded),
               now.timeIntervalSince(marker.restoredAt) >= BackupDuplicates.keptFor {
                store.set(nil, forKey: key)
            }
        }
        var marker = BackupRestoreMarker(operatorID: list.operatorID, token: list.token,
                                         firstRestoredAt: list.firstRestoredAt, restoredAt: list.restoredAt,
                                         madeAt: list.madeAt)
        // A restore again within the 30 days keeps what the others were told.
        if let earlier, earlier.operatorID == list.operatorID, earlier.firstRestoredAt == list.firstRestoredAt {
            marker.seen = earlier.seen
            marker.deletingSince = earlier.deletingSince
        }
        store.set(encoded(marker), forKey: key)
        return before
    }

    /// Puts this install's marker back as it was before `record`.
    static func undo(token: String, to before: Data?, in store: any BackupMarkerStore) {
        store.set(before, forKey: key(token: token))
    }

    /// Delete Everything: every PlowR marker in iCloud's key-value storage,
    /// and this install's token.
    static func eraseAll(in store: any BackupMarkerStore, tokens: any BackupTokenStore) {
        for key in store.keys where key.hasPrefix(prefix) { store.set(nil, forKey: key) }
        tokens.delete()
    }

    /// Remove from This Device: this install's own marker (its records stay
    /// in iCloud, but this install won't sweep them again, so its marker
    /// mustn't keep another device waiting) and its token.
    static func eraseOwn(in store: any BackupMarkerStore, tokens: any BackupTokenStore) {
        if case .found(let token) = tokens.read() { store.set(nil, forKey: key(token: token)) }
        tokens.delete()
    }

    // MARK: Following iCloud

    /// iCloud's key-value storage changed (`didChangeExternallyNotification`,
    /// its reason). On the first download for this install, writes before
    /// it may have been dropped, so this install's own marker is written
    /// again from its list; on any change, the sweep runs again (a marker
    /// that arrived may let it, or stop it).
    @discardableResult
    static func changed(reason: Int?, in context: ModelContext, ledger: BackupLedger, now: Date) -> Int {
        if reason == NSUbiquitousKeyValueStoreInitialSyncChange, let list = ledger.list(now: now) {
            record(list, in: ledger.markers, now: now)
        }
        return BackupDuplicates.sweep(in: context, ledger: ledger, now: now)
    }
}

/// Follows iCloud's key-value storage from launch (PlowRApp, not under
/// tests): `BackupMarkers.changed` on every change from elsewhere.
@MainActor
enum BackupMarkerWatch {
    private static var observer: NSObjectProtocol?

    static func start(container: ModelContainer) {
        guard observer == nil else { return }
        observer = NotificationCenter.default.addObserver(
            forName: NSUbiquitousKeyValueStore.didChangeExternallyNotification,
            object: NSUbiquitousKeyValueStore.default, queue: nil) { note in
            let reason = note.userInfo?[NSUbiquitousKeyValueStoreChangeReasonKey] as? Int
            MainActorNotice.run {
                BackupMarkers.changed(reason: reason, in: container.mainContext, ledger: .app, now: .now)
            }
        }
        NSUbiquitousKeyValueStore.default.synchronize()
    }
}
