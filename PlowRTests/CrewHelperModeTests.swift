import Foundation
import SwiftData
import Testing
@testable import PlowR

/// Crew mode on a helper's phone: the join window's steps (`CrewJoinFlow`,
/// `CrewJoinModel`), the "Update PlowR" gate, the role and its fallback
/// (`CrewModeGate`), the Routes screen's states (`CrewRoutesScreen`), and
/// their words. Everything runs on `FakeCrewHelperEngine`: no iCloud.
@MainActor
struct CrewHelperModeTests {
    typealias Harness = CrewHelperSyncTests.Harness
    static let zone = CrewHelperSyncTests.zone
    static let otherZone = CrewHelperSyncTests.otherZone

    static func invite(zone: CrewZoneIdentity = zone, status: CrewInvite.Status = .pending, isOwner: Bool = false,
                       container: String = CrewSync.containerID,
                       title: String = "Pat's Lawn & Snow crew") -> CrewInvite {
        CrewHelperSyncTests.invite(zone: zone, status: status, isOwner: isOwner, container: container, title: title)
    }

    /// A join window's model over `sync`, recording the role it sets.
    @MainActor
    final class Window {
        var role: String?
        var routeRunning = false
        var closed = 0
        let model: CrewJoinModel

        init(_ invite: CrewInvite, sync: CrewHelperSync, business: Bool = false) {
            var setRole: (String) -> Void = { _ in }
            var running: () -> Bool = { false }
            model = CrewJoinModel(invite: invite, sync: sync, businessSignedIn: business,
                                  businessRouteRunning: { running() }, setRole: { setRole($0) })
            setRole = { [unowned self] in self.role = $0 }
            running = { [unowned self] in self.routeRunning }
            model.onClose = { [unowned self] in self.closed += 1 }
        }
    }

    /// Waits, at most a few seconds, for something asked for elsewhere.
    private func until(_ what: () -> Bool) async {
        for _ in 0..<2_000 where !what() { try? await Task.sleep(for: .milliseconds(2)) }
        #expect(what())
    }

    private func hasMembership(_ harness: Harness) -> Bool {
        FileManager.default.fileExists(atPath: harness.files.membershipFile.path)
    }

    // MARK: The gate: an invite where crew sharing is off

    @Test func withCrewOffAnInviteAsksForTheUpdateAlertOnceAndTakesNothing() {
        var asked = 0, taken = 0
        CrewInvites.arrived(isAvailable: false, askToUpdate: { asked += 1 }, take: { taken += 1 })
        #expect(asked == 1)
        #expect(taken == 0)
    }

    @Test func aTakenInviteWaitsIsHeldAndPrefersItsWindow() throws {
        let harness = try Harness()
        defer { harness.finish() }
        let sync = harness.sync()
        var preferred = 0
        let held = CrewHeldInvite(Self.invite(), metadata: nil)
        CrewInvites.take(Self.invite(), held: held, into: sync, prefer: { preferred += 1 })
        #expect(sync.invite == Self.invite())
        #expect(sync.held === held)
        #expect(preferred == 1)
        sync.dropInvite()
        #expect(sync.held == nil)
    }

    @Test func anInviteTheSyncDoesNotKeepIsNotHeld() throws {
        let harness = try Harness(available: false)
        defer { harness.finish() }
        let sync = harness.sync()
        var preferred = 0
        CrewInvites.take(Self.invite(), held: CrewHeldInvite(Self.invite(), metadata: nil), into: sync,
                         prefer: { preferred += 1 })
        #expect(sync.invite == nil)
        #expect(sync.held == nil)
        #expect(preferred == 0)
    }

    // MARK: The window's queue

    @Test func theUpdateAlertShowsOnceHoweverOftenItIsAsked() {
        var queue = CrewWindowQueue()
        queue.askToUpdate()
        queue.askToUpdate()
        #expect(queue.next(waiting: nil, joining: false) == .showUpdateAlert)
        queue.askToUpdate()
        #expect(queue.next(waiting: nil, joining: false) == .nothing)
        queue.finished()
        #expect(queue.next(waiting: nil, joining: false) == .nothing)
        #expect(!queue.updateOwed)
    }

    @Test func theUpdateAlertIsOwedAgainOnlyAfterItCloses() {
        var queue = CrewWindowQueue()
        queue.askToUpdate()
        _ = queue.next(waiting: nil, joining: false)
        queue.finished()
        queue.askToUpdate()
        #expect(queue.next(waiting: nil, joining: false) == .showUpdateAlert)
    }

    @Test func aDifferentInviteReplacesTheJoinScreenUnlessJoining() {
        let first = Self.invite(), second = Self.invite(zone: Self.otherZone)
        var queue = CrewWindowQueue()
        #expect(queue.next(waiting: first, joining: false) == .showJoin(first))
        #expect(queue.next(waiting: first, joining: false) == .nothing)
        #expect(queue.next(waiting: nil, joining: false) == .nothing)
        #expect(queue.next(waiting: second, joining: true) == .nothing)
        #expect(queue.next(waiting: second, joining: false) == .replace)
        queue.finished()
        #expect(queue.next(waiting: second, joining: false) == .showJoin(second))
    }

    // MARK: Join acts only on the invite shown

    @Test func joinNeverAcceptsAnInviteOtherThanTheOneShown() async throws {
        let harness = try Harness()
        defer { harness.finish() }
        let sync = harness.sync()
        let shown = Self.invite(), tappedSince = Self.invite(zone: Self.otherZone, title: "Cedar Works crew")
        sync.received(shown)
        let window = Window(shown, sync: sync)
        sync.received(tappedSince)
        await window.model.join(.join)
        #expect(harness.engine.accepts.isEmpty)
        #expect(window.role == nil)
        #expect(sync.membership == nil)
        // The invite tapped since still waits for its own screen.
        #expect(sync.invite == tappedSince)
        #expect(await sync.lookBeforeJoin(shown) == .unavailable)
    }

    @Test func aLinkTappedWhileJoinWaitsDoesNotTakeWhatItAcceptsWith() async throws {
        let harness = try Harness()
        defer { harness.finish() }
        let sync = harness.sync()
        let shown = Self.invite(), tappedSince = Self.invite(zone: Self.otherZone, title: "Cedar Works crew")
        harness.engine.needsHeld = true
        sync.received(shown, held: CrewHeldInvite(shown, metadata: nil))
        let window = Window(shown, sync: sync)
        harness.engine.holdsAccount = true
        let joining = Task { await window.model.join(.join) }
        await until { harness.engine.isHolding }
        harness.engine.holdsAccount = false
        sync.received(tappedSince, held: CrewHeldInvite(tappedSince, metadata: nil))
        harness.engine.release()
        await joining.value
        #expect(harness.engine.accepts == [shown])
        #expect(window.model.step != .message(.refused))
        #expect(window.role == UserRole.crew)
        #expect(sync.membership?.zone == Self.zone)
    }

    @Test func aMembershipEndedWhileCheckingAsksAndAcceptsNothing() async throws {
        let harness = try Harness()
        defer { harness.finish() }
        let joined = try await harness.joined()
        joined.start()
        await joined.refresh()
        let other = Self.invite(zone: Self.otherZone)
        joined.received(other)
        let window = Window(other, sync: joined)
        #expect(window.model.step == .checking)
        harness.engine.look = .notThere
        joined.handle(.zoneDeleted(Self.zone))
        await until { joined.membership == nil }
        let accepts = harness.engine.accepts.count
        await window.model.begin()
        #expect(window.model.step == .asking)
        #expect(harness.engine.accepts.count == accepts)
        #expect(window.role == nil)
    }

    @Test func withCrewOnAnInviteIsTakenAndNoUpdateIsAsked() {
        var asked = 0, taken = 0
        CrewInvites.arrived(isAvailable: true, askToUpdate: { asked += 1 }, take: { taken += 1 })
        #expect(asked == 0)
        #expect(taken == 1)
    }

    @Test func withCrewOffTheSyncKeepsNothingAndMakesNoEngine() async throws {
        let harness = try Harness(available: false)
        defer { harness.finish() }
        let sync = harness.sync()
        #expect(!sync.received(Self.invite()))
        #expect(sync.joinedZone() == nil)
        #expect(await sync.lookBeforeJoin(Self.invite()) == .unavailable)
        #expect(harness.enginesMade == 0)
        #expect(!harness.hasFolderContent)
    }

    @Test func releaseBuildsHaveCrewOff() {
        #expect(CrewFeature.releaseValue == false)
    }

    @Test func theUpdateAlertSaysWhatTheSpecSays() {
        #expect(CrewUpdateCopy.title == "Update PlowR")
        #expect(CrewUpdateCopy.text == "This version of PlowR can't open crew invites. Update PlowR, then tap the invite link again.")
        #expect(CrewUpdateCopy.openAppStore == "Open the App Store")
        #expect(CrewUpdateCopy.appStoreURL?.host() == "apps.apple.com")
    }

    // MARK: The first step, before any tap

    @Test func anInviteFromElsewhereIsNotPlowRs() {
        for invite in [Self.invite(container: "iCloud.com.example.other"),
                       CrewInvite(containerID: CrewSync.containerID, zoneName: "Other", zoneOwnerName: "_o",
                                  shareTitle: "", ownerName: "", isZoneWide: true, status: .pending,
                                  isOwner: false, permission: .readWrite),
                       CrewInvite(containerID: CrewSync.containerID, zoneName: CrewSync.zoneName,
                                  zoneOwnerName: "_o", shareTitle: "", ownerName: "", isZoneWide: false,
                                  status: .pending, isOwner: false, permission: .readWrite)] {
            #expect(CrewJoinFlow.first(for: invite, joinedZone: nil) == .message(.notPlowR))
        }
    }

    @Test func theOwnersOwnLinkSaysSo() {
        #expect(CrewJoinFlow.first(for: Self.invite(isOwner: true), joinedZone: nil) == .message(.ownLink))
    }

    @Test func aFirstInviteAsks() {
        #expect(CrewJoinFlow.first(for: Self.invite(), joinedZone: nil) == .asking)
        // A second device: accepted already, still asked first.
        #expect(CrewJoinFlow.first(for: Self.invite(status: .accepted), joinedZone: nil) == .asking)
    }

    @Test func theSameCrewInvitedAgainAsksAsAFirstInvite() {
        #expect(CrewJoinFlow.first(for: Self.invite(status: .pending), joinedZone: Self.zone) == .asking)
    }

    @Test func alreadyOnThisCrewOrOnAnotherIsLookedAtFirst() {
        #expect(CrewJoinFlow.first(for: Self.invite(status: .accepted), joinedZone: Self.zone) == .checking)
        #expect(CrewJoinFlow.first(for: Self.invite(), joinedZone: Self.otherZone) == .checking)
    }

    @Test func aPhoneWithABusinessGetsBothJoinButtons() {
        #expect(CrewJoinFlow.choices(businessSignedIn: true) == [.joinAndSwitch, .joinAndStay])
        #expect(CrewJoinFlow.choices(businessSignedIn: false) == [.join])
    }

    // MARK: What Join came to

    @Test func joiningSwitchesToCrewModeUnlessAskedToStay() {
        func after(_ choice: CrewJoinChoice, running: Bool = false) -> (CrewJoinStep, CrewRoleChange) {
            let next = CrewJoinFlow.after(.joined, choice: choice, businessSignedIn: true, businessRouteRunning: running)
            return (next.step, next.role)
        }
        #expect(after(.join) == (.closed, .toCrew))
        #expect(after(.joinAndSwitch) == (.closed, .toCrew))
        #expect(after(.joinAndStay) == (.closed, .none))
        // A business route running: joined, but the phone stays in the business.
        #expect(after(.joinAndSwitch, running: true) == (.message(.finishRouteFirst), .none))
        #expect(after(.joinAndStay, running: true) == (.closed, .none))
    }

    @Test func everyRefusalHasItsMessageAndLeavesTheRole() {
        let cases: [(CrewHelperSync.JoinOutcome, CrewJoinStep)] = [
            (.ownLink, .message(.ownLink)),
            (.refused(.otherZone), .message(.notPlowR)),
            (.onAnotherCrew(companyName: "Maple"), .message(.onAnotherCrew(other: "Maple"))),
            (.otherCrewEnded(.init(companyName: "Maple", reason: .ended)),
             .message(.crewEnded(.init(companyName: "Maple", reason: .ended)))),
            (.needsICloud, .message(.signInToICloud)),
            (.couldNotReach, .message(.couldNotReach)),
            (.notAccepted, .message(.refused)),
            (.couldNotStore, .message(.couldNotStore)),
            (.unavailable, .closed)
        ]
        for (outcome, step) in cases {
            let next = CrewJoinFlow.after(outcome, choice: .join, businessSignedIn: false, businessRouteRunning: false)
            #expect(next.step == step)
            #expect(next.role == .none)
        }
    }

    @Test func alreadyOnOpensCrewModeOnlyWithoutABusiness() {
        #expect(CrewJoinFlow.afterLook(.alreadyOn, businessSignedIn: false) == (.closed, .toCrew))
        #expect(CrewJoinFlow.afterLook(.alreadyOn, businessSignedIn: true) == (.closed, .none))
        #expect(CrewJoinFlow.afterLook(nil, businessSignedIn: false) == (.asking, .none))
    }

    @Test func onlyReachAndStoreFailuresOfferJoinAgain() {
        let offering: [CrewJoinMessage] = [.couldNotReach, .couldNotStore]
        let notOffering: [CrewJoinMessage] = [.ownLink, .onAnotherCrew(other: "M"), .signInToICloud, .refused,
                                              .notPlowR, .finishRouteFirst,
                                              .crewEnded(.init(companyName: "M", reason: .ended))]
        #expect(offering.filter { $0.offersJoin }.count == 2)
        #expect(notOffering.filter { $0.offersJoin }.isEmpty)
    }

    /// One text for every cause of "couldn't store" (a crew file not
    /// readable yet, another crew's copy not removed, the new membership not
    /// saved): it names none of them, so it's true of each.
    @Test func couldNotJoinYetIsTrueOfEveryCause() {
        #expect(CrewJoinCopy.title(.couldNotStore, company: "Pat") == "Couldn't join yet")
        #expect(CrewJoinCopy.text(.couldNotStore, company: "Pat")
            == "PlowR couldn't get this phone ready for the crew. Tap Join to try again.")
    }

    // MARK: The window's model, on the fake engine

    @Test func nothingIsAcceptedOrStoredBeforeJoin() async throws {
        let harness = try Harness()
        defer { harness.finish() }
        let sync = harness.sync()
        sync.received(Self.invite())
        let window = Window(Self.invite(), sync: sync)
        #expect(window.model.step == .asking)
        await window.model.begin()
        #expect(window.model.step == .asking)
        #expect(harness.engine.accepts.isEmpty)
        #expect(harness.enginesMade == 0)
        #expect(!harness.hasFolderContent)
        window.model.dismiss()
        #expect(sync.invite == nil)
        #expect(window.closed == 1)
        #expect(window.role == nil)
        #expect(harness.engine.accepts.isEmpty)
        #expect(!harness.hasFolderContent)
    }

    @Test func theLookBeforeJoinNeverAcceptsOrStores() async throws {
        let harness = try Harness()
        defer { harness.finish() }
        let sync = harness.sync()
        for invite in [Self.invite(), Self.invite(status: .accepted)] {
            sync.received(invite)
            #expect(await sync.lookBeforeJoin(invite) == nil)
            #expect(sync.invite == invite)
        }
        #expect(harness.engine.accepts.isEmpty)
        #expect(harness.enginesMade == 0)
        #expect(!harness.hasFolderContent)
    }

    @Test func joinAcceptsOnceAndSetsTheRoleBeforeTheFirstReadEnds() async throws {
        let harness = try Harness()
        defer { harness.finish() }
        let sync = harness.sync()
        sync.received(Self.invite())
        let window = Window(Self.invite(), sync: sync)
        harness.engine.holdsFetch = true
        await window.model.join(.join)
        #expect(harness.engine.accepts.count == 1)
        #expect(window.role == UserRole.crew)
        #expect(window.closed == 1)
        #expect(hasMembership(harness))
        #expect(sync.membership?.firstFetchDone == false)
        // The first read is still under way.
        for _ in 0..<500 where !harness.engine.isHolding { try? await Task.sleep(for: .milliseconds(2)) }
        #expect(sync.status == .reading)
        harness.engine.release()
    }

    @Test func joinAndStayJoinsAndLeavesTheRole() async throws {
        let harness = try Harness()
        defer { harness.finish() }
        let sync = harness.sync()
        sync.received(Self.invite())
        let window = Window(Self.invite(), sync: sync, business: true)
        await window.model.join(.joinAndStay)
        #expect(harness.engine.accepts.count == 1)
        #expect(hasMembership(harness))
        #expect(window.role == nil)
        #expect(window.closed == 1)
    }

    @Test func joinAndSwitchWithABusinessRouteRunningJoinsAndStays() async throws {
        let harness = try Harness()
        defer { harness.finish() }
        let sync = harness.sync()
        sync.received(Self.invite())
        let window = Window(Self.invite(), sync: sync, business: true)
        window.routeRunning = true
        await window.model.join(.joinAndSwitch)
        #expect(harness.engine.accepts.count == 1)
        #expect(hasMembership(harness))
        #expect(window.role == nil)
        #expect(window.model.step == .message(.finishRouteFirst))
        #expect(window.closed == 0)
    }

    @Test func anAcceptedInviteSetsUpWithoutAccepting() async throws {
        let harness = try Harness()
        defer { harness.finish() }
        let sync = harness.sync()
        sync.received(Self.invite(status: .accepted))
        let window = Window(Self.invite(status: .accepted), sync: sync)
        #expect(window.model.step == .asking)
        await window.model.join(.join)
        #expect(harness.engine.accepts.isEmpty)
        #expect(hasMembership(harness))
        #expect(window.role == UserRole.crew)
    }

    @Test func aFailedJoinStoresNothingKeepsTheRoleAndCanTryAgain() async throws {
        let harness = try Harness()
        defer { harness.finish() }
        let sync = harness.sync()
        sync.received(Self.invite())
        let window = Window(Self.invite(), sync: sync, business: true)
        harness.engine.acceptAnswer = .couldNotReach
        await window.model.join(.joinAndStay)
        #expect(window.model.step == .message(.couldNotReach))
        #expect(!hasMembership(harness))
        #expect(window.role == nil)
        #expect(sync.invite != nil)
        harness.engine.acceptAnswer = .accepted
        await window.model.joinAgain()
        #expect(harness.engine.accepts.count == 2)
        #expect(window.model.choice == .joinAndStay)
        #expect(hasMembership(harness))
        #expect(window.role == nil)
    }

    @Test func iCloudRefusingTheInviteSaysSoAndDropsIt() async throws {
        let harness = try Harness()
        defer { harness.finish() }
        let sync = harness.sync()
        sync.received(Self.invite())
        let window = Window(Self.invite(), sync: sync)
        harness.engine.acceptAnswer = .refused
        await window.model.join(.join)
        #expect(window.model.step == .message(.refused))
        #expect(sync.invite == nil)
        #expect(!hasMembership(harness))
        #expect(window.role == nil)
    }

    @Test func signedOutOfICloudSaysSo() async throws {
        let harness = try Harness()
        defer { harness.finish() }
        let sync = harness.sync()
        sync.received(Self.invite())
        let window = Window(Self.invite(), sync: sync)
        harness.engine.account = .none
        await window.model.join(.join)
        #expect(window.model.step == .message(.signInToICloud))
        #expect(harness.engine.accepts.isEmpty)
        #expect(!hasMembership(harness))
    }

    @Test func theOwnLinkAsksNothingOfICloud() async throws {
        let harness = try Harness()
        defer { harness.finish() }
        let sync = harness.sync()
        sync.received(Self.invite(isOwner: true))
        let window = Window(Self.invite(isOwner: true), sync: sync)
        #expect(window.model.step == .message(.ownLink))
        await window.model.begin()
        await window.model.join(.join)
        #expect(window.model.step == .message(.ownLink))
        #expect(harness.enginesMade == 0)
        window.model.dismiss()
        #expect(sync.invite == nil)
    }

    @Test func onAnotherCrewSaysSoWithoutAccepting() async throws {
        let harness = try Harness()
        defer { harness.finish() }
        let joined = try await harness.joined { $0.companyName = "Maple Ridge" }
        let other = Self.invite(zone: Self.otherZone, title: "Cedar Works crew")
        joined.received(other)
        let accepts = harness.engine.accepts.count
        let window = Window(other, sync: joined)
        #expect(window.model.step == .checking)
        await window.model.begin()
        #expect(window.model.step == .message(.onAnotherCrew(other: "Maple Ridge")))
        #expect(harness.engine.accepts.count == accepts)
        #expect(joined.membership?.zone == Self.zone)
        #expect(joined.invite == nil)
        #expect(CrewJoinCopy.title(.onAnotherCrew(other: "Maple Ridge"), company: window.model.company)
            == "You're already on Maple Ridge's crew")
        #expect(CrewJoinCopy.text(.onAnotherCrew(other: "Maple Ridge"), company: window.model.company)
            == "PlowR runs one crew's routes at a time. To join Cedar Works, leave Maple Ridge's crew in Settings, then tap the invite link again.")
    }

    @Test func anotherCrewThatEndedIsWipedAndTheInviteAsks() async throws {
        let harness = try Harness()
        defer { harness.finish() }
        let joined = try await harness.joined()
        let other = Self.invite(zone: Self.otherZone)
        joined.received(other)
        let accepts = harness.engine.accepts.count
        harness.engine.look = .notThere
        let window = Window(other, sync: joined)
        await window.model.begin()
        // The ended crew is said first (it had no other surface), then asked.
        let ending = CrewEnding(companyName: "Pat's Lawn & Snow", reason: .ended)
        #expect(window.model.step == .message(.crewEnded(ending)))
        #expect(CrewJoinCopy.title(.crewEnded(ending), company: nil) == "You're no longer on Pat's Lawn & Snow's crew")
        #expect(harness.files.readEnding() == ending)
        #expect(harness.engine.accepts.count == accepts)
        #expect(!hasMembership(harness))
        #expect(joined.invite == other)
        window.model.acknowledgeEnding()
        #expect(window.model.step == .asking)
        // Seen: not said again by the app's root, nor after a relaunch.
        #expect(joined.ending == nil)
        #expect(harness.files.readEnding() == nil)
        await window.model.join(.join)
        #expect(harness.engine.accepts.count == accepts + 1)
        #expect(joined.membership?.zone == Self.otherZone)
    }

    @Test func alreadyOnThisCrewOpensCrewModeWithoutAccepting() async throws {
        let harness = try Harness()
        defer { harness.finish() }
        let joined = try await harness.joined()
        let again = Self.invite(status: .accepted)
        joined.received(again)
        let accepts = harness.engine.accepts.count
        let window = Window(again, sync: joined)
        await window.model.begin()
        #expect(window.model.step == .closed)
        #expect(window.role == UserRole.crew)
        #expect(window.closed == 1)
        #expect(harness.engine.accepts.count == accepts)
    }

    @Test func theSameCrewInvitedAgainIsAcceptedAndReadFromNothing() async throws {
        let harness = try Harness()
        defer { harness.finish() }
        let joined = try await harness.joined()
        let again = Self.invite(status: .pending)
        joined.received(again)
        let accepts = harness.engine.accepts.count
        let window = Window(again, sync: joined)
        #expect(window.model.step == .asking)
        await window.model.join(.join)
        #expect(harness.engine.accepts.count == accepts + 1)
        #expect(harness.engine.startedWith.last == .some(nil))
    }

    // MARK: The role

    @Test func crewWithNoCrewFallsBackAndWritesTheBusiness() {
        func decide(_ role: String = UserRole.crew, available: Bool = true, onCrew: Bool?,
                    unlocked: Bool = false) -> CrewModeGate {
            CrewModeGate.decide(role: role, crewAvailable: available, onCrew: onCrew, protectedDataAvailable: unlocked)
        }
        #expect(decide(onCrew: false) == .notCrew(writeBusiness: true))
        #expect(decide(available: false, onCrew: true) == .notCrew(writeBusiness: true))
        #expect(decide(onCrew: true) == .crewMode)
        #expect(decide(onCrew: nil) == .waiting)
        for role in [UserRole.business, UserRole.client, ""] {
            #expect(decide(role, onCrew: true) == .notCrew(writeBusiness: false))
        }
    }

    @Test func onlyAFallbackWithNoCrewBehindItStoresTheBusiness() {
        #expect(CrewModeGate.notCrew(writeBusiness: true).roleToStore == UserRole.business)
        #expect(CrewModeGate.notCrew(writeBusiness: false).roleToStore == nil)
        #expect(CrewModeGate.crewMode.roleToStore == nil)
        #expect(CrewModeGate.waiting.roleToStore == nil)
    }

    @Test func aMembershipStillUnreadableAfterUnlockWritesTheBusinessAndRemovesNothing() throws {
        let harness = try Harness()
        defer { harness.finish() }
        try harness.files.save(CrewMembership(zone: Self.zone, joinedAt: Date()))
        harness.files.readData = { _ in throw CocoaError(.fileReadNoPermission) }
        let sync = harness.sync()
        #expect(sync.joinedZone() == nil)
        #expect(sync.membershipNotReadYet)
        let gate = CrewModeGate.decide(role: UserRole.crew, crewAvailable: true, onCrew: nil, protectedDataAvailable: true)
        #expect(gate == .notCrew(writeBusiness: true))
        #expect(gate.roleToStore == UserRole.business)
        // Still locked: nothing is decided, and nothing is written.
        let locked = CrewModeGate.decide(role: UserRole.crew, crewAvailable: true, onCrew: nil, protectedDataAvailable: false)
        #expect(locked == .waiting)
        #expect(locked.roleToStore == nil)
        #expect(hasMembership(harness))
        #expect(harness.engine.leaves.isEmpty)
    }

    @Test func aLockedMembershipDecidesNothing() throws {
        let harness = try Harness()
        defer { harness.finish() }
        try harness.files.save(CrewMembership(zone: Self.zone, joinedAt: Date()))
        harness.files.readData = { _ in throw CocoaError(.fileReadNoPermission) }
        let sync = harness.sync()
        #expect(sync.joinedZone() == nil)
        #expect(sync.membershipNotReadYet)
        #expect(sync.membership == nil)
    }

    // MARK: The Routes screen

    private static let six40 = Date(timeIntervalSince1970: 20_000)

    @Test func everyStatusHasItsScreen() {
        func main(_ status: CrewHelperSync.Status, routes: Int = 2) -> CrewRoutesScreen.Main {
            CrewRoutesScreen.make(status: status, routeCount: routes, crewActive: true).main
        }
        #expect(main(.reading) == .reading)
        #expect(main(.unread(.couldNotReach)) == .unread)
        #expect(main(.upToDate(asOf: Self.six40)) == .routes)
        #expect(main(.upToDate(asOf: Self.six40), routes: 0) == .empty)
        #expect(main(.stale(asOf: Self.six40, .couldNotReach)) == .routes)
        #expect(main(.needsUpdate) == .needsUpdate)
        #expect(main(.needsICloud) == .needsICloud)
        #expect(main(.notAMember) == .none)
        #expect(main(.ended(.init(companyName: "", reason: .ended))) == .none)
    }

    @Test func withoutTheCopyOpenTheSpinnerShowsOnlyForARealRead() {
        for status: CrewHelperSync.Status in [.upToDate(asOf: Self.six40), .stale(asOf: Self.six40, .couldNotReach)] {
            for routes in [0, 2] {
                let reading = CrewRoutesScreen.make(status: status, routeCount: routes, crewActive: true,
                                                    storeOpen: false, reading: true)
                #expect(reading.main == .reading)
                let stuck = CrewRoutesScreen.make(status: status, routeCount: routes, crewActive: true,
                                                  storeOpen: false, reading: false)
                #expect(stuck.main == .unread)
                #expect(stuck.storeProblem)
            }
        }
        let open = CrewRoutesScreen.make(status: .upToDate(asOf: Self.six40), routeCount: 2, crewActive: true,
                                         storeOpen: true, reading: false)
        #expect(open.main == .routes)
        #expect(!open.storeProblem)
        let couldNotStore = CrewRoutesScreen.make(status: .unread(.couldNotStore), routeCount: 0, crewActive: true)
        #expect(couldNotStore.main == .unread)
        #expect(couldNotStore.storeProblem)
        #expect(!CrewRoutesScreen.make(status: .unread(.couldNotReach), routeCount: 0, crewActive: true).storeProblem)
        #expect(CrewModeCopy.storeProblem(company: "Pat's")
            == "Couldn't open Pat's's routes on this phone. Try again in a moment.")
    }

    @Test func knownEmptyOnlyAfterAFinishedRead() {
        for status: CrewHelperSync.Status in [.reading, .unread(.notReadYet), .unread(.couldNotReach), .needsUpdate,
                                              .needsICloud, .notAMember] {
            #expect(CrewRoutesScreen.make(status: status, routeCount: 0, crewActive: true).main != .empty)
        }
    }

    @Test func upToDateHasAFooterAndStaleALine() {
        let upToDate = CrewRoutesScreen.make(status: .upToDate(asOf: Self.six40), routeCount: 1, crewActive: true)
        #expect(upToDate.upToDateAt == Self.six40)
        #expect(upToDate.topLines(company: "Pat's").isEmpty)
        let stale = CrewRoutesScreen.make(status: .stale(asOf: Self.six40, .couldNotReach), routeCount: 1, crewActive: true)
        #expect(stale.upToDateAt == nil)
        #expect(stale.topLines(company: "Pat's", now: Self.six40)
            == ["Couldn't check for changes. Showing Pat's's routes as of \(CrewModeCopy.time(Self.six40, now: Self.six40))."])
    }

    @Test func staleShowsAboveLapsed() {
        let screen = CrewRoutesScreen.make(status: .stale(asOf: Self.six40, .couldNotReach), routeCount: 1, crewActive: false)
        let lines = screen.topLines(company: "Pat", now: Self.six40)
        #expect(lines.count == 2)
        #expect(lines.first?.hasPrefix("Couldn't check for changes.") == true)
        #expect(lines.last == "Pat's PlowR Pro has ended. You can still see the routes.")
    }

    @Test func lapsedKeepsTheRoutes() {
        let screen = CrewRoutesScreen.make(status: .upToDate(asOf: Self.six40), routeCount: 3, crewActive: false)
        #expect(screen.main == .routes)
        #expect(screen.lapsed)
    }

    @Test func aRealSyncThatCouldNotReadAgainIsStaleAndLapsedInOrder() async throws {
        let harness = try Harness()
        defer { harness.finish() }
        let sync = try await harness.joined { $0.crewActive = false }
        harness.engine.fetches = [.fails(.couldNotReach)]
        await sync.refresh()
        let screen = CrewRoutesScreen.make(status: sync.status, routeCount: 2,
                                           crewActive: sync.membership?.crewActive ?? true)
        #expect(screen.main == .routes)
        #expect(screen.staleSince != nil)
        #expect(screen.lapsed)
    }

    @Test func aRealSyncReadingThenEmpty() async throws {
        let harness = try Harness()
        defer { harness.finish() }
        let sync = harness.sync()
        sync.received(Self.invite())
        harness.engine.fetches = [.fails(.couldNotReach)]
        #expect(await sync.join() == .joined)
        await sync.refresh()
        #expect(CrewRoutesScreen.make(status: sync.status, routeCount: 0, crewActive: true).main == .unread)
        harness.engine.fetches = [.events([CrewHelperSyncTests.fetched([CrewHelperSyncTests.business()]),
                                           CrewHelperSyncTests.ended])]
        await sync.refresh()
        #expect(CrewRoutesScreen.make(status: sync.status, routeCount: 0, crewActive: true).main == .empty)
    }

    // MARK: Words

    @Test func theCompanyNameFallsBackToThisBusiness() {
        #expect(Self.invite(title: "PlowR crew").companyName == nil)
        #expect(CrewJoinCopy.title(company: Self.invite(title: "PlowR crew").companyName) == "Join this business's Crew")
        #expect(CrewJoinCopy.intro(company: nil) == "This business invited you to run their routes in PlowR.")
        #expect(CrewJoinCopy.title(company: Self.invite().companyName) == "Join Pat's Lawn & Snow's Crew")
        #expect(CrewModeCopy.empty(company: "  ") == "This business hasn't shared any routes yet.")
    }

    @Test func theJoinScreenNamesWeatherAlertsAndClaimsNoReinvite() {
        let business = CrewJoinCopy.ownBusiness(company: "Pat")
        #expect(business.contains("reminders, Siri shortcuts, and weather alerts are paused"))
        #expect(CrewJoinCopy.goodToKnow(company: "Pat").last == "You can leave at any time in Settings.")
        // A helper who leaves can rejoin with the same link: nothing here says otherwise.
        for line in CrewJoinCopy.goodToKnow(company: "Pat") + [business] {
            #expect(!line.localizedCaseInsensitiveContains("invite"))
        }
        #expect(CrewJoinCopy.button(.joinAndSwitch) == "Join and Switch to Crew")
        #expect(CrewJoinCopy.button(.joinAndStay) == "Join and Stay in My Business")
    }

    @Test func noPriceWordInCrewModesCopy() {
        let lines = [CrewModeCopy.reading(company: "P"), CrewModeCopy.unread(company: "P"),
                     CrewModeCopy.empty(company: "P"), CrewModeCopy.emptyDetail, CrewModeCopy.lapsed(company: "P"),
                     CrewModeCopy.needsUpdate(company: "P"), CrewModeCopy.needsICloud(company: "P")]
        for line in lines {
            for word in ["$", "price", "invoice", "payment"] { #expect(!line.localizedCaseInsensitiveContains(word)) }
        }
    }

    @Test func timesFromAnotherDaySayTheDay() {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let yesterday = now.addingTimeInterval(-86_400)
        #expect(CrewModeCopy.time(now, now: now) == now.formatted(date: .omitted, time: .shortened))
        #expect(CrewModeCopy.time(yesterday, now: now) == yesterday.formatted(date: .abbreviated, time: .shortened))
        #expect(CrewModeCopy.stops(1) == "1 stop")
        #expect(CrewModeCopy.stops(3) == "3 stops")
    }

    // MARK: Screens that leave

    @Test func aRouteThatLeftClosesItsScreens() {
        let route = UUID(), stop = UUID(), other = UUID()
        let path: [CrewDestination] = [.route(id: route, name: "Monday"), .stop(id: stop, routeName: "Monday")]
        let kept = CrewOpenScreens.afterChange(path, routeExists: { _ in true }, stopExists: { _ in true })
        #expect(kept.path == path)
        #expect(kept.goneRoute == nil)
        let routeGone = CrewOpenScreens.afterChange(path, routeExists: { $0 != route }, stopExists: { $0 != stop })
        #expect(routeGone.path.isEmpty)
        #expect(routeGone.goneRoute == "Monday")
        let stopGone = CrewOpenScreens.afterChange(path, routeExists: { _ in true }, stopExists: { $0 == other })
        #expect(stopGone.path == [.route(id: route, name: "Monday")])
        #expect(stopGone.goneRoute == "Monday")
        #expect(CrewModeCopy.gone(route: "Monday") == "Monday is no longer shared with you.")
    }

    // MARK: A stop

    @Test func aStopShowsOnlyNotesWithTextAndItsServicesNames() throws {
        let container = try CrewHelperStore.inMemory()
        let context = container.mainContext
        let mowing = ServiceItem(name: "Mowing", category: "lawn", unitType: "flat", pricePerUnit: 0, operatorID: "crew:x")
        let edging = ServiceItem(name: "Edging", category: "lawn", unitType: "flat", pricePerUnit: 0, operatorID: "crew:x",
                                 sortOrder: 1)
        let stop = RouteStop(order: 0, customName: "Pat Doe", customAddress: "1 Main St", customPhone: "")
        stop.placeNotes = "Gate 4821"
        stop.equipmentNotes = "  "
        stop.hasOwnServices = true
        stop.expectedServiceIDs = [edging.id.uuidString]
        context.insert(mowing)
        context.insert(edging)
        context.insert(stop)
        let facts = CrewStopFacts(stop, services: [mowing, edging], canCall: { _ in true }, canText: true)
        #expect(facts.notes.map { $0.label } == ["Route Notes"])
        #expect(facts.serviceNames == ["Edging"])
        #expect(facts.callURL == nil)
        #expect(facts.messageURL == nil)
        stop.clientPhone = "603-555-0100"
        let withPhone = CrewStopFacts(stop, services: [mowing, edging], canCall: { _ in true }, canText: true)
        #expect(withPhone.callURL?.absoluteString == "tel:6035550100")
        #expect(withPhone.messageURL?.absoluteString == "sms:6035550100")
        // A device that can't place a call, or can't send a text, isn't offered one.
        var asked: [String] = []
        let noPhone = CrewStopFacts(stop, services: [], canCall: { asked.append($0); return false }, canText: false)
        #expect(asked == ["603-555-0100"])
        #expect(noPhone.callURL == nil)
        #expect(noPhone.messageURL == nil)
        #expect(MapLinks.textLink("Cell: 603-555-0100") == URL(string: "sms:6035550100"))
        #expect(MapLinks.textLink("none") == nil)
    }
}
