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
        /// Job photos that couldn't be added: restoring again adds them.
        var picturesFailed = 0
        /// Receipts that couldn't be added: their expenses are in without them.
        var receiptsFailed = 0
        /// Restored invoices whose number an invoice here already had.
        var invoiceNumbersReused = 0
        /// Restored services named as one already here.
        var servicesSameName = 0
        /// Start Fresh: the services setup made here that were removed, and
        /// whether the profile it made gave way to the backup's.
        var servicesReplaced = 0
        var profileReplaced = false
        /// The list of what this restore added couldn't be written: PlowR
        /// can't remove doubles of these records if iCloud brings them too.
        var doublesNotTracked = false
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
        try read(file, into: folder, checkCancelled: checkCancelled,
                 available: BackupExport.availableSpace(at: Backup.workFolder().deletingLastPathComponent()))
    }

    /// Reading a backup in needs about three times the file free: the
    /// entries unpacked (photos don't shrink in the archive, so about the
    /// file again; records more), and the database growing by as much.
    /// Nil when there's enough, or when free space can't be read.
    static func spaceNeeded(fileSize: Int64, available: Int64?) -> Int64? {
        guard let available else { return nil }
        let needed = fileSize * 3
        return available >= needed ? nil : needed
    }

    static func read(_ file: URL, into folder: URL, checkCancelled: () throws -> Void,
                     available: Int64? = nil) throws -> Opened {
        let manager = FileManager.default
        let size = Int64((try? file.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0)
        if let needed = spaceNeeded(fileSize: size, available: available) {
            throw Backup.Problem.notEnoughSpace(needed: needed)
        }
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

    /// What Start Fresh would replace: the services setup made on this
    /// install that are still here, if the backup's services all go in
    /// (none has an id already on the device otherwise); and the profile
    /// setup made here, if the backup's profile goes in likewise. Nothing
    /// else, ever: no payment method, no service or profile setup didn't
    /// make here (FirstRun.SetupMade). Empty: no Start Fresh.
    struct FreshPlan {
        var services: [ServiceItem] = []
        var profile: BusinessProfile?

        var isEmpty: Bool { services.isEmpty && profile == nil }
    }

    /// Only shortly after setup here, once iCloud's data has arrived
    /// (`SetupMade.isFresh`). A business with records clears the record.
    static func freshPlan(_ opened: Opened, in context: ModelContext, operatorID: String, defaults: UserDefaults,
                          now: Date, iCloudInUse: Bool, lastImport: Date?) throws -> FreshPlan {
        let made = FirstRun.SetupMade.read(operatorID: operatorID, defaults: defaults)
        guard !made.isEmpty else { return FreshPlan() }
        guard isEmpty(context, operatorID: operatorID) else {
            FirstRun.SetupMade.clear(operatorID: operatorID, defaults: defaults)
            return FreshPlan()
        }
        guard made.isFresh(now: now, iCloudInUse: iCloudInUse, lastImport: lastImport) else { return FreshPlan() }
        func ids(_ table: String) -> Set<UUID> {
            Set((opened.records[table] ?? []).compactMap { $0["id"].flatMap { try? UUID(backupValue: $0) } })
        }
        var plan = FreshPlan()
        let allServices = try context.fetch(FetchDescriptor<ServiceItem>())
        let setupServices = allServices.filter { $0.operatorID == operatorID && made.services.contains($0.id) }
        let otherServiceIDs = Set(allServices.filter { service in !setupServices.contains { $0 === service } }.map(\.id))
        let backupServices = ids(String(describing: ServiceItem.self))
        if !setupServices.isEmpty, !backupServices.isEmpty, backupServices.isDisjoint(with: otherServiceIDs) {
            plan.services = setupServices
        }
        let allProfiles = try context.fetch(FetchDescriptor<BusinessProfile>())
        let setupProfile = made.profile.flatMap { id in allProfiles.first { $0.operatorID == operatorID && $0.id == id } }
        let otherProfileIDs = Set(allProfiles.filter { $0 !== setupProfile }.map(\.id))
        let backupProfiles = ids(String(describing: BusinessProfile.self))
        if let setupProfile, !backupProfiles.isEmpty, backupProfiles.isDisjoint(with: otherProfileIDs),
           !allProfiles.contains(where: { $0 !== setupProfile && $0.operatorID == operatorID }) {
            plan.profile = setupProfile
        }
        return plan
    }

    /// What the restore button offers (Joe, 2026-12-02, "Start Fresh or
    /// Keep Both").
    enum Choice: Equatable, Sendable {
        /// An empty app with nothing Start Fresh could replace: Restore.
        case restore
        /// An empty app whose setup here made services (or the profile)
        /// that the backup's would replace, from Settings: Start Fresh or
        /// Keep Both.
        case startFreshOrKeepBoth
        /// An app with real data: Add What's Missing only.
        case addWhatsMissing
    }

    static func choice(isEmpty: Bool, canStartFresh: Bool, fromSetup: Bool) -> Choice {
        guard isEmpty else { return .addWhatsMissing }
        return canStartFresh && !fromSetup ? .startFreshOrKeepBoth : .restore
    }

    // MARK: Restoring

    @concurrent
    static func run(_ opened: Opened, container: ModelContainer, operatorID: String, startFresh: Bool = false,
                    iCloudInUse: Bool = false, lastImport: Date? = nil, defaults: UserDefaults = .standard, ledger: BackupLedger = .app, now: Date = .now,
                    save: @escaping @Sendable (ModelContext) throws -> Void = { try $0.save() },
                    checkCancelled: @escaping @Sendable () throws -> Void = { try Task.checkCancellation() },
                    progress: @escaping @Sendable (Double) -> Void = { _ in }) async throws -> Outcome {
        try restore(opened, container: container, operatorID: operatorID, startFresh: startFresh,
                    iCloudInUse: iCloudInUse, lastImport: lastImport, defaults: defaults,
                    ledger: ledger, now: now, save: save, checkCancelled: checkCancelled, progress: progress)
    }

    private struct Planned {
        var table: any BackupTableKind
        var record: Backup.Record
        var id: UUID
    }

    /// A picture to add after the records' save: onto a record that save
    /// inserted (an expense's receipt), or with its record (a job photo,
    /// which is nothing without it).
    private struct Picture {
        var planned: Planned
        var onto: PersistentIdentifier?
    }

    /// `restoring`, with a cancel said as one. `startFresh`: Start Fresh
    /// (`Choice.startFreshOrKeepBoth`), for an empty app only.
    static func restore(_ opened: Opened, container: ModelContainer, operatorID: String, startFresh: Bool = false,
                        iCloudInUse: Bool = false, lastImport: Date? = nil, defaults: UserDefaults = .standard, ledger: BackupLedger, now: Date, save: (ModelContext) throws -> Void,
                        checkCancelled: () throws -> Void, progress: (Double) -> Void) throws -> Outcome {
        do {
            return try restoring(opened, container: container, operatorID: operatorID, startFresh: startFresh,
                                 iCloudInUse: iCloudInUse, lastImport: lastImport, defaults: defaults, ledger: ledger, now: now, save: save, checkCancelled: checkCancelled, progress: progress)
        } catch is CancellationError {
            throw Backup.Problem.cancelled
        }
    }

    private static func restoring(_ opened: Opened, container: ModelContainer, operatorID: String,
                                  startFresh: Bool, iCloudInUse: Bool, lastImport: Date?, defaults: UserDefaults, ledger: BackupLedger, now: Date, save: (ModelContext) throws -> Void,
                                  checkCancelled: () throws -> Void, progress: (Double) -> Void) throws -> Outcome {
        defer { try? FileManager.default.removeItem(at: opened.folder) }
        let context = ModelContext(container)
        context.autosaveEnabled = false
        let tables = Backup.tables
        var local: [String: Set<UUID>] = [:]
        for table in tables { local[table.name] = Set(try table.ids(in: context, operatorID: nil)) }
        let empty = isEmpty(context, operatorID: operatorID)
        let profileTable = String(describing: BusinessProfile.self)
        var here = try Here(context, operatorID: operatorID)

        // Start Fresh: what setup made on this install, and only what the
        // backup's records will take the place of (`freshPlan`). Deleted in
        // the records' save, so a failed save keeps them; nothing is deleted
        // before the file has passed every check (`open`), and never in an
        // app with records. Nothing to replace: nothing changes.
        var replaced: [any PersistentModel] = []
        var outcome = Outcome()
        if startFresh {
            guard empty else { throw Backup.Problem.noLongerEmpty }
            let plan = try freshPlan(opened, in: context, operatorID: operatorID, defaults: defaults, now: now,
                                     iCloudInUse: iCloudInUse, lastImport: lastImport)
            guard !plan.isEmpty else { throw Backup.Problem.nothingToStartFresh }
            replaced = plan.services.map { $0 as any PersistentModel } + [plan.profile].compactMap { $0 }
            // What's going isn't "here": the backup's copies go in, not
            // skipped, even one with the same id.
            let goneServices = Set(plan.services.map(\.id))
            let others = try context.fetch(FetchDescriptor<ServiceItem>()).filter { service in
                !plan.services.contains { $0 === service }
            }
            local[String(describing: ServiceItem.self)] = Set(others.map(\.id))
            if let profile = plan.profile {
                let otherProfiles = try context.fetch(FetchDescriptor<BusinessProfile>()).filter { $0 !== profile }
                local[profileTable] = Set(otherProfiles.map(\.id))
            }
            here.serviceNames = Set(others.filter { $0.operatorID == operatorID && !goneServices.contains($0.id) }
                .map { serviceName($0.name) })
            outcome.servicesReplaced = plan.services.count
            outcome.profileReplaced = plan.profile != nil
        }
        let gone = Set(replaced.map(\.persistentModelID))
        let localProfile = BusinessProfiles.current(
            try context.fetch(FetchDescriptor<BusinessProfile>()).filter { !gone.contains($0.persistentModelID) },
            operatorID: operatorID)

        // What goes in: decided parents first, so a skipped parent takes
        // everything under it with it.
        var restoring: [String: Set<UUID>] = [:]
        var firstSave: [Planned] = []
        var later: [Picture] = []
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
                let hasPicture = table.streamsPictures && table.pictureFolder.map {
                    opened.pictures.contains(Backup.entry(folder: $0, id: id))
                } == true
                if hasPicture, !table.keepsRecordWithoutPicture {
                    // A job photo: in with its photo, or not at all.
                    later.append(Picture(planned: planned, onto: nil))
                } else {
                    // Everything else goes in the one save; an expense's
                    // receipt follows, onto it.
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

        // The marker goes up before the save, so another device hears of
        // this restore as early as it can; it's put back if the save fails.
        // A restore that adds nothing leaves no marker and no list: a marker
        // would hold another device back for nothing.
        guard var list = ledger.starting(operatorID: operatorID, now: now) else { throw Backup.Problem.keychainLocked }
        list.madeAt = opened.manifest.madeAt
        let listBefore = ledger.saved()
        var markerBefore: Data?
        var marked = false
        func unmark() {
            guard marked else { return }
            BackupMarkers.undo(token: list.token, to: markerBefore, in: ledger.markers)
            ledger.restore(listBefore)
            marked = false
        }
        // Right before deleting: iCloud may have brought records meanwhile.
        if !replaced.isEmpty, !isEmpty(context, operatorID: operatorID) { throw Backup.Problem.noLongerEmpty }
        if !models.isEmpty || later.contains(where: { $0.onto == nil }) {
            // The list goes down before the marker goes up, so a marker
            // always has a list behind it here: if PlowR is ended after the
            // save and before the list names its records, the sweep still
            // tells the other devices it knows of them (`seen`) and none
            // waits on this one; those records just aren't swept.
            do { try ledger.write(list) } catch { throw Backup.Problem.couldNotSave }
            // Up before the save, so another device hears of this restore
            // as early as it can.
            markerBefore = BackupMarkers.record(list, in: ledger.markers, now: now)
            marked = true
        }
        for model in replaced { delete(model, from: context) }
        for (planned, model) in models { planned.table.insert(model, into: context) }
        for (planned, model) in models { planned.table.link(model, record: planned.record, to: made) }
        do {
            try save(context)
        } catch {
            context.rollback()
            unmark()
            throw Backup.Problem.couldNotSave
        }
        // Start Fresh done: what setup made here is gone or was let stand.
        if !replaced.isEmpty { FirstRun.SetupMade.clear(operatorID: operatorID, defaults: defaults) }
        // Once now and once more after the pictures (only if they added any).
        if !models.isEmpty {
            list.ids.append(contentsOf: models.compactMap { BackupDuplicates.key($0.model.persistentModelID) })
            do {
                try ledger.write(list)
            } catch {
                // Without the list nothing of this restore can be swept:
                // no marker either, and the result says so.
                unmark()
                outcome.doublesNotTracked = true
            }
        }
        for (planned, model) in models {
            outcome.restored[planned.table.name, default: 0] += 1
            outcome.invoiceNumbersReused += here.reusesInvoiceNumber(model) ? 1 : 0
            outcome.servicesSameName += here.sharesServiceName(model) ? 1 : 0
            if planned.table.streamsPictures, planned.table.needsPicture(planned.record),
               let folder = planned.table.pictureFolder,
               opened.pictures.contains(Backup.entry(folder: folder, id: planned.id)) {
                later.append(Picture(planned: planned, onto: model.persistentModelID))
            }
        }
        outcome.profileFilled = filled != nil
        progress(0.3)

        // Pictures, a batch at a time: a batch that fails is counted. A job
        // photo that failed was never saved, so restoring again adds it; a
        // receipt's expense is already in.
        var inserted: [String] = []
        for start in stride(from: 0, to: later.count, by: pictureBatch) {
            let batch = Array(later[start..<min(start + pictureBatch, later.count)])
            if (try? checkCancelled()) == nil {
                for picture in later[start...] { outcome.countFailed(picture.onto) }
                break
            }
            let batchContext = ModelContext(container)
            batchContext.autosaveEnabled = false
            var done: [(Picture, any PersistentModel)] = []
            autoreleasepool {
                for picture in batch {
                    let planned = picture.planned
                    guard let folder = planned.table.pictureFolder,
                          let data = try? Data(contentsOf: opened.folder.appending(
                            path: Backup.entry(folder: folder, id: planned.id))) else {
                        outcome.countFailed(picture.onto)
                        continue
                    }
                    if let onto = picture.onto {
                        guard let model = planned.table.registered(onto, in: batchContext) else {
                            outcome.countFailed(onto)
                            continue
                        }
                        planned.table.setPicture(data, on: model)
                        done.append((picture, model))
                    } else {
                        guard let model = try? planned.table.make(planned.record, operatorID: operatorID) else {
                            outcome.countFailed(nil)
                            continue
                        }
                        planned.table.setPicture(data, on: model)
                        planned.table.insert(model, into: batchContext)
                        done.append((picture, model))
                    }
                }
            }
            do {
                try save(batchContext)
                for (picture, model) in done where picture.onto == nil {
                    inserted.append(contentsOf: [BackupDuplicates.key(model.persistentModelID)].compactMap { $0 })
                    outcome.restored[picture.planned.table.name, default: 0] += 1
                }
            } catch {
                batchContext.rollback()
                for (picture, _) in done { outcome.countFailed(picture.onto) }
            }
            progress(0.3 + 0.65 * Double(start + batch.count) / Double(later.count))
        }
        if marked, models.isEmpty, inserted.isEmpty {
            // Nothing went in after all.
            unmark()
        } else if marked, !inserted.isEmpty {
            list.ids.append(contentsOf: inserted)
            do {
                try ledger.write(list)
            } catch {
                outcome.doublesNotTracked = true
                if models.isEmpty { unmark() }
            }
        }

        // A record iCloud brought meanwhile, restored as well: the restored copy goes.
        BackupDuplicates.sweep(in: ModelContext(container), ledger: ledger, now: now)
        progress(1)
        return outcome
    }

    private static func delete<M: PersistentModel>(_ model: M, from context: ModelContext) {
        context.delete(model)
    }

    /// What's here before a restore, for what the result screen says.
    private struct Here {
        /// The business's invoice numbers.
        var invoiceNumbers: Set<String>
        /// The business's service names, compared without case or spaces.
        var serviceNames: Set<String>

        init(_ context: ModelContext, operatorID: String) throws {
            let documents = try context.fetch(FetchDescriptor<Proposal>(predicate: #Predicate { $0.operatorID == operatorID }))
            invoiceNumbers = Set(documents.filter(\.isInvoice).map(\.invoiceNumber))
            let services = try context.fetch(FetchDescriptor<ServiceItem>(predicate: #Predicate { $0.operatorID == operatorID }))
            serviceNames = Set(services.map { BackupRestore.serviceName($0.name) })
        }

        /// A restored invoice whose number an invoice here has: the
        /// duplicate-number rule (InvoiceRecords) renumbers whichever of
        /// the two wasn't sent.
        func reusesInvoiceNumber(_ model: any PersistentModel) -> Bool {
            guard let document = model as? Proposal, document.isInvoice else { return false }
            return invoiceNumbers.contains(document.invoiceNumber)
        }

        /// A restored service named as one here (setup's standard services
        /// beside the backup's).
        func sharesServiceName(_ model: any PersistentModel) -> Bool {
            guard let service = model as? ServiceItem else { return false }
            return serviceNames.contains(BackupRestore.serviceName(service.name))
        }
    }

    /// A service's name as two catalogs are compared: no case, no spaces at the ends.
    static func serviceName(_ name: String) -> String {
        name.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    }
}

nonisolated extension BackupRestore.Outcome {
    /// A picture that couldn't be added: a job photo (not restored; a
    /// second restore adds it) or a receipt (its expense is in without it).
    mutating func countFailed(_ onto: PersistentIdentifier?) {
        if onto == nil { picturesFailed += 1 } else { receiptsFailed += 1 }
    }
}

/// Whether Restore may start. Never while a route is running. With an
/// iCloud account available and sync on here, only once this launch has
/// seen an iCloud import succeed (a failed one proves nothing about what's
/// here): a record restored before iCloud brings the same one would be
/// there twice (BackupDuplicates sweeps what still slips through); and not
/// while another device's restore of this business is under a day old
/// (BackupMarkers): its records are on their way here. There's no "restore
/// anyway" while iCloud is available.
nonisolated enum BackupRestoreGate {
    enum State: Equatable, Sendable {
        case ready, endRouteFirst, waitingForICloud
        case restoredElsewhere(Date)

        var message: String? {
            switch self {
            case .ready: nil
            case .endRouteFirst: "End the route first."
            case .waitingForICloud: "Waiting for iCloud to finish…"
            case .restoredElsewhere(let date):
                "Restored on another device on \(date.formatted(date: .abbreviated, time: .shortened)). Wait for iCloud to bring it here."
            }
        }
    }

    /// Said with every restore: the shared marker catches two devices only
    /// once iCloud has carried it.
    static let oneDeviceLine = "Restore on one device only; your others get it from iCloud."

    static func state(routeRunning: Bool, accountAvailable: Bool, syncOnHere: Bool,
                      importFinishedThisLaunch: Bool, restoredElsewhereAt: Date? = nil) -> State {
        if routeRunning { return .endRouteFirst }
        guard accountAvailable && syncOnHere else { return .ready }
        if !importFinishedThisLaunch { return .waitingForICloud }
        if let restoredElsewhereAt { return .restoredElsewhere(restoredElsewhereAt) }
        return .ready
    }

    /// An import succeeded since launch: CloudImportWatch saw one succeed,
    /// or the last successful one SyncHealth kept ended after launch.
    static func importFinishedThisLaunch(importSucceeded: Bool, lastImport: Date?, launchedAt: Date) -> Bool {
        importSucceeded || (lastImport.map { $0 >= launchedAt } ?? false)
    }

    /// `importFinishedThisLaunch` from the app's watch: its success, not its end.
    @MainActor
    static func importFinishedThisLaunch(_ watch: CloudImportWatch, lastImport: Date?) -> Bool {
        importFinishedThisLaunch(importSucceeded: watch.importSucceeded, lastImport: lastImport,
                                 launchedAt: watch.launchedAt)
    }
}
