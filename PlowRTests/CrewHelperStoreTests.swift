import CloudKit
import Foundation
import SwiftData
import Testing
@testable import PlowR

// A helper's side of crew sharing, the local half: the invite as a value,
// the membership, the folder and store it lives in, and the materializer
// that turns fetched crew records into the helper's copy. Nothing here
// reaches iCloud; every store is in memory or in a temporary folder.

private let zone = CrewZoneIdentity(name: "PlowRCrew", ownerName: "_test-owner")
private let businessID = "0123456789abcdef0123456789abcdef"

// MARK: - The invite

struct CrewInviteValueTests {
    private func invite(status: CrewInvite.Status = .pending, isOwner: Bool = false,
                        container: String = "iCloud.com.Scoops.PlowR.crew", zoneName: String = "PlowRCrew",
                        zoneWide: Bool = true, title: String = "Pat's Lawn & Snow crew") -> CrewInvite {
        CrewInvite(containerID: container, zoneName: zoneName, zoneOwnerName: "_test-owner", shareTitle: title,
                   ownerName: "Pat Doe", isZoneWide: zoneWide, status: status, isOwner: isOwner,
                   permission: .readWrite)
    }

    @Test(arguments: [CrewInvite.Status.pending, .accepted, .removed, .unknown])
    func aPlowRCrewInviteIsUsableWhateverItsStatus(_ status: CrewInvite.Status) {
        let value = invite(status: status)
        #expect(value.refusal == nil)
        #expect(value.status == status)
        #expect(value.zone == zone)
    }

    @Test func theOwnersOwnLinkIsMarked() {
        let value = invite(status: .accepted, isOwner: true)
        #expect(value.isOwner)
        #expect(value.refusal == nil)
    }

    @Test func anotherContainerIsRefused() {
        #expect(invite(container: "iCloud.com.Scoops.PlowR").refusal == .otherContainer)
    }

    @Test func anotherZoneIsRefused() {
        #expect(invite(zoneName: "SomethingElse").refusal == .otherZone)
    }

    @Test func aShareThatIsNotZoneWideIsRefused() {
        #expect(invite(zoneWide: false).refusal == .notZoneWide)
    }

    @Test func theCompanyNameComesFromTheTitle() {
        #expect(invite(title: "Pat's Lawn & Snow crew").companyName == "Pat's Lawn & Snow")
        #expect(invite(title: CrewCopy.shareTitle(companyName: "Acme Grounds")).companyName == "Acme Grounds")
    }

    /// What a business with no name writes: never "PlowR" as a company.
    @Test func plowRCrewReadsAsNoName() {
        #expect(invite(title: "PlowR crew").companyName == nil)
        #expect(invite(title: CrewCopy.shareTitle(companyName: "")).companyName == nil)
        #expect(invite(title: "").companyName == nil)
        #expect(invite(title: " crew").companyName == nil)
    }
}

// MARK: - The membership and the folder

struct CrewHelperFilesTests {
    /// The file manager the folder is made with, recording what protection
    /// it asks for: the simulator doesn't report a file's protection back.
    final class ProtectionRecorder: FileManager, @unchecked Sendable {
        var asked: [(path: String, protection: FileProtectionType?)] = []

        override func createDirectory(at url: URL, withIntermediateDirectories createIntermediates: Bool,
                                      attributes: [FileAttributeKey: Any]? = nil) throws {
            asked.append((url.path, attributes?[.protectionKey] as? FileProtectionType))
            try super.createDirectory(at: url, withIntermediateDirectories: createIntermediates, attributes: attributes)
        }

        override func setAttributes(_ attributes: [FileAttributeKey: Any], ofItemAtPath path: String) throws {
            asked.append((path, attributes[.protectionKey] as? FileProtectionType))
            try super.setAttributes(attributes, ofItemAtPath: path)
        }

        /// Whether the folder at `url` was last asked to be readable after the first unlock.
        func protects(_ url: URL) -> Bool {
            asked.last { $0.path == url.path }?.protection == .completeUntilFirstUserAuthentication
        }
    }

    let files: CrewHelperFiles
    let recorder = ProtectionRecorder()

    init() {
        files = CrewHelperFiles(root: FileManager.default.temporaryDirectory
            .appending(path: "CrewHelperFilesTests-\(UUID().uuidString)", directoryHint: .isDirectory),
                                fileManager: recorder)
    }

    private func cleanUp() { try? FileManager.default.removeItem(at: files.root) }

    private func exists(_ url: URL) -> Bool { FileManager.default.fileExists(atPath: url.path) }

    private func isExcludedFromBackup() throws -> Bool {
        try files.root.resourceValues(forKeys: [.isExcludedFromBackupKey]).isExcludedFromBackup ?? false
    }


    @Test func theMembershipSurvivesARelaunch() throws {
        defer { cleanUp() }
        var membership = CrewMembership(zone: zone, joinedAt: Date(timeIntervalSince1970: 1_000))
        membership.businessID = businessID
        membership.companyName = "Pat's Lawn & Snow"
        membership.phone = "603-555-0100"
        membership.crewActive = true
        membership.minimumAppVersion = "2.2.0"
        membership.firstFetchDone = true
        membership.lastGoodFetchAt = Date(timeIntervalSince1970: 2_000)
        membership.engineState = Data([1, 2, 3])
        membership.accountChanged = true
        membership.skippedNewerFormatOn = "2.2.0"
        membership.heldStops = ["stop-x": CrewStoredRecord(CrewRecord(type: .stop, name: "stop-x"))]
        membership.fullFetch = CrewFullFetch(brought: ["route-a"])
        membership.reportsGone = ["report-r-s"]
        membership.receiptsGone = ["report-r-t": 2]
        try files.save(membership)
        // A new value of the files, as a relaunch has.
        let reopened = CrewHelperFiles(root: files.root)
        #expect(reopened.readMembership() == .member(membership))
    }

    /// A file written before a field existed keeps everything else.
    @Test func aMembershipMissingLaterFieldsReadsWithDefaults() throws {
        defer { cleanUp() }
        try files.prepare()
        let old = #"{"zone":{"name":"PlowRCrew","ownerName":"_test-owner"},"companyName":"Pat's","firstFetchDone":true}"#
        try Data(old.utf8).write(to: files.membershipFile)
        let membership = try #require(files.readMembership().membership)
        #expect(membership.zone == zone)
        #expect(membership.companyName == "Pat's")
        #expect(membership.firstFetchDone)
        #expect(membership.businessID.isEmpty)
        #expect(membership.engineState == nil)
        #expect(membership.heldStops.isEmpty)
        #expect(membership.fullFetch == nil)
        #expect(membership.reportsGone.isEmpty && membership.receiptsGone.isEmpty)
    }

    @Test func whoTheHelperIsSurvivesARelaunchAndIsEmptyInAnOlderFile() throws {
        defer { cleanUp() }
        var membership = CrewMembership(zone: zone, joinedAt: Date(timeIntervalSince1970: 1_000))
        membership.memberID = "_me"
        membership.memberName = "Mike"
        membership.firstRouteSeen = true
        try files.save(membership)
        #expect(files.readMembership() == .member(membership))
        let old = #"{"zone":{"name":"PlowRCrew","ownerName":"_test-owner"}}"#
        try Data(old.utf8).write(to: files.membershipFile)
        let read = try #require(files.readMembership().membership)
        #expect(read.memberID.isEmpty && read.memberName.isEmpty && !read.firstRouteSeen)
    }

    @Test func anUnreadableMembershipIsNone() throws {
        defer { cleanUp() }
        try files.prepare()
        try Data("not json".utf8).write(to: files.membershipFile)
        #expect(files.readMembership() == .unreadable)
    }

    @Test func noMembershipFileIsNone() {
        #expect(files.readMembership() == .none)
    }

    /// Before the first unlock after a restart the protected membership is
    /// there and can't be read: that is not "no membership", and the copy
    /// stays.
    @Test func aMembershipThatCantBeReadYetKeepsTheStore() throws {
        defer { cleanUp() }
        _ = try CrewHelperStore.container(in: files)
        try files.save(CrewMembership(zone: zone, joinedAt: Date()))
        var locked = files
        locked.readData = { _ in throw CocoaError(.fileReadNoPermission) }
        #expect(locked.readMembership() == .cannotReadYet)
        #expect(try !locked.removeOrphanStore())
        #expect(exists(files.storeFile))
    }

    /// After an iCloud sign-out only the zone, the company name, and the
    /// mark are kept: held stops carry clients' details.
    @Test func signingOutKeepsOnlyTheZoneTheNameAndTheMark() {
        var membership = CrewMembership(zone: zone, joinedAt: Date(timeIntervalSince1970: 1_000))
        membership.businessID = businessID
        membership.companyName = "Pat's Lawn & Snow"
        membership.phone = "603-555-0100"
        membership.crewActive = true
        membership.minimumAppVersion = "2.2.0"
        membership.firstFetchDone = true
        membership.lastGoodFetchAt = Date()
        membership.engineState = Data([1])
        membership.skippedNewerFormatOn = "2.2.0"
        membership.otherBusinessSeen = true
        membership.heldStops = ["stop-x": CrewStoredRecord(CrewRecord(type: .stop, name: "stop-x",
                                                                     fields: ["name": .text("Pat Doe")]))]
        membership.fullFetch = CrewFullFetch(brought: ["route-a"])
        // Only names, of work that couldn't be put back to waiting.
        membership.reportsGone = ["report-r-s"]
        membership.receiptsGone = ["report-r-t": 2]
        var expected = CrewMembership(zone: zone, joinedAt: Date(timeIntervalSince1970: 1_000))
        expected.reportsGone = ["report-r-s"]
        expected.receiptsGone = ["report-r-t": 2]
        expected.companyName = "Pat's Lawn & Snow"
        expected.accountChanged = true
        #expect(membership.signedOut() == expected)
    }

    @Test func theFolderIsProtectedAndLeftOutOfBackups() throws {
        defer { cleanUp() }
        try files.save(CrewMembership(zone: zone, joinedAt: Date()))
        #expect(try isExcludedFromBackup())
        #expect(recorder.protects(files.root))
    }

    /// A wipe removes the folder and its exclusion with it: the next join
    /// makes it again, and must set both again.
    @Test func theFolderIsProtectedAndLeftOutAgainAfterAWipe() throws {
        defer { cleanUp() }
        _ = try CrewHelperStore.container(in: files)
        try files.save(CrewMembership(zone: zone, joinedAt: Date()))
        try files.eraseAll()
        try #require(!exists(files.root))
        recorder.asked = []
        // A second join.
        try files.save(CrewMembership(zone: zone, joinedAt: Date()))
        _ = try CrewHelperStore.container(in: files)
        #expect(try isExcludedFromBackup())
        #expect(recorder.protects(files.root))
    }

    /// The store alone, opened before any membership: still prepared.
    @Test func openingTheStorePreparesTheFolder() throws {
        defer { cleanUp() }
        _ = try CrewHelperStore.container(in: files)
        #expect(exists(files.storeFile))
        #expect(try isExcludedFromBackup())
    }

    @Test func aStoreWithNoMembershipIsDeletedAtLaunch() throws {
        defer { cleanUp() }
        _ = try CrewHelperStore.container(in: files)
        for file in files.storeFiles where !exists(file) { try Data([0]).write(to: file) }
        let leaveOwed = files.root.appending(path: "leave-owed.json")
        let ended = files.root.appending(path: "ended.json")
        try Data("{}".utf8).write(to: leaveOwed)
        try Data("{}".utf8).write(to: ended)

        #expect(try files.removeOrphanStore())
        for file in files.storeFiles { #expect(!exists(file), "\(file.lastPathComponent)") }
        #expect(exists(leaveOwed))
        #expect(exists(ended))
    }

    @Test func aStoreWithAnUnreadableMembershipIsDeletedAtLaunch() throws {
        defer { cleanUp() }
        _ = try CrewHelperStore.container(in: files)
        try Data("{".utf8).write(to: files.membershipFile)
        #expect(try files.removeOrphanStore())
        #expect(!files.hasStore)
    }

    @Test func aStoreWithItsMembershipIsKeptAtLaunch() throws {
        defer { cleanUp() }
        _ = try CrewHelperStore.container(in: files)
        try files.save(CrewMembership(zone: zone, joinedAt: Date()))
        #expect(try !files.removeOrphanStore())
        #expect(exists(files.storeFile))
    }

    @Test func noFolderIsNothingToDo() throws {
        #expect(try !files.removeOrphanStore())
        #expect(!exists(files.root))
        try files.eraseAll()
    }

    @Test func wipingTheCopyRemovesTheStoreAndTheMembership() throws {
        defer { cleanUp() }
        _ = try CrewHelperStore.container(in: files)
        try files.save(CrewMembership(zone: zone, joinedAt: Date()))
        let leaveOwed = files.root.appending(path: "leave-owed.json")
        try Data("{}".utf8).write(to: leaveOwed)
        try files.wipeCopy()
        #expect(!files.hasStore)
        #expect(!exists(files.membershipFile))
        #expect(exists(leaveOwed))
    }

    @Test func eraseAllRemovesTheWholeFolder() throws {
        defer { cleanUp() }
        _ = try CrewHelperStore.container(in: files)
        try files.save(CrewMembership(zone: zone, joinedAt: Date()))
        try Data("{}".utf8).write(to: files.root.appending(path: "ended.json"))
        try files.eraseAll()
        #expect(!exists(files.root))
    }

    @Test func theAppsFolderIsCrewHelperInApplicationSupport() {
        let root = CrewHelperFiles.app.root
        #expect(root.lastPathComponent == "CrewHelper")
        #expect(root.deletingLastPathComponent().standardizedFileURL == URL.applicationSupportDirectory.standardizedFileURL)
    }

    // MARK: Needs update

    @Test func aMinimumVersionAboveTheAppsNeedsAnUpdate() {
        var membership = CrewMembership(zone: zone, joinedAt: Date())
        membership.minimumAppVersion = "2.3.0"
        #expect(membership.needsUpdate(appVersion: "2.2.9"))
        #expect(!membership.needsUpdate(appVersion: "2.3.0"))
        #expect(!membership.needsUpdate(appVersion: "2.10.0"))
    }

    /// A record skipped for its format won't be sent again: a launch on
    /// another version drops the engine's state and fetches from nothing;
    /// the same version keeps asking for an update.
    @Test func aSkippedRecordIsFetchedAgainOnAnotherVersion() {
        var membership = CrewMembership(zone: zone, joinedAt: Date())
        membership.engineState = Data([9])
        membership.skippedNewerFormatOn = "2.2.0"
        #expect(membership.needsUpdate(appVersion: "2.2.0"))

        var same = membership
        let sameFetches = same.launchNeedsFullFetch(appVersion: "2.2.0")
        #expect(!sameFetches)
        #expect(same == membership)

        var updated = membership
        let updatedFetches = updated.launchNeedsFullFetch(appVersion: "2.3.0")
        #expect(updatedFetches)
        #expect(updated.engineState == nil)
        #expect(updated.skippedNewerFormatOn == nil)
        #expect(updated.fullFetch == CrewFullFetch())
        #expect(!updated.needsUpdate(appVersion: "2.3.0"))
    }
}

// MARK: - The materializer

@MainActor
struct CrewMaterializerTests {
    let container: ModelContainer
    let context: ModelContext
    var membership: CrewMembership
    let materializer: CrewMaterializer

    init() throws {
        container = try CrewHelperStore.inMemory()
        context = container.mainContext
        #expect(context.autosaveEnabled == false)
        var membership = CrewMembership(zone: zone, joinedAt: Date())
        membership.businessID = businessID
        self.membership = membership
        materializer = CrewMaterializer(context: context, appVersion: "2.2.0")
    }

    // Records as the owner's side writes them.
    private let routeID = UUID()
    private let mowingID = UUID()
    private let saltingID = UUID()

    private func business(_ id: String = businessID, name: String = "Pat's Lawn & Snow", active: Bool = true,
                          minimum: String = "2.2.0") -> CrewRecord {
        CrewBusiness(businessID: id, companyName: name, phone: "603-555-0100", crewActive: active,
                     minimumAppVersion: minimum).record
    }

    private func route(_ id: UUID? = nil, name: String = "Monday") -> CrewRecord {
        CrewRoute(routeID: (id ?? routeID).uuidString, name: name, createdAt: Date(timeIntervalSince1970: 5_000)).record
    }

    private func service(_ id: UUID, name: String) -> CrewRecord {
        CrewService(serviceID: id.uuidString, name: name, category: "lawn", unitType: "perUnit", unitLabel: "bag",
                    isActive: true, sortOrder: 2).record
    }

    private func stop(_ id: UUID, route: UUID? = nil, order: Int = 0, clientID: String? = nil,
                      custom: Bool = false, notes: String = "Side gate") -> CrewStop {
        CrewStop(stopID: id.uuidString, routeID: (route ?? routeID).uuidString, order: order,
                 clientID: clientID ?? (custom ? "" : UUID().uuidString), propertyID: custom ? "" : "place-2",
                 name: custom ? "Church lot" : "Pat Doe", phone: "603-555-0101", address: "1 Main St",
                 latitude: 43.2, longitude: -71.5, isCustomStop: custom, targetMinutes: 25, stopNotes: notes,
                 placeNotes: "Code 1234", equipmentNotes: "Small blade",
                 expectedServiceIDs: [mowingID.uuidString, saltingID.uuidString])
    }

    @discardableResult
    private mutating func apply(_ records: [CrewRecord], deleted: [String] = []) throws -> CrewMaterializer.Outcome {
        try materializer.apply(saved: records, deleted: deleted, to: &membership)
    }

    private func routes() throws -> [PlowRoute] { try context.fetch(FetchDescriptor<PlowRoute>()) }
    private func stops() throws -> [RouteStop] { try context.fetch(FetchDescriptor<RouteStop>()) }
    private func services() throws -> [ServiceItem] { try context.fetch(FetchDescriptor<ServiceItem>()) }

    // MARK: Round trip

    @Test mutating func aRouteItsStopAndItsServicesArrive() throws {
        let stopID = UUID()
        let clientID = UUID()
        let crewStop = stop(stopID, clientID: clientID.uuidString)
        try apply([business(), service(mowingID, name: "Mowing"), service(saltingID, name: "Salting"),
                   route(), crewStop.record])

        let route = try #require(try routes().first)
        #expect(try routes().count == 1)
        #expect(route.id == routeID)
        #expect(route.name == "Monday")
        #expect(route.createdAt == Date(timeIntervalSince1970: 5_000))
        let row = try #require(route.stops?.first)
        #expect(route.stops?.count == 1)
        #expect(row.id == stopID)
        #expect(row.order == 0)
        #expect(row.clientName == "Pat Doe")
        #expect(row.clientPhone == "603-555-0101")
        #expect(row.clientAddress == "1 Main St")
        #expect(row.latitude == 43.2)
        #expect(row.longitude == -71.5)
        #expect(!row.isCustomStop)
        #expect(row.targetMinutes == 25)
        #expect(row.stopNotes == "Side gate")
        #expect(row.placeNotes == "Code 1234")
        #expect(row.equipmentNotes == "Small blade")
        #expect(row.expectedServiceIDs == [mowingID.uuidString, saltingID.uuidString])
        #expect(row.propertyID == "place-2")
        #expect(row.clientID == clientID)
        let names = Set(try services().map(\.name))
        #expect(names == ["Mowing", "Salting"])
        let mowing = try #require(try services().first { $0.id == mowingID })
        #expect(mowing.category == "lawn")
        #expect(mowing.unitType == "perUnit")
        #expect(mowing.unitLabel == "bag")
        #expect(mowing.isActive)
        #expect(mowing.sortOrder == 2)
        #expect(membership.companyName == "Pat's Lawn & Snow")
        #expect(membership.phone == "603-555-0100")
        #expect(membership.crewActive)
        #expect(membership.minimumAppVersion == "2.2.0")
    }

    /// Without `hasOwnServices` a stop's services are asked of its client,
    /// and the helper's store has none: every stop would need nothing.
    @Test mutating func aStopsServicesAreItsOwn() throws {
        try apply([route(), stop(UUID()).record])
        let row = try #require(try stops().first)
        #expect(row.hasOwnServices)
        #expect(StopServices.expected(for: row, client: nil) == [mowingID.uuidString, saltingID.uuidString])
    }

    @Test mutating func everyPriceIsZeroEvenWhenARecordCarriesOne() throws {
        var priced = service(mowingID, name: "Mowing")
        priced.fields["pricePerUnit"] = .decimal(137.43)
        priced.fields["price"] = .whole(58)
        try apply([priced])
        let item = try #require(try services().first)
        #expect(item.pricePerUnit == 0)
        // A later arrival leaves it at 0 too.
        try apply([priced])
        #expect(try services().map(\.pricePerUnit) == [0])
    }

    @Test mutating func everyRowIsTheCrewsNeverABusinesss() throws {
        try apply([business(), service(mowingID, name: "Mowing"), route(), stop(UUID()).record])
        let expected = "crew:" + businessID
        #expect(try routes().map(\.operatorID) == [expected])
        #expect(try services().map(\.operatorID) == [expected])
    }

    /// Rows that arrive before the business record take its ID once it does.
    @Test mutating func rowsMadeBeforeTheBusinessIsKnownTakeItsID() throws {
        membership.businessID = ""
        try apply([route(), service(mowingID, name: "Mowing")])
        #expect(try routes().map(\.operatorID) == ["crew:"])
        try apply([business()])
        #expect(membership.businessID == businessID)
        #expect(try routes().map(\.operatorID) == ["crew:" + businessID])
        #expect(try services().map(\.operatorID) == ["crew:" + businessID])
    }

    // MARK: Upsert

    @Test mutating func aSecondArrivalChangesTheSameRow() throws {
        let stopID = UUID()
        try apply([route(), stop(stopID).record, service(mowingID, name: "Mowing")])
        try apply([route(name: "Tuesday"), stop(stopID, notes: "Back gate").record, service(mowingID, name: "Mow")])
        #expect(try routes().map(\.name) == ["Tuesday"])
        #expect(try stops().map(\.stopNotes) == ["Back gate"])
        #expect(try services().map(\.name) == ["Mow"])
    }

    /// The run's fields are this phone's (a run comes later): an update from
    /// the owner never touches them.
    @Test mutating func aSecondArrivalLeavesTheRunAlone() throws {
        let stopID = UUID()
        try apply([route(), stop(stopID).record])
        let row = try #require(try stops().first)
        let when = Date(timeIntervalSince1970: 9_000)
        row.actualMinutes = 31
        row.completedServiceIDs = [mowingID.uuidString]
        row.completedNotes = "Done early"
        row.cantServiceReason = "Blocked"
        row.cantServiceAt = when
        try context.save()

        try apply([stop(stopID, notes: "Changed").record])
        #expect(row.stopNotes == "Changed")
        #expect(row.actualMinutes == 31)
        #expect(row.completedServiceIDs == [mowingID.uuidString])
        #expect(row.completedNotes == "Done early")
        #expect(row.cantServiceReason == "Blocked")
        #expect(row.cantServiceAt == when)
    }

    /// A custom stop has no client: the row keeps the ID it was made with,
    /// and a later arrival never gives it another.
    @Test mutating func aCustomStopKeepsOneClientIDAcrossArrivals() throws {
        let stopID = UUID()
        try apply([route(), stop(stopID, custom: true).record])
        let first = try #require(try stops().first).clientID
        try apply([stop(stopID, custom: true, notes: "Again").record])
        let row = try #require(try stops().first)
        #expect(row.clientID == first)
        #expect(row.isCustomStop)
        #expect(row.propertyID.isEmpty)
    }

    // MARK: Stops before routes, deletions

    @Test mutating func aStopBeforeItsRouteIsHeldThenLinked() throws {
        let stopID = UUID()
        let record = stop(stopID).record
        try apply([record])
        #expect(try stops().isEmpty)
        #expect(membership.heldStops.keys.contains(record.name))

        try apply([route()])
        #expect(membership.heldStops.isEmpty)
        let route = try #require(try routes().first)
        #expect(route.stops?.map(\.id) == [stopID])
    }

    @Test mutating func aStopWhoseRouteNeverArrivesIsNotShown() throws {
        try apply([route(), stop(UUID(), route: UUID()).record])
        #expect(try stops().isEmpty)
        #expect(try routes().first?.stops?.isEmpty ?? true)
        #expect(membership.heldStops.count == 1)
    }

    @Test mutating func aDeletedRouteTakesItsStops() throws {
        let other = UUID()
        try apply([route(), route(other, name: "Other"), stop(UUID()).record, stop(UUID(), order: 1).record,
                   stop(UUID(), route: other).record])
        #expect(try stops().count == 3)
        try apply([], deleted: [CrewRecordType.route.name(routeID.uuidString)])
        #expect(try routes().map(\.id) == [other])
        #expect(try stops().count == 1)
    }

    @Test mutating func aDeletedStopAndServiceGo() throws {
        let gone = UUID(), kept = UUID()
        try apply([route(), stop(gone).record, stop(kept, order: 1).record, service(mowingID, name: "Mowing"),
                   service(saltingID, name: "Salting")])
        try apply([], deleted: [CrewRecordType.stop.name(gone.uuidString),
                                CrewRecordType.service.name(saltingID.uuidString)])
        #expect(try stops().map(\.id) == [kept])
        #expect(try services().map(\.id) == [mowingID])
    }

    @Test mutating func aDeletedHeldStopIsForgotten() throws {
        let record = stop(UUID()).record
        try apply([record])
        try apply([], deleted: [record.name])
        try apply([route()])
        #expect(try stops().isEmpty)
        #expect(membership.heldStops.isEmpty)
    }

    // MARK: What isn't applied

    @Test mutating func aRecordOfAHigherFormatIsSkippedAndNeedsAnUpdate() throws {
        var newer = route()
        newer.fields[CrewFormat.field] = .whole(CrewFormat.current + 1)
        let outcome = try apply([newer, service(mowingID, name: "Mowing")])
        #expect(outcome.skippedNewerFormat)
        #expect(try routes().isEmpty)
        // The rest of the batch is applied.
        #expect(try services().count == 1)
        #expect(membership.skippedNewerFormatOn == "2.2.0")
        #expect(membership.needsUpdate(appVersion: "2.2.0"))
    }

    /// A later format of a route the copy already has leaves the row as it
    /// was: nothing from that record is applied.
    @Test mutating func aHigherFormatChangesNothingOfItsRow() throws {
        try apply([route()])
        var newer = route(name: "Renamed")
        newer.fields[CrewFormat.field] = .whole(CrewFormat.current + 1)
        try apply([newer])
        #expect(try routes().map(\.name) == ["Monday"])
    }

    @Test mutating func aMinimumVersionAboveTheAppsNeedsAnUpdate() throws {
        try apply([business(minimum: "2.3.0")])
        #expect(membership.needsUpdate(appVersion: "2.2.0"))
        #expect(membership.skippedNewerFormatOn == nil)
    }

    /// Only the owner can put another business in the zone; the copy waits.
    @Test mutating func anotherBusinessLeavesTheCopyAlone() throws {
        let stopID = UUID()
        try apply([business(), route(), stop(stopID).record])
        let outcome = try apply([business("ffffffffffffffffffffffffffffffff", name: "Someone Else"),
                                 route(name: "Theirs"), route(UUID(), name: "New")],
                                deleted: [CrewRecordType.stop.name(stopID.uuidString)])
        #expect(outcome.otherBusiness)
        #expect(membership.otherBusinessSeen)
        #expect(try routes().map(\.name) == ["Monday"])
        #expect(try stops().map(\.id) == [stopID])
        #expect(membership.companyName == "Pat's Lawn & Snow")
        #expect(membership.businessID == businessID)

        // A later batch with no business record is still held back.
        try apply([route(name: "Still theirs")])
        #expect(try routes().map(\.name) == ["Monday"])

        // The zone holds this business again.
        try apply([business(), route(name: "Back")])
        #expect(!membership.otherBusinessSeen)
        #expect(try routes().map(\.name) == ["Back"])
    }

    /// Records held back while the zone held another business still count
    /// as brought: a fetch from nothing that sees this business come back
    /// partway removes nothing iCloud still has.
    @Test mutating func aFetchFromNothingKeepsWhatWasHeldBack() throws {
        try apply([business(), route()])
        membership.otherBusinessSeen = true
        membership.startFullFetch()
        let held = try apply([route(name: "Held back")])
        #expect(held.otherBusiness)
        let back = try apply([business()])
        #expect(back.businessReturned)
        try materializer.finishFullFetch(&membership)
        #expect(try routes().map(\.id) == [routeID])
    }

    @Test mutating func aShareRecordAndCrewRecordsAreIgnored() throws {
        let share = CrewRecord(type: "cloudkit.share", name: "cloudkit.zoneshare",
                               fields: ["cloudkit.title": .text("Pat's crew")])
        let report = CrewRecord(type: .stopReport, name: "report-a-b", fields: ["stopID": .text(UUID().uuidString)])
        let run = CrewRecord(type: .run, name: "run-a", fields: ["routeID": .text(routeID.uuidString)])
        let receipt = CrewReceipt(reportID: "report-a-b", importedAt: Date(), serviceRecordID: "x").record
        let unknown = CrewRecord(type: "Mystery", name: "route-\(UUID().uuidString)")
        let outcome = try apply([share, report, run, receipt, unknown, route()],
                                deleted: ["cloudkit.zoneshare", "report-a-b", "business"])
        #expect(outcome == CrewMaterializer.Outcome())
        #expect(try routes().count == 1)
        #expect(try stops().isEmpty)
        #expect(try services().isEmpty)
    }

    // MARK: A fetch from nothing

    @Test mutating func aFetchFromNothingReplacesTheCopyWhenItFinishes() throws {
        let kept = UUID(), dropped = UUID(), droppedRoute = UUID()
        try apply([business(), route(), route(droppedRoute, name: "Gone"), stop(kept).record,
                   stop(dropped, order: 1).record, service(mowingID, name: "Mowing"),
                   service(saltingID, name: "Salting"), stop(UUID(), route: UUID()).record])
        try #require(membership.heldStops.count == 1)

        membership.startFullFetch()
        // Two batches, as the engine may deliver: neither removes anything.
        try apply([business(), route()])
        try apply([stop(kept).record, service(mowingID, name: "Mowing")])
        #expect(try routes().count == 2)
        #expect(try stops().count == 2)
        #expect(try services().count == 2)

        try materializer.finishFullFetch(&membership)
        #expect(try routes().map(\.id) == [routeID])
        #expect(try stops().map(\.id) == [kept])
        #expect(try services().map(\.id) == [mowingID])
        #expect(membership.heldStops.isEmpty)
        #expect(membership.fullFetch == nil)
    }

    /// A fetch from nothing that fails removes nothing: the copy on screen
    /// stays until one finishes.
    @Test mutating func aFetchFromNothingThatFailsRemovesNothing() throws {
        try apply([route(), stop(UUID()).record, service(mowingID, name: "Mowing")])
        membership.startFullFetch()
        try apply([route()])
        // The fetch throws: finishFullFetch is never called.
        #expect(try routes().count == 1)
        #expect(try stops().count == 1)
        #expect(try services().count == 1)
        #expect(membership.fullFetch?.brought == [CrewRecordType.route.name(routeID.uuidString)])
    }

    /// What a fetch from nothing brought is kept with the membership: a
    /// relaunch midway resumes without bringing it again.
    @Test mutating func aFetchFromNothingResumesAfterARelaunch() throws {
        let stopID = UUID()
        try apply([route(), stop(stopID).record])
        membership.startFullFetch()
        try apply([route()])
        let folder = FileManager.default.temporaryDirectory.appending(path: "CrewMaterializerTests-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: folder) }
        let files = CrewHelperFiles(root: folder)
        try files.save(membership)
        membership = try #require(files.readMembership().membership)
        try apply([stop(stopID).record])
        try materializer.finishFullFetch(&membership)
        #expect(try routes().count == 1)
        #expect(try stops().map(\.id) == [stopID])
    }

    /// A skipped record still counts as brought: the row an earlier format
    /// made stays.
    @Test mutating func aFetchFromNothingKeepsARowWhoseRecordWasSkipped() throws {
        try apply([route()])
        membership.startFullFetch()
        var newer = route(name: "Renamed")
        newer.fields[CrewFormat.field] = .whole(CrewFormat.current + 1)
        try apply([newer])
        try materializer.finishFullFetch(&membership)
        #expect(try routes().map(\.name) == ["Monday"])
    }

    @Test mutating func finishingWithNoFetchFromNothingRemovesNothing() throws {
        try apply([route(), stop(UUID()).record])
        try materializer.finishFullFetch(&membership)
        #expect(try routes().count == 1)
        #expect(try stops().count == 1)
    }

    // MARK: Kept apart

    @Test func theHelpersStoreHoldsOnlyTheThreeModels() {
        let names = Set(container.schema.entities.map(\.name))
        #expect(names == ["PlowRoute", "RouteStop", "ServiceItem"])
    }

    /// The business's container is never handed a crew row.
    @Test mutating func aFullSampleFetchLeavesTheBusinessesContainerAlone() throws {
        let ownContainer = try ModelContainer(for: Schema(PlowRApp.models),
                                          configurations: ModelConfiguration(isStoredInMemoryOnly: true,
                                                                             cloudKitDatabase: .none))
        ownContainer.mainContext.autosaveEnabled = false
        let own = ownContainer.mainContext
        let client = Client(name: "Own client", phone: "", address: "", operatorID: "op")
        let ownRoute = PlowRoute(name: "Own route", operatorID: "op")
        let ownStop = RouteStop(order: 0, client: client)
        let rows: [any PersistentModel] = [client, ownRoute, ownStop]
        rows.forEach { own.insert($0) }
        ownStop.route = ownRoute
        own.insert(ServiceItem(name: "Own", category: "lawn", unitType: "flat", pricePerUnit: 40, operatorID: "op"))
        try own.save()
        func counts() throws -> [Int] {
            try [own.fetchCount(FetchDescriptor<PlowRoute>()), own.fetchCount(FetchDescriptor<RouteStop>()),
                 own.fetchCount(FetchDescriptor<ServiceItem>()), own.fetchCount(FetchDescriptor<Client>())]
        }
        let before = try counts()

        try apply([business(), route(), stop(UUID()).record, service(mowingID, name: "Mowing")])

        #expect(try counts() == before)
        #expect(try own.fetch(FetchDescriptor<PlowRoute>()).allSatisfy { !$0.operatorID.hasPrefix("crew:") })
        #expect(try routes().count == 1)
    }

    // MARK: No money

    /// The owner's priced store, projected, carried through iCloud's record
    /// type and materialized: none of its distinctive amounts reaches the
    /// helper's store.
    @Test mutating func noAmountFromAPricedStoreReachesTheHelpersCopy() throws {
        let amounts: [Double] = [137.43, 58.19, 2468.13, 311.57, 19.29, 6.35, 287.61, 7.77, 12.45, 5.55, 96.31]
        let owner = try ModelContainer(for: Schema(PlowRApp.models),
                                       configurations: ModelConfiguration(isStoredInMemoryOnly: true,
                                                                          cloudKitDatabase: .none))
        owner.mainContext.autosaveEnabled = false
        let own = owner.mainContext
        let mowing = ServiceItem(name: "Mowing", category: "lawn", unitType: "flat", pricePerUnit: 137.43,
                                 operatorID: "op", sortOrder: 1)
        let salting = ServiceItem(name: "Salting", category: "snow", unitType: "flat", pricePerUnit: 58.19,
                                  operatorID: "op", sortOrder: 2)
        let aeration = ServiceItem(name: "Aeration", category: "lawn", unitType: "flat", pricePerUnit: 96.31,
                                   operatorID: "op", sortOrder: 3)
        [mowing, salting, aeration].forEach { own.insert($0) }
        let pat = Client(name: "Pat", phone: "603-555-0101", address: "1 Main St", operatorID: "op")
        pat.expectedServiceIDs = [mowing.id.uuidString, salting.id.uuidString]
        pat.defaultDiscountPercent = 12.45
        own.insert(pat)
        let contract = Contract(name: "Season", startDate: Date(), endDate: Date().addingTimeInterval(86_400 * 90),
                                operatorID: "op")
        contract.price = 2468.13
        contract.taxRate = 6.35
        own.insert(contract)
        contract.client = pat
        let invoice = Proposal(operatorID: "op", client: pat)
        invoice.discountAmount = 19.29
        own.insert(invoice)
        let line = ProposalLineItem(serviceName: "Mowing", zoneLabel: "", quantity: 1, unitType: "flat",
                                    unitPrice: 311.57)
        own.insert(line)
        line.proposal = invoice
        let payment = Payment(amount: 287.61, method: "cash", receivedAt: Date(), operatorID: "op")
        payment.tipAmount = 7.77
        own.insert(payment)
        let profile = BusinessProfile(operatorID: "op")
        profile.companyName = "Pat's Lawn & Snow"
        profile.defaultTaxRate = 5.55
        own.insert(profile)
        let ownRoute = PlowRoute(name: "Monday", operatorID: "op")
        own.insert(ownRoute)
        let first = RouteStop(order: 0, client: pat)
        let custom = RouteStop(order: 1, customName: "Church lot")
        [first, custom].forEach { own.insert($0) }
        first.route = ownRoute
        custom.route = ownRoute
        try own.save()

        let records = CrewProjector.records(
            operatorID: "op", routes: try own.fetch(FetchDescriptor<PlowRoute>()),
            clients: try own.fetch(FetchDescriptor<Client>()), catalog: try own.fetch(FetchDescriptor<ServiceItem>()),
            profile: profile, access: Access(plan: .pro, clientCount: 1), minimumAppVersion: "2.2.0")
        // Through iCloud's record type and back, as a fetch brings them.
        let zoneID = CKRecordZone.ID(zoneName: zone.name, ownerName: zone.ownerName)
        let fetched = records.compactMap { CrewCloudRecord.crewRecord(from: CrewCloudRecord.ckRecord(from: $0, zoneID: zoneID))?.record }
        try #require(fetched.count == records.count)
        membership.businessID = ""
        try apply(fetched)

        let helperServices = try services()
        #expect(helperServices.count == 3)
        #expect(try stops().count == 2)
        var values: [String: Double] = [:]
        var texts: [String: String] = [:]
        for item in helperServices {
            values["\(item.name).pricePerUnit"] = item.pricePerUnit
            values["\(item.name).sortOrder"] = Double(item.sortOrder)
            texts["\(item.name).text"] = [item.name, item.category, item.unitType, item.unitLabel, item.operatorID].joined(separator: "|")
        }
        for row in try stops() {
            values["\(row.clientName).lat"] = row.latitude
            values["\(row.clientName).lon"] = row.longitude
            values["\(row.clientName).order"] = Double(row.order)
            values["\(row.clientName).target"] = Double(row.targetMinutes)
            texts["\(row.clientName).text"] = ([row.clientName, row.clientPhone, row.clientAddress, row.stopNotes,
                                                row.placeNotes, row.equipmentNotes, row.propertyID]
                                               + row.expectedServiceIDs).joined(separator: "|")
        }
        for route in try routes() { texts["\(route.name).text"] = route.name + "|" + route.operatorID }
        texts["membership"] = [membership.companyName, membership.phone, membership.minimumAppVersion].joined(separator: "|")
        for (key, value) in values {
            #expect(!amounts.contains { abs($0 - value) < 0.000_1 }, "\(key) is \(value)")
        }
        for (key, text) in texts {
            let leaked = amounts.filter { text.contains(String(format: "%.2f", $0)) }
            #expect(leaked.isEmpty, "\(key) carries \(leaked)")
        }
        #expect(helperServices.allSatisfy { $0.pricePerUnit == 0 })
    }
}
