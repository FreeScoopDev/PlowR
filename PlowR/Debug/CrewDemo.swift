#if DEBUG
import CloudKit
import Foundation
import SwiftData
import UIKit

/// The Crew screen from sample data, for checking and photographing it in a
/// simulator with no iCloud: launched with `-PlowRDemoCrew <state>` beside
/// `-PlowRDemo YES -PlowRDemoOffline YES` (and `-crewSyncDebugOn YES`, the
/// Developer switch), crew sync runs on a stand-in engine that answers as
/// iCloud would, and the Helpers list comes from made-up people. Nothing
/// reaches the crew container. Debug builds only.
///
/// States: `new` (not set up), `nohelpers` (sharing on, nobody invited), `on` (two helpers, three old shared items),
/// `unsaved` (as `on`, and Stop Sharing finds two things it can't save),
/// `work` (as `on`, with a week of helpers' work that needs a look for every
/// reason there is: `sampleWork`), `workempty` (as `on`, with none),
/// `full` (five helpers), `six` (over the limit), `elsewhere` (turned off
/// on another device), `other` (the zone holds another business), `syncoff`,
/// and `signedout`. Without `-PlowRDemoPro YES`, `on` shows as paused.
@MainActor
final class CrewDemo {
    enum State: String {
        case new, nohelpers, on, unsaved, full, six, work, workempty, elsewhere, other, syncoff, signedout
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
        case .nohelpers, .on, .unsaved, .full, .six, .work, .workempty:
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
            if state == .work { Self.addWaitingWork(to: &saved, files: files, now: .now) }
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
        case .on, .unsaved, .work, .workempty: return [owner] + helpers.prefix(2)
        case .full: return [owner] + helpers.prefix(5)
        case .six: return [owner] + helpers
        case .new, .elsewhere, .other, .syncoff, .signedout: return []
        }
    }
}

// MARK: - Helpers' work

extension CrewDemo {
    /// Two of the sample's helpers, by the iCloud IDs their records carry.
    private static let sam = (id: "h1", name: "Sam Rivera"), dana = (id: "h3", name: "Dana Whitcomb")

    /// What is on this phone and not in the records: a job changed after it was
    /// deleted, one another device took in, photos with no job, and a record
    /// from a newer PlowR.
    private static func addWaitingWork(to saved: inout CrewSyncState, files: CrewSyncFiles, now: Date) {
        saved.names = [sam.id: sam.name, dana.id: dana.name]
        let old = now - 9 * 86_400
        func report(_ stop: String, _ client: String, at: Date) -> CrewStopReport {
            CrewStopReport(runID: "demo-run", stopID: stop, routeID: "", clientID: "", clientName: client, address: "",
                           outcome: .done, startedAt: at - 900, finishedAt: at, minutes: 15, completedServiceIDs: ["demo-1"], quantities: [""],
                           serviceNames: ["Salt walkway"], memberID: sam.id, memberName: sam.name, appVersion: "", revision: 2)
        }
        let origin = CrewRecordOrigin(createdBy: sam.id, changedBy: sam.id, savedAt: old)
        for (stop, client) in [("deleted", "Marcus Hale"), ("missing", "Tom Brewer")] {
            let made = report(stop, client, at: old), name = made.recordName
            saved.inbox[name] = CrewInboxRecord(made.record, origin: origin)
            saved.receipts[name] = CrewKeptReceipt(CrewReceipt(reportID: name, importedAt: old, serviceRecordID: "",
                                                               problem: stop == "deleted" ? CrewReceipt.removed : "",
                                                               revision: stop == "deleted" ? 1 : 2))
        }
        for index in 0..<2 {
            let photo = CrewPhoto(photoID: UUID().uuidString, reportID: "report-demo-nowhere", isBefore: false,
                                  takenAt: old + Double(index), capturedAt: old, captureSource: "camera", caption: "")
            saved.inbox[photo.recordName] = CrewInboxRecord(photo.record, origin: origin)
            let picture = UIGraphicsImageRenderer(size: CGSize(width: 400, height: 300)).jpegData(withCompressionQuality: 0.8) {
                UIColor.systemGreen.setFill()
                $0.fill(CGRect(x: 0, y: 0, width: 400, height: 300))
            }
            let folder = files.photosFolder(for: DemoLaunch.operatorID)
            try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try? picture.write(to: folder.appending(path: photo.recordName))
        }
        saved.unread["report-demo-newer"] = CrewUnreadRecord(type: CrewRecordType.stopReport.rawValue, name: "report-demo-newer",
                                                             reason: .newerFormat, build: "")
    }

    /// Helpers' jobs in the sample business, one for each reason a job needs a
    /// look, and some that need none. Once: the sample store may be kept.
    static func sampleWork(in context: ModelContext, now: Date = .now) {
        guard current?.state == .work else { return }
        // Missing work is only said once the business's own records have come.
        Task {
            try? await Task.sleep(for: .seconds(2))
            CrewSync.shared.ownImportSucceeded()
        }
        guard !CrewWork.hasAny(operatorID: DemoLaunch.operatorID, in: context) else { return }
        let clients = ((try? context.fetch(FetchDescriptor<Client>())) ?? []).filter { $0.operatorID == DemoLaunch.operatorID }
            .sorted { $0.name < $1.name }
        guard clients.count > 3 else { return }
        let plow = ServiceRecord.Line(serviceID: "demo-0", name: "Plow driveway", unitType: "flat", price: 60)
        let salt = ServiceRecord.Line(serviceID: "demo-1", name: "Salt walkway", unitType: "flat", price: 25)

        @discardableResult
        func job(_ key: String, _ client: Client?, hours: Double, by who: (id: String, name: String)? = sam, lines: [ServiceRecord.Line],
                 _ change: (ServiceRecord, inout CrewTakenIn) -> Void = { _, _ in }) -> ServiceRecord {
            let job = ServiceRecord(operatorID: DemoLaunch.operatorID, sourceKey: "stop:demo-crew:\(key)", source: .route)
            (job.runID, job.stopID, job.routeName) = ("demo-crew-\(who?.id ?? "own")", key, "Morning Loop")
            (job.clientID, job.clientName) = (client?.id.uuidString ?? "", client?.name ?? "")
            (job.propertyID, job.propertyAddress) = (job.clientID, client?.address ?? "18 Corner Lot Road")
            job.performedAt = now - hours * 3_600
            (job.startedAt, job.runDay, job.minutes) = (job.performedAt - 720, job.performedAt, 12)
            job.lines = lines
            if let who {
                (job.performedByID, job.performedByName, job.crewReportID) = (who.id, who.name, "report-demo-\(key)")
                var taken = CrewTakenIn(revision: 1)
                (taken.lines, taken.startedAt, taken.finishedAt, taken.minutes) = (lines, job.startedAt, job.performedAt, 12)
                change(job, &taken)
                job.takenIn = taken
                job.holdBillingIfNeeded()
            }
            context.insert(job)
            return job
        }

        job("plain", clients[0], hours: 2, lines: [plow])
        job("own", clients[1], hours: 5, by: nil, lines: [plow])
        job("both", clients[1], hours: 4, lines: [plow]) { job, _ in job.addReviews(["twoPeople", CrewHoldDay(of: job.performedAt, calendar: .current).stored]) }
        job("pass", clients[2], hours: 26, by: dana, lines: [plow]) { job, taken in
            (taken.passedAs, taken.passNote) = (CrewStopReport.Outcome.cantService.rawValue, "Gate locked")
            job.addReviews(["undone"])
        }
        job("hand", clients[3], hours: 27, lines: [salt]) { job, _ in job.addReviews(["otherHand", "clock"]) }
        var unpriced = ServiceRecord.Line(serviceID: "gone", name: "Rake beds", unitType: "flat", price: 0)
        unpriced.needsPrice = true
        job("price", clients[0], hours: 50, by: dana, lines: [plow, unpriced])
        job("changed", clients[2], hours: 122, lines: [plow]) { job, taken in
            (taken.notApplied, taken.notRemoved, taken.timesNotApplied) = ([salt], [plow], true)
            job.addReviews(["changed"])
        }
        job("ticked", clients[3], hours: 123, by: dana, lines: [plow]) { job, taken in
            (taken.keepsVisitsLines, taken.notApplied) = (true, [salt])
            job.addReviews(["changed"])
        }
        let invoice = Proposal(operatorID: DemoLaunch.operatorID, client: clients[0])
        invoice.invoiceNumber = "1042"
        context.insert(invoice)
        job("invoiced", clients[0], hours: 98, lines: [plow]) { job, taken in
            job.invoiceID = invoice.id.uuidString
            taken.notApplied = [salt]
            job.addReviews(["changed"])
        }
        job("stray", nil, hours: 99, lines: [unpriced])

        let check = TriggerCheck(operatorID: DemoLaunch.operatorID, clientID: clients[1].id.uuidString, clientName: clients[1].name,
                                 placeID: clients[1].id.uuidString, day: now - 28 * 3_600)
        (check.checkedAt, check.sourceRaw, check.performedByName) = (now - 28 * 3_600, "stop", sam.name)
        context.insert(check)
        let missed = MissedStop(operatorID: DemoLaunch.operatorID, clientID: clients[3].id.uuidString, clientName: clients[3].name,
                                placeID: clients[3].id.uuidString, day: now - 29 * 3_600)
        (missed.reportedAt, missed.reason, missed.performedByName) = (now - 29 * 3_600, "Gate locked", dana.name)
        context.insert(missed)
        try? context.save()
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
