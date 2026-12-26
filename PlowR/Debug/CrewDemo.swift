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
/// `progress` (seven routes, one for each thing a route can say of its helpers,
/// their last runs, and one who left), `nospace` (as `on`, iCloud full for
/// the crew's zone; `nospaceall`: for the app's own uploads too),
/// `full` (five helpers), `six` (over the limit), `elsewhere` (turned off
/// on another device), `other` (the zone holds another business), `syncoff`,
/// and `signedout`. Without `-PlowRDemoPro YES`, `on` shows as paused.
@MainActor
final class CrewDemo {
    enum State: String {
        case new, nohelpers, on, unsaved, full, six, work, workempty, progress, nospace, nospaceall, elsewhere, other, syncoff, signedout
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
        case .nohelpers, .on, .unsaved, .full, .six, .work, .workempty, .progress, .nospace, .nospaceall:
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
            if state == .progress { Self.addRuns(to: &saved, now: .now) }
            // As a share heard at an earlier launch: Home doesn't read it.
            saved.hearShare(Self.people(for: state)) { _ in false }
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

    /// An iCloud account that is there and has no room, for Home's card.
    var iCloudStatus: ICloudStatus? {
        guard state == .nospace || state == .nospaceall, let defaults = UserDefaults(suiteName: "PlowRDemoCrew") else { return nil }
        defaults.removePersistentDomain(forName: "PlowRDemoCrew")
        let health = SyncHealth(defaults: defaults)
        if state == .nospaceall {
            health.record(SyncEvent(kind: .exporting, started: .now - 7_200, ended: .now - 7_200, succeeded: false,
                                    error: SyncError(domain: CKError.errorDomain, code: CKError.Code.quotaExceeded.rawValue)))
        }
        return ICloudStatus(check: { .available }, databaseOpened: { true }, health: health, defaults: defaults)
    }

    private static func people(for state: State) -> [CrewParticipant] {
        let owner = CrewParticipant(id: "owner", isOwner: true, acceptance: .accepted, name: "You")
        var helpers = [
            CrewParticipant(id: "h1", acceptance: .accepted, name: "Sam Rivera"),
            CrewParticipant(id: "h2", acceptance: .pending, phone: "(603) 555-0142"),
            CrewParticipant(id: "h3", acceptance: .accepted, name: "Dana Whitcomb"),
            CrewParticipant(id: "h4", acceptance: .pending, email: "lee@example.com"),
            CrewParticipant(id: "h5", acceptance: .accepted, name: "Marcus Bell"),
            CrewParticipant(id: "h6", acceptance: .pending, phone: "(603) 555-0177")
        ]
        for index in helpers.indices where helpers[index].acceptance == .accepted { helpers[index].userRecordID = helpers[index].id }
        switch state {
        case .nohelpers: return [owner]
        case .on, .unsaved, .work, .workempty, .nospace, .nospaceall: return [owner] + helpers.prefix(2)
        case .progress:
            return [owner] + [helpers[0], helpers[2], helpers[4]] + ["Lee Ortiz", "Robin Vale"].map {
                CrewParticipant(id: $0, acceptance: .accepted, name: $0, userRecordID: $0)
            }
        case .full: return [owner] + helpers.prefix(5)
        case .six: return [owner] + helpers
        case .new, .elsewhere, .other, .syncoff, .signedout: return []
        }
    }
}

// MARK: - Helpers' progress

extension CrewDemo {
    private struct DemoRun {
        var route: Int, person: String, done: Int, startedHoursAgo: Double, heardMinutesAgo: Double, isEnded = false
    }

    private static let progressRoutes = ["Elm Street", "Hillside", "Lakeview", "Main Street", "North End", "Old Mill", "Park Avenue"]
    private static func routeID(_ index: Int) -> UUID { UUID(uuidString: "00000000-0000-4000-8000-00000000000\(index)") ?? UUID() }

    private static func addRuns(to saved: inout CrewSyncState, now: Date) {
        saved.names = [sam.id: sam.name, dana.id: dana.name, "h5": "Marcus Bell", "h9": "Jo Finch"]
        let runs = [
            DemoRun(route: 0, person: "h1", done: 3, startedHoursAgo: 2, heardMinutesAgo: 6),
            DemoRun(route: 1, person: "h3", done: 3, startedHoursAgo: 5, heardMinutesAgo: 180),
            DemoRun(route: 2, person: "h5", done: 5, startedHoursAgo: 16, heardMinutesAgo: 13 * 60),   // says nothing
            DemoRun(route: 3, person: "h5", done: 12, startedHoursAgo: 4, heardMinutesAgo: 15),
            DemoRun(route: 4, person: "h1", done: 11, startedHoursAgo: 3, heardMinutesAgo: 1, isEnded: true),
            DemoRun(route: 5, person: "h1", done: 1, startedHoursAgo: 2.5, heardMinutesAgo: 10),
            DemoRun(route: 5, person: "h3", done: 4, startedHoursAgo: 6, heardMinutesAgo: 20),
            DemoRun(route: 6, person: "h9", done: 4, startedHoursAgo: 1, heardMinutesAgo: 5)   // no longer on the crew
        ]
        for (index, run) in runs.enumerated() {
            let heard = now - run.heardMinutesAgo * 60
            let made = CrewRun(runID: "demo-\(index)", routeID: routeID(run.route).uuidString, routeName: progressRoutes[run.route],
                               memberID: run.person, memberName: "", startedAt: now - run.startedHoursAgo * 3_600,
                               endedAt: run.isEnded ? heard : nil, completedCount: run.done, totalStops: 12, updatedAt: heard)
            saved.inbox[made.recordName] = CrewInboxRecord(made.record, origin: CrewRecordOrigin(createdBy: run.person, changedBy: run.person,
                                                                                                 savedAt: heard))
        }
        // Its run has left iCloud. Robin Vale has none.
        saved.lastRuns["Lee Ortiz"] = CrewLastRun(routeName: "Elm Street", startedAt: now - 20 * 86_400)
        saved.left = [CrewPerson(id: "gone", name: "Priya Nolan")]
    }

    /// The routes those runs are of.
    private static func addProgressRoutes(in context: ModelContext) {
        let known = Set(((try? context.fetch(FetchDescriptor<PlowRoute>())) ?? []).map(\.id))
        guard !known.contains(routeID(0)),
              let client = (try? context.fetch(FetchDescriptor<Client>()))?.first(where: { $0.operatorID == DemoLaunch.operatorID }) else { return }
        for (index, name) in progressRoutes.enumerated() {
            let route = PlowRoute(name: name, operatorID: DemoLaunch.operatorID)
            route.id = routeID(index)
            context.insert(route)
            let stop = RouteStop(order: 0, client: client)
            context.insert(stop)
            stop.route = route
        }
        try? context.save()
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
        if current?.state == .progress { addProgressRoutes(in: context) }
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

    func accountID() async -> String? { "_demo" }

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
        let isFull = state == .nospace || state == .nospaceall
        later { handler in
            handler.handle(.willSend)
            handler.handle(.sent(saved: isFull ? [] : saves.compactMap { handler.record(named: $0) },
                                 failed: isFull ? saves.map { CrewFailedSave(name: $0, problem: .quotaExceeded) } : [],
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
