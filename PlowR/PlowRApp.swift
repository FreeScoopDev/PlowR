import CoreData
import OSLog
import SwiftUI
import SwiftData
import UIKit

@main
struct PlowRApp: App {
    /// Only for a crew invite's link (CrewInvites): it names the scene
    /// delegate that receives one. Everything else stays with SwiftUI.
    @UIApplicationDelegateAdaptor(PlowRAppDelegate.self) private var appDelegate
    @State private var authManager = AuthManager()
    @Environment(\.scenePhase) private var scenePhase
    /// The role, watched so every switch between the business and crew mode
    /// (by any path) runs what checks for the business again (RoleChangeWork).
    @AppStorage(UserRole.key) private var storedRole = ""
    /// The store, or why it couldn't open (StoreOpening): a store that
    /// can't open shows StoreProblemView instead of stopping the app.
    @State private var store: OpenedStore

    /// Every SwiftData model. The schema is built from this list and Delete
    /// Account & Data deletes every type in it, so a new model can't be left
    /// out of either.
    static let models: [any PersistentModel.Type] = [
        Client.self,
        PlowRoute.self,
        RouteStop.self,
        ServiceItem.self,
        PropertyZone.self,
        BusinessProfile.self,
        Proposal.self,
        Payment.self,
        ClientCredit.self,
        DocumentSend.self,
        ProposalLineItem.self,
        PaymentMethod.self,
        StopPhoto.self,
        ScheduledVisit.self,
        ServiceRecord.self,
        Property.self,
        SentText.self,
        Contract.self,
        TriggerCheck.self,
        MissedStop.self,
        Expense.self,
        MileageEntry.self,
    ]

    init() {
        let schema = Schema(Self.models)
        #if DEBUG
        CrewFeature.storeSwitch(fromLaunch: ProcessInfo.processInfo.arguments)
        #endif
        // iCloud sync's events, watched from before the store opens (first-run
        // setup waits for the first import, CloudImportWait; SyncHealth keeps
        // whether uploads get through).
        if !Self.skipsCloudKit { CloudImportWatch.shared.start() }
        // PlowR Pro: the plan kept from last time until StoreKit answers.
        Subscription.shared.start()
        // A helper's copy of a crew with no membership left to end it is
        // deleted before anything can open it (CrewHelperFiles). Local files
        // only; nothing is asked of iCloud. Not before the first unlock,
        // when the membership can't be read (a later launch checks).
        if !Self.isRunningUnderTests && UIApplication.shared.isProtectedDataAvailable {
            CrewHelperSync.shared.removeOrphanStore()
        }
        // A phone on someone's crew reads their routes, whether or not the
        // business's own store opens. Off in a release build (CrewFeature).
        if !Self.skipsCloudKit { CrewHelperSync.shared.start() }
        #if DEBUG
        // The helper's sample states (`-PlowRDemoHelper`): a stand-in engine,
        // its own folder, and no iCloud.
        if !Self.isRunningUnderTests, let demo = CrewHelperDemo.current { demo.start() }
        #endif
        let store = OpenedStore(open: { Self.makeContainer(schema: schema) },
                                opened: { Self.startUp(with: $0) })
        store.tryOpening()
        _store = State(initialValue: store)
    }

    /// The launch work that reads or writes the store: run once, when it
    /// opens (at launch, or after Try Again), never while it can't.
    private static func startUp(with container: ModelContainer) {
        let remoteChanges = ClientStops.Sweep(container: container)
        // Stops that fell behind their client, before the route in progress
        // is restored from them; then whenever iCloud brings changes. And
        // "Awaiting Response" is for documents sent now: texts set it before.
        // Not under tests, which bring their own store.
        if !Self.isRunningUnderTests {
            ClientStops.updateAll(in: container.mainContext)
            ClientStops.followRemoteChanges(with: remoteChanges)
            // Parts of a payment recorded on two devices, now together.
            Payments.settleAll(in: container.mainContext)
            // Signed contracts keep their services' names (Contracts), once
            // the first iCloud import has settled.
            let mainContext = container.mainContext
            Task { await Contracts.keepServiceNamesOnceSettled(in: mainContext) }
            // An invoice number two devices both gave out (InvoiceRecords).
            InvoiceRecords.resolveDuplicateNumbers(in: container.mainContext)
            DocumentSent.clearTextStamps(in: container.mainContext)
            ClientRemoval.takeInactiveClientsOffRoutes(in: container.mainContext)
            // The Service Log: the same work recorded on two devices, merged.
            ServiceLog.mergeDuplicates(in: container.mainContext)
            // Two people's jobs at one place that two devices brought together.
            CrewTwoPeople.keep(in: container.mainContext)
            CrewPasses.keep(in: container.mainContext)
            CrewPhotos.keep(in: container.mainContext)
            // A restored record iCloud brought too (only after a restore).
            BackupDuplicates.sweep(in: container.mainContext)
            // Other devices' restore markers as iCloud brings them (BackupMarkers).
            if !Self.skipsCloudKit { BackupMarkerWatch.start(container: container) }
            // One profile per business (two devices may each have made one).
            BusinessProfiles.mergeDuplicates(in: container.mainContext)
            // Invoices and spreadsheets shared last time, off the device.
            AccountEraser.removeSharedFiles()
            // Visits completed before it existed, copied in after launch, in
            // passes on a context of its own: a long history is a lot of work.
            let container = container
            Task { await ServiceLog.backfillAll(in: container) }
        }
        // Before any view: a Siri or Control Center launch acts on the route
        // without the UI, and a killed app should come back mid-route.
        ActiveRouteStore.shared.configure(context: container.mainContext)
        // The Undo toast's offers and the deletes they hold back (UndoCenter).
        UndoCenter.shared.configure(context: container.mainContext)
        // Tips (after a reset Delete Account & Data asked for), before any view.
        let records = (try? container.mainContext.fetchCount(FetchDescriptor<ServiceRecord>())) ?? 0
        PlowRTips.configure(hasRunRoute: PlowRTips.hasRunRoute(
            completedRoutes: UserDefaults.standard.integer(forKey: "completedRoutesCount"), serviceRecords: records))
        // Not under tests: the test host is the app, with the app's
        // preferences, and must leave the simulator's calendar alone.
        // Nor in an offline demo launch: the sample visits stay out of the
        // simulator's calendar, and WeatherKit isn't asked.
        if !Self.isRunningUnderTests && !Self.isOfflineDemo {
            CalendarSync.shared.configure(context: container.mainContext)
            // Here, not with the route screen: iOS relaunches the app in the
            // background when the crew reaches or leaves a job site, and holds
            // the crossing until PlowR's monitor is open to take it.
            SiteMonitor.shared.start()
            // Before launch finishes: a tap on a notification goes to its
            // delegate, and reminders follow iCloud's changes.
            AppNotifications.shared.start(context: container.mainContext)
            // The service area's weather and storm alert: on coming to the
            // front and in a background refresh (its handler must be in place
            // before launch ends).
            WeatherRefresh.shared.start(container: container)
            // Crew sharing follows the store like the calendar; with its
            // switch off (always, in a release build) it asks nothing.
            CrewSync.shared.configure(context: container.mainContext)
            remoteChanges.follow(.shared) { CrewSync.shared.ownImportSucceeded() }
        } else if !Self.isRunningUnderTests {
            // An offline demo launch keeps what is the app's own: job-site
            // areas and reminders.
            SiteMonitor.shared.start()
            #if DEBUG
            // The sample crew (`-PlowRDemoCrew`) runs on a stand-in engine
            // and asks nothing of iCloud, so it may follow the store.
            if CrewDemo.current != nil {
                CrewSync.shared.configure(context: container.mainContext)
            }
            #endif
            AppNotifications.shared.start(context: container.mainContext)
        }
    }

    // Whether the iCloud database opened at launch (ICloudStatus reads it).
    // It opens fine for a user not signed in to iCloud: that's the account's
    // status, which ICloudStatus asks CloudKit for.
    static private(set) var isCloudKitAvailable = true

    /// iCloud sync was turned off on this device (DeviceSync), so the database
    /// opened without it on purpose.
    static private(set) var isSyncTurnedOff = false

    // True when the process is running under XCTest. Unit tests inject into the
    // host app, so XCTestConfigurationFilePath is set in the environment.
    //
    // CloudKit mirroring is skipped in that case, and it is not optional. The
    // `try?` below cannot protect against a CloudKit failure: CoreData accepts
    // the configuration, then sets CloudKit up asynchronously on
    // com.apple.coredata.cloudkit.queue and TRAPS rather than throwing. No
    // `catch` can reach that. CI runners are signed out of iCloud and build with
    // CODE_SIGNING_ALLOWED=NO, so they carry no iCloud entitlement at all — the
    // host app dies a few seconds after launch, which surfaces as
    // "Test crashed with signal trap before establishing connection."
    //
    // Tests have no business syncing to a real iCloud database regardless.
    nonisolated static var isRunningUnderTests: Bool {
        ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil
            || NSClassFromString("XCTestCase") != nil
    }

    /// A Debug build launched with `-PlowRDemoOffline YES` (DemoLaunch), which
    /// is how the UI tests launch the app: nothing outside the app is opened
    /// or asked (iCloud, the App Store, WeatherKit, the calendar). A UI
    /// test's app is its own process, so `isRunningUnderTests` is false in
    /// it. Always false in a Release build, which has no DemoLaunch.
    nonisolated static var isOfflineDemo: Bool {
        #if DEBUG
        return DemoLaunch.isOffline
        #else
        return false
        #endif
    }

    /// Where an offline demo launch keeps its store when asked to keep one
    /// between launches (`-PlowRDemoKeepStore YES`, DemoLaunch): a file in a
    /// folder of its own, never the app's store. Nil otherwise (the store is
    /// in memory), and always nil in a Release build.
    nonisolated static var offlineDemoStoreURL: URL? {
        #if DEBUG
        return DemoLaunch.keptStoreURL
        #else
        return nil
        #endif
    }

    /// iCloud is never opened or asked: under tests (above) and in an
    /// offline demo launch. In a Release build this is `isRunningUnderTests`.
    nonisolated static var skipsCloudKit: Bool { isRunningUnderTests || isOfflineDemo }

    static let iCloudContainer = "iCloud.com.Scoops.PlowR"

    /// The store, synced to iCloud. Unnamed like the local one, so both open
    /// the same file: the app-group container on a signed build.
    static func cloudConfiguration(for schema: Schema) -> ModelConfiguration {
        ModelConfiguration(schema: schema, cloudKitDatabase: .private(iCloudContainer))
    }

    /// The same store without an explicit iCloud database. Unverified
    /// whether it stays off iCloud on a signed build: SwiftData's default is
    /// `.automatic`, which can pick the entitlements' container.
    static func localConfiguration(for schema: Schema) -> ModelConfiguration {
        ModelConfiguration(schema: schema)
    }

    /// The same store with iCloud off, said so: for a device whose sync was
    /// turned off (DeviceSync). Not `localConfiguration`, which may sync.
    static func offlineConfiguration(for schema: Schema) -> ModelConfiguration {
        ModelConfiguration(schema: schema, cloudKitDatabase: .none)
    }

    /// The configuration the store opens with when iCloud's didn't, or wasn't
    /// tried: with sync off on this device, every open is said off, the
    /// fallback and the reopen after archiving included, or a new store could
    /// sync iCloud's records into a device that says it doesn't.
    static func fallbackConfiguration(for schema: Schema, syncOff: Bool) -> ModelConfiguration {
        syncOff ? offlineConfiguration(for: schema) : localConfiguration(for: schema)
    }

    /// Opens the store (StoreOpening's rule). Every attempt starts over,
    /// iCloud first: Try Again runs it again in place.
    private static func makeContainer(schema: Schema) -> StoreOpening.Result<ModelContainer> {
        // 0. Remove from This Device: the local database goes before it opens
        //    (its files, never its records, which iCloud would copy), and with
        //    sync off here it opens without iCloud, so nothing comes back.
        if !isRunningUnderTests {
            DeviceSync.removeDatabaseIfAsked(storeAt: localConfiguration(for: schema).url)
            isSyncTurnedOff = DeviceSync.isOff()
        }
        var local = fallbackConfiguration(for: schema, syncOff: isSyncTurnedOff)
        // `-PlowRDemoOffline YES` (DemoLaunch): a store in memory, iCloud said
        // off; or, asked to keep it between launches, a file of its own.
        if isOfflineDemo {
            if let kept = offlineDemoStoreURL {
                local = ModelConfiguration(schema: schema, url: kept, cloudKitDatabase: .none)
            } else {
                local = ModelConfiguration(schema: schema, isStoredInMemoryOnly: true, cloudKitDatabase: .none)
            }
        }
        // 1. The CloudKit-backed store (skipped under test, see above).
        let cloud: (() throws -> ModelContainer)? = skipsCloudKit || isSyncTurnedOff ? nil : {
            let c = try ModelContainer(for: schema, configurations: [cloudConfiguration(for: schema)])
            isCloudKitAvailable = true
            return c
        }
        // 2. Falls back to the local store (iCloud unavailable or signed out),
        //    or opens it with sync off here: iCloud said off, every time.
        // 3. Moves the store aside with a timestamp, never deleting it, and
        //    starts a new one only when Core Data says it can't be migrated to
        //    this model, even with iCloud off. Anything else (a store that
        //    can't be read yet after a restart, one that matches the model, a
        //    full disk) is left in place, and StoreProblemView says so.
        let result = StoreOpening.open(
            cloud: cloud,
            local: {
                isCloudKitAvailable = false
                return try ModelContainer(for: schema, configurations: [local])
            },
            verdict: { StoreArchive.verdict(storeAt: local.url, model: NSManagedObjectModel.makeManagedObjectModel(for: models)) },
            archive: { StoreArchive.archive(storeAt: local.url, stamp: Int(Date().timeIntervalSince1970)) },
            problem: { verdict in
                StoreProblem.reason(for: verdict, protectedDataAvailable: UIApplication.shared.isProtectedDataAvailable,
                                    spaceLow: StoreOpening.isSpaceLow(at: local.url))
            })
        if case .problem(let problem, let details) = result {
            Logger(subsystem: "Scoops.PlowR", category: "Store")
                .error("Couldn't open the store (\(String(describing: problem), privacy: .public)); left in place. \(details.joined(separator: "; "), privacy: .private)")
        }
        return result
    }

    /// Pins an import hasn't looked up yet (the rest of a long list), for
    /// the business signed in here; nothing while signed out or with this
    /// device's data about to be removed. Runs when the app comes to the
    /// front and when a business signs in (at launch, Apple's sign-in check
    /// answers after the app is in front).
    private func lookUpImportPins() {
        guard !Self.isRunningUnderTests else { return }
        guard authManager.isSignedIn, !authManager.userID.isEmpty,
              UserDefaults.standard.string(forKey: UserRole.key) == UserRole.business,
              !DeviceSync.isRemovalPending() else {
            // Signed out (or not a business): a run for whoever was stops.
            ImportPins.shared.cancelRun()
            return
        }
        guard let container = store.container else { return }
        let context = container.mainContext, operatorID = authManager.userID
        Task { await ImportPins.shared.run(in: context, operatorID: operatorID) }
    }

    var body: some Scene {
        WindowGroup {
            Group {
                if let container = store.container {
                    ContentView()
                        .modelContainer(container)
                } else {
                    StoreProblemView(problem: store.problem ?? .other) { store.tryOpening() }
                }
            }
            .environment(authManager)
            .environment(ActiveRouteStore.shared)
            .environment(UndoCenter.shared)
            .environment(CalendarSync.shared)
            .tint(PlowRColor.accent)
        }
        // Signed in after the app came to the front (the launch check
        // answers later): the rest of a long list carries on then.
        .onChange(of: authManager.userID) {
            lookUpImportPins()
            if !Self.isRunningUnderTests { AppNotifications.shared.rebuild(for: authManager) }
        }
        // Into crew mode or back, by any path: the business's reminders,
        // weather alert, and import pins check the role only when they
        // next run, so they run now.
        .onChange(of: storedRole) { old, new in
            guard !Self.isRunningUnderTests else { return }
            RoleChangeWork(auth: authManager, importPins: { lookUpImportPins() }).roleChanged(from: old, to: new)
        }
        // The launch's sign-in check answered: a launch that ends signed out
        // (userID never changes then) clears the reminders left from before.
        .onChange(of: authManager.isChecking) {
            if !Self.isRunningUnderTests { AppNotifications.shared.rebuild(for: authManager) }
        }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active { CrewHelperSync.shared.appBecameActive() }
            // The store that couldn't open is tried again on coming back;
            // until it opens, none of the work below runs.
            guard let container = store.container else {
                if phase == .active { store.tryOpening() }
                return
            }
            // iCloud may have deleted or reordered the route while the app was away.
            if phase == .active {
                if !Self.isRunningUnderTests {
                    ClientStops.updateAll(in: container.mainContext)
                    Payments.settleAll(in: container.mainContext)
                    let mainContext = container.mainContext
                    Task { await Contracts.keepServiceNamesOnceSettled(in: mainContext) }
                    // An invoice number two devices both gave out (InvoiceRecords).
                    InvoiceRecords.resolveDuplicateNumbers(in: container.mainContext)
                    lookUpImportPins()
                    // A subscription that ran out while away sends no update.
                    Task { await Subscription.shared.refresh() }
                }
                // Also asks about a route left running for hours, and brings
                // back a Live Activity the system ended.
                ActiveRouteStore.shared.sceneBecameActive()
                authManager.recheckIfSignedOut()
                CalendarSync.shared.refresh()
                CrewSync.shared.appBecameActive()
            }
            // The Undo offer ends: a delete it held back is done now, before
            // iOS can suspend the app, and before the reminders and the
            // calendar sync below read the visits.
            if phase == .background {
                UndoCenter.shared.sceneDidEnterBackground()
            }
            // Follow-up and overdue reminders from what's on file now: on
            // the way in, and on the way out, so what's due while away is
            // right (NotificationPlanner).
            if (phase == .active || phase == .background) && !Self.isRunningUnderTests {
                AppNotifications.shared.rebuild(for: authManager)
            }
            // The screens leave saving to autosave, which took up to half a
            // minute on a simulator, and a sync waiting for it doesn't run
            // once the app is suspended: add a visit, open Calendar, and it
            // wasn't there. So sync on the way out, from what's in memory.
            if phase == .background {
                CalendarSync.shared.syncNow()
            }
            // Photos stored at full size before PhotoSize, shrunk a few at a time
            // while the app is in front (PhotoShrinkPass); never under tests.
            if phase == .active {
                PhotoShrinking.shared.resume(container: container)
            } else {
                PhotoShrinking.shared.pause()
            }
        }
    }
}
