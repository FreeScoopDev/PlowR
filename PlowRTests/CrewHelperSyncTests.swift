import CloudKit
import Foundation
import SwiftData
import Testing
@testable import PlowR

/// iCloud as a helper's phone sees it, with no iCloud: tests say what is
/// there and what each question answers. A fetch hands its events over
/// before it returns, as the app's engine does.
@MainActor
final class FakeCrewHelperEngine: CrewHelperEngine {
    enum Fetch {
        case events([CrewHelperEvent])
        case fails(CrewFetchProblem, after: [CrewHelperEvent] = [])
    }

    var account: CrewHelperAccount = .available
    /// Whether a saved state can be used.
    var takesState = true
    var acceptAnswer: CrewAcceptAnswer = .accepted
    var look: CrewHelperLook = .there
    var leaveAnswer: CrewLeaveAnswer = .left
    /// A zone's own answer, in place of `leaveAnswer`.
    var leaveAnswers: [CrewZoneIdentity: CrewLeaveAnswer] = [:]
    /// What each fetch does, in order; the last is used again.
    var fetches: [Fetch] = []
    /// Said at the first fetch of every engine started from nothing.
    var toldAFreshEngine: [CrewHelperEvent] = []

    private(set) var accepts: [CrewInvite] = []
    private(set) var startedWith: [Data?] = []
    private(set) var startedZones: [CrewZoneIdentity] = []
    private(set) var fetchCount = 0
    private(set) var looks: [CrewZoneIdentity] = []
    private(set) var leaves: [CrewZoneIdentity] = []
    private(set) var stops = 0
    private(set) var isRunning = false
    private(set) weak var handler: (any CrewHelperEngineHandler)?
    private var isFresh = false

    /// A question held open until `release()`.
    var holdsFetch = false
    var holdsLook = false
    var holdsAccept = false
    var holdsAccount = false
    var holdsLeave = false
    /// Refuses, as iCloud's engine does, an accept without that invite's
    /// held metadata.
    var needsHeld = false
    var holdsStop = false
    private(set) var stopWaits = 0
    private var held: [CheckedContinuation<Void, Never>] = []
    var isHolding: Bool { !held.isEmpty }

    func release() {
        for one in held { one.resume() }
        held = []
    }

    private func hold(_ on: Bool) async {
        if on { await withCheckedContinuation { held.append($0) } }
    }

    func accountStatus() async -> CrewHelperAccount {
        await hold(holdsAccount)
        return account
    }

    func accept(_ invite: CrewInvite, held: CrewHeldInvite?) async -> CrewAcceptAnswer {
        accepts.append(invite)
        if needsHeld, held?.invite != invite { return .refused }
        await hold(holdsAccept)
        return acceptAnswer
    }

    func start(zone: CrewZoneIdentity, state: Data?, handler: any CrewHelperEngineHandler) -> Bool {
        startedWith.append(state)
        startedZones.append(zone)
        self.handler = handler
        hasFetched = false
        isRunning = true
        isFresh = state == nil || !takesState
        return state == nil || takesState
    }

    func fetchNow() async throws {
        fetchCount += 1
        if !hasFetched { queuedByFirstFetch.append(queued) }
        hasFetched = true
        let start = startedWith.count
        await hold(holdsFetch)
        // Stopped, and started again since: this fetch was the last engine's.
        guard start == startedWith.count else { throw CrewFetchProblem.couldNotReach }
        if isFresh {
            isFresh = false
            for event in toldAFreshEngine { handler?.handle(event) }
        }
        guard let next = fetches.count > 1 ? fetches.removeFirst() : fetches.first else { return }
        switch next {
        case .events(let events):
            for event in events { handler?.handle(event) }
        case .fails(let problem, let events):
            for event in events { handler?.handle(event) }
            throw problem
        }
    }

    func lookForZone(_ zone: CrewZoneIdentity) async -> CrewHelperLook {
        looks.append(zone)
        await hold(holdsLook)
        return look
    }

    func leave(_ zone: CrewZoneIdentity) async -> CrewLeaveAnswer {
        leaves.append(zone)
        await hold(holdsLeave)
        return leaveAnswers[zone] ?? leaveAnswer
    }

    // MARK: Sending, as the app's engine does it

    enum Sends {
        /// Nothing comes of it: what is queued stays queued.
        case nothing
        /// iCloud saves every record but those in `refuses`.
        case saves
    }
    var sends: Sends = .nothing
    /// What iCloud says instead of saving, by record name, one a try.
    var refuses: [String: [CrewHelperSendProblem]] = [:]
    /// iCloud's copy, handed over with `.changedOnServer`.
    var serverCopies: [String: CKRecord] = [:]
    /// What iCloud holds, by record name. A save changes only the fields it
    /// sends (`changedKeys`): one it doesn't mention stays as it was.
    private(set) var inICloud: [String: CKRecord] = [:]
    /// Runs while a batch is on its way.
    var whileSending: (() -> Void)?
    var holdsSend = false
    var sendThrows: CrewHelperSendProblem?
    var identity: CrewHelperIdentity?
    var holdsWho = false
    /// Waiting to go, each name once.
    private(set) var queued: [String] = []
    /// Every name ever asked for.
    private(set) var everQueued: [String] = []
    private(set) var batches: [[CKRecord]] = []
    private(set) var sendCount = 0
    /// What was queued when each started engine first fetched.
    private(set) var queuedByFirstFetch: [[String]] = []
    private var hasFetched = false
    private(set) var whoAsked: [CrewZoneIdentity] = []
    var sentNames: [[String]] { batches.map { $0.map(\.recordID.recordName) } }

    func queue(saves names: [String]) {
        everQueued += names
        for name in names where !queued.contains(name) { queued.append(name) }
    }

    func sendNow() async throws {
        sendCount += 1
        let start = startedWith.count
        await hold(holdsSend)
        guard start == startedWith.count else { throw CrewHelperSendProblem.couldNotReach }
        if let sendThrows { throw sendThrows }
        guard sends == .saves else { return }
        while !queued.isEmpty, let handler {
            let next = CrewHelperOutgoing.next(of: queued)
            queued.removeAll { next.contains($0) }
            let records = next.compactMap { handler.record(named: $0) }
            guard !records.isEmpty else { continue }
            batches.append(records)
            whileSending?()
            var saved: [CKRecord] = []
            var failed: [CrewHelperFailedSave] = []
            var kept: [String] = []
            for record in records {
                let name = record.recordID.recordName
                guard var problems = refuses[name], !problems.isEmpty else {
                    saved.append(keep(record))
                    continue
                }
                let problem = problems.removeFirst()
                refuses[name] = problems
                if problem == .recordNotThere { inICloud[name] = nil }
                if problem == .changedOnServer { inICloud[name] = serverCopies[name] }
                failed.append(CrewHelperFailedSave(name: name, problem: problem, serverRecord: serverCopies[name]))
                if problem == .couldNotReach || problem == .notSignedIn { kept.append(name) }
            }
            handler.handle(.sent(saved: saved, failed: failed))
            // The engine keeps these, and stops for now.
            if !kept.isEmpty {
                queue(saves: kept)
                return
            }
        }
    }

    /// Saves `record` as iCloud does, and gives back iCloud's copy.
    private func keep(_ record: CKRecord) -> CKRecord {
        let id = record.recordID
        let copy = inICloud[id.recordName] ?? CKRecord(recordType: record.recordType, recordID: id)
        for key in record.changedKeys() { copy[key] = record[key] }
        inICloud[id.recordName] = copy
        return copy
    }

    func whoAmI(_ zone: CrewZoneIdentity) async -> CrewHelperIdentity? {
        whoAsked.append(zone)
        await hold(holdsWho)
        return identity
    }

    func stop() {
        queued = []
        stops += 1
        isRunning = false
        handler = nil
    }

    func finishStopping() async {
        stopWaits += 1
        await hold(holdsStop)
    }
}

/// A helper's sync (`CrewHelperSync`), through `FakeCrewHelperEngine`, with
/// its files in a temporary folder.
@MainActor
struct CrewHelperSyncTests {
    static let zone = CrewZoneIdentity(name: "PlowRCrew", ownerName: "_test-owner")
    static let otherZone = CrewZoneIdentity(name: "PlowRCrew", ownerName: "_other-owner")
    static let businessID = "0123456789abcdef0123456789abcdef"
    static let routeID = UUID()

    @MainActor
    final class Harness {
        /// What iCloud's engine is from now on; one handed out before stays with whoever has it.
        var engine = FakeCrewHelperEngine()
        let defaults: UserDefaults
        let suite = "CrewHelperSyncTests-\(UUID().uuidString)"
        var files: CrewHelperFiles
        var enginesMade = 0
        var now = Date(timeIntervalSince1970: 10_000)
        var storeFails = false
        var skipsCloudKit = false
        var writesFail = false
        /// How long a question to iCloud, and a stop, is waited on.
        var timeout: Duration = .seconds(60)
        var stopTimeout: Duration = .seconds(10)
        var leavesWithSwitchOff = true
        /// The phone's route store for crew mode, when a test makes its own.
        var makeRouteStore: (@MainActor (CrewRecorder, UserDefaults) -> ActiveRouteStore)?
        /// Where the test posts iCloud's account notice.
        let notices = NotificationCenter()
        /// Lets a test end an Undo's wait itself.
        var sleep: (@MainActor (Duration) async throws -> Void)?
        var extraTime: @MainActor () -> (() -> Void)? = { nil }
        /// Every sync made here that is still around.
        private var syncs: [() -> CrewHelperSync?] = []

        init(available: Bool = true) throws {
            defaults = try #require(UserDefaults(suiteName: suite))
            defaults.set(available, forKey: CrewFeature.switchKey)
            files = CrewHelperFiles(root: FileManager.default.temporaryDirectory
                .appending(path: suite, directoryHint: .isDirectory))
        }

        func sync(version: String = "2.2.0") -> CrewHelperSync {
            var dependencies = CrewHelperSync.Dependencies(
                defaults: defaults, files: files, skipsCloudKit: { self.skipsCloudKit }, appVersion: version,
                makeEngine: { self.enginesMade += 1; return self.engine },
                openStore: { files in
                    if self.storeFails { throw CocoaError(.fileReadUnknown) }
                    return try CrewHelperStore.container(in: files)
                },
                willWrite: { if self.writesFail { throw CocoaError(.fileWriteOutOfSpace) } },
                now: { self.now }, timeout: timeout, stopTimeout: stopTimeout,
                leavesWithSwitchOff: leavesWithSwitchOff, notices: notices)
            if let sleep { dependencies.sleep = sleep }
            dependencies.extraTime = { self.extraTime() }
            if let makeRouteStore { dependencies.makeRouteStore = makeRouteStore }
            let sync = CrewHelperSync(dependencies: dependencies)
            syncs.append { [weak sync] in sync }
            return sync
        }

        /// A phone that joined and has read two routes, reopened.
        func joined(_ change: (inout CrewMembership) -> Void = { _ in }) async throws -> CrewHelperSync {
            let first = sync()
            engine.fetches = [.events(CrewHelperSyncTests.fullRead())]
            first.received(CrewHelperSyncTests.invite())
            #expect(await first.join() == .joined)
            await first.refresh()
            engine.fetches = []
            var membership = try #require(files.readMembership().membership)
            #expect(membership.firstFetchDone)
            membership.engineState = Data([7])
            change(&membership)
            try files.save(membership)
            return sync()
        }

        /// Everything stops, and lets go of the database, before its file
        /// goes: a route left running would be checked again at the next
        /// notice of a save, which stops the app once the file is gone.
        func finish() {
            for sync in syncs { try? sync()?.eraseAll() }
            defaults.removePersistentDomain(forName: suite)
            try? FileManager.default.removeItem(at: files.root)
        }

        var hasFolderContent: Bool {
            files.hasStore || FileManager.default.fileExists(atPath: files.membershipFile.path)
        }
    }

    static func invite(zone: CrewZoneIdentity = zone, status: CrewInvite.Status = .pending,
                       isOwner: Bool = false, container: String = CrewSync.containerID,
                       title: String = "Pat's Lawn & Snow crew") -> CrewInvite {
        CrewInvite(containerID: container, zoneName: zone.name, zoneOwnerName: zone.ownerName, shareTitle: title,
                   ownerName: "Pat Doe", isZoneWide: true, status: status, isOwner: isOwner, permission: .readWrite)
    }

    static func ck(_ record: CrewRecord, in zone: CrewZoneIdentity = zone) -> CKRecord {
        CrewCloudRecord.ckRecord(from: record, zoneID: zone.zoneID)
    }

    static func business(_ id: String = businessID) -> CrewRecord {
        CrewBusiness(businessID: id, companyName: "Pat's Lawn & Snow", phone: "603-555-0100", crewActive: true,
                     minimumAppVersion: "2.2.0").record
    }

    static func route(_ id: UUID, _ name: String) -> CrewRecord {
        CrewRoute(routeID: id.uuidString, name: name, createdAt: Date(timeIntervalSince1970: 5_000)).record
    }

    static func fetched(_ records: [CrewRecord], deleted: [String] = [], in zone: CrewZoneIdentity = zone) -> CrewHelperEvent {
        .fetched(records: records.map { ck($0, in: zone) },
                 deletions: deleted.map { CrewHelperDeletion(zone: zone, name: $0) })
    }

    static let ended = CrewHelperEvent.zoneFetchEnded(zone, problem: nil)

    /// Everything the zone holds: the business and `routes`.
    static func fullRead(_ routes: [(UUID, String)] = [(routeID, "Monday"), (UUID(), "Tuesday")]) -> [CrewHelperEvent] {
        [fetched([business()] + routes.map { route($0.0, $0.1) }), ended, .stateUpdate(Data([1]))]
    }

    private func routeNames(_ sync: CrewHelperSync) throws -> [String] {
        let context = try #require(sync.container?.mainContext)
        return try context.fetch(FetchDescriptor<PlowRoute>()).map(\.name).sorted()
    }

    /// Waits, at most a few seconds, for something asked for elsewhere.
    private func until(_ what: () -> Bool) async {
        for _ in 0..<2_000 where !what() { try? await Task.sleep(for: .milliseconds(2)) }
        #expect(what())
    }

    // MARK: The gate

    @Test func withCrewSharingOffAnInviteIsNothing() async throws {
        let harness = try Harness(available: false)
        defer { harness.finish() }
        let sync = harness.sync()
        #expect(!sync.received(Self.invite()))
        #expect(sync.invite == nil)
        #expect(await sync.join() == .unavailable)
        sync.start()
        sync.appBecameActive()
        await sync.refresh()
        #expect(harness.enginesMade == 0)
        #expect(!harness.hasFolderContent)
    }

    @Test func underTestsAndInTheDemoNothingIsAsked() async throws {
        let harness = try Harness()
        defer { harness.finish() }
        try harness.files.save(CrewMembership(zone: Self.zone, joinedAt: Date()))
        harness.skipsCloudKit = true
        let sync = harness.sync()
        sync.start()
        sync.appBecameActive()
        await sync.refresh()
        #expect(!sync.received(Self.invite()))
        #expect(await sync.leave() == .notAMember)
        #expect(harness.enginesMade == 0)
    }

    @Test func theAppsOwnSkipsCloudKitUnderTests() {
        #expect(CrewHelperSync.Dependencies().skipsCloudKit())
    }

    @Test func aPhoneOnNoCrewMakesNoEngine() async throws {
        let harness = try Harness()
        defer { harness.finish() }
        let sync = harness.sync()
        sync.start()
        sync.appBecameActive()
        await sync.refresh()
        #expect(sync.status == .notAMember)
        #expect(harness.enginesMade == 0)
    }

    @Test func theLaunchArgumentStoresTheSwitch() throws {
        let harness = try Harness(available: false)
        defer { harness.finish() }
        CrewFeature.storeSwitch(fromLaunch: ["PlowR", "-PlowRStoreCrewSwitch", "YES"], defaults: harness.defaults)
        #expect(harness.defaults.bool(forKey: CrewFeature.switchKey))
        CrewFeature.storeSwitch(fromLaunch: ["PlowR"], defaults: harness.defaults)
        CrewFeature.storeSwitch(fromLaunch: ["PlowR", "-PlowRStoreCrewSwitch"], defaults: harness.defaults)
        #expect(harness.defaults.bool(forKey: CrewFeature.switchKey))
        CrewFeature.storeSwitch(fromLaunch: ["PlowR", "-PlowRStoreCrewSwitch", "NO"], defaults: harness.defaults)
        #expect(!harness.defaults.bool(forKey: CrewFeature.switchKey))
    }

    // MARK: Joining

    @Test func nothingIsAcceptedOrStoredBeforeJoin() throws {
        let harness = try Harness()
        defer { harness.finish() }
        let sync = harness.sync()
        #expect(sync.received(Self.invite()))
        #expect(sync.invite == Self.invite())
        #expect(harness.enginesMade == 0)
        #expect(!harness.hasFolderContent)
        sync.dropInvite()
        #expect(sync.invite == nil)
    }

    @Test func joiningAcceptsOnceAndReadsTheRoutes() async throws {
        let harness = try Harness()
        defer { harness.finish() }
        harness.engine.fetches = [.events(Self.fullRead())]
        let sync = harness.sync()
        sync.received(Self.invite())
        #expect(await sync.join() == .joined)
        #expect(sync.invite == nil)
        #expect(sync.membership?.companyName == "Pat's Lawn & Snow")
        await sync.refresh()
        #expect(harness.engine.accepts == [Self.invite()])
        #expect(harness.engine.startedZones == [Self.zone])
        #expect(harness.engine.startedWith == [nil])
        #expect(sync.status == .upToDate(asOf: harness.now))
        #expect(try routeNames(sync) == ["Monday", "Tuesday"])
        #expect(harness.files.readMembership().membership == sync.membership)
        #expect(sync.membership?.engineState == Data([1]))
    }

    /// Joined is said when the membership is written, not when the routes arrive.
    @Test func joiningDoesNotWaitForTheFirstRead() async throws {
        let harness = try Harness()
        defer { harness.finish() }
        harness.engine.fetches = [.events(Self.fullRead())]
        harness.engine.holdsFetch = true
        let sync = harness.sync()
        sync.received(Self.invite())
        #expect(await sync.join() == .joined)
        #expect(harness.files.readMembership().membership?.zone == Self.zone)
        #expect(sync.status == .reading)
        await until { harness.engine.isHolding }
        #expect(sync.status == .reading)
        harness.engine.holdsFetch = false
        harness.engine.release()
        await until { sync.status == .upToDate(asOf: harness.now) }
    }

    /// A second device, or a reinstall.
    @Test func anAcceptedInviteJoinsWithoutAccepting() async throws {
        let harness = try Harness()
        defer { harness.finish() }
        harness.engine.fetches = [.events(Self.fullRead())]
        let sync = harness.sync()
        sync.received(Self.invite(status: .accepted))
        #expect(await sync.join() == .joined)
        await sync.refresh()
        #expect(harness.engine.accepts.isEmpty)
        #expect(sync.status == .upToDate(asOf: harness.now))
    }

    @Test(arguments: [(CrewAcceptAnswer.refused, CrewHelperSync.JoinOutcome.notAccepted, false),
                      (.noAccount, .needsICloud, false), (.couldNotReach, .couldNotReach, true)])
    func aFailedAcceptStoresNothing(_ answer: CrewAcceptAnswer, _ outcome: CrewHelperSync.JoinOutcome,
                                    keepsInvite: Bool) async throws {
        let harness = try Harness()
        defer { harness.finish() }
        harness.engine.acceptAnswer = answer
        let sync = harness.sync()
        sync.received(Self.invite())
        #expect(await sync.join() == outcome)
        #expect(sync.status == .notAMember)
        #expect(!harness.hasFolderContent)
        #expect((sync.invite != nil) == keepsInvite)
    }

    @Test func invitesThatCantBeUsedAskICloudNothing() async throws {
        let harness = try Harness()
        defer { harness.finish() }
        let sync = harness.sync()
        sync.received(Self.invite(status: .accepted, isOwner: true))
        #expect(await sync.join() == .ownLink)
        sync.received(Self.invite(container: "iCloud.example.other"))
        #expect(await sync.join() == .refused(.otherContainer))
        #expect(harness.enginesMade == 0)
        #expect(!harness.hasFolderContent)
    }

    @Test(arguments: [CrewInvite.Status.removed, .unknown])
    func anInviteTakenBackIsNotAccepted(_ status: CrewInvite.Status) async throws {
        let harness = try Harness()
        defer { harness.finish() }
        let sync = harness.sync()
        sync.received(Self.invite(status: status))
        #expect(await sync.join() == .notAccepted)
        #expect(harness.engine.accepts.isEmpty)
        #expect(!harness.hasFolderContent)
    }

    @Test func signedOutOfICloudAcceptsNothing() async throws {
        let harness = try Harness()
        defer { harness.finish() }
        harness.engine.account = .none
        let sync = harness.sync()
        sync.received(Self.invite())
        #expect(await sync.join() == .needsICloud)
        #expect(harness.engine.accepts.isEmpty)
        #expect(!harness.hasFolderContent)
    }

    @Test func theSameCrewAgainIsNothingToDo() async throws {
        let harness = try Harness()
        defer { harness.finish() }
        let sync = try await harness.joined()
        sync.received(Self.invite(status: .accepted))
        #expect(await sync.join() == .alreadyOn)
        #expect(harness.engine.accepts.count == 1)
        await sync.refresh()
        #expect(try routeNames(sync) == ["Monday", "Tuesday"])
    }

    /// Removed and invited again before this phone heard: a new invitation.
    @Test func theSameCrewInvitedAgainIsAcceptedAndReadFromNothing() async throws {
        let harness = try Harness()
        defer { harness.finish() }
        let sync = try await harness.joined()
        harness.engine.fetches = [.events(Self.fullRead([(Self.routeID, "Monday north")]))]
        sync.received(Self.invite())
        #expect(await sync.join() == .joined)
        #expect(harness.engine.accepts.count == 2)
        await sync.refresh()
        #expect(harness.engine.startedWith.last == .some(nil))
        #expect(try routeNames(sync) == ["Monday north"])
    }

    /// The owner erased everything and started another business in the same zone.
    @Test func invitedAgainByADifferentBusinessReadsTheNewOne() async throws {
        let harness = try Harness()
        defer { harness.finish() }
        let sync = try await harness.joined()
        harness.engine.fetches = [.events([
            Self.fetched([Self.business("ffffffffffffffffffffffffffffffff"), Self.route(UUID(), "New")]), Self.ended])]
        sync.received(Self.invite())
        #expect(await sync.join() == .joined)
        await sync.refresh()
        #expect(try routeNames(sync) == ["New"])
        #expect(sync.status == .upToDate(asOf: harness.now))
    }

    @Test func aSecondCrewIsRefusedWhileTheFirstIsThere() async throws {
        let harness = try Harness()
        defer { harness.finish() }
        let sync = try await harness.joined()
        sync.start()
        for look in [CrewHelperLook.there, .couldNotAsk] {
            harness.engine.look = look
            sync.received(Self.invite(zone: Self.otherZone))
            #expect(await sync.join() == .onAnotherCrew(companyName: "Pat's Lawn & Snow"))
        }
        #expect(harness.engine.accepts.count == 1)
        #expect(sync.membership?.zone == Self.zone)
        #expect(harness.files.hasStore)
    }

    @Test func aSecondCrewIsJoinedWhenTheFirstHasEnded() async throws {
        let harness = try Harness()
        defer { harness.finish() }
        let sync = try await harness.joined()
        sync.start()
        await sync.refresh()
        harness.engine.look = .notThere
        harness.engine.fetches = [.events([])]
        sync.received(Self.invite(zone: Self.otherZone, title: "Acme Grounds crew"))
        // The first crew's ending is said first; nothing is accepted yet.
        let ending = CrewHelperSync.Ending(companyName: "Pat's Lawn & Snow", reason: .ended)
        #expect(await sync.join() == .otherCrewEnded(ending))
        #expect(sync.status == .ended(ending))
        #expect(harness.engine.accepts.count == 1)
        #expect(sync.invite != nil)
        #expect(await sync.join() == .joined)
        #expect(sync.membership?.zone == Self.otherZone)
        #expect(sync.membership?.companyName == "Acme Grounds")
        await sync.refresh()
        #expect(try routeNames(sync).isEmpty)
    }

    /// Erased while iCloud was still accepting: nothing comes back.
    @Test func erasingDuringAJoinLeavesNothing() async throws {
        let harness = try Harness()
        defer { harness.finish() }
        harness.engine.holdsAccept = true
        let sync = harness.sync()
        sync.received(Self.invite())
        let join = Task { await sync.join() }
        await until { harness.engine.isHolding }
        try sync.eraseAll()
        harness.engine.release()
        #expect(await join.value == .unavailable)
        #expect(sync.status == .notAMember)
        #expect(!FileManager.default.fileExists(atPath: harness.files.root.path))
    }

    // MARK: "Not read yet" is not "empty"

    @Test func aFirstReadThatFailsIsUnread() async throws {
        let harness = try Harness()
        defer { harness.finish() }
        harness.engine.fetches = [.fails(.couldNotReach)]
        let sync = harness.sync()
        sync.received(Self.invite())
        #expect(await sync.join() == .joined)
        await sync.refresh()
        #expect(sync.status == .unread(.couldNotReach))
        #expect(sync.membership?.firstFetchDone == false)
        harness.engine.fetches = [.events(Self.fullRead([]))]
        await sync.refresh()
        #expect(sync.status == .upToDate(asOf: harness.now))
        #expect(try routeNames(sync).isEmpty)
    }

    /// A fetch that returns without iCloud having read the zone (not in the
    /// shared database yet) is not a crew with no routes.
    @Test func aFetchThatNeverReadTheZoneIsNotEmpty() async throws {
        let harness = try Harness()
        defer { harness.finish() }
        harness.engine.fetches = [.events([])]
        let sync = harness.sync()
        sync.received(Self.invite())
        #expect(await sync.join() == .joined)
        await sync.refresh()
        #expect(sync.status == .unread(.notReadYet))
        #expect(sync.membership?.firstFetchDone == false)
    }

    @Test func aLaterReadThatFailsKeepsTheRoutesAndSaysHowOld() async throws {
        let harness = try Harness()
        defer { harness.finish() }
        let sync = try await harness.joined()
        let read = harness.now
        harness.now = read.addingTimeInterval(3_600)
        harness.engine.fetches = [.fails(.couldNotReach)]
        sync.start()
        await sync.refresh()
        #expect(sync.status == .stale(asOf: read, .couldNotReach))
        #expect(try routeNames(sync) == ["Monday", "Tuesday"])
        // Trying again doesn't call the old copy up to date meanwhile.
        harness.engine.holdsFetch = true
        let again = Task { await sync.refresh() }
        await until { harness.engine.isHolding }
        #expect(sync.status == .stale(asOf: read, .couldNotReach))
        harness.engine.holdsFetch = false
        harness.engine.fetches = [.events([])]
        harness.engine.release()
        await again.value
        #expect(sync.status == .upToDate(asOf: harness.now))
    }

    /// The app was ended after the last record and before iCloud's "ended".
    @Test func aReadCutShortByARelaunchBeginsAgain() async throws {
        let harness = try Harness()
        defer { harness.finish() }
        let sync = try await harness.joined {
            $0.firstFetchDone = false
            $0.fullFetch = CrewFullFetch()
        }
        harness.engine.fetches = [.events([]), .events(Self.fullRead([(Self.routeID, "Monday")]))]
        sync.start()
        await sync.refresh()
        #expect(harness.engine.startedWith.suffix(2) == [Data([7]), nil])
        #expect(sync.status == .upToDate(asOf: harness.now))
        #expect(try routeNames(sync) == ["Monday"])
    }

    @Test func aCopyThatCantBeOpenedIsNotReadPast() async throws {
        let harness = try Harness()
        defer { harness.finish() }
        let sync = try await harness.joined()
        let starts = harness.engine.startedWith.count
        harness.storeFails = true
        sync.start()
        await sync.refresh()
        #expect(harness.engine.startedWith.count == starts)
        #expect(sync.status == .stale(asOf: harness.now, .couldNotStore))
    }

    // MARK: Reading

    @Test func theStateSurvivesARelaunch() async throws {
        let harness = try Harness()
        defer { harness.finish() }
        let sync = try await harness.joined()
        #expect(sync.membership == nil)
        sync.start()
        // At once, so a push that woke the app finds the engine.
        #expect(harness.engine.isRunning)
        #expect(harness.engine.startedWith.last == Data([7]))
        #expect(harness.engine.startedZones.last == Self.zone)
        await sync.refresh()
        #expect(try routeNames(sync) == ["Monday", "Tuesday"])
        #expect(harness.engine.looks.isEmpty)
    }

    @Test func aPushedChangeIsKept() async throws {
        let harness = try Harness()
        defer { harness.finish() }
        let sync = try await harness.joined()
        sync.start()
        await sync.refresh()
        let revision = sync.copyRevision
        sync.handle(Self.fetched([Self.route(Self.routeID, "Monday south")]))
        sync.handle(Self.ended)
        #expect(try routeNames(sync) == ["Monday south", "Tuesday"])
        #expect(sync.copyRevision > revision)
        sync.handle(Self.fetched([], deleted: [CrewRecordType.route.name(Self.routeID.uuidString)]))
        #expect(try routeNames(sync) == ["Tuesday"])
    }

    /// In the shared database every owner's zone is called PlowRCrew.
    @Test func anotherOwnersZoneIsIgnored() async throws {
        let harness = try Harness()
        defer { harness.finish() }
        let sync = try await harness.joined()
        sync.start()
        await sync.refresh()
        let before = sync.membership
        sync.handle(Self.fetched([Self.route(UUID(), "Not mine")],
                                 deleted: [CrewRecordType.route.name(Self.routeID.uuidString)], in: Self.otherZone))
        sync.handle(.zoneDeleted(Self.otherZone))
        sync.handle(.zoneFetchEnded(Self.otherZone, problem: .zoneNotThere))
        #expect(try routeNames(sync) == ["Monday", "Tuesday"])
        #expect(sync.membership == before)
    }

    @Test func aShareRecordIsNoCrewRecord() async throws {
        let harness = try Harness()
        defer { harness.finish() }
        let sync = try await harness.joined()
        sync.start()
        await sync.refresh()
        let share = CKShare(recordZoneID: Self.zone.zoneID)
        sync.handle(.fetched(records: [share], deletions: []))
        #expect(try routeNames(sync) == ["Monday", "Tuesday"])
    }

    @Test func anotherBusinesssZoneWaitsThenIsReadAgain() async throws {
        let harness = try Harness()
        defer { harness.finish() }
        let sync = try await harness.joined()
        sync.start()
        await sync.refresh()
        let read = harness.now
        harness.now = read.addingTimeInterval(3_600)
        sync.handle(Self.fetched([Self.business("ffffffffffffffffffffffffffffffff"), Self.route(UUID(), "Theirs")]))
        sync.handle(Self.ended)
        // As old as it was: nothing of that fetch was kept.
        #expect(sync.status == .stale(asOf: read, .otherBusiness))
        #expect(try routeNames(sync) == ["Monday", "Tuesday"])
        harness.engine.fetches = [.events(Self.fullRead([(Self.routeID, "Monday")]))]
        sync.handle(Self.fetched([Self.business()]))
        await sync.refresh()
        #expect(harness.engine.startedWith.last == .some(nil))
        #expect(try routeNames(sync) == ["Monday"])
        #expect(sync.status == .upToDate(asOf: harness.now))
    }

    /// PlowR ended before the second read: the next launch still does it.
    @Test func aBusinessThatReturnsIsReadAgainAfterARelaunch() async throws {
        let harness = try Harness()
        defer { harness.finish() }
        let sync = try await harness.joined { $0.otherBusinessSeen = true }
        sync.start()
        harness.engine.holdsFetch = true
        await until { harness.engine.isHolding }
        sync.handle(Self.fetched([Self.business()]))
        let kept = try #require(harness.files.readMembership().membership)
        #expect(kept.engineState == nil)
        #expect(kept.fullFetch != nil)
        harness.engine.holdsFetch = false
        harness.engine.release()
        await sync.refresh()
    }

    @Test func aRecordForANewerPlowRIsReadAgainAfterAnUpdate() async throws {
        let harness = try Harness()
        defer { harness.finish() }
        var newer = Self.route(UUID(), "Newer")
        newer.fields["format"] = .whole(99)
        let sync = try await harness.joined()
        sync.start()
        await sync.refresh()
        sync.handle(Self.fetched([newer]))
        #expect(sync.status == .needsUpdate)
        let starts = harness.engine.startedWith.count
        let same = harness.sync()
        same.start()
        await same.refresh()
        #expect(same.status == .needsUpdate)
        #expect(harness.engine.startedWith.dropFirst(starts) == [Data([7])])
        harness.engine.fetches = [.events(Self.fullRead())]
        let updated = harness.sync(version: "2.3.0")
        updated.start()
        await updated.refresh()
        #expect(harness.engine.startedWith.last == .some(nil))
        #expect(updated.status == .upToDate(asOf: harness.now))
    }

    // MARK: Check before wiping

    @Test func aDeletionThatIsNotThereEnds() async throws {
        let harness = try Harness()
        defer { harness.finish() }
        let sync = try await harness.joined()
        sync.start()
        await sync.refresh()
        harness.engine.look = .notThere
        harness.engine.holdsLook = true
        sync.handle(.zoneDeleted(Self.zone))
        // Hearing it ends nothing by itself.
        #expect(harness.files.hasStore)
        #expect(sync.membership != nil)
        await until { harness.engine.isHolding }
        #expect(sync.isChecking)
        harness.engine.release()
        await until { sync.status == .ended(.init(companyName: "Pat's Lawn & Snow", reason: .ended)) }
        #expect(!sync.isChecking)
        #expect(!harness.hasFolderContent)
        #expect(sync.container == nil)
        #expect(!harness.engine.isRunning)
        sync.dismissEnding()
        #expect(sync.status == .notAMember)
    }

    /// iCloud tells every fresh engine of the old deletion: one start from
    /// nothing, one clean read, and the copy kept.
    @Test func anOldDeletionDoesNotLoop() async throws {
        let harness = try Harness()
        defer { harness.finish() }
        let sync = try await harness.joined()
        sync.start()
        await sync.refresh()
        let starts = harness.engine.startedWith.count
        harness.engine.toldAFreshEngine = [.zoneDeleted(Self.zone)]
        harness.engine.fetches = [.events(Self.fullRead([(Self.routeID, "Monday")]))]
        sync.handle(.zoneDeleted(Self.zone))
        await sync.refresh()
        #expect(harness.engine.startedWith.dropFirst(starts) == [nil])
        #expect(harness.engine.looks.count == 1)
        #expect(try routeNames(sync) == ["Monday"])
        #expect(sync.status == .upToDate(asOf: harness.now))
        #expect(sync.membership?.zoneCheck == nil)
        // A deletion after a clean read is a new one.
        harness.engine.look = .notThere
        sync.handle(.zoneDeleted(Self.zone))
        await until { sync.membership == nil }
    }

    /// The same, for someone invited again: the first read hears the deletion.
    @Test func joiningAgainSurvivesAnOldDeletion() async throws {
        let harness = try Harness()
        defer { harness.finish() }
        harness.engine.toldAFreshEngine = [.zoneDeleted(Self.zone)]
        harness.engine.fetches = [.events(Self.fullRead())]
        let sync = harness.sync()
        sync.received(Self.invite())
        #expect(await sync.join() == .joined)
        await sync.refresh()
        #expect(sync.status == .upToDate(asOf: harness.now))
        #expect(harness.engine.startedWith == [nil, nil])
        #expect(harness.engine.looks.count == 1)
    }

    @Test func aCheckThatCantBeAskedWipesNothingAndIsAskedAgain() async throws {
        let harness = try Harness()
        defer { harness.finish() }
        let sync = try await harness.joined()
        sync.start()
        await sync.refresh()
        harness.engine.look = .couldNotAsk
        sync.handle(.zoneDeleted(Self.zone))
        await sync.refresh()
        #expect(sync.status == .stale(asOf: harness.now, .couldNotReach))
        #expect(!sync.isChecking)
        #expect(try routeNames(sync) == ["Monday", "Tuesday"])
        // Kept over a relaunch: the engine won't tell of it again.
        harness.engine.look = .notThere
        let reopened = harness.sync()
        reopened.start()
        await reopened.refresh()
        #expect(reopened.status == .ended(.init(companyName: "Pat's Lawn & Snow", reason: .ended)))
    }

    @Test func aFetchThatSaysNotThereIsChecked() async throws {
        let harness = try Harness()
        defer { harness.finish() }
        let sync = try await harness.joined()
        harness.engine.fetches = [.fails(.zoneNotThere)]
        harness.engine.look = .notThere
        sync.start()
        await sync.refresh()
        #expect(harness.engine.looks == [Self.zone])
        #expect(sync.status == .ended(.init(companyName: "Pat's Lawn & Snow", reason: .ended)))
    }

    /// Any other failure ends nothing and asks nothing.
    @Test func anUnknownFailureIsNotAnEnding() async throws {
        let harness = try Harness()
        defer { harness.finish() }
        let sync = try await harness.joined()
        harness.engine.fetches = [.fails(.other(code: 10))]
        harness.engine.look = .notThere
        sync.start()
        await sync.refresh()
        #expect(harness.engine.looks.isEmpty)
        #expect(sync.status == .stale(asOf: harness.now, .iCloud(code: 10)))
    }

    /// iCloud keeps saying both "not there" and "there": bounded, and kept.
    @Test func aContradictionStartsOverOnce() async throws {
        let harness = try Harness()
        defer { harness.finish() }
        let sync = try await harness.joined()
        harness.engine.fetches = [.fails(.zoneNotThere)]
        sync.start()
        await sync.refresh()
        await sync.refresh()
        #expect(harness.engine.startedWith.filter { $0 == nil }.count == 2, "one to join, one after the check")
        #expect(try routeNames(sync) == ["Monday", "Tuesday"])
    }

    @Test func onlyThreeCodesMeanNotThere() {
        for code in [CKError.Code.zoneNotFound, .userDeletedZone, .unknownItem] {
            #expect(CrewFetchProblem(CKError(code), zoneID: nil) == .zoneNotThere)
        }
        #expect(CrewFetchProblem(CKError(.permissionFailure), zoneID: nil)
            == .other(code: CKError.Code.permissionFailure.rawValue))
        #expect(CrewFetchProblem(CKError(.networkFailure), zoneID: nil) == .couldNotReach)
        #expect(CrewFetchProblem(CKError(.notAuthenticated), zoneID: nil) == .notSignedIn)
        // The zone's own error, inside a partial failure; another zone's isn't it.
        let id = Self.zone.zoneID
        let partial = CKError(.partialFailure, userInfo: [CKPartialErrorsByItemIDKey: [id: CKError(.zoneNotFound)]])
        #expect(CrewFetchProblem(partial, zoneID: id) == .zoneNotThere)
        #expect(!CrewFetchProblem.saysNotThere(partial, zoneID: Self.otherZone.zoneID))
    }

    // MARK: Leaving

    @Test func leavingAsksICloudFirstThenWipes() async throws {
        let harness = try Harness()
        defer { harness.finish() }
        let sync = try await harness.joined()
        sync.start()
        await sync.refresh()
        #expect(await sync.leave() == .left)
        #expect(harness.engine.leaves == [Self.zone])
        #expect(sync.status == .ended(.init(companyName: "Pat's Lawn & Snow", reason: .left)))
        #expect(!harness.hasFolderContent)
    }

    @Test func leavingWithNoAnswerIsNotLeft() async throws {
        let harness = try Harness()
        defer { harness.finish() }
        let sync = try await harness.joined()
        sync.start()
        await sync.refresh()
        harness.engine.leaveAnswer = .couldNotAsk
        #expect(await sync.leave() == .notLeft)
        #expect(sync.status == .upToDate(asOf: harness.now))
        #expect(try routeNames(sync) == ["Monday", "Tuesday"])
        // The unanswered leave may have gone through late: "not there" now
        // is taken as their own leaving, not the owner's doing.
        harness.engine.leaveAnswer = .notThere
        #expect(await sync.leave() == .left)
        #expect(sync.status == .ended(.init(companyName: "Pat's Lawn & Snow", reason: .left)))
        #expect(!harness.hasFolderContent)
    }

    // MARK: The iCloud account

    @Test func signingOutRemovesTheCopyAtOnce() async throws {
        let harness = try Harness()
        defer { harness.finish() }
        let sync = try await harness.joined()
        sync.start()
        await sync.refresh()
        harness.engine.account = .none
        sync.handle(.signedOut)
        #expect(!harness.files.hasStore)
        #expect(sync.status == .needsICloud)
        let kept = try #require(harness.files.readMembership().membership)
        #expect(kept.accountChanged)
        #expect(kept.engineState == nil)
        #expect(!harness.engine.isRunning)
        await sync.refresh()
        #expect(harness.engine.looks.isEmpty)
        // The same account again: checked, then read from nothing.
        harness.engine.account = .available
        harness.engine.fetches = [.events(Self.fullRead())]
        sync.appBecameActive()
        await sync.refresh()
        #expect(harness.engine.looks.count == 1)
        #expect(sync.status == .upToDate(asOf: harness.now))
        #expect(sync.membership?.accountChanged == false)
        #expect(try routeNames(sync) == ["Monday", "Tuesday"])
    }

    @Test func anotherAccountEndsInItsOwnWords() async throws {
        let harness = try Harness()
        defer { harness.finish() }
        let sync = try await harness.joined()
        sync.start()
        await sync.refresh()
        harness.engine.look = .notThere
        sync.handle(.switchedAccounts)
        #expect(!harness.files.hasStore)
        await sync.refresh()
        #expect(sync.status == .ended(.init(companyName: "Pat's Lawn & Snow", reason: .accountChanged)))
        #expect(!harness.hasFolderContent)
    }

    /// Every fresh engine says "signed in": nothing has changed.
    @Test func signedInByItselfChangesNothing() async throws {
        let harness = try Harness()
        defer { harness.finish() }
        let sync = try await harness.joined()
        sync.start()
        await sync.refresh()
        let before = sync.membership
        let fetches = harness.engine.fetchCount
        sync.handle(.signedIn)
        #expect(sync.membership == before)
        #expect(harness.engine.fetchCount == fetches)
    }

    /// Each fresh engine says "signed in", and iCloud never shows the zone:
    /// one read asks for no other.
    @Test func signingInAgainDoesNotReadWithoutEnd() async throws {
        let harness = try Harness()
        defer { harness.finish() }
        let sync = try await harness.joined()
        sync.start()
        await sync.refresh()
        harness.engine.account = .none
        sync.handle(.signedOut)
        await sync.refresh()
        harness.engine.account = .available
        harness.engine.toldAFreshEngine = [.signedIn, .stateUpdate(Data([2]))]
        harness.engine.fetches = [.events([])]
        for _ in 0..<2 { await sync.refresh() }
        let fetches = harness.engine.fetchCount
        try await Task.sleep(for: .milliseconds(100))
        #expect(harness.engine.fetchCount == fetches)
        #expect(sync.status == .unread(.notReadYet))
    }

    /// Not the same as signed out: the routes stay, and so does an invite.
    @Test func iCloudThatCantSayKeepsTheRoutesAndTheInvite() async throws {
        let harness = try Harness()
        defer { harness.finish() }
        let sync = try await harness.joined()
        harness.engine.account = .couldNotSay
        sync.start()
        await sync.refresh()
        #expect(sync.status == .stale(asOf: harness.now, .couldNotReach))
        #expect(try routeNames(sync) == ["Monday", "Tuesday"])
        let other = try Harness()
        defer { other.finish() }
        other.engine.account = .couldNotSay
        let joining = other.sync()
        joining.received(Self.invite())
        #expect(await joining.join() == .couldNotReach)
        #expect(joining.invite != nil)
    }

    // MARK: When this phone fails

    /// What wasn't kept must be read again: the engine's state stays behind it.
    @Test func recordsThatCouldntBeKeptAreReadAgain() async throws {
        let harness = try Harness()
        defer { harness.finish() }
        let sync = try await harness.joined()
        sync.start()
        await sync.refresh()
        let fetches = harness.engine.fetchCount
        harness.writesFail = true
        sync.handle(Self.fetched([Self.route(Self.routeID, "Monday south")]))
        sync.handle(Self.ended)
        sync.handle(.stateUpdate(Data([9])))
        #expect(harness.files.readMembership().membership?.engineState != Data([9]))
        #expect(sync.status == .stale(asOf: harness.now, .couldNotStore))
        // Not at once, or a full disk would keep the phone reading.
        try await Task.sleep(for: .milliseconds(50))
        #expect(harness.engine.fetchCount == fetches)
        harness.writesFail = false
        harness.engine.fetches = [.events(Self.fullRead([(Self.routeID, "Monday south")]))]
        await sync.refresh()
        #expect(harness.engine.startedWith.last == .some(nil))
        #expect(try routeNames(sync) == ["Monday south"])
        #expect(sync.status == .upToDate(asOf: harness.now))
    }

    @Test func aReadCopyWhoseStoreIsGoneIsNotEmpty() async throws {
        let harness = try Harness()
        defer { harness.finish() }
        let sync = try await harness.joined()
        try harness.files.removeStore()
        harness.engine.fetches = [.events([])]
        sync.start()
        await sync.refresh()
        #expect(sync.status == .unread(.notReadYet))
        #expect(harness.engine.startedWith.last == .some(nil))
    }

    @Test func aHalfReadCopyWhoseStoreIsGoneIsReadFromNothing() async throws {
        let harness = try Harness()
        defer { harness.finish() }
        let sync = try await harness.joined {
            $0.firstFetchDone = false
            $0.lastGoodFetchAt = nil
            $0.fullFetch = CrewFullFetch(brought: ["route-gone"])
        }
        try harness.files.removeStore()
        harness.engine.fetches = [.events(Self.fullRead())]
        sync.start()
        #expect(harness.engine.startedWith.last == .some(nil))
        await sync.refresh()
        #expect(try routeNames(sync) == ["Monday", "Tuesday"])
    }

    @Test func aPreviousAccountsCopyLeftBehindGoesAtLaunch() async throws {
        let harness = try Harness()
        defer { harness.finish() }
        let sync = try await harness.joined { $0 = $0.signedOut() }
        #expect(harness.files.hasStore)
        harness.engine.account = .none
        sync.start()
        #expect(!harness.files.hasStore)
        await sync.refresh()
        #expect(sync.status == .needsICloud)
    }

    /// Invited again, then no signal: the old routes, and nothing that says
    /// the owner's Pro ended.
    @Test func invitedAgainWithNoSignalKeepsTheOwnersPro() async throws {
        let harness = try Harness()
        defer { harness.finish() }
        let sync = try await harness.joined()
        harness.engine.fetches = [.fails(.couldNotReach)]
        sync.received(Self.invite())
        #expect(await sync.join() == .joined)
        await sync.refresh()
        #expect(sync.status == .stale(asOf: harness.now, .couldNotReach))
        #expect(sync.membership?.crewActive == true)
    }

    @Test func aStateTheEngineCantUseReplacesTheCopy() async throws {
        let harness = try Harness()
        defer { harness.finish() }
        let sync = try await harness.joined()
        harness.engine.takesState = false
        harness.engine.fetches = [.events(Self.fullRead([(Self.routeID, "Monday")]))]
        sync.start()
        await sync.refresh()
        #expect(try routeNames(sync) == ["Monday"])
    }

    /// Files that can't be removed: said so, and tried again.
    final class StuckFiles: FileManager, @unchecked Sendable {
        var isStuck = false
        override func removeItem(at url: URL) throws {
            if isStuck { throw CocoaError(.fileWriteNoPermission) }
            try super.removeItem(at: url)
        }
    }

    @Test func aCopyThatCantBeRemovedIsNotCalledLeft() async throws {
        let harness = try Harness()
        defer { harness.finish() }
        let stuck = StuckFiles()
        harness.files.fileManager = stuck
        let sync = try await harness.joined()
        sync.start()
        await sync.refresh()
        stuck.isStuck = true
        #expect(await sync.leave() == .couldNotRemove)
        #expect(sync.membership != nil)
        // iCloud hasn't said who they are yet: still the one who left.
        #expect(sync.membership?.memberID.isEmpty == true)
        let pending = CrewEnding(companyName: "Pat's Lawn & Snow", reason: .left)
        #expect(sync.status == .endingPending(pending, isFull: false))
        #expect(CrewEndingCopy.pendingTitle(pending) == "You left Pat's Lawn & Snow's crew")
        #expect(sync.membership?.hasLeft == true)
        stuck.isStuck = false
        harness.engine.look = .notThere
        await sync.refresh()
        // They left: never "the owner removed you".
        #expect(sync.status == .ended(.init(companyName: "Pat's Lawn & Snow", reason: .left)))
        #expect(CrewEndingCopy.title(try #require(sync.ending)) == "You left Pat's Lawn & Snow's crew")
        #expect(!harness.hasFolderContent)
    }

    /// The natural next tap after "the copy is still here".
    @Test func leavingAgainAfterAFailedWipeIsStillLeft() async throws {
        let harness = try Harness()
        defer { harness.finish() }
        let stuck = StuckFiles()
        harness.files.fileManager = stuck
        let sync = try await harness.joined()
        sync.start()
        await sync.refresh()
        stuck.isStuck = true
        #expect(await sync.leave() == .couldNotRemove)
        stuck.isStuck = false
        harness.engine.leaveAnswer = .notThere
        #expect(await sync.leave() == .left)
        #expect(!harness.hasFolderContent)
        #expect(sync.status == .ended(.init(companyName: "Pat's Lawn & Snow", reason: .left)))
    }

    /// Back on the crew (joined from another device): a later ending is the owner's.
    @Test func aCleanReadForgetsALeaveThatDidntTake() async throws {
        let harness = try Harness()
        defer { harness.finish() }
        let sync = try await harness.joined {
            $0.hasLeft = true
            $0.zoneCheck = .owed
        }
        harness.engine.fetches = [.events(Self.fullRead())]
        sync.start()
        await sync.refresh()
        #expect(sync.membership?.hasLeft == false)
        harness.engine.look = .notThere
        sync.handle(.zoneDeleted(Self.zone))
        await until { sync.membership == nil }
        #expect(sync.status == .ended(.init(companyName: "Pat's Lawn & Snow", reason: .ended)))
    }

    // MARK: One engine at a time

    /// After "there", the next engine waits for the last to end; an erase
    /// during that wait leaves nothing.
    @Test func aStartFromNothingWaitsForTheLastEngine() async throws {
        let harness = try Harness()
        defer { harness.finish() }
        let sync = try await harness.joined()
        sync.start()
        await sync.refresh()
        let starts = harness.engine.startedWith.count
        harness.engine.holdsStop = true
        sync.handle(.zoneDeleted(Self.zone))
        await until { harness.engine.isHolding }
        #expect(harness.engine.startedWith.count == starts)
        #expect(!harness.engine.isRunning)
        try sync.eraseAll()
        harness.engine.holdsStop = false
        harness.engine.release()
        try await Task.sleep(for: .milliseconds(50))
        #expect(harness.engine.startedWith.count == starts)
        #expect(!FileManager.default.fileExists(atPath: harness.files.root.path))
    }

    @Test func joiningAgainWaitsForTheLastEngine() async throws {
        let harness = try Harness()
        defer { harness.finish() }
        let sync = try await harness.joined()
        sync.start()
        await sync.refresh()
        let starts = harness.engine.startedWith.count
        harness.engine.fetches = [.events(Self.fullRead())]
        harness.engine.holdsStop = true
        sync.received(Self.invite())
        #expect(await sync.join() == .joined)
        await until { harness.engine.isHolding }
        #expect(harness.engine.startedWith.count == starts)
        harness.engine.holdsStop = false
        harness.engine.release()
        await sync.refresh()
        #expect(harness.engine.startedWith.count == starts + 1)
        #expect(sync.status == .upToDate(asOf: harness.now))
    }

    @Test func turningTheSwitchOffDuringAReadStopsIt() async throws {
        let harness = try Harness()
        defer { harness.finish() }
        let sync = try await harness.joined { $0.zoneCheck = .owed }
        harness.engine.holdsLook = true
        sync.start()
        await until { harness.engine.isHolding }
        harness.defaults.set(false, forKey: CrewFeature.switchKey)
        sync.switchChanged()
        #expect(sync.membership == nil)
        #expect(sync.container == nil)
        harness.engine.holdsLook = false
        harness.engine.release()
        let fetches = harness.engine.fetchCount
        try await Task.sleep(for: .milliseconds(50))
        #expect(!harness.engine.isRunning)
        #expect(harness.engine.fetchCount == fetches)
        // On again: the copy is still here.
        #expect(harness.files.hasStore)
        harness.defaults.set(true, forKey: CrewFeature.switchKey)
        harness.engine.fetches = [.events(Self.fullRead())]
        sync.switchChanged()
        await sync.refresh()
        #expect(try routeNames(sync) == ["Monday", "Tuesday"])
    }

    // MARK: Kept apart from a business

    /// The whole of it, join to leave, beside a business on the same phone.
    @Test func theBusinessesStoreIsNeverTouched() async throws {
        let harness = try Harness()
        defer { harness.finish() }
        let schema = Schema(PlowRApp.models)
        let own = try ModelContainer(for: schema, configurations: ModelConfiguration(
            schema: schema, isStoredInMemoryOnly: true, cloudKitDatabase: .none))
        own.mainContext.autosaveEnabled = false
        own.mainContext.insert(PlowRoute(name: "My own", operatorID: "me"))
        try own.mainContext.save()
        let sync = try await harness.joined()
        sync.start()
        await sync.refresh()
        let crew = try #require(sync.container)
        #expect(Set(crew.schema.entities.map(\.name)) == ["PlowRoute", "RouteStop", "ServiceItem"])
        let rows = try crew.mainContext.fetch(FetchDescriptor<PlowRoute>())
        #expect(rows.count == 2)
        #expect(rows.allSatisfy { $0.operatorID.hasPrefix("crew:") })
        #expect(await sync.leave() == .left)
        #expect(try own.mainContext.fetch(FetchDescriptor<PlowRoute>()).map(\.name) == ["My own"])
    }

    // MARK: Delete Account & Data

    /// Erased while a read was under way: it writes nothing back.
    @Test func erasingDuringAReadLeavesNothing() async throws {
        let harness = try Harness()
        defer { harness.finish() }
        let sync = try await harness.joined()
        harness.engine.fetches = [.events(Self.fullRead())]
        harness.engine.holdsFetch = true
        sync.start()
        let read = Task { await sync.refresh() }
        await until { harness.engine.isHolding }
        try CrewErasers(owner: NoOwnerState(), helper: sync).eraseLocalState()
        #expect(!harness.engine.isRunning)
        harness.engine.release()
        await read.value
        #expect(sync.status == .notAMember)
        #expect(sync.container == nil)
        #expect(!FileManager.default.fileExists(atPath: harness.files.root.path))
    }

    private struct NoOwnerState: CrewErasing {
        func deleteZone() async throws {}
        func eraseLocalState() throws {}
    }
}
