import CloudKit
import Foundation
import SwiftData
import Testing
@testable import PlowR

/// Whose crew zone it is, and who may make it (`CrewSync`): the gate, the
/// look before writing, another business's zone, the way back after a zone
/// delete, old shared items, and the route's own switch. All through
/// `FakeCrewEngine`: no test reaches iCloud.
@MainActor
struct CrewOwnerRulesTests {
    typealias Harness = CrewSyncTests.Harness

    private let zone = CKRecordZone.ID(zoneName: CrewSync.zoneName, ownerName: CKCurrentUserDefaultName)

    /// A `business` record as iCloud holds it, for the business signed in
    /// as `operatorID` (nil: written before records said whose they were).
    private func businessInICloud(of operatorID: String?, companyName: String = "Summit Grounds") -> CKRecord {
        let business = CrewBusiness(businessID: operatorID.map { CrewBusiness.id(for: $0) } ?? "",
                                    companyName: companyName, phone: "", crewActive: true,
                                    minimumAppVersion: CrewSync.minimumAppVersion)
        var record = business.record
        if operatorID == nil { record.fields["businessID"] = nil }
        return CrewCloudRecord.ckRecord(from: record, zoneID: zone)
    }

    /// Nothing was asked of `engine` beyond a look.
    private func expectUntouched(_ engine: FakeCrewEngine) {
        #expect(engine.startedWith.isEmpty)
        #expect(engine.zoneSaves == 0)
        #expect(engine.saves.isEmpty)
        #expect(engine.deletes.isEmpty)
        #expect(engine.deleteZoneCalls == 0)
    }

    // MARK: The zone is made only by the owner's tap

    /// Available, no zone in iCloud, no tap: nothing is made. Also a
    /// reinstall or a new phone after the zone was deleted elsewhere: it
    /// can't bring the zone back.
    @Test func availableAloneMakesNoZoneAndSendsNothing() async throws {
        let harness = try Harness()
        defer { harness.removeFiles() }
        try harness.business()
        let sync = harness.makeSync()
        await sync.publishNow()

        let engine = try #require(harness.engine)
        #expect(engine.looks == 1)
        expectUntouched(engine)
        #expect(engine.stops == 1)
        #expect(sync.status == .notSetUp)
        #expect(!sync.knowsZone)
        #expect(harness.saved().sent.isEmpty)

        // A store save later: the look isn't made again, and nothing is read.
        let passes = harness.passes
        harness.service("Edging")
        try harness.context.save()
        await sync.publishNow()
        #expect(harness.engines.count == 1)
        #expect(harness.passes == passes)
        #expect(sync.status == .notSetUp)
    }

    @Test func theCrewScreenAppearingLooksAgain() async throws {
        let harness = try Harness()
        defer { harness.removeFiles() }
        try harness.business()
        let sync = harness.makeSync()
        await sync.publishNow()
        sync.lookAgain()
        await sync.publishNow()
        #expect(harness.engines.count == 2)
        #expect(harness.engine?.looks == 1)
        #expect(sync.status == .notSetUp)
    }

    @Test func theOwnersTapMakesTheZoneAndPublishes() async throws {
        let harness = try Harness()
        defer { harness.removeFiles() }
        try harness.business()
        let sync = harness.makeSync()
        await sync.publishNow()
        await sync.startSharing()

        let engine = try #require(harness.engine)
        // The tap looks again before it makes anything.
        #expect(engine.looks == 1)
        #expect(engine.startedWith.count == 1)
        #expect(engine.zoneSaves == 1)
        let wanted = try harness.wanted().map(\.name)
        #expect(engine.allSaves == wanted)
        #expect(harness.saved().setupRequested)
        // Confirmed: the setup is over.
        sync.handle(.zoneSaved(zoneName: CrewSync.zoneName))
        #expect(!harness.saved().setupRequested)
        #expect(sync.knowsZone)
    }

    /// The app was ended while the owner's setup was in flight: the next
    /// launch carries it on.
    @Test func aSetupInFlightCarriesOnAfterARelaunch() async throws {
        let harness = try Harness()
        defer { harness.removeFiles() }
        try harness.business()
        await harness.makeSync().startSharing()
        #expect(harness.saved().setupRequested)

        await harness.makeSync().publishNow()
        let engine = try #require(harness.engine)
        #expect(harness.engines.count == 2)
        #expect(engine.looks == 1)
        #expect(engine.zoneSaves == 1)
    }

    /// The owner tapped with iCloud sync off on this device: nothing is
    /// made when sync comes back, until they tap again.
    @Test func aSetupWithSyncOffHereFails() async throws {
        let harness = try Harness()
        defer { harness.removeFiles() }
        try harness.business()
        harness.syncOff = true
        let sync = harness.makeSync()
        await sync.startSharing()
        #expect(sync.status == .problem(.syncOffHere))
        #expect(!harness.saved().setupRequested)
        #expect(harness.engines.isEmpty)

        harness.syncOff = false
        let relaunched = harness.makeSync()
        await relaunched.publishNow()
        let engine = try #require(harness.engine)
        expectUntouched(engine)
        #expect(relaunched.status == .notSetUp)
    }

    /// A device that iCloud has shown the zone to (a record given back)
    /// never asks for the zone to be made, whatever is left of a setup: if
    /// the zone was deleted since, that would bring it back.
    @Test func aDeviceThatKnowsTheZoneNeverQueuesAZoneSave() async throws {
        for setupRequested in [true, false] {
            let harness = try Harness()
            defer { harness.removeFiles() }
            try harness.business()
            var state = CrewSyncState()
            state.serverFields["route-known"] = Data([1])
            state.setupRequested = setupRequested
            try harness.files.save(state, for: "op")
            await harness.makeSync().publishNow()
            let engine = try #require(harness.engine)
            #expect(engine.startedWith.count == 1)
            #expect(engine.looks == 0)
            #expect(engine.zoneSaves == 0)
        }
    }

    /// A record confirmed before the zone's own confirmation came ends the
    /// setup just the same.
    @Test func aConfirmedRecordEndsTheSetup() async throws {
        let harness = try Harness()
        defer { harness.removeFiles() }
        try harness.business()
        let sync = harness.makeSync()
        await sync.startSharing()
        let engine = try #require(harness.engine)
        let route = try #require(try harness.wanted().first { $0.type == CrewRecordType.route.rawValue })
        let confirmed = CrewCloudRecord.ckRecord(from: route, zoneID: zone)
        sync.handle(.sent(saved: [confirmed], failed: [], deleted: [], failedDeletes: [:]))
        #expect(!harness.saved().setupRequested)
        harness.service("Edging")
        try harness.context.save()
        await sync.publishNow()
        #expect(engine.zoneSaves == 1)
    }

    /// A zone save iCloud will take later (no network, busy) is not a
    /// failed setup: it is asked again at the next pass.
    @Test func aZoneSaveToRetryKeepsTheSetupGoing() async throws {
        let harness = try Harness()
        defer { harness.removeFiles() }
        try harness.business()
        let sync = harness.makeSync()
        await sync.startSharing()
        let engine = try #require(harness.engine)
        sync.handle(.zoneSaveFailed(zoneName: CrewSync.zoneName, problem: .willRetry))
        #expect(harness.saved().setupRequested)
        #expect(engine.stops == 0)
        await sync.publishNow()
        #expect(harness.engines.count == 1)
        #expect(engine.zoneSaves == 2)
    }

    // MARK: Look before writing

    @Test func aZoneOfThisBusinessIsAdoptedAndNothingIsDeleted() async throws {
        let harness = try Harness()
        defer { harness.removeFiles() }
        try harness.business()
        harness.look = .zone(business: businessInICloud(of: "op"))
        let sync = harness.makeSync()
        await sync.publishNow()

        let engine = try #require(harness.engine)
        #expect(engine.startedWith.count == 1)
        // Adopted, not made.
        #expect(engine.zoneSaves == 0)
        let wanted = try harness.wanted().map(\.name)
        #expect(engine.allSaves == wanted)
        #expect(engine.allDeletes.isEmpty)
        let saved = harness.saved()
        #expect(saved.zoneSaved)
        #expect(!saved.setupRequested)
        #expect(saved.serverFields[CrewBusiness.recordName] != nil)
        #expect(sync.status == .idle)
        #expect(sync.knowsZone)
    }

    /// Records a build before this one wrote: adopted, and the ID is
    /// written when the fetch shows the copy without it.
    @Test func aBusinessRecordWithNoIDIsAdoptedAndGivenOne() async throws {
        let harness = try Harness()
        defer { harness.removeFiles() }
        try harness.business()
        let old = businessInICloud(of: nil)
        harness.look = .zone(business: old)
        let sync = harness.makeSync()
        await sync.publishNow()
        let engine = try #require(harness.engine)
        #expect(engine.zoneSaves == 0)
        #expect(sync.status == .idle)

        sync.handle(.fetched(records: [old], deletions: []))
        #expect(sync.status == .idle)
        #expect(engine.saves.last == [CrewBusiness.recordName])
        let sent = try #require(harness.saved().sent[CrewBusiness.recordName]?.record)
        #expect(try CrewBusiness(record: sent).businessID == CrewBusiness.id(for: "op"))
    }

    @Test func aZoneWithNoBusinessRecordIsAdopted() async throws {
        let harness = try Harness()
        defer { harness.removeFiles() }
        try harness.business()
        harness.look = .zone(business: nil)
        let sync = harness.makeSync()
        await sync.publishNow()
        let engine = try #require(harness.engine)
        #expect(engine.zoneSaves == 0)
        #expect(engine.allSaves.count == 5)
        #expect(engine.allDeletes.isEmpty)
        #expect(harness.saved().zoneSaved)
    }

    @Test func whenICloudCantBeAskedNothingIsSentAndItAsksLater() async throws {
        let harness = try Harness()
        defer { harness.removeFiles() }
        try harness.business()
        harness.look = .couldNotAsk
        harness.wait = {}
        let sync = harness.makeSync()
        await sync.scheduledPass?.value
        await sync.publishNow()
        #expect(sync.status == .problem(.couldNotReachICloud))
        let asked = harness.engines.count
        for engine in harness.engines { expectUntouched(engine) }

        // Not on every store save.
        await sync.publishNow()
        #expect(harness.engines.count == asked)
        // When the app next comes to the front.
        harness.look = .zone(business: businessInICloud(of: "op"))
        sync.appBecameActive()
        await sync.scheduledPass?.value
        #expect(harness.engines.count == asked + 1)
        #expect(sync.status == .idle)
    }

    /// A setup that can't even ask has failed: nothing is made later
    /// behind the owner's back.
    @Test func aSetupThatCantAskFails() async throws {
        let harness = try Harness()
        defer { harness.removeFiles() }
        try harness.business()
        harness.look = .couldNotAsk
        let sync = harness.makeSync()
        await sync.startSharing()
        #expect(sync.status == .problem(.couldNotReachICloud))
        #expect(!harness.saved().setupRequested)
        let engine = try #require(harness.engine)
        expectUntouched(engine)
    }

    /// Signed out of iCloud at the owner's tap: nothing is made when they
    /// sign in later, until they tap again.
    @Test func aSetupWithNoICloudAccountFails() async throws {
        let harness = try Harness()
        defer { harness.removeFiles() }
        try harness.business()
        let engine = FakeCrewEngine()
        engine.account = .unavailable
        let dependencies = CrewSync.Dependencies(defaults: harness.defaults, files: harness.files,
                                                 skipsCloudKit: { false }, syncOff: { false }, plan: { .pro },
                                                 makeEngine: { engine })
        let sync = CrewSync(dependencies: dependencies)
        sync.configure(context: harness.context, observingSaves: false)
        sync.operatorID = "op"
        await sync.startSharing()
        #expect(sync.status == .problem(.notSignedIn))
        #expect(!harness.saved().setupRequested)

        engine.account = .available
        await sync.publishNow()
        #expect(engine.looks == 1)
        expectUntouched(engine)
        #expect(sync.status == .notSetUp)
    }

    // MARK: Another business's zone

    @Test func anotherBusinessFoundByTheLookStopsThisDevice() async throws {
        let harness = try Harness()
        defer { harness.removeFiles() }
        try harness.business()
        harness.look = .zone(business: businessInICloud(of: "someone-else", companyName: "Valley Mowing"))
        let sync = harness.makeSync()
        await sync.publishNow()
        #expect(sync.status == .problem(.otherBusiness(companyName: "Valley Mowing")))
        #expect(!sync.knowsZone)
        let engine = try #require(harness.engine)
        expectUntouched(engine)

        // A later save asks nothing; the owner's tap looks, and still
        // makes and sends nothing.
        await sync.publishNow()
        #expect(harness.engines.count == 1)
        await sync.startSharing()
        #expect(sync.status == .problem(.otherBusiness(companyName: "Valley Mowing")))
        #expect(!harness.saved().setupRequested)
        for engine in harness.engines { expectUntouched(engine) }
    }

    @Test func anotherBusinessArrivingInAFetchStopsThisDevice() async throws {
        let harness = try Harness()
        defer { harness.removeFiles() }
        try harness.business()
        let sync = harness.makeSync()
        await sync.startSharing()
        sync.handle(.zoneSaved(zoneName: CrewSync.zoneName))
        let engine = try #require(harness.engine)
        // Work a helper sent is the business's, and is kept.
        let run = CrewRun(runID: "run-1", routeID: "r", memberID: "m", memberName: "Alex", startedAt: Date(),
                          updatedAt: Date())
        sync.handle(.fetched(records: [CrewCloudRecord.ckRecord(from: run.record, zoneID: zone)], deletions: []))
        let route = try #require(try harness.wanted().first { $0.type == CrewRecordType.route.rawValue })

        // Theirs, with one of this device's own records changed beside it.
        var scribbled = route
        scribbled.fields["name"] = .text("Theirs")
        let foreign = businessInICloud(of: "someone-else", companyName: "Valley Mowing")
        sync.handle(.fetched(records: [CrewCloudRecord.ckRecord(from: scribbled, zoneID: zone), foreign],
                             deletions: [CrewDeletedRecord(zoneName: CrewSync.zoneName, name: "stop-gone",
                                                           type: CrewRecordType.stop.rawValue)]))

        #expect(sync.status == .problem(.otherBusiness(companyName: "Valley Mowing")))
        #expect(engine.stops == 1)
        // Nothing put back, nothing deleted.
        #expect(engine.saves.count == 1)
        #expect(engine.deletes.isEmpty)
        let saved = harness.saved()
        #expect(!saved.zoneSaved)
        #expect(saved.sent.isEmpty)
        #expect(saved.serverFields.isEmpty)
        #expect(!saved.stoppedAfterZoneDelete)
        #expect(sync.received.count == 1)

        // A later change sends nothing.
        harness.service("Edging")
        try harness.context.save()
        await sync.publishNow()
        #expect(harness.engines.count == 1)
        // After a relaunch the look finds it again.
        harness.look = .zone(business: foreign)
        let relaunched = harness.makeSync()
        await relaunched.publishNow()
        #expect(relaunched.status == .problem(.otherBusiness(companyName: "Valley Mowing")))
        let second = try #require(harness.engine)
        expectUntouched(second)
    }

    @Test func anotherBusinesssCopyInAConflictIsNotOverwritten() async throws {
        let harness = try Harness()
        defer { harness.removeFiles() }
        try harness.business()
        let sync = harness.makeSync()
        await sync.startSharing()
        sync.handle(.zoneSaved(zoneName: CrewSync.zoneName))
        let engine = try #require(harness.engine)

        let foreign = businessInICloud(of: "someone-else", companyName: "Valley Mowing")
        let refused = CrewFailedSave(name: CrewBusiness.recordName, problem: .serverRecordChanged,
                                     serverRecord: foreign)
        sync.handle(.sent(saved: [], failed: [refused], deleted: [], failedDeletes: [:]))
        #expect(sync.status == .problem(.otherBusiness(companyName: "Valley Mowing")))
        #expect(engine.stops == 1)
        #expect(engine.saves.count == 1)
        #expect(engine.deletes.isEmpty)
    }

    // MARK: After the zone was deleted

    @Test func aZoneDeleteKeepsWhatCrewSentAndTheOwnersTapIsTheWayBack() async throws {
        let harness = try Harness()
        defer { harness.removeFiles() }
        try harness.business()
        let sync = harness.makeSync()
        await sync.startSharing()
        sync.handle(.zoneSaved(zoneName: CrewSync.zoneName))
        sync.handle(.stateUpdate(Data("engine state".utf8)))
        let picture = harness.files.root.appending(path: "incoming.jpg")
        try Data([0xFF, 0xD8]).write(to: picture)
        let photo = CrewPhoto(photoID: "p1", reportID: "report-r1-s1", isBefore: true, takenAt: Date())
        sync.handle(.fetched(records: [CrewCloudRecord.ckRecord(from: photo.record, zoneID: zone, imageFile: picture)],
                             deletions: []))

        sync.handle(.zoneDeleted(zoneName: CrewSync.zoneName))
        #expect(sync.status == .problem(.zoneDeleted))
        // The inbox and its photos stay; only the zone's bookkeeping goes.
        #expect(sync.received.count == 1)
        #expect(sync.photoFile(named: photo.recordName) != nil)
        var saved = harness.saved()
        #expect(saved.inbox.count == 1)
        #expect(saved.stoppedAfterZoneDelete)
        #expect(saved.engineState == nil)
        #expect(!saved.zoneSaved)
        #expect(saved.sent.isEmpty)
        #expect(saved.serverFields.isEmpty)
        #expect(saved.pendingDeletes.isEmpty)

        // The Developer switch is no way back.
        sync.setSwitch(false)
        sync.setSwitch(true)
        await sync.publishNow()
        #expect(harness.engines.count == 1)
        #expect(sync.status == .problem(.zoneDeleted))
        #expect(harness.saved().stoppedAfterZoneDelete)

        // The owner's own tap is.
        await sync.startSharing()
        let engine = try #require(harness.engine)
        #expect(harness.engines.count == 2)
        #expect(engine.zoneSaves == 1)
        #expect(engine.startedWith == [nil])
        let wanted = try harness.wanted().map(\.name)
        #expect(engine.allSaves == wanted)
        saved = harness.saved()
        #expect(!saved.stoppedAfterZoneDelete)
        #expect(saved.inbox.count == 1)
        #expect(sync.status == .idle)
    }

    /// Another of the owner's devices started sharing again: a device that
    /// had stopped finds the business's zone at its next look.
    @Test func aStoppedDeviceAdoptsTheZoneAnotherDeviceMadeAgain() async throws {
        let harness = try Harness()
        defer { harness.removeFiles() }
        try harness.business()
        let sync = harness.makeSync()
        await sync.startSharing()
        sync.handle(.zoneSaved(zoneName: CrewSync.zoneName))
        sync.handle(.zoneDeleted(zoneName: CrewSync.zoneName))

        harness.look = .zone(business: businessInICloud(of: "op"))
        let relaunched = harness.makeSync()
        await relaunched.publishNow()
        let engine = try #require(harness.engine)
        #expect(engine.zoneSaves == 0)
        #expect(engine.allDeletes.isEmpty)
        #expect(!harness.saved().stoppedAfterZoneDelete)
        #expect(relaunched.status == .idle)
    }

    // MARK: Old shared items

    @Test func recordsThisDeviceNeverSentAreCountedAndNeverDeleted() async throws {
        let harness = try Harness()
        defer { harness.removeFiles() }
        try harness.business()
        harness.look = .zone(business: businessInICloud(of: "op"))
        let sync = harness.makeSync()
        await sync.publishNow()
        let engine = try #require(harness.engine)
        #expect(sync.oldSharedItemCount == 0)

        // iCloud's zone also holds a route deleted while PlowR wasn't
        // installed, and its stop.
        let current = try harness.wanted().map { CrewCloudRecord.ckRecord(from: $0, zoneID: zone) }
        let gone = CrewRoute(routeID: UUID().uuidString, name: "Last winter", createdAt: Date())
        let goneStop = CrewStop(stopID: UUID().uuidString, routeID: gone.routeID, order: 0, clientID: "",
                                propertyID: "", name: "Depot", phone: "", address: "", latitude: 0, longitude: 0,
                                isCustomStop: true, targetMinutes: 0, stopNotes: "", placeNotes: "",
                                equipmentNotes: "", expectedServiceIDs: [])
        let old = [gone.record, goneStop.record].map { CrewCloudRecord.ckRecord(from: $0, zoneID: zone) }
        sync.handle(.fetched(records: current + old, deletions: []))
        #expect(sync.oldSharedItemCount == 2)
        #expect(engine.allDeletes.isEmpty)

        // Passes and edits never delete them.
        harness.service("Edging")
        try harness.context.save()
        await sync.publishNow()
        #expect(engine.allDeletes.isEmpty)
        #expect(sync.oldSharedItemCount == 2)
        // The count survives a relaunch.
        let relaunched = harness.makeSync()
        #expect(relaunched.oldSharedItemCount == 2)

        // Gone from iCloud (another device removed one): no longer counted.
        sync.handle(.fetched(records: [], deletions: [CrewDeletedRecord(zoneName: CrewSync.zoneName,
                                                                       name: goneStop.recordName,
                                                                       type: CrewRecordType.stop.rawValue)]))
        #expect(sync.oldSharedItemCount == 1)
    }

    // MARK: Shared with Crew

    @Test func aRouteSwitchedOffLeavesTheZoneAndComesBackWhenSwitchedOn() async throws {
        let harness = try Harness()
        defer { harness.removeFiles() }
        try harness.business()
        let tuesday = harness.route("Tuesday", clients: ["Lee Poe"])
        try harness.context.save()
        let sync = harness.makeSync()
        await sync.startSharing()
        sync.handle(.zoneSaved(zoneName: CrewSync.zoneName))
        let engine = try #require(harness.engine)
        let before = Set(try harness.wanted().map(\.name))
        #expect(before.count == 7)

        tuesday.sharedWithCrew = false
        try harness.context.save()
        await sync.publishNow()
        let stop = try #require(tuesday.sortedStops.first)
        let left = [CrewRecordType.route.name(tuesday.id.uuidString),
                    CrewRecordType.stop.name(stop.id.uuidString)]
        #expect(engine.deletes.last.map { Set($0) } == Set(left))
        #expect(engine.saves.count == 1)
        #expect(Set(harness.saved().sent.keys) == before.subtracting(left))

        tuesday.sharedWithCrew = true
        try harness.context.save()
        await sync.publishNow()
        #expect(engine.saves.last.map { Set($0) } == Set(left))
        #expect(Set(harness.saved().sent.keys) == before)
    }

    @Test func aNewRouteIsSharedUnlessSwitchedOff() {
        #expect(PlowRoute(name: "New", operatorID: "op").sharedWithCrew)
    }

    @Test func duplicateRouteCopiesSharedWithCrew() throws {
        let harness = try Harness()
        defer { harness.removeFiles() }
        let route = harness.route("Monday", clients: ["Pat Doe"])
        route.sharedWithCrew = false
        let clients = try harness.context.fetch(FetchDescriptor<Client>())
        let copy = ClientStops.duplicate(route, clients: clients, in: harness.context)
        #expect(!copy.sharedWithCrew)
        route.sharedWithCrew = true
        #expect(ClientStops.duplicate(route, clients: clients, in: harness.context).sharedWithCrew)
    }

    /// A backup made before the field existed has no value for it.
    @Test func aRouteFromAnOlderBackupRestoresAsShared() throws {
        let table = try #require(Backup.table(named: "PlowRoute"))
        let restored = try table.make(["name": .text("Monday")], operatorID: "op")
        let route = try #require(restored as? PlowRoute)
        #expect(route.name == "Monday")
        #expect(route.sharedWithCrew)
    }

    // MARK: The business's ID

    @Test func theBusinessIDIsADigestAndNeverTheSignInID() throws {
        let operatorID = "001234.abcdef0123456789abcdef0123456789.1234"
        let id = CrewBusiness.id(for: operatorID)
        #expect(id.count == 32)
        #expect(id.allSatisfy { $0.isHexDigit })
        #expect(id == CrewBusiness.id(for: operatorID))
        #expect(id != operatorID)
        #expect(id != CrewBusiness.id(for: operatorID + "x"))

        let harness = try Harness()
        defer { harness.removeFiles() }
        let profile = BusinessProfile(operatorID: operatorID)
        let records = CrewProjector.records(operatorID: operatorID, routes: [], clients: [], catalog: [],
                                            profile: profile, access: Access(plan: .pro, clientCount: 0),
                                            minimumAppVersion: CrewSync.minimumAppVersion)
        let record = try #require(records.first)
        #expect(try CrewBusiness(record: record).businessID == id)
        // Nowhere in what crew can read.
        for record in records {
            #expect(!String(describing: record.fields).contains(operatorID))
        }
        // One digest: the state folder's name is the same.
        #expect(harness.files.folder(for: operatorID).lastPathComponent == id)
    }
}

/// The gate (`CrewFeature`) and the version rule behind `minimumAppVersion`.
@MainActor
struct CrewFeatureTests {
    /// Crew sharing stays hidden in every App Store build until the
    /// release that turns it on changes this constant on purpose (and this
    /// line with it).
    @Test func aReleaseBuildHasNoCrewSharing() {
        #expect(CrewFeature.releaseValue == false)
    }

    /// The release that turns crew sharing on can't forget the oldest
    /// PlowR helpers may use: it must not be above the app's own version,
    /// or every helper would be told to update to a version that isn't out.
    @Test func turnedOnTheMinimumVersionIsNoHigherThanTheApps() throws {
        let app = try #require(Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String)
        #expect(!app.isEmpty)
        let fits = CrewVersion.meets(app, minimum: CrewSync.minimumAppVersion)
        #expect(!CrewFeature.releaseValue || fits)
    }

    /// Nor may it be below the version that turned crew sharing on: an older
    /// PlowR has no crew sharing to run a route with.
    @Test func turnedOnTheMinimumVersionIsTheOneThatTurnedItOn() {
        #expect(!CrewFeature.releaseValue || CrewFeature.turnedOnInVersion == CrewSync.minimumAppVersion)
    }

    @Test func aDebugBuildReadsItsStoredSetting() throws {
        let suite = "CrewFeatureTests-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        #expect(!CrewFeature.isAvailable(defaults: defaults))
        defaults.set(true, forKey: CrewFeature.switchKey)
        #expect(CrewFeature.isAvailable(defaults: defaults))
    }

    @Test func versionsCompareNumberByNumber() {
        #expect(CrewVersion.compare("2.10.0", "2.9.0") == .orderedDescending)
        #expect(CrewVersion.compare("2.9.0", "2.10.0") == .orderedAscending)
        #expect(CrewVersion.compare("2.2.0", "2.2.0") == .orderedSame)
        // Unequal lengths: a missing part is 0.
        #expect(CrewVersion.compare("2.2", "2.2.0") == .orderedSame)
        #expect(CrewVersion.compare("2.2.1", "2.2") == .orderedDescending)
        #expect(CrewVersion.compare("3", "2.99.99") == .orderedDescending)
        // Empty text is below every version, and equal to itself.
        #expect(CrewVersion.compare("", "0.0.1") == .orderedAscending)
        #expect(CrewVersion.compare("", "") == .orderedSame)
        #expect(CrewVersion.compare("", "0") == .orderedSame)
        // Not a number: 0.
        #expect(CrewVersion.compare("2.x.5", "2.0.5") == .orderedSame)
        #expect(CrewVersion.compare("2.2.0b3", "2.2.0") == .orderedSame)
    }

    @Test func meetsIsAtLeast() {
        #expect(CrewVersion.meets("2.2.0", minimum: "2.2.0"))
        #expect(CrewVersion.meets("2.10.0", minimum: "2.9.0"))
        #expect(!CrewVersion.meets("2.1.1", minimum: "2.2.0"))
        #expect(CrewVersion.meets("2.1.1", minimum: ""))
    }
}
