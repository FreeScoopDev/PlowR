import Foundation
import SwiftData

/// iCloud can't make `id` unique, so a restored record and the same record
/// arriving from iCloud would both stay. A restore keeps its inserted
/// objects' identifiers in standard preferences (Delete Account & Data's
/// wipe removes them) for 30 days, and `sweep` deletes a restored object
/// when another object of its model with the same `id`, one that didn't
/// come from a restore, is there. Parents go first: deleting a restored
/// client takes its cascaded copies (zones, properties) with it, and a
/// copy only nullified (its contract) is then swept as a duplicate in its
/// own turn. Nothing else is ever deleted, and with no restore in the last
/// 30 days it does nothing. It runs after every restore, and where
/// ServiceLog.mergeDuplicates does (launch, and when iCloud brings changes).
nonisolated enum BackupDuplicates {
    static let restoredKey = "backupRestoredIDs"
    static let restoredAtKey = "backupRestoredAt"
    static let keys = [restoredKey, restoredAtKey]
    static let keptFor: TimeInterval = 30 * 24 * 60 * 60

    /// An identifier as text that's the same however it was got: a decoded
    /// `PersistentIdentifier` equals the live one but needn't hash the
    /// same, so a set of them can miss.
    static func key(_ id: PersistentIdentifier) -> String? {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        return (try? encoder.encode(id)).flatMap { String(bytes: $0, encoding: .utf8) }
    }

    /// Adds `ids` to what the last 30 days' restores inserted.
    static func markRestored(_ ids: [PersistentIdentifier], at now: Date, defaults: UserDefaults) {
        guard !ids.isEmpty else { return }
        let earlier = restored(defaults: defaults, now: now) ?? []
        let all = earlier.union(ids.compactMap { key($0) })
        defaults.set(Array(all).sorted(), forKey: restoredKey)
        defaults.set(now, forKey: restoredAtKey)
    }

    /// What restores inserted (as `key`s), while the latest was less than
    /// 30 days ago; nil (and forgotten) after that, or when there was none.
    static func restored(defaults: UserDefaults, now: Date) -> Set<String>? {
        guard let at = defaults.object(forKey: restoredAtKey) as? Date,
              let list = defaults.stringArray(forKey: restoredKey) else { return nil }
        guard now.timeIntervalSince(at) < keptFor else {
            for key in keys { defaults.removeObject(forKey: key) }
            return nil
        }
        return Set(list)
    }

    /// Deletes restored copies of records that are here from elsewhere too.
    /// Returns how many objects it deleted itself (not their cascades).
    @discardableResult
    static func sweep(in context: ModelContext, defaults: UserDefaults = .standard, now: Date = .now) -> Int {
        guard let restored = restored(defaults: defaults, now: now), !restored.isEmpty else { return 0 }
        var removed = 0
        for table in Backup.tables {
            do {
                let count = try table.sweep(in: context) { id in key(id).map { restored.contains($0) } ?? false }
                // Saved before the children are looked at: a parent's
                // delete reaches its cascaded children on save.
                if count > 0 { try context.save() }
                removed += count
            } catch {
                context.rollback()
                return removed
            }
        }
        return removed
    }
}
