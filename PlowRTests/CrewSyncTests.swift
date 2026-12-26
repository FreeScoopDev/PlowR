import CloudKit
import Foundation
import SwiftData
import Testing
import UIKit
@testable import PlowR

/// A sync engine that never reaches iCloud: it keeps what `CrewSync` asked
/// of it, and tests hand events to `CrewSync` themselves.
@MainActor
final class FakeCrewEngine: CrewEngine {
    var account: CrewAccountStatus = .available
    var startedWith: [Data?] = []
    var zoneSaves = 0
    var saves: [[String]] = []
    var deletes: [[String]] = []
    var deleteZoneCalls = 0
    /// Runs as iCloud deletes the zone.
    var onZoneDelete: (() -> Void)?
    var deleteZoneError: (any Error)?
    var stops = 0
    /// What iCloud answers a look with, and how often it was asked.
    var look = CrewZoneLook.noZone
    var looks = 0
    /// Stopped when the zone was deleted (it must be stopped first).
    var stoppedBeforeZoneDelete = false

    var allSaves: [String] { saves.flatMap { $0 } }
    var allDeletes: [String] { deletes.flatMap { $0 } }

    /// As iCloud's own check: asked from a cancelled task it fails, which
    /// reads as no account.
    func accountStatus() async -> CrewAccountStatus {
        await onAccountStatus?()
        return Task.isCancelled ? .unavailable : account
    }
    /// Runs as it is asked.
    var onAccountStatus: (() async -> Void)?
    /// Which account iCloud says it is, each time it is asked.
    var accountIDs: () -> String? = { "_owner" }
    func accountID() async -> String? { accountIDs() }
    func lookForZone() async -> CrewZoneLook {
        looks += 1
        return look
    }
    func start(state: Data?, handler: any CrewEngineHandler) {
        startedWith.append(state)
        self.handler = handler
    }
    func queueZoneSave() { zoneSaves += 1 }
    func queue(saves: [String], deletes: [String]) {
        if !saves.isEmpty { self.saves.append(saves) }
        if !deletes.isEmpty { self.deletes.append(deletes) }
    }
    /// What iCloud has of the records asked for by name; nil: it can't be asked.
    var answer: CrewRecordsAgain?
    var asked: [[String]] = []
    /// Runs as it is asked.
    var onFetch: (() -> Void)?
    func fetch(_ names: [String]) async throws -> CrewRecordsAgain {
        asked.append(names)
        onFetch?()
        guard let answer else { throw CKError(.networkUnavailable) }
        return answer
    }
    /// What a fetch of everything brings, between its beginning and its end.
    var onFetchNow: (() async -> Void)?
    var fetchNowError: (any Error)?
    var fetchesNow = 0
    /// A fetch cancelled by `stop` may have been over by then: it fails otherwise.
    var stoppedFetchEndsWell = false
    private weak var handler: (any CrewEngineHandler)?
    func fetchNow() async throws {
        guard handler != nil else { throw CKError(.networkUnavailable) }
        fetchesNow += 1
        let stopsBefore = stops
        handler?.handle(.willFetch)
        await onFetchNow?()
        // It is over, whether or not iCloud answered.
        handler?.handle(.didFetch)
        if stops != stopsBefore, !stoppedFetchEndsWell { throw CKError(.operationCancelled) }
        if let fetchNowError { throw fetchNowError }
    }
    func deleteZone() async throws {
        deleteZoneCalls += 1
        onZoneDelete?()
        stoppedBeforeZoneDelete = stops > 0
        if let deleteZoneError { throw deleteZoneError }
    }
    /// As the app's: no event comes after it, and a fetch still going on is cancelled.
    func stop() {
        stops += 1
        handler = nil
    }
}

/// Crew sharing's sync on the business's side (`CrewSync`), driven entirely
/// through `FakeCrewEngine`: no test reaches iCloud.
@MainActor
struct CrewSyncTests {
    @MainActor
    final class Harness {
        let container: ModelContainer
        let context: ModelContext
        let defaults: UserDefaults
        let suite: String
        let files: CrewSyncFiles
        var engines: [FakeCrewEngine] = []
        var skips = false
        var syncOff = false
        var plan: Access.Plan = .pro
        /// The PlowR on this device; another one is an update.
        var build = "2.2.0 1"
        var passes = 0
        /// What iCloud answers every engine's look with.
        var look = CrewZoneLook.noZone
        /// The app's own records have come from iCloud.
        var ownImportSucceeded = true
        /// Saves one report's job; a test makes it fail.
        var saveJob: @MainActor (ModelContext) throws -> Void = { try $0.save() }
        var onZoneDelete: (() -> Void)?
        /// Sets up an engine as it is made.
        var prepareEngine: ((FakeCrewEngine) -> Void)?
        /// iCloud has said nothing for a while; a test says how long that is.
        var quiet: @MainActor () async -> Void = { try? await Task.sleep(for: .seconds(600)) }
        /// When the last upload of the app's own records that worked began.
        var uploadBegan: Date?
        /// When one still running did.
        var runningUploadBegan: Date?
        /// What time it is; nil: the real one.
        var now: Date?
        /// How long this launch has lasted, whatever its clock says.
        var elapsed: Duration = .zero
        private let began = ContinuousClock.now
        /// A scheduled pass's wait: never over by itself in a test, unless
        /// a test opens a gate.
        var wait: @MainActor () async -> Void = { try? await Task.sleep(for: .seconds(600)) }

        init(switchOn: Bool = true) throws {
            suite = "CrewSyncTests-\(UUID().uuidString)"
            defaults = try #require(UserDefaults(suiteName: suite))
            defaults.set(switchOn, forKey: CrewSync.switchKey)
            files = CrewSyncFiles(root: FileManager.default.temporaryDirectory.appending(path: suite))
            container = try ModelContainer(for: Schema(PlowRApp.models),
                                           configurations: ModelConfiguration(isStoredInMemoryOnly: true,
                                                                              cloudKitDatabase: .none))
            container.mainContext.autosaveEnabled = false   // see ActiveRouteStoreTests.Harness
            context = container.mainContext
        }

        var engine: FakeCrewEngine? { engines.last }

        /// A `CrewSync` as the app makes one, for business "op". Another one
        /// on the same files is the same device after a relaunch.
        func makeSync(operatorID: String = "op") -> CrewSync {
            let dependencies = CrewSync.Dependencies(
                defaults: defaults, files: files,
                skipsCloudKit: { [unowned self] in skips },
                syncOff: { [unowned self] in syncOff },
                plan: { [unowned self] in
                    passes += 1
                    return plan
                },
                makeEngine: { [unowned self] in
                    let engine = FakeCrewEngine()
                    engine.look = look
                    engine.onZoneDelete = onZoneDelete
                    prepareEngine?(engine)
                    engines.append(engine)
                    return engine
                },
                build: { [weak self] in self?.build ?? "" },
                ownImportSucceeded: { [weak self] in self?.ownImportSucceeded ?? false },
                uploadBegan: { [weak self] in self?.uploadBegan },
                latestUploadBegan: { [weak self] in [self?.uploadBegan, self?.runningUploadBegan].compactMap { $0 }.max() },
                saveJob: { [weak self] in try self?.saveJob($0) },
                now: { [weak self] in self?.now ?? .now },
                instant: { [weak self] in self.map { $0.began + $0.elapsed } ?? .now },
                quiet: { [weak self] in await self?.quiet() },
                wait: wait)
            let sync = CrewSync(dependencies: dependencies)
            sync.configure(context: context, observingSaves: false)
            sync.operatorID = operatorID
            return sync
        }

        @discardableResult
        func service(_ name: String) -> ServiceItem {
            let item = ServiceItem(name: name, category: "lawn", unitType: "flat", pricePerUnit: 40, operatorID: "op")
            context.insert(item)
            return item
        }

        @discardableResult
        func route(_ name: String, clients: [String]) -> PlowRoute {
            let route = PlowRoute(name: name, operatorID: "op")
            context.insert(route)
            for (index, name) in clients.enumerated() {
                let client = Client(name: name, phone: "603-555-0101", address: "\(name) Road", operatorID: "op")
                context.insert(client)
                let stop = RouteStop(order: index, client: client)
                context.insert(stop)
                stop.route = route
            }
            return route
        }

        /// A business with a route of two stops, a service and a profile.
        func business() throws {
            let profile = BusinessProfile(operatorID: "op")
            profile.companyName = "Summit Grounds"
            context.insert(profile)
            service("Mowing")
            route("Monday", clients: ["Pat Doe", "Sam Roe"])
            try context.save()
        }

        /// What the zone should hold now.
        func wanted() throws -> [CrewRecord] {
            CrewProjector.records(operatorID: "op", routes: try context.fetch(FetchDescriptor<PlowRoute>()),
                                  clients: try context.fetch(FetchDescriptor<Client>()),
                                  catalog: try context.fetch(FetchDescriptor<ServiceItem>()),
                                  profile: try context.fetch(FetchDescriptor<BusinessProfile>()).first,
                                  access: Access(plan: plan, clientCount: 2),
                                  minimumAppVersion: CrewSync.minimumAppVersion)
        }

        func saved() -> CrewSyncState { files.load(for: "op") }

        /// This device already knows its zone (iCloud confirmed it at an
        /// earlier launch): what `makeSync` then starts from.
        func knowZone() throws {
            try files.save(CrewSyncState(zoneSaved: true), for: "op")
        }

        func removeFiles() {
            try? FileManager.default.removeItem(at: files.root)
            defaults.removePersistentDomain(forName: suite)
        }
    }

    // MARK: Publishing

    @Test func firstPublishMakesTheZoneAndSavesEverything() async throws {
        let harness = try Harness()
        defer { harness.removeFiles() }
        try harness.business()
        let sync = harness.makeSync()
        await sync.startSharing()

        let engine = try #require(harness.engine)
        #expect(engine.startedWith.count == 1)
        #expect(engine.zoneSaves == 1)
        let wanted = try harness.wanted().map(\.name)
        #expect(wanted.count == 5)   // business, route, two stops, service
        #expect(engine.allSaves == wanted)
        #expect(engine.allDeletes.isEmpty)
        let saved = Set(harness.saved().sent.keys)
        #expect(saved == Set(wanted))
        #expect(sync.status == .idle)
    }

    @Test func aSecondPassWithNoChangeSendsNothing() async throws {
        let harness = try Harness()
        defer { harness.removeFiles() }
        try harness.business()
        let sync = harness.makeSync()
        await sync.startSharing()
        sync.handle(.zoneSaved(zoneName: CrewSync.zoneName))
        let engine = try #require(harness.engine)
        let before = engine.saves.count
        await sync.publishNow()
        #expect(engine.saves.count == before)
        #expect(engine.deletes.isEmpty)
        #expect(engine.zoneSaves == 1)
        #expect(harness.engines.count == 1)
    }

    @Test func aChangedStopSendsOneSave() async throws {
        let harness = try Harness()
        defer { harness.removeFiles() }
        try harness.business()
        let sync = harness.makeSync()
        await sync.startSharing()
        let engine = try #require(harness.engine)

        let stop = try #require(try harness.context.fetch(FetchDescriptor<RouteStop>()).first)
        stop.stopNotes = "Gate code 1234"
        try harness.context.save()
        await sync.publishNow()

        let last = try #require(engine.saves.last)
        #expect(engine.saves.count == 2)
        #expect(last == [CrewRecordType.stop.name(stop.id.uuidString)])
    }

    @Test func aDeletedRouteSendsDeletes() async throws {
        let harness = try Harness()
        defer { harness.removeFiles() }
        try harness.business()
        let sync = harness.makeSync()
        await sync.startSharing()
        let engine = try #require(harness.engine)

        let route = try #require(try harness.context.fetch(FetchDescriptor<PlowRoute>()).first)
        let names = [CrewRecordType.route.name(route.id.uuidString)]
            + route.sortedStops.map { CrewRecordType.stop.name($0.id.uuidString) }
        harness.context.delete(route)
        try harness.context.save()
        await sync.publishNow()

        #expect(Set(engine.allDeletes) == Set(names))
        #expect(engine.allDeletes.count == 3)
        let saved = harness.saved()
        for name in names { #expect(saved.sent[name] == nil, "\(name) still counted as sent") }
    }

    /// Holds every scheduled pass's wait until `open()`.
    @MainActor
    final class Gate {
        private var waiting: [CheckedContinuation<Void, Never>] = []
        func wait() async { await withCheckedContinuation { waiting.append($0) } }
        func open() {
            let all = waiting
            waiting = []
            for continuation in all { continuation.resume() }
        }
        var count: Int { waiting.count }
    }

    @Test(.timeLimit(.minutes(1))) func burstsOfSavesFoldIntoOnePass() async throws {
        let harness = try Harness()
        defer { harness.removeFiles() }
        try harness.business()
        try harness.knowZone()
        let gate = Gate()
        harness.wait = { await gate.wait() }
        let sync = harness.makeSync()
        for _ in 0..<5 { sync.scheduleSync() }
        // Six waits: signing in the business schedules one too.
        var spins = 0
        while gate.count < 6 && spins < 10_000 {
            await Task.yield()
            spins += 1
        }
        try #require(gate.count == 6)
        gate.open()
        await sync.scheduledPass?.value
        #expect(harness.passes == 1)
        #expect(harness.engine?.saves.count == 1)
        // The scheduled pass ran as itself, not cancelled: iCloud's account
        // check answered, and it published.
        #expect(sync.status == .idle)
    }

    // MARK: Conflicts

    /// iCloud's copy, as a send's refusal brings it: the route renamed.
    private func serverCopy(of record: CrewRecord, name: String? = nil) -> CKRecord {
        var changed = record
        if let name { changed.fields["name"] = .text(name) }
        let zone = CKRecordZone.ID(zoneName: CrewSync.zoneName, ownerName: CKCurrentUserDefaultName)
        return CrewCloudRecord.ckRecord(from: changed, zoneID: zone)
    }

    @Test func aConflictTakesTheServerCopyAndSendsTheLocalFieldsAgain() async throws {
        let harness = try Harness()
        defer { harness.removeFiles() }
        try harness.business()
        let sync = harness.makeSync()
        await sync.startSharing()
        let engine = try #require(harness.engine)
        let route = try #require(try harness.wanted().first { $0.type == CrewRecordType.route.rawValue })

        let server = serverCopy(of: route, name: "Renamed by someone else")
        sync.handle(.sent(saved: [], failed: [CrewFailedSave(name: route.name, problem: .serverRecordChanged,
                                                             serverRecord: server)],
                          deleted: [], failedDeletes: [:]))

        #expect(engine.saves.last == [route.name])
        #expect(sync.serverCopyNames.contains(route.name))
        // What goes is the local fields, on iCloud's copy.
        let resent = try #require(sync.record(named: route.name))
        #expect(resent.recordID == server.recordID)
        #expect(resent["name"] as? String == "Monday")
    }

    @Test func aConflictWithTheSameFieldsSendsNothingMore() async throws {
        let harness = try Harness()
        defer { harness.removeFiles() }
        try harness.business()
        let sync = harness.makeSync()
        await sync.startSharing()
        let engine = try #require(harness.engine)
        let route = try #require(try harness.wanted().first { $0.type == CrewRecordType.route.rawValue })
        let sends = engine.saves.count

        sync.handle(.sent(saved: [], failed: [CrewFailedSave(name: route.name, problem: .serverRecordChanged,
                                                             serverRecord: serverCopy(of: route))],
                          deleted: [], failedDeletes: [:]))

        #expect(engine.saves.count == sends)
        #expect(sync.serverCopyNames.contains(route.name))
    }

    @Test func anOwnerRecordChangedInICloudIsPutBack() async throws {
        let harness = try Harness()
        defer { harness.removeFiles() }
        try harness.business()
        let sync = harness.makeSync()
        await sync.startSharing()
        let engine = try #require(harness.engine)
        let route = try #require(try harness.wanted().first { $0.type == CrewRecordType.route.rawValue })

        sync.handle(.fetched(records: [serverCopy(of: route, name: "Scribbled")], deletions: []))
        #expect(engine.saves.last == [route.name])
    }

    // MARK: Zones

    @Test func theZoneDeletedWipesTheStateAndStops() async throws {
        let harness = try Harness()
        defer { harness.removeFiles() }
        try harness.business()
        let sync = harness.makeSync()
        await sync.startSharing()
        sync.handle(.zoneSaved(zoneName: CrewSync.zoneName))
        let engine = try #require(harness.engine)

        sync.handle(.zoneDeleted(zoneName: CrewSync.zoneName))
        #expect(sync.status == .problem(.zoneDeleted))
        #expect(engine.stops == 1)
        let saved = harness.saved()
        #expect(saved.sent.isEmpty)
        #expect(saved.serverFields.isEmpty)
        #expect(saved.stoppedAfterZoneDelete)

        // Stopped: a later change makes no engine and sends nothing.
        harness.service("Edging")
        try harness.context.save()
        await sync.publishNow()
        #expect(harness.engines.count == 1)
        #expect(engine.saves.count == 1)
        // Also after a relaunch: it looks, finds no zone, and makes none.
        let relaunched = harness.makeSync()
        await relaunched.publishNow()
        let second = try #require(harness.engine)
        #expect(harness.engines.count == 2)
        #expect(second.looks == 1)
        #expect(second.startedWith.isEmpty)
        #expect(second.zoneSaves == 0)
        #expect(second.saves.isEmpty)
        #expect(relaunched.status == .problem(.zoneDeleted))
    }

    /// An engine starting afresh is told about a zone of this name deleted
    /// in the past (found on a real phone): not a reason to stop.
    @Test func aDeletionOfAZoneNeverConfirmedHereIsIgnored() async throws {
        let harness = try Harness()
        defer { harness.removeFiles() }
        try harness.business()
        let sync = harness.makeSync()
        await sync.startSharing()
        let engine = try #require(harness.engine)

        sync.handle(.zoneDeleted(zoneName: CrewSync.zoneName))
        #expect(sync.status != .problem(.zoneDeleted))
        #expect(engine.stops == 0)
        #expect(!harness.saved().stoppedAfterZoneDelete)
        // Nothing kept is lost and the zone save isn't queued again.
        #expect(engine.zoneSaves == 1)
        #expect(!harness.saved().sent.isEmpty)
        // Publishing carries on: the zone is confirmed and only the change is sent.
        sync.handle(.zoneSaved(zoneName: CrewSync.zoneName))
        harness.service("Edging")
        try harness.context.save()
        await sync.publishNow()
        #expect(harness.engines.count == 1)
        #expect(engine.zoneSaves == 1)
        #expect(engine.saves.count == 2)
        #expect(engine.saves.last?.count == 1)
    }

    /// A record iCloud confirmed proves the zone was there, even when the
    /// zone save's own confirmation never came: its deletion is real.
    @Test func aDeletionAfterAConfirmedRecordStops() async throws {
        let harness = try Harness()
        defer { harness.removeFiles() }
        try harness.business()
        let sync = harness.makeSync()
        await sync.startSharing()
        let engine = try #require(harness.engine)
        let route = try #require(try harness.wanted().first { $0.type == CrewRecordType.route.rawValue })
        sync.handle(.sent(saved: [serverCopy(of: route)], failed: [], deleted: [], failedDeletes: [:]))

        sync.handle(.zoneDeleted(zoneName: CrewSync.zoneName))
        #expect(sync.status == .problem(.zoneDeleted))
        #expect(engine.stops == 1)
        #expect(harness.saved().stoppedAfterZoneDelete)
    }

    @Test func anotherZonesEventsAreIgnored() async throws {
        let harness = try Harness()
        defer { harness.removeFiles() }
        try harness.business()
        let sync = harness.makeSync()
        await sync.startSharing()
        let engine = try #require(harness.engine)
        let route = try #require(try harness.wanted().first { $0.type == CrewRecordType.route.rawValue })

        // SwiftData's own zone deleted, a record and a deletion in it.
        sync.handle(.zoneDeleted(zoneName: "com.apple.coredata.cloudkit.zone"))
        let otherZone = CKRecordZone.ID(zoneName: "com.apple.coredata.cloudkit.zone", ownerName: CKCurrentUserDefaultName)
        var scribbled = route
        scribbled.fields["name"] = .text("Elsewhere")
        sync.handle(.fetched(records: [CrewCloudRecord.ckRecord(from: scribbled, zoneID: otherZone)],
                             deletions: [CrewDeletedRecord(zoneName: otherZone.zoneName, name: route.name,
                                                           type: route.type)]))

        #expect(sync.status == .idle)
        #expect(engine.stops == 0)
        #expect(engine.saves.count == 1)
        #expect(!harness.saved().stoppedAfterZoneDelete)
        #expect(!sync.serverCopyNames.contains(route.name))
    }

    /// A zone iCloud had confirmed and now can't find was deleted (another
    /// device's Delete Everything, iCloud's settings): never made again.
    @Test func aConfirmedZoneNotFoundStopsAsDeleted() async throws {
        let harness = try Harness()
        defer { harness.removeFiles() }
        try harness.business()
        let sync = harness.makeSync()
        await sync.startSharing()
        sync.handle(.zoneSaved(zoneName: CrewSync.zoneName))
        let engine = try #require(harness.engine)
        let route = try #require(try harness.wanted().first { $0.type == CrewRecordType.route.rawValue })

        sync.handle(.sent(saved: [], failed: [CrewFailedSave(name: route.name, problem: .zoneNotFound, serverRecord: nil)],
                          deleted: [], failedDeletes: [:]))
        #expect(engine.zoneSaves == 1)
        #expect(engine.saves.count == 1)
        #expect(engine.stops == 1)
        #expect(sync.status == .problem(.zoneDeleted))
        let saved = harness.saved()
        #expect(saved.stoppedAfterZoneDelete)
        #expect(saved.sent.isEmpty)
        // And a later pass makes nothing.
        await sync.publishNow()
        #expect(harness.engines.count == 1)
        #expect(engine.zoneSaves == 1)
    }

    /// A zone never confirmed may be made: then everything goes again.
    @Test func anUnconfirmedZoneNotFoundSendsEverythingAgain() async throws {
        let harness = try Harness()
        defer { harness.removeFiles() }
        try harness.business()
        let sync = harness.makeSync()
        await sync.startSharing()
        let engine = try #require(harness.engine)
        let first = try #require(engine.saves.first)
        let route = try #require(try harness.wanted().first { $0.type == CrewRecordType.route.rawValue })
        let scheduled = sync.scheduledPass

        sync.handle(.sent(saved: [], failed: [CrewFailedSave(name: route.name, problem: .zoneNotFound, serverRecord: nil)],
                          deleted: [], failedDeletes: [:]))
        #expect(harness.saved().sent.isEmpty)
        // A pass is on its way by itself.
        #expect(sync.scheduledPass != nil)
        #expect(sync.scheduledPass != scheduled)
        await sync.publishNow()
        #expect(engine.zoneSaves == 2)
        let again = try #require(engine.saves.last)
        #expect(engine.saves.count == 2)
        #expect(Set(again) == Set(first))
        #expect(!harness.saved().stoppedAfterZoneDelete)
    }

    /// A zone save that failed isn't asked again in the same send.
    @Test func aFailedZoneSaveWaitsForTheNextPass() async throws {
        let harness = try Harness()
        defer { harness.removeFiles() }
        try harness.business()
        let sync = harness.makeSync()
        await sync.startSharing()
        let engine = try #require(harness.engine)
        let route = try #require(try harness.wanted().first { $0.type == CrewRecordType.route.rawValue })
        let scheduled = sync.scheduledPass

        sync.handle(.willSend)
        sync.handle(.zoneSaveFailed(zoneName: CrewSync.zoneName, problem: .quotaExceeded))
        sync.handle(.sent(saved: [], failed: [CrewFailedSave(name: route.name, problem: .zoneNotFound, serverRecord: nil)],
                          deleted: [], failedDeletes: [:]))
        sync.handle(.didSend)
        #expect(engine.zoneSaves == 1)
        #expect(engine.saves.count == 1)
        #expect(sync.scheduledPass == scheduled)
        #expect(sync.status == .problem(.iCloudFull))
        // The owner's setup failed: nothing is made until they ask again,
        // and the reason is still said.
        #expect(!harness.saved().setupRequested)
        await sync.publishNow()
        #expect(harness.engines.count == 1)
        #expect(sync.status == .problem(.iCloudFull))
        await sync.startSharing()
        #expect(harness.engines.count == 2)
        #expect(harness.engine?.zoneSaves == 1)
    }

    @Test func iCloudFullIsSaidAndTheRecordIsOfferedAgain() async throws {
        let harness = try Harness()
        defer { harness.removeFiles() }
        try harness.business()
        let sync = harness.makeSync()
        await sync.startSharing()
        let engine = try #require(harness.engine)
        let route = try #require(try harness.wanted().first { $0.type == CrewRecordType.route.rawValue })

        sync.handle(.sent(saved: [], failed: [CrewFailedSave(name: route.name, problem: .quotaExceeded, serverRecord: nil)],
                          deleted: [], failedDeletes: [:]))
        #expect(sync.status == .problem(.iCloudFull))
        await sync.publishNow()
        #expect(engine.saves.last == [route.name])
    }

    // MARK: iCloud's copies

    /// A route made now, with a date finer than a millisecond.
    private func routeWithFineDate(_ harness: Harness) throws -> (record: CrewRecord, truncated: Date) {
        let route = try #require(try harness.context.fetch(FetchDescriptor<PlowRoute>()).first)
        route.createdAt = Date(timeIntervalSince1970: 1_765_000_000.123_456_7)
        try harness.context.save()
        let truncated = Date(timeIntervalSince1970: (route.createdAt.timeIntervalSince1970 * 1000).rounded(.down) / 1000)
        let record = try #require(try harness.wanted().first { $0.type == CrewRecordType.route.rawValue })
        return (record, truncated)
    }

    /// iCloud's copy of `record`, its dates cut to the millisecond as iCloud keeps them.
    private func iCloudCopy(of record: CrewRecord, createdAt: Date) -> CKRecord {
        let ck = serverCopy(of: record)
        ck["createdAt"] = createdAt
        return ck
    }

    @Test func iCloudsMillisecondDatesAreTheSameWhenFetched() async throws {
        let harness = try Harness()
        defer { harness.removeFiles() }
        try harness.business()
        let (route, truncated) = try routeWithFineDate(harness)
        let sync = harness.makeSync()
        await sync.startSharing()
        let engine = try #require(harness.engine)

        sync.handle(.fetched(records: [iCloudCopy(of: route, createdAt: truncated)], deletions: []))
        #expect(engine.saves.count == 1)
    }

    @Test func iCloudsMillisecondDatesAreTheSameInAConflict() async throws {
        let harness = try Harness()
        defer { harness.removeFiles() }
        try harness.business()
        let (route, truncated) = try routeWithFineDate(harness)
        let sync = harness.makeSync()
        await sync.startSharing()
        let engine = try #require(harness.engine)

        let server = iCloudCopy(of: route, createdAt: truncated)
        sync.handle(.sent(saved: [], failed: [CrewFailedSave(name: route.name, problem: .serverRecordChanged,
                                                             serverRecord: server)],
                          deleted: [], failedDeletes: [:]))
        #expect(engine.saves.count == 1)
        // And the next pass finds nothing changed.
        await sync.publishNow()
        #expect(engine.saves.count == 1)
    }

    /// A raw date whose cut value, floored again to whole milliseconds
    /// counted from 2001, comes back a millisecond low; and that copy.
    private func dateCutLowFrom2001() throws -> (raw: Date, server: Date) {
        for step in 0..<1000 {
            let raw = Date(timeIntervalSince1970: 1_765_000_000 + Double(step) / 1000 + 0.0004)
            let cut = CrewValue.wholeMilliseconds(raw)
            let server = Date(timeIntervalSinceReferenceDate:
                (cut.timeIntervalSinceReferenceDate * 1000).rounded(.down) / 1000)
            if server != cut { return (raw, server) }
        }
        Issue.record("No date found that comes back a millisecond low")
        throw CancellationError()
    }

    @Test func aDateCutAgainFrom2001IsTheSame() async throws {
        let harness = try Harness()
        defer { harness.removeFiles() }
        try harness.business()
        let (raw, server) = try dateCutLowFrom2001()
        let route = try #require(try harness.context.fetch(FetchDescriptor<PlowRoute>()).first)
        route.createdAt = raw
        try harness.context.save()
        let record = try #require(try harness.wanted().first { $0.type == CrewRecordType.route.rawValue })
        let sync = harness.makeSync()
        await sync.startSharing()
        let engine = try #require(harness.engine)

        sync.handle(.fetched(records: [iCloudCopy(of: record, createdAt: server)], deletions: []))
        #expect(engine.saves.count == 1)
        sync.handle(.sent(saved: [], failed: [CrewFailedSave(name: record.name, problem: .serverRecordChanged,
                                                             serverRecord: iCloudCopy(of: record, createdAt: server))],
                          deleted: [], failedDeletes: [:]))
        #expect(engine.saves.count == 1)
    }

    @Test func aServerCopyAMillisecondOffMatches() {
        let at = Date(timeIntervalSince1970: 1_765_000_000.123)
        let one = CrewRecord(type: .route, name: "route-1", fields: ["createdAt": .date(at)])
        let near = CrewRecord(type: .route, name: "route-1", fields: ["createdAt": .date(at.addingTimeInterval(0.001))])
        let far = CrewRecord(type: .route, name: "route-1", fields: ["createdAt": .date(at.addingTimeInterval(0.002))])
        #expect(one.matchesServerCopy(near))
        #expect(!one.matchesServerCopy(far))
        // Equality itself stays exact.
        #expect(one != near)
    }

    @Test func aStateFileFromTheFirstBuildKeepsWhatItHas() throws {
        let harness = try Harness()
        defer { harness.removeFiles() }
        // As the first build wrote it: no `pendingDeletes`.
        let json = #"{"zoneSaved":true,"stoppedAfterZoneDelete":true,"sent":{},"serverFields":{},"inbox":{}}"#
        try FileManager.default.createDirectory(at: harness.files.folder(for: "op"), withIntermediateDirectories: true)
        try Data(json.utf8).write(to: harness.files.stateFile(for: "op"))
        let state = harness.saved()
        #expect(state.zoneSaved)
        #expect(state.stoppedAfterZoneDelete)
        #expect(state.pendingDeletes.isEmpty)
    }

    @Test func anEmptyListComingBackAbsentIsTheSame() async throws {
        let harness = try Harness()
        defer { harness.removeFiles() }
        try harness.business()
        let sync = harness.makeSync()
        await sync.startSharing()
        let engine = try #require(harness.engine)
        let stop = try #require(try harness.wanted().first { $0.type == CrewRecordType.stop.rawValue })
        #expect(stop.fields["expectedServiceIDs"] == .textList([]))

        let server = serverCopy(of: stop)
        server["expectedServiceIDs"] = nil
        sync.handle(.fetched(records: [server], deletions: []))
        #expect(engine.saves.count == 1)
    }

    // MARK: Deletes

    @Test func aRefusedDeleteIsAskedAgainAtTheNextPass() async throws {
        let harness = try Harness()
        defer { harness.removeFiles() }
        try harness.business()
        let sync = harness.makeSync()
        await sync.startSharing()
        let engine = try #require(harness.engine)
        let item = try #require(try harness.context.fetch(FetchDescriptor<ServiceItem>()).first)
        let name = CrewRecordType.service.name(item.id.uuidString)
        harness.context.delete(item)
        try harness.context.save()
        await sync.publishNow()
        #expect(engine.allDeletes == [name])

        sync.handle(.sent(saved: [], failed: [], deleted: [], failedDeletes: [name: .other(code: 9)]))
        #expect(sync.status == .problem(.couldNotSend(code: 9)))
        #expect(harness.saved().pendingDeletes == [name])
        await sync.publishNow()
        #expect(engine.deletes.count == 2)
        #expect(engine.deletes.last == [name])
        // Confirmed: no longer owed, and the problem is cleared.
        sync.handle(.sent(saved: [], failed: [], deleted: [name], failedDeletes: [:]))
        #expect(harness.saved().pendingDeletes.isEmpty)
        await sync.publishNow()
        #expect(sync.status == .idle)
        #expect(engine.deletes.count == 2)
    }

    // MARK: When it does nothing

    @Test func switchedOffItMakesNothing() async throws {
        let harness = try Harness(switchOn: false)
        defer { harness.removeFiles() }
        try harness.business()
        let sync = harness.makeSync()
        sync.scheduleSync()
        await sync.startSharing()
        #expect(harness.engines.isEmpty)
        #expect(sync.status == .off)
        #expect(!harness.files.hasAny)
    }

    @Test func underTestsOrTheOfflineDemoItMakesNothing() async throws {
        let harness = try Harness()
        defer { harness.removeFiles() }
        try harness.business()
        harness.skips = true
        let sync = harness.makeSync()
        await sync.publishNow()
        await sync.startSharing()
        #expect(harness.engines.isEmpty)
        #expect(!harness.files.hasAny)
    }

    @Test func withSyncOffHereItPublishesNothing() async throws {
        let harness = try Harness()
        defer { harness.removeFiles() }
        try harness.business()
        harness.syncOff = true
        let sync = harness.makeSync()
        await sync.startSharing()
        #expect(harness.engines.isEmpty)
        #expect(sync.status == .problem(.syncOffHere))
    }

    @Test func signedOutOfICloudItSendsNothing() async throws {
        let harness = try Harness()
        defer { harness.removeFiles() }
        try harness.business()
        let sync = harness.makeSync()
        // The engine says no account before it starts.
        let engine = FakeCrewEngine()
        engine.account = .unavailable
        let dependencies = CrewSync.Dependencies(defaults: harness.defaults, files: harness.files,
                                                 skipsCloudKit: { false }, syncOff: { false }, plan: { .pro },
                                                 makeEngine: { engine })
        let signedOut = CrewSync(dependencies: dependencies)
        signedOut.configure(context: harness.context, observingSaves: false)
        signedOut.operatorID = "op"
        await signedOut.publishNow()
        #expect(engine.startedWith.isEmpty)
        #expect(engine.saves.isEmpty)
        #expect(signedOut.status == .problem(.notSignedIn))

        // Signed out while running: everything sent is forgotten, and the
        // crew's photos kept from that account go too.
        await sync.startSharing()
        let picture = harness.files.root.appending(path: "incoming.jpg")
        try Data([0xFF, 0xD8]).write(to: picture)
        let photo = CrewPhoto(photoID: "p1", reportID: "report-r1-s1", isBefore: true, takenAt: Date())
        let zone = CKRecordZone.ID(zoneName: CrewSync.zoneName, ownerName: CKCurrentUserDefaultName)
        sync.handle(.fetched(records: [CrewCloudRecord.ckRecord(from: photo.record, zoneID: zone, imageFile: picture)],
                             deletions: []))
        #expect(sync.photoFile(named: photo.recordName) != nil)
        sync.handle(.signedOut)
        #expect(sync.status == .problem(.notSignedIn))
        #expect(harness.saved().sent.isEmpty)
        #expect(sync.received.isEmpty)
        #expect(sync.photoFile(named: photo.recordName) == nil)
    }

    @Test func notOnProWithNoZoneItPublishesNothing() async throws {
        let harness = try Harness()
        defer { harness.removeFiles() }
        try harness.business()
        harness.plan = .lapsed
        let sync = harness.makeSync()
        await sync.publishNow()
        #expect(sync.status == .notSetUp)
        // The owner's tap, not on Pro: said, and no zone is made.
        await sync.startSharing()
        #expect(sync.status == .problem(.needsPro))
        #expect(!harness.saved().setupRequested)
        for engine in harness.engines {
            #expect(engine.startedWith.isEmpty)
            #expect(engine.zoneSaves == 0)
            #expect(engine.saves.isEmpty)
        }
    }

    @Test func aBusinessThatLapsesKeepsItsZoneUpToDate() async throws {
        let harness = try Harness()
        defer { harness.removeFiles() }
        try harness.business()
        let sync = harness.makeSync()
        await sync.startSharing()
        harness.plan = .lapsed
        await sync.publishNow()
        // Crew see the business paused.
        let engine = try #require(harness.engine)
        #expect(engine.saves.last == [CrewBusiness.recordName])
        let business = try #require(harness.saved().sent[CrewBusiness.recordName]?.record)
        #expect(try CrewBusiness(record: business).crewActive == false)
    }

    // MARK: Relaunch

    @Test func theStateSurvivesARelaunch() async throws {
        let harness = try Harness()
        defer { harness.removeFiles() }
        try harness.business()
        // Before: published, iCloud confirmed the zone, the engine's state kept.
        do {
            let before = harness.makeSync()
            await before.startSharing()
            before.handle(.zoneSaved(zoneName: CrewSync.zoneName))
            before.handle(.stateUpdate(Data("engine state".utf8)))
        }

        let after = harness.makeSync()
        await after.publishNow()
        let engine = try #require(harness.engines.last)
        #expect(harness.engines.count == 2)
        #expect(engine.startedWith == [Data("engine state".utf8)])
        // A device that knows its zone has nothing to ask.
        #expect(engine.looks == 0)
        #expect(engine.zoneSaves == 0)
        #expect(engine.saves.isEmpty)
    }

    @Test func eachBusinessHasItsOwnState() async throws {
        let harness = try Harness()
        defer { harness.removeFiles() }
        try harness.business()
        let sync = harness.makeSync()
        await sync.startSharing()
        sync.operatorID = "another"
        #expect(harness.files.load(for: "another").sent.isEmpty)
        #expect(!harness.files.load(for: "op").sent.isEmpty)
        #expect(harness.files.folder(for: "op") != harness.files.folder(for: "another"))
        #expect(!harness.files.folder(for: "op").path.contains("/op/"))
    }

    /// The file's data protection can't be read back on a simulator (it
    /// reports none); what can be checked is that the folder stays out of
    /// device backups, since the engine's state belongs to this install.
    @Test func theStateIsLeftOutOfBackups() async throws {
        let harness = try Harness()
        defer { harness.removeFiles() }
        try harness.business()
        await harness.makeSync().startSharing()
        #expect(FileManager.default.fileExists(atPath: harness.files.stateFile(for: "op").path))
        let values = try harness.files.root.resourceValues(forKeys: [.isExcludedFromBackupKey])
        #expect(values.isExcludedFromBackup == true)
    }

    // MARK: What crew send

    @Test func crewRecordsAreKeptAndNothingIsWrittenToTheStore() async throws {
        let harness = try Harness()
        defer { harness.removeFiles() }
        try harness.business()
        let sync = harness.makeSync()
        await sync.startSharing()
        let records = try harness.context.fetchCount(FetchDescriptor<ServiceRecord>())

        let zone = CKRecordZone.ID(zoneName: CrewSync.zoneName, ownerName: CKCurrentUserDefaultName)
        let report = CrewStopReport(runID: "r1", stopID: "s1", routeID: "x", clientID: "c", propertyID: "",
                                    clientName: "Pat Doe", address: "1 Main St", outcome: .done,
                                    cantServiceReason: "", startedAt: nil, finishedAt: nil, minutes: 12,
                                    arrivedAt: nil, leftAt: nil, completedServiceIDs: [], customItemNames: [],
                                    notes: "", memberID: "m", memberName: "Mike", appVersion: "2.2.0")
        let picture = harness.files.root.appending(path: "incoming.jpg")
        try FileManager.default.createDirectory(at: harness.files.root, withIntermediateDirectories: true)
        try Data([0xFF, 0xD8]).write(to: picture)
        let photo = CrewPhoto(photoID: "p1", reportID: report.recordName, isBefore: true, takenAt: Date())
        var later = report.record
        later.fields[CrewFormat.field] = .whole(CrewFormat.current + 1)
        let laterRecord = CrewRecord(type: later.type, name: "report-r2-s1", fields: later.fields)
        sync.handle(.fetched(records: [
            CrewCloudRecord.ckRecord(from: report.record, zoneID: zone),
            CrewCloudRecord.ckRecord(from: photo.record, zoneID: zone, imageFile: picture),
            CrewCloudRecord.ckRecord(from: laterRecord, zoneID: zone)
        ], deletions: []))

        #expect(sync.received.map(\.name) == [photo.recordName, report.recordName])
        let kept = try #require(sync.photoFile(named: photo.recordName))
        #expect(try Data(contentsOf: kept) == Data([0xFF, 0xD8]))
        #expect(try harness.context.fetchCount(FetchDescriptor<ServiceRecord>()) == records)
        #expect(!harness.context.hasChanges)
        // Kept across a relaunch, and gone when deleted in iCloud.
        #expect(harness.makeSync().received.count == 2)
        sync.handle(.fetched(records: [], deletions: [CrewDeletedRecord(zoneName: CrewSync.zoneName,
                                                                        name: photo.recordName, type: photo.record.type)]))
        #expect(sync.received.map(\.name) == [report.recordName])
        #expect(sync.photoFile(named: photo.recordName) == nil)
    }

    // MARK: Erasing

    @Test func deleteZoneStopsTheEngineThenDeletesTheZone() async throws {
        let harness = try Harness()
        defer { harness.removeFiles() }
        try harness.business()
        let sync = harness.makeSync()
        await sync.startSharing()
        let engine = try #require(harness.engine)
        try await sync.deleteZone()
        #expect(engine.deleteZoneCalls == 1)
        #expect(engine.stoppedBeforeZoneDelete)
        // Erased: a save during the erase can't bring the zone back.
        await sync.publishNow()
        #expect(engine.saves.count == 1)
        #expect(harness.engines.count == 1)
    }

    @Test func deleteZoneDoesNothingWhereNoZoneCanBe() async throws {
        let harness = try Harness(switchOn: false)
        defer { harness.removeFiles() }
        try await harness.makeSync().deleteZone()
        #expect(harness.engines.isEmpty)
        let skipping = try Harness()
        defer { skipping.removeFiles() }
        skipping.skips = true
        try await skipping.makeSync().deleteZone()
        #expect(skipping.engines.isEmpty)
    }

    @Test func aZoneDeleteIsOwedUntilConfirmed() async throws {
        let harness = try Harness()
        defer { harness.removeFiles() }
        try harness.business()
        let sync = harness.makeSync()
        await sync.startSharing()
        let engine = try #require(harness.engine)
        engine.deleteZoneError = CKError(.networkUnavailable)
        await #expect(throws: CKError.self) { try await sync.deleteZone() }
        #expect(harness.defaults.bool(forKey: CrewSync.zoneDeleteOwedKey))
        // The retry makes an engine of its own (the first was stopped).
        try await sync.deleteZone()
        let calls = harness.engines.map(\.deleteZoneCalls)
        #expect(calls == [1, 1])
        #expect(!harness.defaults.bool(forKey: CrewSync.zoneDeleteOwedKey))
    }

    @Test func aFailedZoneDeleteThrows() async throws {
        let harness = try Harness()
        defer { harness.removeFiles() }
        let sync = harness.makeSync()
        await sync.startSharing()
        let engine = try #require(harness.engine)
        engine.deleteZoneError = CKError(.networkUnavailable)
        await #expect(throws: CKError.self) { try await sync.deleteZone() }
    }

    @Test func eraseLocalStateRemovesEveryBusinesssState() async throws {
        let harness = try Harness()
        defer { harness.removeFiles() }
        try harness.business()
        let sync = harness.makeSync()
        await sync.startSharing()
        #expect(harness.files.hasAny)
        try sync.eraseLocalState()
        #expect(!FileManager.default.fileExists(atPath: harness.files.root.path))
        #expect(sync.status == .off)
        await sync.publishNow()
        #expect(harness.engines.count == 1)
    }
}

/// Where a crew invite arrives (`CrewInvites`), and that the scene delegate
/// added for it leaves links and windows to SwiftUI.
@MainActor
struct CrewInviteTests {
    @Test func anAppWindowGetsTheCrewSceneDelegate() {
        let own = UISceneConfiguration(name: "Own", sessionRole: .windowApplication)
        let configuration = PlowRAppDelegate.sceneConfiguration(for: .windowApplication, own: own)
        #expect(configuration.delegateClass == CrewSceneDelegate.self)
        #expect(configuration.name == nil)
        #expect(configuration.sceneClass == nil)
    }

    @Test func anyOtherSceneKeepsItsOwnConfiguration() {
        let own = UISceneConfiguration(name: "Own", sessionRole: .windowExternalDisplayNonInteractive)
        let configuration = PlowRAppDelegate.sceneConfiguration(for: .windowExternalDisplayNonInteractive, own: own)
        #expect(configuration === own)
        #expect(configuration.delegateClass == nil)
    }

    @Test func theSceneDelegateTakesOnlyInvites() {
        #expect(CrewSceneDelegate.instancesRespond(
            to: #selector(UIWindowSceneDelegate.windowScene(_:userDidAcceptCloudKitShareWith:))))
        // A cold launch's invite comes in here; the method reads only that.
        #expect(CrewSceneDelegate.instancesRespond(to: #selector(UISceneDelegate.scene(_:willConnectTo:options:))))
        // Each of these would take links, activities or restoration from SwiftUI.
        let taken: [Selector] = [
            #selector(UISceneDelegate.scene(_:openURLContexts:)),
            #selector(UISceneDelegate.scene(_:continue:)),
            #selector(UISceneDelegate.scene(_:willContinueUserActivityWithType:)),
            #selector(UISceneDelegate.stateRestorationActivity(for:)),
            #selector(UIWindowSceneDelegate.windowScene(_:performActionFor:completionHandler:))
        ]
        for selector in taken {
            #expect(!CrewSceneDelegate.instancesRespond(to: selector), "\(selector)")
        }
    }
}
