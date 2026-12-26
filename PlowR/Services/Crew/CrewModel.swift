import Foundation
import SwiftData

/// What the Crew screen shows, worked out from where crew sync stands,
/// whether this device knows a crew zone, and the plan.
nonisolated enum CrewScreenState: Equatable {
    /// No zone known, and sharing was never stopped elsewhere.
    case notSetUp
    /// Sharing, on PlowR Pro.
    case on
    /// Sharing, but the plan has ended: helpers can't start a route.
    case paused
    /// The zone was deleted on another device, or in iCloud's settings.
    case turnedOffElsewhere
    /// The iCloud account's crew zone holds another business.
    case otherBusiness(companyName: String)
    case syncOffHere
    case signedOut
}

/// A question the owner must answer before crew data leaves someone else's
/// phone, or iCloud for everyone. Each names what is removed and from whom.
///
/// It is also the proof the question was asked: `CrewModel.confirm` is the
/// only way to remove a helper, stop sharing, take a shared route back when
/// helpers may have it, or delete old shared items, and it takes one of
/// these. The model's `ask…` and `unshare` calls hand one back and do
/// nothing more.
nonisolated enum CrewConfirmation: Equatable, Identifiable {
    case removeMember(CrewMember)
    /// `helperCount` nil: the list couldn't be read, so it isn't said.
    case stopSharing(helperCount: Int?)
    /// Of what helpers sent, these, by record name, can't be saved first.
    case stopSharingAnyway(losing: Set<String>)
    case unshareRoute(id: UUID, name: String)
    case removeOldItems(count: Int)

    var id: String {
        switch self {
        case .removeMember(let member): "remove-\(member.id)"
        case .stopSharing: "stop"
        case .stopSharingAnyway: "stop-anyway"
        case .unshareRoute(let id, _): "unshare-\(id.uuidString)"
        case .removeOldItems: "old"
        }
    }

    var title: String {
        switch self {
        case .removeMember(let member):
            member.hasJoined ? "Remove \(member.name)?" : "Cancel the invitation to \(member.name)?"
        case .stopSharing:
            "Stop sharing with your crew?"
        case .stopSharingAnyway(let names):
            "\(names.count) \(names.count == 1 ? "item" : "items") can't be saved to your records"
        case .unshareRoute(_, let name):
            "Stop sharing \(name)?"
        case .removeOldItems(let count):
            count == 1 ? "Remove 1 old item from your helpers' phones?"
                       : "Remove \(count) old items from your helpers' phones?"
        }
    }

    var message: String {
        switch self {
        case .removeMember(let member):
            member.hasJoined
                ? "Your routes come off \(member.name)'s phone the next time it connects to the internet. Work \(member.name) already sent stays in your records. Work that hasn't been sent stays on their phone and won't reach you."
                : "Their link stops working."
        case .stopSharing(let helperCount):
            "\(Self.stopSharingOpening(helperCount)) Your own routes, clients, and records are not affected. To share again you invite each helper again."
        case .stopSharingAnyway(let names):
            "Stopping now deletes \(names.count == 1 ? "it" : "them") from iCloud."
        case .unshareRoute:
            "It comes off your helpers' phones. A helper running it now has their run ended."
        case .removeOldItems(let count):
            count == 1 ? "It is no longer in your routes." : "They are no longer in your routes."
        }
    }

    /// The destructive button. Cancel is the other.
    var button: String {
        switch self {
        case .removeMember(let member): member.hasJoined ? "Remove \(member.name)" : "Cancel Invitation"
        case .stopSharing: "Stop Sharing"
        case .stopSharingAnyway: "Stop Anyway"
        case .unshareRoute: "Stop Sharing This Route"
        case .removeOldItems: "Remove"
        }
    }

    /// The other button: "Cancel", except where the action is itself called
    /// Cancel Invitation, or was already under way.
    var keepButton: String {
        if case .stopSharingAnyway = self { return "Keep Sharing" }
        if case .removeMember(let member) = self, !member.hasJoined { return "Keep Invitation" }
        return "Cancel"
    }

    private static func stopSharingOpening(_ helperCount: Int?) -> String {
        switch helperCount {
        case 0?: "The shared copy of your routes is deleted from iCloud."
        case 1?: "Your routes come off your helper's phone, and the shared copy is deleted from iCloud."
        case let count?: "Your routes come off all \(count) helpers' phones, and the shared copy is deleted from iCloud."
        case nil: "Your routes come off your helpers' phones, and the shared copy is deleted from iCloud."
        }
    }
}

/// The Crew screen's words that aren't a dialog's, in one place so tests
/// read the same text the screen shows.
enum CrewCopy {
    static let intro = "Share your routes with up to \(Access.crewLimit) helpers. Each helper runs your routes on their own iPhone, signed in to their own Apple Account. They see stops, addresses, phone numbers, and notes. They never see prices, invoices, or payments."
    static let paused = "Crew sharing is paused. Your PlowR Pro has ended, so helpers can't start a route. Work they already did still comes in. Subscribe again to pick up where you left off."
    static let turnedOffElsewhere = "Crew sharing was turned off on another of your devices, or in iCloud settings. Your own routes, clients, and records are not affected. Helpers you invited before are no longer connected; to share again, invite them again."
    static let syncOffHere = "iCloud sync is off on this device, so crew sharing can't run here. Turn it back on in Settings > Data & Backup."
    static let signedOut = "Sign in to iCloud in the Settings app to share routes with your crew."
    static let sharedRoutesNote = "Helpers see the routes that are switched on. New routes are shared unless you switch them off."
    static let noHelpers = "No helpers yet."
    /// Under "No helpers yet.": the route switches and Stop Sharing below it
    /// can read as "already sharing" when nobody is invited. It states the
    /// rule, not who can see what today: a removed helper's phone keeps its
    /// copy until it next connects, and a lapsed owner can't invite.
    static let nobodyInvited = "Your routes are shared only with people you invite."
    /// The list hasn't been read yet, or couldn't be: never "no helpers".
    static let checkingHelpers = "Checking who is invited…"
    static let helpersUnread = "Couldn't check who is invited. Check your connection, then open this screen again."
    static let helpersTitleUnknown = "Helpers"
    static let gettingReady = "Getting ready…"
    static let savingWork = "Saving your crew's work…"

    static func otherBusiness(companyName: String) -> String {
        let name = companyName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else {
            return "This iCloud account already shares routes for another business. One iCloud account can share one business's routes. To share this business instead, open the other business in PlowR and choose Stop Sharing."
        }
        return "This iCloud account already shares routes for \(name). One iCloud account can share one business's routes. To share this business instead, open \(name) in PlowR and choose Stop Sharing."
    }

    /// On Home's card, while iCloud is full and there are helpers.
    static let iCloudFull = "Your helpers' work can't reach you until there is space. It's safe on their phones."
    /// The same card when only the crew's zone has found iCloud full.
    static let iCloudFullAlone = "\(iCloudFull) Free up iCloud space, or get more, in Settings › your name › iCloud."

    static func helpersTitle(count: Int) -> String {
        "Helpers (\(count) of \(Access.crewLimit))"
    }

    /// Under Invite a Helper: nothing below the limit, why it's off at the
    /// limit, and what to do over it. Nobody is ever removed for the owner.
    static func limitNote(memberCount: Int) -> String? {
        let limit = Access.crewLimit
        if memberCount < limit { return nil }
        if memberCount == limit { return "PlowR Pro includes \(limit) helpers. Remove one to invite another." }
        return "You have \(memberCount) helpers. PlowR Pro includes \(limit). Remove \(memberCount - limit) to invite more."
    }

    /// Under the Helpers list while anyone on it is Invited: their link stays
    /// good, and they count, until the owner takes them off.
    static func invitedNote(_ members: [CrewMember]) -> String? {
        guard members.contains(where: { !$0.hasJoined }) else { return nil }
        return "People under Invited can join with their link until you remove them. They count toward your \(Access.crewLimit)."
    }

    static func oldItems(count: Int) -> String {
        "Shared items no longer in your routes: \(count)"
    }

    /// The Status line while sharing is on.
    static func statusLine(_ status: CrewSync.Status) -> String {
        switch status {
        case .sending: "Sending…"
        case .problem(.iCloudFull): "iCloud is full: helpers can't get changes or send work until there is space"
        case .problem(.couldNotSend(let code)): "iCloud refused a change (code \(code))"
        case .problem(.couldNotReachICloud): "Couldn't reach iCloud"
        default: "Up to date"
        }
    }

    /// Why sharing didn't start, said under Invite a Helper until the owner
    /// tries again. Nil when nothing went wrong.
    static func setupNote(_ status: CrewSync.Status) -> String? {
        switch status {
        case .problem(.couldNotReachICloud): "PlowR couldn't reach iCloud. Check your connection, then try again."
        case .problem(.needsPro): "Crew sharing needs PlowR Pro."
        case .problem(.iCloudFull): "Your iCloud storage is full, so crew sharing couldn't start. Free up space, then try again."
        case .problem(.couldNotSend(let code)): "iCloud refused the request (code \(code)). Try again in a few minutes."
        default: nil
        }
    }

    static let couldNotStart = "Crew sharing couldn't start. Check your connection, then try again."
    static let couldNotInvite = "PlowR couldn't prepare the invitation. Check your connection, then try again."
    static let couldNotRemove = "PlowR couldn't reach iCloud, so nobody was removed. Check your connection, then try again."
    static let couldNotStop = "PlowR couldn't reach iCloud, so sharing was not stopped. Check your connection, then try again."
    static let accountChanged = "Your Apple Account changed, so nothing was stopped. Try again."
    static let stillArriving = "Helpers' work is still arriving. Try again in a minute."

    /// The share's title, as the invitation shows it.
    nonisolated static func shareTitle(companyName: String) -> String {
        let name = companyName.trimmingCharacters(in: .whitespacesAndNewlines)
        return name.isEmpty ? "PlowR crew" : "\(name) crew"
    }

    /// Added to the route's delete question when helpers may have the route.
    static let deleteRouteLine = "It also comes off your helpers' phones."
    /// Added to Delete Everything's wording when this device knows a crew zone.
    static let deleteEverythingLine = "Crew sharing ends too: your routes come off every helper's phone."
}

/// The owner's side of crew sharing, for the screens: the Crew screen, the
/// route's Shared with Crew switch, and the questions asked before anything
/// is removed from a helper's phone.
///
/// It reads `CrewSync` (the zone and what is sent) and `CrewShares` (who is
/// invited), both of which tests and the simulator replace, so nothing here
/// needs iCloud. `CrewSync` doesn't publish what it knows about the zone:
/// `refresh()` reads it again, and the screens call that when they appear
/// and when crew sync's status changes.
///
/// **Nothing is removed from another device without the owner's answer.**
/// The calls that would (`remove`, `stopSharing`, old shared items, taking a
/// shared route back) are private; a screen asks (`ask…`, `unshare`), shows
/// the `CrewConfirmation` it gets back, and only `confirm` acts on one.
@MainActor
@Observable
final class CrewModel {
    static let shared = CrewModel(sync: .shared, makeStore: CrewModel.appStore)

    let sync: CrewSync
    /// Whether this device knows a crew zone exists: sharing is, or was, on.
    private(set) var knowsZone = false
    /// Records in the zone that the routes no longer want and this device
    /// never sent (`CrewSync.oldSharedItemCount`).
    private(set) var oldItemCount = 0
    /// Everyone invited or joined; never the owner.
    private(set) var members: [CrewMember] = []
    /// Whether `members` was read from iCloud since the zone was known.
    /// Until it is, a question that depends on "anyone invited?" is asked.
    private(set) var membersKnown = false
    /// The last read of the list failed (offline, usually).
    private(set) var membersReadFailed = false
    /// The read `refresh()` started when the zone became known, kept so a
    /// test can wait for it. Nil once no such read was ever started.
    private(set) var readOnZoneKnown: Task<Void, Never>?
    private var isReadingMembers = false
    /// Continue was tapped and the zone, the business record, or the share
    /// isn't ready yet.
    private(set) var isGettingReady = false
    /// The Crew screen is up. An invitation that gets ready after the owner
    /// left the screen is dropped, not shown at their next visit.
    @ObservationIgnored var screenIsUp = false {
        didSet {
            guard !screenIsUp else { return }
            invitation = nil
            // Its sheet went with it, and may not say that it closed.
            if sync.shareSheet == .up { readOnScreenGone = Task { await sharingSheetClosed() } }
        }
    }
    /// The read started when the screen went with the sharing sheet up, kept
    /// so a test can wait for it.
    @ObservationIgnored private(set) var readOnScreenGone: Task<Void, Never>?
    /// Remove, Stop Sharing, or old items is waiting for iCloud.
    private(set) var isWorking = false
    /// Something failed: said once, in an alert.
    var problem: String?
    /// Stop Sharing stopped nothing yet: something would be lost, and this asks.
    /// Kept while the screen is away, and good for no more than it names.
    var question: CrewConfirmation?
    /// The share is ready for the system's sharing sheet.
    var invitation: CrewInvitation? {
        didSet { if invitation != nil { sync.shareSheet = .up } }
    }

    @ObservationIgnored private let makeStore: @MainActor () -> any CrewShareStore
    @ObservationIgnored private var madeShares: CrewShares?
    /// Between two looks at whether the zone is confirmed yet.
    @ObservationIgnored private let pause: @MainActor () async -> Void
    @ObservationIgnored private let waitTries: Int

    init(sync: CrewSync, makeStore: @escaping @MainActor () -> any CrewShareStore,
         waitTries: Int = 100,
         pause: @escaping @MainActor () async -> Void = { try? await Task.sleep(for: .milliseconds(300)) }) {
        self.sync = sync
        self.makeStore = makeStore
        self.waitTries = waitTries
        self.pause = pause
    }

    /// The app's share store. Made only when a zone is known, which never
    /// happens in a release build, under tests, or in the offline demo.
    private static func appStore() -> any CrewShareStore {
        #if DEBUG
        if let demo = CrewDemo.current { return demo.shareStore }
        #endif
        return CloudCrewShareStore()
    }

    /// Reached only with a zone known (every caller checks), so the store,
    /// and with it the crew container, is never made before then.
    private var shares: CrewShares {
        if let madeShares { return madeShares }
        let shares = CrewShares(store: makeStore())
        madeShares = shares
        return shares
    }

    // MARK: What the screens read

    /// What the owner is waiting for, said over the screen.
    var progress: String? {
        isGettingReady ? CrewCopy.gettingReady : sync.isSavingWork ? CrewCopy.savingWork : nil
    }

    /// Crew sharing exists in this build and may use iCloud in this
    /// launch: never in a release build, under tests, or in the offline
    /// demo, whatever crew state a file on this device holds.
    var isAvailable: Bool { sync.mayUseICloud }

    /// Reads again what crew sync knows about the zone.
    ///
    /// The moment the zone becomes known with the list unread, the list is
    /// read: a zone found by the look, or saved by an invite that then
    /// failed, reaches the screen by a status change alone, and without a
    /// read the screen would say "Checking who is invited…" for good.
    func refresh() {
        let knewZone = knowsZone
        knowsZone = isAvailable && sync.knowsZone
        oldItemCount = knowsZone ? sync.oldSharedItemCount : 0
        if !knowsZone {
            members = []
            membersKnown = false
            membersReadFailed = false
            question = nil
        } else if !knewZone, !membersKnown, !isReadingMembers {
            readOnZoneKnown = Task { await refreshMembers() }
        }
    }

    /// Reads the people invited from iCloud's copy of the share. A failure
    /// keeps the last list on screen but no longer trusts it: another
    /// device may have invited someone since, so questions are asked.
    func refreshMembers() async {
        isReadingMembers = true
        defer { isReadingMembers = false }
        refresh()
        guard knowsZone else { return }
        let sheetCloses = sync.sheetCloses
        let answer = try? await shares.members()
        // The sharing sheet closed meanwhile: the read started then has the list.
        guard sheetCloses == sync.sheetCloses else { return }
        guard let list = answer else {
            membersKnown = false
            membersReadFailed = true
            return
        }
        membersReadFailed = false
        // Stop Sharing, or a zone deleted elsewhere, while iCloud answered.
        refresh()
        guard knowsZone else { return }
        sync.hearShare(shares.people)
        members = list
        membersKnown = true
    }

    /// The system's sheet closed. It can take people off as well as add them,
    /// and what it did is only known from the list: from the next one, if this
    /// read fails (`CrewSync.ShareSheet`).
    func sharingSheetClosed() async {
        if invitation == nil, sync.shareSheet == .up { sync.shareSheet = .closed }
        await refreshMembers()
    }

    /// The Crew screen appeared: a device that doesn't know the zone asks
    /// iCloud again, and the list is read.
    func appeared() async {
        sync.lookAgain()
        await refreshMembers()
    }

    func screenState(access: Access) -> CrewScreenState {
        switch sync.status {
        case .problem(.syncOffHere): return .syncOffHere
        case .problem(.notSignedIn): return .signedOut
        case .problem(.otherBusiness(let companyName)): return .otherBusiness(companyName: companyName)
        case .problem(.zoneDeleted): return .turnedOffElsewhere
        default: break
        }
        guard knowsZone else { return .notSetUp }
        return access.canShareWithCrew ? .on : .paused
    }

    /// Whether Settings' Crew row opens the Crew screen (otherwise the
    /// paywall): on Pro, or with a zone known, so an owner whose plan ended
    /// can still remove helpers and stop sharing.
    func opensCrewScreen(access: Access) -> Bool {
        access.canShareWithCrew || knowsZone
    }

    /// One more helper may be invited: on Pro and under the limit. Being at
    /// the limit is never a reason to show the paywall.
    func canInvite(access: Access) -> Bool {
        access.canAddCrewMember(memberCount: members.count)
    }

    /// Whether anyone may be invited or joined. Unknown counts as yes: a
    /// question too many is better than a route gone from a helper's phone
    /// with no question.
    var mayHaveHelpers: Bool {
        knowsZone && (!membersKnown || !members.isEmpty)
    }

    /// Whether the screen may say nobody is invited: only once iCloud's
    /// list was read and is empty. An unread list starts out empty too, and
    /// saying "no helpers" then would be false for an owner who has some.
    var knowsNobodyIsInvited: Bool {
        knowsZone && membersKnown && members.isEmpty
    }

    /// Whether deleting `route` also takes it off helpers' phones, for the
    /// delete question.
    func deletingReachesHelpers(_ route: PlowRoute) -> Bool {
        isAvailable && route.sharedWithCrew && mayHaveHelpers
    }

    // MARK: The invite

    /// Continue on What Helpers See: the owner's act that starts sharing.
    /// With no zone known it looks, makes the zone, publishes, and waits
    /// until iCloud has confirmed the zone and the business record; then it
    /// makes the share if there is none and hands it to the system's sheet
    /// (`invitation`). A failure says why and makes no share.
    func continueInvite(companyName: String, access: Access) async {
        guard isAvailable, !isGettingReady, canInvite(access: access) else { return }
        isGettingReady = true
        defer { isGettingReady = false }
        if !sync.isSharingConfirmed {
            if sync.knowsZone {
                await sync.publishNow()
            } else {
                await sync.startSharing()
            }
            guard await sharingIsConfirmed() else {
                refresh()
                problem = CrewCopy.setupNote(sync.status) ?? CrewCopy.couldNotStart
                return
            }
        }
        refresh()
        guard knowsZone else { return }
        do {
            let copy = try await shares.shareForInvite(title: CrewCopy.shareTitle(companyName: companyName))
            // Erased, or another Apple Account, while iCloud answered.
            refresh()
            guard knowsZone else { return }
            members = CrewMembers.list(from: copy.participants)
            membersKnown = true
            sync.hearShare(copy.participants)
            // The list as iCloud has it now may already be full (it couldn't
            // be read before, or another device invited someone): the
            // screen says so, and no sheet opens.
            guard canInvite(access: access) else { return }
            if let invitation = shares.invitation(for: copy) {
                if screenIsUp { self.invitation = invitation }
            } else {
                await refreshMembers()
            }
        } catch {
            problem = CrewCopy.couldNotInvite
        }
    }

    /// Waits for iCloud to confirm the zone and the business record. False
    /// when the setup failed (crew sync dropped it and says why) or took
    /// too long.
    private func sharingIsConfirmed() async -> Bool {
        for _ in 0..<waitTries {
            if sync.isSharingConfirmed { return true }
            if !sync.knowsZone && !sync.isSettingUp { return false }
            if sync.knowsZone, case .problem = sync.status { return false }
            await pause()
        }
        return sync.isSharingConfirmed
    }

    // MARK: Asking first

    /// Remove a helper, or cancel an invitation: the question to ask.
    func askToRemove(_ member: CrewMember) -> CrewConfirmation {
        .removeMember(member)
    }

    func askToStopSharing() -> CrewConfirmation {
        .stopSharing(helperCount: membersKnown ? members.count : nil)
    }

    func askToRemoveOldItems() -> CrewConfirmation? {
        oldItemCount > 0 ? .removeOldItems(count: oldItemCount) : nil
    }

    /// Switching a route's Shared with Crew on. Never a question: it shares
    /// more, and takes nothing from anyone.
    func share(_ route: PlowRoute) {
        setShared(true, on: route)
    }

    /// Switching it off. With anyone invited or joined, the question to ask
    /// (and the route stays shared until `confirm`); with nobody, it is
    /// switched off now and there is no question.
    func unshare(_ route: PlowRoute) -> CrewConfirmation? {
        guard route.sharedWithCrew else { return nil }
        if mayHaveHelpers { return .unshareRoute(id: route.id, name: route.name) }
        setShared(false, on: route)
        return nil
    }

    /// The owner answered yes to `confirmation`. `route` is the route an
    /// `unshareRoute` question was about.
    func confirm(_ confirmation: CrewConfirmation, route: PlowRoute? = nil) async {
        guard isAvailable else { return }
        switch confirmation {
        case .removeMember(let member):
            await remove(member)
        case .stopSharing:
            await stopSharing()
        case .stopSharingAnyway(let names):
            await stopSharing(losing: names)
        case .unshareRoute(let id, _):
            guard let route, route.id == id else { return }
            setShared(false, on: route)
        case .removeOldItems:
            isWorking = true
            await sync.removeOldSharedItems()
            isWorking = false
            refresh()
        }
    }

    private func setShared(_ shared: Bool, on route: PlowRoute) {
        guard route.sharedWithCrew != shared else { return }
        route.sharedWithCrew = shared
        // Saved now, so crew sync's next pass sends or takes back the route.
        try? route.modelContext?.save()
    }

    private func remove(_ member: CrewMember) async {
        refresh()
        guard knowsZone else { return }
        isWorking = true
        defer { isWorking = false }
        do {
            members = try await sync.takingOff(member.id) { try await shares.remove(member) }
            membersKnown = true
        } catch {
            problem = CrewCopy.couldNotRemove
        }
    }

    /// What helpers sent is taken in first. If something can't be, or more than
    /// the owner has said may go, nothing is stopped and they are asked.
    private func stopSharing(losing accepted: Set<String> = []) async {
        isWorking = true
        defer { isWorking = false }
        question = nil
        do {
            if case .wouldLose(let names) = try await sync.stopSharing(losing: accepted) {
                question = .stopSharingAnyway(losing: names)
            }
        } catch CrewSync.CouldNotCheck.stillArriving {
            problem = CrewCopy.stillArriving
        } catch CrewSync.CouldNotCheck.accountChanged {
            problem = CrewCopy.accountChanged
        } catch {
            problem = CrewCopy.couldNotStop
        }
        refresh()
    }
}
