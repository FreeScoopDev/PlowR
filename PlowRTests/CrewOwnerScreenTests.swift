import CloudKit
import Foundation
import SwiftData
import Testing
@testable import PlowR

/// A crew zone's share that lives in memory: no test reaches iCloud.
@MainActor
final class FakeCrewShareStore: CrewShareStore {
    /// iCloud's copy of the share's people; nil: there is no share.
    var participants: [CrewParticipant]?
    var fetches = 0
    var created: [String] = []
    /// Who a save took off, and the copy each save started from.
    var removed: [String] = []
    var savedFrom: [[CrewParticipant]] = []
    /// How many saves iCloud refuses as "changed since", and what it holds
    /// after each refusal (another device's change).
    var refusals = 0
    var afterRefusal: [CrewParticipant]?
    var fetchFails = false
    var invitations = 0
    /// What happens here between the question and iCloud's answer.
    var beforeAnswer: (() async -> Void)?

    struct Unreachable: Error {}

    func fetch() async throws -> CrewShareCopy? {
        fetches += 1
        let participants = participants
        await beforeAnswer?()
        if fetchFails { throw Unreachable() }
        return participants.map { CrewShareCopy(participants: $0) }
    }

    func create(title: String) async throws -> CrewShareCopy {
        created.append(title)
        let made = [CrewParticipant(id: "owner", isOwner: true, acceptance: .accepted, name: "Owner")]
        participants = made
        return CrewShareCopy(participants: made)
    }

    func save(_ copy: CrewShareCopy, removing participantID: String) async throws -> CrewShareCopy {
        savedFrom.append(copy.participants)
        if refusals > 0 {
            refusals -= 1
            if let afterRefusal { participants = afterRefusal }
            throw CrewShareError.changed
        }
        removed.append(participantID)
        let left = copy.participants.filter { $0.id != participantID }
        participants = left
        return CrewShareCopy(participants: left)
    }

    func invitation(for copy: CrewShareCopy) -> CrewInvitation? {
        invitations += 1
        return nil
    }
}

/// The owner's Crew screen (`CrewModel`, `CrewShares`, the wording): who is
/// on the Helpers list, the limit of five, the invite, and above all that
/// nothing leaves a helper's phone before the owner has answered a
/// question. Through `FakeCrewEngine` and `FakeCrewShareStore`.
@MainActor
struct CrewOwnerScreenTests {
    typealias Harness = CrewSyncTests.Harness

    private let zone = CKRecordZone.ID(zoneName: CrewSync.zoneName, ownerName: CKCurrentUserDefaultName)
    private let owner = CrewParticipant(id: "owner", isOwner: true, acceptance: .accepted, name: "Owner")
    private let sam = CrewParticipant(id: "sam", acceptance: .accepted, name: "Sam Rivera")
    private let invited = CrewParticipant(id: "inv", acceptance: .pending, phone: "603-555-0142")

    private func helpers(_ count: Int) -> [CrewParticipant] {
        (0..<count).map { CrewParticipant(id: "h\($0)", acceptance: .accepted, name: "Helper \($0)") }
    }

    private func member(_ participant: CrewParticipant) throws -> CrewMember {
        try #require(CrewMembers.list(from: [participant]).first)
    }

    /// A model over `sync` and `store`. Each wait between two looks at
    /// "confirmed yet?" runs `pause`, where a test plays iCloud's answers.
    private func makeModel(_ sync: CrewSync, _ store: FakeCrewShareStore, waitTries: Int = 3,
                           pause: @escaping @MainActor () async -> Void = {}) -> CrewModel {
        CrewModel(sync: sync, makeStore: { store }, waitTries: waitTries, pause: pause)
    }

    /// A device that knows its zone, sharing, with `people` on the share
    /// and the list read.
    private func sharing(_ harness: Harness, people: [CrewParticipant]?) async throws
        -> (CrewSync, FakeCrewShareStore, CrewModel) {
        try harness.business()
        try harness.knowZone()
        let sync = harness.makeSync()
        await sync.publishNow()
        let store = FakeCrewShareStore()
        store.participants = people
        let model = makeModel(sync, store)
        await model.refreshMembers()
        return (sync, store, model)
    }

    /// Lets anything an "ask" might have started on the side run, so a
    /// question that acted without its answer is caught.
    private func settle() async {
        for _ in 0..<10 { await Task.yield() }
    }

    private func pro(_ harness: Harness) -> Access { Access(plan: .pro, clientCount: 2) }
    private var free: Access { Access(plan: .free, clientCount: 2) }

    // MARK: The Helpers list

    @Test func theListLeavesOutTheOwnerAndAnyoneRemoved() {
        let gone = CrewParticipant(id: "gone", acceptance: .removed, name: "Gone Person")
        let list = CrewMembers.list(from: [owner, sam, invited, gone])
        #expect(list.map(\.id) == ["inv", "sam"])
        #expect(list.map(\.standing) == ["Invited", "Joined"])
    }

    @Test func aHelperWithNoNameShowsWhatTheInviteWentTo() {
        let byPhone = CrewParticipant(id: "a", acceptance: .pending, email: "pat@example.com", phone: "603-555-0101")
        let byEmail = CrewParticipant(id: "b", acceptance: .pending, name: "  ", email: "lee@example.com")
        let nothing = CrewParticipant(id: "c", acceptance: .unknown)
        let named = CrewParticipant(id: "d", acceptance: .accepted, name: "Dana", email: "dana@example.com")
        let list = CrewMembers.list(from: [byPhone, byEmail, nothing, named])
        let names = Dictionary(uniqueKeysWithValues: list.map { ($0.id, $0.name) })
        #expect(names["a"] == "603-555-0101")
        #expect(names["b"] == "lee@example.com")
        #expect(names["c"] == "Helper")
        #expect(names["d"] == "Dana")
        // Someone whose standing iCloud can't say still counts, as invited.
        #expect(list.first { $0.id == "c" }?.hasJoined == false)
    }

    @Test func fiveHelpersTurnInviteOffAndSaysWhy() async throws {
        let harness = try Harness()
        defer { harness.removeFiles() }
        let (_, _, model) = try await sharing(harness, people: [owner] + helpers(4))
        #expect(model.canInvite(access: pro(harness)))
        #expect(CrewCopy.limitNote(memberCount: 4) == nil)

        let second = try Harness()
        defer { second.removeFiles() }
        let (_, _, full) = try await sharing(second, people: [owner] + helpers(5))
        #expect(full.members.count == 5)
        #expect(!full.canInvite(access: pro(harness)))
        #expect(CrewCopy.limitNote(memberCount: 5) == "PlowR Pro includes 5 helpers. Remove one to invite another.")
        #expect(CrewCopy.helpersTitle(count: 5) == "Helpers (5 of 5)")
    }

    /// Said while anyone is Invited, and only then.
    @Test func theInvitedLineShowsOnlyWhenSomeoneIsInvited() {
        #expect(CrewCopy.invitedNote([]) == nil)
        #expect(CrewCopy.invitedNote(CrewMembers.list(from: [owner, sam])) == nil)
        let line = "People under Invited can join with their link until you remove them. They count toward your 5."
        #expect(CrewCopy.invitedNote(CrewMembers.list(from: [owner, invited])) == line)
        #expect(CrewCopy.invitedNote(CrewMembers.list(from: [owner, sam, invited])) == line)
    }

    /// The system's sheet can add a sixth: it is said, and nobody is removed.
    @Test func sixHelpersAreSaidAndNobodyIsRemoved() async throws {
        let harness = try Harness()
        defer { harness.removeFiles() }
        let (_, store, model) = try await sharing(harness, people: [owner] + helpers(6))
        #expect(model.members.count == 6)
        #expect(!model.canInvite(access: pro(harness)))
        #expect(CrewCopy.limitNote(memberCount: 6) == "You have 6 helpers. PlowR Pro includes 5. Remove 1 to invite more.")
        #expect(CrewCopy.limitNote(memberCount: 8)?.contains("Remove 3") == true)
        #expect(store.removed.isEmpty)
        #expect(store.savedFrom.isEmpty)
    }

    /// The plan ending removes nobody either, and the invite is off.
    @Test func aLapsedPlanPausesAndRemovesNobody() async throws {
        let harness = try Harness()
        defer { harness.removeFiles() }
        let (_, store, model) = try await sharing(harness, people: [owner, sam])
        #expect(model.screenState(access: free) == .paused)
        #expect(!model.canInvite(access: free))
        #expect(model.members.count == 1)
        #expect(store.removed.isEmpty)
        // Remove and Stop Sharing still work without Pro.
        await model.confirm(model.askToRemove(try member(sam)))
        #expect(store.removed == ["sam"])
    }

    // MARK: Share work

    @Test func anInviteMakesAShareOnlyWhenThereIsNone() async throws {
        let store = FakeCrewShareStore()
        let shares = CrewShares(store: store)
        let made = try await shares.shareForInvite(title: "Summit Grounds crew")
        #expect(store.created == ["Summit Grounds crew"])
        #expect(CrewMembers.list(from: made.participants).isEmpty)

        store.participants = [owner, sam]
        let existing = try await shares.shareForInvite(title: "Summit Grounds crew")
        #expect(store.created.count == 1)
        #expect(existing.participants.count == 2)
    }

    @Test func noShareMeansNobodyIsConnected() async throws {
        let store = FakeCrewShareStore()
        let list = try await CrewShares(store: store).members()
        #expect(list.isEmpty)
        #expect(store.created.isEmpty)
    }

    /// A save iCloud refuses as out of date starts again from iCloud's
    /// newer copy, once.
    @Test func removingStartsFromICloudsLatestCopyAndTriesOnceMore() async throws {
        let store = FakeCrewShareStore()
        store.participants = [owner, sam]
        store.refusals = 1
        store.afterRefusal = [owner, sam, invited]
        let left = try await CrewShares(store: store).remove(try member(sam))
        #expect(store.fetches == 2)
        #expect(store.savedFrom.count == 2)
        #expect(store.savedFrom.last?.count == 3)
        #expect(store.removed == ["sam"])
        #expect(left.map(\.id) == ["inv"])
    }

    @Test func aSecondRefusalIsAFailureAndRemovesNobody() async throws {
        let store = FakeCrewShareStore()
        store.participants = [owner, sam]
        store.refusals = 2
        let shares = CrewShares(store: store)
        let helper = try member(sam)
        await #expect(throws: CrewShareError.self) { _ = try await shares.remove(helper) }
        #expect(store.removed.isEmpty)
        #expect(store.savedFrom.count == 2)
    }

    @Test func removingSomeoneAlreadyGoneSavesNothing() async throws {
        let store = FakeCrewShareStore()
        store.participants = [owner, invited]
        let left = try await CrewShares(store: store).remove(try member(sam))
        #expect(store.savedFrom.isEmpty)
        #expect(left.map(\.id) == ["inv"])
    }

    /// The owner can never be taken off their own share.
    @Test func theOwnerIsNeverRemoved() async throws {
        let store = FakeCrewShareStore()
        store.participants = [owner, sam]
        let asOwner = CrewMember(id: "owner", name: "Owner", hasJoined: true)
        _ = try await CrewShares(store: store).remove(asOwner)
        #expect(store.savedFrom.isEmpty)
    }

    // MARK: Nothing is removed before the owner answers

    @Test func askingToRemoveAHelperRemovesNobodyUntilConfirmed() async throws {
        let harness = try Harness()
        defer { harness.removeFiles() }
        let (_, store, model) = try await sharing(harness, people: [owner, sam, invited])
        let helper = try member(sam)

        let question = model.askToRemove(helper)
        #expect(question == .removeMember(helper))
        await settle()
        #expect(store.removed.isEmpty)
        #expect(store.savedFrom.isEmpty)
        #expect(model.members.count == 2)

        await model.confirm(question)
        #expect(store.removed == ["sam"])
        #expect(model.members.map(\.id) == ["inv"])
        #expect(model.problem == nil)
    }

    @Test func aRemoveICloudCannotTakeIsSaidAndTheListStays() async throws {
        let harness = try Harness()
        defer { harness.removeFiles() }
        let (_, store, model) = try await sharing(harness, people: [owner, sam])
        store.fetchFails = true
        await model.confirm(model.askToRemove(try member(sam)))
        #expect(store.removed.isEmpty)
        #expect(model.members.count == 1)
        #expect(model.problem == CrewCopy.couldNotRemove)
    }

    @Test func askingToStopSharingDeletesNothingUntilConfirmed() async throws {
        let harness = try Harness()
        defer { harness.removeFiles() }
        let (sync, _, model) = try await sharing(harness, people: [owner, sam, invited])
        let engine = try #require(harness.engine)
        // Work a helper sent, waiting for the import.
        let run = CrewRun(runID: UUID().uuidString, routeID: UUID().uuidString, memberID: "m", memberName: "Sam",
                          startedAt: Date(), endedAt: nil, currentStopID: "", completedCount: 0,
                          updatedAt: Date())
        sync.handle(.fetched(records: [CrewCloudRecord.ckRecord(from: run.record, zoneID: zone)], deletions: []))
        #expect(sync.received.count == 1)

        let question = model.askToStopSharing()
        #expect(question == .stopSharing(helperCount: 2))
        await settle()
        #expect(engine.deleteZoneCalls == 0)
        #expect(sync.knowsZone)

        await model.confirm(question)
        #expect(engine.deleteZoneCalls == 1)
        #expect(engine.stoppedBeforeZoneDelete)
        // This device is "not set up", not "turned off elsewhere".
        #expect(!sync.knowsZone)
        #expect(sync.status == .notSetUp)
        #expect(!harness.saved().stoppedAfterZoneDelete)
        #expect(model.screenState(access: pro(harness)) == .notSetUp)
        #expect(model.members.isEmpty)
        // What helpers sent is kept.
        #expect(sync.received.count == 1)

        // And nothing brings the zone back without a new tap.
        harness.service("Edging")
        try harness.context.save()
        await sync.publishNow()
        #expect(harness.engines.allSatisfy { $0.zoneSaves == 0 })
        #expect(sync.status == .notSetUp)
    }

    @Test func aStopICloudDidNotConfirmChangesNothing() async throws {
        let harness = try Harness()
        defer { harness.removeFiles() }
        let (sync, _, model) = try await sharing(harness, people: [owner, sam])
        try #require(harness.engine).deleteZoneError = CKError(.networkFailure)

        await model.confirm(model.askToStopSharing())
        #expect(model.problem == CrewCopy.couldNotStop)
        #expect(sync.knowsZone)
        #expect(model.knowsZone)
        #expect(harness.saved().zoneSaved)
    }

    @Test func switchingASharedRouteOffAsksOnlyWhenSomeoneIsInvited() async throws {
        let harness = try Harness()
        defer { harness.removeFiles() }
        let (_, _, model) = try await sharing(harness, people: [owner, sam])
        let route = try #require(try harness.context.fetch(FetchDescriptor<PlowRoute>()).first)

        let question = try #require(model.unshare(route))
        #expect(question == .unshareRoute(id: route.id, name: "Monday"))
        await settle()
        #expect(route.sharedWithCrew)
        // A yes about another route doesn't switch this one off.
        await model.confirm(.unshareRoute(id: UUID(), name: "Other"), route: route)
        #expect(route.sharedWithCrew)
        await model.confirm(question, route: route)
        #expect(!route.sharedWithCrew)

        // Back on never asks.
        model.share(route)
        #expect(route.sharedWithCrew)

        // Nobody invited: no question, switched off at once.
        let spare1 = try Harness()
        defer { spare1.removeFiles() }
        let (_, _, alone) = try await sharing(spare1, people: nil)
        let other = PlowRoute(name: "Tuesday", operatorID: "op")
        #expect(alone.unshare(other) == nil)
        #expect(!other.sharedWithCrew)
    }

    /// The screen says "no helpers" only once iCloud's list was read and is
    /// empty: an unread list is empty too, and the owner may have helpers.
    @Test func nobodyInvitedIsSaidOnlyOnceTheListWasRead() async throws {
        let harness = try Harness()
        defer { harness.removeFiles() }
        try harness.business()
        try harness.knowZone()
        let sync = harness.makeSync()
        await sync.publishNow()
        let store = FakeCrewShareStore()
        store.fetchFails = true
        let model = makeModel(sync, store)
        #expect(!model.knowsNobodyIsInvited)
        await model.refreshMembers()
        #expect(!model.knowsNobodyIsInvited)
        #expect(model.membersReadFailed)

        store.fetchFails = false
        await model.refreshMembers()
        #expect(model.knowsNobodyIsInvited)
        #expect(!model.membersReadFailed)

        store.participants = [
            CrewParticipant(id: "owner", isOwner: true, acceptance: .accepted, name: "Owner"),
            CrewParticipant(id: "h1", acceptance: .pending, phone: "(603) 555-0142")
        ]
        await model.refreshMembers()
        #expect(!model.knowsNobodyIsInvited)
    }

    /// The zone becoming known (the look found it, or an invite saved it
    /// and then failed) reaches the screen as a status change only: the
    /// list is read then, or "Checking who is invited…" would never end.
    @Test func theZoneBecomingKnownReadsTheList() async throws {
        let harness = try Harness()
        defer { harness.removeFiles() }
        try harness.business()
        try harness.knowZone()
        let sync = harness.makeSync()
        await sync.publishNow()
        let store = FakeCrewShareStore()
        let model = makeModel(sync, store)
        #expect(!model.knowsZone)
        #expect(model.readOnZoneKnown == nil)
        model.refresh()
        #expect(model.knowsZone)
        await model.readOnZoneKnown?.value
        #expect(store.fetches == 1)
        #expect(model.knowsNobodyIsInvited)

        // Known already: another status change starts no second read.
        model.refresh()
        await settle()
        #expect(store.fetches == 1)
    }

    /// A read that failed isn't tried again by every status change: the
    /// screen says it couldn't check until it is opened again.
    @Test func aFailedReadIsNotRetriedByAStatusChange() async throws {
        let harness = try Harness()
        defer { harness.removeFiles() }
        try harness.business()
        try harness.knowZone()
        let sync = harness.makeSync()
        await sync.publishNow()
        let store = FakeCrewShareStore()
        store.fetchFails = true
        let model = makeModel(sync, store)
        await model.refreshMembers()
        await settle()
        // The read itself starts no second one beside it.
        #expect(store.fetches == 1)
        #expect(model.readOnZoneKnown == nil)
        model.refresh()
        await settle()
        #expect(store.fetches == 1)
        #expect(model.membersReadFailed)
    }

    /// A failed read is forgotten with the zone: the next zone's list is
    /// "checking", not "couldn't check".
    @Test func losingTheZoneForgetsAFailedRead() async throws {
        let harness = try Harness()
        defer { harness.removeFiles() }
        try harness.business()
        try harness.knowZone()
        let sync = harness.makeSync()
        await sync.publishNow()
        let store = FakeCrewShareStore()
        store.fetchFails = true
        let model = makeModel(sync, store)
        await model.refreshMembers()
        #expect(model.membersReadFailed)
        await model.confirm(.stopSharing(helperCount: nil))
        model.refresh()
        #expect(!model.knowsZone)
        #expect(!model.membersReadFailed)
    }

    /// The list couldn't be read (offline): the question is asked anyway.
    @Test func switchingOffAsksWhenTheListIsUnknown() async throws {
        let harness = try Harness()
        defer { harness.removeFiles() }
        try harness.business()
        try harness.knowZone()
        let sync = harness.makeSync()
        await sync.publishNow()
        let store = FakeCrewShareStore()
        store.fetchFails = true
        let model = makeModel(sync, store)
        await model.refreshMembers()
        #expect(!model.membersKnown)
        let route = PlowRoute(name: "Monday", operatorID: "op")
        #expect(model.unshare(route) != nil)
        #expect(route.sharedWithCrew)
        #expect(model.askToStopSharing() == .stopSharing(helperCount: nil))
    }

    /// No zone on this device: nothing is shared, so there is nothing to ask.
    @Test func withNoZoneKnownTheSwitchNeverAsks() async throws {
        let harness = try Harness()
        defer { harness.removeFiles() }
        try harness.business()
        let sync = harness.makeSync()
        await sync.publishNow()
        let store = FakeCrewShareStore()
        let model = makeModel(sync, store)
        await model.refreshMembers()
        let route = PlowRoute(name: "Monday", operatorID: "op")
        #expect(model.unshare(route) == nil)
        #expect(!route.sharedWithCrew)
        #expect(!model.deletingReachesHelpers(PlowRoute(name: "Tuesday", operatorID: "op")))
        // The share was never asked for.
        #expect(store.fetches == 0)
    }

    @Test func deletingASharedRouteSaysSoOnlyWhenHelpersHaveIt() async throws {
        let harness = try Harness()
        defer { harness.removeFiles() }
        let (_, _, model) = try await sharing(harness, people: [owner, sam])
        let shared = PlowRoute(name: "Monday", operatorID: "op")
        let kept = PlowRoute(name: "Private", operatorID: "op")
        kept.sharedWithCrew = false
        #expect(model.deletingReachesHelpers(shared))
        #expect(!model.deletingReachesHelpers(kept))

        let spare2 = try Harness()
        defer { spare2.removeFiles() }
        let (_, _, alone) = try await sharing(spare2, people: [owner])
        #expect(!alone.deletingReachesHelpers(shared))

        let plain = RouteListView.deleteMessage(reachesHelpers: false)
        let withHelpers = RouteListView.deleteMessage(reachesHelpers: true)
        #expect(!plain.contains("helpers"))
        #expect(withHelpers.hasPrefix(plain))
        #expect(withHelpers.hasSuffix("It also comes off your helpers' phones."))
    }

    @Test func oldSharedItemsAreRemovedOnlyAfterTheOwnerConfirms() async throws {
        let harness = try Harness()
        defer { harness.removeFiles() }
        let (sync, _, model) = try await sharing(harness, people: [owner, sam])
        let engine = try #require(harness.engine)
        #expect(model.askToRemoveOldItems() == nil)

        let gone = CrewRoute(routeID: UUID().uuidString, name: "Last winter", createdAt: Date())
        let current = try harness.wanted().map { CrewCloudRecord.ckRecord(from: $0, zoneID: zone) }
        let old = CrewCloudRecord.ckRecord(from: gone.record, zoneID: zone)
        sync.handle(.fetched(records: current + [old], deletions: []))
        model.refresh()
        #expect(model.oldItemCount == 1)

        let question = try #require(model.askToRemoveOldItems())
        #expect(question == .removeOldItems(count: 1))
        await settle()
        #expect(engine.allDeletes.isEmpty)

        await model.confirm(question)
        #expect(engine.allDeletes == [gone.recordName])
        // Counted until iCloud says it is gone.
        #expect(model.oldItemCount == 1)
        sync.handle(.sent(saved: [], failed: [], deleted: [gone.recordName], failedDeletes: [:]))
        model.refresh()
        #expect(model.oldItemCount == 0)
        // Nothing the routes still want was deleted.
        #expect(Set(engine.allDeletes).isDisjoint(with: Set(try harness.wanted().map(\.name))))
    }

    // MARK: The invite

    /// Continue: the zone is made, iCloud confirms it and the business
    /// record, and only then is the share made.
    @Test func continueMakesTheZoneThenTheShare() async throws {
        let harness = try Harness()
        defer { harness.removeFiles() }
        try harness.business()
        let sync = harness.makeSync()
        await sync.publishNow()
        let store = FakeCrewShareStore()
        var sharesWhileWaiting = 0
        let model = makeModel(sync, store) { [zone] in
            sharesWhileWaiting += store.created.count
            // iCloud's answers, one wait later.
            guard let business = try? harness.wanted().first(where: { $0.name == CrewBusiness.recordName }) else { return }
            sync.handle(.zoneSaved(zoneName: CrewSync.zoneName))
            sync.handle(.sent(saved: [CrewCloudRecord.ckRecord(from: business, zoneID: zone)], failed: [],
                              deleted: [], failedDeletes: [:]))
        }
        model.refresh()
        #expect(model.screenState(access: pro(harness)) == .notSetUp)
        #expect(harness.engines.allSatisfy { $0.zoneSaves == 0 })

        await model.continueInvite(companyName: "Summit Grounds", access: pro(harness))
        #expect(try #require(harness.engine).zoneSaves == 1)
        #expect(sharesWhileWaiting == 0)
        #expect(store.created == ["Summit Grounds crew"])
        #expect(store.invitations == 1)
        #expect(model.knowsZone)
        #expect(model.screenState(access: pro(harness)) == .on)
        #expect(model.problem == nil)
        #expect(!model.isGettingReady)
    }

    /// iCloud never confirms: the reason is said and no share is made.
    @Test func aSetupThatFailsMakesNoShare() async throws {
        let harness = try Harness()
        defer { harness.removeFiles() }
        try harness.business()
        harness.look = .couldNotAsk
        let sync = harness.makeSync()
        let store = FakeCrewShareStore()
        let model = makeModel(sync, store)
        await model.continueInvite(companyName: "Summit Grounds", access: pro(harness))
        #expect(store.created.isEmpty)
        #expect(store.fetches == 0)
        #expect(model.problem == CrewCopy.setupNote(.problem(.couldNotReachICloud)))
        #expect(model.invitation == nil)
        #expect(harness.engines.allSatisfy { $0.zoneSaves == 0 })
    }

    @Test func aSetupThatTakesTooLongMakesNoShare() async throws {
        let harness = try Harness()
        defer { harness.removeFiles() }
        try harness.business()
        let sync = harness.makeSync()
        let store = FakeCrewShareStore()
        let model = makeModel(sync, store)
        await model.continueInvite(companyName: "Summit Grounds", access: pro(harness))
        #expect(store.created.isEmpty)
        #expect(model.problem == CrewCopy.couldNotStart)
    }

    @Test func continueDoesNothingWithoutProOrAtTheLimit() async throws {
        let harness = try Harness()
        defer { harness.removeFiles() }
        try harness.business()
        let sync = harness.makeSync()
        let store = FakeCrewShareStore()
        let model = makeModel(sync, store)
        await model.continueInvite(companyName: "Summit Grounds", access: free)
        #expect(harness.engines.allSatisfy { $0.zoneSaves == 0 })
        #expect(store.created.isEmpty)

        let spare3 = try Harness()
        defer { spare3.removeFiles() }
        let (_, fullStore, full) = try await sharing(spare3, people: [owner] + helpers(5))
        let fetches = fullStore.fetches
        await full.continueInvite(companyName: "Summit Grounds", access: pro(harness))
        #expect(fullStore.fetches == fetches)
        #expect(fullStore.invitations == 0)
    }

    /// After the zone was deleted elsewhere, the invite is the way back.
    @Test func afterTurnedOffElsewhereTheInviteStartsAgain() async throws {
        let harness = try Harness()
        defer { harness.removeFiles() }
        let (sync, store, model) = try await sharing(harness, people: [owner, sam])
        sync.handle(.zoneDeleted(zoneName: CrewSync.zoneName))
        model.refresh()
        #expect(model.screenState(access: pro(harness)) == .turnedOffElsewhere)
        #expect(model.members.isEmpty)
        // The share died with the zone.
        store.participants = nil

        let waiting = makeModel(sync, store) { [zone] in
            guard let business = try? harness.wanted().first(where: { $0.name == CrewBusiness.recordName }) else { return }
            sync.handle(.zoneSaved(zoneName: CrewSync.zoneName))
            sync.handle(.sent(saved: [CrewCloudRecord.ckRecord(from: business, zoneID: zone)], failed: [],
                              deleted: [], failedDeletes: [:]))
        }
        await waiting.continueInvite(companyName: "Summit Grounds", access: pro(harness))
        #expect(store.created == ["Summit Grounds crew"])
        #expect(!harness.saved().stoppedAfterZoneDelete)
        #expect(waiting.screenState(access: pro(harness)) == .on)
    }

    // MARK: The screen's states, and the row

    @Test func theCrewRowNeedsProUnlessSharingIsAlreadySetUp() async throws {
        let harness = try Harness()
        defer { harness.removeFiles() }
        try harness.business()
        let sync = harness.makeSync()
        await sync.publishNow()
        let fresh = makeModel(sync, FakeCrewShareStore())
        fresh.refresh()
        #expect(fresh.opensCrewScreen(access: pro(harness)))
        #expect(!fresh.opensCrewScreen(access: free))
        #expect(ProGate.inviteCrew(free) != nil)
        #expect(ProGate.inviteCrew(pro(harness)) == nil)

        // A lapsed owner with a zone still gets in.
        let spare4 = try Harness()
        defer { spare4.removeFiles() }
        let (_, _, lapsed) = try await sharing(spare4, people: [owner, sam])
        #expect(lapsed.opensCrewScreen(access: free))
    }

    @Test func theScreenFollowsWhereCrewSyncStands() async throws {
        let harness = try Harness()
        defer { harness.removeFiles() }
        try harness.business()

        harness.syncOff = true
        var sync = harness.makeSync()
        await sync.publishNow()
        var model = makeModel(sync, FakeCrewShareStore())
        model.refresh()
        #expect(model.screenState(access: pro(harness)) == .syncOffHere)
        harness.syncOff = false

        let other = CrewBusiness(businessID: CrewBusiness.id(for: "someone-else"), companyName: "Maple Ridge",
                                 phone: "", crewActive: true, minimumAppVersion: CrewSync.minimumAppVersion)
        harness.look = .zone(business: CrewCloudRecord.ckRecord(from: other.record, zoneID: zone))
        sync = harness.makeSync()
        await sync.publishNow()
        model = makeModel(sync, FakeCrewShareStore())
        model.refresh()
        #expect(model.screenState(access: pro(harness)) == .otherBusiness(companyName: "Maple Ridge"))
        #expect(CrewCopy.otherBusiness(companyName: "Maple Ridge").contains("open Maple Ridge in PlowR and choose Stop Sharing"))
        #expect(!CrewCopy.otherBusiness(companyName: " ").contains("  "))
    }

    /// With crew sharing unavailable (every release build) the model does
    /// nothing, whatever it is asked.
    @Test func unavailableNothingIsShownOrDone() async throws {
        let harness = try Harness(switchOn: false)
        defer { harness.removeFiles() }
        try harness.business()
        try harness.knowZone()
        let sync = harness.makeSync()
        await sync.publishNow()
        let store = FakeCrewShareStore()
        store.participants = [owner, sam]
        let model = makeModel(sync, store)
        await model.appeared()
        #expect(!model.isAvailable)
        #expect(!model.knowsZone)
        #expect(model.members.isEmpty)
        await model.continueInvite(companyName: "Summit Grounds", access: pro(harness))
        await model.confirm(.stopSharing(helperCount: 1))
        await model.confirm(.removeMember(try member(sam)))
        #expect(store.fetches == 0)
        #expect(store.removed.isEmpty)
        #expect(harness.engines.isEmpty)
        #expect(!model.deletingReachesHelpers(PlowRoute(name: "Monday", operatorID: "op")))
        #if !DEBUG
        #expect(!CrewFeature.isAvailable)
        #endif
    }

    /// Under tests and in the offline demo nothing is asked of iCloud, even
    /// with crew state on the device that says a zone is known.
    @Test func whereICloudIsSkippedTheShareIsNeverRead() async throws {
        let harness = try Harness()
        defer { harness.removeFiles() }
        try harness.business()
        try harness.knowZone()
        harness.skips = true
        let sync = harness.makeSync()
        await sync.publishNow()
        #expect(sync.knowsZone)
        let store = FakeCrewShareStore()
        store.participants = [owner, sam]
        var storesMade = 0
        let model = CrewModel(sync: sync, makeStore: {
            storesMade += 1
            return store
        }, waitTries: 1, pause: {})
        await model.appeared()
        #expect(!model.isAvailable)
        #expect(!model.knowsZone)
        await model.refreshMembers()
        await model.confirm(.removeMember(try member(sam)))
        #expect(storesMade == 0)
        #expect(store.fetches == 0)
        #expect(harness.engines.isEmpty)
    }

    /// A list read as "nobody" isn't trusted after a read that failed:
    /// another device may have invited someone since.
    @Test func aFailedReadMakesTheListUnknownAgain() async throws {
        let harness = try Harness()
        defer { harness.removeFiles() }
        let (_, store, model) = try await sharing(harness, people: [owner])
        let route = PlowRoute(name: "Monday", operatorID: "op")
        #expect(!model.mayHaveHelpers)
        store.fetchFails = true
        await model.refreshMembers()
        #expect(!model.membersKnown)
        #expect(model.unshare(route) != nil)
        #expect(route.sharedWithCrew)
        #expect(model.deletingReachesHelpers(route))
    }

    /// The list couldn't be read, so Invite was on; iCloud's copy turns out
    /// to be full: no sheet, and the screen shows the full list.
    @Test func continueChecksTheLimitAgainstTheFreshList() async throws {
        let harness = try Harness()
        defer { harness.removeFiles() }
        try harness.business()
        try harness.knowZone()
        let sync = harness.makeSync()
        await sync.publishNow()
        let business = try #require(try harness.wanted().first { $0.name == CrewBusiness.recordName })
        sync.handle(.sent(saved: [CrewCloudRecord.ckRecord(from: business, zoneID: zone)], failed: [],
                          deleted: [], failedDeletes: [:]))
        let store = FakeCrewShareStore()
        store.fetchFails = true
        let model = makeModel(sync, store)
        model.screenIsUp = true
        await model.refreshMembers()
        #expect(model.canInvite(access: pro(harness)))
        store.fetchFails = false
        store.participants = [owner] + helpers(5)
        await model.continueInvite(companyName: "Summit Grounds", access: pro(harness))
        #expect(model.members.count == 5)
        #expect(store.invitations == 0)
        #expect(store.created.isEmpty)
        #expect(store.removed.isEmpty)
    }

    // MARK: The zone's share record in a fetch

    /// The share arrives with the zone's other records. It is never an
    /// owner record (kept, counted as old, put back) nor a helper's.
    @Test func theShareRecordInAFetchIsOnlyASignToReadTheListAgain() async throws {
        let harness = try Harness()
        defer { harness.removeFiles() }
        let (sync, _, _) = try await sharing(harness, people: [owner, sam])
        let engine = try #require(harness.engine)
        let saves = engine.saves.count
        let before = sync.shareRevision

        let share = CKShare(recordZoneID: zone)
        sync.handle(.fetched(records: [share], deletions: []))
        #expect(sync.shareRevision == before + 1)
        #expect(sync.oldSharedItemCount == 0)
        #expect(!sync.serverCopyNames.contains(share.recordID.recordName))
        #expect(sync.received.isEmpty)
        #expect(engine.saves.count == saves)
        #expect(engine.allDeletes.isEmpty)

        // Deleted from the system's sheet: nobody is connected, the zone
        // stays, and nothing else is deleted.
        sync.handle(.fetched(records: [], deletions: [CrewDeletedRecord(zoneName: CrewSync.zoneName,
                                                                       name: share.recordID.recordName,
                                                                       type: CKRecord.SystemType.share)]))
        #expect(sync.shareRevision == before + 2)
        #expect(sync.knowsZone)
        #expect(engine.allDeletes.isEmpty)
        #expect(engine.deleteZoneCalls == 0)
    }

    // MARK: Wording

    @Test func everyQuestionNamesWhatIsRemovedAndFromWhom() throws {
        let joined = try member(sam)
        let pending = try member(invited)
        let remove = CrewConfirmation.removeMember(joined)
        #expect(remove.title == "Remove Sam Rivera?")
        #expect(remove.message.contains("come off Sam Rivera's phone"))
        #expect(remove.message.contains("stays on their phone and won't reach you."))
        #expect(remove.button == "Remove Sam Rivera")
        #expect(remove.keepButton == "Cancel")

        let cancel = CrewConfirmation.removeMember(pending)
        #expect(cancel.title == "Cancel the invitation to 603-555-0142?")
        #expect(cancel.message == "Their link stops working.")
        #expect(cancel.button == "Cancel Invitation")
        #expect(cancel.keepButton != "Cancel")

        let stop = CrewConfirmation.stopSharing(helperCount: 3)
        #expect(stop.title == "Stop sharing with your crew?")
        #expect(stop.message.hasPrefix("Your routes come off all 3 helpers' phones, and the shared copy is deleted from iCloud."))
        #expect(stop.message.contains("Your own routes, clients, and records are not affected."))
        #expect(CrewConfirmation.stopSharing(helperCount: 1).message.contains("your helper's phone"))
        #expect(!CrewConfirmation.stopSharing(helperCount: 0).message.contains("phone"))
        #expect(stop.button == "Stop Sharing")

        let unshare = CrewConfirmation.unshareRoute(id: UUID(), name: "Monday")
        #expect(unshare.title == "Stop sharing Monday?")
        #expect(unshare.message == "It comes off your helpers' phones. A helper running it now has their run ended.")
        #expect(unshare.button == "Stop Sharing This Route")

        let old = CrewConfirmation.removeOldItems(count: 4)
        #expect(old.title == "Remove 4 old items from your helpers' phones?")
        #expect(old.message == "They are no longer in your routes.")
        #expect(CrewConfirmation.removeOldItems(count: 1).title.contains("1 old item "))
    }

    @Test func deleteEverythingSaysCrewSharingEndsOnlyWithAZoneKnown() {
        let line = "Crew sharing ends too: your routes come off every helper's phone."
        #expect(DeleteDataCopy.deleteEverythingLines(crewZoneKnown: true).contains(line))
        #expect(!DeleteDataCopy.deleteEverythingLines(crewZoneKnown: false).contains(line))
        #expect(DeleteDataCopy.deleteEverythingConfirmation(crewZoneKnown: true).hasSuffix(line))
        #expect(!DeleteDataCopy.deleteEverythingConfirmation(crewZoneKnown: false).contains("Crew"))
    }

    /// The privacy wording the owner approved: notes are seen, a typed
    /// price included; money never is.
    @Test func whatHelpersSeeSaysNotesAreSeenAndMoneyIsNot() {
        let sees = WhatHelpersSeeView.sees.joined(separator: " ")
        #expect(sees.contains("Everything typed into a stop's notes"))
        #expect(sees.contains("gate codes"))
        #expect(sees.contains("If you typed a price or anything private into a note, helpers see that too."))
        #expect(sees.contains("Stop Notes") && sees.contains("Route Notes") && sees.contains("Equipment"))
        let never = WhatHelpersSeeView.neverSees.joined(separator: " ")
        #expect(never.contains("Prices, invoices, payments"))
        #expect(never.contains("Clients who are not on a shared route."))
        let know = WhatHelpersSeeView.goodToKnow.joined(separator: " ")
        #expect(know.contains("A phone that stays offline keeps its copy until then."))
        #expect(know.contains("Photos helpers take use your iCloud storage."))
        #expect(CrewCopy.statusLine(.idle) == "Up to date")
        #expect(CrewCopy.statusLine(.problem(.couldNotSend(code: 12))) == "iCloud refused a change (code 12)")
        #expect(CrewCopy.shareTitle(companyName: "Summit Grounds") == "Summit Grounds crew")
        #expect(CrewCopy.shareTitle(companyName: " ") == "PlowR crew")
    }
}
