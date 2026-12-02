import Foundation
import SwiftData

/// Restore from a File. `open` reads the whole file into a work folder of
/// its own, checks every entry's checksum, decodes every record and checks
/// every reference; only then is there a summary to show, and nothing has
/// changed. `run` then adds what's missing: a record whose `id` is already
/// here is skipped with everything under it, and no local record is ever
/// changed or deleted (the one exception is the business profile of an
/// empty app, which the backup's fills, as setup's would be). Every record
/// goes in one save, rolled back if it fails; job photos and expenses with
/// a receipt follow in batches of 50, read one at a time, each batch saved
/// on its own. Off the main actor; the work folder is removed at the end,
/// whatever happened.
nonisolated enum BackupRestore {
    struct Opened: Sendable {
        var folder: URL
        var manifest: Backup.Manifest
        var records: Backup.Records
        /// The picture entries in the file, by path.
        var pictures: Set<String>

        func count(of table: String) -> Int { records[table]?.count ?? 0 }

        func madeUnderAnotherSignIn(than operatorID: String) -> Bool {
            !manifest.operatorID.isEmpty && manifest.operatorID != operatorID
        }
    }

    struct Outcome: Equatable, Sendable {
        var restored: [String: Int] = [:]
        var skipped: [String: Int] = [:]
        /// Photos and receipts that couldn't be added: restoring again adds them.
        var picturesFailed = 0
        /// The business profile setup made took the backup's details.
        var profileFilled = false

        var restoredTotal: Int { restored.values.reduce(0, +) }
        var skippedTotal: Int { skipped.values.reduce(0, +) }
    }

    static let pictureBatch = 50

    // MARK: Reading the file

    @concurrent
    static func open(_ file: URL, folder: URL = Backup.workFolder().appending(path: UUID().uuidString),
                     checkCancelled: @escaping @Sendable () throws -> Void = { try Task.checkCancellation() }) async throws -> Opened {
        try read(file, into: folder, checkCancelled: checkCancelled)
    }

    static func read(_ file: URL, into folder: URL, checkCancelled: () throws -> Void) throws -> Opened {
        let manager = FileManager.default
        do {
            try manager.createDirectory(at: folder, withIntermediateDirectories: true)
            let found = try BackupArchiveReader.extract(file, into: folder, checkCancelled: checkCancelled)
            guard found[Backup.manifestEntry] != nil, found[Backup.recordsEntry] != nil else {
                throw Backup.Problem.damaged("not a backup")
            }
            let manifest = try Backup.Manifest.decoded(try Data(contentsOf: folder.appending(path: Backup.manifestEntry)))
            // Every entry listed is there and unchanged, and nothing was added.
            for (path, sha) in manifest.entries where found[path]?.sha256 != sha {
                throw Backup.Problem.damaged("checksum \(path)")
            }
            for path in found.keys where path != Backup.manifestEntry && manifest.entries[path] == nil {
                throw Backup.Problem.damaged("unlisted \(path)")
            }
            try checkCancelled()
            let records = try Backup.decodedRecords(try Data(contentsOf: folder.appending(path: Backup.recordsEntry)))
            let pictures = Set(found.keys).subtracting([Backup.manifestEntry, Backup.recordsEntry])
            try check(records, pictures: pictures)
            return Opened(folder: folder, manifest: manifest, records: records, pictures: pictures)
        } catch {
            try? manager.removeItem(at: folder)
            if error is CancellationError { throw Backup.Problem.cancelled }
            if let problem = error as? Backup.Problem { throw problem }
            throw Backup.Problem.damaged("read")
        }
    }

    /// Every record has an id, once per model; every value reads as its
    /// property's type; every link names a record in the file; every job
    /// photo (and receipt that's said to be there) has its picture.
    static func check(_ records: Backup.Records, pictures: Set<String>) throws {
        let tables = Backup.tables
        var ids: [String: Set<UUID>] = [:]
        for table in tables {
            for record in records[table.name] ?? [] {
                guard let value = record["id"], let id = try? UUID(backupValue: value) else {
                    throw Backup.Problem.damaged("\(table.name) id")
                }
                guard ids[table.name, default: []].insert(id).inserted else {
                    throw Backup.Problem.damaged("\(table.name) id twice")
                }
                try table.check(record)
                if table.needsPicture(record), let folder = table.pictureFolder,
                   !pictures.contains(Backup.entry(folder: folder, id: id)) {
                    throw Backup.Problem.damaged("\(table.name) picture")
                }
            }
        }
        for table in tables {
            for record in records[table.name] ?? [] {
                for (key, model) in table.parentModels {
                    guard let value = record[key], value != .null else { continue }
                    guard let id = try? UUID(backupValue: value), ids[model]?.contains(id) == true else {
                        throw Backup.Problem.damaged("\(table.name).\(key)")
                    }
                }
            }
        }
    }

    /// No clients, routes, documents, visits or jobs for this business.
    static func isEmpty(_ context: ModelContext, operatorID: String) -> Bool {
        let counts = [
            try? context.fetchCount(FetchDescriptor<Client>(predicate: #Predicate { $0.operatorID == operatorID })),
            try? context.fetchCount(FetchDescriptor<PlowRoute>(predicate: #Predicate { $0.operatorID == operatorID })),
            try? context.fetchCount(FetchDescriptor<Proposal>(predicate: #Predicate { $0.operatorID == operatorID })),
            try? context.fetchCount(FetchDescriptor<ScheduledVisit>(predicate: #Predicate { $0.operatorID == operatorID })),
            try? context.fetchCount(FetchDescriptor<ServiceRecord>(predicate: #Predicate { $0.operatorID == operatorID }))
        ]
        return counts.allSatisfy { $0 == 0 }
    }

    // MARK: Restoring

    @concurrent
    static func run(_ opened: Opened, container: ModelContainer, operatorID: String, defaults: UserDefaults = .standard,
                    now: Date = .now,
                    save: @escaping @Sendable (ModelContext) throws -> Void = { try $0.save() },
                    checkCancelled: @escaping @Sendable () throws -> Void = { try Task.checkCancellation() },
                    progress: @escaping @Sendable (Double) -> Void = { _ in }) async throws -> Outcome {
        try restore(opened, container: container, operatorID: operatorID, defaults: defaults, now: now, save: save,
                    checkCancelled: checkCancelled, progress: progress)
    }

    private struct Planned {
        var table: any BackupTableKind
        var record: Backup.Record
        var id: UUID
    }

    static func restore(_ opened: Opened, container: ModelContainer, operatorID: String, defaults: UserDefaults,
                        now: Date, save: (ModelContext) throws -> Void, checkCancelled: () throws -> Void,
                        progress: (Double) -> Void) throws -> Outcome {
        defer { try? FileManager.default.removeItem(at: opened.folder) }
        let context = ModelContext(container)
        context.autosaveEnabled = false
        let tables = Backup.tables
        var local: [String: Set<UUID>] = [:]
        for table in tables { local[table.name] = Set(try table.ids(in: context, operatorID: nil)) }
        let empty = isEmpty(context, operatorID: operatorID)
        let localProfile = BusinessProfiles.current(try context.fetch(FetchDescriptor<BusinessProfile>()),
                                                    operatorID: operatorID)
        let profileTable = String(describing: BusinessProfile.self)

        // What goes in: decided parents first, so a skipped parent takes
        // everything under it with it.
        var outcome = Outcome()
        var restoring: [String: Set<UUID>] = [:]
        var firstSave: [Planned] = []
        var later: [Planned] = []
        var fillFrom: Planned?
        for table in tables {
            for record in opened.records[table.name] ?? [] {
                guard let value = record["id"], let id = try? UUID(backupValue: value) else { continue }
                let parentsIn = table.parentModels.allSatisfy { key, model in
                    guard let value = record[key], value != .null, let parent = try? UUID(backupValue: value) else {
                        return true
                    }
                    return restoring[model]?.contains(parent) == true
                }
                guard local[table.name]?.contains(id) != true, parentsIn else {
                    outcome.skipped[table.name, default: 0] += 1
                    continue
                }
                let planned = Planned(table: table, record: record, id: id)
                if table.name == profileTable, localProfile != nil {
                    // One profile per business: an empty app's (made by
                    // setup) takes the backup's details; otherwise it's
                    // left as it is.
                    if empty, fillFrom == nil { fillFrom = planned } else { outcome.skipped[table.name, default: 0] += 1 }
                    continue
                }
                restoring[table.name, default: []].insert(id)
                if table.streamsPictures, let folder = table.pictureFolder,
                   opened.pictures.contains(Backup.entry(folder: folder, id: id)) {
                    later.append(planned)
                } else {
                    firstSave.append(planned)
                }
            }
        }
        try checkCancelled()

        // Every record made before any is inserted: one that can't be read
        // stops the restore here, with nothing changed.
        var made: [String: [UUID: any PersistentModel]] = [:]
        var models: [(planned: Planned, model: any PersistentModel)] = []
        for planned in firstSave {
            let model = try planned.table.make(planned.record, operatorID: operatorID)
            made[planned.table.name, default: [:]][planned.id] = model
            models.append((planned, model))
        }
        let logo = try? Data(contentsOf: opened.folder.appending(path: Backup.logoEntry))
        if let logo, opened.pictures.contains(Backup.logoEntry) {
            for (planned, model) in models where planned.table.name == profileTable {
                planned.table.setPicture(logo, on: model)
            }
        }
        var filled: BusinessProfile?
        if let fillFrom, let localProfile,
           let other = try fillFrom.table.make(fillFrom.record, operatorID: operatorID) as? BusinessProfile {
            if let logo, opened.pictures.contains(Backup.logoEntry) { other.logoData = logo }
            filled = localProfile
            BusinessProfiles.fill(localProfile, from: other)
        }
        try checkCancelled()
        progress(0.2)

        for (planned, model) in models { planned.table.insert(model, into: context) }
        for (planned, model) in models { planned.table.link(model, record: planned.record, to: made) }
        do {
            try save(context)
        } catch {
            context.rollback()
            throw Backup.Problem.couldNotSave
        }
        BackupDuplicates.markRestored(models.map { $0.model.persistentModelID }, at: now, defaults: defaults)
        for (planned, _) in models { outcome.restored[planned.table.name, default: 0] += 1 }
        outcome.profileFilled = filled != nil
        progress(0.3)

        // Pictures, a batch at a time: a batch that fails is counted, and
        // restoring again adds it (its records were never saved).
        for start in stride(from: 0, to: later.count, by: pictureBatch) {
            let batch = Array(later[start..<min(start + pictureBatch, later.count)])
            if (try? checkCancelled()) == nil {
                outcome.picturesFailed += later.count - start
                break
            }
            let batchContext = ModelContext(container)
            batchContext.autosaveEnabled = false
            var inserted: [(Planned, any PersistentModel)] = []
            autoreleasepool {
                for planned in batch {
                    guard let folder = planned.table.pictureFolder,
                          let data = try? Data(contentsOf: opened.folder.appending(
                            path: Backup.entry(folder: folder, id: planned.id))),
                          let model = try? planned.table.make(planned.record, operatorID: operatorID) else {
                        outcome.picturesFailed += 1
                        continue
                    }
                    planned.table.setPicture(data, on: model)
                    planned.table.insert(model, into: batchContext)
                    inserted.append((planned, model))
                }
            }
            do {
                try save(batchContext)
                BackupDuplicates.markRestored(inserted.map { $0.1.persistentModelID }, at: now, defaults: defaults)
                for (planned, _) in inserted { outcome.restored[planned.table.name, default: 0] += 1 }
            } catch {
                batchContext.rollback()
                outcome.picturesFailed += inserted.count
            }
            progress(0.3 + 0.65 * Double(start + batch.count) / Double(later.count))
        }

        // A record iCloud brought meanwhile, restored as well: the restored copy goes.
        BackupDuplicates.sweep(in: ModelContext(container), defaults: defaults, now: now)
        progress(1)
        return outcome
    }
}

/// Whether Restore may start. Never while a route is running. With an
/// iCloud account available and sync on here, only once this launch has
/// seen an iCloud import finish: a record restored before iCloud brings
/// the same one would be there twice (BackupDuplicates sweeps what still
/// slips through). There's no "restore anyway" while iCloud is available.
nonisolated enum BackupRestoreGate {
    enum State: Equatable, Sendable {
        case ready, endRouteFirst, waitingForICloud

        var message: String? {
            switch self {
            case .ready: nil
            case .endRouteFirst: "End the route first."
            case .waitingForICloud: "Waiting for iCloud to finish…"
            }
        }
    }

    static func state(routeRunning: Bool, accountAvailable: Bool, syncOnHere: Bool,
                      importFinishedThisLaunch: Bool) -> State {
        if routeRunning { return .endRouteFirst }
        if accountAvailable && syncOnHere && !importFinishedThisLaunch { return .waitingForICloud }
        return .ready
    }

    /// An import finished since launch: CloudImportWatch saw one end, or the
    /// last one SyncHealth kept ended after launch.
    static func importFinishedThisLaunch(importEnded: Bool, lastImport: Date?, launchedAt: Date) -> Bool {
        importEnded || (lastImport.map { $0 >= launchedAt } ?? false)
    }
}
