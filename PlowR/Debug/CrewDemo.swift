#if DEBUG
import CloudKit
import Foundation

/// The Crew screen from sample data, for checking and photographing it in a
/// simulator with no iCloud: launched with `-PlowRDemoCrew <state>` beside
/// `-PlowRDemo YES -PlowRDemoOffline YES` (and `-crewSyncDebugOn YES`, the
/// Developer switch), crew sync runs on a stand-in engine that answers as
/// iCloud would, and the Helpers list comes from made-up people. Nothing
/// reaches the crew container. Debug builds only.
///
/// States: `new` (not set up), `nohelpers` (sharing on, nobody invited), `on` (two helpers, three old shared items),
/// `unsaved` (as `on`, and Stop Sharing finds two things it can't save),
/// `full` (five helpers), `six` (over the limit), `elsewhere` (turned off
/// on another device), `other` (the zone holds another business), `syncoff`,
/// and `signedout`. Without `-PlowRDemoPro YES`, `on` shows as paused.
@MainActor
final class CrewDemo {
    enum State: String {
        case new, nohelpers, on, unsaved, full, six, elsewhere, other, syncoff, signedout
    }

    /// The launch's sample crew, or nil for an ordinary launch.
    static let current: CrewDemo? = {
        guard DemoLaunch.isOn, DemoLaunch.isOffline,
              let state = UserDefaults.standard.string(forKey: "PlowRDemoCrew").flatMap({ State(rawValue: $0) })
        else { return nil }
        return CrewDemo(state: state)
    }()

    let state: State
    let shareStore: any CrewShareStore
    private let files: CrewSyncFiles

    private init(state: State) {
        self.state = state
        // Its own folder, emptied at every launch: never the app's crew state.
        files = CrewSyncFiles(root: FileManager.default.temporaryDirectory.appending(path: "PlowRDemoCrew"))
        try? files.eraseAll()
        shareStore = DemoCrewShareStore(participants: Self.people(for: state))
        var saved = CrewSyncState()
        switch state {
        case .nohelpers, .on, .unsaved, .full, .six:
            saved.zoneSaved = true
            if state == .unsaved {
                for name in ["report-demo-1", "photo-demo-1"] {
                    let type: CrewRecordType = name.hasPrefix("photo") ? .photo : .stopReport
                    saved.unread[name] = CrewUnreadRecord(type: type.rawValue, name: name, reason: .newerFormat, build: "")
                }
            }
            if state == .on {
                for name in ["route-old-1", "stop-old-1", "stop-old-2"] { saved.serverFields[name] = Data() }
            }
        case .elsewhere:
            saved.stoppedAfterZoneDelete = true
        case .new, .other, .syncoff, .signedout:
            break
        }
        try? files.save(saved, for: DemoLaunch.operatorID)
    }

    var syncDependencies: CrewSync.Dependencies {
        let state = self.state
        return CrewSync.Dependencies(
            files: files,
            skipsCloudKit: { false },
            syncOff: { state == .syncoff },
            makeEngine: { DemoCrewEngine(state: state) },
            wait: { try? await Task.sleep(for: .milliseconds(200)) })
    }

    private static func people(for state: State) -> [CrewParticipant] {
        let owner = CrewParticipant(id: "owner", isOwner: true, acceptance: .accepted, name: "You")
        let helpers = [
            CrewParticipant(id: "h1", acceptance: .accepted, name: "Sam Rivera"),
            CrewParticipant(id: "h2", acceptance: .pending, phone: "(603) 555-0142"),
            CrewParticipant(id: "h3", acceptance: .accepted, name: "Dana Whitcomb"),
            CrewParticipant(id: "h4", acceptance: .pending, email: "lee@example.com"),
            CrewParticipant(id: "h5", acceptance: .accepted, name: "Marcus Bell"),
            CrewParticipant(id: "h6", acceptance: .pending, phone: "(603) 555-0177")
        ]
        switch state {
        case .nohelpers: return [owner]
        case .on, .unsaved: return [owner] + helpers.prefix(2)
        case .full: return [owner] + helpers.prefix(5)
        case .six: return [owner] + helpers
        case .new, .elsewhere, .other, .syncoff, .signedout: return []
        }
    }
}

/// Answers as iCloud would, always yes, and at once but for a fetch.
@MainActor
private final class DemoCrewEngine: CrewEngine {
    private let state: CrewDemo.State
    private weak var handler: (any CrewEngineHandler)?
    private let zoneID = CKRecordZone.ID(zoneName: CrewSync.zoneName, ownerName: CKCurrentUserDefaultName)

    init(state: CrewDemo.State) {
        self.state = state
    }

    func accountStatus() async -> CrewAccountStatus { state == .signedout ? .unavailable : .available }

    func lookForZone() async -> CrewZoneLook {
        guard state == .other else { return .noZone }
        let record = CKRecord(recordType: CrewRecordType.business.rawValue,
                              recordID: CKRecord.ID(recordName: CrewBusiness.recordName, zoneID: zoneID))
        record["businessID"] = CrewBusiness.id(for: "another-business")
        record["companyName"] = "Maple Ridge Property Care"
        return .zone(business: record)
    }

    func start(state: Data?, handler: any CrewEngineHandler) { self.handler = handler }

    func queueZoneSave() {
        later { $0.handle(.zoneSaved(zoneName: CrewSync.zoneName)) }
    }

    func queue(saves: [String], deletes: [String]) {
        later { handler in
            handler.handle(.willSend)
            handler.handle(.sent(saved: saves.compactMap { handler.record(named: $0) }, failed: [],
                                 deleted: deletes, failedDeletes: [:]))
            handler.handle(.didSend)
        }
    }

    func fetch(_ names: [String]) async throws -> CrewRecordsAgain { CrewRecordsAgain() }

    /// The one that takes a moment, so what is said meanwhile can be seen.
    func fetchNow() async throws {
        handler?.handle(.willFetch)
        try await Task.sleep(for: .seconds(2))
        handler?.handle(.didFetch)
    }

    func deleteZone() async throws {}

    func stop() { handler = nil }

    /// After the caller has finished: crew sync isn't re-entered mid-pass.
    private func later(_ work: @escaping @MainActor (any CrewEngineHandler) -> Void) {
        Task { @MainActor [weak self] in
            guard let handler = self?.handler else { return }
            work(handler)
        }
    }
}

/// Made-up people. An invite adds one more "Invited" person, as the
/// system's sheet would.
@MainActor
private final class DemoCrewShareStore: CrewShareStore {
    private var participants: [CrewParticipant]
    private var invited = 0

    init(participants: [CrewParticipant]) {
        self.participants = participants
    }

    func fetch() async throws -> CrewShareCopy? {
        participants.isEmpty ? nil : CrewShareCopy(participants: participants)
    }

    func create(title: String) async throws -> CrewShareCopy {
        participants = [CrewParticipant(id: "owner", isOwner: true, acceptance: .accepted, name: "You")]
        return CrewShareCopy(participants: participants)
    }

    func save(_ copy: CrewShareCopy, removing participantID: String) async throws -> CrewShareCopy {
        participants.removeAll { $0.id == participantID }
        return CrewShareCopy(participants: participants)
    }

    func invitation(for copy: CrewShareCopy) -> CrewInvitation? {
        invited += 1
        participants.append(CrewParticipant(id: "invited-\(invited)", acceptance: .pending,
                                            phone: "(603) 555-01\(50 + invited)"))
        return nil
    }
}
#endif
