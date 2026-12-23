import CloudKit
import Foundation
import SwiftData
import Testing
@testable import PlowR

/// Crew mode's Settings and endings on a helper's phone: the ended and
/// left messages (`ended.json`), the role going back, switching between the
/// business and the crew, the helper's Leave Crew & Delete, a leave owed
/// (`leave-owed.json`), the waits that end, and the words. Everything runs
/// on `FakeCrewHelperEngine`: no iCloud.
@MainActor
struct CrewHelperSettingsTests {
    typealias Harness = CrewHelperSyncTests.Harness
    static let zone = CrewHelperSyncTests.zone
    static let otherZone = CrewHelperSyncTests.otherZone
    static let company = "Pat's Lawn & Snow"

    /// Waits, at most a few seconds, for something asked for elsewhere.
    private func until(_ what: () -> Bool) async {
        for _ in 0..<2_000 where !what() { try? await Task.sleep(for: .milliseconds(2)) }
        #expect(what())
    }

    /// Brings the app to the front until `what` holds. A leave owed is tried
    /// once per pass, and coming to the front during a pass starts nothing,
    /// so one call right after a pass's last answer can land before the pass
    /// has ended and be dropped.
    private func frontUntil(_ sync: CrewHelperSync, _ what: () -> Bool) async {
        for _ in 0..<2_000 where !what() {
            sync.appBecameActive()
            try? await Task.sleep(for: .milliseconds(2))
        }
        #expect(what())
    }

    /// A joined phone in crew mode, read and running.
    private func onCrew(_ harness: Harness) async throws -> CrewHelperSync {
        let sync = try await harness.joined()
        harness.defaults.set(UserRole.crew, forKey: UserRole.key)
        sync.start()
        await sync.refresh()
        return sync
    }

    /// Every file left in the helper's folder.
    private func folder(_ harness: Harness) -> [String] {
        ((try? FileManager.default.contentsOfDirectory(atPath: harness.files.root.path)) ?? []).sorted()
    }

    // MARK: Ended

    /// Records, as each file goes, what was already gone.
    final class OrderSpy: FileManager, @unchecked Sendable {
        var files: CrewHelperFiles?
        weak var engine: FakeCrewHelperEngine?
        private(set) var engineRanAtStoreRemoval: Bool?
        private(set) var endedThereAtMembershipRemoval: Bool?
        private(set) var storeThereAtMembershipRemoval: Bool?

        override func removeItem(at url: URL) throws {
            if let files {
                if url == files.storeFile { engineRanAtStoreRemoval = MainActor.assumeIsolated { engine?.isRunning } }
                if url == files.membershipFile {
                    endedThereAtMembershipRemoval = fileExists(atPath: files.endedFile.path)
                    storeThereAtMembershipRemoval = fileExists(atPath: files.storeFile.path)
                }
            }
            try super.removeItem(at: url)
        }
    }

    /// Stop, the store, `ended.json`, the membership, the role; nothing of
    /// the business.
    @Test func anEndingWipesInOrderAndGoesBackToTheBusiness() async throws {
        let harness = try Harness()
        defer { harness.finish() }
        let spy = OrderSpy()
        harness.files.fileManager = spy
        spy.files = harness.files
        spy.engine = harness.engine
        let sync = try await onCrew(harness)
        harness.engine.look = .notThere
        sync.handle(.zoneDeleted(Self.zone))
        await until { sync.membership == nil }
        #expect(spy.engineRanAtStoreRemoval == false)
        #expect(spy.endedThereAtMembershipRemoval == true)
        #expect(spy.storeThereAtMembershipRemoval == false)
        #expect(folder(harness) == [CrewHelperFiles.endedName])
        #expect(harness.defaults.string(forKey: UserRole.key) == UserRole.business)
        #expect(sync.ending == CrewEnding(companyName: Self.company, reason: .ended))
    }

    /// Heard just before the app closed: said at the next launch, once.
    @Test func theEndedMessageIsSaidOnceEvenAfterARelaunch() async throws {
        let harness = try Harness()
        defer { harness.finish() }
        let sync = try await onCrew(harness)
        harness.engine.look = .notThere
        sync.handle(.zoneDeleted(Self.zone))
        await until { sync.ending != nil }
        let relaunched = harness.sync()
        relaunched.start()
        #expect(relaunched.ending == CrewEnding(companyName: Self.company, reason: .ended))
        #expect(relaunched.status == .ended(CrewEnding(companyName: Self.company, reason: .ended)))
        relaunched.dismissEnding()
        #expect(!FileManager.default.fileExists(atPath: harness.files.endedFile.path))
        let again = harness.sync()
        again.start()
        #expect(again.ending == nil)
        #expect(again.status == .notAMember)
    }

    /// The person's own leaving is said in their words, and kept too.
    @Test func leavingIsSaidAsLeftAndAnEndedLeaveAsEnded() async throws {
        let harness = try Harness()
        defer { harness.finish() }
        let sync = try await onCrew(harness)
        #expect(await sync.leave() == .left)
        #expect(harness.files.readEnding() == CrewEnding(companyName: Self.company, reason: .left))
        #expect(harness.defaults.string(forKey: UserRole.key) == UserRole.business)

        let other = try Harness()
        defer { other.finish() }
        let removed = try await onCrew(other)
        other.engine.leaveAnswer = .notThere
        #expect(await removed.leave() == .hadEnded)
        #expect(other.files.readEnding() == CrewEnding(companyName: Self.company, reason: .ended))
        #expect(folder(other) == [CrewHelperFiles.endedName])
    }

    /// No answer from iCloud: still on the crew, nothing wiped, crew mode kept.
    @Test func leavingWithNoAnswerWipesNothingAndKeepsCrewMode() async throws {
        let harness = try Harness()
        defer { harness.finish() }
        let sync = try await onCrew(harness)
        harness.engine.leaveAnswer = .couldNotAsk
        #expect(await sync.leave() == .notLeft)
        #expect(harness.files.hasStore)
        #expect(harness.files.readEnding() == nil)
        #expect(harness.files.readLeavesOwed().isEmpty)
        #expect(harness.defaults.string(forKey: UserRole.key) == UserRole.crew)
        #expect(CrewLeaveResult.make(.notLeft, status: .notAMember).title(company: Self.company) == "Couldn't reach iCloud")
        #expect(CrewLeaveResult.make(.notLeft, status: .notAMember).text(company: Self.company)
            == "You have not left Pat's Lawn & Snow's crew. Check your connection, then try again.")
    }

    /// Joined again before the message was seen: it isn't said after.
    @Test func joiningAgainEndsAnOldEnding() async throws {
        let harness = try Harness()
        defer { harness.finish() }
        let sync = try await onCrew(harness)
        #expect(await sync.leave() == .left)
        harness.engine.fetches = [.events(CrewHelperSyncTests.fullRead())]
        sync.received(CrewHelperSyncTests.invite(status: .accepted))
        #expect(await sync.join() == .joined)
        #expect(sync.ending == nil)
        #expect(harness.files.readEnding() == nil)
    }

    // MARK: The helper's Leave Crew & Delete

    @Test func leaveCrewAndDeleteLeavesThenWipesEverything() async throws {
        let harness = try Harness()
        defer { harness.finish() }
        let sync = try await onCrew(harness)
        #expect(await sync.leaveAndDelete() == .done)
        #expect(harness.engine.leaves == [Self.zone])
        #expect(!FileManager.default.fileExists(atPath: harness.files.root.path))
        #expect(harness.defaults.string(forKey: UserRole.key) == UserRole.business)
        #expect(sync.status == .notAMember)
        #expect(sync.notice == nil)
        #expect(sync.ending == nil)
    }

    /// No iCloud: the copy still goes, and the leave is owed, holding the
    /// zone's identity and nothing else.
    @Test func leaveCrewAndDeleteWithNoICloudWipesAndOwesTheLeave() async throws {
        let harness = try Harness()
        defer { harness.finish() }
        let sync = try await onCrew(harness)
        harness.engine.leaveAnswer = .couldNotAsk
        #expect(await sync.leaveAndDelete() == .leaveOwed)
        #expect(folder(harness) == [CrewHelperFiles.leaveOwedName])
        let data = try Data(contentsOf: harness.files.leaveOwedFile)
        let json = try #require(try JSONSerialization.jsonObject(with: data) as? [[String: Any]])
        #expect(json.count == 1)
        #expect(Set(json.first?.keys ?? [:].keys) == ["name", "ownerName", "otherAccount"])
        #expect(harness.files.readLeavesOwed() == [CrewOwedLeave(Self.zone)])
        #expect(sync.notice == .leaveOwed(companyName: Self.company))
        #expect(harness.defaults.string(forKey: UserRole.key) == UserRole.business)
    }

    // MARK: A leave owed

    private func owe(_ harness: Harness) throws {
        try harness.files.saveLeaveOwed(Self.zone)
    }

    /// At launch, with nothing else of crew asked: "left" clears it.
    @Test func anOwedLeaveIsRetriedAtLaunchAndClearedByLeft() async throws {
        let harness = try Harness()
        defer { harness.finish() }
        try owe(harness)
        let sync = harness.sync()
        sync.start()
        await until { harness.files.readLeavesOwed().isEmpty }
        #expect(harness.engine.leaves == [Self.zone])
        #expect(harness.engine.fetchCount == 0)
        #expect(harness.engine.startedWith.isEmpty)
        #expect(sync.status == .notAMember)
    }

    @Test func anOwedLeaveIsClearedByNotThere() async throws {
        let harness = try Harness()
        defer { harness.finish() }
        try owe(harness)
        harness.engine.leaveAnswer = .notThere
        harness.sync().appBecameActive()
        await until { harness.files.readLeavesOwed().isEmpty }
        #expect(harness.engine.leaves == [Self.zone])
    }

    /// Still no answer: kept, and tried again each time the app comes back.
    @Test func anOwedLeaveWithNoAnswerStaysAndIsTriedAgain() async throws {
        let harness = try Harness()
        defer { harness.finish() }
        try owe(harness)
        harness.engine.leaveAnswer = .couldNotAsk
        let sync = harness.sync()
        sync.start()
        await until { harness.engine.leaves.count == 1 }
        try await Task.sleep(for: .milliseconds(50))
        #expect(harness.files.readLeavesOwed() == [CrewOwedLeave(Self.zone)])
        harness.engine.leaveAnswer = .left
        await frontUntil(sync) { harness.files.readLeavesOwed().isEmpty }
        #expect(harness.engine.leaves.count == 2)
    }

    /// Back on the same crew: the owed leave would take them off again.
    @Test func joiningTheSameCrewAgainClearsAnOwedLeave() async throws {
        let harness = try Harness()
        defer { harness.finish() }
        try owe(harness)
        harness.engine.fetches = [.events(CrewHelperSyncTests.fullRead())]
        let sync = harness.sync()
        sync.received(CrewHelperSyncTests.invite())
        #expect(await sync.join() == .joined)
        #expect(harness.files.readLeavesOwed().isEmpty)
        sync.appBecameActive()
        await sync.refresh()
        #expect(harness.engine.leaves.isEmpty)
        // Another crew's owed leave stays.
        let other = try Harness()
        defer { other.finish() }
        try other.files.saveLeaveOwed(Self.otherZone)
        other.engine.leaveAnswer = .couldNotAsk
        let joining = other.sync()
        joining.received(CrewHelperSyncTests.invite())
        #expect(await joining.join() == .joined)
        #expect(other.files.readLeavesOwed() == [CrewOwedLeave(Self.otherZone)])
    }

    /// Back by the same link while a leave of that crew is owed: the leave
    /// isn't tried (it would take them off again), and Join clears it.
    @Test func anOwedLeaveIsNotTriedWhileItsInviteWaits() async throws {
        let harness = try Harness()
        defer { harness.finish() }
        try owe(harness)
        let sync = harness.sync()
        #expect(sync.received(CrewHelperSyncTests.invite(status: .accepted)))
        sync.appBecameActive()
        sync.start()
        try await Task.sleep(for: .milliseconds(50))
        harness.engine.fetches = [.events(CrewHelperSyncTests.fullRead())]
        #expect(await sync.join() == .joined)
        #expect(harness.engine.leaves.isEmpty)
        #expect(harness.files.readLeavesOwed().isEmpty)
        await sync.refresh()
        #expect(sync.membership != nil)
        #expect(harness.engine.leaves.isEmpty)
    }

    /// The link tapped while the owed leave was being asked, and it went
    /// through: the invite's "accepted" is out of date, so Join accepts again.
    @Test func anInviteReadBeforeAnOwedLeaveWentThroughIsAcceptedAgain() async throws {
        let harness = try Harness()
        defer { harness.finish() }
        try owe(harness)
        harness.engine.holdsLeave = true
        let sync = harness.sync()
        sync.start()
        await until { harness.engine.isHolding }
        #expect(sync.received(CrewHelperSyncTests.invite(status: .accepted)))
        harness.engine.holdsLeave = false
        harness.engine.release()
        harness.engine.fetches = [.events(CrewHelperSyncTests.fullRead())]
        #expect(await sync.join() == .joined)
        #expect(harness.engine.leaves == [Self.zone])
        #expect(harness.engine.accepts.count == 1, "accepted again after leaving")
        #expect(harness.files.readLeavesOwed().isEmpty)
    }

    /// Two crews owed: each is tried, and each answer clears only its own.
    @Test func everyOwedLeaveIsKeptAndTriedOnItsOwn() async throws {
        let harness = try Harness()
        defer { harness.finish() }
        try harness.files.saveLeaveOwed(Self.zone)
        try harness.files.saveLeaveOwed(Self.otherZone)
        try harness.files.saveLeaveOwed(Self.zone)
        #expect(harness.files.readLeavesOwed() == [CrewOwedLeave(Self.zone), CrewOwedLeave(Self.otherZone)])
        harness.engine.leaveAnswers = [Self.otherZone: .couldNotAsk]
        let sync = harness.sync()
        sync.start()
        await until { harness.engine.leaves.count == 2 }
        await until { harness.files.readLeavesOwed() == [CrewOwedLeave(Self.otherZone)] }
        harness.engine.leaveAnswers = [:]
        await frontUntil(sync) { harness.files.readLeavesOwed().isEmpty }
        #expect(harness.engine.leaves == [Self.zone, Self.otherZone, Self.otherZone])
    }

    /// The first shape of the file, one crew alone, still reads.
    @Test func aSingleOwedLeaveFileStillReads() throws {
        let harness = try Harness()
        defer { harness.finish() }
        try FileManager.default.createDirectory(at: harness.files.root, withIntermediateDirectories: true)
        try JSONEncoder().encode(Self.zone).write(to: harness.files.leaveOwedFile)
        #expect(harness.files.readLeavesOwed() == [CrewOwedLeave(Self.zone)])
    }

    // MARK: A leave owed by another Apple Account

    /// iCloud's notice that the account changed: every leave owed is marked
    /// as the other account's, never tried, and not taken as done by "not
    /// there" (which the new account would hear).
    @Test func anAccountChangeMarksTheOwedLeaveAndItIsNeverTried() async throws {
        let harness = try Harness()
        defer { harness.finish() }
        try owe(harness)
        harness.engine.leaveAnswer = .couldNotAsk
        let sync = harness.sync()
        sync.start()
        await until { harness.engine.leaves.count == 1 }
        harness.notices.post(name: .CKAccountChanged, object: nil)
        await until { harness.files.readLeavesOwed() == [CrewOwedLeave(Self.zone, otherAccount: true)] }
        harness.engine.leaveAnswer = .notThere
        // Asked for well past the first pass's end, so a try isn't merely
        // dropped for arriving during it.
        for _ in 0..<50 {
            sync.appBecameActive()
            sync.start()
            try await Task.sleep(for: .milliseconds(4))
        }
        #expect(harness.engine.leaves.count == 1)
        #expect(harness.files.readLeavesOwed() == [CrewOwedLeave(Self.zone, otherAccount: true)])
        // The helper's own delete can't clear it either.
        #expect(await sync.leaveAndDelete() == .notAMember)
        #expect(harness.files.readLeavesOwed() == [CrewOwedLeave(Self.zone, otherAccount: true)])
    }

    /// With a crew read, the engine's account change marks it too.
    @Test func theEnginesAccountChangeMarksTheOwedLeave() async throws {
        let harness = try Harness()
        defer { harness.finish() }
        let sync = try await onCrew(harness)
        try harness.files.saveLeaveOwed(Self.otherZone)
        sync.handle(.switchedAccounts)
        #expect(harness.files.readLeavesOwed() == [CrewOwedLeave(Self.otherZone, otherAccount: true)])
    }

    /// Joining that crew again clears another account's leave; so does
    /// Delete Everything, which can't ask for it.
    @Test func anotherAccountsLeaveIsClearedByRejoiningOrDeleteEverything() async throws {
        let harness = try Harness()
        defer { harness.finish() }
        try harness.files.saveLeavesOwed([CrewOwedLeave(Self.zone, otherAccount: true)])
        harness.engine.fetches = [.events(CrewHelperSyncTests.fullRead())]
        let sync = harness.sync()
        sync.received(CrewHelperSyncTests.invite())
        #expect(await sync.join() == .joined)
        #expect(harness.files.readLeavesOwed().isEmpty)

        let other = try Harness()
        defer { other.finish() }
        try other.files.saveLeavesOwed([CrewOwedLeave(Self.zone, otherAccount: true)])
        try await other.sync().leaveCrew()
        #expect(other.engine.leaves.isEmpty)
        #expect(other.files.readLeavesOwed().isEmpty)
    }

    // MARK: Left, whatever came after

    /// iCloud said "left" but the copy couldn't be wiped: when the crew
    /// later reads as gone, it is because they left.
    @Test func leftButNotWipedStillEndsAsLeft() async throws {
        let harness = try Harness()
        defer { harness.finish() }
        let failing = FailingRemoval()
        harness.files.fileManager = failing
        let sync = try await onCrew(harness)
        failing.store = harness.files.storeFile
        #expect(await sync.leave() == .couldNotRemove)
        #expect(harness.files.readMembership().membership?.hasLeft == true)
        failing.store = nil
        harness.engine.look = .notThere
        sync.handle(.zoneDeleted(Self.zone))
        sync.appBecameActive()
        await until { sync.ending != nil }
        #expect(sync.ending?.reason == .left)
    }

    /// A leave that timed out may still go through: if the crew then reads
    /// as gone, it says they left, not that the owner removed them.
    @Test func aLeaveThatTimedOutThenGoneEndsAsLeft() async throws {
        let harness = try Harness()
        defer { harness.finish() }
        harness.timeout = .milliseconds(100)
        let sync = try await onCrew(harness)
        harness.engine.holdsLeave = true
        #expect(await sync.leave() == .notLeft)
        harness.engine.holdsLeave = false
        harness.engine.release()
        #expect(harness.files.readMembership().membership?.hasLeft == true)
        harness.engine.look = .notThere
        sync.handle(.zoneDeleted(Self.zone))
        await until { sync.ending != nil }
        #expect(sync.ending?.reason == .left)
    }

    /// Leave Crew & Delete: "left", and the wipe failed: still marked left.
    @Test func leaveAndDeleteMarksLeftBeforeTheWipe() async throws {
        let harness = try Harness()
        defer { harness.finish() }
        let failing = FailingRemoval()
        harness.files.fileManager = failing
        let sync = try await onCrew(harness)
        failing.store = harness.files.storeFile
        #expect(await sync.leaveAndDelete() == .couldNotRemove)
        #expect(harness.files.readMembership().membership?.hasLeft == true)
    }

    /// Removing the store fails, as a full or locked disk can.
    final class FailingRemoval: FileManager, @unchecked Sendable {
        var store: URL?
        override func removeItem(at url: URL) throws {
            if let store, url == store || url == store.deletingLastPathComponent() { throw CocoaError(.fileWriteNoPermission) }
            try super.removeItem(at: url)
        }
    }

    /// Never under tests or in the offline demo; with crew sharing off,
    /// only where a Debug build allows it (never a release build).
    @Test func anOwedLeaveIsRetriedOnlyWhereICloudMayBeAsked() async throws {
        let skipping = try Harness()
        defer { skipping.finish() }
        try owe(skipping)
        skipping.skipsCloudKit = true
        skipping.sync().start()
        try await Task.sleep(for: .milliseconds(50))
        #expect(skipping.engine.leaves.isEmpty)
        #expect(skipping.enginesMade == 0)

        let releaseLike = try Harness(available: false)
        defer { releaseLike.finish() }
        try owe(releaseLike)
        releaseLike.leavesWithSwitchOff = false
        releaseLike.sync().start()
        try await Task.sleep(for: .milliseconds(50))
        #expect(releaseLike.enginesMade == 0)

        let debugOff = try Harness(available: false)
        defer { debugOff.finish() }
        try owe(debugOff)
        debugOff.sync().start()
        await until { debugOff.files.readLeavesOwed().isEmpty }
        #expect(debugOff.engine.leaves == [Self.zone])
    }

    // MARK: Nothing waits for ever

    @Test func aReadThatNeverAnswersEnds() async throws {
        let harness = try Harness()
        defer { harness.finish() }
        harness.timeout = .milliseconds(100)
        let sync = try await harness.joined()
        harness.engine.holdsFetch = true
        sync.start()
        await sync.refresh()
        #expect(!sync.isReading)
        #expect(sync.status == .stale(asOf: harness.now, .couldNotReach))
        #expect(!harness.engine.isRunning, "the engine whose read hung is stopped")
        harness.engine.release()
        // The next read starts it again from its saved state.
        harness.engine.holdsFetch = false
        await sync.refresh()
        #expect(harness.engine.isRunning)
        #expect(sync.status == .upToDate(asOf: harness.now))
    }

    @Test func aLeaveThatNeverAnswersIsNotLeft() async throws {
        let harness = try Harness()
        defer { harness.finish() }
        harness.timeout = .milliseconds(100)
        let sync = try await harness.joined()
        sync.start()
        await sync.refresh()
        harness.engine.holdsLeave = true
        #expect(await sync.leave() == .notLeft)
        #expect(harness.files.hasStore)
        harness.engine.release()
    }

    /// A check and an account question that hang end as "couldn't ask".
    @Test func aCheckThatNeverAnswersWipesNothing() async throws {
        let harness = try Harness()
        defer { harness.finish() }
        harness.timeout = .milliseconds(100)
        let sync = try await harness.joined()
        sync.start()
        await sync.refresh()
        harness.engine.holdsLook = true
        sync.handle(.zoneDeleted(Self.zone))
        await until { harness.engine.isHolding }
        await until { !sync.isChecking }
        await sync.refresh()
        #expect(sync.membership != nil)
        #expect(harness.files.hasStore)
        harness.engine.release()
    }

    /// A stopped engine that never says it has ended isn't waited on for ever.
    @Test func aStopThatNeverEndsIsNotWaitedOnForEver() async throws {
        let harness = try Harness()
        defer { harness.finish() }
        harness.stopTimeout = .milliseconds(100)
        let sync = try await harness.joined()
        sync.start()
        await sync.refresh()
        harness.engine.holdsStop = true
        harness.engine.fetches = [.events(CrewHelperSyncTests.fullRead())]
        sync.handle(.zoneDeleted(Self.zone))
        await sync.refresh()
        #expect(harness.engine.stopWaits >= 1)
        #expect(sync.status == .upToDate(asOf: harness.now))
        harness.engine.release()
    }

    // MARK: Switching

    @Test func switchingToCrewIsRefusedWhileABusinessRouteRuns() {
        #expect(CrewRoleSwitch.toCrew(onCrew: true, businessRouteRunning: false) == .switched(to: UserRole.crew))
        #expect(CrewRoleSwitch.toCrew(onCrew: true, businessRouteRunning: true) == .finishRouteFirst)
        #expect(CrewRoleSwitch.toCrew(onCrew: false, businessRouteRunning: false) == .cantOpenCrew)
        #expect(CrewRoleSwitch.toBusiness(crewRouteRunning: false) == .switched(to: UserRole.business))
        #expect(CrewRoleSwitch.toBusiness(crewRouteRunning: true) == .finishRouteFirst)
        // Each refusal says its own reason.
        #expect(CrewRoleSwitch.refusal(.finishRouteFirst) == "Finish or end your route first.")
        #expect(CrewRoleSwitch.refusal(.cantOpenCrew) == CrewModeCopy.storeProblem(company: nil))
        #expect(CrewRoleSwitch.refusal(.switched(to: UserRole.crew)) == nil)
    }

    /// Records being told the role changed, in place of the weather refresh.
    final class Listener: RoleChangeListener {
        var told = 0
        func roleChanged() { told += 1 }
    }

    /// A sign-in kept nowhere.
    struct NoSavedSignIn: SavedSignIn {
        func save(_ userID: String) {}
        func load() -> String? { nil }
        func delete() {}
    }

    /// The app's one hook on the stored role runs this: every switch, either
    /// way, plans the business's reminders for the new role (they go in crew
    /// mode and come back in the business), tells the weather, and looks up
    /// import pins; a role written again unchanged runs nothing.
    @Test func everySwitchRunsTheBusinesssWorkAgain() async throws {
        let container = try ModelContainer(for: Schema(PlowRApp.models),
                                           configurations: ModelConfiguration(isStoredInMemoryOnly: true,
                                                                              cloudKitDatabase: .none))
        let context = container.mainContext
        context.autosaveEnabled = false
        let client = Client(name: "Pat", phone: "", address: "", operatorID: "op")
        let invoice = Proposal(operatorID: "op", client: client)
        invoice.invoiceNumber = "INV-1"
        invoice.invoiceDueDate = Date().addingTimeInterval(-10 * 86_400)
        invoice.invoiceSentAt = Date().addingTimeInterval(-17 * 86_400)
        context.insert(client)
        context.insert(invoice)
        try context.save()
        let center = FakeNotificationCenter(pending: [])
        let reminders = AppNotifications()
        reminders.use(context: context, center: center)
        let auth = AuthManager(saved: NoSavedSignIn())
        auth.signIn(userID: "op", fullName: nil)
        let weather = Listener()
        var pins = 0
        let work = RoleChangeWork(auth: auth, reminders: reminders, weather: weather, importPins: { pins += 1 })

        work.roleChanged(from: "", to: UserRole.business)
        await reminders.finished()
        #expect(center.pending.isEmpty, "no role to the business is no change: nothing ran")
        #expect(weather.told == 0 && pins == 0)

        reminders.rebuild(for: auth, role: UserRole.business)
        await reminders.finished()
        #expect(!center.pending.isEmpty)
        work.roleChanged(from: UserRole.business, to: UserRole.crew)
        await reminders.finished()
        #expect(center.pending.isEmpty, "into crew mode: the business's reminders go")
        #expect(weather.told == 1 && pins == 1)
        work.roleChanged(from: UserRole.crew, to: UserRole.business)
        await reminders.finished()
        #expect(!center.pending.isEmpty, "back in the business: they come back")
        #expect(weather.told == 2 && pins == 2)
        work.roleChanged(from: UserRole.crew, to: UserRole.crew)
        #expect(weather.told == 2 && pins == 2)
        #expect(WeatherRefresh.owner(role: UserRole.crew, signedInID: "op") == nil)
        #expect(WeatherRefresh.owner(role: UserRole.business, signedInID: "op") == "op")
    }

    // MARK: Settings' status line

    @Test func theStatusLineSaysCheckingOnlyWhileChecking() {
        let asOf = Date(timeIntervalSince1970: 10_000)
        #expect(CrewSettingsStatus.make(status: .upToDate(asOf: asOf), isChecking: true, crewActive: true) == .checking)
        #expect(CrewSettingsStatus.make(status: .upToDate(asOf: asOf), isChecking: false, crewActive: true)
            == .upToDate(asOf))
        #expect(CrewSettingsStatus.make(status: .stale(asOf: asOf, .couldNotReach), isChecking: false, crewActive: false)
            == .couldNotCheck)
        #expect(CrewSettingsStatus.make(status: .upToDate(asOf: asOf), isChecking: false, crewActive: false) == .lapsed)
        #expect(CrewSettingsStatus.make(status: .reading, isChecking: false, crewActive: true) == .none)
        #expect(CrewSettingsStatus.checking.text(company: nil) == "Checking…")
        #expect(CrewSettingsStatus.couldNotCheck.text(company: nil) == "Couldn't check for changes")
        #expect(CrewSettingsStatus.lapsed.text(company: "Pat")
            == "Pat's PlowR Pro has ended. You can still see the routes.")
    }

    /// A real sync: the line follows a check under way.
    @Test func aRealCheckShowsCheckingThenTheTime() async throws {
        let harness = try Harness()
        defer { harness.finish() }
        let sync = try await onCrew(harness)
        harness.engine.holdsLook = true
        sync.handle(.zoneDeleted(Self.zone))
        await until { harness.engine.isHolding }
        #expect(CrewSettingsStatus.make(status: sync.status, isChecking: sync.isChecking, crewActive: true) == .checking)
        harness.engine.release()
        await until { !sync.isChecking }
    }

    // MARK: The words

    /// Leaving puts the person back to invited on the owner's list: the
    /// words say the same link brings them back, and never that leaving
    /// takes them off that list or needs a new invite.
    @Test func leavingSaysTheSameLinkBringsThemBack() {
        let question = CrewSettingsCopy.leaveText(company: "Pat")
        let left = CrewEndingCopy.text(CrewEnding(companyName: "Pat", reason: .left))
        let delete = CrewSettingsCopy.deleteLines(company: "Pat", businessSignedIn: false).joined(separator: " ")
        for text in [question, left, delete] {
            #expect(text.contains("You can come back with the same invite link until Pat removes you from their crew."))
            #expect(!text.contains("invite you again"))
            #expect(!text.lowercased().contains("list"))
        }
        #expect(CrewSettingsCopy.leaveTitle(company: "Pat") == "Leave Pat's crew?")
        #expect(CrewEndingCopy.title(CrewEnding(companyName: "Pat", reason: .left)) == "You left Pat's crew")
    }

    /// No "your name stays" (not promised); the business line only with one.
    @Test func theHelpersDeleteScreenSaysWhatItDoes() {
        let alone = CrewSettingsCopy.deleteLines(company: "Pat", businessSignedIn: false)
        let withBusiness = CrewSettingsCopy.deleteLines(company: "Pat", businessSignedIn: true)
        #expect(alone.first == "This takes you off Pat's crew and deletes their routes from this phone.")
        #expect(!(alone + withBusiness).joined().contains("name stays"))
        #expect(!alone.contains(CrewSettingsCopy.ownBusinessNotDeleted))
        #expect(withBusiness.last == "Your own business is not deleted. To delete it, switch to My Business first.")
    }

    /// The Apple Account message, the switch row's footer, and
    /// the request link in crew mode.
    @Test func theTenAWordsAreAsDecided() {
        let account = CrewEnding(companyName: "Pat", reason: .accountChanged)
        #expect(CrewEndingCopy.title(account) == "Pat's routes are off this phone")
        #expect(CrewEndingCopy.text(account)
            == "The Apple Account on this phone is not on Pat's crew. If you changed accounts, sign in to iCloud with the one that joined, then tap the invite link again. That account may still be on Pat's crew: to leave it, do the same, then choose Leave Crew.")
        let ended = CrewEnding(companyName: "Pat", reason: .ended)
        #expect(CrewEndingCopy.title(ended) == "You're no longer on Pat's crew")
        #expect(CrewEndingCopy.text(ended) == "Pat removed you or stopped sharing. Their routes are off this phone.")
        #expect(CrewSettingsCopy.crewRoutesRow(company: "Pat") == "Pat's Crew Routes")
        #expect(CrewSettingsCopy.crewRoutesFooter(company: "Pat")
            == "Your own reminders, Siri shortcuts, and weather alerts are paused while you're looking at Pat's routes.")
        #expect(CrewSettingsCopy.requestTitle == "Switch to Your Business First")
        #expect(CrewSettingsCopy.requestText
            == "This request is for your own business. Switch to My Business in Settings, then tap the link again.")
        #expect(CrewSettingsCopy.backToCrew(company: "Pat") == "Back to Pat's Crew")
        #expect(CrewSettingsCopy.backToCrew(company: "") == "Back to Your Crew")
        #expect(CrewEndingCopy.title(CrewEnding(companyName: "", reason: .accountChanged))
            == "This business's routes are off this phone")
    }

    /// Business mode on a crew: both delete choices say what they do to it.
    @Test func theBusinesssDeleteChoicesNameTheCrew() {
        #expect(DeleteDataCopy.deleteEverythingLines(crewZoneKnown: false, helperCrew: "Pat")
            .contains("You also leave Pat's crew, and their routes come off this phone."))
        #expect(DeleteDataCopy.removeLines(syncOff: false, helperCrew: "Pat")
            .contains("Pat's routes come off this device too. You stay on their crew; tap your invite link to get them back."))
        #expect(!DeleteDataCopy.deleteEverythingLines(crewZoneKnown: false).joined().contains("crew"))
        #expect(!DeleteDataCopy.removeLines(syncOff: false).joined().contains("crew"))
        #expect(DeleteDataCopy.deleteEverythingConfirmation(crewZoneKnown: false, helperCrew: "Pat")
            .hasSuffix("You also leave Pat's crew, and their routes come off this phone."))
    }

    @Test func noPriceOrPlanWordInTheSettingsCopy() {
        let all = [CrewSettingsCopy.leaveText(company: "Pat"), CrewSettingsCopy.crewRoutesFooter(company: "Pat"),
                   CrewNoticeCopy.text(.leaveOwed(companyName: "Pat")) ?? "", CrewNoticeCopy.text(.couldNotRemove(companyName: "Pat")) ?? "",
                   CrewSettingsCopy.switchToBusiness, CrewSettingsCopy.useForOwnBusiness]
            + CrewSettingsCopy.deleteLines(company: "Pat", businessSignedIn: true)
        for text in all {
            for word in ["price", "$", "invoice", "payment", "subscription", "customer", "plow "] {
                #expect(!text.lowercased().contains(word), "\(word) in \(text)")
            }
        }
    }
}
