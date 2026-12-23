#if DEBUG
import CloudKit
import Foundation
import SwiftData
import UIKit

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
/// `signin` (the sign-in screen's way back); a helper's run: `run`
/// (mid-route), `runlast` (at the last stop), `record` (Record Job, with
/// photos), `recordfull` (with as many as a job may have), `recapsent`, `recapwaiting`, `recapfull` (the business's iCloud is full),
/// `received`, `sentwork` (one photo iCloud won't take), `otherrun` (someone else is running it),
/// `lapsedstart`, `firstroute` (the sheet before the first route), and
/// `unshared` (Record Job open, and its route goes some seconds later);
/// `runreceived` (back at a stop whose job the business has);
/// `endingfull` (the crew ended, and a full phone keeps its copy);
/// `rejoin` (the ended message, with work lost, and the invite tapped some
/// seconds later); and
/// jobs that didn't go: `unsent` (the crew ended first), `leaveunsent` (Leave
/// Crew with jobs waiting), and `otheraccount` (another Apple Account's). An invite state with
/// `-crewSyncDebugOn NO` shows the "Update PlowR" alert instead.
@MainActor
final class CrewHelperDemo {
    enum State: String {
        case invite, invitebusiness, ownlink, othercrew, refused, nocloud, offline, notplowr
        case reading, unread, empty, on, stale, lapsed, update, signedout
        case ended, business, leave, cantleave, delete, signin
        case run, runlast, record, recordfull, recapsent, recapwaiting, recapfull, received, sentwork
        case otherrun, lapsedstart, firstroute, unshared
        case unsent, leaveunsent, otheraccount, rejoin, endingfull, runreceived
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

    /// Takes nothing away: a phone with no room left.
    private final class FullPhone: FileManager, @unchecked Sendable {
        override func removeItem(at url: URL) throws { throw CocoaError(.fileWriteOutOfSpace) }
    }

    var dependencies: CrewHelperSync.Dependencies {
        let state = self.state
        var files = self.files
        if state == .endingfull { files.fileManager = FullPhone() }
        return CrewHelperSync.Dependencies(files: files, skipsCloudKit: { false },
                                           makeEngine: { DemoCrewHelperEngine(state: state) })
    }

    /// The states with a business signed in.
    var signsIn: Bool { [.invitebusiness, .business, .delete].contains(state) }

    /// Crew mode opens on Settings.
    var startsInSettings: Bool { [.leave, .cantleave, .delete, .leaveunsent].contains(state) }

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
             .signin, .run, .runlast, .record, .recordfull, .recapsent, .recapwaiting, .recapfull, .received, .sentwork,
             .otherrun, .lapsedstart, .firstroute, .unshared, .leaveunsent, .otheraccount, .runreceived:
            var membership = CrewMembership(zone: Self.zone, joinedAt: Date())
            membership.companyName = Self.company
            membership.firstRouteSeen = state != .firstroute
            membership.startFullFetch()
            try? files.save(membership)
            if state == .leaveunsent { recordJobs(by: Self.memberID) }
            if state == .otheraccount { recordJobs(by: "_demo-other-helper") }
        case .unsent:
            recordJobs(by: Self.memberID)
            try? files.save(CrewEnding(companyName: Self.company, reason: .ended))
        case .endingfull:
            var membership = CrewMembership(zone: Self.zone, joinedAt: Date())
            membership.companyName = Self.company
            membership.memberID = Self.memberID
            membership.endingPending = .ended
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
        case .rejoin:
            try? files.save(CrewEnding(companyName: Self.company, reason: .ended,
                                       lost: [.init(id: "stop1", name: "Casey Whitlock", photos: 2, why: .notDone)]))
            Task {
                try? await Task.sleep(for: .seconds(8))
                inviteArrives()
            }
        case .invite, .invitebusiness, .ownlink, .refused, .nocloud, .offline, .notplowr:
            break
        }
        let business: [State] = [.ended, .business, .signin, .unsent, .rejoin]
        let role = (isInvite && state != .othercrew) || business.contains(state) ? UserRole.business : UserRole.crew
        UserDefaults.standard.set(role, forKey: UserRole.key)
        sync.start()
        if isInvite { inviteArrives() }
    }

    private func inviteArrives() {
        // With the crew switch off, the same invite shows the update alert.
        CrewInvites.arrived(isAvailable: CrewFeature.isAvailable,
                            askToUpdate: { CrewJoinWindow.shared.askToUpdate(in: nil) },
                            take: { CrewHelperSync.shared.received(invite) })
    }

    static let memberID = "_demo-helper"

    /// Three jobs iCloud doesn't have, one with a photo.
    private func recordJobs(by member: String) {
        let outbox = CrewOutbox(files: files)
        let writer = CrewWriter(zone: Self.zone, memberID: member, memberName: "")
        let start = Date(timeIntervalSinceNow: -9_000)
        try? outbox.save(CrewRun(runID: "demo-run", routeID: Self.monday, routeName: "Monday Mornings", memberID: member,
                                 memberName: "", startedAt: start, endedAt: Date(), currentStopID: "", completedCount: 3,
                                 totalStops: 3, updatedAt: Date()), by: writer)
        for (index, name) in ["Priya Nolan", "Casey Whitlock", "Lee Sandoval"].enumerated() {
            let begun = start.addingTimeInterval(Double(index) * 1_800)
            var report = CrewStopReport(runID: "demo-run", stopID: "stop\(index)", routeID: Self.monday, clientID: "", propertyID: "",
                                        clientName: name, address: "", outcome: .done, startedAt: begun,
                                        finishedAt: begun.addingTimeInterval(1_500), arrivedAt: nil, leftAt: nil, notes: "",
                                        memberID: member, memberName: "", appVersion: Self.appVersion)
            report.minutes = 25
            report.completedServiceIDs = [Self.mowing]
            report.quantities = [""]
            report.serviceNames = ["Mowing"]
            try? outbox.save(report, by: writer)
            guard index == 0 else { continue }
            try? outbox.add(CrewJobPhoto(isBefore: false, takenAt: begun, picture: nil).record(for: report.recordName),
                            picture: Self.picture(0), by: writer)
        }
        try? files.save([CrewWorkNames(zone: Self.zone, companyName: Self.company, services: [Self.mowing: .init(name: "Mowing")], memberID: Self.memberID)])
    }

    // MARK: A helper's run

    private var startTaken = false
    private var jobTaken = false
    private var screenTaken = false

    /// Whether the route's page should tap Start Route: once a launch.
    func takeStart() -> Bool {
        guard [.otherrun, .lapsedstart, .firstroute].contains(state), !startTaken else { return false }
        startTaken = true
        return true
    }

    /// Whether the run screen should open Record Job: once a launch.
    func takeJob() -> Bool {
        guard [.record, .recordfull, .unshared].contains(state), !jobTaken else { return false }
        jobTaken = true
        return true
    }

    /// The screens the state opens on, with its route run as far as it says,
    /// once the sample copy is read. Nil for a state about something else.
    /// `endRun`: End Route as the screens do it, which opens the recap.
    func sampleScreen(_ sync: CrewHelperSync, endRun: () -> CrewRecap?) async -> [CrewDestination]? {
        let runs: [State] = [.run, .runreceived, .runlast, .record, .recordfull, .unshared, .recapsent, .recapwaiting, .recapfull, .received, .sentwork]
        let starts: [State] = [.otherrun, .lapsedstart, .firstroute]
        guard runs.contains(state) || starts.contains(state), !screenTaken else { return nil }
        screenTaken = true
        for _ in 0..<100 where !(sync.openRouteStore != nil && sync.knowsWho) {
            try? await Task.sleep(for: .milliseconds(100))
        }
        guard let store = sync.openRouteStore,
              let route = try? sync.container?.mainContext.fetch(FetchDescriptor<PlowRoute>())
                .first(where: { $0.name == "Monday Mornings" }) else { return nil }
        if starts.contains(state) { return [.route(id: route.id, name: route.name)] }
        guard store.start(route) else { return nil }
        func complete() {
            guard let stop = store.currentStop else { return }
            store.completeCurrentStop(expecting: stop.id, recordingServices: stop.expectedServiceIDs)
        }
        if ![.run, .runreceived, .runlast, .record, .recordfull, .unshared].contains(state) { addPhotos(3, store, sync) }
        complete()
        if state == .run { return [.run] }
        if state == .runreceived {
            comeBackReceived(to: route, store, sync)
            return [.run]
        }
        if [.record, .recordfull, .unshared].contains(state) {
            addPhotos(state == .recordfull ? CrewJobPhoto.atMost : 3, store, sync)
            if state == .unshared { unshareSoon(sync) }
            return [.run]
        }
        if let stop = store.currentStop { store.skipCurrentStop(expecting: stop.id, reason: "Gate locked") }
        if state == .runlast { return [.run] }
        complete()
        guard let recap = endRun() else { return nil }
        _ = await sync.sendNow()
        // A photo refused once is made smaller and tried again.
        if state == .sentwork { _ = await sync.sendNow() }
        return state == .sentwork ? [.sentWork] : [.recap(recap)]
    }

    /// The first stop's job is with the business, and the route comes to that
    /// stop again after the next.
    private func comeBackReceived(to route: PlowRoute, _ store: ActiveRouteStore, _ sync: CrewHelperSync) {
        let stops = route.sortedStops
        guard stops.count > 2, let entry = sync.outbox.entries().first(where: { $0.report != nil }) else { return }
        try? sync.outbox.confirm(entry.record.record, systemFields: Data([1]), as: entry.writer)
        try? sync.outbox.markReceived(report: entry.name, as: entry.writer)
        for (order, stop) in [stops[1], stops[0], stops[2]].enumerated() { stop.order = order }
        try? stops[0].modelContext?.save()
        store.validate()
        store.markCurrentStopSeen()
        store.completeCurrentStop(expecting: stops[1].id)
    }

    /// The business took the route back: the next read says so.
    private(set) var isUnshared = false

    private func unshareSoon(_ sync: CrewHelperSync) {
        Task {
            try? await Task.sleep(for: .seconds(8))
            sync.outbox.openJob?.form.newItem = "Raked"
            isUnshared = true
            await sync.refresh()
        }
    }

    /// The names of the first route's records.
    static var unsharedNames: [String] {
        [CrewRecordType.route.name(monday)] + (0..<3).map { CrewRecordType.stop.name("6B0A3C1E-0000-4000-8000-00000000010\($0)") }
    }

    /// Saves Record Job at the current stop with `count` drawn pictures: the
    /// first before, the rest after, and one with a label.
    private func addPhotos(_ count: Int, _ store: ActiveRouteStore, _ sync: CrewHelperSync) {
        guard let stop = store.currentStop,
              let catalog = try? sync.container?.mainContext.fetch(FetchDescriptor<ServiceItem>()) else { return }
        let job = CrewJobAtStop(at: stop, run: store.runID, catalog: catalog, outbox: sync.outbox)
        for service in job.form.services where stop.expectedServiceIDs.contains(service.id) { job.form.toggle(service) }
        for index in 0..<count {
            var photo = CrewJobPhoto(isBefore: index == 0, takenAt: Date(), picture: Self.picture(index))
            if index == 1 { photo.label = PhotoLabel.damage.rawValue }
            job.form.expectPhotos(1)
            job.form.arrived(photo)
        }
        _ = CrewJobSaving.save(job.form, in: job, store: store, outbox: sync.outbox)
    }

    /// A lawn under a sky, a little different each time.
    private static func picture(_ index: Int) -> Data {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        let size = CGSize(width: 1600, height: 1200)
        return UIGraphicsImageRenderer(size: size, format: format).jpegData(withCompressionQuality: 0.8) { context in
            UIColor(hue: 0.57, saturation: 0.35, brightness: 0.9, alpha: 1).setFill()
            context.fill(CGRect(origin: .zero, size: size))
            for stripe in 0..<8 {
                UIColor(hue: 0.28 + Double(index) * 0.01, saturation: 0.6, brightness: stripe.isMultiple(of: 2) ? 0.6 : 0.5, alpha: 1).setFill()
                context.fill(CGRect(x: stripe * 200, y: 500 + index * 40, width: 200, height: 700))
            }
        }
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
    private static let mulch = "6B0A3C1E-0000-4000-8000-000000000004"
    private static let monday = "6B0A3C1E-0000-4000-8000-0000000000A1"
    private static let downtown = "6B0A3C1E-0000-4000-8000-0000000000A2"

    /// What the zone holds in `state`.
    static func records(for state: State) -> [CrewRecord] {
        let business = CrewBusiness(businessID: "demo-business", companyName: company, phone: "603-555-0100",
                                    crewActive: state != .lapsed && state != .lapsedstart,
                                    minimumAppVersion: state == .update ? "99.0" : "").record
        guard state != .empty else { return [business] }
        let services = [(mowing, "Mowing"), (edging, "Edging"), (leaves, "Leaf Cleanup"), (mulch, "Mulch")].enumerated().map {
            CrewService(serviceID: $0.element.0, name: $0.element.1, category: "lawn",
                        unitType: $0.element.0 == mulch ? "perUnit" : "flat",
                        unitLabel: $0.element.0 == mulch ? "bags" : "", isActive: true, sortOrder: $0.offset).record
        }
        let routes = [CrewRoute(routeID: monday, name: "Monday Mornings", createdAt: Date(timeIntervalSince1970: 1_700_000_000)).record,
                      CrewRoute(routeID: downtown, name: "Downtown Lots", createdAt: Date(timeIntervalSince1970: 1_700_100_000)).record]
        let stops: [(String, String, String, String, String, String, String, [String])] = [
            (monday, "Priya Nolan", "603-555-0142", "9 Quarry Bend, Claremont, NH 03743",
             "Dog in the back yard: close the gate.", "Gate code 4821", "", [mowing, edging]),
            (monday, "Casey Whitlock", "603-555-0143", "118 Tamarack St, Claremont, NH 03743",
             "", "Park on the street, not the drive.", "Small trimmer", [mowing, mulch]),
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
        guard state == .otherrun else { return [business] + services + routes + stopRecords }
        let other = CrewRun(runID: "demo-other-run", routeID: monday, routeName: "Monday Mornings",
                            memberID: "_demo-other-helper", memberName: "Robin Tate",
                            startedAt: Date(timeIntervalSinceNow: -2_700), currentStopID: "", completedCount: 1, totalStops: 3,
                            updatedAt: Date(timeIntervalSinceNow: -300)).record
        return [business] + services + routes + stopRecords + [other]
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
            if CrewHelperDemo.current?.isUnshared == true {
                handler.handle(.fetched(records: [], deletions: CrewHelperDemo.unsharedNames.map { CrewHelperDeletion(zone: zone, name: $0) }))
            }
            handler.handle(.zoneFetchEnded(zone, problem: nil))
            handler.handle(.stateUpdate(Data([1])))
        }
    }

    func lookForZone(_ zone: CrewZoneIdentity) async -> CrewHelperLook { .there }

    func leave(_ zone: CrewZoneIdentity) async -> CrewLeaveAnswer { state == .cantleave ? .couldNotAsk : .left }

    private var queued: [String] = []

    func queue(saves names: [String]) {
        for name in names where !queued.contains(name) { queued.append(name) }
    }

    /// Sent in the states that show it; in any other, a job recorded here
    /// goes on waiting.
    func sendNow() async throws {
        guard let handler, let zone else { return }
        var names = queued
        switch state {
        case .recapsent, .received, .sentwork, .recapfull: break
        case .recapwaiting:
            // The first job alone gets through.
            names = names.filter { CrewRecordType.stopReport.id(fromName: $0) != nil }
                .filter { $0.hasSuffix("00") }
        default: return
        }
        queued.removeAll { names.contains($0) }
        let records = names.compactMap { handler.record(named: $0) }
        guard !records.isEmpty else { return }
        guard state != .recapfull else {
            handler.handle(.sent(saved: [], failed: records.map {
                CrewHelperFailedSave(name: $0.recordID.recordName, problem: .ownersICloudFull)
            }))
            return
        }
        // One photo iCloud won't take, however small.
        let refused = state == .sentwork
            ? records.last { CrewRecordType.photo.id(fromName: $0.recordID.recordName) != nil } : nil
        handler.handle(.sent(saved: records.filter { $0 !== refused },
                             failed: refused.map { [CrewHelperFailedSave(name: $0.recordID.recordName, problem: .tooLarge)] } ?? []))
        guard state == .received || state == .sentwork else { return }
        let reports = records.filter { $0.recordType == CrewRecordType.stopReport.rawValue }
        let receipts = (state == .received ? reports : Array(reports.prefix(1))).map {
            CrewReceipt(reportID: $0.recordID.recordName, importedAt: Date(), serviceRecordID: "",
                        revision: $0["revision"] as? Int ?? 0).record
        }
        handler.handle(.fetched(records: receipts.map { CrewCloudRecord.ckRecord(from: $0, zoneID: zone.zoneID) },
                                deletions: []))
    }

    func whoAmI(_ zone: CrewZoneIdentity) async -> CrewHelperIdentity? {
        CrewHelperIdentity(memberID: CrewHelperDemo.memberID, memberName: "Sam Keene")
    }

    func stop() { handler = nil }

    func finishStopping() async {}
}
#endif
