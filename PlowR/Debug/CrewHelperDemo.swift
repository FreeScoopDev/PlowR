#if DEBUG
import CloudKit
import Foundation
import SwiftData

/// A helper's screens from sample data, for checking and photographing them
/// in a simulator with no iCloud: launched with `-PlowRDemoHelper <state>`
/// beside `-PlowRDemo YES -PlowRDemoOffline YES -crewSyncDebugOn YES`, the
/// helper's sync runs on a stand-in engine that answers as iCloud would,
/// with its files in a temporary folder emptied at every launch. Nothing
/// reaches the crew container. Debug builds only.
///
/// States: `invite` (the join screen on a phone with no business),
/// `invitebusiness` (the same with a business signed in), `ownlink`,
/// `othercrew`, `refused`, `nocloud`, `offline`, `notplowr` (the join
/// window's answers; the three that need a Join are tapped at once),
/// `reading`, `unread`, `empty`, `on` (two routes), `stale`, `lapsed`,
/// `update`, and `signedout` (crew mode's Routes); `ended` (the ended
/// message), `business` (business mode on a crew: Settings' row),
/// `leave` (the Leave Crew question), `cantleave` (Leave with no iCloud),
/// `delete` (the helper's delete screen, with a business signed in), and
/// `signin` (the sign-in screen's way back). An invite state with
/// `-crewSyncDebugOn NO` shows the "Update PlowR" alert instead.
@MainActor
final class CrewHelperDemo {
    enum State: String {
        case invite, invitebusiness, ownlink, othercrew, refused, nocloud, offline, notplowr
        case reading, unread, empty, on, stale, lapsed, update, signedout
        case ended, business, leave, cantleave, delete, signin
    }

    /// The launch's sample state, or nil for an ordinary launch.
    static let current: CrewHelperDemo? = {
        guard DemoLaunch.isOn, DemoLaunch.isOffline,
              let state = UserDefaults.standard.string(forKey: "PlowRDemoHelper").flatMap({ State(rawValue: $0) })
        else { return nil }
        return CrewHelperDemo(state: state)
    }()

    static let zone = CrewZoneIdentity(name: CrewSync.zoneName, ownerName: "_demo-owner")
    static let otherZone = CrewZoneIdentity(name: CrewSync.zoneName, ownerName: "_demo-other-owner")
    static let company = "Green Valley Lawn Care"

    let state: State
    let files: CrewHelperFiles

    private init(state: State) {
        self.state = state
        files = CrewHelperFiles(root: FileManager.default.temporaryDirectory
            .appending(path: "PlowRDemoHelper", directoryHint: .isDirectory))
        try? files.eraseAll()
    }

    var dependencies: CrewHelperSync.Dependencies {
        let state = self.state
        return CrewHelperSync.Dependencies(files: files, skipsCloudKit: { false },
                                           makeEngine: { DemoCrewHelperEngine(state: state) })
    }

    /// The states with a business signed in.
    var signsIn: Bool { [.invitebusiness, .business, .delete].contains(state) }

    /// Crew mode opens on Settings.
    var startsInSettings: Bool { [.leave, .cantleave, .delete].contains(state) }

    private var settingsActionTaken = false

    /// Whether Settings should act out the state (ask to leave, tap Leave,
    /// open the delete screen): once a launch.
    func takeSettingsAction() -> Bool {
        guard startsInSettings, !settingsActionTaken else { return false }
        settingsActionTaken = true
        return true
    }

    /// The join window's answers that need a Join tap get one at once.
    var joinsAtOnce: Bool { [.refused, .nocloud, .offline].contains(state) }

    private var isInvite: Bool {
        [.invite, .invitebusiness, .ownlink, .othercrew, .refused, .nocloud, .offline, .notplowr].contains(state)
    }

    /// Writes the state's files and role, starts the helper's sync, and
    /// hands it the state's invite.
    func start() {
        let sync = CrewHelperSync.shared
        switch state {
        case .reading, .unread, .empty, .on, .lapsed, .update, .signedout, .business, .leave, .cantleave, .delete,
             .signin:
            var membership = CrewMembership(zone: Self.zone, joinedAt: Date())
            membership.companyName = Self.company
            membership.startFullFetch()
            try? files.save(membership)
        case .stale:
            prefillStale()
        case .othercrew:
            var membership = CrewMembership(zone: Self.otherZone, joinedAt: Date())
            membership.companyName = "Maple Ridge Property Care"
            membership.startFullFetch()
            try? files.save(membership)
        case .ended:
            try? files.save(CrewEnding(companyName: Self.company, reason: .ended))
        case .invite, .invitebusiness, .ownlink, .refused, .nocloud, .offline, .notplowr:
            break
        }
        let business: [State] = [.ended, .business, .signin]
        let role = (isInvite && state != .othercrew) || business.contains(state) ? UserRole.business : UserRole.crew
        UserDefaults.standard.set(role, forKey: UserRole.key)
        sync.start()
        guard isInvite else { return }
        // With the crew switch off, the same invite shows the update alert.
        CrewInvites.arrived(isAvailable: CrewFeature.isAvailable,
                            askToUpdate: { CrewJoinWindow.shared.askToUpdate(in: nil) },
                            take: { sync.received(invite) })
    }

    private var invite: CrewInvite {
        CrewInvite(containerID: state == .notplowr ? "iCloud.com.example.other" : CrewSync.containerID,
                   zoneName: Self.zone.name, zoneOwnerName: Self.zone.ownerName,
                   shareTitle: CrewCopy.shareTitle(companyName: Self.company), ownerName: "Jordan Avery",
                   isZoneWide: true, status: .pending, isOwner: state == .ownlink, permission: .readWrite)
    }

    /// A copy read at 6:40 this morning, which no read since has reached.
    private func prefillStale() {
        var membership = CrewMembership(zone: Self.zone, joinedAt: Date())
        membership.companyName = Self.company
        if let container = try? CrewHelperStore.container(in: files) {
            _ = try? CrewMaterializer(context: container.mainContext, appVersion: Self.appVersion)
                .apply(saved: Self.records(for: .stale), deleted: [], to: &membership)
        }
        membership.firstFetchDone = true
        membership.lastGoodFetchAt = Calendar.current.date(bySettingHour: 6, minute: 40, second: 0, of: Date())
        membership.engineState = Data([1])
        try? files.save(membership)
    }

    static var appVersion: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? ""
    }

    // MARK: The sample crew

    private static let mowing = "6B0A3C1E-0000-4000-8000-000000000001"
    private static let edging = "6B0A3C1E-0000-4000-8000-000000000002"
    private static let leaves = "6B0A3C1E-0000-4000-8000-000000000003"
    private static let monday = "6B0A3C1E-0000-4000-8000-0000000000A1"
    private static let downtown = "6B0A3C1E-0000-4000-8000-0000000000A2"

    /// What the zone holds in `state`.
    static func records(for state: State) -> [CrewRecord] {
        let business = CrewBusiness(businessID: "demo-business", companyName: company, phone: "603-555-0100",
                                    crewActive: state != .lapsed,
                                    minimumAppVersion: state == .update ? "99.0" : "").record
        guard state != .empty else { return [business] }
        let services = [(mowing, "Mowing"), (edging, "Edging"), (leaves, "Leaf Cleanup")].enumerated().map {
            CrewService(serviceID: $0.element.0, name: $0.element.1, category: "lawn", unitType: "flat",
                        unitLabel: "", isActive: true, sortOrder: $0.offset).record
        }
        let routes = [CrewRoute(routeID: monday, name: "Monday Mornings", createdAt: Date(timeIntervalSince1970: 1_700_000_000)).record,
                      CrewRoute(routeID: downtown, name: "Downtown Lots", createdAt: Date(timeIntervalSince1970: 1_700_100_000)).record]
        let stops: [(String, String, String, String, String, String, String, [String])] = [
            (monday, "Priya Nolan", "603-555-0142", "9 Quarry Bend, Claremont, NH 03743",
             "Dog in the back yard: close the gate.", "Gate code 4821", "", [mowing, edging]),
            (monday, "Casey Whitlock", "603-555-0143", "118 Tamarack St, Claremont, NH 03743",
             "", "Park on the street, not the drive.", "Small trimmer", [mowing]),
            (monday, "Lee Sandoval", "", "26 Foxglove Ter, Claremont, NH 03743", "", "", "", [mowing, leaves]),
            (downtown, "First Church lot", "603-555-0150", "12 Pleasant St, Claremont, NH 03743",
             "Start at the north entrance.", "", "Blower", [leaves])
        ]
        let stopRecords = stops.enumerated().map { index, stop in
            CrewStop(stopID: "6B0A3C1E-0000-4000-8000-0000000001\(String(format: "%02d", index))", routeID: stop.0,
                     order: index, clientID: UUID().uuidString, propertyID: "", name: stop.1, phone: stop.2,
                     address: stop.3, latitude: 43.37 + Double(index) / 100, longitude: -72.34, isCustomStop: false,
                     targetMinutes: 30, stopNotes: stop.4, placeNotes: stop.5, equipmentNotes: stop.6,
                     expectedServiceIDs: stop.7).record
        }
        return [business] + services + routes + stopRecords
    }
}

/// Answers as iCloud would for the state, at once. Reads bring the sample
/// crew; a read that hangs is the first read under way.
@MainActor
private final class DemoCrewHelperEngine: CrewHelperEngine {
    private let state: CrewHelperDemo.State
    private weak var handler: (any CrewHelperEngineHandler)?
    private var zone: CrewZoneIdentity?
    private var fresh = false

    init(state: CrewHelperDemo.State) {
        self.state = state
    }

    func accountStatus() async -> CrewHelperAccount {
        switch state {
        case .nocloud, .signedout: .none
        case .offline: .couldNotSay
        default: .available
        }
    }

    func accept(_ invite: CrewInvite, held: CrewHeldInvite?) async -> CrewAcceptAnswer { state == .refused ? .refused : .accepted }

    func start(zone: CrewZoneIdentity, state: Data?, handler: any CrewHelperEngineHandler) -> Bool {
        self.zone = zone
        self.handler = handler
        fresh = state == nil
        return true
    }

    func fetchNow() async throws {
        switch state {
        case .reading:
            try await Task.sleep(for: .seconds(3_600))
            throw CrewFetchProblem.couldNotReach
        case .unread, .stale:
            try? await Task.sleep(for: .milliseconds(300))
            throw CrewFetchProblem.couldNotReach
        default:
            guard let zone, let handler else { return }
            if fresh {
                fresh = false
                let records = CrewHelperDemo.records(for: state == .invite || state == .invitebusiness ? .on : state)
                handler.handle(.fetched(records: records.map { CrewCloudRecord.ckRecord(from: $0, zoneID: zone.zoneID) },
                                        deletions: []))
            }
            handler.handle(.zoneFetchEnded(zone, problem: nil))
            handler.handle(.stateUpdate(Data([1])))
        }
    }

    func lookForZone(_ zone: CrewZoneIdentity) async -> CrewHelperLook { .there }

    func leave(_ zone: CrewZoneIdentity) async -> CrewLeaveAnswer { state == .cantleave ? .couldNotAsk : .left }

    /// Nothing is sent: a job recorded here goes on waiting.
    func queue(saves names: [String]) {}

    func sendNow() async throws {}

    func whoAmI(_ zone: CrewZoneIdentity) async -> CrewHelperIdentity? {
        CrewHelperIdentity(memberID: "_demo-helper", memberName: "Sam Keene")
    }

    func stop() { handler = nil }

    func finishStopping() async {}
}
#endif
