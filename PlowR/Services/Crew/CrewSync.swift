import CloudKit
import CoreData
import Foundation
import OSLog
import SwiftData

/// Crew sharing's sync, on the business's side: keeps the `PlowRCrew` zone
/// in the crew container (`iCloud.com.Scoops.PlowR.crew`) in step with what
/// `CrewProjector` says crew may see, and keeps what crew send back for the
/// import that comes later. The only type that talks to the crew container.
///
/// **Off in a release build.** Its switch is a Debug-only setting
/// (Settings > Developer); with it off nothing is made: no engine, no
/// container object, no request. Even on, it does nothing under tests or in
/// the offline demo (`PlowRApp.skipsCloudKit`), on a device with iCloud sync
/// turned off (`DeviceSync`: such a device holds only what was made on it),
/// with nobody signed in to iCloud, or for a business not on Pro that has no
/// zone yet.
///
/// It runs after store saves and iCloud's changes, and when the app comes to
/// the front, like `CalendarSync`: no screen calls it. Bursts of saves fold
/// into one pass; a pass that finds nothing changed sends nothing.
@MainActor
@Observable
final class CrewSync: CrewEngineHandler {
    static let containerID = "iCloud.com.Scoops.PlowR.crew"
    static let zoneName = "PlowRCrew"
    /// The Debug switch, in standard preferences.
    static let switchKey = "crewSyncDebugOn"
    /// The oldest PlowR that can run a crew's routes, tied to the crew
    /// format, never to this build's version (an owner's update would
    /// otherwise lock every helper out until they updated too). The first
    /// version with crew mode sets it when crew mode ships.
    static let minimumAppVersion = "2.2.0"

    static let shared = CrewSync(dependencies: Dependencies())

    /// Where crew sharing stands, for Settings > Crew and Check PlowR later.
    enum Status: Equatable {
        /// Switched off, signed out of PlowR, or never allowed here.
        case off
        case idle
        case sending
        case problem(Problem)
    }

    enum Problem: Equatable {
        /// iCloud sync is off on this device (Remove from This Device).
        case syncOffHere
        case notSignedIn
        /// Not on Pro and nothing shared yet.
        case needsPro
        case iCloudFull
        /// The zone was deleted elsewhere: stopped until turned on again.
        case zoneDeleted
        /// iCloud refused a change for another reason (its error code).
        case couldNotSend(code: Int)
    }

    /// What it needs from the app; tests pass their own.
    struct Dependencies {
        var defaults: UserDefaults = .standard
        var files: CrewSyncFiles = .app
        var skipsCloudKit: () -> Bool = { PlowRApp.skipsCloudKit }
        var syncOff: () -> Bool = { DeviceSync.isOff() || DeviceSync.isRemovalPending() }
        var plan: () -> Access.Plan = { Subscription.shared.plan }
        var makeEngine: @MainActor () -> any CrewEngine = { CloudCrewEngine() }
        var delay: Duration = .seconds(2)
    }

    private(set) var status: Status = .off

    /// The signed-in business. Nothing is published while it's empty.
    @ObservationIgnored var operatorID = "" {
        didSet { if operatorID != oldValue { switchBusiness() } }
    }

    @ObservationIgnored private let dependencies: Dependencies
    @ObservationIgnored private var context: ModelContext?
    @ObservationIgnored private var state = CrewSyncState()
    @ObservationIgnored private var engine: (any CrewEngine)?
    @ObservationIgnored private var engineStarted = false
    @ObservationIgnored private var zoneSaveQueued = false
    @ObservationIgnored private var sendProblem: Problem?
    @ObservationIgnored private var pending: Task<Void, Never>?
    @ObservationIgnored private var passRunning = false
    @ObservationIgnored private var passAgain = false
    /// Erased (Delete Account & Data): nothing more until the next launch or
    /// the switch is turned on again, so a save during the erase can't bring
    /// the zone back.
    @ObservationIgnored private var erased = false
    @ObservationIgnored private var observers: [any NSObjectProtocol] = []
    private static let log = Logger(subsystem: "Scoops.PlowR", category: "Crew")

    init(dependencies: Dependencies) {
        self.dependencies = dependencies
    }

    private var zoneID: CKRecordZone.ID {
        CKRecordZone.ID(zoneName: Self.zoneName, ownerName: CKCurrentUserDefaultName)
    }

    // MARK: The switch

    /// Crew sync's switch: a stored setting only a Debug build reads. In a
    /// release build it is always off.
    var isSwitchOn: Bool {
        #if DEBUG
        return dependencies.defaults.bool(forKey: Self.switchKey)
        #else
        return false
        #endif
    }

    #if DEBUG
    /// Settings > Developer. On again after a zone delete or an erase starts afresh.
    func setSwitch(_ on: Bool) {
        dependencies.defaults.set(on, forKey: Self.switchKey)
        if on {
            erased = false
            if state.stoppedAfterZoneDelete {
                state.stoppedAfterZoneDelete = false
                saveState()
            }
            scheduleSync()
        } else {
            turnOff()
        }
    }
    #endif

    // MARK: Running

    /// Follows the store: its saves and iCloud's changes start a pass. Adds
    /// observers only; nothing is asked of iCloud until a pass finds the
    /// switch on.
    func configure(context: ModelContext, observingSaves: Bool = true) {
        self.context = context
        guard observingSaves, observers.isEmpty else { return }
        // Never making the poster wait (MainActorNotice).
        for name in [ModelContext.didSave, Notification.Name.NSPersistentStoreRemoteChange] {
            observers.append(NotificationCenter.default.addObserver(forName: name, object: nil, queue: nil) { [weak self] _ in
                MainActorNotice.run { [weak self] in self?.scheduleSync() }
            })
        }
    }

    /// A pass once things settle: an edit or an iCloud import saves several
    /// times in a row. Does nothing at all with the switch off.
    func scheduleSync() {
        guard isSwitchOn else { return }
        pending?.cancel()
        pending = Task { [weak self, delay = dependencies.delay] in
            try? await Task.sleep(for: delay)
            guard !Task.isCancelled else { return }
            await self?.publishNow()
        }
    }

    /// A pass now. One at a time: asked during one, it runs once more after.
    func publishNow() async {
        pending?.cancel()
        if passRunning {
            passAgain = true
            return
        }
        passRunning = true
        defer { passRunning = false }
        repeat {
            passAgain = false
            await pass()
        } while passAgain
    }

    private func pass() async {
        guard isSwitchOn, !dependencies.skipsCloudKit(), !erased, !operatorID.isEmpty, let context else {
            return turnOff()
        }
        if state.stoppedAfterZoneDelete { return stopEngine(.zoneDeleted) }
        if dependencies.syncOff() { return stopEngine(.syncOffHere) }
        let input: Input
        do {
            input = try Input(context: context, operatorID: operatorID, plan: dependencies.plan())
        } catch {
            // Never publish from a fetch that failed: it would read as
            // every route deleted.
            Self.log.error("Crew sync couldn't read the store: \(error.localizedDescription, privacy: .public)")
            return
        }
        let hasZone = state.zoneSaved || !state.sent.isEmpty
        guard input.access.canShareWithCrew || hasZone else { return stopEngine(.needsPro) }

        let engine = self.engine ?? makeEngine()
        if !engineStarted {
            let business = operatorID
            let account = await engine.accountStatus()
            // Signed out, switched off or another business while waiting.
            guard engine === self.engine, business == operatorID else { return }
            guard account == .available else {
                status = .problem(.notSignedIn)
                return
            }
            engine.start(state: state.engineState, handler: self)
            engineStarted = true
        }
        publish(input, to: engine)
    }

    /// What the projector reads, fetched once per pass.
    private struct Input {
        var routes: [PlowRoute]
        var clients: [Client]
        var catalog: [ServiceItem]
        var profile: BusinessProfile?
        var access: Access

        init(context: ModelContext, operatorID: String, plan: Access.Plan) throws {
            routes = try context.fetch(FetchDescriptor<PlowRoute>(predicate: #Predicate { $0.operatorID == operatorID }))
            clients = try context.fetch(FetchDescriptor<Client>(predicate: #Predicate { $0.operatorID == operatorID }))
            catalog = try context.fetch(FetchDescriptor<ServiceItem>(predicate: #Predicate { $0.operatorID == operatorID }))
            profile = BusinessProfiles.current(try context.fetch(FetchDescriptor<BusinessProfile>()), operatorID: operatorID)
            access = Access(plan: plan, clients: clients, operatorID: operatorID)
        }
    }

    private func publish(_ input: Input, to engine: any CrewEngine) {
        let wanted = CrewProjector.records(operatorID: operatorID, routes: input.routes, clients: input.clients,
                                           catalog: input.catalog, profile: input.profile, access: input.access,
                                           minimumAppVersion: Self.minimumAppVersion)
        if !state.zoneSaved && !zoneSaveQueued {
            engine.queueZoneSave()
            zoneSaveQueued = true
        }
        let diff = CrewDiff(sent: state.sentRecords, wanted: wanted)
        if !diff.isEmpty {
            for record in diff.saves { state.sent[record.name] = CrewStoredRecord(record) }
            for name in diff.deletes {
                state.sent[name] = nil
                state.serverFields[name] = nil
            }
            saveState()
            engine.queue(saves: diff.saves.map(\.name), deletes: diff.deletes)
        }
        if status != .sending { status = sendProblem.map { .problem($0) } ?? .idle }
    }

    private func makeEngine() -> any CrewEngine {
        let engine = dependencies.makeEngine()
        self.engine = engine
        engineStarted = false
        return engine
    }

    /// Stops the engine (nothing more sent or fetched) and says why.
    private func stopEngine(_ problem: Problem?) {
        engine?.stop()
        engine = nil
        engineStarted = false
        zoneSaveQueued = false
        status = problem.map { .problem($0) } ?? .off
    }

    private func turnOff() {
        pending?.cancel()
        stopEngine(nil)
    }

    /// Another business signed in (or none): its own state, its own engine.
    private func switchBusiness() {
        stopEngine(nil)
        sendProblem = nil
        state = operatorID.isEmpty ? CrewSyncState() : dependencies.files.load(for: operatorID)
        scheduleSync()
    }

    private func saveState() {
        guard !operatorID.isEmpty else { return }
        do {
            try dependencies.files.save(state, for: operatorID)
        } catch {
            Self.log.error("Crew sync couldn't keep its state: \(error.localizedDescription, privacy: .public)")
        }
    }

    // MARK: CrewEngineHandler

    func record(named name: String) -> CKRecord? {
        guard let wanted = state.sent[name] else { return nil }
        let base = state.serverFields[name].flatMap { CrewCloudRecord.record(fromSystemFields: $0) }
        return CrewCloudRecord.ckRecord(from: wanted.record, zoneID: zoneID, base: base)
    }

    func handle(_ event: CrewEngineEvent) {
        switch event {
        case .stateUpdate(let data):
            state.engineState = data
        case .signedIn:
            scheduleSync()
            return
        case .signedOut, .switchedAccounts:
            // What was sent went to the other account's zone: start afresh.
            state = CrewSyncState(stoppedAfterZoneDelete: state.stoppedAfterZoneDelete)
            stopEngine(.notSignedIn)
            sendProblem = nil
            if case .switchedAccounts = event { scheduleSync() }
        case .zoneDeleted(let zoneName):
            // Only ever its own zone: another zone's deletion is not crew sync's.
            guard zoneName == Self.zoneName else { return }
            state = CrewSyncState(stoppedAfterZoneDelete: true)
            removeInboxPhotos()
            stopEngine(.zoneDeleted)
        case .zoneSaved(let zoneName):
            guard zoneName == Self.zoneName else { return }
            state.zoneSaved = true
            zoneSaveQueued = false
        case .zoneSaveFailed(let zoneName, let problem):
            guard zoneName == Self.zoneName else { return }
            zoneSaveQueued = false
            note(problem)
        case .fetched(let records, let deletions):
            fetched(records, deletions: deletions)
        case .sent(let saved, let failed, let deleted, _):
            sent(saved: saved, failed: failed, deleted: deleted)
        case .willSend:
            status = .sending
            return
        case .didSend:
            if status == .sending { status = sendProblem.map { .problem($0) } ?? .idle }
            return
        }
        saveState()
    }

    private func isOwn(_ zone: CKRecordZone.ID) -> Bool { zone.zoneName == Self.zoneName }

    private func fetched(_ records: [CKRecord], deletions: [CrewDeletedRecord]) {
        var resend: [String] = []
        for ck in records where isOwn(ck.recordID.zoneID) {
            guard let (record, image) = CrewCloudRecord.crewRecord(from: ck) else { continue }
            if CrewRecordType.projectedTypes.contains(record.type) {
                // An owner record iCloud has: kept to re-save from. If it
                // differs from what this device sent (crew wrote to it, or
                // another owner device with older data did), it is put back.
                state.serverFields[record.name] = CrewCloudRecord.systemFields(of: ck)
                if let wanted = state.sent[record.name]?.record, wanted != record { resend.append(record.name) }
            } else {
                receive(record, imageFile: image)
            }
        }
        for deletion in deletions where deletion.zoneName == Self.zoneName {
            if state.sent[deletion.name] != nil {
                // An owner record deleted by someone else: put back, as new.
                state.serverFields[deletion.name] = nil
                resend.append(deletion.name)
            } else if state.inbox.removeValue(forKey: deletion.name) != nil {
                dependencies.files.removePhoto(named: deletion.name, for: operatorID)
            }
        }
        if !resend.isEmpty { engine?.queue(saves: resend, deletes: []) }
    }

    private func sent(saved: [CKRecord], failed: [CrewFailedSave], deleted: [String]) {
        for ck in saved where isOwn(ck.recordID.zoneID) {
            state.serverFields[ck.recordID.recordName] = CrewCloudRecord.systemFields(of: ck)
        }
        for name in deleted { state.serverFields[name] = nil }
        var resend: [String] = []
        for failure in failed {
            switch failure.problem {
            case .serverRecordChanged:
                // iCloud's copy wins as the base; the local fields go on it
                // and are sent again only if they still differ.
                guard let server = failure.serverRecord, isOwn(server.recordID.zoneID) else { continue }
                state.serverFields[failure.name] = CrewCloudRecord.systemFields(of: server)
                let theirs = CrewCloudRecord.crewRecord(from: server)?.record
                if let wanted = state.sent[failure.name]?.record, wanted != theirs { resend.append(failure.name) }
            case .zoneNotFound:
                // Gone from iCloud: made again, and everything sent again.
                state.zoneSaved = false
                state.serverFields = [:]
                if !zoneSaveQueued {
                    engine?.queueZoneSave()
                    zoneSaveQueued = true
                }
                resend.append(failure.name)
            case .unknownItem:
                state.serverFields[failure.name] = nil
                resend.append(failure.name)
            case .willRetry:
                continue
            case .quotaExceeded, .notSignedIn, .other:
                // Forgotten as sent, so the next pass offers it again.
                state.sent[failure.name] = nil
                note(failure.problem)
            }
        }
        if failed.isEmpty && !saved.isEmpty { sendProblem = nil }
        if !resend.isEmpty { engine?.queue(saves: resend, deletes: []) }
    }

    private func note(_ problem: CrewSendProblem) {
        switch problem {
        case .quotaExceeded: sendProblem = .iCloudFull
        case .notSignedIn: sendProblem = .notSignedIn
        case .other(let code): sendProblem = .couldNotSend(code: code)
        case .serverRecordChanged, .zoneNotFound, .unknownItem, .willRetry: return
        }
        if let sendProblem { status = .problem(sendProblem) }
    }

    // MARK: What crew send

    /// The one place the crew's records (runs, stop reports, photos) arrive.
    /// For now it only keeps them, with a photo's picture, for the import
    /// that turns them into Service Log records later: nothing is written to
    /// the business's data. A record this build can't read (a later format,
    /// a missing ID) is left out.
    func receive(_ record: CrewRecord, imageFile: URL?) {
        do {
            switch CrewRecordType(rawValue: record.type) {
            case .run: _ = try CrewRun(record: record)
            case .stopReport: _ = try CrewStopReport(record: record)
            case .photo:
                _ = try CrewPhoto(record: record)
                if let imageFile {
                    try dependencies.files.keepPhoto(from: imageFile, named: record.name, for: operatorID)
                }
            default: return
            }
        } catch {
            Self.log.debug("A crew record wasn't kept: \(String(describing: error), privacy: .public)")
            return
        }
        state.inbox[record.name] = CrewStoredRecord(record)
    }

    /// The owner records whose iCloud copy is kept to re-save from.
    var serverCopyNames: Set<String> { Set(state.serverFields.keys) }

    /// The crew's records kept so far, by name.
    var received: [CrewRecord] { state.inbox.values.map(\.record).sorted { $0.name < $1.name } }

    /// Where a received photo's picture is kept.
    func photoFile(named name: String) -> URL? {
        let file = dependencies.files.photosFolder(for: operatorID).appending(path: name)
        return FileManager.default.fileExists(atPath: file.path) ? file : nil
    }

    private func removeInboxPhotos() {
        guard !operatorID.isEmpty else { return }
        try? FileManager.default.removeItem(at: dependencies.files.photosFolder(for: operatorID))
    }
}

// MARK: Delete Account & Data

/// What Delete Account & Data asks of crew sharing (`AccountEraser`).
@MainActor
protocol CrewErasing {
    /// Delete Everything: deletes the `PlowRCrew` zone in iCloud, which ends
    /// the share for every crew member. Throws when iCloud didn't confirm.
    func deleteZone() async throws
    /// Both paths: everything crew sharing keeps on this device.
    func eraseLocalState() throws
}

extension CrewSync: CrewErasing {
    /// Only where a zone can have been made: the switch is on, or a business
    /// has crew state here. Never under tests or in the offline demo, and
    /// so never in a release build, where neither can be true.
    func deleteZone() async throws {
        guard !dependencies.skipsCloudKit(), isSwitchOn || dependencies.files.hasAny else { return }
        pending?.cancel()
        erased = true
        // The engine stops first, or a save it still holds could make the
        // zone again after the delete.
        let engine = self.engine ?? dependencies.makeEngine()
        stopEngine(nil)
        try await engine.deleteZone()
    }

    func eraseLocalState() throws {
        erased = true
        turnOff()
        state = CrewSyncState()
        sendProblem = nil
        try dependencies.files.eraseAll()
    }
}
