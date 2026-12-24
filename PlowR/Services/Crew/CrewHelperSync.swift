import CloudKit
import Foundation
import OSLog
import SwiftData
import UIKit

/// Crew sharing's sync on a helper's side: joins a crew from an invite,
/// keeps this phone's copy of the owner's shared routes in step with
/// iCloud, sends the work recorded on this phone (`CrewOutbox`), and ends
/// it. It never deletes in iCloud and writes nothing of the owner's: their
/// side, which publishes and deletes, is `CrewSync`, a type of its own.
///
/// **Off in a release build** (`CrewFeature`). Available, it makes no engine
/// and asks iCloud nothing until someone taps Join or this phone is already
/// on a crew; never under tests or in the offline demo
/// (`PlowRApp.skipsCloudKit`).
///
/// **Check before wiping.** iCloud reports old zone deletions to an engine
/// that starts fresh, so hearing "deleted" ends nothing: it asks iCloud
/// directly. Not there ends the membership; there reads everything again,
/// once; no answer changes nothing and asks again next time.
///
/// **"Not read yet" is not "no routes."** `CrewMembership.firstFetchDone` is
/// set only when iCloud said the zone's own fetch ended without error.
///
/// **"Sent" is iCloud's word.** Work is marked sent only from a record
/// iCloud handed back for a save, and stays on the phone until then. Nothing
/// relies on what the engine remembers: all that waits is queued again each
/// time the engine starts.
///
/// Work runs one piece at a time (`serially`). Events and erasing don't
/// wait their turn, so every piece checks after each wait that the
/// membership it began with is still the one here (`era`).
@MainActor
@Observable
final class CrewHelperSync: CrewHelperEngineHandler {
    static let shared = CrewHelperSync(dependencies: appDependencies)

    /// The app's, or in a Debug sample launch (`-PlowRDemoHelper`) a
    /// stand-in engine and a folder of its own (`CrewHelperDemo`).
    private static var appDependencies: Dependencies {
        #if DEBUG
        if let demo = CrewHelperDemo.current { return demo.dependencies }
        #endif
        return Dependencies()
    }

    /// What it needs from the app; tests pass their own.
    struct Dependencies {
        var defaults: UserDefaults = .standard
        var files: CrewHelperFiles = .app
        var skipsCloudKit: () -> Bool = { PlowRApp.skipsCloudKit }
        var appVersion: String = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? ""
        var makeEngine: @MainActor () -> any CrewHelperEngine = { CloudCrewHelperEngine() }
        var openStore: @MainActor (CrewHelperFiles) throws -> ModelContainer = { try CrewHelperStore.container(in: $0) }
        /// Runs before each change to the copy: tests make one fail, as a full disk does.
        var willWrite: () throws -> Void = {}
        var now: () -> Date = { Date() }
        /// The longest any question to iCloud is waited on: a bad connection
        /// can leave one unanswered, and Join and Leave wait behind reads.
        var timeout: Duration = .seconds(60)
        /// The longest a stopped engine is waited on before the next starts.
        var stopTimeout: Duration = .seconds(10)
        /// Whether a leave owed is retried with crew sharing switched off:
        /// in a Debug build, whose switch Delete Everything resets; never in
        /// a release build, which can't have joined a crew.
        var leavesWithSwitchOff: Bool = CrewHelperSync.isDebugBuild
        /// Where iCloud says the Apple Account changed (`CKAccountChanged`).
        var notices: NotificationCenter = .default
        /// See `CrewFeature.ignoresMinimumVersion`.
        var ignoresMinimumVersion: Bool = CrewFeature.ignoresMinimumVersion()
        /// Waits: tests let the time of an Undo pass without waiting for it.
        var sleep: @MainActor (Duration) async throws -> Void = { try await Task.sleep(for: $0) }
        /// With PlowR in the background, asks iOS for the moment a send
        /// takes; returns how to say it is over, or nil in the foreground.
        var extraTime: @MainActor () -> (() -> Void)? = { CrewExtraTime.begin() }
        /// Crew mode's route store, once: `ActiveRouteStore` on the helper's
        /// store, with its own saved run, live only as `RouteStores` says.
        var makeRouteStore: @MainActor (CrewRecorder, UserDefaults) -> ActiveRouteStore = {
            ActiveRouteStore(defaults: $1, sites: SystemSiteWatching(), recorder: $0, keys: .crew,
                             stores: { .shared }, savesAtStart: true)
        }
    }

    nonisolated static var isDebugBuild: Bool {
        #if DEBUG
        true
        #else
        false
        #endif
    }

    /// Where this phone stands, for crew mode's screens.
    enum Status: Equatable {
        case notAMember
        /// Joined, and the first read is under way.
        case reading
        /// Joined, and the first read hasn't worked: there is nothing to show.
        case unread(Problem)
        case upToDate(asOf: Date)
        /// A later read failed: the copy is from `asOf`.
        case stale(asOf: Date, Problem)
        /// The routes need a newer PlowR.
        case needsUpdate
        case needsICloud
        /// The crew is over, and its copy couldn't be removed yet: closed, and
        /// tried again. `isFull`: the phone is out of space.
        case endingPending(Ending, isFull: Bool)
        case ended(Ending)
    }

    enum Problem: Error, Equatable {
        case couldNotReach
        /// The fetch ended, and iCloud didn't say the zone was read.
        case notReadYet
        /// The zone now holds another business (`CrewMaterializer`).
        case otherBusiness
        /// This phone couldn't open or change its copy.
        case couldNotStore
        case iCloud(code: Int)
    }

    typealias EndReason = CrewEnding.Reason

    /// A membership that ended, until the person has seen it said: kept in
    /// `ended.json`, so it is said once even after a relaunch.
    typealias Ending = CrewEnding

    /// What the helper's own Leave Crew & Delete left to say, once its
    /// screen has gone with the crew.
    enum Notice: Equatable {
        /// The copy is gone; iCloud couldn't be asked, so the leave is owed.
        case leaveOwed(companyName: String)
        /// Part of the copy couldn't be removed.
        case couldNotRemove(companyName: String)
        /// Back on a crew whose jobs were still here.
        case sendingFromBefore(companyName: String, jobs: Int, photos: Int = 0, changes: Int = 0)
    }

    /// What the helper's Leave Crew & Delete came to.
    enum DeleteOutcome: Equatable {
        case done
        /// Wiped here; the leave is owed (`leave-owed.json`).
        case leaveOwed
        case couldNotRemove
        case notAMember
    }

    /// What tapping Join came to.
    enum JoinOutcome: Equatable {
        case joined
        /// On this crew already, on this phone.
        case alreadyOn
        case ownLink
        case refused(CrewInvite.Refusal)
        case onAnotherCrew(companyName: String)
        /// This phone was on another crew, which has ended without its
        /// hearing: that is said first, and the invite still waits for Join.
        case otherCrewEnded(Ending)
        case needsICloud
        case couldNotReach
        /// iCloud refused the invite.
        case notAccepted
        case couldNotStore
        /// Crew sharing is off, or this phone's crew was erased meanwhile.
        case unavailable
    }

    enum LeaveOutcome: Equatable {
        case left
        /// Already off the crew.
        case hadEnded
        /// Off the crew, but this phone's copy couldn't be removed. It is
        /// tried again at the next read.
        case couldNotRemove
        /// iCloud couldn't be asked: still on the crew, nothing wiped.
        case notLeft
        case notAMember
        /// Refused: a route is in progress. Nothing was asked.
        case routeRunning
        /// Sending was tried, and work still waits: still on the crew until
        /// the person says to leave it.
        case jobsWaiting(CrewLeftBehind)
    }

    /// What Send Now came to.
    enum SendOutcome: Equatable {
        case allSent
        /// Something still waits, whatever iCloud did: it goes later.
        case stillWaiting
        case notAMember
    }

    // MARK: State

    private(set) var membership: CrewMembership?
    /// The last read of `membership.json` found a file that can't be read
    /// yet (a locked phone after a restart): whether this phone is on a
    /// crew isn't known, so nothing may be decided from it.
    private(set) var membershipNotReadYet = false
    /// The invite last tapped, waiting for Join. In memory only.
    private(set) var invite: CrewInvite?
    private(set) var ending: Ending?
    /// Said once by the app's root, then dropped (`dismissNotice`).
    private(set) var notice: Notice?
    /// The crew that a `leaveOwed` notice is about.
    @ObservationIgnored private var noticeZone: CrewZoneIdentity?
    /// Not-sent work whose question was put off (Later): until PlowR is next
    /// launched, or its row is tapped.
    private var unsentPutOff: Set<String> = []
    /// Joined a crew whose jobs from before were here: said once iCloud says
    /// that this is the person who recorded them.
    @ObservationIgnored private var hasWorkFromBefore = false
    /// A store with no crew stays until what would go with it is on file.
    @ObservationIgnored private var orphanStays = false
    /// What a crew's unsent jobs are told by, until it is on file: nothing
    /// that has it goes before then.
    @ObservationIgnored private var owedNames: CrewWorkNames?
    /// The copy couldn't be opened to read the services for `owedNames`:
    /// which isn't that it has none. It is tried again, and they aren't kept
    /// before it worked.
    @ObservationIgnored private var areServicesUnread = false
    /// Why `owedNames` couldn't be kept.
    @ObservationIgnored private var namesFailure: (any Error)?
    /// The ending that waits, does so for lack of room.
    private var isEndingShortOfRoom = false
    /// The copy here is an earlier Apple Account's, and couldn't go yet: it
    /// is never opened for another, and goes before a new one is made.
    @ObservationIgnored private var isCopyOld = false
    /// A direct question to iCloud about the zone is waiting for its answer.
    private(set) var isChecking = false
    /// Goes up whenever the copy may have changed.
    private(set) var copyRevision = 0

    private var problem: Problem?
    private var noAccount = false
    /// Reads asked for and not finished. Each one ends, whatever happens.
    private var openReads = 0
    /// What accepting the waiting invite needs (`CrewHeldInvite`).
    @ObservationIgnored private(set) var held: CrewHeldInvite?

    @ObservationIgnored private let dependencies: Dependencies
    @ObservationIgnored private var engine: (any CrewHelperEngine)?
    @ObservationIgnored private var engineStarted = false
    /// Goes up each time the engine starts.
    @ObservationIgnored private var engineStarts = 0
    /// The helper's store, open only while this phone is on a crew.
    @ObservationIgnored private(set) var container: ModelContainer?
    /// The work this phone recorded for the crew. It outlives the copy.
    let outbox: CrewOutbox
    /// Crew mode's route store. It has the helper's database only between
    /// `openRoutes` and `closeRoutes`.
    @ObservationIgnored private(set) lazy var routeStore = dependencies.makeRouteStore(
        CrewRecorder(outbox: outbox, appVersion: dependencies.appVersion, writer: { [weak self] in self?.writer }),
        dependencies.defaults)
    /// Goes up whenever the membership is replaced or dropped.
    @ObservationIgnored private var era = 0
    /// The engine must start over from nothing; what it still says is ignored.
    @ObservationIgnored private var restartOwed = false
    /// iCloud said, in this fetch, that the zone was read without error.
    @ObservationIgnored private var zoneRead = false
    /// This fetch went wrong. `problem` stays what it was until a fetch
    /// ends, so an old copy never reads as up to date during one.
    @ObservationIgnored private var fetchFailed = false
    @ObservationIgnored private var passRunning = false
    @ObservationIgnored private var tail: Task<Void, Never>?
    @ObservationIgnored private var waitingRefresh: Task<Void, Never>?
    @ObservationIgnored private var retryingLeave = false
    /// Crews this phone left in iCloud during this launch. An invite read as
    /// already accepted before that leave is accepted again at Join.
    @ObservationIgnored private var leftThisLaunch: Set<CrewZoneIdentity> = []
    @ObservationIgnored private var watchingAccount = false
    /// Waits for the next report's Undo to be over.
    @ObservationIgnored private var holdTimer: Task<Void, Never>?
    @ObservationIgnored private var sendsSoon = false
    @ObservationIgnored private var isSending = false
    /// Told when the send under way is over.
    @ObservationIgnored private var afterSending: [() -> Void] = []
    /// Each record as the engine last took it, to tell work changed while
    /// it was on its way from work iCloud keeps differently.
    @ObservationIgnored private var handedOver: [String: CrewRecord] = [:]
    /// Handed to the engine, with no answer yet: it may be in iCloud already.
    @ObservationIgnored private var onTheirWay: Set<String> = []
    /// How often in a row a record was sent again at once: iCloud said it had
    /// changed there, or its answer was lost.
    @ObservationIgnored private var triesInARow: [String: Int] = [:]
    /// After this many it waits, or an iCloud that says so every time would
    /// be asked for ever.
    private static let triesAtMost = 3
    /// A save said the zone or the record isn't there, and iCloud was asked
    /// about it. Once each time PlowR is opened: the answer won't change
    /// between two tries.
    @ObservationIgnored private var checkedForSave = false
    /// Reports sent again since PlowR was opened, as they were gone from the zone,
    /// by version: each once, or a zone that goes on losing one would be sent it
    /// for ever. One lost again stays in `CrewMembership.reportsGone`.
    @ObservationIgnored private var sentAgain: [String: Int] = [:]
    /// Those whose receipt was deleted since PlowR was opened, by version: the
    /// business had them, so they aren't sent again (`CrewMembership.receiptsGone`).
    @ObservationIgnored private var receiptsHeardGone: [String: Int] = [:]
    private static let log = Logger(subsystem: "Scoops.PlowR", category: "Crew")

    init(dependencies: Dependencies) {
        self.dependencies = dependencies
        outbox = CrewOutbox(files: dependencies.files, now: dependencies.now)
        outbox.changed = { [weak self] in self?.workChanged() }
        outbox.isOnItsWay = { [weak self] in self?.onTheirWay.contains($0) == true }
        outbox.isTheirs = { [weak self] entry in
            guard let self, self.membership?.asksWhoThisIs == false, let writer = CrewWriter(self.membership) else { return false }
            return entry?.isBy(writer) ?? true
        }
    }

    /// Whether anything here may ask iCloud.
    private var mayUseICloud: Bool {
        CrewFeature.isAvailable(defaults: dependencies.defaults) && !dependencies.skipsCloudKit()
    }

    /// Whether a leave may be asked of iCloud: as `mayUseICloud`, and in a
    /// Debug build also with the switch off (a leave owed after Delete
    /// Everything, which resets it). Never under tests or in the offline
    /// demo, and never in a release build.
    private var mayLeave: Bool {
        !dependencies.skipsCloudKit()
            && (CrewFeature.isAvailable(defaults: dependencies.defaults) || dependencies.leavesWithSwitchOff)
    }

    /// The crew this phone is on: not one that is over, whose copy couldn't
    /// be removed yet (`CrewMembership.endingPending`). Nothing of that one is
    /// opened, read, or sent.
    var activeMembership: CrewMembership? { membership?.endingPending == nil ? membership : nil }

    /// First match wins: ended, iCloud, an update, reading or unread, then
    /// the routes with how old they are.
    var status: Status {
        if let ending { return .ended(ending) }
        guard let membership else { return .notAMember }
        if let reason = membership.endingPending {
            return .endingPending(.init(companyName: membership.companyName, reason: reason,
                                        mayBeAnothers: membership.mayEndAsAnothers(reason)),
                                  isFull: isEndingShortOfRoom)
        }
        if noAccount { return .needsICloud }
        if membership.needsUpdate(appVersion: dependencies.appVersion,
                                  ignoringMinimum: dependencies.ignoresMinimumVersion) { return .needsUpdate }
        guard membership.firstFetchDone, let asOf = membership.lastGoodFetchAt else {
            return openReads > 0 ? .reading : .unread(problem ?? .notReadYet)
        }
        if membership.otherBusinessSeen { return .stale(asOf: asOf, .otherBusiness) }
        if let problem { return .stale(asOf: asOf, problem) }
        return .upToDate(asOf: asOf)
    }

    // MARK: Running a route

    /// Crew mode's route store while its database is open, else nil
    /// (`RouteStores`).
    var openRouteStore: ActiveRouteStore? {
        container != nil && routeStore.isOpen ? routeStore : nil
    }

    /// A run saved here waits for iCloud to say who is signed in: only the
    /// person who started it gets it back (`openRoutes`).
    var isRunWaitingForWho: Bool {
        guard container != nil, !routeStore.isOpen, membership?.firstFetchDone == true else { return false }
        return routeStore.savedRunID != nil && writer == nil
    }

    /// Whether a job can be recorded as somebody.
    var knowsWho: Bool { writer != nil }

    /// Whether jobs of whoever is known to be here were sent to this crew,
    /// tidied away since or not.
    var hasSentJobs: Bool {
        guard let membership, !needsWho else { return false }
        return membership.hasSentJobs || outbox.entries().contains {
            $0.zone == membership.zone && $0.memberID == membership.memberID && $0.report != nil && $0.systemFields != nil
        }
    }

    /// A run saved here may still come back: until it does, or is ended, the
    /// Live Activity and the widget are its (`RouteStores`).
    var hasRunToBringBack: Bool {
        (membership != nil || membershipNotReadYet) && routeStore.savedRunID != nil
    }

    /// The Routes screen is up: a run that waited, saved, while the phone was
    /// in business mode comes back.
    func routesShown() { openRouteStore?.validate() }

    /// Before Start Route: the newest routes and runs, and who this is, but
    /// no longer than a person would wait at the curb.
    func refreshBeforeStart(within limit: Duration = .seconds(4)) async {
        guard mayUseICloud else { return }
        await answer(within: limit, else: ()) { await self.refresh() }
    }

    /// The sheet before the first route was read, and Continue tapped.
    func noteFirstRouteSeen() { change { $0.firstRouteSeen = true } }

    /// Who this phone records as; nil until iCloud has said who they are.
    /// Sending never uses it: only a membership's own ID may be sent as.
    private var writer: CrewWriter? {
        if let known = CrewWriter(activeMembership) { return known }
        #if DEBUG
        if let membership = activeMembership, dependencies.defaults.bool(forKey: Self.debugWriterKey) {
            return CrewWriter(zone: membership.zone, memberID: Self.debugMemberID, memberName: "")
        }
        #endif
        return nil
    }

    #if DEBUG
    /// Lets the Debug rows record before iCloud has said who this is, under
    /// an ID that is nobody's: such work never matches a real member's, so it
    /// can't be sent (`CrewOutbox.toSend`).
    static let debugWriterKey = "crewDebugWriter"
    static let debugMemberID = "debug-helper"

    func recordWithoutMemberID() {
        guard CrewWriter(membership) == nil else { return }
        dependencies.defaults.set(true, forKey: Self.debugWriterKey)
    }
    #endif

    /// Gives the route store the helper's database, once the copy was read:
    /// in one not read yet, a saved run's route would look deleted. A saved
    /// run comes back only for the person who started it: until iCloud has
    /// said who this is it stays saved, with the store closed, and another
    /// person's is ended.
    private func openRoutes() {
        guard let container, activeMembership?.firstFetchDone == true else { return }
        if let runID = routeStore.savedRunID {
            guard let writer else { return }
            let work = outbox.entries().filter { ($0.run?.runID ?? $0.report?.runID) == runID.uuidString }
            if work.contains(where: { !$0.isBy(writer) }) {
                // Off the Lock Screen first, while its store is the live one.
                routeStore.putAway()
                routeStore.eraseAll()
            }
        }
        guard !routeStore.isOpen else { return }
        // Undo doesn't outlive the app, or the database it was open on.
        outbox.releaseHeld()
        routeStore.configure(context: container.mainContext)
    }

    /// Before the helper's database closes, on every path that closes it.
    /// `endingRun`: the crew is over, and a run with it. Otherwise a run
    /// stays saved for when the routes are back.
    private func closeRoutes(endingRun: Bool) {
        if endingRun { routeStore.eraseAll() }
        routeStore.putAway()
        outbox.releaseHeld()
    }

    // MARK: Starting

    /// At launch: with a membership, the engine is up at once, so a push
    /// that woke the app finds it, and a read is asked for.
    func start() {
        watchAccount()
        retryOwedLeave()
        guard mayUseICloud else { return }
        loadEnding()
        outbox.loadLost()
        load()
        finishEnding()
        settleRuns()
        guard let membership = activeMembership else { return }
        if !membership.accountChanged { startEngine() }
        keepSpare()
        requestRefresh()
    }

    func appBecameActive() {
        retryOwedLeave()
        guard mayUseICloud else { return }
        loadEnding()
        outbox.loadLost()
        if orphanStays { removeOrphanStore() }
        load()
        finishEnding()
        if dependencies.files.isMembershipSetAside { save() }
        if isCopyOld { removeOldCopy() }
        settleRuns()
        if activeMembership != nil {
            keepSpare()
            checkedForSave = false
            outbox.tidy()
            openRouteStore?.sceneBecameActive()
            queueWork()
            requestRefresh()
        }
    }

    /// Room for a mark on the membership, made again if one has used it. Not
    /// while something waits for room itself.
    private func keepSpare() {
        guard !isCopyOld, owedNames == nil else { return }
        do { try dependencies.files.keepSpare() } catch { Self.log.notice("No room to spare for a crew membership") }
    }

    /// Runs whose last write failed: written now, or, if PlowR was ended
    /// since, ended as they were last known.
    private func settleRuns() {
        guard !membershipNotReadYet else { return }
        outbox.keepOwedRuns()
        outbox.endRunsLeftOpen { self.routeStore.savedRunID }
        outbox.keepOwedLost()
        // Left when what they were couldn't be written down, and PlowR was ended.
        if routeStore.savedRunID == nil { outbox.forgetLeftDrafts() }
        _ = keepOwedNames()
        outbox.dropNames()
    }

    #if DEBUG
    /// Before the Developer switch goes off: a run leaves the Lock Screen, the
    /// widget and the watched areas while its store is still the live one
    /// (`RouteStores` has no crew store once the switch is off).
    func switchWillTurnOff() {
        keepOpenWork()
        closeRoutes(endingRun: false)
    }

    /// The Developer switch changed.
    func switchChanged() {
        if mayUseICloud {
            start()
        } else {
            // Whatever is under way finds its crew gone and does nothing
            // more. The files stay: turned on again, they are read again.
            stopEngine()
            keepOpenWork()
            closeRoutes(endingRun: false)
            container = nil
            forget()
            dropInvite()
        }
    }
    #endif

    /// Reads the membership, unless one is here. A file that can't be read
    /// yet (a locked phone) decides nothing: it is tried again.
    private func load() {
        guard membership == nil, ending == nil else { return }
        let read = dependencies.files.readMembership()
        membershipNotReadYet = read == .cannotReadYet
        guard var found = read.membership else { return }
        // The previous account's copy, if it couldn't be removed when that
        // account went (nothing has been read since).
        isCopyOld = found.accountChanged && found.engineState == nil && dependencies.files.hasStore
        let refetch = found.launchNeedsFullFetch(appVersion: dependencies.appVersion)
        begin(found)
        // On a full phone this couldn't be written down as the account changed.
        if found.accountChanged, found.memberID.isEmpty { outbox.lostMayBeAnothers() }
        if refetch || dependencies.files.isMembershipSetAside { save() }
        if isCopyOld { removeOldCopy() }
    }

    /// An ending heard before and not yet seen (`ended.json`): said again. Not
    /// one that isn't finished: that is said once it is (`end`).
    private func loadEnding() {
        guard ending == nil, let saved = dependencies.files.readEnding(),
              (membership ?? dependencies.files.readMembership().membership)?.endingPending == nil else { return }
        ending = saved
    }

    private func begin(_ membership: CrewMembership) {
        era += 1
        self.membership = membership
        problem = nil
        restartOwed = false
    }

    // MARK: The invite

    /// An invite was tapped. Nothing is stored or asked: it waits for Join.
    /// Returns whether it was kept.
    @discardableResult
    func received(_ invite: CrewInvite, held: CrewHeldInvite? = nil) -> Bool {
        guard mayUseICloud else { return false }
        self.invite = invite
        self.held = held
        return true
    }

    /// Not Now, or the invite is dealt with. The link can be tapped again.
    func dropInvite() {
        invite = nil
        held = nil
    }

    /// The zone of the crew this phone is on, read from its file if it
    /// hasn't been: what the join window decides its first step from.
    func joinedZone() -> CrewZoneIdentity? {
        guard mayUseICloud else { return nil }
        load()
        return membership?.zone
    }

    #if DEBUG
    /// Join the invite waiting, after the person tapped it (the Debug rows).
    func join() async -> JoinOutcome {
        guard let invite else { return .unavailable }
        return await join(invite)
    }
    #endif

    /// Join `shown`, the invite the person saw and tapped Join on: the only
    /// thing that accepts. If another link was tapped since, the invite
    /// waiting is that one, and nothing is joined: an invite is accepted
    /// only from the screen that showed it.
    func join(_ shown: CrewInvite) async -> JoinOutcome {
        guard mayUseICloud, invite == shown else { return .unavailable }
        let outcome = await serially { () -> JoinOutcome in
            // Checked again in turn: a link tapped while waiting replaces it.
            guard self.invite == shown else { return .unavailable }
            // Read before anything is awaited: a link tapped meanwhile
            // replaces what is held, not what this Join accepts with.
            let held = self.held
            return await self.attemptJoin(shown, held: held)
        }
        return finish(shown, outcome)
    }

    /// Before the join screen asks about `shown`: whatever stands in its way
    /// (this phone's own crew, already on it, on another crew), or nil when
    /// nothing does and the screen can ask. Never accepts and never stores;
    /// iCloud is asked only about a crew this phone is already on.
    func lookBeforeJoin(_ shown: CrewInvite) async -> JoinOutcome? {
        guard mayUseICloud, invite == shown else { return .unavailable }
        let outcome = await serially { () -> JoinOutcome? in
            guard self.invite == shown else { return .unavailable }
            return await self.obstacle(shown)
        }
        guard let outcome else { return nil }
        return finish(shown, outcome)
    }

    /// Whether a read is asked for or under way: the Routes screen's spinner
    /// shows only then.
    var isReading: Bool { openReads > 0 }

    /// The invite is dropped, except where Join can work the second time.
    private func finish(_ invite: CrewInvite, _ outcome: JoinOutcome) -> JoinOutcome {
        switch outcome {
        case .couldNotReach, .couldNotStore, .otherCrewEnded: break
        default: if self.invite == invite { dropInvite() }
        }
        return outcome
    }

    private func attemptJoin(_ invite: CrewInvite, held: CrewHeldInvite?) async -> JoinOutcome {
        if let obstacle = await obstacle(invite) { return obstacle }
        let started = era
        let account = await askAccount()
        guard era == started else { return .unavailable }
        guard account == .available else {
            dropIdleEngine()
            return account == .none ? .needsICloud : .couldNotReach
        }
        var status = invite.status
        // Left since the link was read (a leave owed went through): its
        // "accepted" is out of date, and Join must accept again.
        if status == .accepted, leftThisLaunch.contains(invite.zone), membership?.zone != invite.zone { status = .pending }
        switch status {
        case .accepted: break
        case .pending:
            let engine = currentEngine()
            let accepted = await answer(within: dependencies.timeout, else: .couldNotReach) {
                await engine.accept(invite, held: held)
            }
            guard era == started else { return .unavailable }
            if accepted != .accepted {
                dropIdleEngine()
                switch accepted {
                case .noAccount: return .needsICloud
                case .couldNotReach: return .couldNotReach
                case .refused, .accepted: return .notAccepted
                }
            }
        case .removed, .unknown:
            dropIdleEngine()
            return .notAccepted
        }
        return store(invite)
    }

    /// What stands in the way of joining from `invite`, or nil. Accepts
    /// nothing: a crew this phone is on already is all it asks iCloud about.
    private func obstacle(_ invite: CrewInvite) async -> JoinOutcome? {
        guard mayUseICloud else { return .unavailable }
        if let refusal = invite.refusal { return .refused(refusal) }
        if invite.isOwner { return .ownLink }
        switch dependencies.files.readMembership() {
        case .cannotReadYet: return .couldNotStore
        case .none, .member, .unreadable: load()
        }
        // That crew is over, whatever its copy does: first it goes.
        if let over = membership, over.endingPending != nil {
            guard finishEnding(), let ending else { return .couldNotStore }
            if over.zone != invite.zone { return .otherCrewEnded(ending) }
        }
        if membership?.zone == invite.zone, invite.status == .accepted {
            requestRefresh()
            return .alreadyOn
        }
        // On another crew: unless that one has ended and this phone hadn't heard.
        guard let membership, membership.zone != invite.zone else { return nil }
        let started = era
        let account = await askAccount()
        guard era == started else { return .unavailable }
        guard account == .available else { return account == .none ? .needsICloud : .couldNotReach }
        let look = await check(membership.zone)
        guard era == started else { return .unavailable }
        guard look == .notThere else { return .onAnotherCrew(companyName: membership.companyName) }
        guard end(endReason(membership)), let ending else { return .couldNotStore }
        return .otherCrewEnded(ending)
    }

    /// Accepted: writes the membership and starts reading. The same zone
    /// again (re-invited) keeps its copy until the new read replaces it, but
    /// nothing else: the owner may have started a different business in it.
    private func store(_ invite: CrewInvite) -> JoinOutcome {
        var joined = CrewMembership(zone: invite.zone, joinedAt: dependencies.now())
        joined.companyName = invite.companyName ?? ""
        joined.firstFetchDone = membership?.firstFetchDone ?? false
        joined.lastGoodFetchAt = membership?.lastGoodFetchAt
        // Or the owner's Pro would read as ended until the business is read.
        joined.crewActive = membership?.crewActive ?? false
        // The same person on the same crew: a run going keeps its writer.
        // Another person, if the account was switched: iCloud is asked again
        // (`asksWhoThisIs`), and nothing is sent before it answers.
        joined.memberID = membership?.memberID ?? ""
        joined.memberName = membership?.memberName ?? ""
        joined.hasSentJobs = membership?.hasSentJobs ?? false
        joined.firstRouteSeen = membership?.firstRouteSeen ?? false
        // The new read brings no deletion heard before.
        joined.reportsGone = membership?.reportsGone ?? []
        joined.receiptsGone = membership?.receiptsGone ?? [:]
        joined.startFullFetch()
        let hadLeft = membership?.zone != invite.zone
        if isCopyOld { removeOldCopy() }
        guard !isCopyOld else {
            dropIdleEngine()
            return .couldNotStore
        }
        // An ending nobody has read is over with this, but not what it says
        // was lost. Whoever joins now may be somebody else.
        if var unread = ending ?? dependencies.files.readEnding(), !unread.lost.isEmpty {
            guard outbox.take(unread.lost.mayBeAnothers) else {
                dropIdleEngine()
                return .couldNotStore
            }
            unread.lost = []
            if ending != nil { ending = unread }
            try? dependencies.files.save(unread)
        }
        do {
            try dependencies.files.save(joined)
        } catch {
            dropIdleEngine()
            return .couldNotStore
        }
        // Back on this crew: a leave still owed for it would take them off
        // again, and an old ending is over.
        try? dependencies.files.removeEveryLeaveOwed(for: invite.zone)
        dropLeaveNotice(for: invite.zone)
        leftThisLaunch.remove(invite.zone)
        try? dependencies.files.removeEnding()
        stopEngine()
        ending = nil
        hasWorkFromBefore = hadLeft && hasUnsent(for: invite.zone)
        noAccount = false
        begin(joined)
        keepSpare()
        requestRefresh()
        return .joined
    }

    // MARK: Reading

    /// Reads now, and returns when that is done: pull to refresh.
    func refresh() async {
        guard mayUseICloud else { return }
        load()
        guard membership != nil else { return }
        checkedForSave = false
        await requestRefresh().value
    }

    /// Asks for a read. One already waiting to begin serves for both.
    @discardableResult
    private func requestRefresh() -> Task<Void, Never> {
        if let waitingRefresh { return waitingRefresh }
        openReads += 1
        let task = Task {
            await self.serially {
                self.waitingRefresh = nil
                self.passRunning = true
                await self.pass()
                self.passRunning = false
                self.openReads -= 1
            }
        }
        waitingRefresh = task
        return task
    }

    /// One turn: a read, who this person is if iCloud hasn't said, and
    /// what waits to be sent, which nothing here waits for.
    private func pass() async {
        if finishEnding() || membership?.endingPending != nil { return }
        await read()
        await getReadyToSend()
        queueWork()
        sendInTheBackground()
    }

    /// The engine running if work waits for it, and who this is known. Only
    /// within a turn (`serially`): it may start an engine.
    private func getReadyToSend() async {
        await startForWork()
        await learnWhoThisIs()
        // Whose the work is was only just said.
        if !engineStarted, hasWork {
            await startForWork()
            await learnWhoThisIs()
        }
    }

    /// Work waits, and the engine is stopped (its read took too long): it is
    /// started again from its saved state, or the work would wait for the
    /// next read that goes well. Once the last engine has ended: never two
    /// on one database.
    private func startForWork() async {
        guard mayUseICloud, !engineStarted, !noAccount, membership?.accountChanged == false, hasWork else { return }
        let started = era
        await lastEngineEnded()
        guard era == started else { return }
        startEngine()
    }

    private func lastEngineEnded() async {
        guard let engine else { return }
        await answer(within: dependencies.stopTimeout, else: ()) { await engine.finishStopping() }
    }

    /// Whether iCloud must say who this is before anything is sent.
    private var needsWho: Bool { membership.map { $0.memberID.isEmpty || $0.asksWhoThisIs } ?? false }

    /// Asked after every accept and every start from nothing, and again until
    /// iCloud has said. Another person than before: the Apple Account was
    /// switched with no engine running to hear of it. After a read that
    /// couldn't reach iCloud, asked only when work waits for the answer.
    private func learnWhoThisIs() async {
        guard mayUseICloud, let membership = activeMembership, needsWho || membership.asksName, !noAccount,
              problem != .couldNotReach || (needsWho && isAnythingUnsent(for: membership.zone)) else { return }
        let started = era
        let engine = currentEngine()
        let identity = await answer(within: dependencies.timeout, else: nil) { await engine.whoAmI(membership.zone) }
        guard era == started, let identity, !identity.memberID.isEmpty else { return }
        guard membership.memberID.isEmpty || membership.memberID == identity.memberID else {
            return accountWentAway(signedOut: false)
        }
        change {
            $0.memberID = identity.memberID
            if let name = identity.memberName, !name.isEmpty { $0.memberName = name }
            $0.asksName = identity.memberName == nil && $0.memberName.isEmpty
            $0.asksWhoThisIs = false
        }
        #if DEBUG
        dependencies.defaults.removeObject(forKey: Self.debugWriterKey)
        #endif
        openRoutes()
        sayWorkFromBefore()
    }

    /// Back on a crew, as who recorded the jobs left here: they go now.
    private func sayWorkFromBefore() {
        guard hasWorkFromBefore, let membership else { return }
        hasWorkFromBefore = false
        let work = waiting
        guard work != CrewLeftBehind() else { return }
        notice = .sendingFromBefore(companyName: membership.companyName, jobs: work.jobs, photos: work.photoCount,
                                    changes: work.changes)
    }

    /// One read: the account, a check if one is owed, a fetch, and at most
    /// one start from nothing when the first try calls for it.
    private func read() async {
        guard mayUseICloud, membership != nil else { return }
        let started = era
        let account = await askAccount()
        guard era == started else { return }
        noAccount = account == .none
        if account == .couldNotSay { problem = .couldNotReach }
        guard account == .available else { return }

        var restarts = 0
        var asked = false
        while era == started, let membership {
            let owed = membership.zoneCheck == .owed || (membership.accountChanged && membership.zoneCheck == nil)
            if owed || (membership.zoneCheck == .answeredThere && !asked) {
                asked = true
                guard await settleCheck(owed: owed), era == started else { return }
            }
            if restartOwed {
                // A second time in one read would be a loop.
                guard restarts == 0 else { return }
                restarts += 1
                startOver()
            }
            if !engineStarted {
                // Whatever stopped the last engine (a start from nothing, a
                // new invitation, the account changing), it has ended before
                // the next begins: never two on one database.
                await lastEngineEnded()
                guard era == started else { return }
            }
            guard startEngine() else { return }
            let resumed = self.membership?.engineState != nil
            await fetch()
            guard era == started, let now = self.membership else { return }
            if !zoneRead, !fetchFailed, !restartOwed, now.zoneCheck != .owed {
                // iCloud had nothing new to say. For a copy that was read
                // before, that is a good answer.
                if now.fullFetch == nil, now.firstFetchDone {
                    markRead()
                } else if resumed {
                    // A read from nothing that a relaunch cut short, after
                    // its last record: iCloud won't say it ended, so begin again.
                    restartOwed = true
                } else {
                    problem = .notReadYet
                }
            }
            guard restartOwed || self.membership?.zoneCheck == .owed, restarts == 0 else { return }
        }
    }

    private func fetch() async {
        zoneRead = false
        fetchFailed = false
        let started = era
        let engine = currentEngine()
        let result = await answer(within: dependencies.timeout, else: FetchResult.timedOut) {
            do {
                try await engine.fetchNow()
                return .done
            } catch {
                return .failed(error as? CrewFetchProblem ?? .other(code: (error as NSError).code))
            }
        }
        guard era == started else { return }
        switch result {
        case .done: break
        case .failed(let problem): note(problem)
        case .timedOut:
            // The engine is stopped, so what it brings late goes nowhere;
            // the next read, or work to send (`startForWork`), starts it
            // again from its saved state.
            note(.couldNotReach)
            stopEngine()
        }
    }

    private enum FetchResult: Sendable {
        case done
        case failed(CrewFetchProblem)
        case timedOut
    }

    private func note(_ failure: CrewFetchProblem) {
        fetchFailed = true
        switch failure {
        case .zoneNotThere:
            problem = .couldNotReach
            // After a "there", the next read asks again; no second start
            // from nothing for the same answer.
            if membership?.zoneCheck == nil { change { $0.zoneCheck = .owed } }
        case .couldNotReach: problem = .couldNotReach
        case .notSignedIn:
            problem = .couldNotReach
            noAccount = true
        case .other(let code): problem = .iCloud(code: code)
        }
    }

    /// Asks iCloud whether the zone is there, and acts on it. Returns
    /// whether reading may go on.
    private func settleCheck(owed: Bool) async -> Bool {
        guard let membership else { return false }
        let started = era
        let look = await check(membership.zone)
        guard era == started else { return false }
        switch look {
        case .notThere:
            end(endReason(membership))
            return false
        case .couldNotAsk:
            problem = .couldNotReach
            // Kept, so a relaunch asks too: the engine won't say it again.
            if membership.zoneCheck == nil { change { $0.zoneCheck = .owed } }
            return false
        case .there:
            if owed {
                change { $0.zoneCheck = .answeredThere }
                restartOwed = true
            }
            return true
        }
    }

    private func check(_ zone: CrewZoneIdentity) async -> CrewHelperLook {
        isChecking = true
        defer { isChecking = false }
        let engine = currentEngine()
        return await answer(within: dependencies.timeout, else: .couldNotAsk) { await engine.lookForZone(zone) }
    }

    /// Drops the engine's state, so the next fetch brings everything and
    /// then replaces the copy.
    private func startOver() {
        stopEngine()
        restartOwed = false
        change { $0.startFullFetch() }
    }

    private func markRead() {
        guard sendGoneAgain() else { return }
        problem = nil
        noAccount = false
        change {
            // Held back while the zone is another business's: the copy is
            // as old as it was.
            if !$0.otherBusinessSeen {
                $0.firstFetchDone = true
                $0.lastGoodFetchAt = dependencies.now()
            }
            $0.accountChanged = false
            if $0.zoneCheck == .answeredThere { $0.zoneCheck = nil }
            // Read again, so on the crew again (joined from another device).
            $0.hasLeft = false
        }
        openRoutes()
        outbox.tidy(afterRead: true, gone: membership?.reportsGone ?? [])
    }

    // MARK: Events

    func handle(_ event: CrewHelperEvent) {
        guard let membership = activeMembership else { return }
        switch event {
        case .signedOut:
            accountWentAway(signedOut: true)
        case .switchedAccounts:
            accountWentAway(signedOut: false)
        case .signedIn:
            // Said to every engine that starts fresh, too, so it asks for a
            // read only where a read found nobody signed in: anything more
            // and each start from nothing would ask for the next.
            if noAccount, !passRunning { requestRefresh() }
        case .stateUpdate(let state):
            guard !restartOwed else { return }
            change { $0.engineState = state }
        case .zoneDeleted(let zone):
            guard !restartOwed, zone == membership.zone, membership.zoneCheck != .answeredThere else { return }
            change { $0.zoneCheck = .owed }
            readAgainSoon()
        case .fetched(let records, let deletions):
            guard !restartOwed else { return }
            keepCrewWork(records.filter { CrewZoneIdentity($0.recordID.zoneID) == membership.zone },
                         deletions.filter { $0.zone == membership.zone }.map(\.name))
            guard !restartOwed else { return }
            apply(records.filter { CrewZoneIdentity($0.recordID.zoneID) == membership.zone },
                  deletions.filter { $0.zone == membership.zone }.map(\.name))
        case .zoneFetchEnded(let zone, let failure):
            guard !restartOwed, zone == membership.zone else { return }
            if let failure {
                note(failure)
                if self.membership?.zoneCheck == .owed { readAgainSoon() }
            } else {
                finishFetch()
            }
        case .sent(let saved, let failed):
            noteSent(saved.filter { CrewZoneIdentity($0.recordID.zoneID) == membership.zone }, failed)
        }
    }

    /// Asks for a read, unless one is running that will see to it.
    private func readAgainSoon() {
        if !passRunning { requestRefresh() }
    }

    private func apply(_ records: [CKRecord], _ deleted: [String]) {
        // A share record, and any type PlowR doesn't know, is no crew record.
        let crew = records.compactMap { CrewCloudRecord.crewRecord(from: $0)?.record }
        guard !crew.isEmpty || !deleted.isEmpty else { return }
        let written = write { materializer, membership in
            let outcome = try materializer.apply(saved: crew, deleted: deleted, to: &membership)
            // What was held back while the zone was another business's isn't sent again.
            // Said in the same save, so a relaunch reads everything too.
            if outcome.businessReturned {
                membership.startFullFetch()
                restartOwed = true
            }
        }
        if written, restartOwed { readAgainSoon() }
    }

    private func finishFetch() {
        guard write({ try $0.finishFullFetch(&$1) }) else { return }
        zoneRead = true
        markRead()
    }

    /// Changes the copy. If that fails, the engine's state must not move
    /// past what wasn't kept: everything is read again, at the next read and
    /// not at once, or a full disk would keep the phone reading.
    @discardableResult
    private func write(_ body: (CrewMaterializer, inout CrewMembership) throws -> Void) -> Bool {
        guard var changed = membership, let container else { return false }
        let context = container.mainContext
        do {
            try dependencies.willWrite()
            try body(CrewMaterializer(context: context, appVersion: dependencies.appVersion), &changed)
        } catch {
            context.rollback()
            fetchFailed = true
            problem = .couldNotStore
            restartOwed = true
            Self.log.error("A helper's copy couldn't be saved")
            return false
        }
        membership = changed
        save()
        copyRevision += 1
        return true
    }

    // MARK: Sending

    /// Queues everything that waits, by name. Queuing twice is harmless.
    /// `alsoRefused`: what iCloud didn't take last time too, which is tried
    /// when PlowR is opened, the routes are read, or someone asks, and not
    /// at each change here: noting a refusal is one.
    private func queueWork(alsoRefused: Bool = true) {
        guard mayUseICloud, let writer = CrewWriter(membership) else { return }
        if engineStarted {
            let names = outbox.toSend(as: writer).filter { alsoRefused || $0.problem == nil }.map(\.name)
            if !names.isEmpty { engine?.queue(saves: names) }
        }
        waitForHold(as: writer)
    }

    /// A held report waits here for its Undo to be over, then goes as any
    /// other. PlowR ended or asleep by then: the next opening queues it.
    private func waitForHold(as writer: CrewWriter) {
        holdTimer?.cancel()
        holdTimer = nil
        guard let ends = outbox.nextHoldEnds(as: writer) else { return }
        // Just past it: Undo still works in its last instant.
        let wait = Duration.seconds(max(0, ends.timeIntervalSince(dependencies.now())) + 0.1)
        let sleep = dependencies.sleep
        holdTimer = Task { [weak self] in
            try? await sleep(wait)
            guard !Task.isCancelled, let self else { return }
            self.holdTimer = nil
            self.outbox.holdEnded()
        }
    }

    /// Something was recorded, changed, or is no longer held. One turn
    /// later, so a completion's several writes are one.
    private func workChanged() {
        guard !sendsSoon else { return }
        sendsSoon = true
        Task {
            sendsSoon = false
            guard membership != nil else { return }
            queueWork(alsoRefused: false)
            guard hasNewWork else { return }
            // iOS may end PlowR before the engine gets to it.
            let end = dependencies.extraTime()
            let wasNotReady = !engineStarted || needsWho
            if wasNotReady {
                await serially { await self.getReadyToSend() }
                queueWork(alsoRefused: false)
            }
            if end != nil || wasNotReady { sendInTheBackground(then: end) }
        }
    }

    private var hasNewWork: Bool {
        guard let writer = CrewWriter(membership) else { return false }
        return outbox.toSend(as: writer).contains { $0.problem == nil }
    }

    private var hasWork: Bool {
        guard let writer = CrewWriter(membership) else { return false }
        return !outbox.toSend(as: writer).isEmpty
    }

    /// Work here for `zone` that iCloud hasn't confirmed, whoever recorded it.
    private func hasUnsent(for zone: CrewZoneIdentity) -> Bool {
        outbox.entries().contains { $0.zone == zone && $0.isUnsentWork }
    }

    /// The same, a run by itself too: it still goes.
    private func isAnythingUnsent(for zone: CrewZoneIdentity) -> Bool {
        outbox.entries().contains { $0.zone == zone && !$0.isConfirmed && !$0.isGivenUp }
    }

    /// What may be sent from here now: the jobs iCloud doesn't have, and the
    /// photos still to go of those it has.
    var waiting: CrewLeftBehind {
        guard let membership = activeMembership else { return CrewLeftBehind() }
        let all = outbox.entries()
        let work = all.filter { CrewUnsentWork.isWaiting($0, on: membership) }
        return CrewLeftBehind(jobs: CrewUnsentWork.jobs(among: work).count, changes: CrewUnsentWork.changes(among: work).count,
                              photos: CrewUnsentWork.photos(among: work, all: all).map(\.stop))
    }

    var isWorkWaiting: Bool { waiting != CrewLeftBehind() }

    /// The same, as an ending treats it: a job iCloud doesn't have stays; a
    /// photo of one it has goes.
    private var leftBehind: CrewLeftBehind {
        guard let membership = activeMembership else { return CrewLeftBehind(photos: outbox.photosGoing()) }
        let isIncluded = { CrewUnsentWork.isWaiting($0, on: membership) }
        let work = outbox.entries().filter(isIncluded)
        return CrewLeftBehind(jobs: CrewUnsentWork.jobs(among: work).count, changes: CrewUnsentWork.changes(among: work).count,
                              photos: outbox.photosGoing(among: isIncluded))
    }

    // MARK: Jobs that can't be sent from here

    /// By crew, the jobs only the person holding the phone can settle.
    var unsent: [CrewUnsentWork] {
        // Whose they are isn't known while the membership can't be read.
        guard mayUseICloud, !membershipNotReadYet else { return [] }
        let entries = outbox.entries()
        guard !entries.isEmpty else { return [] }
        return CrewUnsentWork.groups(entries, membership: activeMembership, names: knownNames)
    }

    /// What each crew's jobs are told by, with what isn't on file yet.
    private var knownNames: [CrewWorkNames] {
        let names = dependencies.files.readNames()
        let known = owedNames.map(names.adding) ?? names
        // The file may have an ID from before the account changed, with no
        // room to take it out.
        guard let over = membership, over.endingPending != nil, over.memberID.isEmpty else { return known }
        return known.map { crew in
            var crew = crew
            if crew.zone == over.zone { crew.memberID = nil }
            return crew
        }
    }

    /// The one to ask about now: again at each launch, until it is settled.
    var unsentToAsk: CrewUnsentWork? { unsent.first { !unsentPutOff.contains($0.id) } }

    func putOff(_ work: CrewUnsentWork) { unsentPutOff.insert(work.id) }
    /// Its row was tapped.
    func askAgain(_ work: CrewUnsentWork) { unsentPutOff.remove(work.id) }

    func summary(of work: CrewUnsentWork) -> CrewWorkSummary {
        // Of a crew that is over, they were kept as it ended, or are owed.
        if activeMembership != nil { keepNames() }
        let names = knownNames.first { $0.zone == work.zone }
        // The copy is here and wouldn't open: its list isn't known.
        let isUnread = orphanStays || (areServicesUnread && owedNames?.zone == work.zone)
        return CrewWorkSummary(work, among: outbox.entries(), names: names, areServicesUnread: isUnread, files: dependencies.files)
    }

    /// Delete Them, confirmed. What couldn't be removed is still asked about.
    func delete(_ work: CrewUnsentWork) {
        do {
            try outbox.delete(work, on: activeMembership, names: knownNames)
        } catch {
            Self.log.error("Jobs that couldn't be sent couldn't be removed")
            putOff(work)
        }
        // It may have made the room that an ending waits for.
        finishEnding()
    }

    /// What deleting everything here would take with it.
    var workAtRisk: CrewWorkAtRisk {
        guard mayUseICloud, membership != nil || !outbox.entries().isEmpty else { return CrewWorkAtRisk() }
        var risk = CrewWorkAtRisk()
        let membership = activeMembership
        let company = membership?.companyName ?? ""
        if membership != nil {
            let left = leftBehind
            if left.jobs + left.changes > 0 {
                risk.jobs.append(.init(companyName: company, count: left.jobs, changes: left.changes, whose: needsWho ? .unknown : .theirs))
            }
            let photos = outbox.photosGoing(among: { CrewUnsentWork.isWaiting($0, on: membership) }, withChanged: true)
            if !photos.isEmpty { risk.photos.append(.init(companyName: company, stops: photos)) }
        }
        risk.jobs += unsent.filter { $0.jobs + $0.changes.count > 0 }.map {
            .init(companyName: $0.companyName, count: $0.jobs, changes: $0.changes.count, whose: $0.whose)
        }
        // Those that can't go any more too, by crew.
        let names = knownNames
        for entry in goneAndUndecided {
            // One that can't be read just now may be anyone's.
            var whose = CrewUnsentWork.Whose.unknown
            if let entry, !needsWho {
                whose = CrewUnsentWork.whose(entry, on: membership, names: names.first { $0.zone == entry.zone }) ?? .theirs
            }
            risk.addJob(companyName: company.isEmpty ? self.membership?.companyName ?? "" : company, whose: whose)
        }
        var zones: [CrewZoneIdentity] = []
        for entry in outbox.entries() where !zones.contains(entry.zone) { zones.append(entry.zone) }
        for zone in zones {
            let stops = outbox.photosGoing(among: { $0.zone == zone && !CrewUnsentWork.isWaiting($0, on: membership) }, withChanged: true)
            guard !stops.isEmpty else { continue }
            let known = zone == membership?.zone ? company : names.first { $0.zone == zone }?.companyName ?? ""
            risk.photos.append(.init(companyName: known, stops: stops))
        }
        risk.entered = outbox.enteredNow()
        return risk
    }

    /// Sent reports heard to be gone from iCloud, and not yet put back to waiting:
    /// each may be the last copy (`putGoneBack`, which writes, and this is read by
    /// screens).
    private var goneAndUndecided: [CrewOutboxEntry?] {
        guard let membership else { return [] }
        return membership.reportsGone.sorted().filter { outbox.mayBeLastCopy(report: $0, in: membership.zone) }
            .map { (name: $0, entry: outbox.entry(named: $0)) }
            .filter { ($0.entry?.report?.revision ?? 0) > membership.receiptsGone[$0.name] ?? -1 }
            .map(\.entry)
    }

    /// Before every delete, and Leave: one try at sending what waits, for no
    /// longer than any question to iCloud. Undo is over.
    func trySendingFirst() async {
        if mayUseICloud { putGoneBack() }
        guard mayUseICloud, isWorkWaiting else { return }
        outbox.releaseHeld()
        _ = await sendNow()
    }

    /// While the crew's copy is still here: what its jobs are told by later.
    /// False: it couldn't be written, so the copy and the membership, which
    /// have it, must stay. It is kept in `owedNames` for the next try.
    /// `isClosing`: the copy goes next.
    @discardableResult
    private func keepNames(isOtherAccount: Bool = false, isClosing: Bool = false) -> Bool {
        guard let membership else { return true }
        guard hasUnsent(for: membership.zone) else {
            owedNames = nil
            areServicesUnread = false
            return true
        }
        let services = servicesHere()
        areServicesUnread = services == nil
        var names = CrewWorkNames(zone: membership.zone, companyName: membership.companyName, services: services ?? [:],
                                  isOtherAccount: isOtherAccount, memberID: needsWho ? nil : membership.memberID)
        names.routes = routeNames(in: membership.zone)
        owedNames = names
        if keepOwedNames() { return true }
        // Of the copy, this names nothing: its going may make the room.
        guard isClosing else { return false }
        try? dependencies.files.removeIfPresent(dependencies.files.runsFile)
        return keepOwedNames()
    }

    private func routeNames(in zone: CrewZoneIdentity) -> [String: String] {
        let runs = outbox.entries().filter { $0.zone == zone }.compactMap(\.run)
        return Dictionary(runs.map { ($0.runID, $0.routeName) }, uniquingKeysWith: { _, last in last })
    }

    /// The services as the crew's copy names them; nil: it couldn't be read
    /// now. Closed by a try that couldn't write them down, they are in
    /// `owedNames`; in a PlowR ended since, the copy is opened to look.
    private func servicesHere() -> [String: CrewWorkNames.Service]? {
        let files = dependencies.files
        if container == nil, let owedNames, !areServicesUnread { return owedNames.services }
        guard container != nil || files.hasStore else { return [:] }
        var services: [String: CrewWorkNames.Service] = [:]
        do {
            let copy = try container ?? dependencies.openStore(files)
            for item in try copy.mainContext.fetch(FetchDescriptor<ServiceItem>()) {
                let unit = item.unitLabel.trimmingCharacters(in: .whitespaces)
                services[item.id.uuidString] = .init(name: item.name, unit: item.unitType == "perUnit" ? (unit.isEmpty ? "units" : unit) : nil)
            }
        } catch {
            Self.log.error("A crew's services couldn't be read")
            namesFailure = error
            return nil
        }
        return services
    }

    /// There may be room again.
    private func keepOwedNames() -> Bool {
        guard let owed = owedNames else { return true }
        guard !areServicesUnread else { return false }
        do { try dependencies.files.keep(owed) } catch {
            Self.log.error("What a crew's jobs are told by couldn't be kept")
            namesFailure = error
            return false
        }
        owedNames = nil
        return true
    }

    /// Asks for a send and goes on: the engine sends by itself too, when
    /// iOS lets it.
    private func sendInTheBackground(then done: (() -> Void)? = nil) {
        guard mayUseICloud, engineStarted, hasWork, engine != nil else {
            done?()
            return
        }
        if let done { afterSending.append(done) }
        // One under way takes what was queued since, too.
        guard !isSending else { return }
        isSending = true
        Task {
            var start: Int
            repeat {
                start = engineStarts
                // Asked for again each time: after leaving and joining again
                // it is another one.
                guard let engine else { break }
                await answer(within: dependencies.timeout, else: ()) { await self.send(with: engine) }
                // Stopped and started again meanwhile, which ended that send.
            } while start != engineStarts && engineStarted && hasWork
            isSending = false
            let waiting = afterSending
            afterSending = []
            for done in waiting { done() }
        }
    }

    private func send(with engine: any CrewHelperEngine) async {
        let started = era
        do {
            try await engine.sendNow()
        } catch {
            // Nothing of it is on its way any more, but where the answer was lost.
            if era == started, error as? CrewHelperSendProblem != .answerLost {
                for name in onTheirWay { notOnItsWay(name) }
            }
            guard era == started, error as? CrewHelperSendProblem == .notSignedIn else { return }
            noAccount = true
        }
    }

    /// Send Now: one send of everything that waits, for as long as any
    /// question to iCloud is waited on. One that outlives that isn't
    /// cancelled; its jobs are marked when it ends.
    func sendNow() async -> SendOutcome {
        guard mayUseICloud else { return .notAMember }
        load()
        guard activeMembership != nil else { return .notAMember }
        checkedForSave = false
        await answer(within: dependencies.timeout, else: ()) {
            // A read may never end on a bad connection, so none is asked for
            // but where the account itself is in doubt.
            if self.membership?.accountChanged == true || (self.noAccount && !self.engineStarted) {
                await self.requestRefresh().value
            } else if !self.engineStarted || self.needsWho {
                await self.serially { await self.getReadyToSend() }
            }
            guard self.engineStarted, let engine = self.engine else { return }
            self.queueWork()
            await self.send(with: engine)
        }
        guard activeMembership != nil else { return .notAMember }
        return membership?.memberID.isEmpty == true || hasWork ? .stillWaiting : .allSent
    }

    /// The engine is about to send `name`: built from its file as it is
    /// now, on iCloud's own copy when it was saved before. None while iCloud
    /// must say again who this is: it is queued again once it has.
    func record(named name: String) -> CKRecord? {
        guard mayUseICloud, !needsWho, let membership, let writer = CrewWriter(membership),
              let entry = outbox.toSend(named: name, as: writer) else { return nil }
        var picture: URL?
        if let photo = entry.photo {
            let file = dependencies.files.pictureFile(photoID: photo.photoID)
            guard dependencies.files.fileManager.fileExists(atPath: file.path) else {
                noted { try outbox.notePictureGone(named: name, as: writer) }
                return nil
            }
            // On file before it goes. What can't be written down isn't sent:
            // PlowR ended meanwhile would offer to take off a photo that
            // iCloud may have.
            guard noted({ try outbox.noteHandedOver(true, named: name) }) else { return nil }
            picture = file
        }
        let record = entry.record.record
        handedOver[name] = record
        onTheirWay.insert(name)
        return CrewCloudRecord.ckRecord(from: record, zoneID: membership.zone.zoneID,
                                        base: entry.systemFields.flatMap { CrewCloudRecord.record(fromSystemFields: $0) },
                                        imageFile: picture)
    }

    /// What iCloud answered. A job stays on the phone whatever it was, and
    /// is queued again here only when the answer was written down: on a
    /// full disk the same try would come to the same answer for ever.
    private func noteSent(_ saved: [CKRecord], _ failed: [CrewHelperFailedSave]) {
        // A save that went through: someone is signed in after all.
        if !saved.isEmpty { noAccount = false }
        guard let writer = CrewWriter(membership) else { return }
        var again: [String] = []
        for ck in saved {
            guard let record = CrewCloudRecord.crewRecord(from: ck)?.record else { continue }
            triesInARow[record.name] = nil
            onTheirWay.remove(record.name)
            let wasHandedOver = handedOver.removeValue(forKey: record.name)
            // Before `confirm`, which may raise its number: no change made here.
            let atAnswer = outbox.entry(named: record.name)?.record.record
            guard noted({ try outbox.confirm(record, systemFields: CrewCloudRecord.systemFields(of: ck), as: writer) }) else { continue }
            // Back in the zone since it was heard to be gone.
            if membership?.reportsGone.contains(record.name) == true { change { $0.reportsGone.remove(record.name) } }
            guard outbox.toSend(named: record.name, as: writer) != nil else { continue }
            // Changed here while it was on its way, or kept differently by
            // iCloud, which another try wouldn't change.
            if let wasHandedOver, wasHandedOver != atAnswer {
                again.append(record.name)
            } else {
                noted { try outbox.note(.couldNotSend, named: record.name, as: writer) }
            }
        }
        // An answer that was lost may have been a yes.
        for failure in failed where failure.problem != .answerLost { notOnItsWay(failure.name) }
        for failure in failed where noteFailure(failure, as: writer) { again.append(failure.name) }
        outbox.dropNames()
        if membership?.hasSentJobs == false, hasSentJobs { change { $0.hasSentJobs = true } }
        if !again.isEmpty { engine?.queue(saves: again) }
    }

    /// iCloud doesn't have `name`: it may be taken off again.
    private func notOnItsWay(_ name: String) {
        onTheirWay.remove(name)
        noted { try outbox.noteHandedOver(false, named: name) }
    }

    /// Returns whether to send it again at once.
    private func noteFailure(_ failure: CrewHelperFailedSave, as writer: CrewWriter) -> Bool {
        let name = failure.name
        switch failure.problem {
        case .couldNotReach:
            // The engine keeps it, and tries again by itself.
            return false
        case .notSignedIn:
            noAccount = true
            return false
        case .changedOnServer:
            guard let server = failure.serverRecord, CrewZoneIdentity(server.recordID.zoneID) == writer.zone,
                  server.recordID.recordName == name else { break }
            guard mayTryAgain(name) else { break }
            // Only this person writes this record: iCloud's bookkeeping,
            // and this phone's fields, numbered above iCloud's.
            return noted {
                try outbox.keepBookkeeping(CrewCloudRecord.systemFields(of: server), named: name, in: writer.zone,
                                           theirs: CrewCloudRecord.crewRecord(from: server)?.record)
            }
        case .answerLost:
            // The engine doesn't keep this one. If it was saved after all,
            // iCloud says "changed" next time. Not refused, so the next
            // change here queues it too.
            return mayTryAgain(name)
        case .ownersICloudFull:
            noted { try outbox.note(.ownersICloudFull, named: name, as: writer) }
            return false
        case .notPermitted:
            noted { try outbox.note(.notPermitted, named: name, as: writer) }
            return false
        case .zoneNotThere, .recordNotThere:
            // A record that went is made anew by the next save.
            if failure.problem == .recordNotThere {
                noted { try outbox.keepBookkeeping(nil, named: name, in: writer.zone) }
            }
            noted { try outbox.note(.couldNotSend, named: name, as: writer) }
            checkAfterSave()
            return false
        case .tooLarge:
            guard CrewHelperOutgoing.isPhoto(name) else { break }
            var isSmaller = false
            noted { isSmaller = try outbox.shrinkRefusedPhoto(named: name, as: writer) }
            return isSmaller
        case .other: break
        }
        noted { try outbox.note(.couldNotSend, named: name, as: writer) }
        return false
    }

    /// Counts one more try of `name` in a row; false once there were enough.
    private func mayTryAgain(_ name: String) -> Bool {
        let tries = triesInARow[name, default: 0] + 1
        triesInARow[name] = tries <= Self.triesAtMost ? tries : nil
        return tries <= Self.triesAtMost
    }

    /// A save said the crew isn't there. That alone ends nothing: iCloud is
    /// asked, as after a deletion heard in a read ("check before wiping").
    private func checkAfterSave() {
        guard !checkedForSave, !restartOwed, membership?.zoneCheck == nil else { return }
        checkedForSave = true
        change { $0.zoneCheck = .owed }
        requestRefresh()
    }

    /// Whether `work` was written.
    @discardableResult
    private func noted(_ work: () throws -> Void) -> Bool {
        do {
            try work()
            return true
        } catch {
            Self.log.error("What iCloud said of a helper's work couldn't be kept")
            return false
        }
    }

    /// From a read: the business's receipts, the crew's open runs, and
    /// iCloud's bookkeeping for this phone's own records. Another member's
    /// reports and photos aren't kept. If it can't be written, everything is
    /// read again at the next read, as for the copy (`write`).
    /// Reports gone from the zone are seen to when the read ends (`sendGoneAgain`).
    private func keepCrewWork(_ records: [CKRecord], _ deleted: [String]) {
        guard let membership else { return }
        // After the receipts that came with it, and if they couldn't be written too.
        defer { noteGone(records, deleted, in: membership.zone) }
        do {
            var open: [String: CrewRun] = [:]
            var over = Set(deleted.filter { CrewRecordType.run.id(fromName: $0) != nil })
            for ck in records {
                guard let record = CrewCloudRecord.crewRecord(from: ck)?.record,
                      let type = CrewRecordType(rawValue: record.type) else { continue }
                if type == .receipt, let receipt = try? CrewReceipt(record: record) {
                    // A name no phone gives its work is refused: not one of these.
                    do {
                        try outbox.markReceived(report: receipt.reportID, in: membership.zone, revision: receipt.revision,
                                                importedAt: receipt.importedAt)
                    } catch CrewOutboxRefusal.badName {}
                }
                guard CrewHelperOutgoing.types.contains(type) else { continue }
                var isThisPhones = false
                do {
                    isThisPhones = try outbox.keepBookkeeping(CrewCloudRecord.systemFields(of: ck), named: record.name,
                                                              in: membership.zone, theirs: record)
                } catch CrewOutboxRefusal.badName {}
                guard type == .run, !isThisPhones, let run = try? CrewRun(record: record) else { continue }
                if run.endedAt == nil {
                    open[record.name] = run
                } else {
                    over.insert(record.name)
                }
            }
            try dependencies.files.updateRuns(with: open, over: over)
        } catch {
            crewWorkWasntKept()
        }
    }

    private func crewWorkWasntKept() {
        fetchFailed = true
        problem = .couldNotStore
        restartOwed = true
        Self.log.error("What a read said of the crew's work couldn't be kept")
    }

    /// Which of this phone's reports a read says are gone from the zone, for when
    /// it ends, and which receipts. Saved here, before the engine's state that
    /// comes after: iCloud tells of a deletion once, and PlowR may be ended.
    private func noteGone(_ records: [CKRecord], _ deleted: [String], in zone: CrewZoneIdentity) {
        guard var gone = membership?.reportsGone, var receipts = membership?.receiptsGone else { return }
        for name in deleted where CrewRecordType.stopReport.id(fromName: name) != nil {
            if outbox.mayBeLastCopy(report: name, in: zone) { gone.insert(name) }
        }
        gone.subtract(records.map(\.recordID.recordName))
        for report in deleted.compactMap(CrewRecordType.receipt.id(fromName:)) {
            // Not a change that hasn't gone: the business never had that.
            guard let entry = outbox.entry(named: report), entry.zone == zone, entry.isConfirmed, !entry.isCovered,
                  let version = entry.report?.revision else { continue }
            receipts[report] = version
            receiptsHeardGone[report] = version
        }
        guard gone != membership?.reportsGone || receipts != membership?.receiptsGone else { return }
        change {
            $0.reportsGone = gone
            $0.receiptsGone = receipts
        }
    }

    /// At the end of a read that went well: this phone's reports that are gone
    /// from the zone, with nothing to say the business has them, are sent again
    /// (`CrewOutbox.sendAgain`). After all the receipts, and deletions of
    /// receipts, that came in that read. False if it couldn't be written.
    private func sendGoneAgain() -> Bool {
        guard let membership else { return false }
        guard putGoneBack(isRead: true) == nil else {
            crewWorkWasntKept()
            return false
        }
        if !membership.receiptsGone.isEmpty { change { $0.receiptsGone = [:] } }
        return true
    }

    /// The reports heard to be gone from the zone wait again, as work iCloud
    /// doesn't have. Not `isRead`: before an ending, an Apple Account change, or
    /// a last try at sending, with no good end of a read to go by. Then each may
    /// be the last copy, however often it was sent. Another person's waits as
    /// theirs: it is asked about, never sent from here. Returns
    /// what kept one from being written; that one is still in `reportsGone`.
    @discardableResult
    private func putGoneBack(isRead: Bool = false) -> (any Error)? {
        guard let membership, !membership.reportsGone.isEmpty else { return nil }
        var left = membership.reportsGone
        var failure: (any Error)?
        for name in left.sorted() {
            let received = [membership.receiptsGone[name], isRead ? receiptsHeardGone[name] : nil].compactMap { $0 }.max()
            do {
                switch try outbox.sendAgain(report: name, in: membership.zone, received: received,
                                            sentAgain: isRead ? sentAgain[name] : nil) {
                case .waits(let revision):
                    sentAgain[name] = revision
                    left.remove(name)
                case .notNeeded: left.remove(name)
                // For the next launch, or an ending: nothing would tell of it again.
                case .notYet: break
                }
            } catch CrewOutboxRefusal.badName {
                left.remove(name)
            } catch {
                failure = error
            }
        }
        if left != membership.reportsGone { change { $0.reportsGone = left } }
        return failure
    }

    /// The crew's runs still going, as last read, without this phone's own.
    /// Others', and this person's on another device, told apart by
    /// `memberID` when asked: who this is may not have been known then.
    func openRuns() -> (others: [CrewRun], ownElsewhere: [CrewRun]) {
        guard let membership else { return ([], []) }
        let runs = dependencies.files.readRuns()
        return (runs.filter { $0.memberID != membership.memberID },
                runs.filter { $0.memberID == membership.memberID })
    }

    /// The copy was the previous account's: it goes at once, and only the
    /// zone, the company's name, and the mark stay.
    private func accountWentAway(signedOut: Bool) {
        accountChangedWithLeavesOwed()
        guard activeMembership != nil else { return }
        stopEngine()
        putGoneBack()
        // As that left it, or the names it has settled would be kept.
        guard let membership else { return }
        // First, as a change to a job that was sent makes it one to send.
        keepOpenWork()
        let isNamed = keepNames(isClosing: true)
        closeRoutes(endingRun: false)
        container = nil
        begin(membership.signedOut())
        noAccount = signedOut
        copyRevision += 1
        // The membership first: a store gone from under one that says "read"
        // would open as a crew with no routes. And it must be saved: the copy
        // is never opened for the next person, in a PlowR opened again either.
        saveMark()
        removeCopy(isNamed: isNamed)
        workMayBeAnothers()
        requestRefresh()
    }

    /// Before the routes close with a run saved to come back: what Record Job
    /// says is kept with it.
    private func keepOpenWork() {
        outbox.keepOpenChange()
        if let run = routeStore.savedRunID { outbox.keepOpenWork(run: run, currentStop: routeStore.currentStopID) }
    }

    /// The copy alone. What was entered stays with a run saved here: it is
    /// its own person's, and `openRoutes` decides whether they are back. With
    /// no run it can never be done, so it is named and goes. `isNamed`: what
    /// the unsent jobs are told by is on file; the copy stays until it is.
    private func removeCopy(isNamed: Bool) {
        if routeStore.savedRunID == nil { outbox.forgetLeftDrafts() }
        if isNamed {
            do {
                try dependencies.files.removeStore(keepingDrafts: true)
            } catch {
                Self.log.error("A helper's copy couldn't be removed")
            }
        }
        isCopyOld = dependencies.files.hasStore
        // Its going may have made the room to name them.
        outbox.keepOwedLost()
    }

    /// Another try, for a copy that couldn't go with its Apple Account.
    private func removeOldCopy() { removeCopy(isNamed: keepNames(isClosing: true)) }

    /// At launch, before anything opens it (`CrewHelperFiles.removeOrphanStore`).
    func removeOrphanStore() {
        orphanStays = false
        _ = try? dependencies.files.removeOrphanStore {
            self.outbox.forgetLeftDrafts()
            // The photos last: they are said to be gone, so nothing may
            // still keep the copy here.
            let isNamed = self.keepNamesOfOrphans() && self.outbox.notePhotosGoing()
            self.orphanStays = !isNamed
            return isNamed
        }
    }

    /// A copy with no membership (missing, or damaged): what the unsent jobs
    /// here are told by, before it goes. Whose copy it was isn't known, so its
    /// services are kept for each crew with such a job: they are told by ID.
    private func keepNamesOfOrphans() -> Bool {
        let zones = outbox.entries().filter(\.isUnsentWork).map(\.zone)
        guard !zones.isEmpty else { return true }
        guard let services = servicesHere() else { return false }
        do {
            for zone in zones {
                var names = dependencies.files.readNames().first { $0.zone == zone } ?? CrewWorkNames(zone: zone)
                names.services.merge(services) { _, now in now }
                names.routes.merge(routeNames(in: zone)) { _, now in now }
                try dependencies.files.keep(names)
            }
            return true
        } catch {
            Self.log.error("What a crew's jobs are told by couldn't be kept")
            return false
        }
    }

    // MARK: Ending

    /// The ending that couldn't be finished, once more. True: it is now.
    @discardableResult
    private func finishEnding() -> Bool {
        guard let reason = membership?.endingPending else { return false }
        return end(reason)
    }

    /// Leave Crew, after the person confirmed it: iCloud first, then the
    /// copy. Not with a route in progress. Jobs that wait are sent first;
    /// any that still do are asked about, and `leavingJobs` is the answer:
    /// they stay on the phone, not sent.
    func leave(leavingJobs: Bool = false) async -> LeaveOutcome {
        guard mayUseICloud else { return .notAMember }
        load()
        guard membership != nil else { return .notAMember }
        if let reason = membership?.endingPending {
            return !finishEnding() ? .couldNotRemove : reason == .left ? .left : .hadEnded
        }
        guard openRouteStore?.isActive != true else { return .routeRunning }
        if !leavingJobs {
            await trySendingFirst()
            guard !isWorkWaiting else { return .jobsWaiting(leftBehind) }
        }
        return await serially {
            guard self.mayUseICloud, let membership = self.membership else { return .notAMember }
            guard self.openRouteStore?.isActive != true else { return .routeRunning }
            // Before asking: a leave that times out may still go through,
            // and the crew then reads as gone because they left.
            self.change { $0.hasLeft = true }
            let started = self.era
            let answer = await self.askToLeave(membership.zone)
            guard self.era == started else { return .notAMember }
            switch answer {
            case .left:
                return self.end(.left) ? .left : .couldNotRemove
            case .notThere:
                // Not there because they left before, and the copy stayed:
                // still "left". As it stood before this leave was asked.
                let reason = self.endReason(membership)
                guard self.end(reason) else { return .couldNotRemove }
                return reason == .left ? .left : .hadEnded
            case .couldNotAsk:
                // Still marked: a read that finds the crew there clears it.
                return .notLeft
            }
        }
    }

    /// The person has seen that it ended: it isn't said again.
    func dismissEnding() {
        ending = nil
        try? dependencies.files.removeEnding()
    }

    func dismissNotice() { notice = nil }

    /// The helper's Delete Account & Data (Leave Crew & Delete): leaves the
    /// crew in iCloud, then wipes the helper's copy, its membership, and the
    /// role, whatever iCloud answered. A leave iCloud didn't confirm stays
    /// owed (`leave-owed.json`) and is said once (`notice`). Nothing of a
    /// business on this phone is touched.
    func leaveAndDelete() async -> DeleteOutcome {
        guard mayUseICloud else { return .notAMember }
        load()
        await trySendingFirst()
        let company = membership?.companyName ?? ""
        var zoneLeft: CrewZoneIdentity?
        let left = await serially { () -> Bool? in
            // Off it already: only its copy is still here.
            if self.membership?.endingPending != nil { return true }
            guard let zone = self.membership?.zone ?? self.retryableLeaves().first else { return nil }
            zoneLeft = zone
            // Before asking, as in Leave Crew: if the copy then can't be
            // wiped, the crew still reads as gone because they left.
            if self.membership != nil { self.change { $0.hasLeft = true } }
            return await self.leaveOrOwe(zone)
        }
        guard let left else { return .notAMember }
        do {
            try eraseAll()
        } catch {
            Self.log.error("A helper's copy couldn't be removed")
            setBusinessRole()
            notice = .couldNotRemove(companyName: company)
            return .couldNotRemove
        }
        setBusinessRole()
        guard left else {
            notice = .leaveOwed(companyName: company)
            noticeZone = zoneLeft
            return .leaveOwed
        }
        return .done
    }

    /// Asks iCloud to take this person off `zone`, with the leave written
    /// down as owed first. Returns whether iCloud answered (left, or not
    /// there); otherwise the leave stays owed.
    private func leaveOrOwe(_ zone: CrewZoneIdentity) async -> Bool {
        do { try dependencies.files.saveLeaveOwed(zone) } catch { Self.log.error("A leave owed couldn't be kept") }
        let answer = await askToLeave(zone)
        dropIdleEngine()
        guard answer != .couldNotAsk else { return false }
        try? dependencies.files.removeLeaveOwed(zone)
        dropLeaveNotice(for: zone)
        leftThisLaunch.insert(zone)
        return true
    }

    /// Off `zone` in iCloud by now, or on it again: "you haven't left" is over.
    private func dropLeaveNotice(for zone: CrewZoneIdentity) {
        if case .leaveOwed = notice, noticeZone == zone { notice = nil }
    }

    /// The leaves owed that may be tried now: the signed-in account's own,
    /// and none for a crew whose invite is waiting (the person is coming
    /// back: leaving now would take them off again).
    private func retryableLeaves() -> [CrewZoneIdentity] {
        dependencies.files.readLeavesOwed().filter { !$0.otherAccount && $0.zone != invite?.zone }.map(\.zone)
    }

    /// Leaves iCloud didn't confirm, tried again at each launch and each
    /// time the app comes to the front, with nothing else of crew asked.
    private func retryOwedLeave() {
        guard mayLeave, !retryingLeave, !retryableLeaves().isEmpty else { return }
        retryingLeave = true
        Task {
            await serially {
                // Read again in turn: a link tapped or a join since changes it.
                for zone in self.retryableLeaves() {
                    // On that crew again (joined since): nothing to leave.
                    if self.membership?.zone == zone || self.dependencies.files.readMembership().membership?.zone == zone {
                        try? self.dependencies.files.removeEveryLeaveOwed(for: zone)
                        continue
                    }
                    // A link for it tapped while the last one was asked.
                    guard self.invite?.zone != zone else { continue }
                    _ = await self.leaveOrOwe(zone)
                }
            }
            retryingLeave = false
        }
    }

    /// With no crew read, no engine hears of an account change: iCloud's own
    /// notice is followed too. It also comes for a sign-in or sign-out;
    /// marking then is the safe side (the leave is never asked as anyone
    /// else). Posted from CloudKit's thread: never made to wait.
    private func watchAccount() {
        guard !watchingAccount, !dependencies.skipsCloudKit() else { return }
        watchingAccount = true
        dependencies.notices.addObserver(forName: .CKAccountChanged, object: nil, queue: nil) { [weak self] _ in
            MainActorNotice.run { [weak self] in
                self?.accountChangedWithLeavesOwed()
                self?.workMayBeAnothers()
            }
        }
    }

    /// The Apple Account on this phone changed: what is said later of work
    /// from before may be read by somebody else.
    private func workMayBeAnothers() {
        outbox.lostMayBeAnothers()
        if var unread = ending {
            unread.lost = unread.lost.mayBeAnothers
            unread.mayBeAnothers = unread.reason != .accountChanged
            if unread != ending {
                ending = unread
                do { try dependencies.files.save(unread) } catch { Self.log.error("An ending couldn't be changed") }
            }
        }
        owedNames?.memberID = nil
        // Its ending waits, and may be read by somebody else: also in a PlowR
        // opened again, so it must be saved, on a full phone too.
        if membership?.endingPending != nil {
            membership?.memberID = ""
            membership?.accountChanged = true
            saveMark()
        }
        let names = dependencies.files.readNames()
        guard names.contains(where: { $0.memberID != nil }) else { return }
        let unknown = names.map { crew in
            var crew = crew
            crew.memberID = nil
            return crew
        }
        do { try dependencies.files.save(unknown) } catch { Self.log.error("Whose a crew's jobs are couldn't be changed") }
    }

    /// The Apple Account on this phone changed: a leave owed now would be
    /// asked as the wrong account, so each is marked as the other's.
    private func accountChangedWithLeavesOwed() {
        guard !dependencies.files.readLeavesOwed().isEmpty else { return }
        do { try dependencies.files.markLeavesOwedAsOtherAccount() } catch { Self.log.error("A leave owed couldn't be kept") }
    }

    /// Why a membership that iCloud says is gone ended: the person's own
    /// leaving first, then the Apple Account changing, then the owner.
    private func endReason(_ membership: CrewMembership) -> EndReason {
        membership.hasLeft ? .left : membership.accountChanged ? .accountChanged : .ended
    }

    /// Stops, wipes this phone's copy, and says why: the engine, then a run
    /// in progress, then the store, then `ended.json`, then the work iCloud
    /// confirmed, then the membership, then the role. Work it hasn't
    /// confirmed stays (`CrewHelperFiles.wipeCopy`). If the
    /// files can't be removed, or what that work is told by can't be written, or a
    /// report heard to be gone from iCloud can't be put with it, the membership stays, marked as over (`endingPending`): the copy stays
    /// shut, and the rest is tried again (`finishEnding`).
    @discardableResult
    private func end(_ reason: EndReason) -> Bool {
        guard let membership else { return true }
        stopEngine()
        // Or the wipe would take them as work iCloud has.
        let goneFailure = putGoneBack()
        // What the last try had to say, if it got as far as that.
        let earlier = membership.endingPending == nil ? [] : dependencies.files.readEnding()?.lost ?? []
        outbox.keepOpenChange()
        let isNamed = keepNames(isOtherAccount: reason == .accountChanged, isClosing: true)
        closeRoutes(endingRun: true)
        outbox.forgetLeftDrafts()
        outbox.loadLost()
        container = nil
        copyRevision += 1
        // The ending says what went with the crew, once: also what a run that
        // ended before it hadn't said yet.
        let lost = (outbox.lost.flatMap(\.stops) + outbox.photosGoing())
            .filter { stop in !earlier.contains { $0.id == stop.id && $0.why == stop.why } }
        let ending = Ending(companyName: membership.companyName, reason: reason,
                            lost: (needsWho ? earlier.mayBeAnothers : earlier) + lost,
                            mayBeAnothers: membership.mayEndAsAnothers(reason))
        do {
            if let goneFailure { throw goneFailure }
            guard isNamed else { throw namesFailure ?? CocoaError(.fileWriteUnknown) }
            try dependencies.files.wipeCopy(saying: ending)
        } catch {
            problem = .couldNotStore
            isEndingShortOfRoom = CrewHelperFiles.isOutOfSpace(error)
            if membership.endingPending == nil {
                self.membership?.endingPending = reason
                self.membership?.hasLeft = membership.hasLeft || reason == .left
                saveMark()
            }
            outbox.lostWithTheCrew()
            Self.log.error("A helper's copy couldn't be removed")
            return false
        }
        forget()
        outbox.lostWasSaid()
        outbox.forgetOwedRunsWithNoJob()
        self.ending = ending
        setBusinessRole()
        return true
    }

    /// Crew mode ends with its crew: the business, or the sign-in screen
    /// when none is signed in.
    private func setBusinessRole() {
        let defaults = dependencies.defaults
        if defaults.string(forKey: UserRole.key) == UserRole.crew { defaults.set(UserRole.business, forKey: UserRole.key) }
    }

    private func forget() {
        era += 1
        membership = nil
        problem = nil
        noAccount = false
        restartOwed = false
        owedNames = nil
        areServicesUnread = false
        isCopyOld = false
        engine = nil
        holdTimer?.cancel()
        holdTimer = nil
        handedOver = [:]
        onTheirWay = []
        triesInARow = [:]
    }

    // MARK: The engine and the files

    private func currentEngine() -> any CrewHelperEngine {
        if let engine { return engine }
        let made = dependencies.makeEngine()
        engine = made
        return made
    }

    /// Starts the engine if it isn't running. It runs only with the store
    /// open: records it brought would otherwise be lost.
    @discardableResult
    private func startEngine() -> Bool {
        guard mayUseICloud, activeMembership != nil else { return false }
        if container == nil {
            if isCopyOld { removeOldCopy() }
            guard !isCopyOld else {
                problem = .couldNotStore
                return false
            }
            // A copy that was read, even in part, and isn't there (PlowR was ended halfway
            // through a wipe) is one to read again, never one with no routes.
            if let membership, membership.firstFetchDone || membership.engineState != nil, !dependencies.files.hasStore {
                change {
                    $0.firstFetchDone = false
                    $0.lastGoodFetchAt = nil
                    $0.startFullFetch()
                }
            }
            do {
                container = try dependencies.openStore(dependencies.files)
            } catch {
                problem = .couldNotStore
                Self.log.error("A helper's copy couldn't be opened")
                return false
            }
            openRoutes()
        }
        if !engineStarted, let membership {
            engineStarted = true
            engineStarts += 1
            // An engine with no state says "signed in", never "switched".
            if membership.engineState == nil, !membership.asksWhoThisIs { change { $0.asksWhoThisIs = true } }
            // A state it can't use: it reads everything, so the copy is replaced.
            let usesState = currentEngine().start(zone: membership.zone, state: membership.engineState, handler: self)
            if !usesState { change { $0.startFullFetch() } }
            // Everything comes again, and no deletion does.
            if !usesState || membership.engineState == nil { try? dependencies.files.removeIfPresent(dependencies.files.runsFile) }
            queueWork()
        }
        return true
    }

    private func stopEngine() {
        engine?.stop()
        engineStarted = false
    }

    private func askAccount() async -> CrewHelperAccount {
        let engine = currentEngine()
        return await answer(within: dependencies.timeout, else: .couldNotSay) { await engine.accountStatus() }
    }

    private func askToLeave(_ zone: CrewZoneIdentity) async -> CrewLeaveAnswer {
        let engine = currentEngine()
        return await answer(within: dependencies.timeout, else: .couldNotAsk) { await engine.leave(zone) }
    }

    /// `work`'s answer, or `fallback` once `limit` has passed without one:
    /// nothing waits on iCloud for ever. An answer that comes later is
    /// dropped (a read's events go nowhere: its engine is stopped).
    private func answer<Value: Sendable>(within limit: Duration, else fallback: Value,
                                         _ work: @escaping @MainActor () async -> Value) async -> Value {
        await withCheckedContinuation { (continuation: CheckedContinuation<Value, Never>) in
            let once = CrewOnce()
            let timer = Task { @MainActor in
                try? await Task.sleep(for: limit)
                guard !Task.isCancelled, once.take() else { return }
                continuation.resume(returning: fallback)
            }
            Task { @MainActor in
                let value = await work()
                timer.cancel()
                if once.take() { continuation.resume(returning: value) }
            }
        }
    }

    /// A join that came to nothing leaves no engine on a phone on no crew.
    private func dropIdleEngine() {
        if membership == nil { engine = nil }
    }

    private func change(_ body: (inout CrewMembership) -> Void) {
        guard var changed = membership else { return }
        body(&changed)
        membership = changed
        save()
    }

    /// A save that fails leaves an older file, whose engine state is older
    /// too: what came since is only read again.
    private func save() {
        guard let membership else { return }
        do { try dependencies.files.save(membership) } catch { Self.log.error("A crew membership couldn't be saved") }
    }

    /// The same, for what an older file must not be without
    /// (`CrewHelperFiles.saveMark`): that the copy may not be opened.
    private func saveMark() {
        guard let membership else { return }
        do { try dependencies.files.saveMark(membership) } catch { Self.log.error("A crew membership couldn't be marked") }
    }

    /// Runs `work` once everything asked for before it is done. Its own
    /// task, so a caller that goes away doesn't cancel it halfway.
    private func serially<Value>(_ work: @escaping @MainActor () async -> Value) async -> Value {
        let before = tail
        let task = Task { @MainActor in
            await before?.value
            return await work()
        }
        tail = Task { _ = await task.value }
        return await task.value
    }
}

/// True the first time only.
@MainActor
private final class CrewOnce {
    private var taken = false

    func take() -> Bool {
        defer { taken = true }
        return !taken
    }
}

/// The moment iOS gives an app in the background that asks for it.
@MainActor
private final class CrewExtraTime {
    private var id = UIBackgroundTaskIdentifier.invalid

    static func begin() -> (() -> Void)? {
        guard UIApplication.shared.applicationState == .background else { return nil }
        let time = CrewExtraTime()
        time.id = UIApplication.shared.beginBackgroundTask(withName: "PlowR crew work") { time.end() }
        return { time.end() }
    }

    /// Once: when the send is over, or iOS wants the time back.
    private func end() {
        guard id != .invalid else { return }
        UIApplication.shared.endBackgroundTask(id)
        id = .invalid
    }
}

/// Delete Everything couldn't get iCloud to take this person off the crew.
struct CrewLeaveNotConfirmed: LocalizedError {
    var errorDescription: String? { "iCloud didn't confirm leaving the crew" }
}

extension CrewHelperSync: CrewHelperErasing {
    /// Delete Everything, before anything else: leaves the crew this phone
    /// is on, or the one a leave is owed for. Throws when iCloud didn't
    /// confirm; the leave stays owed, and the copy still goes with the rest.
    func leaveCrew() async throws {
        guard mayLeave else { return }
        await trySendingFirst()
        let left = await serially { () -> Bool in
            var zones: [CrewZoneIdentity] = []
            if let here = self.membership ?? self.dependencies.files.readMembership().membership, here.endingPending == nil {
                zones.append(here.zone)
            }
            for zone in self.dependencies.files.readLeavesOwed().filter({ !$0.otherAccount }).map(\.zone)
            where !zones.contains(zone) { zones.append(zone) }
            var all = true
            for zone in zones where !(await self.leaveOrOwe(zone)) { all = false }
            // Another account's can't be asked from here: Delete Everything
            // is the person's word that it goes.
            let owed = self.dependencies.files.readLeavesOwed()
            try? self.dependencies.files.saveLeavesOwed(owed.filter { !$0.otherAccount })
            return all
        }
        if !left { throw CrewLeaveNotConfirmed() }
    }

    /// Delete Account & Data, both paths: stops first, so nothing still
    /// under way can write the folder back, then removes the folder, the
    /// recorded work in it included.
    func eraseAll() throws {
        stopEngine()
        closeRoutes(endingRun: true)
        outbox.forgetOwedRuns()
        outbox.openChange = nil
        outbox.forgetLeftDrafts()
        outbox.lostWasSaid()
        unsentPutOff = []
        container = nil
        forget()
        ending = nil
        dropInvite()
        copyRevision += 1
        try dependencies.files.eraseAll()
    }
}
