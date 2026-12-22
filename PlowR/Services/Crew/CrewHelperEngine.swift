import CloudKit
import Foundation
import OSLog

/// Everything a helper's phone asks of iCloud for crew sharing, and the only
/// way it asks: accepting an invite, reading the joined zone, checking
/// whether it is still there, saving this person's own work in it, and
/// leaving. The app's is `CloudCrewHelperEngine`; tests pass a fake, so no
/// test reaches iCloud.
///
/// It takes names to save, never a record, and has no way to delete one or
/// to change a zone. The one delete a helper's phone makes is of its own
/// place on the crew (`leave`).
@MainActor
protocol CrewHelperEngine: AnyObject {
    /// Whether an iCloud account can use the crew container now.
    func accountStatus() async -> CrewHelperAccount
    /// Accepts the invite's share, from what was held when it was tapped
    /// (`held`, which must be that invite's). The people on the share,
    /// which iCloud hands back, are never passed on.
    func accept(_ invite: CrewInvite, held: CrewHeldInvite?) async -> CrewAcceptAnswer
    /// Starts reading `zone` from `state` (the engine's last saved state,
    /// nil to read everything). Events go to `handler`. Returns false when
    /// a state was given and can't be used, so everything is read.
    func start(zone: CrewZoneIdentity, state: Data?, handler: any CrewHelperEngineHandler) -> Bool
    /// One fetch of the joined zone: returns when it has finished, after its
    /// events were handled, or throws a `CrewFetchProblem`.
    func fetchNow() async throws
    /// Asks iCloud directly whether this account can still read `zone`.
    func lookForZone(_ zone: CrewZoneIdentity) async -> CrewHelperLook
    /// Records to save when iOS allows, by name: the handler is asked for
    /// each when it goes (`record(named:)`). Asking twice is harmless.
    func queue(saves names: [String])
    /// Sends what is queued now: returns when that has finished, after its
    /// events were handled, or throws a `CrewHelperSendProblem`.
    func sendNow() async throws
    /// Who the signed-in account is to the crew; nil when iCloud can't say now.
    func whoAmI(_ zone: CrewZoneIdentity) async -> CrewHelperIdentity?
    /// Takes this person off the crew.
    func leave(_ zone: CrewZoneIdentity) async -> CrewLeaveAnswer
    /// Stops: nothing more is fetched, and no event comes. It can be
    /// started again.
    func stop()
    /// Returns once what `stop()` cancelled has ended: two engines shouldn't
    /// work on one database at a time.
    func finishStopping() async
}

@MainActor
protocol CrewHelperEngineHandler: AnyObject {
    func handle(_ event: CrewHelperEvent)
    /// The record to save under a queued name, as it is now; nil when it is
    /// no longer to be sent.
    func record(named name: String) -> CKRecord?
}

/// What the engine reports, reduced to what `CrewHelperSync` acts on. In the
/// shared database every owner's zone has the same name, so every event says
/// whose zone it is about.
enum CrewHelperEvent {
    /// The engine's state changed: keep it for the next launch.
    case stateUpdate(Data)
    case signedIn
    case signedOut
    case switchedAccounts
    case zoneDeleted(CrewZoneIdentity)
    /// Records iCloud has that this device hadn't, and deletions.
    case fetched(records: [CKRecord], deletions: [CrewHelperDeletion])
    /// A fetch of one zone ended: without error, or with a problem.
    case zoneFetchEnded(CrewZoneIdentity, problem: CrewFetchProblem?)
    /// What a send came to: the records as iCloud now has them, and those
    /// it didn't save.
    case sent(saved: [CKRecord], failed: [CrewHelperFailedSave])
}

/// A record deleted in iCloud, as a fetch reports it.
nonisolated struct CrewHelperDeletion: Equatable {
    var zone: CrewZoneIdentity
    var name: String
}

/// Whether this phone has an iCloud account to read with.
nonisolated enum CrewHelperAccount: Equatable {
    case available
    /// Nobody is signed in to iCloud, or the account isn't allowed to use it.
    case none
    /// iCloud couldn't say, or the account isn't ready just now. Not the
    /// same as signed out: the routes stay, and it is asked again.
    case couldNotSay
}

/// What accepting an invite came to.
nonisolated enum CrewAcceptAnswer: Equatable {
    case accepted
    case noAccount
    case couldNotReach
    /// iCloud said no: sent to another Apple Account, cancelled, or gone.
    case refused
}

/// What iCloud said when asked for the joined zone.
nonisolated enum CrewHelperLook: Equatable {
    case there
    /// Not there, or not this account's to read.
    case notThere
    case couldNotAsk
}

/// What leaving a crew came to.
nonisolated enum CrewLeaveAnswer: Equatable {
    case left
    /// Already off the crew: removed, or sharing stopped.
    case notThere
    case couldNotAsk
}

/// Why a fetch of the joined zone didn't finish.
nonisolated enum CrewFetchProblem: Error, Equatable {
    /// The zone or the share is not there for this account. Never enough by
    /// itself to end a membership (`CrewHelperSync`, "check before wiping").
    case zoneNotThere
    case couldNotReach
    case notSignedIn
    case other(code: Int)

    init(_ error: any Error, zoneID: CKRecordZone.ID?) {
        guard let error = Self.cause(error, zoneID: zoneID) else {
            self = .other(code: (error as NSError).code)
            return
        }
        if Self.saysNotThere(error) {
            self = .zoneNotThere
            return
        }
        switch error.code {
        case .networkFailure, .networkUnavailable, .serviceUnavailable, .requestRateLimited, .zoneBusy,
             .accountTemporarilyUnavailable:
            self = .couldNotReach
        case .notAuthenticated: self = .notSignedIn
        default: self = .other(code: error.code.rawValue)
        }
    }

    /// The codes that mean "not there, or not this account's". Kept short on
    /// purpose: what a removed helper's phone is really told isn't known
    /// yet, and any other code is "could not ask", which wipes nothing.
    static func saysNotThere(_ error: any Error, zoneID: CKRecordZone.ID? = nil) -> Bool {
        guard let code = cause(error, zoneID: zoneID)?.code else { return false }
        return code == .zoneNotFound || code == .userDeletedZone || code == .unknownItem
    }

    /// The zone's own error, out of a partial failure.
    private static func cause(_ error: any Error, zoneID: CKRecordZone.ID?) -> CKError? {
        guard let error = error as? CKError else { return nil }
        guard error.code == .partialFailure, let zoneID,
              let inner = error.partialErrorsByItemID?[zoneID] as? CKError else { return error }
        return inner
    }
}

/// What accepting a tapped invite needs: its metadata, kept with the invite
/// in `CrewHelperSync` and dropped with it. A Join reads it at the start of
/// its turn, so a link tapped while it waits can't take it away. It names
/// the people on the share, so nothing else ever holds it.
final class CrewHeldInvite {
    let invite: CrewInvite
    let metadata: CKShare.Metadata?

    init(_ invite: CrewInvite, metadata: CKShare.Metadata?) {
        self.invite = invite
        self.metadata = metadata
    }
}

extension CrewInvite {
    /// The invite as a plain value. Nobody on the share but its owner is read.
    init(_ metadata: CKShare.Metadata) {
        let share = metadata.share
        let owner = metadata.ownerIdentity.nameComponents
        self.init(
            containerID: metadata.containerIdentifier,
            zoneName: share.recordID.zoneID.zoneName,
            zoneOwnerName: share.recordID.zoneID.ownerName,
            shareTitle: share[CKShare.SystemFieldKey.title] as? String ?? "",
            ownerName: owner.map { PersonNameComponentsFormatter.localizedString(from: $0, style: .default) } ?? "",
            isZoneWide: share.recordID.recordName == CKRecordNameZoneWideShare,
            status: Status(metadata.participantStatus),
            isOwner: metadata.participantRole == .owner,
            permission: Permission(metadata.participantPermission))
    }
}

extension CrewInvite.Status {
    nonisolated init(_ status: CKShare.ParticipantAcceptanceStatus) {
        switch status {
        case .pending: self = .pending
        case .accepted: self = .accepted
        case .removed: self = .removed
        default: self = .unknown
        }
    }
}

extension CrewInvite.Permission {
    nonisolated init(_ permission: CKShare.ParticipantPermission) {
        switch permission {
        case .none: self = .none
        case .readOnly: self = .readOnly
        case .readWrite: self = .readWrite
        default: self = .unknown
        }
    }
}

extension CrewZoneIdentity {
    nonisolated init(_ id: CKRecordZone.ID) { self.init(name: id.zoneName, ownerName: id.ownerName) }
    nonisolated var zoneID: CKRecordZone.ID { CKRecordZone.ID(zoneName: name, ownerName: ownerName) }
}

/// The app's engine: `CKSyncEngine` on the crew container's **shared**
/// database, reading one zone and saving a helper's own work in it. Made only by `CrewHelperSync`, and only for
/// someone joining or already on a crew: making one makes the container
/// object.
final class CloudCrewHelperEngine: CrewHelperEngine, CKSyncEngineDelegate {
    private let container = CKContainer(identifier: CrewSync.containerID)
    private var engine: CKSyncEngine?
    private var stopping: Task<Void, Never>?
    private var zoneID: CKRecordZone.ID?
    private weak var handler: (any CrewHelperEngineHandler)?
    /// What the fetch in progress said about the zone, for `fetchNow`.
    private var zoneProblem: CrewFetchProblem?
    private static let log = Logger(subsystem: "Scoops.PlowR", category: "Crew")

    func accountStatus() async -> CrewHelperAccount {
        switch try? await container.accountStatus() {
        case .available: .available
        case .noAccount, .restricted: .none
        default: .couldNotSay
        }
    }

    func accept(_ invite: CrewInvite, held: CrewHeldInvite?) async -> CrewAcceptAnswer {
        guard let held, held.invite == invite, let metadata = held.metadata else { return .refused }
        do {
            // The share it returns lists every helper: dropped here.
            _ = try await container.accept(metadata)
            return .accepted
        } catch {
            Self.note("accept", error)
            switch CrewFetchProblem(error, zoneID: nil) {
            case .couldNotReach: return .couldNotReach
            case .notSignedIn: return .noAccount
            case .zoneNotThere, .other: return .refused
            }
        }
    }

    func start(zone: CrewZoneIdentity, state: Data?, handler: any CrewHelperEngineHandler) -> Bool {
        self.handler = handler
        guard engine == nil else { return true }
        zoneID = zone.zoneID
        let serialization = state.flatMap { try? JSONDecoder().decode(CKSyncEngine.State.Serialization.self, from: $0) }
        engine = CKSyncEngine(CKSyncEngine.Configuration(database: container.sharedCloudDatabase,
                                                         stateSerialization: serialization, delegate: self))
        return state == nil || serialization != nil
    }

    func fetchNow() async throws {
        guard let engine, let zoneID else { throw CrewFetchProblem.couldNotReach }
        zoneProblem = nil
        do {
            try await engine.fetchChanges(CKSyncEngine.FetchChangesOptions(scope: .zoneIDs([zoneID])))
        } catch {
            Self.note("fetch", error)
            throw CrewFetchProblem(error, zoneID: zoneID)
        }
        if let zoneProblem { throw zoneProblem }
    }

    func lookForZone(_ zone: CrewZoneIdentity) async -> CrewHelperLook {
        do {
            _ = try await container.sharedCloudDatabase.recordZone(for: zone.zoneID)
            return .there
        } catch {
            Self.note("look", error)
            return CrewFetchProblem.saysNotThere(error, zoneID: zone.zoneID) ? .notThere : .couldNotAsk
        }
    }

    /// Deleting the share from the shared database takes only this person
    /// off it (CKShare.h). It is the one delete here, and of that one
    /// record: never the zone, never a route.
    func leave(_ zone: CrewZoneIdentity) async -> CrewLeaveAnswer {
        let share = CKRecord.ID(recordName: CKRecordNameZoneWideShare, zoneID: zone.zoneID)
        do {
            _ = try await container.sharedCloudDatabase.deleteRecord(withID: share)
            return .left
        } catch {
            Self.note("leave", error)
            return CrewFetchProblem.saysNotThere(error, zoneID: zone.zoneID) ? .notThere : .couldNotAsk
        }
    }

    func queue(saves names: [String]) {
        guard let engine, let zoneID, !names.isEmpty else { return }
        engine.state.add(pendingRecordZoneChanges: names.map {
            .saveRecord(CKRecord.ID(recordName: $0, zoneID: zoneID))
        })
    }

    /// Never called while an event is being handled: the engine would wait
    /// on itself.
    func sendNow() async throws {
        guard let engine, let zoneID else { throw CrewHelperSendProblem.couldNotReach }
        do {
            try await engine.sendChanges(CKSyncEngine.SendChangesOptions(scope: .zoneIDs([zoneID])))
        } catch {
            Self.note("send", error)
            throw CrewHelperSendProblem(error)
        }
    }

    /// The share lists every helper: only this person's own place is read.
    func whoAmI(_ zone: CrewZoneIdentity) async -> CrewHelperIdentity? {
        let memberID: String
        do {
            memberID = try await container.userRecordID().recordName
        } catch {
            Self.note("who", error)
            return nil
        }
        // iCloud's stand-in for "whoever is signed in" is nobody's ID.
        guard !memberID.isEmpty, memberID != CKCurrentUserDefaultName else { return nil }
        let id = CKRecord.ID(recordName: CKRecordNameZoneWideShare, zoneID: zone.zoneID)
        let share: CKShare
        do {
            guard let found = try await container.sharedCloudDatabase.record(for: id) as? CKShare else {
                return CrewHelperIdentity(memberID: memberID, memberName: nil)
            }
            share = found
        } catch {
            Self.note("name", error)
            return CrewHelperIdentity(memberID: memberID, memberName: nil)
        }
        let name = share.currentUserParticipant?.userIdentity.nameComponents
        return CrewHelperIdentity(
            memberID: memberID,
            memberName: name.map { PersonNameComponentsFormatter.localizedString(from: $0, style: .default) } ?? "")
    }

    func stop() {
        handler = nil
        guard let engine else { return }
        self.engine = nil
        stopping = Task { await engine.cancelOperations() }
    }

    func finishStopping() async {
        await stopping?.value
        stopping = nil
    }

    /// Debug only: which code iCloud gave, never the zone, whose owner name
    /// is an account identifier.
    private static func note(_ what: String, _ error: any Error) {
        #if DEBUG
        let code = (error as NSError).code
        log.debug("Helper \(what, privacy: .public) failed: code \(code, privacy: .public)")
        #endif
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
            for deletion in changes.deletions { handler.handle(.zoneDeleted(CrewZoneIdentity(deletion.zoneID))) }
        case .fetchedRecordZoneChanges(let changes):
            let deletions = changes.deletions.map {
                CrewHelperDeletion(zone: CrewZoneIdentity($0.recordID.zoneID), name: $0.recordID.recordName)
            }
            handler.handle(.fetched(records: changes.modifications.map(\.record), deletions: deletions))
        case .didFetchRecordZoneChanges(let ended):
            let problem = ended.error.map { CrewFetchProblem($0, zoneID: ended.zoneID) }
            if let error = ended.error { Self.note("zone fetch", error) }
            if ended.zoneID == zoneID { zoneProblem = problem }
            handler.handle(.zoneFetchEnded(CrewZoneIdentity(ended.zoneID), problem: problem))
        case .sentRecordZoneChanges(let sent):
            let failed = sent.failedRecordSaves.map { failure in
                Self.note("save", failure.error)
                return CrewHelperFailedSave(name: failure.record.recordID.recordName,
                                            problem: CrewHelperSendProblem(failure.error),
                                            serverRecord: failure.error.serverRecord)
            }
            handler.handle(.sent(saved: sent.savedRecords, failed: failed))
        default:
            break
        }
    }

    /// One batch. The records are built here, on the main actor, each as it
    /// is now; a name no longer to be sent leaves the queue. Asked again
    /// until it has none.
    func nextRecordZoneChangeBatch(_ context: CKSyncEngine.SendChangesContext,
                                   syncEngine: CKSyncEngine) async -> CKSyncEngine.RecordZoneChangeBatch? {
        guard syncEngine === engine, let handler, let zoneID else { return nil }
        let zone = CrewZoneIdentity(zoneID)
        var names: [String] = []
        var refused: [CKSyncEngine.PendingRecordZoneChange] = []
        for change in syncEngine.state.pendingRecordZoneChanges where context.options.scope.contains(change) {
            if case .saveRecord(let id) = change, CrewHelperOutgoing.allows(change, in: zone) {
                names.append(id.recordName)
            } else {
                refused.append(change)
            }
        }
        var records: [CKRecord.ID: CKRecord] = [:]
        var dropped: [CKSyncEngine.PendingRecordZoneChange] = []
        while records.isEmpty, !names.isEmpty {
            let next = CrewHelperOutgoing.next(of: names)
            names.removeAll { next.contains($0) }
            for name in next {
                let id = CKRecord.ID(recordName: name, zoneID: zoneID)
                guard let record = handler.record(named: name) else {
                    dropped.append(.saveRecord(id))
                    continue
                }
                if record.recordID == id, CrewHelperOutgoing.allows(record, in: zone) {
                    records[id] = record
                } else {
                    refused.append(.saveRecord(id))
                }
            }
        }
        if !(refused + dropped).isEmpty { syncEngine.state.remove(pendingRecordZoneChanges: refused + dropped) }
        assert(refused.isEmpty, "A helper's phone tried to send something that isn't its own work")
        guard !records.isEmpty else { return nil }
        let ready = CrewHelperRecordsToSend(records: records)
        return await CKSyncEngine.RecordZoneChangeBatch(
            pendingChanges: records.keys.map { .saveRecord($0) }) { ready.records[$0] }
    }

    func nextFetchChangesOptions(_ context: CKSyncEngine.FetchChangesContext,
                                 syncEngine: CKSyncEngine) async -> CKSyncEngine.FetchChangesOptions {
        var options = context.options
        options.scope = .zoneIDs(zoneID.map { [$0] } ?? [])
        return options
    }
}

/// The records of one batch, built on the main actor and only read after:
/// the batch asks for them off it.
private nonisolated final class CrewHelperRecordsToSend: @unchecked Sendable {
    let records: [CKRecord.ID: CKRecord]
    init(records: [CKRecord.ID: CKRecord]) { self.records = records }
}
