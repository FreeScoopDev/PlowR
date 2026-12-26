import CloudKit
import CoreData
import Foundation
import OSLog
import SwiftData

/// Crew sharing's sync, on the business's side: keeps the `PlowRCrew` zone
/// in the crew container (`iCloud.com.Scoops.PlowR.crew`) in step with what
/// `CrewProjector` says crew may see, and has what crew send back made into
/// jobs (`CrewImporter`), with their photos (`CrewPhotoImporter`), and says so
/// to who sent it (`CrewKeptReceipt`). The only type that talks to the crew container.
///
/// **Off in a release build** (`CrewFeature`): with crew sharing
/// unavailable nothing is made: no engine, no container object, no request.
/// Even available, it does nothing under tests or in the offline demo
/// (`PlowRApp.skipsCloudKit`), on a device with iCloud sync turned off
/// (`DeviceSync`: such a device holds only what was made on it), or with
/// nobody signed in to iCloud.
///
/// **The zone is made only by the owner's own tap** (`startSharing`). A
/// device that doesn't know the zone first looks (`CrewEngine.lookForZone`):
/// a zone of this business is adopted, another business's stops this
/// device (an iCloud account has one crew zone, holding one business), and
/// with no zone it waits for the owner. So a reinstall, a new phone, or the
/// Debug switch can't bring back a zone that was deleted elsewhere.
///
/// **It deletes nothing it wasn't told to.** A device that hears the zone
/// was deleted stops and says so; records in the zone that it never sent
/// are counted (`oldSharedItemCount`), never deleted by themselves. What crew
/// sent goes from the zone a week after the business has it safely, by
/// `CrewCleanup`'s rules and no others.
///
/// It runs after store saves and iCloud's changes, and when the app comes to
/// the front, like `CalendarSync`: no screen calls it. Bursts of saves fold
/// into one pass; a pass that finds nothing changed sends nothing.
@MainActor
@Observable
final class CrewSync: CrewEngineHandler {
    // Nonisolated: the helper's side checks an invite against them (CrewInvite).
    nonisolated static let containerID = "iCloud.com.Scoops.PlowR.crew"
    nonisolated static let zoneName = "PlowRCrew"
    /// The Debug switch, in standard preferences (`CrewFeature`).
    static let switchKey = CrewFeature.switchKey
    /// Set while a zone delete is owed (asked and not yet confirmed), in the
    /// same preferences: kept when the crew state is erased, so a retry of
    /// Delete Everything deletes the zone again whatever the switch says.
    static let zoneDeleteOwedKey = "crewZoneDeleteOwed"
    /// The oldest PlowR that can run a crew's routes, tied to the crew
    /// format, never to this build's version (an owner's update would
    /// otherwise lock every helper out until they updated too). A
    /// placeholder until the release that turns crew sharing on sets it to
    /// its own version; `CrewFeatureTests` fails that release if it is left
    /// above the app's version.
    static let minimumAppVersion = "2.2.0"

    static let shared = CrewSync(dependencies: appDependencies)

    /// The app's own, except for a Debug launch that shows the Crew screen
    /// from sample data (`CrewDemo`): a stand-in engine, and no iCloud.
    private static var appDependencies: Dependencies {
        #if DEBUG
        if let demo = CrewDemo.current { return demo.syncDependencies }
        #endif
        return Dependencies()
    }

    /// Where crew sharing stands, for Settings > Crew and Check PlowR later.
    enum Status: Equatable {
        /// Unavailable (`CrewFeature`), signed out of PlowR, or never
        /// allowed here.
        case off
        /// No crew zone, and the owner hasn't started sharing.
        case notSetUp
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
        /// The zone was deleted elsewhere: stopped until the owner starts
        /// sharing again (`startSharing`).
        case zoneDeleted
        /// The iCloud account's crew zone holds another business: this
        /// device sends, puts back, and deletes nothing there.
        case otherBusiness(companyName: String)
        /// iCloud couldn't be asked whether the zone exists; asked again
        /// when the app next comes to the front.
        case couldNotReachICloud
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
        /// This PlowR, version and build: another one may read what this one can't.
        var build: () -> String = {
            let info = Bundle.main.infoDictionary ?? [:]
            return ["CFBundleShortVersionString", "CFBundleVersion"].map { info[$0] as? String ?? "" }.joined(separator: " ")
        }
        /// Whether the app's own records have come from iCloud since launch.
        var ownImportSucceeded: @MainActor () -> Bool = { CloudImportWatch.shared.importSucceeded }
        /// When the last upload of the app's own records that worked began.
        var uploadBegan: @MainActor () -> Date? = { SyncHealth.shared.lastExportStart }
        /// When the latest began, whether it has ended or not.
        var latestUploadBegan: @MainActor () -> Date? = { SyncHealth.shared.latestExportStart }
        /// Saves one report's job, or one photo.
        var saveJob: @MainActor (ModelContext) throws -> Void = { try $0.save() }
        var now: () -> Date = { .now }
        /// Goes on while the phone sleeps, and never back, whatever its clock is set to.
        var instant: () -> ContinuousClock.Instant = { .now }
        /// With nothing heard from iCloud for this long, Stop Sharing's fetch has failed.
        var quiet: @MainActor () async -> Void = { try? await Task.sleep(for: .seconds(60)) }
        /// How long a scheduled pass waits for things to settle.
        var wait: @MainActor () async -> Void = { try? await Task.sleep(for: .seconds(2)) }
    }

    private(set) var status: Status = .off

    /// Goes up each time a fetch brings the zone's share record, or its
    /// deletion: the people invited may have changed, so the Crew screen
    /// reads the share again. The record itself is never kept here.
    private(set) var shareRevision = 0

    /// Stop Sharing is taking in what crew sent, before anything is stopped.
    private(set) var isSavingWork = false

    /// Counts the changes to what a screen is shown of the crew's work that
    /// isn't in the records (`CrewWaitingWork`): `state` itself isn't observed.
    private(set) var workRevision = 0

    /// The signed-in business. Nothing is published while it's empty.
    @ObservationIgnored var operatorID = "" {
        didSet { if operatorID != oldValue { switchBusiness() } }
    }

    @ObservationIgnored private let dependencies: Dependencies
    @ObservationIgnored private var context: ModelContext?
    @ObservationIgnored private var state = CrewSyncState()
    /// This business's file is there and couldn't be read, so `state` doesn't
    /// know which pictures it names. Until iCloud is found to have the zone,
    /// which brings everything again: not one made here since.
    @ObservationIgnored private var stateIsUnreadable = false {
        didSet { stateIsOwed = false }
    }
    /// `state` is a blank one in place of the file there, which couldn't be read
    /// and hasn't been set aside: it may only have been so for a moment.
    @ObservationIgnored private var stateIsOwed = false
    @ObservationIgnored private var engine: (any CrewEngine)?
    @ObservationIgnored private var engineStarted = false
    @ObservationIgnored private var zoneSaveQueued = false
    @ObservationIgnored private var sendProblem: Problem?
    /// When iCloud last said it was full, in this launch.
    @ObservationIgnored private var fullAt: Date?
    /// The helpers the owner is taking off here, by their ID on the share.
    @ObservationIgnored private var takingOff: Set<String> = []
    /// The system's sharing sheet. Who goes while it is up went by the owner's
    /// hand, and so did who is missing from the first list heard after it closed.
    enum ShareSheet { case away, up, closed }
    @ObservationIgnored var shareSheet = ShareSheet.away {
        didSet { if shareSheet == .closed { sheetCloses += 1 } }
    }
    /// How many times it has closed. A list asked for before the last time may
    /// not have what was done there: it isn't heard.
    @ObservationIgnored private(set) var sheetCloses = 0
    /// `sheetCloses` when the fetch going on began.
    @ObservationIgnored private var sheetClosesAtFetch = 0
    @ObservationIgnored private var pending: Task<Void, Never>?
    /// The last pass `scheduleSync` started, so a caller can wait for it.
    @ObservationIgnored private(set) var scheduledPass: Task<Void, Never>?
    /// A zone save failed in this send: the zone isn't asked for again
    /// until the next pass.
    @ObservationIgnored private var zoneSaveFailedThisSend = false
    @ObservationIgnored private var passRunning = false
    @ObservationIgnored private var passAgain = false
    /// Who waits for the passes running now to be over (`passToItsEnd`).
    @ObservationIgnored private var passWaiters: [CheckedContinuation<Void, Never>] = []
    /// How many events the engine has handed over: a fetch that goes on is heard.
    @ObservationIgnored private var eventCount = 0
    /// How many times the engine has said that the Apple Account went or changed.
    @ObservationIgnored private var accountChanges = 0
    /// Erased (Delete Account & Data): nothing more until the next launch or
    /// the switch is turned on again, so a save during the erase can't bring
    /// the zone back.
    @ObservationIgnored private var erased = false
    /// Stop Sharing is deleting the zone: no pass runs meanwhile, or a store
    /// save could start the engine again on a zone that is going.
    @ObservationIgnored private var stopping = false
    @ObservationIgnored private var observers: [any NSObjectProtocol] = []
    /// What iCloud said when this device, not knowing the zone, last asked
    /// about it this launch. Not kept: every launch asks once.
    private enum Look: Equatable {
        case notYet
        case noZone
        case otherBusiness(companyName: String)
        case couldNotAsk
    }
    @ObservationIgnored private var look = Look.notYet
    /// The next pass fetches what couldn't be read again: once a launch, and
    /// each time the app comes to the front, not at every store save.
    @ObservationIgnored private var readsAgain = true
    /// The last time it did, so a test can wait for it.
    @ObservationIgnored private(set) var readingAgain: Task<Void, Never>?
    /// The next pass makes jobs of what crew sent: at launch, when the app
    /// comes to the front, and after a fetch or the app's own import, not at
    /// every store save.
    @ObservationIgnored private var importIsDue = true
    /// The engine is bringing changes: a report may be here before its run.
    @ObservationIgnored private var isFetching = false
    /// A fetch has ended since this business signed in, and the crew zone's
    /// last result wasn't a failure: all there was is here. A fetch that finds
    /// nothing new in the zone may end without a result for it.
    @ObservationIgnored private var hasFetched = false
    /// The crew zone's last result was a failure: a run may still be on its
    /// way. Kept until the zone's next result, not just to the next fetch,
    /// which may end without reaching the zone.
    @ObservationIgnored private var zoneFetchFailed = false
    @ObservationIgnored private var holds: [String: CrewReportHold] = [:]
    @ObservationIgnored private var photoHolds: [String: CrewPhotoHold] = [:]
    /// Receipts handed to this engine and not answered yet, by report.
    @ObservationIgnored private var receiptsQueued: Set<String> = []
    /// Those this launch has written over a copy that wasn't the business's
    /// own: once each, or two devices could go on answering each other.
    @ObservationIgnored private var receiptsRewritten: Set<String> = []
    /// Of `receiptsQueued`, those iCloud refused that can't go again as they
    /// are, until the next pass.
    @ObservationIgnored private var receiptsRefused: Set<String> = []
    /// The removals noted in this launch: their save may still be coming.
    @ObservationIgnored private var removalsHere: Set<String> = []
    /// Reports the owner said to add, whatever their receipt says.
    @ObservationIgnored private var askedFor: Set<String> = []
    /// iCloud has handed over all it had, and nothing has looked since at what
    /// may be deleted there: once for each fetch.
    @ObservationIgnored private var cleanUpIsDue = false
    /// The last time something was found, so a test can wait for it.
    @ObservationIgnored private(set) var cleaningUp: Task<Void, Never>?
    /// The crew's records this engine was asked to delete since the last fetch
    /// began, each with when iCloud was asked if it still had the same. A fetch may
    /// bring a change to one, so none goes until it is over.
    @ObservationIgnored private var deletesAsked: [String: ContinuousClock.Instant] = [:]
    /// How long that answer is good for. The engine sends when it can, which may
    /// be hours later, and a helper may have changed their report by then.
    private static let answerIsGoodFor: Duration = .seconds(120)
    /// Those iCloud refused: not asked again in this launch.
    @ObservationIgnored private var deletesRefused: Set<String> = []
    /// When the app's own records last came from iCloud, in this launch.
    @ObservationIgnored private var ownImportAt: Date?
    @ObservationIgnored private var removalObserver: (any NSObjectProtocol)?
    /// Why the owner's last setup failed, said until they try again.
    @ObservationIgnored private var setupFailure: Problem?
    private static let log = Logger(subsystem: "Scoops.PlowR", category: "Crew")

    init(dependencies: Dependencies) {
        self.dependencies = dependencies
    }

    private var zoneID: CKRecordZone.ID {
        CKRecordZone.ID(zoneName: Self.zoneName, ownerName: CKCurrentUserDefaultName)
    }

    // MARK: The gate

    /// Whether crew sharing exists in this build (`CrewFeature`): always
    /// false in a release build.
    var isAvailable: Bool { CrewFeature.isAvailable(defaults: dependencies.defaults) }

    /// Whether crew sharing may ask anything of iCloud in this launch:
    /// available, and not under tests or in the offline demo. What the
    /// screens' model asks before it reads the share, whatever state a
    /// file on this device holds.
    var mayUseICloud: Bool { isAvailable && !dependencies.skipsCloudKit() }

    #if DEBUG
    /// Settings > Developer. Makes crew sharing visible and nothing more:
    /// it never makes the zone, and it is no way back after a zone delete.
    func setSwitch(_ on: Bool) {
        dependencies.defaults.set(on, forKey: Self.switchKey)
        if on {
            erased = false
            scheduleSync()
        } else {
            turnOff()
        }
    }
    #endif

    // MARK: The owner's part

    /// The owner starts crew sharing for this business on this device:
    /// Continue on What Helpers See, and the only thing that may make the
    /// zone. It looks first; with no zone it makes one and publishes, a
    /// zone of this business is adopted, and another business's stops it.
    /// Also the way back after the zone was deleted elsewhere. What came of
    /// it is in `status`.
    func startSharing() async {
        guard isAvailable, !dependencies.skipsCloudKit(), !operatorID.isEmpty else { return }
        erased = false
        setupFailure = nil
        readStateIfOwed()
        if !knowsZone {
            state.setupRequested = true
            look = .notYet
            saveState()
        }
        await publishNow()
    }

    /// Asks iCloud about the zone again at the next pass: each time the
    /// Crew screen appears. A device that knows its zone has nothing to ask.
    func lookAgain() {
        if !knowsZone { look = .notYet }
        scheduleSync()
    }

    /// The app came to the front: a pass, and a look that couldn't be made
    /// before is tried again, as is what couldn't be read.
    func appBecameActive() {
        readsAgain = true
        importIsDue = true
        if look == .couldNotAsk { look = .notYet }
        scheduleSync()
    }

    /// The app's own records came from iCloud: a report may have been waiting
    /// for its client.
    func ownImportSucceeded() {
        ownImportAt = dependencies.now()
        workRevision &+= 1   // what is missing here can be told now
        guard !state.inbox.isEmpty else { return }
        importIsDue = true
        scheduleSync()
    }

    /// Whether iCloud has shown this device that the zone exists: it
    /// confirmed the zone's save, gave back a record in it, or answered a
    /// look. (`sent` doesn't say: it fills when records are queued.)
    var knowsZone: Bool { state.zoneSaved || !state.serverFields.isEmpty }

    /// Owner records iCloud holds that this business's routes no longer
    /// want and this device never sent: a route deleted while PlowR wasn't
    /// installed, say. Only counted. Deleting them takes them off every
    /// helper's phone, so that waits for the owner to confirm it.
    var oldSharedItemCount: Int { oldSharedItemNames.count }

    private var oldSharedItemNames: [String] {
        state.serverFields.keys.filter { state.sent[$0] == nil }.sorted()
    }

    /// Whether iCloud has confirmed both the zone and this business's
    /// `business` record in it: what an invite waits for before it makes
    /// the share.
    var isSharingConfirmed: Bool {
        state.zoneSaved && state.serverFields[CrewBusiness.recordName] != nil
    }

    /// The owner's setup is in flight: Continue was tapped and the zone's
    /// save isn't confirmed yet.
    var isSettingUp: Bool { state.setupRequested }

    /// Remove from Crew Phones, after the owner confirmed it
    /// (`CrewModel.confirm`): deletes the old shared items from the zone,
    /// and so from every helper's phone. Each stays counted until iCloud
    /// says it is gone; one iCloud refuses is asked again at the next pass.
    func removeOldSharedItems() async {
        guard isAvailable, !dependencies.skipsCloudKit(), !operatorID.isEmpty, knowsZone else { return }
        let names = oldSharedItemNames
        guard !names.isEmpty else { return }
        state.pendingDeletes.formUnion(names)
        saveState()
        await publishNow()
    }

    /// What came of Stop Sharing.
    enum StopOutcome: Equatable {
        case stopped
        /// Nothing was stopped: iCloud has these, by record name, and they can't be
        /// saved to the business's records. The owner is asked.
        case wouldLose(Set<String>)
        /// The zone went meanwhile, or is another's: nothing was deleted.
        case nothingToStop
    }

    /// Why Stop Sharing couldn't tell what crew sent.
    enum CouldNotCheck: Error {
        /// iCloud couldn't be asked, or not all of it came.
        case notReached
        /// iCloud answered, and more was on its way each time.
        case stillArriving
        /// Another Apple Account's zone may be the one here now: the owner's yes
        /// wasn't about that one.
        case accountChanged
    }

    /// Stop Sharing, after the owner confirmed it (`CrewModel.confirm`): first
    /// takes in what iCloud has of the crew's work, and stops nothing if that
    /// failed, if the Apple Account changed meanwhile, or if something would
    /// be lost that isn't in `accepted`, what the owner was told of and
    /// answered Stop Anyway to. Then it deletes the zone in iCloud, which takes the routes off every
    /// helper's phone and ends the share. This device then forgets the zone
    /// and is "not set up", as if it had never shared; the owner's other
    /// devices hear of the deletion and say "turned off elsewhere". What
    /// helpers already sent is kept. Throws when iCloud couldn't be asked, or didn't
    /// confirm the delete: nothing is forgotten then, and sharing carries on.
    @discardableResult
    func stopSharing(losing accepted: Set<String> = []) async throws -> StopOutcome {
        guard isAvailable, !dependencies.skipsCloudKit(), !operatorID.isEmpty, !stopping, !isSavingWork else { return .nothingToStop }
        // Or the file, read only after, would say the zone is still there.
        readStateIfOwed()
        guard try await saveWork() else { return .nothingToStop }
        // Nothing is waited for from here to `stopping`: no more can come in unseen.
        let left = workNotSaved
        guard left.isSubset(of: accepted) else { return .wouldLose(left) }
        pending?.cancel()
        stopping = true
        defer { stopping = false }
        // The engine stops first, or a save it still holds could make the
        // zone again after the delete.
        let engine = self.engine ?? dependencies.makeEngine()
        let before = status
        stopEngine(.sending)
        do {
            try await engine.deleteZone()
        } catch {
            status = before
            scheduleSync()
            throw error
        }
        // Again: a file that can be read only by now would be the state from
        // the next save on, and say that the zone is still there.
        readStateIfOwed()
        forgetZone()
        state.photosTaken = []
        state.stoppedAfterZoneDelete = false
        setupFailure = nil
        look = .noZone
        saveState()
        status = .notSetUp
        return .stopped
    }

    /// How one fetch of all iCloud has ended.
    private enum FetchEnd {
        case all, failed
        /// iCloud says the zone isn't there.
        case zoneGone
    }

    /// Fetches all that iCloud has of the crew's work now, and makes jobs of it.
    /// False: this business has no zone any more, and nothing is to be deleted; what
    /// was here is made jobs of all the same. Throws when not everything could be fetched.
    private func saveWork() async throws -> Bool {
        isSavingWork = true
        defer { isSavingWork = false }
        let business = operatorID
        var hasZone: Bool { business == operatorID && knowsZone && !erased }
        // The last fetch brought all there was, to the engine that is here still.
        var isAllHere = false
        // By the engine's word, and by iCloud's, which may know of a change first.
        let changesBefore = accountChanges
        var account: String?, accountNow: String?
        readsAgain = true
        // Again when a picture was fetched again, more came meanwhile, or another
        // engine took the place of the one that fetched: what one was brought says
        // nothing of what the other has yet to bring.
        for _ in 0..<3 {
            // The first starts the engine, if nothing has yet.
            await passToItsEnd()
            let asked = engineStarted ? engine : nil
            var end = FetchEnd.failed
            if let asked, account == nil { account = await answer { await asked.accountID() } ?? nil }
            if hasZone, let asked { end = await fetchAll(from: asked) }
            let isReplaced = asked != nil && asked !== engine
            if end == .zoneGone, hasZone, !isReplaced {
                Self.log.info("Crew sync stopped: its zone wasn't there to fetch")
                zoneWasDeleted()
                saveState()
            }
            // Each time: the import waits for what is changed on screen and not
            // saved. If it can't be, what waits is counted (`workNotSaved`).
            try? context?.save()
            importIsDue = true
            await passToItsEnd()
            guard accountChanges == changesBefore else { throw CouldNotCheck.accountChanged }
            guard hasZone else { return false }
            guard end == .all || isReplaced else { throw CouldNotCheck.notReached }
            if let readingAgain { await answer { await readingAgain.value } }
            if let asked { accountNow = await answer { await asked.accountID() } ?? nil }
            isAllHere = end == .all && asked === engine
            if isAllHere, !importIsDue, !isFetching { break }
        }
        guard accountChanges == changesBefore else { throw CouldNotCheck.accountChanged }
        guard hasZone else { return false }
        guard let account, let accountNow else { throw CouldNotCheck.notReached }
        guard account == accountNow else { throw CouldNotCheck.accountChanged }
        // Part of a fetch still open is work arriving, not iCloud unreached.
        guard isAllHere, engineStarted, !zoneFetchFailed, isFetching || !state.isFetchPartial else { throw CouldNotCheck.notReached }
        guard !isFetching else { throw CouldNotCheck.stillArriving }
        return true
    }

    private func fetchAll(from engine: any CrewEngine) async -> FetchEnd {
        await answer {
            do {
                try await engine.fetchNow()
                return .all
            } catch {
                return CloudCrewEngine.saysZoneIsGone(error) ? .zoneGone : .failed
            }
        } ?? .failed
    }

    /// A pass that begins now or later, and its import, over.
    private func passToItsEnd() async {
        guard passRunning else { return await publishNow() }
        passAgain = true
        await withCheckedContinuation { passWaiters.append($0) }
    }

    /// `ask`'s answer; nil once iCloud has been silent for too long
    /// (`Dependencies.quiet`): the owner is waiting for it.
    @discardableResult
    private func answer<Answer: Sendable>(_ ask: @escaping @MainActor () async -> Answer) async -> Answer? {
        let once = CrewOnce()
        return await withCheckedContinuation { continuation in
            let watch = Task { [weak self, quiet = dependencies.quiet] in
                var heard: Int?
                repeat {
                    heard = self?.eventCount
                    await quiet()
                } while !Task.isCancelled && heard != self?.eventCount
                if !Task.isCancelled, once.take() { continuation.resume(returning: nil) }
            }
            Task {
                let answer = await ask()
                watch.cancel()
                if once.take() { continuation.resume(returning: answer) }
            }
        }
    }

    /// What iCloud has of the crew's work that isn't in the business's records, by
    /// record name: what an import left here, what couldn't be read, and what the
    /// business is said to have and can't be found. Not a stop with nothing entered,
    /// or work that has just gone in on another of the business's devices, with the
    /// photos here that wait for it.
    private var workNotSaved: Set<String> {
        let missing = missingReports
        var names = Set(state.unread.values.filter { $0.type != CrewRecordType.photo.rawValue && $0.isDismissed != true }.map(\.name))
        for (name, item) in state.inbox {
            switch CrewRecordType(rawValue: item.stored.type) {
            case .photo:
                let report = item.record.text("reportID") ?? ""
                let waitsForOther = photoHolds[name] == .waitingForReport && holds[report] == .receivedElsewhere
                if !waitsForOther || missing.contains(report) { names.insert(name) }
            case .stopReport where holds[name] != .nothingEntered && holds[name] != .receivedElsewhere: names.insert(name)
            default: break
            }
        }
        let photos = state.unread.values.filter { $0.type == CrewRecordType.photo.rawValue }.map(\.name)
        names.formUnion(context.map { CrewPhotos.notIn($0, of: photos) } ?? photos)
        return names.union(missing)
    }

    // MARK: Running

    /// Follows the store: its saves and iCloud's changes start a pass. Adds
    /// observers only; nothing is asked of iCloud until a pass finds the
    /// switch on.
    func configure(context: ModelContext, observingSaves: Bool = true) {
        self.context = context
        if removalObserver == nil {
            // Only this store's. Posted on the main actor, by `CrewRemovals`.
            removalObserver = NotificationCenter.default.addObserver(forName: CrewRemovals.notification, object: context.container,
                                                                     queue: nil) { [weak self] note in
                guard let removals = note.userInfo?[CrewRemovals.key] as? [CrewRemoval] else { return }
                MainActorNotice.run { [weak self] in self?.ownerDeletes(removals) }
            }
        }
        guard observingSaves, observers.isEmpty else { return }
        // Never making the poster wait (MainActorNotice).
        for name in [ModelContext.didSave, Notification.Name.NSPersistentStoreRemoteChange] {
            observers.append(NotificationCenter.default.addObserver(forName: name, object: nil, queue: nil) { [weak self] _ in
                MainActorNotice.run { [weak self] in self?.scheduleSync() }
            })
        }
    }

    /// A pass once things settle: an edit or an iCloud import saves several
    /// times in a row. Does nothing at all with crew sharing unavailable.
    func scheduleSync() {
        guard isAvailable else { return }
        pending?.cancel()
        let task = Task { [weak self, wait = dependencies.wait] in
            await wait()
            guard !Task.isCancelled, let self else { return }
            // No longer pending: `publishNow` cancels what's pending, and
            // this pass would otherwise run cancelled (iCloud's account
            // check then fails, read as signed out).
            self.pending = nil
            await self.publishNow()
        }
        pending = task
        scheduledPass = task
    }

    /// A pass now. One at a time: asked during one, it runs once more after.
    func publishNow() async {
        pending?.cancel()
        if passRunning {
            passAgain = true
            return
        }
        passRunning = true
        defer {
            passRunning = false
            let waiters = passWaiters
            passWaiters = []
            for waiter in waiters { waiter.resume() }
        }
        repeat {
            passAgain = false
            readStateIfOwed()
            await pass()
            settleRemovals()
            await importWork()
            sendReceipts()
            cleanUp()
        } while passAgain
    }

    private func pass() async {
        guard isAvailable, !dependencies.skipsCloudKit(), !erased, !operatorID.isEmpty, let context else {
            return turnOff()
        }
        // Stop Sharing is waiting for iCloud: it settles the status itself.
        if stopping { return }
        if dependencies.syncOff() {
            // A setup can't wait for sync to be turned back on, perhaps
            // days later: it has failed, and the owner taps again.
            dropSetup()
            return stopEngine(.problem(.syncOffHere))
        }
        if !knowsZone {
            // What this launch's look already found: nothing more is asked
            // of iCloud, on every store save least of all.
            switch look {
            case .otherBusiness(let companyName):
                return stopEngine(.problem(.otherBusiness(companyName: companyName)))
            case .couldNotAsk:
                return stopEngine(.problem(.couldNotReachICloud))
            case .noZone where !state.setupRequested:
                return stopEngine(notSetUp)
            case .noZone, .notYet:
                break
            }
        }
        let input: Input
        do {
            input = try Input(context: context, operatorID: operatorID, plan: dependencies.plan())
        } catch {
            // Never publish from a fetch that failed: it would read as
            // every route deleted.
            Self.log.error("Crew sync couldn't read the store: \(error.localizedDescription, privacy: .public)")
            return
        }

        let engine = self.engine ?? makeEngine()
        if !engineStarted {
            let business = operatorID
            let account = await engine.accountStatus()
            // Signed out, switched off or another business while waiting.
            guard engine === self.engine, business == operatorID else { return }
            guard account == .available else {
                // Nor for a sign-in that may come days later.
                dropSetup()
                status = .problem(.notSignedIn)
                return
            }
            if !knowsZone && look == .notYet {
                let answer = await engine.lookForZone()
                guard engine === self.engine, business == operatorID else { return }
                guard settle(answer) else { return }
            }
            if !knowsZone {
                // No zone: only the owner's own tap makes one, and only on Pro.
                guard state.setupRequested else { return stopEngine(notSetUp) }
                guard input.access.canShareWithCrew else {
                    state.setupRequested = false
                    setupFailure = .needsPro
                    saveState()
                    return stopEngine(notSetUp)
                }
                if state.stoppedAfterZoneDelete {
                    state.stoppedAfterZoneDelete = false
                    saveState()
                }
            }
            engine.start(state: state.engineState, handler: self)
            engineStarted = true
        }
        publish(input, to: engine)
        if readsAgain {
            readsAgain = false
            // By itself: a slow answer holds up nothing that is to be published.
            readingAgain = Task { [weak self] in await self?.readAgain(from: engine) }
        }
    }

    /// Fetches by name the crew's records that couldn't be read and may be
    /// now: iCloud's changes don't bring them twice. One that still can't be
    /// stays listed. With no answer from iCloud, all do.
    private func readAgain(from engine: any CrewEngine) async {
        let build = dependencies.build(), business = operatorID
        let names = state.unread.values.filter { $0.isWorthReading(in: build) }.map(\.name).sorted()
        guard !names.isEmpty else { return }
        guard let answer = try? await engine.fetch(names) else {
            Self.log.info("Crew records that couldn't be read weren't fetched again")
            return
        }
        // Signed out, stopped, or another business while waiting.
        guard engine === self.engine, business == operatorID, !stopping, !erased else { return }
        for ck in answer.records where isOwn(ck.recordID.zoneID) && state.unread[ck.recordID.recordName] != nil {
            guard let (record, image, origin) = CrewCloudRecord.crewRecord(from: ck) else { continue }
            receive(record, imageFile: image, origin: origin)
        }
        for name in answer.gone { state.unread[name] = nil }
        saveState()
        // No fetch follows to say there is something new to make a job of.
        guard names.contains(where: { state.inbox[$0] != nil }) else { return }
        importIsDue = true
        scheduleSync()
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

    /// The owner's setup can't go on: nothing is made later without
    /// another tap.
    private func dropSetup() {
        guard state.setupRequested else { return }
        state.setupRequested = false
        saveState()
    }

    /// No zone and no setup in flight: why the owner's last try failed, or
    /// "turned off elsewhere" when this device heard its zone deleted, or
    /// plain "not set up".
    private var notSetUp: Status {
        if let setupFailure { return .problem(setupFailure) }
        return state.stoppedAfterZoneDelete ? .problem(.zoneDeleted) : .notSetUp
    }

    /// Acts on what a look found. False when the pass ends here.
    private func settle(_ answer: CrewZoneLook) -> Bool {
        switch answer {
        case .couldNotAsk:
            look = .couldNotAsk
            // A setup that can't even ask has failed: the owner taps again.
            dropSetup()
            stopEngine(.problem(.couldNotReachICloud))
            return false
        case .noZone:
            look = .noZone
            return true
        case .zone(let business):
            if let business, let companyName = otherBusinessName(in: business) {
                foundOtherBusiness(companyName: companyName)
                saveState()
                return false
            }
            // This business's zone (or one written before records said
            // whose, or left unfinished): adopted. Nothing was sent from
            // here, so the first pass saves and has nothing to delete.
            state.zoneSaved = true
            state.stoppedAfterZoneDelete = false
            state.setupRequested = false
            if let business {
                state.serverFields[CrewBusiness.recordName] = CrewCloudRecord.systemFields(of: business)
            }
            // The zone was here all along, and brings everything again (not to
            // a state read only now, which knows how far it had come).
            // Except what the owner deleted, which only a file set aside may say.
            if saveState(), stateIsUnreadable, state.engineState == nil {
                for aside in dependencies.files.readStatesSetAside(for: operatorID) { keepDeletes(of: aside) }
                if saveState() {
                    stateIsUnreadable = false
                    dependencies.files.removeStatesSetAside(for: operatorID)
                }
            }
            return true
        }
    }

    /// The company name on `record` when it is the `business` record of a
    /// business other than the one signed in; nil for any other record, for
    /// this business's, and for one with no ID (adopted, and given one).
    /// Read from the record itself, so a later format is still recognised.
    private func otherBusinessName(in record: CKRecord) -> String? {
        guard isOwn(record.recordID.zoneID), record.recordType == CrewRecordType.business.rawValue,
              let theirs = record["businessID"] as? String, !theirs.isEmpty,
              theirs != CrewBusiness.id(for: operatorID) else { return nil }
        return (record["companyName"] as? String) ?? ""
    }

    /// The zone holds another business. This device stops and forgets what
    /// it believed about the zone, so nothing is sent, put back, or deleted
    /// there, and each launch looks again. The inbox is kept.
    private func foundOtherBusiness(companyName: String) {
        Self.log.info("Crew sync stopped: the zone holds another business")
        look = .otherBusiness(companyName: companyName)
        forgetZone()
        stopEngine(.problem(.otherBusiness(companyName: companyName)))
    }

    /// Clears the bookkeeping about the zone, and only that: what crew sent
    /// (the inbox and its photos) is the business's, and stays. The list of
    /// what couldn't be read holds only names to fetch from the zone, so it goes.
    private func forgetZone() {
        state.engineState = nil
        state.zoneSaved = false
        state.sent = [:]
        state.serverFields = [:]
        state.pendingDeletes = []
        state.unread = [:]
        state.setupRequested = false
        state.isFetchPartial = false
        state.crewDeletes = []
        state.savedHere = [:]
        state.forgetCrew()
        shareSheet = .away
        // Of what still waits here: it isn't to come back with the zone gone.
        state.forgetReceipts { [inbox = state.inbox] report, _ in inbox[report] != nil }
        zoneSaveQueued = false
        zoneFetchFailed = false
        sendProblem = nil
    }

    private func publish(_ input: Input, to engine: any CrewEngine) {
        let wanted = CrewProjector.records(operatorID: operatorID, routes: input.routes, clients: input.clients,
                                           catalog: input.catalog, profile: input.profile, access: input.access,
                                           minimumAppVersion: Self.minimumAppVersion,
                                           isShared: { $0.sharedWithCrew })
        // The zone is made only while the owner's own setup is in flight,
        // and never once iCloud has shown the zone is there.
        if !knowsZone && !zoneSaveQueued && state.setupRequested {
            engine.queueZoneSave()
            zoneSaveQueued = true
        }
        let diff = CrewDiff(sent: state.sentRecords, wanted: wanted)
        // Deletes iCloud refused before, asked again (unless wanted again,
        // when the save below replaces them).
        let wantedNames = Set(wanted.map(\.name))
        let owedDeletes = state.pendingDeletes.subtracting(wantedNames).subtracting(diff.deletes)
        if !diff.isEmpty || !state.pendingDeletes.isEmpty {
            for record in diff.saves { state.sent[record.name] = CrewStoredRecord(record) }
            for name in diff.deletes {
                state.sent[name] = nil
                state.serverFields[name] = nil
            }
            state.pendingDeletes = []
            saveState()
            engine.queue(saves: diff.saves.map(\.name), deletes: diff.deletes + owedDeletes.sorted())
        }
        if status != .sending { status = sendProblem.map { .problem($0) } ?? .idle }
    }

    private func makeEngine() -> any CrewEngine {
        let engine = dependencies.makeEngine()
        self.engine = engine
        engineStarted = false
        return engine
    }

    /// Stops the engine (nothing more sent or fetched) and says where
    /// crew sharing stands.
    private func stopEngine(_ status: Status) {
        engine?.stop()
        engine = nil
        engineStarted = false
        receiptsQueued = []
        deletesAsked = [:]
        zoneSaveQueued = false
        isFetching = false
        self.status = status
    }

    private func turnOff() {
        pending?.cancel()
        stopEngine(.off)
    }

    /// Another business signed in (or none): its own state, its own engine.
    private func switchBusiness() {
        stopEngine(.off)
        sendProblem = nil
        setupFailure = nil
        look = .notYet
        readsAgain = true
        importIsDue = true
        hasFetched = false
        zoneFetchFailed = false
        holds = [:]
        photoHolds = [:]
        (receiptsRewritten, removalsHere, askedFor) = ([], [], [])
        (deletesRefused, cleanUpIsDue) = ([], false)
        (state, stateIsUnreadable) = (CrewSyncState(), false)
        if !operatorID.isEmpty {
            let read = dependencies.files.read(for: operatorID)
            (state, stateIsUnreadable) = (read.state, read.isUnreadable)
            stateIsOwed = read.found == .unreadable
        }
        scheduleSync()
    }

    /// The file couldn't be read at sign-in: tried again before anything is
    /// done with the blank state in its place. Read now, it is the state, with
    /// what the owner has deleted since added to it, and what crew sent that it
    /// doesn't have: the zone may be gone before that comes again. The rest does:
    /// an engine started on the blank one starts anew from what the file knows.
    /// True if it was read.
    @discardableResult
    private func readStateIfOwed() -> Bool {
        guard stateIsOwed, !operatorID.isEmpty else { return false }
        let read = dependencies.files.read(for: operatorID)
        guard read.found == .state else { return false }
        let blank = state
        (state, stateIsUnreadable) = (read.state, read.isUnreadable)
        keepDeletes(of: blank)
        // Not a photo taken in before: the owner may have deleted it since.
        state.inbox.merge(blank.inbox.filter { !read.state.photosTaken.contains($0.key) }) { mine, _ in mine }
        state.unread.merge(blank.unread.filter { !read.state.photosTaken.contains($0.key) }) { mine, _ in mine }
        // With what says that another device has a report's job.
        state.receipts.merge(blank.receipts.filter { state.inbox[$0.key] != nil }) { mine, _ in mine }
        if blank.isFetchPartial { state.isFetchPartial = true }
        if state != read.state { saveState() }
        importIsDue = true
        readsAgain = true
        if engineStarted {
            stopEngine(.idle)
            hasFetched = false
            zoneFetchFailed = false
        }
        scheduleSync()
        return true
    }

    /// Adds to the state what the owner deleted by `other`, kept apart from it:
    /// the deletes not settled yet, and the receipts that say so. One iCloud has
    /// already doesn't undo a later answer here.
    private func keepDeletes(of other: CrewSyncState) {
        state.removals.merge(other.removals) { $1 }
        for (name, theirs) in other.receipts where theirs.isRemoved {
            guard let mine = state.receipts[name] else {
                state.receipts[name] = theirs
                continue
            }
            if theirs.isUnreadable, !mine.isUnreadable { continue }
            guard !mine.isRemoved || mine.isUnreadable && !theirs.isUnreadable || theirs.revision > mine.revision,
                  theirs.isWaiting || theirs.importedAt > mine.importedAt else { continue }
            state.noteRemoved(CrewRemoval(name: name, operatorID: operatorID, revision: theirs.revision,
                                          clientID: theirs.clientID ?? ""), isUnreadable: theirs.isUnreadable, at: theirs.importedAt)
        }
    }

    /// False: it couldn't be written, and the file is as it was. One that
    /// can't be read is set aside, never written over; one that can be by now
    /// is the state.
    @discardableResult
    private func saveState() -> Bool {
        guard !operatorID.isEmpty else { return false }
        do {
            if stateIsOwed, !readStateIfOwed() {
                try dependencies.files.setStateAside(for: operatorID)
                stateIsOwed = false
            }
            try dependencies.files.save(state, for: operatorID)
            workRevision &+= 1
            return true
        } catch {
            Self.log.error("Crew sync couldn't keep its state: \(error.localizedDescription, privacy: .public)")
            return false
        }
    }

    // MARK: CrewEngineHandler

    func record(named name: String) -> CKRecord? {
        if let report = CrewRecordType.receipt.id(fromName: name) {
            guard let kept = state.receipts[report], kept.isWaiting else { return nil }
            return CrewCloudRecord.ckRecord(from: kept.receipt.record, zoneID: zoneID,
                                            base: kept.systemFields.flatMap { CrewCloudRecord.record(fromSystemFields: $0) })
        }
        guard let wanted = state.sent[name] else { return nil }
        let base = state.serverFields[name].flatMap { CrewCloudRecord.record(fromSystemFields: $0) }
        return CrewCloudRecord.ckRecord(from: wanted.record, zoneID: zoneID, base: base)
    }

    func handle(_ event: CrewEngineEvent) {
        eventCount += 1
        // Whatever was on its way when it was erased isn't written down again.
        guard !erased else { return }
        if readStateIfOwed() {
            // From the engine that has just been stopped: the next one brings
            // it again. Not what ends the state itself.
            switch event {
            case .signedOut, .switchedAccounts, .zoneDeleted: break
            default: return
            }
        }
        switch event {
        case .stateUpdate(let data):
            state.engineState = data
        case .signedIn:
            scheduleSync()
            return
        case .signedOut, .switchedAccounts:
            accountChanges += 1
            // What was sent went to the other account's zone: start afresh.
            // That zone still has its photos, so those taken are still known,
            // as is what the owner deleted.
            settleRemovals()
            var kept = state
            kept.forgetReceipts { $1.isRemoved }
            state = CrewSyncState(stoppedAfterZoneDelete: state.stoppedAfterZoneDelete, photosTaken: state.photosTaken,
                                  receipts: kept.receipts)
            if stateIsUnreadable {
                stateIsUnreadable = false
                dependencies.files.removeStatesSetAside(for: operatorID)
            }
            removeInboxPhotos()
            stopEngine(.problem(.notSignedIn))
            sendProblem = nil
            zoneFetchFailed = false
            look = .notYet
            if case .switchedAccounts = event { scheduleSync() }
        case .zoneDeleted(let zoneName):
            // Only ever its own zone: another zone's deletion is not crew sync's.
            guard zoneName == Self.zoneName else { return }
            // iCloud also tells an engine starting afresh about a zone of
            // this name deleted long ago (seen on a phone): only a zone this
            // device knew it had was deleted. Otherwise it is made as usual.
            guard knowsZone else {
                Self.log.info("Crew sync ignored a deletion of a zone never confirmed here")
                return
            }
            Self.log.info("Crew sync stopped: its zone was deleted")
            zoneWasDeleted()
        case .zoneSaved(let zoneName):
            guard zoneName == Self.zoneName else { return }
            state.zoneSaved = true
            state.setupRequested = false
            zoneSaveQueued = false
        case .zoneSaveFailed(let zoneName, let problem):
            guard zoneName == Self.zoneName else { return }
            zoneSaveQueued = false
            zoneSaveFailedThisSend = true
            note(problem)
            switch problem {
            case .willRetry, .zoneNotFound, .unknownItem:
                break   // asked again at the next pass
            case .serverRecordChanged, .quotaExceeded, .notSignedIn, .other:
                // The owner's setup failed: said (`note`), and nothing is
                // made until the owner asks again.
                if !knowsZone { setupFailed() }
            }
        case .fetched(let records, let deletions):
            // Alone, one that comes with no fetch around it is whole.
            if isFetching { state.isFetchPartial = true }
            fetched(records, deletions: deletions)
        case .sent(let saved, let failed, let deleted, let failedDeletes):
            sent(saved: saved, failed: failed, deleted: deleted, failedDeletes: failedDeletes)
        case .willSend:
            zoneSaveFailedThisSend = false
            status = .sending
            return
        case .didSend:
            if status == .sending { status = sendProblem.map { .problem($0) } ?? .idle }
            return
        case .willFetch:
            isFetching = true
            sheetClosesAtFetch = sheetCloses
            deletesAsked = [:]
            return
        case .didFetch:
            isFetching = false
            hasFetched = !zoneFetchFailed
            if hasFetched, state.isFetchPartial {
                state.isFetchPartial = false
                saveState()
            }
            cleanUpIsDue = hasFetched && (!state.receipts.isEmpty || !state.inbox.isEmpty)
            if !state.inbox.isEmpty { importIsDue = true }
            guard !state.inbox.isEmpty || cleanUpIsDue else { return }
            scheduleSync()
            return
        case .zoneFetchEnded(let zoneName, let failed):
            guard zoneName == Self.zoneName else { return }
            zoneFetchFailed = failed
            if failed { hasFetched = false }
            return
        }
        // The zone is there (its save confirmed, or a record of it given
        // back): the setup is over, so nothing asks for the zone again.
        if knowsZone { state.setupRequested = false }
        saveState()
    }

    private func isOwn(_ zone: CKRecordZone.ID) -> Bool { zone.zoneName == Self.zoneName }

    /// A setup that iCloud refused: the zone wasn't made, what was queued
    /// for it is forgotten, and the reason stays in `status`.
    private func setupFailed() {
        setupFailure = sendProblem
        forgetZone()
        look = .noZone
        stopEngine(notSetUp)
    }

    private func fetched(_ records: [CKRecord], deletions: [CrewDeletedRecord]) {
        // Another business's record in the zone: nothing here is put back.
        if let companyName = records.lazy.compactMap({ self.otherBusinessName(in: $0) }).first {
            return foundOtherBusiness(companyName: companyName)
        }
        var resend: [String] = []
        for ck in records where isOwn(ck.recordID.zoneID) {
            // The zone's share (who is invited): for the Crew screen's list,
            // read from iCloud by `CrewShares`. Never an owner record or a
            // helper's, and only the people's names are kept of it.
            if ck.recordType == CKRecord.SystemType.share {
                if let share = ck as? CKShare { hearFetchedShare(CloudCrewShareStore.participants(of: share)) }
                shareRevision += 1
                continue
            }
            // As it is now, it hasn't been looked at.
            withdrawDelete(of: ck.recordID.recordName)
            guard let (record, image, origin) = CrewCloudRecord.crewRecord(from: ck) else { continue }
            if record.type == CrewRecordType.receipt.rawValue {
                hearReceipt(record, ck, origin)
            } else if CrewRecordType.projectedTypes.contains(record.type) {
                // An owner record iCloud has: kept to re-save from. If it
                // differs from what this device sent (crew wrote to it, or
                // another owner device with older data did), it is put back.
                state.serverFields[record.name] = CrewCloudRecord.systemFields(of: ck)
                if let wanted = state.sent[record.name]?.record, !wanted.matchesServerCopy(record) { resend.append(record.name) }
            } else {
                receive(record, imageFile: image, origin: origin)
            }
        }
        let deletions = deletions.filter { $0.zoneName == Self.zoneName }
        // All of them first: a receipt is kept unless its report is known to be gone.
        for deletion in deletions { state.recordIsGone(deletion.name) }
        for deletion in deletions {
            withdrawDelete(of: deletion.name)
            if let report = CrewRecordType.receipt.id(fromName: deletion.name) {
                state.receiptWasDeleted(report, at: dependencies.now())
                receiptsQueued.remove(report)
                continue
            }
            if deletion.type == CKRecord.SystemType.share {
                // The share was deleted (the system sheet's own Stop
                // Sharing): nobody is connected. Nothing more is deleted.
                hearFetchedShare([])
                shareRevision += 1
            } else if state.sent[deletion.name] != nil {
                // An owner record deleted by someone else: put back, as new.
                state.serverFields[deletion.name] = nil
                resend.append(deletion.name)
            } else if deletion.type == CrewRecordType.stopReport.rawValue, state.inbox[deletion.name] != nil {
                // Work that isn't in the log yet, and this is the only copy.
                continue
            } else if forget(deletion.name) {
                dependencies.files.removePhoto(named: deletion.name, for: operatorID)
            } else {
                // An old shared item, gone: no longer counted.
                state.serverFields[deletion.name] = nil
            }
        }
        if !resend.isEmpty { engine?.queue(saves: resend, deletes: []) }
        sendReceipts()
    }

    /// The zone is gone from iCloud (deleted on another device, or in
    /// iCloud's settings): the bookkeeping about it is cleared and
    /// publishing stops, or the zone would come back. Nothing else is
    /// deleted, here or anywhere: what crew sent stays for the import. The
    /// way back is the owner's own tap (`startSharing`).
    private func zoneWasDeleted() {
        forgetZone()
        state.photosTaken = []
        state.stoppedAfterZoneDelete = true
        look = .noZone
        stopEngine(.problem(.zoneDeleted))
    }

    private func sent(saved: [CKRecord], failed: [CrewFailedSave], deleted: [String],
                      failedDeletes: [String: CrewSendProblem]) {
        // A refused save whose copy in iCloud is another business's record.
        if let companyName = failed.lazy.compactMap(\.serverRecord)
            .compactMap({ self.otherBusinessName(in: $0) }).first {
            return foundOtherBusiness(companyName: companyName)
        }
        let zoneMissing = failed.contains { $0.problem == .zoneNotFound }
            || failedDeletes.values.contains(.zoneNotFound)
        if zoneMissing {
            // iCloud had confirmed the zone: it was deleted since, and making
            // it again would undo another device's Delete Everything.
            if knowsZone { return zoneWasDeleted() }
            // Never confirmed. Without the owner's setup in flight there is
            // nothing to make: not set up.
            guard state.setupRequested else {
                forgetZone()
                look = .noZone
                return stopEngine(notSetUp)
            }
            // The owner's setup: the zone may be made, and then everything
            // goes again from the next pass (not this send's: a zone save
            // that just failed waits for it too).
            state.sent = [:]
            state.serverFields = [:]
            state.pendingDeletes = []
            receiptsQueued = []
            zoneSaveQueued = false
            if !zoneSaveFailedThisSend { scheduleSync() }
            return
        }
        for ck in saved where isOwn(ck.recordID.zoneID) {
            if let report = CrewRecordType.receipt.id(fromName: ck.recordID.recordName) {
                receiptsQueued.remove(report)
                if let receipt = Self.receipt(in: ck) {
                    state.receiptWasSaved(receipt, systemFields: CrewCloudRecord.systemFields(of: ck))
                }
                continue
            }
            state.serverFields[ck.recordID.recordName] = CrewCloudRecord.systemFields(of: ck)
        }
        for name in deleted {
            guard !CrewCleanup.covers(name) else {
                cleanedUp(name)
                continue
            }
            state.serverFields[name] = nil
            state.pendingDeletes.remove(name)
        }
        for (name, problem) in failedDeletes {
            guard !CrewCleanup.covers(name) else {
                cleanUpWasRefused(name, problem)
                continue
            }
            switch problem {
            case .willRetry:
                continue
            case .unknownItem, .zoneNotFound:
                // Already gone.
                state.serverFields[name] = nil
            case .serverRecordChanged, .quotaExceeded, .notSignedIn, .other:
                // Asked again at the next pass.
                state.pendingDeletes.insert(name)
                note(problem)
            }
        }
        var resend: [String] = []
        for failure in failed {
            if let report = CrewRecordType.receipt.id(fromName: failure.name) {
                receiptWasRefused(report, failure)
                continue
            }
            switch failure.problem {
            case .serverRecordChanged:
                // iCloud's copy wins as the base; the local fields go on it
                // and are sent again only if they still differ.
                guard let server = failure.serverRecord, isOwn(server.recordID.zoneID) else { continue }
                state.serverFields[failure.name] = CrewCloudRecord.systemFields(of: server)
                let theirs = CrewCloudRecord.crewRecord(from: server)?.record
                if let wanted = state.sent[failure.name]?.record, !(theirs.map { wanted.matchesServerCopy($0) } ?? false) {
                    resend.append(failure.name)
                }
            case .zoneNotFound:
                continue   // handled above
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
        if failed.isEmpty && failedDeletes.isEmpty && !(saved.isEmpty && deleted.isEmpty) { sendProblem = nil }
        if !resend.isEmpty { engine?.queue(saves: resend, deletes: []) }
        sendReceipts(evenRefused: false)
    }

    private func note(_ problem: CrewSendProblem) {
        switch problem {
        case .quotaExceeded: (sendProblem, fullAt) = (.iCloudFull, dependencies.now())
        case .notSignedIn: sendProblem = .notSignedIn
        case .other(let code): sendProblem = .couldNotSend(code: code)
        case .serverRecordChanged: sendProblem = .couldNotSend(code: CKError.Code.serverRecordChanged.rawValue)
        case .zoneNotFound, .unknownItem, .willRetry: return
        }
        if let sendProblem { status = .problem(sendProblem) }
    }

    // MARK: What crew send

    /// Whether `name` was here, read or not.
    private func forget(_ name: String) -> Bool {
        let isUnread = state.unread.removeValue(forKey: name) != nil
        guard let item = state.inbox.removeValue(forKey: name) else { return isUnread }
        if let run = try? CrewRun(record: item.record) {
            state.keepLast(run, item.origin)
            state.keepWhatsLeft(of: run, at: dependencies.now())
        }
        state.runsOver.remove(name)
        return true
    }

    /// The one place the crew's records (runs, stop reports, photos) arrive.
    /// It only keeps them, with a photo's picture; `importWork` makes jobs of
    /// them once the fetch is over. A record this build can't read (a later format,
    /// a missing ID), or whose picture couldn't be copied, is listed in
    /// `unread`; a version of it kept before stays.
    private func receive(_ record: CrewRecord, imageFile: URL?, origin: CrewRecordOrigin) {
        // Dismissed as it is.
        if let seen = state.unread[record.name], seen.isDismissed == true, record.whole("revision") ?? 0 <= seen.revision ?? 0 {
            state.receipts[record.name]?.isReportGone = nil
            return
        }
        do {
            switch CrewRecordType(rawValue: record.type) {
            case .run:
                _ = try CrewRun(record: record)
                state.runsOver.remove(record.name)
            case .stopReport:
                state.receipts[record.name]?.isReportGone = nil
                _ = try CrewStopReport(record: record)
            case .photo:
                state.receipts[record.name]?.isReportGone = nil
                _ = try CrewPhoto(record: record)
                // In the records already, or deleted from them by the owner.
                if state.photosTaken.contains(record.name) || state.receipts[record.name]?.isRemoved == true {
                    state.unread[record.name] = nil
                    return
                }
                guard let imageFile else { throw CocoaError(.fileNoSuchFile) }
                try dependencies.files.keepPhoto(from: imageFile, named: record.name, for: operatorID)
            default: return
            }
        } catch {
            let reason = CrewUnreadRecord.Reason(error)
            Self.log.error("A crew record couldn't be read: \(reason.rawValue, privacy: .public)")
            let wasUnread = state.unread[record.name]?.reason.isOfPicture == true
            let isReport = record.type == CrewRecordType.stopReport.rawValue
            state.unread[record.name] = CrewUnreadRecord(type: record.type, name: record.name, reason: reason,
                                                         build: dependencies.build(), report: record.text("reportID"),
                                                         isReadAgain: wasUnread ? true : nil, origin: isReport ? origin : nil,
                                                         revision: isReport ? record.whole("revision") : nil)
            dropIfDismissed(record.name)
            return
        }
        // Until this picture has been looked at (`setAside`).
        if state.unread[record.name]?.reason != .badPicture { state.unread[record.name] = nil }
        state.inbox[record.name] = CrewInboxRecord(record, origin: origin)
        // Worked out for the version before; the next import looks at this one.
        holds[record.name] = nil
        photoHolds[record.name] = nil
    }

    /// A report that can't be read, and that the owner has dismissed as it is,
    /// here or on another of their devices: nothing more to list.
    private func dropIfDismissed(_ name: String) {
        guard let unread = state.unread[name], unread.isBrokenReport, let kept = state.receipts[name], kept.isRemoved,
              unread.revision ?? 0 <= kept.revision else { return }
        state.unread[name] = nil
    }

    // MARK: Receipts

    private static func receipt(in ck: CKRecord) -> CrewReceipt? {
        CrewCloudRecord.crewRecord(from: ck).flatMap { try? CrewReceipt(record: $0.record) }
    }

    private func hearReceipt(_ record: CrewRecord, _ ck: CKRecord, _ origin: CrewRecordOrigin) {
        let isOwners = origin.changedBy == CKCurrentUserDefaultName
        guard let receipt = try? CrewReceipt(record: record), receipt.recordName == record.name else {
            // Written over ours by a helper, as a readable one would be. The
            // business's own, from a newer PlowR, is left as it is.
            guard let report = CrewRecordType.receipt.id(fromName: record.name), state.receipts[report] != nil else { return }
            guard !isOwners else {
                state.receipts[report]?.isConfirmed = nil
                return
            }
            state.hearUnreadable(report, systemFields: CrewCloudRecord.systemFields(of: ck),
                                 mayRewrite: receiptsRewritten.insert(report).inserted)
            return
        }
        let report = receipt.reportID
        state.hear(receipt, systemFields: CrewCloudRecord.systemFields(of: ck), isOwners: isOwners,
                   mayRewrite: !isOwners && state.receipts[report] != nil && receiptsRewritten.insert(report).inserted)
        // One still waiting is read from here when it goes.
        if state.receipts[report]?.isWaiting != true { receiptsQueued.remove(report) }
        // A photo that couldn't be read, and that another device's owner deleted.
        if CrewRecordType.photo.id(fromName: report) != nil, state.receipts[report]?.isRemoved == true { state.unread[report] = nil }
        dropIfDismissed(report)
    }

    private func receiptWasRefused(_ report: String, _ failure: CrewFailedSave) {
        switch failure.problem {
        case .serverRecordChanged:
            // Ours goes again at once only on iCloud's own copy: without one it
            // would be refused again, and again.
            guard let server = failure.serverRecord, isOwn(server.recordID.zoneID), server.recordID.recordName == failure.name,
                  let record = CrewCloudRecord.crewRecord(from: server)?.record, record.type == CrewRecordType.receipt.rawValue else {
                receiptsRefused.insert(report)
                return
            }
            let isOwners = CrewRecordOrigin(server).changedBy == CKCurrentUserDefaultName
            let systemFields = CrewCloudRecord.systemFields(of: server)
            if let theirs = try? CrewReceipt(record: record), theirs.reportID == report {
                state.hear(theirs, systemFields: systemFields, isOwners: isOwners, mayRewrite: true)
            } else if isOwners, (try? record.format()).map({ $0 > CrewFormat.current }) ?? true {
                // The business's own, from a newer PlowR: not written over.
                receiptsRefused.insert(report)
                return
            } else {
                state.hearUnreadable(report, systemFields: systemFields, mayRewrite: true)
            }
            receiptsQueued.remove(report)
        case .unknownItem:
            receiptsQueued.remove(report)
            state.receipts[report]?.systemFields = nil
        case .zoneNotFound, .willRetry:
            break   // the zone is seen to above; the engine tries again itself
        case .quotaExceeded, .notSignedIn, .other:
            // Offered again at the next pass, not in answer to this.
            receiptsRefused.insert(report)
            note(failure.problem)
        }
    }

    /// Hands the engine every receipt iCloud doesn't have as it is here.
    /// `evenRefused`: also those it has just refused.
    private func sendReceipts(evenRefused: Bool = true) {
        guard knowsZone, engineStarted, let engine else { return }
        if evenRefused {
            receiptsQueued.subtract(receiptsRefused)
            receiptsRefused = []
        }
        let reports = state.receipts.filter { $0.value.isWaiting && !receiptsQueued.contains($0.key) }.keys.sorted()
        guard !reports.isEmpty else { return }
        receiptsQueued.formUnion(reports)
        engine.queue(saves: reports.map { CrewRecordType.receipt.name($0) }, deletes: [])
    }

    /// The owner is deleting these: written down first, and believed once the
    /// records don't have them.
    private func ownerDeletes(_ removals: [CrewRemoval]) {
        readStateIfOwed()
        guard mayUseICloud, !dependencies.syncOff(), !erased, !stopping,
              knowsZone || look == .notYet || look == .couldNotAsk else { return }
        // A photo's too when its report has left iCloud: it may still be there.
        let mine = removals.filter { $0.operatorID == operatorID }
        guard !mine.isEmpty else { return }
        for removal in mine {
            state.removals[removal.name] = removal
            withdrawDelete(of: removal.name)
            removalsHere.insert(removal.name)
        }
        saveState()
        scheduleSync()
    }

    /// Writes the receipt of each thing the owner deleted. One still in the
    /// records is waited for in this launch, whose save may be coming; one from
    /// an earlier launch was never deleted.
    private func settleRemovals() {
        guard !state.removals.isEmpty, mayUseICloud, !erased, let container = context?.container else { return }
        let records = ModelContext(container)
        records.autosaveEnabled = false
        var changed = false
        for (name, removal) in state.removals {
            guard let isGone = try? CrewRemovals.isGone(removal, in: records) else { continue }
            guard isGone || !removalsHere.contains(name) else { continue }
            if isGone {
                state.noteRemoved(removal, at: dependencies.now())
                noteSavedHere(name)
                receiptsQueued.remove(name)
            }
            state.removals[name] = nil
            removalsHere.remove(name)
            changed = true
        }
        if changed { saveState() }
    }

    /// The reports the business has, by their receipts, that made nothing found
    /// here three days on, though its own records have come from iCloud since:
    /// the device that took them in may have been lost. Not one whose report is
    /// neither here nor in iCloud.
    var missingReports: [String] {
        guard let context, let ownImportAt else { return [] }
        let now = dependencies.now()
        return state.receipts.filter { name, kept in
            !kept.isRemoved && (kept.isReportGone != true || state.inbox[name] != nil) && ownImportAt > kept.importedAt
                && now.timeIntervalSince(kept.importedAt) >= CrewKeptReceipt.waitsAtMost
                && (try? CrewPhotos.home(ofReport: name, in: context) == nil) == true
        }.keys.sorted()
    }

    /// Add to Jobs, of a missing report or one changed after its job was
    /// deleted. False: it isn't in the records, or not yet, and stays listed.
    func addToLog(report name: String) async -> Bool {
        guard mayUseICloud, state.receipts[name] != nil, await bring(name) else { return false }
        askedFor.insert(name)
        withdrawDelete(of: name)
        importIsDue = true
        await publishNow()
        return state.receipts[name]?.isRemoved != true && state.inbox[name] == nil
    }

    /// Don't Add: it is as if its job had been deleted, this version of it too.
    func dontAdd(report name: String) {
        guard let kept = state.receipts[name] else { return }
        let report = state.inbox[name].flatMap { try? CrewStopReport(record: $0.record) }
        state.noteRemoved(CrewRemoval(name: name, operatorID: operatorID, revision: report?.revision ?? kept.revision,
                                      clientID: report?.clientID ?? ""), isUnreadable: kept.isUnreadable, at: dependencies.now())
        noteSavedHere(name)
        state.inbox[name] = nil
        state.importFailures[name] = nil
        askedFor.remove(name)
        receiptsQueued.remove(name)
        settleDismissed()
        saveState()
        sendReceipts()
    }

    /// Dismiss, of a report that can't be read (`waitingWork`). With nothing made
    /// of the report, its receipt says so to the owner's other devices, and to the
    /// cleanup. Else only this device notes it: the receipt stays as it is, and an
    /// earlier version that waits here stays too, with its question.
    func dismiss(report name: String) {
        let isUnusable = holds[name] == .unusable, item = isUnusable ? state.inbox[name] : nil
        var seen = state.unread[name].flatMap { $0.isBrokenReport ? $0 : nil }
        guard isUnusable || seen != nil else { return }
        if let item {
            let revision = max(item.record.whole("revision") ?? 0, seen?.revision ?? 0)
            seen = CrewUnreadRecord(type: item.stored.type, name: name, reason: .incomplete, build: dependencies.build(),
                                    origin: item.origin, revision: revision)
            state.inbox[name] = nil
            state.importFailures[name] = nil
            askedFor.remove(name)
        }
        seen?.isDismissed = true
        // One that only a newer PlowR reads isn't what was dismissed.
        let newer = state.unread[name].flatMap { $0.isBrokenReport ? nil : $0 }
        state.unread[name] = seen
        settleDismissed(clientIDs: [name: item?.record.text("clientID") ?? ""])
        if let newer { state.unread[name] = newer }
        saveState()
        sendReceipts()
    }

    /// Writes the receipt of each dismissed report that nothing was made of, once no
    /// version of it waits here. With the zone gone there is nobody to tell, and it
    /// can't come again. Whether there were any.
    @discardableResult
    private func settleDismissed(clientIDs: [String: String] = [:]) -> Bool {
        var isAny = false
        for (name, seen) in state.unread where seen.isDismissed == true && state.inbox[name] == nil && !isTaken(report: name) {
            if knowsZone {
                // Of a job the owner deleted, that is still what is true of it.
                let kept = state.receipts[name], isDeleted = kept?.isRemoved == true && kept?.isUnreadable != true
                state.noteRemoved(CrewRemoval(name: name, operatorID: operatorID, revision: seen.revision ?? 0,
                                              clientID: clientIDs[name] ?? ""),
                                  isUnreadable: !isDeleted, at: dependencies.now())
                noteSavedHere(name)
                receiptsQueued.remove(name)
            }
            state.unread[name] = nil
            isAny = true
        }
        return isAny
    }

    private func home(ofReport name: String) -> CrewPasses.Successor? {
        context.flatMap { try? CrewPhotos.home(ofReport: name, in: $0) }
    }

    /// Something was made of the report, here or by its receipt, that the owner
    /// hasn't deleted.
    private func isTaken(report name: String) -> Bool {
        guard let kept = state.receipts[name] else { return home(ofReport: name) != nil }
        return kept.isUnreadable ? home(ofReport: name) != nil : !kept.isRemoved
    }

    /// The same, of a job: here, or on its way from another device.
    func hasJob(report name: String) -> Bool {
        guard isTaken(report: name) else { return false }
        switch home(ofReport: name) {
        case .job: return true
        case .pass: return false
        case nil: return state.receipts[name]?.namesJob == true && !missingReports.contains(name)
        }
    }

    /// What an import is told: one that couldn't be read says nothing against
    /// what is in the records.
    private func receiptState(of name: String) -> CrewImportRules.Receipt {
        if askedFor.contains(name) { return .none }
        return isDismissed(report: name) && home(ofReport: name) != nil ? .taken : state.receiptState(of: name)
    }

    /// A version after the first of a report that no receipt here tells of: the
    /// device that took the first in may not have been heard yet.
    func mayBeAJobElsewhere(report name: String, revision: Int?) -> Bool {
        state.receipts[name] == nil && revision ?? 0 >= 2
    }

    /// Whether iCloud may have no receipts here yet for the reports that came:
    /// another device may have made a job of one.
    var mayLackReceipts: Bool { state.isFetchPartial }

    /// All iCloud has of the report is a change the owner knows can't be read.
    func canNotBeAdded(report name: String) -> Bool { state.unread[name]?.isDismissed == true && state.inbox[name] == nil }

    /// Whether the owner dismissed an earlier version of it.
    func isDismissed(report name: String) -> Bool { state.receipts[name]?.isUnreadable == true }

    /// Save to Client's Photos, of photos with no job (`CrewHeldPhoto.hasNoJob`):
    /// each goes to `client`'s gallery, or with its job if that has come since.
    /// One is gone from here only once it is saved. How many couldn't be.
    func savePhotos(_ names: [String], toClient client: String) async -> Int {
        guard let container = context?.container else { return names.count }
        let business = operatorID
        var done = 0
        for name in names {
            guard business == operatorID, !erased else { break }
            guard let item = state.inbox[name], let photo = try? CrewPhoto(record: item.record) else {
                done += 1   // with its job by now
                continue
            }
            let importer = CrewPhotoImporter(container: container, operatorID: business,
                                             clientOfDeleted: [photo.reportID: client], save: dependencies.saveJob)
            let file = dependencies.files.photosFolder(for: business).appending(path: name)
            let read = await Task.detached(priority: .utility) { Self.read(file) }.value
            // One with no ID of its own gets one: it is known here by its name.
            let id = UUID(uuidString: photo.photoID) ?? UUID()
            guard business == operatorID, !erased, state.inbox[name] == item, case .picture(let picture) = read,
                  let place = try? importer.attach(photo, id: id, picture: picture, arrivedAt: item.origin.savedAt ?? dependencies.now()),
                  place != .noReport else { continue }
            photoIsIn(name)
            refreshScreens(photo: id)
            done += 1
        }
        return names.count - done
    }

    /// Delete, of the same: as if the owner had deleted each from the records,
    /// so it doesn't come back on another of their devices.
    func deletePhotos(_ names: [String]) {
        for name in names {
            guard let item = state.inbox[name], let photo = try? CrewPhoto(record: item.record) else { continue }
            if knowsZone {
                state.noteRemoved(CrewRemoval(name: name, operatorID: operatorID, report: photo.reportID), at: dependencies.now())
                receiptsQueued.remove(name)
            }
            photoIsIn(name)
        }
        sendReceipts()
    }

    /// Whether the report is in the inbox, fetched if it has to be.
    private func bring(_ name: String) async -> Bool {
        if state.inbox[name] != nil { return true }
        let business = operatorID
        guard let engine, let answer = try? await engine.fetch([name]),
              engine === self.engine, business == operatorID, !stopping, !erased else { return false }
        for ck in answer.records where isOwn(ck.recordID.zoneID) && ck.recordID.recordName == name {
            guard let (record, image, origin) = CrewCloudRecord.crewRecord(from: ck) else { continue }
            receive(record, imageFile: image, origin: origin)
        }
        if answer.gone.contains(name) { state.receipts[name]?.isReportGone = true }
        saveState()
        return state.inbox[name] != nil
    }

    /// Whether the helper still reads that the business has `job`: iCloud has
    /// its receipt, and their phone hasn't dropped the job yet
    /// (`CrewOutbox.keepsSentWork`).
    func hasReceipt(for job: ServiceRecord) -> Bool {
        guard !job.crewReportID.isEmpty, let kept = state.receipts[job.crewReportID] else { return false }
        return !kept.isWaiting && kept.systemFields != nil
            && dependencies.now().timeIntervalSince(kept.importedAt) <= CrewOutbox.keepsSentWork
    }

    // MARK: Cleaning up iCloud

    /// Whether what is known here is enough to delete anything by: all iCloud
    /// had has been fetched in this launch, and the state is the one kept.
    private var mayCleanUp: Bool {
        mayUseICloud && !dependencies.syncOff() && !erased && !stopping && !operatorID.isEmpty && knowsZone && engineStarted
            && hasFetched && !isFetching && !state.isFetchPartial && !stateIsUnreadable && !stateIsOwed
    }

    private func look(in container: ModelContainer) -> (rules: CrewCleanup, found: CrewCleanup.Found)? {
        let records = ModelContext(container)
        records.autosaveEnabled = false
        let rules = CrewCleanup(state: state, records: records, now: dependencies.now(), uploadBegan: dependencies.uploadBegan())
        guard let found = try? rules.look() else { return nil }
        return (rules, found)
    }

    /// Deletes from the zone what the business has safely (`CrewCleanup`), after
    /// a fetch. By itself, as `readAgain`: it asks iCloud first.
    private func cleanUp() {
        guard cleanUpIsDue, mayCleanUp, let container = context?.container, let engine else { return }
        cleanUpIsDue = false
        guard let found = look(in: container)?.found else { return }
        if !found.firstSeen.isEmpty {
            for name in found.firstSeen { noteSavedHere(name) }
            saveState()
        }
        let deletes = found.deletes.filter { !deletesRefused.contains($0.key) && !isAnswerGood(for: $0.key) }
        guard !deletes.isEmpty else { return }
        cleaningUp = Task { [weak self] in await self?.delete(deletes, in: container, from: engine) }
    }

    private func delete(_ deletes: [String: String], in container: ModelContainer, from engine: any CrewEngine) async {
        // From before it is asked: PlowR may be suspended while it answers.
        let business = operatorID, askedAt = dependencies.instant()
        guard let answer = try? await engine.fetch(CrewCleanup.names(toAskFor: deletes)) else {
            Self.log.info("Nothing was cleaned up: iCloud couldn't be asked")
            return
        }
        // Everything is looked at again: iCloud took its time.
        guard engine === self.engine, business == operatorID, mayCleanUp, let (rules, found) = look(in: container) else { return }
        let names = rules.stillTrue(found.deletes.filter { deletes[$0.key] == $0.value }, by: answer)
        guard !names.isEmpty else { return }
        let before = state.crewDeletes
        state.crewDeletes = names.union(deletesAsked.keys)
        guard saveState() else {
            state.crewDeletes = before
            return
        }
        for name in names { deletesAsked[name] = askedAt }
        engine.queue(saves: [], deletes: names.sorted())
    }

    /// The last check: the engine keeps what it was asked across launches, and
    /// for as long as there is no connection. One refused here is dropped, and
    /// iCloud is asked about it again after the next fetch.
    func mayDelete(named name: String) -> Bool {
        guard CrewCleanup.covers(name) else { return true }
        guard mayCleanUp, isAnswerGood(for: name), state.crewDeletes.contains(name) else { return false }
        // A receipt that has more to say by now stays.
        return CrewRecordType.receipt.id(fromName: name).map { state.receipts[$0]?.isWaiting == false } ?? true
    }

    private func isAnswerGood(for name: String) -> Bool {
        guard let askedAt = deletesAsked[name] else { return false }
        return askedAt.duration(to: dependencies.instant()) <= Self.answerIsGoodFor
    }

    private func withdrawDelete(of name: String) {
        state.crewDeletes.remove(name)
        deletesAsked[name] = nil
    }

    /// iCloud no longer has `name`. If it has changed here since that was asked,
    /// or a receipt is still needed, what is here stays.
    private func cleanedUp(_ name: String) {
        let isAsItWas = state.crewDeletes.contains(name)
        withdrawDelete(of: name)
        if let report = CrewRecordType.receipt.id(fromName: name) {
            if isAsItWas, state.receipts[report]?.isWaiting == false, !state.needsReceipt(of: report) {
                state.forgetReceipt(of: report)
            } else {
                state.receiptWasDeleted(report, at: dependencies.now())
                receiptsQueued.remove(report)
            }
        } else if CrewRecordType.run.id(fromName: name) != nil {
            if isAsItWas { _ = forget(name) }
        } else {
            state.recordIsGone(name)
        }
    }

    private func cleanUpWasRefused(_ name: String, _ problem: CrewSendProblem) {
        switch problem {
        case .willRetry:
            return
        case .unknownItem, .zoneNotFound:
            cleanedUp(name)   // already gone
        case .serverRecordChanged, .quotaExceeded, .notSignedIn, .other:
            withdrawDelete(of: name)
            deletesRefused.insert(name)
            // The rest is housekeeping, and nothing the owner can do about.
            if problem == .quotaExceeded || problem == .notSignedIn { note(problem) }
            Self.log.error("iCloud refused to delete a crew record")
        }
    }

    private func noteSavedHere(_ name: String) {
        state.noteSavedHere(name, at: dependencies.now(), latestUploadBegan: dependencies.latestUploadBegan())
    }

    // MARK: Into the Service Log

    /// Whether what is in the inbox may go in this business's log now. The
    /// plan isn't asked: work already done comes in whatever the owner pays.
    private var mayImport: Bool {
        isAvailable && !dependencies.skipsCloudKit() && !dependencies.syncOff() && !erased && !stopping
            && !operatorID.isEmpty && !isFetching
            // The zone is this business's, or it was and is gone. Not another
            // business's, nor one nobody has looked at yet.
            && (knowsZone || look == .noZone)
            // Something on screen is changed and not saved: its save writes the
            // whole client or visit, and would undo what a job had moved on it.
            // That save starts the next pass.
            && context?.hasChanges == false
    }

    /// The reports first, then the photos that go with what was made of them.
    /// Due again if either was cut short: signed out, erased, fetching again,
    /// or a form in use since the one before.
    private func importWork() async {
        guard importIsDue, mayImport, let container = context?.container else { return }
        importIsDue = false
        // Why something is held isn't in the file.
        defer { workRevision &+= 1 }
        removeStrayPictures()
        let business = operatorID
        guard await importReports(of: business, into: container), await importPhotos(of: business, into: container) else {
            importIsDue = true
            return
        }
    }

    /// Deletes the pictures here that no record kept here names: the app
    /// stopped, or the delete failed, once their photo had left. As there, only
    /// once the file doesn't list them either. None while that file can't be
    /// read: it may name them, and they may be the only copy.
    private func removeStrayPictures() {
        guard !stateIsUnreadable else { return }
        let strays = dependencies.files.photoNames(for: operatorID).filter { state.inbox[$0] == nil && state.unread[$0] == nil }
        guard !strays.isEmpty, saveState() else { return }
        for name in strays { dependencies.files.removePhoto(named: name, for: operatorID) }
    }

    /// Makes a job, or a passed stop's check or missed stop, of each report
    /// kept here, the earliest finished first. A report leaves the inbox only
    /// once that is saved. One that can't be either yet stays, and `heldReports`
    /// says why. False: it was cut short.
    private func importReports(of business: String, into container: ModelContainer) async -> Bool {
        let runs = state.inbox.values.compactMap { try? CrewRun(record: $0.record) }
        let runsByID = Dictionary(runs.map { ($0.runID, $0) }, uniquingKeysWith: { first, _ in first })
        let names = state.inbox.values.filter { $0.stored.type == CrewRecordType.stopReport.rawValue }
            .map { (name: $0.stored.name, finishedAt: $0.record.date("finishedAt") ?? .distantPast) }
            .sorted { ($0.finishedAt, $0.name) < ($1.finishedAt, $1.name) }
            .map(\.name)
        holds = holds.filter { state.inbox[$0.key] != nil }
        for name in names {
            guard mayImport, business == operatorID else { return false }
            guard let item = state.inbox[name] else { continue }
            let importer = CrewImporter(container: container, operatorID: business,
                                        clientsAreHere: dependencies.ownImportSucceeded(),
                                        // No zone: nothing more is coming.
                                        runsAreHere: hasFetched || !knowsZone,
                                        names: state.names, receipt: receiptState(of: name),
                                        receiptsAreHere: !state.isFetchPartial || askedFor.contains(name),
                                        save: dependencies.saveJob)
            let report = try? CrewStopReport(record: item.record)
            var hold = importer.take(item, run: report.flatMap { runsByID[$0.runID] ?? state.runsGone[$0.runID]?.run(id: $0.runID) })
            if hold == nil, let report {
                refreshScreens(clientID: report.clientID)
                if !noteTaken(report, by: importer) { hold = .notSaved }
            }
            holds[name] = hold
            let failures = hold == .notSaved ? state.importFailures[name, default: 0] + 1 : nil
            if hold == nil { state.inbox[name] = nil }
            if hold == nil || failures != state.importFailures[name] {
                state.importFailures[name] = failures
                saveState()
            }
            // A storm's worth of stops doesn't hold up the screen.
            await Task.yield()
        }
        if settleDismissed() {
            saveState()
            sendReceipts()
        }
        return true
    }

    /// `report` is done with: its receipt says so, if the records do. Only
    /// what was read back from them is ever said to be received. With the zone
    /// gone there is nobody to tell.
    private func noteTaken(_ report: CrewStopReport, by importer: CrewImporter) -> Bool {
        let name = report.recordName
        do {
            let recordID = try importer.recordID(ofReport: name)
            guard recordID != nil || importer.receipt != .none else { return false }
            if knowsZone {
                state.noteTaken(report, recordID: recordID ?? "", isAskedFor: askedFor.contains(name),
                                isHere: recordID != nil, at: dependencies.now())
                noteSavedHere(name)
            } else if askedFor.contains(name) {
                state.receipts[name] = nil
            }
            askedFor.remove(name)
            return true
        } catch {
            Self.log.error("What was made of a report couldn't be read back: \(error.localizedDescription, privacy: .public)")
            return false
        }
    }

    /// Puts each photo kept here with what was made of its report, one save
    /// each. It and its picture leave only once that is saved; one that waits
    /// stays, and `heldPhotos` says why. False: it was cut short.
    private func importPhotos(of business: String, into container: ModelContainer) async -> Bool {
        photoHolds = photoHolds.filter { state.inbox[$0.key] != nil }
        // Until it is known which of them the owner deleted.
        guard !state.isFetchPartial else { return true }
        let photos = state.inbox.values.compactMap { try? CrewPhoto(record: $0.record) }
            .sorted { ($0.takenAt, $0.photoID) < ($1.takenAt, $1.photoID) }
        let importer = CrewPhotoImporter(container: container, operatorID: business,
                                         clientOfDeleted: state.receipts.compactMapValues { $0.isRemoved ? $0.clientID : nil },
                                         save: dependencies.saveJob)
        for photo in photos {
            guard mayImport, business == operatorID else { return false }
            let name = photo.recordName
            guard let item = state.inbox[name] else { continue }
            // Deleted by the owner, on another device or before this one had it.
            if state.receipts[name]?.isRemoved == true {
                photoIsIn(name)
                continue
            }
            guard let id = UUID(uuidString: photo.photoID) else {
                photoHolds[name] = .unusable
                continue
            }
            do {
                var place = try importer.place(of: photo, id: id)
                if place == .found || place == .gallery {
                    let file = dependencies.files.photosFolder(for: business).appending(path: name)
                    // Off the main thread: a day's photos would hold up the screen.
                    let read = await Task.detached(priority: .utility) { Self.read(file) }.value
                    // A newer copy, or none any more, or no longer this business.
                    guard mayImport, business == operatorID, state.inbox[name] == item else { return false }
                    switch read {
                    case .picture(let picture):
                        place = try importer.attach(photo, id: id, picture: picture,
                                                    arrivedAt: item.origin.savedAt ?? .now)
                    case .unreadable(let reason):
                        setAside(photo, reason)
                        continue
                    case .notNow:
                        throw CocoaError(.fileReadUnknown)
                    }
                }
                guard place != .noReport else {
                    photoHolds[name] = .waitingForReport
                    continue
                }
                photoIsIn(name)
                if place != .alreadyIn { refreshScreens(photo: id) }
            } catch {
                Self.log.error("A helper's photo couldn't be saved: \(error.localizedDescription, privacy: .public)")
                photoHolds[name] = .notSaved
                state.importFailures[name, default: 0] += 1
                saveState()
            }
            await Task.yield()
        }
        return true
    }

    private nonisolated enum PictureRead {
        case picture(Data)
        case unreadable(CrewUnreadRecord.Reason)
        /// The file is there and this phone can't open it now.
        case notNow
    }

    private nonisolated static func read(_ file: URL) -> PictureRead {
        guard let data = try? Data(contentsOf: file) else {
            return FileManager.default.fileExists(atPath: file.path) ? .notNow : .unreadable(.noPicture)
        }
        return CrewPhotoImporter.readable(data).map { .picture($0) } ?? .unreadable(.badPicture)
    }

    /// `name` is in the records: it goes from here, and isn't taken in again.
    /// Its picture is deleted only once the file no longer lists it.
    private func photoIsIn(_ name: String) {
        let before = state
        state.inbox[name] = nil
        state.unread[name] = nil
        state.importFailures[name] = nil
        state.photosTaken.insert(name)
        noteSavedHere(name)
        photoHolds[name] = nil
        guard saveState() else {
            state = before
            return
        }
        dependencies.files.removePhoto(named: name, for: operatorID)
    }

    /// Its picture can't be read. iCloud's copy is fetched again, once; if that
    /// is no better its job says so (`unreadablePhotoCount`). With no zone to
    /// ask, this is the only copy, and it stays.
    private func setAside(_ photo: CrewPhoto, _ reason: CrewUnreadRecord.Reason) {
        let name = photo.recordName
        guard knowsZone else {
            photoHolds[name] = .unreadable
            return
        }
        let isReadAgain = state.unread[name]?.reason.isOfPicture == true
        let before = state
        state.inbox[name] = nil
        state.importFailures[name] = nil
        state.unread[name] = CrewUnreadRecord(type: CrewRecordType.photo.rawValue, name: name, reason: reason,
                                              build: dependencies.build(), report: photo.reportID,
                                              isReadAgain: isReadAgain ? true : nil)
        photoHolds[name] = nil
        guard saveState() else {
            state = before
            return
        }
        dependencies.files.removePhoto(named: name, for: operatorID)
        guard !isReadAgain else { return }
        readsAgain = true
        passAgain = true
    }

    /// The screens' own context keeps what it read before a job was saved
    /// beside it until it fetches again: an edit made on that would put the
    /// client's old totals, or the visit's old status, back.
    private func refreshScreens(clientID: String) {
        guard let context, let id = UUID(uuidString: clientID) else { return }
        _ = try? context.fetch(FetchDescriptor<Client>(predicate: #Predicate { $0.id == id }))
        _ = try? context.fetch(FetchDescriptor<ScheduledVisit>(predicate: #Predicate { $0.clientID == clientID }))
        _ = try? context.fetch(FetchDescriptor<ServiceRecord>(predicate: #Predicate { $0.clientID == clientID }))
        _ = try? context.fetch(FetchDescriptor<TriggerCheck>(predicate: #Predicate { $0.clientID == clientID }))
        _ = try? context.fetch(FetchDescriptor<MissedStop>(predicate: #Predicate { $0.clientID == clientID }))
    }

    /// As above: an edit of a photo here must not put an older one back.
    private func refreshScreens(photo id: UUID) {
        _ = try? context?.fetch(FetchDescriptor<StopPhoto>(predicate: #Predicate { $0.id == id }))
    }

    /// The photos here that aren't with a job, and why, by name.
    var heldPhotos: [CrewHeldPhoto] {
        photoHolds.compactMap { name, hold in
            guard let item = state.inbox[name], let photo = try? CrewPhoto(record: item.record) else { return nil }
            return CrewHeldPhoto(name: name, report: photo.reportID, hold: hold, arrivedAt: item.origin.savedAt ?? photo.takenAt,
                                 failures: state.importFailures[name] ?? 0)
        }
        .sorted { $0.name < $1.name }
    }

    /// How many photos of the report named `report` can't be read, fetched
    /// again and all: its job says so. Not one that another of the business's
    /// devices could read, whose photo has come from there.
    func unreadablePhotoCount(ofReport report: String) -> Int {
        let unread = state.unread.values.filter {
            $0.report == report && $0.isReadAgain == true && $0.reason.isOfPicture && state.inbox[$0.name] == nil
        }.map(\.name) + heldPhotos.filter { $0.report == report && $0.hold == .unreadable }.map(\.name)
        guard let context else { return unread.count }
        return CrewPhotos.notIn(context, of: unread).count
    }

    /// The reports here that aren't in the records, and why, by name.
    var heldReports: [CrewHeldReport] {
        holds.filter { state.inbox[$0.key] != nil }
            .map { CrewHeldReport(name: $0.key, hold: $0.value, failures: state.importFailures[$0.key] ?? 0) }
            .sorted { $0.name < $1.name }
    }

    // MARK: Who is on the crew, and where

    /// Everyone on the share now. Keeps the name each has, for the jobs they
    /// do (one who is gone from it keeps the last), and who had joined and left.
    /// Not for a list asked for before the sharing sheet closed (`sheetCloses`).
    func hearShare(_ people: [CrewParticipant]) {
        // An answer that was on its way when everything was erased.
        guard !erased else { return }
        let before = state
        var names = state.names
        for person in people where !person.isOwner {
            let name = person.name.trimmingCharacters(in: .whitespacesAndNewlines)
            if let id = person.userRecordID, !name.isEmpty { names[id] = name }
        }
        state.names = names
        state.hearShare(people) { shareSheet != .away || takingOff.contains($0.id) }
        if shareSheet == .closed { shareSheet = .away }
        if state != before { saveState() }
    }

    private func hearFetchedShare(_ people: [CrewParticipant]) {
        guard !isFetching || sheetClosesAtFetch == sheetCloses else { return }
        hearShare(people)
    }

    /// The owner takes someone off: iCloud may say so before `remove` answers.
    func takingOff(_ participantID: String, _ remove: () async throws -> [CrewMember]) async rethrows -> [CrewMember] {
        takingOff.insert(participantID)
        defer { takingOff.remove(participantID) }
        let list = try await remove()
        if state.joined?.contains(where: { $0.id == participantID }) == true {
            state.joined?.removeAll { $0.id == participantID }
            saveState()
        }
        return list
    }

    /// Whether what a screen says of the crew may be said: with crew sharing
    /// unavailable, or no zone known here, there is no crew.
    private var hasCrew: Bool {
        _ = workRevision   // `state` itself isn't observed
        return isAvailable && knowsZone
    }

    /// The runs of those on the crew, for the business's screens. Read only.
    /// Not for the question before a start (`runsToAskAbout`).
    var helperRuns: [CrewHelperRun] {
        hasCrew ? state.helperRuns.filter { state.isOnCrew($0.person) } : []
    }

    /// The runs to ask about before the owner starts `route`: everyone's but the
    /// owner's own, on the crew or not. Who this phone has on the crew can be out
    /// of date, and a run left out would start two people on the same stops.
    func runsToAskAbout(on route: UUID) -> [CrewHelperRun] {
        hasCrew ? CrewProgress.running(route, state.helperRuns, at: now) : []
    }

    /// Whether anyone is known to have joined.
    var hasHelpers: Bool { hasCrew && state.joined?.isEmpty == false }

    /// Who left by themselves, and the owner hasn't dismissed yet.
    var helpersWhoLeft: [CrewPerson] { hasCrew ? state.left : [] }

    func dismissLeft(_ person: CrewPerson) {
        state.left.removeAll { $0.id == person.id }
        saveState()
    }

    /// The last run of `person` whose runs have left iCloud.
    func keptLastRun(of person: String) -> CrewLastRun? { hasCrew ? state.lastRuns[person] : nil }

    /// The business's iCloud had no room when the crew's zone last asked. Not
    /// once an upload of the app's own records, begun since, has worked: they
    /// share the same space.
    var isICloudFull: Bool {
        _ = status
        guard hasCrew, sendProblem == .iCloudFull, let fullAt else { return false }
        return dependencies.uploadBegan().map { $0 <= fullAt } ?? true
    }

    /// The owner records whose iCloud copy is kept to re-save from.
    var serverCopyNames: Set<String> { Set(state.serverFields.keys) }

    /// The crew's records kept so far, by name.
    var received: [CrewRecord] { state.inbox.values.map(\.record).sorted { $0.name < $1.name } }

    /// What iCloud says of a kept record: who made it, who changed it last,
    /// and when.
    func origin(of name: String) -> CrewRecordOrigin? { state.inbox[name]?.origin }

    /// Who did a kept record, as a job of it would say (`CrewImportRules`).
    func performerName(ofReport report: CrewStopReport) -> String {
        CrewImportRules.performer(of: report, origin: origin(of: report.recordName) ?? CrewRecordOrigin(), names: state.names).name
    }

    /// Who a kept photo is from, if iCloud says and they were on the share.
    func name(ofMaker name: String) -> String? { origin(of: name)?.createdBy.flatMap { nameOnShare($0) } }

    /// The name last seen on the share for someone's iCloud ID.
    func nameOnShare(_ id: String) -> String? { state.names[id] }

    var now: Date { dependencies.now() }

    /// Whose stop a report was, by its receipt, when the report isn't here.
    func clientID(ofReceipt report: String) -> String? { state.receipts[report]?.clientID }

    /// The crew's records in iCloud that this PlowR couldn't read, by name.
    var unread: [CrewUnreadRecord] { state.unread.values.sorted { $0.name < $1.name } }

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
    /// Delete Everything, first: takes this person off a crew they help on
    /// (`CrewErasers`). Throws when iCloud didn't confirm.
    func leaveHelpersCrew() async throws
}

extension CrewErasing {
    /// The owner's side helps on no crew.
    func leaveHelpersCrew() async throws {}
}

extension CrewSync: CrewErasing {
    /// Only where a zone can have been made: crew sharing is available, or
    /// a business has crew state here. Never under tests or in the offline demo, and
    /// so never in a release build, where neither can be true.
    ///
    /// A delete iCloud didn't confirm stays owed (`zoneDeleteOwedKey`, which
    /// erasing the local state leaves): the retry deletes again even with
    /// the switch off and nothing else kept.
    func deleteZone() async throws {
        let defaults = dependencies.defaults
        let owed = defaults.bool(forKey: Self.zoneDeleteOwedKey)
        guard !dependencies.skipsCloudKit(), isAvailable || dependencies.files.hasAny || owed else { return }
        pending?.cancel()
        erased = true
        // The engine stops first, or a save it still holds could make the
        // zone again after the delete.
        let engine = self.engine ?? dependencies.makeEngine()
        stopEngine(.off)
        defaults.set(true, forKey: Self.zoneDeleteOwedKey)
        try await engine.deleteZone()
        defaults.removeObject(forKey: Self.zoneDeleteOwedKey)
    }

    func eraseLocalState() throws {
        erased = true
        turnOff()
        state = CrewSyncState()
        shareSheet = .away
        stateIsUnreadable = false
        holds = [:]
        photoHolds = [:]
        zoneFetchFailed = false
        sendProblem = nil
        look = .notYet
        workRevision &+= 1
        try dependencies.files.eraseAll()
    }
}
