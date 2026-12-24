//
//  AccountEraserTests.swift
//  PlowRTests
//

import CloudKit
import CoreLocation
import Foundation
import SwiftData
import Testing
@testable import PlowR

/// Delete Account & Data must leave nothing behind (App Review 5.1.1(v)).
/// These write every kind of thing PlowR stores and check each is gone. The
/// client-mode contact details, notifications, geofences, PDFs and database
/// archives all used to survive a delete.
@MainActor
struct AccountEraserTests {

    final class FakeNotifications: NotificationClearing {
        var pending = ["overdue_invoices", "weather_alert"]
        var delivered = ["overdue_invoices"]
        func removeAllPendingNotificationRequests() { pending = [] }
        func removeAllDeliveredNotifications() { delivered = [] }
    }

    final class FakeRegions: RegionMonitoring {
        var monitoredRegions: Set<CLRegion> = [
            CLCircularRegion(center: .init(latitude: 43, longitude: -76), radius: 100, identifier: "stop-1"),
            CLCircularRegion(center: .init(latitude: 43.1, longitude: -76.1), radius: 100, identifier: "stop-2"),
        ]
        func stopMonitoring(for region: CLRegion) { monitoredRegions.remove(region) }
    }

    /// Crew sharing's zone and saved state, never reaching iCloud.
    @MainActor
    final class FakeCrewErasing: CrewErasing {
        var zoneDeletes = 0
        var localErases = 0
        var zoneError: (any Error)?
        func deleteZone() async throws {
            zoneDeletes += 1
            if let zoneError { throw zoneError }
        }
        func eraseLocalState() throws { localErases += 1 }
    }

    /// Everything a real account has, in throwaway places.
    @MainActor
    final class Account {
        /// Every preference key the app writes, as of this change.
        static let keys = ["clientName", "clientPhone", "clientEmail", "userRole", "completedRoutesCount",
                           "notifyIncludeLocation", "operatorName", ActiveRouteStore.checkpointKey,
                           CalendarSync.enabledKey, CalendarSync.seenKey, CalendarSync.removalOwedKey,
                           EventKitVisitCalendarStore.calendarIDKey, SiteEvents.placedKey,
                           SiteEvents.accessKey, SiteDepartures.key, MapLinks.rememberedAppKey,
                           RecentProblems.key, Subscription.lastCheckedKey, FirstRun.SetupMade.key("op")] + SyncHealth.keys

        let container: ModelContainer
        let context: ModelContext
        let suite: String
        let defaults: UserDefaults
        let folder: URL
        let tmp: URL
        let storeFolder: URL
        let workOrders: URL
        /// The restored-records list (BackupLedger) and iCloud's markers, in memory.
        let restoredList: URL
        let markers = MemoryMarkerStore()
        let tokens = MemoryTokenStore("this-install")
        let routeStore: ActiveRouteStore
        let surfaces = FakeRouteSurfaces()
        let crew = FakeCrewErasing()
        /// A helper's copy of a crew (Application Support/CrewHelper), here.
        let helper: CrewHelperFiles
        let notifications = FakeNotifications()
        let regions = FakeRegions()
        let sites = FakeErasing()
        var widgetCleared = false
        var importPinsStopped = false
        var calendarErased = false
        /// A cached answer for a client's address (weather, maps).
        let cache = URLCache(memoryCapacity: 1_000_000, diskCapacity: 0)
        let cachedRequest = URLRequest(url: URL(filePath: "/forecast/1-Main-St"))

        /// An expense with a receipt photo. In memory nothing is written to
        /// external storage; `receiptFilesBesideTheDatabaseAreDeleted` checks
        /// the photo's file goes on disk.
        static func expenseWithReceipt() -> Expense {
            let expense = Expense(operatorID: "op", amount: 45.2, category: .fuel)
            expense.receiptData = Data(repeating: 7, count: 200_000)
            expense.receiptCapturedAt = Date()
            return expense
        }

        init() throws {
            let suite = "AccountEraserTests-\(UUID().uuidString)"
            let defaults = try #require(UserDefaults(suiteName: suite))
            let folder = FileManager.default.temporaryDirectory.appending(path: suite)
            let container = try ModelContainer(for: Schema(PlowRApp.models),
                                               configurations: ModelConfiguration(isStoredInMemoryOnly: true,
                                                                                  cloudKitDatabase: .none))
            container.mainContext.autosaveEnabled = false   // see ActiveRouteStoreTests.Harness
            self.suite = suite
            self.defaults = defaults
            self.folder = folder
            tmp = folder.appending(path: "tmp")
            storeFolder = folder.appending(path: "store")
            workOrders = folder.appending(path: "clientWorkOrders.json")
            restoredList = folder.appending(path: BackupLedger.fileName)
            helper = CrewHelperFiles(root: folder.appending(path: "CrewHelper", directoryHint: .isDirectory))
            self.container = container
            context = container.mainContext
            routeStore = ActiveRouteStore(defaults: defaults, surfaces: surfaces, now: { Date() })

            // Related records as the app makes them: a client's zone, a route's
            // stop, a proposal's line, each inserted before it's attached.
            let client = Client(name: "Pat Doe", phone: "555-0100", address: "1 Main St", operatorID: "op")
            let zone = PropertyZone(label: "Front")
            let route = PlowRoute(name: "Tuesday", operatorID: "op")
            let stop = RouteStop(order: 0, client: client)
            let proposal = Proposal(operatorID: "op", client: client)
            let line = ProposalLineItem(serviceName: "Mowing", zoneLabel: "", quantity: 1, unitType: "flat", unitPrice: 40)
            let related: [any PersistentModel] = [client, zone, route, stop, proposal, line]
            related.forEach { context.insert($0) }
            zone.client = client
            stop.route = route
            proposal.lineItems = [line]
            let others: [any PersistentModel] = [
                ServiceItem(name: "Mowing", category: "Lawn", unitType: "flat", pricePerUnit: 40, operatorID: "op"),
                BusinessProfile(operatorID: "op"),
                PaymentMethod(operatorID: "op", label: "Venmo", value: "@pat", methodType: "venmo"),
                StopPhoto(operatorID: "op", clientID: client.id.uuidString, routeID: route.id.uuidString,
                          isBefore: true, imageData: Data([1, 2, 3])),
                ScheduledVisit(operatorID: "op", clientID: client.id.uuidString, clientName: client.name,
                               clientAddress: client.address, scheduledDate: Date()),
                ServiceRecord(operatorID: "op", sourceKey: "visit:\(UUID().uuidString)", source: .visit),
                SentText(clientID: client.id.uuidString, kind: "text", body: "Hi", sentAt: Date()),
                TriggerCheck(operatorID: "op", clientID: client.id.uuidString, clientName: client.name,
                             placeID: client.id.uuidString, day: Date()),
                MissedStop(operatorID: "op", clientID: client.id.uuidString, clientName: client.name,
                           placeID: client.id.uuidString, day: Date()),
                Self.expenseWithReceipt(),
                MileageEntry(operatorID: "op", distance: 12, unit: .miles, purpose: "Supply run"),
            ]
            others.forEach { context.insert($0) }
            let property = Property(label: "North lot", address: "2 Elm St", operatorID: "op")
            context.insert(property)
            property.client = client
            let contract = Contract(name: "Season", startDate: Date(), endDate: Date(), operatorID: "op")
            context.insert(contract)
            contract.client = client
            let payment = Payment(amount: 10, method: "Cash", receivedAt: Date(), operatorID: "op")
            context.insert(payment)
            payment.invoice = proposal
            let credit = ClientCredit(kind: .applied, amount: 5, clientID: client.id.uuidString, clientName: client.name,
                                      operatorID: "op", date: Date())
            context.insert(credit)
            credit.invoice = proposal
            let send = DocumentSend(operatorID: "op", sentAt: Date(), channel: "email", recipient: "pat@example.com")
            context.insert(send)
            send.document = proposal
            try context.save()
            routeStore.configure(context: context)
            routeStore.start(route)

            for key in Self.keys where defaults.object(forKey: key) == nil { defaults.set("x", forKey: key) }
            for dir in [tmp, storeFolder] {
                try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            }
            for name in ["INV-0001.pdf", "PlowR_Season_Report.pdf", "PlowR Clients 2026-09-30.csv"] {
                try Data("%PDF".utf8).write(to: tmp.appending(path: name))
            }
            try Data("keep".utf8).write(to: tmp.appending(path: "notes.txt"))
            for name in ["default.store.1790000000.bak", "default.store-wal.1790000000.bak", "default.store", "other.bak"] {
                try Data([0]).write(to: storeFolder.appending(path: name))
            }
            // An archived photo folder, and the live one, which must stay.
            for folder in [".default_SUPPORT.1790000000.bak/_EXTERNAL_DATA", ".default_SUPPORT/_EXTERNAL_DATA"] {
                let dir = storeFolder.appending(path: folder)
                try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
                try Data([9]).write(to: dir.appending(path: "photo"))
            }
            try Data("[]".utf8).write(to: workOrders)
            try Data("{}".utf8).write(to: restoredList)
            let mine = BackupRestoreMarker(operatorID: "op", token: "this-install", firstRestoredAt: Date(),
                                           restoredAt: Date(), madeAt: Date())
            var other = mine
            other.token = "another-install"
            for marker in [mine, other] {
                markers.set(BackupMarkers.encoded(marker), forKey: BackupMarkers.key(token: marker.token))
            }
            let response = URLResponse(url: cachedRequest.url ?? folder, mimeType: "application/json",
                                       expectedContentLength: 2, textEncodingName: nil)
            cache.storeCachedResponse(CachedURLResponse(response: response, data: Data("{}".utf8)), for: cachedRequest)
        }

        func eraser() -> AccountEraser {
            AccountEraser(context: context, defaults: defaults, defaultsDomain: suite, workOrdersFile: workOrders,
                          temporaryDirectory: tmp, urlCache: cache, archiveFolders: [storeFolder], notifications: notifications,
                          regions: regions, sites: sites, routeStore: routeStore, clearWidget: { [unowned self] in widgetCleared = true },
                          stopImportPins: { [unowned self] in importPinsStopped = true },
                          eraseCalendar: { [unowned self] in calendarErased = true },
                          restoredList: restoredList, restoreMarkers: markers, restoreTokens: tokens,
                          crew: CrewErasers(owner: crew, helper: helper))
        }

        /// A helper's whole folder, as a joined phone has it: the membership,
        /// the store and its sidecar files, and another file beside them.
        func writeHelperCopy() throws {
            try helper.save(CrewMembership(zone: CrewZoneIdentity(name: "PlowRCrew", ownerName: "_owner"),
                                           joinedAt: Date()))
            for file in helper.storeFiles { try Data([1]).write(to: file) }
            try Data("{}".utf8).write(to: helper.root.appending(path: "ended.json"))
        }

        func exists(_ url: URL) -> Bool { FileManager.default.fileExists(atPath: url.path) }

        func removeFiles() {
            try? FileManager.default.removeItem(at: folder)
            defaults.removePersistentDomain(forName: suite)
        }
    }

    private func count<T: PersistentModel>(_ model: T.Type, in context: ModelContext) throws -> Int {
        try context.fetchCount(FetchDescriptor<T>())
    }

    @Test func everyModelIsDeleted() throws {
        let account = try Account()
        defer { account.removeFiles() }
        for model in PlowRApp.models { #expect(try count(model, in: account.context) > 0, "\(model) not set up") }
        #expect(account.eraser().eraseAll().isEmpty)
        for model in PlowRApp.models { #expect(try count(model, in: account.context) == 0, "\(model)") }
        // Saved, not waiting for autosave: a fresh context sees them gone too.
        let fresh = ModelContext(account.container)
        for model in PlowRApp.models { #expect(try count(model, in: fresh) == 0, "\(model) unsaved") }
    }

    // The client-mode name, phone and email were left in plain preferences.
    @Test func everyPreferenceIsRemoved() throws {
        let account = try Account()
        defer { account.removeFiles() }
        #expect(account.eraser().eraseAll().isEmpty)
        for key in Account.keys { #expect(account.defaults.object(forKey: key) == nil, "\(key)") }
    }

    @Test func filesAreRemovedButTheLiveStoreIsNot() throws {
        let account = try Account()
        defer { account.removeFiles() }
        #expect(account.eraser().eraseAll().isEmpty)
        #expect(!account.exists(account.workOrders))
        #expect(!account.exists(account.tmp.appending(path: "INV-0001.pdf")))
        #expect(!account.exists(account.tmp.appending(path: "PlowR_Season_Report.pdf")))
        #expect(!account.exists(account.tmp.appending(path: "PlowR Clients 2026-09-30.csv")))
        #expect(account.cache.cachedResponse(for: account.cachedRequest) == nil)
        #expect(!account.exists(account.storeFolder.appending(path: "default.store.1790000000.bak")))
        #expect(!account.exists(account.storeFolder.appending(path: "default.store-wal.1790000000.bak")))
        #expect(!account.exists(account.storeFolder.appending(path: ".default_SUPPORT.1790000000.bak")))
        #expect(account.exists(account.storeFolder.appending(path: ".default_SUPPORT/_EXTERNAL_DATA/photo")))
        // Only PlowR's own leftovers go: the live database and other files stay.
        #expect(account.exists(account.storeFolder.appending(path: "default.store")))
        #expect(account.exists(account.storeFolder.appending(path: "other.bak")))
        #expect(account.exists(account.tmp.appending(path: "notes.txt")))
    }

    // The daily overdue reminder kept firing after a delete, and a route's
    // geofences stayed if the app was killed mid-route.
    @Test func notificationsGeofencesTheRouteAndTheWidgetAreCleared() throws {
        let account = try Account()
        defer { account.removeFiles() }
        #expect(account.routeStore.isActive)
        #expect(account.eraser().eraseAll().isEmpty)
        #expect(account.notifications.pending.isEmpty)
        #expect(account.notifications.delivered.isEmpty)
        #expect(account.regions.monitoredRegions.isEmpty)
        #expect(!account.routeStore.isActive)
        // Ended by the eraser, which also clears every Live Activity, not just
        // by the route store noticing its route was deleted.
        #expect(account.surfaces.calls.last == "clear")
        #expect(account.widgetCleared && account.importPinsStopped)
    }

    // The "PlowR" calendar, with every client's name and address, was left.
    @Test func thePlowRCalendarIsErased() throws {
        let account = try Account()
        defer { account.removeFiles() }
        #expect(account.eraser().eraseAll().isEmpty)
        #expect(account.calendarErased)
    }

    // A restore's list of what it inserted (a file in Application Support)
    // and its markers in iCloud's key-value storage (Backup, critic round 1).
    @Test func theRestoreListAndItsICloudMarkersAreErased() throws {
        let account = try Account()
        defer { account.removeFiles() }
        #expect(account.markers.keys.count == 2, "no markers were set up, so this checks nothing")
        #expect(account.eraser().eraseAll().isEmpty)
        #expect(!account.exists(account.restoredList))
        #expect(BackupMarkers.all(in: account.markers).isEmpty)
        #expect(account.tokens.read() == .missing)
    }

    // Remove from This Device: this install won't sweep again, so its own
    // marker goes (it would hold another device back); other devices'
    // markers, like everything in iCloud, stay.
    @Test func removeFromThisDeviceTakesItsOwnMarkerOnly() throws {
        let account = try Account()
        defer { account.removeFiles() }
        #expect(account.eraser().removeFromThisDevice().isEmpty)
        #expect(!account.exists(account.restoredList))
        #expect(BackupMarkers.all(in: account.markers).map(\.token) == ["another-install"])
        #expect(account.tokens.read() == .missing)
    }

    // Through the real calendar sync, with a calendar in memory.
    @Test func thePlowRCalendarsEventsAreGone() async throws {
        let account = try Account()
        defer { account.removeFiles() }
        let calendar = FakeVisitCalendarStore()
        let sync = CalendarSync(store: calendar, defaults: account.defaults)
        sync.configure(context: account.context)
        sync.operatorID = "op"
        await sync.setEnabled(true)
        #expect(calendar.events.count == 1, "the account's visit wasn't added, so this checks nothing")
        var eraser = account.eraser()
        eraser.eraseCalendar = sync.eraseAll
        #expect(eraser.eraseAll().isEmpty)
        #expect(calendar.events.isEmpty)
        #expect(!calendar.hasCalendar)
    }

    // Preferences say which calendar is PlowR's, even renamed: gone first,
    // the calendar couldn't be found to remove.
    @Test func theCalendarGoesBeforeThePreferences() throws {
        let account = try Account()
        defer { account.removeFiles() }
        var preferencesWereThere = false
        var eraser = account.eraser()
        eraser.eraseCalendar = { [defaults = account.defaults] in
            preferencesWereThere = defaults.object(forKey: "userRole") != nil
        }
        #expect(eraser.eraseAll().isEmpty)
        #expect(preferencesWereThere)
        #expect(account.defaults.object(forKey: "userRole") == nil)
    }

    @Test func aCalendarThatCantBeErasedIsReported() throws {
        let account = try Account()
        defer { account.removeFiles() }
        var eraser = account.eraser()
        eraser.eraseCalendar = { throw CocoaError(.fileWriteUnknown) }
        var signedOut = false
        let failures = eraser.eraseAll(thenSignOut: { signedOut = true })
        #expect(failures.map(\.step) == [AccountEraser.calendarStep])
        #expect(!signedOut)
        #expect(account.defaults.object(forKey: "userRole") != nil)
    }

    // Photos are kept as files beside the database (external storage), which an
    // in-memory store never writes. An on-disk store checks those go too.
    @Test func photoFilesBesideTheDatabaseAreDeleted() throws {
        let account = try Account()
        defer { account.removeFiles() }
        let schema = Schema(PlowRApp.models)
        let disk = try ModelContainer(for: schema, configurations: ModelConfiguration(
            schema: schema, url: account.storeFolder.appending(path: "photos.store"), cloudKitDatabase: .none))
        disk.mainContext.autosaveEnabled = false   // see ActiveRouteStoreTests.Harness
        disk.mainContext.insert(StopPhoto(operatorID: "op", clientID: "c", routeID: "r", isBefore: true,
                                          imageData: Data(repeating: 7, count: 1_000_000)))
        try disk.mainContext.save()
        let external = account.storeFolder.appending(path: ".photos_SUPPORT/_EXTERNAL_DATA")
        let before = (try? FileManager.default.contentsOfDirectory(atPath: external.path)) ?? []
        #expect(!before.isEmpty, "the photo wasn't stored as a file, so this test checks nothing")
        var eraser = account.eraser()
        eraser.context = disk.mainContext
        #expect(eraser.eraseAll().isEmpty)
        let after = (try? FileManager.default.contentsOfDirectory(atPath: external.path)) ?? []
        #expect(after.isEmpty, "photo files left: \(after)")
    }

    // An expense's receipt photo is external storage too (the receipts
    // change fills it): its file goes with the record.
    @Test func receiptFilesBesideTheDatabaseAreDeleted() throws {
        let account = try Account()
        defer { account.removeFiles() }
        let schema = Schema(PlowRApp.models)
        let disk = try ModelContainer(for: schema, configurations: ModelConfiguration(
            schema: schema, url: account.storeFolder.appending(path: "receipts.store"), cloudKitDatabase: .none))
        disk.mainContext.autosaveEnabled = false   // see ActiveRouteStoreTests.Harness
        let expense = Expense(operatorID: "op", amount: 45.2, category: .fuel)
        expense.receiptData = Data(repeating: 7, count: 1_000_000)
        expense.receiptCapturedAt = Date()
        disk.mainContext.insert(expense)
        try disk.mainContext.save()
        let external = account.storeFolder.appending(path: ".receipts_SUPPORT/_EXTERNAL_DATA")
        let before = (try? FileManager.default.contentsOfDirectory(atPath: external.path)) ?? []
        #expect(!before.isEmpty, "the receipt wasn't stored as a file, so this test checks nothing")
        var eraser = account.eraser()
        eraser.context = disk.mainContext
        #expect(eraser.eraseAll().isEmpty)
        let after = (try? FileManager.default.contentsOfDirectory(atPath: external.path)) ?? []
        #expect(after.isEmpty, "receipt files left: \(after)")
    }

    // Delete Everything with iCloud on: the records go and are saved, then
    // it waits for an upload that started after the save, and only then
    // do the preferences go and the sign-out happen (finishErase).
    @Test func deleteEverythingWaitsForICloudBeforeThePreferences() async throws {
        let account = try Account()
        defer { account.removeFiles() }
        let saved = Date(timeIntervalSince1970: 1_800_000_000)
        var eraser = account.eraser()
        eraser.now = { saved }
        var uploads = SyncHealth.Uploads()
        var shown = false
        let wait = ICloudDeleteWait(uploads: { uploads }, now: { saved }, sleep: { _ in
            uploads.ended = [SyncEvent(kind: .exporting, started: saved.addingTimeInterval(1),
                                       ended: saved.addingTimeInterval(3), succeeded: true)]
        })
        let (erased, iCloud) = await eraser.eraseAllWaitingForICloud(wait) { shown = true }
        #expect(iCloud == .confirmed)
        #expect(shown)
        #expect(erased.failures.isEmpty)
        #expect(erased.savedAt == saved)
        for model in PlowRApp.models { #expect(try count(model, in: account.context) == 0, "\(model)") }
        #expect(account.defaults.object(forKey: "userRole") != nil)     // not yet
        var signedOut = false
        #expect(eraser.finishErase(erased.failures, thenSignOut: { signedOut = true }).isEmpty)
        #expect(signedOut)
        for key in Account.keys { #expect(account.defaults.object(forKey: key) == nil, "\(key)") }
    }

    // The time an upload must start after is taken once the last deletion
    // is saved: an upload that started while the models were being deleted
    // one by one may carry only some of them, so it doesn't confirm.
    @Test func theWaitCountsFromTheLastSave() async throws {
        let account = try Account()
        defer { account.removeFiles() }
        let saved = Date(timeIntervalSince1970: 1_800_000_000)
        var eraser = account.eraser()
        var clientsWhenTaken: Int?
        eraser.now = { [account] in
            clientsWhenTaken = try? account.context.fetchCount(FetchDescriptor<Client>())
            return saved
        }
        // Started part-way through the deletes, ended after the last save.
        let partial = SyncEvent(kind: .exporting, started: saved.addingTimeInterval(-1),
                                ended: saved.addingTimeInterval(2), succeeded: true)
        var clock = saved
        let wait = ICloudDeleteWait(uploads: { SyncHealth.Uploads(ended: [partial]) }, now: { clock },
                                    sleep: { clock += $0 })
        let (erased, iCloud) = await eraser.eraseAllWaitingForICloud(wait)
        #expect(clientsWhenTaken == 0)
        #expect(erased.savedAt == saved)
        #expect(iCloud == .timedOut)
        #expect(iCloud.unconfirmed)
    }

    // Nothing to delete, and this device has iCloud's data: nothing goes to
    // iCloud, so no wait, no waiting screen and no "iCloud hasn't confirmed".
    @Test func deleteEverythingOnAnEmptyStoreDoesntWait() async throws {
        let account = try Account()
        defer { account.removeFiles() }
        let empty = try ModelContainer(for: Schema(PlowRApp.models),
                                       configurations: ModelConfiguration(isStoredInMemoryOnly: true, cloudKitDatabase: .none))
        empty.mainContext.autosaveEnabled = false   // see ActiveRouteStoreTests.Harness
        var eraser = account.eraser()
        eraser.context = empty.mainContext
        var asked = false
        let wait = ICloudDeleteWait(uploads: {
            asked = true
            return SyncHealth.Uploads()
        }, importSucceeded: { true }, sleep: { _ in })
        var shown = false
        let (erased, iCloud) = await eraser.eraseAllWaitingForICloud(wait) { shown = true }
        #expect(!erased.hadRecords)
        #expect(iCloud == .skipped)
        #expect(!iCloud.unconfirmed)
        #expect(!shown)
        #expect(!asked)
    }

    // An empty store before this device's first import has worked: the
    // data may be in iCloud and not here. Nothing is deleted, the
    // preferences stay, and there's no wait.
    @Test func deleteEverythingBeforeICloudsDataArrivedDeletesNothing() async throws {
        let account = try Account()
        defer { account.removeFiles() }
        let empty = try ModelContainer(for: Schema(PlowRApp.models),
                                       configurations: ModelConfiguration(isStoredInMemoryOnly: true, cloudKitDatabase: .none))
        empty.mainContext.autosaveEnabled = false   // see ActiveRouteStoreTests.Harness
        var eraser = account.eraser()
        eraser.context = empty.mainContext
        let wait = ICloudDeleteWait(uploads: { SyncHealth.Uploads() }, importSucceeded: { false }, sleep: { _ in })
        var shown = false
        let (erased, iCloud) = await eraser.eraseAllWaitingForICloud(wait) { shown = true }
        #expect(iCloud == .notArrived)
        #expect(!iCloud.unconfirmed)
        #expect(!shown)
        #expect(erased.failures.isEmpty)
        #expect(!account.widgetCleared && !account.importPinsStopped)   // nothing ran
        #expect(account.defaults.object(forKey: "userRole") != nil)
    }

    // iCloud couldn't say whether the account is signed in: deleted here,
    // said unconfirmed at once, with no waiting screen.
    @Test func deleteEverythingWithAnUnknownAccountIsUnconfirmedAtOnce() async throws {
        let account = try Account()
        defer { account.removeFiles() }
        var slept = false
        let wait = ICloudDeleteWait(uploads: { SyncHealth.Uploads() }, account: .couldNotDetermine,
                                    importSucceeded: { false }, sleep: { _ in slept = true })
        var shown = false
        let (erased, iCloud) = await account.eraser().eraseAllWaitingForICloud(wait) { shown = true }
        #expect(iCloud == .accountUnknown)
        #expect(iCloud.unconfirmed)
        #expect(!shown && !slept)
        #expect(erased.failures.isEmpty)
        for model in PlowRApp.models { #expect(try count(model, in: account.context) == 0, "\(model)") }
    }

    // iCloud can't say about the account, the store is empty and no import
    // has worked: nothing is deleted and the user stays signed in, as with
    // the account available.
    @Test(arguments: [ICloudStatus.State.checking, .temporarilyUnavailable, .couldNotDetermine])
    func deleteEverythingWithAnUnknownAccountBeforeICloudsDataArrivedDeletesNothing(
        account state: ICloudStatus.State) async throws {
        let account = try Account()
        defer { account.removeFiles() }
        let empty = try ModelContainer(for: Schema(PlowRApp.models),
                                       configurations: ModelConfiguration(isStoredInMemoryOnly: true, cloudKitDatabase: .none))
        empty.mainContext.autosaveEnabled = false   // see ActiveRouteStoreTests.Harness
        var eraser = account.eraser()
        eraser.context = empty.mainContext
        let wait = ICloudDeleteWait(uploads: { SyncHealth.Uploads() }, account: state,
                                    importSucceeded: { false }, sleep: { _ in })
        var shown = false
        let (erased, iCloud) = await eraser.eraseAllWaitingForICloud(wait) { shown = true }
        #expect(iCloud == .notArrived)
        #expect(!iCloud.unconfirmed)
        #expect(!shown)
        #expect(erased.failures.isEmpty)
        #expect(!account.widgetCleared && !account.importPinsStopped)   // nothing ran
        #expect(account.defaults.object(forKey: "userRole") != nil)
    }

    // Sync off, or no iCloud database: no wait, no waiting screen.
    @Test func deleteEverythingDoesntWaitWithNoICloud() async throws {
        let account = try Account()
        defer { account.removeFiles() }
        var shown = false
        let (erased, iCloud) = await account.eraser().eraseAllWaitingForICloud(nil) { shown = true }
        #expect(iCloud == .skipped)
        #expect(!shown)
        #expect(erased.failures.isEmpty)
    }

    // MARK: Crew sharing

    @Test func deleteEverythingDeletesTheCrewZoneAndItsState() async throws {
        let account = try Account()
        defer { account.removeFiles() }
        let (erased, iCloud) = await account.eraser().eraseAllWaitingForICloud(nil)
        #expect(iCloud == .skipped)
        #expect(erased.failures.isEmpty)
        #expect(account.crew.zoneDeletes == 1)
        #expect(account.crew.localErases == 1)
    }

    // A helper's copy of a crew holds clients' names, addresses and notes:
    // both paths remove the whole folder, and neither asks iCloud for it.
    @Test func deleteEverythingRemovesAHelpersCopy() async throws {
        let account = try Account()
        defer { account.removeFiles() }
        try account.writeHelperCopy()
        try #require(account.exists(account.helper.membershipFile), "the copy wasn't written")
        let (erased, _) = await account.eraser().eraseAllWaitingForICloud(nil)
        #expect(erased.failures.isEmpty)
        #expect(!account.exists(account.helper.root))
        #expect(account.crew.zoneDeletes == 1)
    }

    @Test func removeFromThisDeviceRemovesAHelpersCopy() throws {
        let account = try Account()
        defer { account.removeFiles() }
        try account.writeHelperCopy()
        try #require(account.exists(account.helper.storeFile), "the copy wasn't written")
        #expect(account.eraser().removeFromThisDevice().isEmpty)
        #expect(!account.exists(account.helper.root))
        #expect(account.crew.zoneDeletes == 0)
    }

    /// Recorded work too, sent or not: clients' addresses, and photos of
    /// their places.
    @Test(arguments: [true, false])
    func bothErasePathsRemoveAHelpersRecordedWork(everything: Bool) async throws {
        let account = try Account()
        defer { account.removeFiles() }
        try account.writeHelperCopy()
        let writer = CrewWriter(zone: CrewHelperSyncTests.zone, memberID: "_me", memberName: "Mike")
        let outbox = CrewOutbox(files: account.helper)
        try outbox.save(CrewStopReport(runID: "r", stopID: "s", routeID: "route", clientID: "c", clientName: "Pat",
                                       address: "1 Main St", outcome: .done, memberID: "_me", memberName: "Mike",
                                       appVersion: "2.2.0"), by: writer)
        try outbox.add(CrewPhoto(photoID: "p", reportID: "report-r-s", isBefore: false, takenAt: Date()),
                       picture: Data([9]), by: writer)
        try #require(account.exists(account.helper.pictureFile(photoID: "p")))
        // A leave still owed keeps its own file, and nothing else.
        if !everything { try account.helper.saveLeaveOwed(CrewHelperSyncTests.zone) }
        if everything {
            let (erased, _) = await account.eraser().eraseAllWaitingForICloud(nil)
            #expect(erased.failures.isEmpty)
        } else {
            #expect(account.eraser().removeFromThisDevice().isEmpty)
        }
        #expect(helperFolder(account) == (everything ? [] : [CrewHelperFiles.leaveOwedName]))
    }

    /// The owner's state failing to go doesn't keep a helper's copy.
    @Test func aHelpersCopyGoesEvenWhenTheOwnersStateCant() throws {
        let account = try Account()
        defer { account.removeFiles() }
        try account.writeHelperCopy()
        var eraser = account.eraser()
        eraser.crew = CrewErasers(owner: FailingCrewState(), helper: account.helper)
        #expect(eraser.removeFromThisDevice().map(\.step) == ["crew sharing"])
        #expect(!account.exists(account.helper.root))
    }

    /// A phone on a crew, through the helper's real sync on a fake engine,
    /// with its folder where this account's eraser looks.
    private func joinedHelper(_ account: Account) async throws -> (CrewHelperSyncTests.Harness, CrewHelperSync) {
        let harness = try CrewHelperSyncTests.Harness()
        harness.files = account.helper
        let sync = try await harness.joined()
        sync.start()
        await sync.refresh()
        #expect(account.exists(account.helper.membershipFile))
        return (harness, sync)
    }

    private func helperFolder(_ account: Account) -> [String] {
        ((try? FileManager.default.contentsOfDirectory(atPath: account.helper.root.path)) ?? []).sorted()
    }

    /// Delete Everything on a crew: leaves it in iCloud first, then the
    /// existing steps; nothing of the folder is left.
    @Test func deleteEverythingOnACrewLeavesItFirst() async throws {
        let account = try Account()
        defer { account.removeFiles() }
        let (harness, sync) = try await joinedHelper(account)
        defer { harness.finish() }
        var eraser = account.eraser()
        eraser.crew = CrewErasers(owner: account.crew, helper: sync)
        let (erased, _) = await eraser.eraseAllWaitingForICloud(nil)
        #expect(erased.failures.isEmpty)
        #expect(harness.engine.leaves == [CrewHelperSyncTests.zone])
        #expect(account.crew.zoneDeletes == 1)
        #expect(!account.exists(account.helper.root))
        #expect(sync.status == .notAMember)
    }

    /// A leave iCloud didn't confirm: a failed step (preferences stay), the
    /// copy gone, and only `leave-owed.json` left, holding only the zone.
    /// The retry leaves, and then nothing at all is left.
    @Test func deleteEverythingWhoseLeaveIsNotConfirmedOwesIt() async throws {
        let account = try Account()
        defer { account.removeFiles() }
        let (harness, sync) = try await joinedHelper(account)
        defer { harness.finish() }
        harness.engine.leaveAnswer = .couldNotAsk
        var eraser = account.eraser()
        eraser.crew = CrewErasers(owner: account.crew, helper: sync)
        let (erased, _) = await eraser.eraseAllWaitingForICloud(nil)
        #expect(erased.failures.map(\.step) == [AccountEraser.crewLeaveStep])
        #expect(helperFolder(account) == [CrewHelperFiles.leaveOwedName])
        #expect(account.helper.readLeavesOwed() == [CrewOwedLeave(CrewHelperSyncTests.zone)])
        let json = try JSONSerialization.jsonObject(with: Data(contentsOf: account.helper.leaveOwedFile)) as? [[String: Any]]
        #expect(Set((json?.first ?? [:]).keys) == ["name", "ownerName", "otherAccount"])
        #expect(eraser.finishErase(erased.failures).count == 1)
        #expect(account.defaults.object(forKey: Account.keys[0]) != nil, "preferences stay to retry")
        // Try Again: the owed leave goes through, and the folder with it.
        harness.engine.leaveAnswer = .left
        let (again, _) = await eraser.eraseAllWaitingForICloud(nil)
        #expect(again.failures.isEmpty)
        #expect(harness.engine.leaves == [CrewHelperSyncTests.zone, CrewHelperSyncTests.zone])
        #expect(!account.exists(account.helper.root))
    }

    /// Remove from This Device keeps the phone on the crew in iCloud: no leave.
    @Test func removeFromThisDeviceOnACrewDoesNotLeaveIt() async throws {
        let account = try Account()
        defer { account.removeFiles() }
        let (harness, sync) = try await joinedHelper(account)
        defer { harness.finish() }
        var eraser = account.eraser()
        eraser.crew = CrewErasers(owner: account.crew, helper: sync)
        #expect(eraser.removeFromThisDevice().isEmpty)
        #expect(harness.engine.leaves.isEmpty)
        #expect(!account.exists(account.helper.root))
    }

    /// A leave still owed outlives Remove from This Device too: it is the
    /// person's, and only iCloud's answer ends it.
    @Test func anOwedLeaveOutlivesRemoveFromThisDevice() throws {
        let account = try Account()
        defer { account.removeFiles() }
        try account.writeHelperCopy()
        try account.helper.saveLeaveOwed(CrewHelperSyncTests.zone)
        #expect(account.eraser().removeFromThisDevice().isEmpty)
        #expect(helperFolder(account) == [CrewHelperFiles.leaveOwedName])
    }

    /// The app's eraser covers the app's helper folder, not only a test's.
    @Test func theAppsEraserCoversTheAppsHelperFolder() throws {
        let account = try Account()
        defer { account.removeFiles() }
        let eraser = AccountEraser(context: account.context, archiveFolders: [], routeStore: account.routeStore)
        let crew = try #require(eraser.crew as? CrewErasers)
        // The sync itself, which stops before its folder goes; its folder is the app's.
        #expect(crew.helper as? CrewHelperSync === CrewHelperSync.shared)
        #expect(CrewHelperSync.Dependencies().files.root == CrewHelperFiles.app.root)
        #expect(crew.owner is CrewSync)
    }

    @Test func removeFromThisDeviceLeavesTheCrewZone() throws {
        let account = try Account()
        defer { account.removeFiles() }
        #expect(account.eraser().removeFromThisDevice().isEmpty)
        #expect(account.crew.zoneDeletes == 0)
        #expect(account.crew.localErases == 1)
    }

    /// A zone iCloud didn't confirm deleted is a failure like the others:
    /// the preferences stay and nobody is signed out, so it can be retried.
    @Test func aFailedCrewZoneDeleteIsReported() async throws {
        let account = try Account()
        defer { account.removeFiles() }
        account.crew.zoneError = URLError(.notConnectedToInternet)
        let eraser = account.eraser()
        let (erased, _) = await eraser.eraseAllWaitingForICloud(nil)
        let steps = erased.failures.map(\.step)
        #expect(steps == [AccountEraser.crewZoneStep])
        // Everything else still went.
        for model in PlowRApp.models { #expect(try count(model, in: account.context) == 0, "\(model)") }
        #expect(account.crew.localErases == 1)
        var signedOut = false
        #expect(!eraser.finishErase(erased.failures, thenSignOut: { signedOut = true }).isEmpty)
        #expect(!signedOut)
        #expect(account.defaults.object(forKey: "userRole") != nil)
    }

    /// A zone delete iCloud didn't confirm is tried again at the retry,
    /// even with crew sharing switched off and its state already erased.
    @Test func aFailedCrewZoneDeleteIsTriedAgainWithTheSwitchOff() async throws {
        let account = try Account()
        defer { account.removeFiles() }
        account.defaults.set(true, forKey: CrewSync.switchKey)
        let engine = FakeCrewEngine()
        engine.deleteZoneError = CKError(.networkUnavailable)
        let crew = CrewSync(dependencies: CrewSync.Dependencies(
            defaults: account.defaults, files: CrewSyncFiles(root: account.folder.appending(path: "CrewSync")),
            skipsCloudKit: { false }, syncOff: { false }, plan: { .pro }, makeEngine: { engine }))
        var eraser = account.eraser()
        eraser.crew = crew
        let (first, _) = await eraser.eraseAllWaitingForICloud(nil)
        #expect(first.failures.map(\.step) == [AccountEraser.crewZoneStep])

        account.defaults.set(false, forKey: CrewSync.switchKey)
        engine.deleteZoneError = nil
        let (retry, _) = await eraser.eraseAllWaitingForICloud(nil)
        #expect(engine.deleteZoneCalls == 2)
        #expect(retry.failures.isEmpty)
        // Confirmed: a third erase asks nothing.
        _ = await eraser.eraseAllWaitingForICloud(nil)
        #expect(engine.deleteZoneCalls == 2)
    }

    @Test func aCrewStateThatCantBeErasedIsReported() throws {
        let account = try Account()
        defer { account.removeFiles() }
        let failing = FailingCrewState()
        var eraser = account.eraser()
        eraser.crew = failing
        let steps = eraser.removeFromThisDevice().map(\.step)
        #expect(steps == ["crew sharing"])
    }

    @MainActor
    final class FailingCrewState: CrewErasing {
        func deleteZone() async throws {}
        func eraseLocalState() throws { throw CocoaError(.fileWriteNoPermission) }
    }

    @Test func signedOutOnlyWhenEverythingIsGone() throws {
        let account = try Account()
        defer { account.removeFiles() }
        var signedOut = false
        #expect(account.eraser().eraseAll(thenSignOut: { signedOut = true }).isEmpty)
        #expect(signedOut)
    }

    /// The saved sign-in, held here: a test build isn't signed, so the real
    /// Keychain refuses it (errSecMissingEntitlement, -34018).
    final class FakeSavedSignIn: SavedSignIn {
        var userID: String?
        func save(_ userID: String) { self.userID = userID }
        func load() -> String? { userID }
        func delete() { userID = nil }
    }

    // The sign-out Delete Everything is handed (DeleteDataView passes
    // `authManager.signOut`) must remove the saved Apple ID, not just sign the
    // screen out (App Review 5.1.1(v)). The test above only proves a closure
    // ran. This proves AuthManager.signOut clears what signIn saved; it does
    // not prove DeleteDataView passes it, and the real Keychain calls stay
    // untested (an unsigned test build has no Keychain).
    @Test func deleteEverythingRemovesTheSavedSignIn() throws {
        let account = try Account()
        defer { account.removeFiles() }
        let saved = FakeSavedSignIn()
        let auth = AuthManager(saved: saved)
        auth.signIn(userID: "eraser-test", fullName: nil)
        try #require(saved.userID == "eraser-test", "the sign-in wasn't saved, so this test checks nothing")
        #expect(account.eraser().eraseAll(thenSignOut: auth.signOut).isEmpty)
        #expect(saved.userID == nil)
        #expect(!auth.isSignedIn)
    }

    // On a signed build the database is in the app-group container, not in
    // Application Support, so its own folder is swept for archives too.
    @Test func archivesAreSweptBesideTheLiveDatabase() throws {
        let account = try Account()
        defer { account.removeFiles() }
        let schema = Schema(PlowRApp.models)
        let disk = try ModelContainer(for: schema, configurations: ModelConfiguration(
            schema: schema, url: account.storeFolder.appending(path: "live.store"), cloudKitDatabase: .none))
        disk.mainContext.autosaveEnabled = false   // see ActiveRouteStoreTests.Harness
        let paths = AccountEraser.archiveFolders(for: disk).map(\.standardizedFileURL.path)
        #expect(paths.contains(account.storeFolder.standardizedFileURL.path))
        #expect(paths.contains(URL.applicationSupportDirectory.standardizedFileURL.path))
        // An in-memory store has no folder to sweep.
        #expect(AccountEraser.archiveFolders(for: account.container).count == 1)
    }

    // A folder that exists but can't be read is a failure, not "nothing there":
    // its PDFs would otherwise stay behind while the user is signed out.
    @Test func anUnreadableFolderIsReportedNotSkipped() throws {
        let account = try Account()
        try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: account.tmp.path)
        defer {
            try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: account.tmp.path)
            account.removeFiles()
        }
        var signedOut = false
        let failures = account.eraser().eraseAll(thenSignOut: { signedOut = true })
        #expect(failures.map(\.step) == ["shared files"])
        #expect(!signedOut)
    }

    // A folder that isn't there has nothing in it to remove: not a failure.
    @Test func aMissingFolderIsNotAFailure() throws {
        let account = try Account()
        defer { account.removeFiles() }
        var eraser = account.eraser()
        eraser.temporaryDirectory = account.folder.appending(path: "no-tmp")
        eraser.archiveFolders = [account.folder.appending(path: "no-store")]
        #expect(eraser.eraseAll().isEmpty)
    }

    // A step that fails is reported and the others still run. Preferences are
    // kept, so the app stays on Settings to say what's left and to retry.
    @Test func aFailedStepIsReportedAndTheRestStillRun() throws {
        let account = try Account()
        let locked = account.folder.appending(path: "locked")
        try FileManager.default.createDirectory(at: locked, withIntermediateDirectories: true)
        let stuck = locked.appending(path: "clientWorkOrders.json")
        try Data("[]".utf8).write(to: stuck)
        try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: locked.path)
        defer {
            try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: locked.path)
            account.removeFiles()
        }
        var eraser = account.eraser()
        eraser.workOrdersFile = stuck
        var signedOut = false
        let failures = eraser.eraseAll(thenSignOut: { signedOut = true })
        #expect(failures.map(\.step) == ["work orders"])
        #expect(!signedOut)
        #expect(!account.exists(account.tmp.appending(path: "INV-0001.pdf")))
        #expect(try count(Client.self, in: account.context) == 0)
        #expect(account.notifications.pending.isEmpty)
        #expect(account.regions.monitoredRegions.isEmpty)
        #expect(account.widgetCleared && account.importPinsStopped)
        #expect(account.defaults.object(forKey: "userRole") != nil)
    }

    // A setup check: without it, the cache test above proves nothing.
    @Test func theCacheStartsWithAnAnswer() throws {
        let account = try Account()
        defer { account.removeFiles() }
        #expect(account.cache.cachedResponse(for: account.cachedRequest) != nil)
    }

    // Shared PDFs and CSVs left from last time go at launch; nothing else does.
    @Test func sharedFilesLeftFromLastTimeAreRemoved() throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: "SharedFiles-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        for name in ["INV-0001.pdf", "Report.PDF", "PlowR Clients.csv", "photo.jpg", "notes.txt"] {
            try Data([0]).write(to: folder.appending(path: name))
        }
        // A folder's own files (the system's Inbox, say) aren't PlowR's to remove.
        let inbox = folder.appending(path: "Inbox")
        try FileManager.default.createDirectory(at: inbox, withIntermediateDirectories: true)
        try Data([0]).write(to: inbox.appending(path: "Received.pdf"))
        #expect(AccountEraser.removeSharedFiles(in: folder) == 3)
        let left = try FileManager.default.contentsOfDirectory(atPath: folder.path).sorted()
        #expect(left == ["Inbox", "notes.txt", "photo.jpg"])
        #expect(FileManager.default.fileExists(atPath: inbox.appending(path: "Received.pdf").path))
        #expect(AccountEraser.removeSharedFiles(in: folder.appending(path: "gone")) == 0)
    }

    // A shared PDF is written into a folder of its document's own
    // (DocumentFile), not the top level: launch removes those folders too,
    // and leaves any other subfolder alone.
    @Test func sharedDocumentFoldersAreRemovedAtLaunch() throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: "SharedDocs-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let pdf = DocumentFile.url(name: "Invoice INV-0042 – Dana Smith.pdf", documentID: UUID(), in: folder)
        try Data("%PDF".utf8).write(to: pdf)
        let other = DocumentFile.url(name: "Quote – Dana Smith.pdf", documentID: UUID(), in: folder)
        try Data("%PDF".utf8).write(to: other)
        let inbox = folder.appending(path: "Inbox")
        try FileManager.default.createDirectory(at: inbox, withIntermediateDirectories: true)
        try Data([0]).write(to: inbox.appending(path: "Received.pdf"))
        let removed = AccountEraser.removeSharedFiles(in: folder)
        #expect(removed == 1)
        #expect(!FileManager.default.fileExists(atPath: pdf.path))
        #expect(!FileManager.default.fileExists(atPath: other.path))
        #expect(!FileManager.default.fileExists(atPath: DocumentFile.sharedFolder(in: folder).path))
        let left = try FileManager.default.contentsOfDirectory(atPath: folder.path)
        #expect(left == ["Inbox"])
        #expect(FileManager.default.fileExists(atPath: inbox.appending(path: "Received.pdf").path))
    }

    // Both Delete Account & Data paths remove the shared documents' folders,
    // and leave another subfolder of the temporary folder.
    @Test(arguments: [false, true])
    func sharedDocumentFoldersAreErased(removeFromDevice: Bool) throws {
        let account = try Account()
        defer { account.removeFiles() }
        let pdf = DocumentFile.url(name: "Invoice INV-0042 – Dana Smith.pdf", documentID: UUID(), in: account.tmp)
        try Data("%PDF".utf8).write(to: pdf)
        let inbox = account.tmp.appending(path: "Inbox")
        try FileManager.default.createDirectory(at: inbox, withIntermediateDirectories: true)
        try Data([0]).write(to: inbox.appending(path: "Received.pdf"))
        let eraser = account.eraser()
        let failures = removeFromDevice ? eraser.removeFromThisDevice() : eraser.eraseAll()
        #expect(failures.isEmpty)
        #expect(!account.exists(pdf))
        #expect(!account.exists(DocumentFile.sharedFolder(in: account.tmp)))
        #expect(account.exists(inbox.appending(path: "Received.pdf")))
        #expect(account.exists(account.tmp.appending(path: "notes.txt")))
    }

    // Both paths drop the Undo offer and its pending delete first, without
    // doing it: Remove from This Device deletes no record, so the visit stays.
    @Test(arguments: [false, true])
    func theUndoOfferIsDroppedNotDone(removeFromDevice: Bool) throws {
        let account = try Account()
        defer { account.removeFiles() }
        let center = UndoCenter(sleep: nil, announce: { _ in })
        center.configure(context: account.context)
        let visits = try account.context.fetch(FetchDescriptor<ScheduledVisit>())
        let visit = try #require(visits.first)
        center.delete(visit, scope: .thisVisit, among: visits)
        var eraser = account.eraser()
        eraser.undoCenter = center
        if removeFromDevice {
            _ = eraser.removeFromThisDevice()
            #expect(try count(ScheduledVisit.self, in: account.context) == visits.count)
        } else {
            _ = eraser.eraseAll()
        }
        #expect(center.offer == nil)
        #expect(center.pendingDeletions.isEmpty)
    }

    // The last weather per place, and the service area, kept in Caches.
    @Test(arguments: [false, true])
    func theWeatherFileIsErased(removeFromDevice: Bool) async throws {
        let account = try Account()
        defer { account.removeFiles() }
        let file = account.folder.appending(path: "Weather.json")
        let report = WeatherStoreTests.report()
        let store = WeatherStore(fetcher: { _ in report }, fileURL: file)
        let place = WeatherPlace(latitude: 43.1, longitude: -72.4)
        store.setServiceArea(place, owner: "op")
        await store.refresh(place)
        #expect(account.exists(file), "the store wrote no file, so this checks nothing")
        var eraser = account.eraser()
        eraser.weather = store
        let failures = removeFromDevice ? eraser.removeFromThisDevice() : eraser.eraseAll()
        #expect(failures.isEmpty)
        #expect(!account.exists(file))
        #expect(store.report(for: place) == nil)
    }
}
