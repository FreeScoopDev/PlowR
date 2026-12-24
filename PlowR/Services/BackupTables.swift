import Foundation
import SwiftData

/// One stored property of a model, as records.json writes it: its Swift
/// name, how it's read, and how it's put back.
nonisolated struct BackupProperty<M: PersistentModel> {
    let name: String
    let read: (M) -> Backup.Value
    let write: (M, Backup.Value) throws -> Void
    /// Whether a value can be put back, without a model to put it on.
    let check: (Backup.Value) throws -> Void

    init<V: BackupStorable>(_ name: String, _ path: ReferenceWritableKeyPath<M, V>) {
        self.name = name
        read = { $0[keyPath: path].backupValue }
        write = { model, value in model[keyPath: path] = try V(backupValue: value) }
        check = { _ = try V(backupValue: $0) }
    }
}

/// A to-one relationship, written as the other record's `id`. Its inverse
/// (a to-many list such as `Client.zones`) comes back with it.
nonisolated struct BackupParent<M: PersistentModel> {
    let name: String
    /// The other record's model (`PlowRoute` for `RouteStop.route`).
    let model: String
    let readID: (M) -> UUID?
    /// The other record itself, for the duplicate sweep.
    let readParent: (M) -> (any PersistentModel)?
    let link: (M, any PersistentModel) -> Void

    init<P: PersistentModel>(_ name: String, _ path: ReferenceWritableKeyPath<M, P?>, id: KeyPath<P, UUID>) {
        self.name = name
        model = String(describing: P.self)
        readID = { $0[keyPath: path]?[keyPath: id] }
        readParent = { $0[keyPath: path] }
        link = { child, parent in
            if let parent = parent as? P { child[keyPath: path] = parent }
        }
    }
}

/// A picture kept as its own entry (`photos/<id>`, `receipts/<id>`, `logo`)
/// instead of inside records.json.
nonisolated struct BackupPicture<M: PersistentModel> {
    let name: String
    let folder: String
    /// The record should have a picture (a receipt's been added).
    let expected: (M) -> Bool
    let read: (M) -> Data?
    let write: (M, Data) -> Void
    /// What a record whose picture isn't in the backup becomes: nil drops
    /// the record (a job photo without its photo is nothing); otherwise the
    /// keys to write as null (an expense keeps its amount, not its receipt).
    let withoutIt: [String]?
    /// Pictures are read in batches, each in a context of its own, by id:
    /// never all in memory.
    let fetch: (ModelContext, [UUID]) throws -> [M]
    let streamed: Bool
}

/// Everything the backup knows about one model. Type-erased as
/// `BackupTableKind`, so they can all sit in one list.
nonisolated struct BackupTable<M: PersistentModel> {
    let title: String
    let id: ReferenceWritableKeyPath<M, UUID>
    let operatorID: ReferenceWritableKeyPath<M, String>?
    let properties: [BackupProperty<M>]
    var parents: [BackupParent<M>] = []
    var picture: BackupPicture<M>?
    /// To-many relationships: rebuilt from each child's link to this one.
    var rebuilt: [String] = []
    /// A model with its declared defaults (an init's own values are put back).
    let make: () -> M
}

nonisolated protocol BackupTableKind {
    var name: String { get }
    var title: String { get }
    /// The stored property and relationship names this table writes or rebuilds.
    var coveredNames: Set<String> { get }
    /// The to-many relationships rebuilt from their children's links.
    var rebuiltNames: [String] { get }
    var parentModels: [String: String] { get }
    var pictureFolder: String? { get }
    var streamsPictures: Bool { get }
    /// A record whose picture is left out is still restored (an expense
    /// without its receipt); otherwise (a job photo) it's left out too.
    var keepsRecordWithoutPicture: Bool { get }
    func needsPicture(_ record: Backup.Record) -> Bool

    func check(_ record: Backup.Record) throws
    func records(in context: ModelContext, operatorID: String, included: [String: Set<UUID>],
                 profile: BusinessProfile?) throws -> [Backup.Record]
    func ids(in context: ModelContext, operatorID: String?) throws -> [UUID]
    func streamedRecords(ids: [UUID], in context: ModelContext, included: [String: Set<UUID>], withPictures: Bool,
                         picture: (UUID, Data) throws -> Void) throws -> (records: [Backup.Record], leftOut: Int)
    func make(_ record: Backup.Record, operatorID: String) throws -> any PersistentModel
    func link(_ model: any PersistentModel, record: Backup.Record, to restored: [String: [UUID: any PersistentModel]])
    func setPicture(_ data: Data, on model: any PersistentModel)
    func insert(_ model: any PersistentModel, into context: ModelContext)
    /// The object `id` names, in `context`.
    func registered(_ id: PersistentIdentifier, in context: ModelContext) -> (any PersistentModel)?
    func duplicates(in context: ModelContext,
                    isRestored: (PersistentIdentifier) -> Bool) throws -> [BackupDuplicatePair]
    func adopt(childrenOf keepFor: [PersistentIdentifier: any PersistentModel], parentModel: String,
               in context: ModelContext) throws
}

/// A restored copy the sweep deletes, and the copy it keeps.
nonisolated struct BackupDuplicatePair {
    var remove: any PersistentModel
    var keep: any PersistentModel
}

extension BackupTable: BackupTableKind {
    var name: String { String(describing: M.self) }

    var coveredNames: Set<String> {
        Set(properties.map(\.name) + parents.map(\.name) + rebuilt + [picture?.name].compactMap { $0 })
    }

    var rebuiltNames: [String] { rebuilt }

    var parentModels: [String: String] {
        Dictionary(uniqueKeysWithValues: parents.map { ($0.name, $0.model) })
    }

    var pictureFolder: String? { picture?.folder }
    var streamsPictures: Bool { picture?.streamed == true }
    var keepsRecordWithoutPicture: Bool { picture?.withoutIt != nil }

    /// A streamed record that must have its picture in the file: a job
    /// photo always; an expense whose receipt is set (the keys a left-out
    /// receipt writes as null aren't). The logo is optional.
    func needsPicture(_ record: Backup.Record) -> Bool {
        guard let picture, picture.streamed else { return false }
        guard let keys = picture.withoutIt else { return true }
        return keys.contains { record[$0].map { $0 != .null } ?? false }
    }

    func check(_ record: Backup.Record) throws {
        for property in properties {
            guard let value = record[property.name] else { continue }
            do { try property.check(value) } catch { throw Backup.Problem.damaged("\(name).\(property.name)") }
        }
    }

    private func record(of model: M, included: [String: Set<UUID>]) -> Backup.Record {
        var record: Backup.Record = [:]
        for property in properties { record[property.name] = property.read(model) }
        for parent in parents {
            // Only a record that's in the backup too: anything else would
            // be a reference to nothing.
            if let id = parent.readID(model), included[parent.model]?.contains(id) == true {
                record[parent.name] = id.backupValue
            } else {
                record[parent.name] = .null
            }
        }
        return record
    }

    /// The signed-in business's records: its own by `operatorID`; a child
    /// with none (a route's stops, a client's zones, a document's lines)
    /// when its parent is in.
    private func belongs(_ model: M, operatorID: String, included: [String: Set<UUID>]) -> Bool {
        if let path = self.operatorID { return model[keyPath: path] == operatorID }
        return parents.contains { parent in
            parent.readID(model).map { included[parent.model]?.contains($0) == true } ?? false
        }
    }

    func records(in context: ModelContext, operatorID: String, included: [String: Set<UUID>],
                 profile: BusinessProfile?) throws -> [Backup.Record] {
        var models = try context.fetch(FetchDescriptor<M>()).filter {
            belongs($0, operatorID: operatorID, included: included)
        }
        // One profile per business (BusinessProfiles.current); extras are copies.
        if M.self == BusinessProfile.self {
            models = models.filter { ($0 as? BusinessProfile) === profile }
        }
        return models.map { record(of: $0, included: included) }
    }

    func ids(in context: ModelContext, operatorID: String?) throws -> [UUID] {
        var fetch = FetchDescriptor<M>()
        fetch.propertiesToFetch = [id] + (self.operatorID.map { [$0] } ?? [])
        return try context.fetch(fetch).compactMap { model in
            if let operatorID, let path = self.operatorID, model[keyPath: path] != operatorID { return nil }
            return model[keyPath: id]
        }
    }

    func streamedRecords(ids: [UUID], in context: ModelContext, included: [String: Set<UUID>], withPictures: Bool,
                         picture write: (UUID, Data) throws -> Void) throws -> (records: [Backup.Record], leftOut: Int) {
        guard let picture else { return ([], 0) }
        var records: [Backup.Record] = []
        var leftOut = 0
        for model in try picture.fetch(context, ids) {
            var record = record(of: model, included: included)
            guard picture.expected(model) else {
                records.append(record)
                continue
            }
            if withPictures, let data = picture.read(model), !data.isEmpty {
                try write(model[keyPath: id], data)
                records.append(record)
                continue
            }
            // Left out: by choice, or unreadable (counted).
            if withPictures { leftOut += 1 }
            guard let keys = picture.withoutIt else { continue }
            for key in keys { record[key] = .null }
            records.append(record)
        }
        return (records, leftOut)
    }

    func make(_ record: Backup.Record, operatorID: String) throws -> any PersistentModel {
        let model = make()
        for property in properties {
            // A key the file doesn't have keeps the model's default; one
            // this PlowR doesn't know isn't looked at.
            guard let value = record[property.name] else { continue }
            do { try property.write(model, value) } catch { throw Backup.Problem.damaged("\(name).\(property.name)") }
        }
        // The signed-in business's, whichever sign-in made the backup.
        if let path = self.operatorID { model[keyPath: path] = operatorID }
        return model
    }

    func link(_ model: any PersistentModel, record: Backup.Record, to restored: [String: [UUID: any PersistentModel]]) {
        guard let model = model as? M else { return }
        for parent in parents {
            guard let value = record[parent.name], let id = try? UUID?(backupValue: value),
                  let other = restored[parent.model]?[id] else { continue }
            parent.link(model, other)
        }
    }

    func setPicture(_ data: Data, on model: any PersistentModel) {
        guard let picture, let model = model as? M else { return }
        picture.write(model, data)
    }

    func insert(_ model: any PersistentModel, into context: ModelContext) {
        if let model = model as? M { context.insert(model) }
    }

    func registered(_ id: PersistentIdentifier, in context: ModelContext) -> (any PersistentModel)? {
        var fetch = FetchDescriptor<M>(predicate: #Predicate { $0.persistentModelID == id })
        fetch.fetchLimit = 1
        return (try? context.fetch(fetch))?.first
    }

    /// Two objects with one `id`: the restored copy goes when one that
    /// didn't come from a restore is there (BackupDuplicates), and that one
    /// is kept (the first, if there are several).
    func duplicates(in context: ModelContext,
                    isRestored: (PersistentIdentifier) -> Bool) throws -> [BackupDuplicatePair] {
        var fetch = FetchDescriptor<M>()
        fetch.propertiesToFetch = [id]
        var byID: [UUID: [M]] = [:]
        for model in try context.fetch(fetch) where !model.isDeleted {
            byID[model[keyPath: id], default: []].append(model)
        }
        var pairs: [BackupDuplicatePair] = []
        for copies in byID.values where copies.count > 1 {
            let fromRestore = copies.filter { isRestored($0.persistentModelID) }
            guard let keep = copies.first(where: { !isRestored($0.persistentModelID) }) else { continue }
            for copy in fromRestore { pairs.append(BackupDuplicatePair(remove: copy, keep: keep)) }
        }
        return pairs
    }

    /// Before a restored parent goes: each child of it whose `id` no other
    /// object of this model has moves to the copy that's kept. A child with
    /// a twin stays, to go with the cascade or be swept in its own turn.
    func adopt(childrenOf keepFor: [PersistentIdentifier: any PersistentModel], parentModel: String,
               in context: ModelContext) throws {
        let links = parents.filter { $0.model == parentModel }
        guard !links.isEmpty else { return }
        let all = try context.fetch(FetchDescriptor<M>()).filter { !$0.isDeleted }
        var count: [UUID: Int] = [:]
        for model in all { count[model[keyPath: id], default: 0] += 1 }
        for model in all where count[model[keyPath: id]] == 1 {
            for link in links {
                guard let parent = link.readParent(model), let keep = keepFor[parent.persistentModelID] else { continue }
                link.link(model, keep)
            }
        }
    }
}
