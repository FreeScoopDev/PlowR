import CloudKit
import Foundation

/// The little `CrewSync` needs from a sync engine. The app's is
/// `CloudCrewEngine` (`CKSyncEngine` on the crew container); tests pass a
/// fake, so no test ever reaches iCloud.
///
/// Every record lives in the one zone, `CrewSync.zoneName`: the engine is
/// handed record names, and gives back events already reduced to
/// `CrewEngineEvent`.
@MainActor
protocol CrewEngine: AnyObject {
    /// Whether an iCloud account can use the crew container now.
    func accountStatus() async -> CrewAccountStatus
    /// Which Apple Account the crew container is used with now, by iCloud's ID
    /// for it; nil: iCloud can't say.
    func accountID() async -> String?
    /// Asks iCloud, without changing anything, whether the crew zone is
    /// there and for its `business` record: what a device that doesn't know
    /// the zone asks before it may write (`CrewSync`, "look before writing").
    func lookForZone() async -> CrewZoneLook
    /// Starts syncing from `state` (the engine's last saved state, nil the
    /// first time). Events and requests for records go to `handler`.
    func start(state: Data?, handler: any CrewEngineHandler)
    /// The zone is to be saved (made, the first time).
    func queueZoneSave()
    /// Records are to be saved (asked of the handler when they go) or deleted.
    func queue(saves: [String], deletes: [String])
    /// Fetches these records now, whatever the engine has fetched before.
    /// Throws when iCloud couldn't be asked.
    func fetch(_ names: [String]) async throws -> CrewRecordsAgain
    /// Fetches everything new in the zone now, and returns once `handler` has had
    /// it all. Throws when iCloud couldn't be asked, was cut short, or doesn't have
    /// the zone (`CloudCrewEngine.saysZoneIsGone`).
    func fetchNow() async throws
    /// Deletes the zone now, waiting for iCloud's answer. A zone that isn't
    /// there (or that the user already deleted) is no failure.
    func deleteZone() async throws
    /// Stops: nothing more is sent or fetched, and no event comes.
    func stop()
}

/// What the engine asks of `CrewSync`.
@MainActor
protocol CrewEngineHandler: AnyObject {
    /// The record to send for `name`, or nil if it's no longer wanted.
    func record(named name: String) -> CKRecord?
    /// Whether the delete of `name`, asked for before, may still go.
    func mayDelete(named name: String) -> Bool
    func handle(_ event: CrewEngineEvent)
}

nonisolated enum CrewAccountStatus: Equatable {
    case available
    /// No iCloud account, or one that can't be used now (restricted, still
    /// signing in, or iCloud couldn't say).
    case unavailable
}

/// What iCloud said when asked about the crew zone.
enum CrewZoneLook {
    /// There is no crew zone in this iCloud account.
    case noZone
    /// The zone is there, with its `business` record if it has one.
    case zone(business: CKRecord?)
    /// iCloud couldn't be asked (offline, signed out, busy).
    case couldNotAsk
}

/// What iCloud has of the records asked for by name. One it didn't answer for
/// is in neither.
struct CrewRecordsAgain {
    var records: [CKRecord] = []
    /// Not there any more.
    var gone: [String] = []
}

/// Why iCloud didn't take a change.
nonisolated enum CrewSendProblem: Equatable {
    /// iCloud has a newer copy; it came with the refusal, when iCloud sent it.
    case serverRecordChanged
    case zoneNotFound
    /// The record is gone from iCloud.
    case unknownItem
    case quotaExceeded
    case notSignedIn
    /// The engine tries again by itself (no network, busy, rate limited).
    case willRetry
    case other(code: Int)

    init(_ error: CKError) {
        switch error.code {
        case .serverRecordChanged: self = .serverRecordChanged
        case .zoneNotFound, .userDeletedZone: self = .zoneNotFound
        case .unknownItem: self = .unknownItem
        case .quotaExceeded: self = .quotaExceeded
        case .notAuthenticated: self = .notSignedIn
        case .networkFailure, .networkUnavailable, .serviceUnavailable, .requestRateLimited, .zoneBusy:
            self = .willRetry
        default: self = .other(code: error.code.rawValue)
        }
    }
}

/// A record iCloud didn't save, and iCloud's own copy when it sent one.
struct CrewFailedSave {
    var name: String
    var problem: CrewSendProblem
    var serverRecord: CKRecord?
}

/// A record deleted in iCloud, as a fetch reports it.
nonisolated struct CrewDeletedRecord: Equatable {
    var zoneName: String
    var name: String
    var type: String
}

/// What the engine reports, reduced to what `CrewSync` acts on.
enum CrewEngineEvent {
    /// The engine's state changed: keep it for the next launch.
    case stateUpdate(Data)
    case signedIn
    case signedOut
    case switchedAccounts
    /// A zone was deleted (by anyone, for any reason). Any zone's: the
    /// handler acts only on its own.
    case zoneDeleted(zoneName: String)
    case zoneSaved(zoneName: String)
    case zoneSaveFailed(zoneName: String, problem: CrewSendProblem)
    /// Records iCloud has that this device hadn't, and deletions.
    case fetched(records: [CKRecord], deletions: [CrewDeletedRecord])
    /// What a send did.
    case sent(saved: [CKRecord], failed: [CrewFailedSave], deleted: [String], failedDeletes: [String: CrewSendProblem])
    case willSend
    case didSend
    /// A fetch began, and it is over, whether or not iCloud answered.
    case willFetch
    case didFetch
    /// The fetch of one zone ended: all it had was handed over, unless it
    /// `failed`.
    case zoneFetchEnded(zoneName: String, failed: Bool)
}

/// The app's engine: `CKSyncEngine` on the crew container's private
/// database. Made only by `CrewSync`, and only when crew sharing is on and
/// iCloud may be used: making one makes the container object.
final class CloudCrewEngine: CrewEngine, CKSyncEngineDelegate {
    private let container: CKContainer
    private let zoneID = CKRecordZone.ID(zoneName: CrewSync.zoneName, ownerName: CKCurrentUserDefaultName)
    private var engine: CKSyncEngine?
    private weak var handler: (any CrewEngineHandler)?
    /// How the zone's last fetch failed, for `fetchNow`: the engine may tell only its delegate.
    private var zoneFetchError: CKError?

    init() {
        container = CKContainer(identifier: CrewSync.containerID)
    }

    func accountStatus() async -> CrewAccountStatus {
        let status = try? await container.accountStatus()
        return status == .available ? .available : .unavailable
    }

    func accountID() async -> String? { try? await container.userRecordID().recordName }

    func lookForZone() async -> CrewZoneLook {
        let database = container.privateCloudDatabase
        do {
            _ = try await database.recordZone(for: zoneID)
        } catch {
            return Self.saysZoneIsGone(error) ? .noZone : .couldNotAsk
        }
        do {
            return .zone(business: try await database.record(for: recordID(CrewBusiness.recordName)))
        } catch {
            if Self.saysZoneIsGone(error) { return .noZone }
            return (error as? CKError)?.code == .unknownItem ? .zone(business: nil) : .couldNotAsk
        }
    }

    /// Alone, or as the crew zone's own error in a partial failure.
    static func saysZoneIsGone(_ error: any Error) -> Bool {
        guard let error = error as? CKError else { return false }
        let zoneID = CKRecordZone.ID(zoneName: CrewSync.zoneName, ownerName: CKCurrentUserDefaultName)
        let code = (error.partialErrorsByItemID?[zoneID] as? CKError)?.code ?? error.code
        return code == .zoneNotFound || code == .userDeletedZone
    }

    func start(state: Data?, handler: any CrewEngineHandler) {
        self.handler = handler
        guard engine == nil else { return }
        let serialization = state.flatMap { try? JSONDecoder().decode(CKSyncEngine.State.Serialization.self, from: $0) }
        let configuration = CKSyncEngine.Configuration(database: container.privateCloudDatabase,
                                                       stateSerialization: serialization, delegate: self)
        engine = CKSyncEngine(configuration)
    }

    func queueZoneSave() {
        engine?.state.add(pendingDatabaseChanges: [.saveZone(CKRecordZone(zoneID: zoneID))])
    }

    func queue(saves: [String], deletes: [String]) {
        let changes = saves.map { CKSyncEngine.PendingRecordZoneChange.saveRecord(recordID($0)) }
            + deletes.map { CKSyncEngine.PendingRecordZoneChange.deleteRecord(recordID($0)) }
        guard !changes.isEmpty else { return }
        engine?.state.add(pendingRecordZoneChanges: changes)
    }

    func fetch(_ names: [String]) async throws -> CrewRecordsAgain {
        var answer = CrewRecordsAgain()
        // iCloud takes a few hundred at a time.
        for start in stride(from: 0, to: names.count, by: 100) {
            let ids = names[start..<min(start + 100, names.count)].map { recordID($0) }
            for (id, result) in try await container.privateCloudDatabase.records(for: ids) {
                switch result {
                case .success(let record): answer.records.append(record)
                case .failure(let error):
                    if (error as? CKError)?.code == .unknownItem { answer.gone.append(id.recordName) }
                }
            }
        }
        return answer
    }

    func fetchNow() async throws {
        guard let engine else { throw CKError(.networkUnavailable) }
        zoneFetchError = nil
        try await engine.fetchChanges(CKSyncEngine.FetchChangesOptions(scope: .zoneIDs([zoneID])))
        if let zoneFetchError { throw zoneFetchError }
    }

    func deleteZone() async throws {
        let (_, results) = try await container.privateCloudDatabase.modifyRecordZones(saving: [], deleting: [zoneID])
        if case .failure(let error) = results[zoneID] {
            // Not there, or already deleted by the user in iCloud's settings.
            if let code = (error as? CKError)?.code, code == .zoneNotFound || code == .userDeletedZone { return }
            throw error
        }
    }

    func stop() {
        handler = nil
        guard let engine else { return }
        self.engine = nil
        Task { await engine.cancelOperations() }
    }

    private func recordID(_ name: String) -> CKRecord.ID {
        CKRecord.ID(recordName: name, zoneID: zoneID)
    }

    // MARK: CKSyncEngineDelegate

    func handleEvent(_ event: CKSyncEngine.Event, syncEngine: CKSyncEngine) async {
        guard syncEngine === engine, let handler else { return }
        switch event {
        case .stateUpdate(let update):
            if let data = try? JSONEncoder().encode(update.stateSerialization) { handler.handle(.stateUpdate(data)) }
        case .accountChange(let change):
            switch change.changeType {
            case .signIn: handler.handle(.signedIn)
            case .signOut: handler.handle(.signedOut)
            case .switchAccounts: handler.handle(.switchedAccounts)
            @unknown default: break
            }
        case .fetchedDatabaseChanges(let changes):
            // Every zone's deletion goes to the handler, which acts only on
            // its own; any other zone's changes are no concern of crew sync.
            for deletion in changes.deletions {
                handler.handle(.zoneDeleted(zoneName: deletion.zoneID.zoneName))
            }
        case .fetchedRecordZoneChanges(let changes):
            let deletions = changes.deletions.map {
                CrewDeletedRecord(zoneName: $0.recordID.zoneID.zoneName, name: $0.recordID.recordName,
                                  type: $0.recordType)
            }
            handler.handle(.fetched(records: changes.modifications.map(\.record), deletions: deletions))
        case .didFetchRecordZoneChanges(let ended):
            if ended.zoneID.zoneName == CrewSync.zoneName { zoneFetchError = ended.error }
            handler.handle(.zoneFetchEnded(zoneName: ended.zoneID.zoneName, failed: ended.error != nil))
        case .sentDatabaseChanges(let sent):
            for zone in sent.savedZones { handler.handle(.zoneSaved(zoneName: zone.zoneID.zoneName)) }
            for failure in sent.failedZoneSaves {
                handler.handle(.zoneSaveFailed(zoneName: failure.zone.zoneID.zoneName,
                                               problem: CrewSendProblem(failure.error)))
            }
        case .sentRecordZoneChanges(let sent):
            let failed = sent.failedRecordSaves.map {
                CrewFailedSave(name: $0.record.recordID.recordName, problem: CrewSendProblem($0.error),
                               serverRecord: $0.error.serverRecord)
            }
            var failedDeletes: [String: CrewSendProblem] = [:]
            for (id, error) in sent.failedRecordDeletes { failedDeletes[id.recordName] = CrewSendProblem(error) }
            handler.handle(.sent(saved: sent.savedRecords, failed: failed,
                                 deleted: sent.deletedRecordIDs.map(\.recordName), failedDeletes: failedDeletes))
        case .willSendChanges:
            handler.handle(.willSend)
        case .didSendChanges:
            handler.handle(.didSend)
        case .willFetchChanges:
            handler.handle(.willFetch)
        case .didFetchChanges:
            handler.handle(.didFetch)
        default:
            break
        }
    }

    func nextRecordZoneChangeBatch(_ context: CKSyncEngine.SendChangesContext,
                                   syncEngine: CKSyncEngine) async -> CKSyncEngine.RecordZoneChangeBatch? {
        let changes = syncEngine.state.pendingRecordZoneChanges.filter {
            context.options.scope.contains($0) && Self.zone(of: $0) == zoneID
        }
        guard !changes.isEmpty else { return nil }
        let outgoing = Self.split(changes, by: handler)
        if !outgoing.unwanted.isEmpty { syncEngine.state.remove(pendingRecordZoneChanges: outgoing.unwanted) }
        guard !outgoing.sendable.isEmpty else { return nil }
        let ready = CrewRecordsToSend(records: outgoing.records)
        return await CKSyncEngine.RecordZoneChangeBatch(pendingChanges: outgoing.sendable) { ready.records[$0] }
    }

    struct Outgoing {
        var sendable: [CKSyncEngine.PendingRecordZoneChange] = []
        /// Dropped from what's pending rather than sent.
        var unwanted: [CKSyncEngine.PendingRecordZoneChange] = []
        /// The records to save, built here, on the main actor.
        var records: [CKRecord.ID: CKRecord] = [:]
    }

    /// The last check before anything leaves: a save goes only with the record
    /// `handler` has for it, a delete only if it may (`mayDelete`), and with no
    /// handler nothing does.
    static func split(_ changes: [CKSyncEngine.PendingRecordZoneChange], by handler: (any CrewEngineHandler)?) -> Outgoing {
        var outgoing = Outgoing()
        for change in changes {
            var goes = true
            if case .deleteRecord(let id) = change { goes = handler?.mayDelete(named: id.recordName) == true }
            if case .saveRecord(let id) = change {
                outgoing.records[id] = handler?.record(named: id.recordName)
                goes = outgoing.records[id] != nil
            }
            if goes { outgoing.sendable.append(change) } else { outgoing.unwanted.append(change) }
        }
        return outgoing
    }

    func nextFetchChangesOptions(_ context: CKSyncEngine.FetchChangesContext,
                                 syncEngine: CKSyncEngine) async -> CKSyncEngine.FetchChangesOptions {
        // Only the crew zone, even though this container has no other: the
        // engine would otherwise fetch every zone in the database.
        var options = context.options
        options.scope = .zoneIDs([zoneID])
        return options
    }

    private static func zone(of change: CKSyncEngine.PendingRecordZoneChange) -> CKRecordZone.ID? {
        switch change {
        case .saveRecord(let id), .deleteRecord(let id): id.zoneID
        @unknown default: nil
        }
    }
}

/// The records of one batch, built on the main actor and only read after:
/// the batch asks for them off it.
private nonisolated final class CrewRecordsToSend: @unchecked Sendable {
    let records: [CKRecord.ID: CKRecord]
    init(records: [CKRecord.ID: CKRecord]) { self.records = records }
}
