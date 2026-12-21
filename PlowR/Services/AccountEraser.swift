import CoreLocation
import Foundation
import SwiftData
import UserNotifications

/// Pending and delivered notifications, as `UNUserNotificationCenter` holds
/// them. A protocol so a test can check the delete path clears them.
protocol NotificationClearing {
    func removeAllPendingNotificationRequests()
    func removeAllDeliveredNotifications()
}

extension UNUserNotificationCenter: NotificationClearing {}

/// The geofences legacy region monitoring holds, as `CLLocationManager` has
/// them (for the whole app, not one manager): PlowR 1.7's, stopped by
/// `SiteMonitor` once it has placed its own. A protocol for the same reason.
protocol RegionMonitoring {
    var monitoredRegions: Set<CLRegion> { get }
    func stopMonitoring(for region: CLRegion)
}

extension CLLocationManager: RegionMonitoring {}

/// Delete Account & Data (App Review guideline 5.1.1(v)): removes everything
/// PlowR keeps on this device, and reports anything it couldn't.
///
/// Every place the app stores something is covered here: every SwiftData
/// model (the list the schema is built from, so a new model can't be missed),
/// every preference (the whole domain, so a new key can't be missed either),
/// the work-orders file, the weather file, notifications, geofences, shared PDFs, database
/// archives, the route in progress, the widget's copy of it, the "PlowR"
/// calendar, crew sharing's state, and a helper's copy of a crew.
/// `AccountEraserTests` writes each one and checks it's gone.
///
/// The iCloud copy goes too: the store is mirrored to the private database,
/// so the deletes are exported there, and from there to the user's other
/// devices (confirmed on a device with a control, against the Development
/// database, 2026-10-07). The export runs while the app is open and online.
@MainActor
struct AccountEraser {
    /// A step that failed. The other steps still run.
    struct Failure: Equatable {
        var step: String
        var reason: String
    }

    /// Settings shows this step's reason: only the user can fix it.
    static let calendarStep = "calendar events"
    static let crewZoneStep = "crew sharing in iCloud"
    /// A crew this phone helps on, left in iCloud. Not confirmed, the leave
    /// stays owed (`leave-owed.json`) and is tried again at each launch.
    static let crewLeaveStep = "leaving the crew in iCloud"

    var context: ModelContext
    var models: [any PersistentModel.Type] = PlowRApp.models
    var defaults: UserDefaults = .standard
    /// The preferences domain removed whole.
    var defaultsDomain: String? = Bundle.main.bundleIdentifier
    var fileManager: FileManager = .default
    var workOrdersFile: URL = ClientWorkOrderStore.fileURL
    /// The last weather per place, and its file in Caches (WeatherStore).
    var weather: WeatherStore = .shared
    /// Where shared invoices, proposals and reports are written as PDFs.
    var temporaryDirectory: URL = FileManager.default.temporaryDirectory
    var urlCache: URLCache = .shared
    /// Where `default.store…bak` archives, and archived photo folders, can be:
    /// the store's own folder, and Application Support, where the archive step
    /// used to put them.
    var archiveFolders: [URL]
    var notifications: any NotificationClearing = UNUserNotificationCenter.current()
    var regions: any RegionMonitoring = CLLocationManager()
    /// The job-site areas in iOS's monitor, which iOS keeps in a file of its
    /// own, and PlowR's record of them.
    var sites: any SiteErasing = SiteMonitor.shared
    var routeStore: ActiveRouteStore = .shared
    /// The Undo offer and any delete it holds back: dropped, not done.
    var undoCenter: UndoCenter = .shared
    var clearWidget: @MainActor () -> Void = WidgetDataStore.clear
    /// Map pins an import is still looking up, and the addresses it missed.
    var stopImportPins: @MainActor () -> Void = { ImportPins.shared.stop() }
    /// The "PlowR" calendar and every event PlowR added: client names and
    /// addresses, with reminders.
    var eraseCalendar: @MainActor () throws -> Void = { try CalendarSync.shared.eraseAll() }
    /// What iCloud sync reported, held in memory after its preferences go.
    var forgetSyncHealth: @MainActor () -> Void = { SyncHealth.shared.forget() }
    /// The list of what restores from a backup file inserted (BackupLedger),
    /// in Application Support.
    var restoredList: URL = BackupLedger.appFile
    /// iCloud's key-value storage, where each restore leaves a marker for
    /// the user's other devices (BackupMarkers). Memory only under tests.
    var restoreMarkers: any BackupMarkerStore = BackupMarkers.appStore
    /// This install's token for those markers, in the Keychain.
    var restoreTokens: any BackupTokenStore = BackupMarkers.appTokens
    /// Crew: the owner's zone in the crew container (Delete Everything), and
    /// on this device (both paths) what the owner's crew sharing keeps and a
    /// helper's copy of a crew (`CrewErasers`).
    var crew: any CrewErasing = CrewErasers.app
    var now: () -> Date = { Date() }

    /// Removes everything it can. Returns the steps that failed; empty means
    /// everything on this device is gone.
    ///
    /// Preferences go last, and only when every other step worked: removing
    /// them resets the app to its first screen, which would hide the message
    /// saying what's left, and the role kept there lets the user try again.
    ///
    /// Synchronous, so it can't wait for iCloud: it doesn't delete crew
    /// sharing's zone (`deleteCrewZone`). The app's Delete Everything is
    /// `eraseAllWaitingForICloud`, which does.
    func eraseAll() -> [Failure] {
        let erased = eraseAllButPreferences()
        return finishErase(erased.failures)
    }

    /// What Delete Everything did before its preferences step: the steps
    /// that failed, and when the deletions were saved (nil if that save
    /// failed), for the wait for iCloud (ICloudDeleteWait).
    struct Erased {
        var failures: [Failure]
        var savedAt: Date?
        /// Whether there were records to delete. None: nothing goes to
        /// iCloud, so there's no upload to wait for.
        var hadRecords = true
    }

    /// Delete Everything up to, not including, the preferences.
    func eraseAllButPreferences() -> Erased {
        var failures: [Failure] = []
        var savedAt: Date?
        func attempt(_ step: String, _ body: () throws -> Void) {
            do { try body() } catch { failures.append(Failure(step: step, reason: error.localizedDescription)) }
        }
        // Before anything: a pending delete mustn't run into the erase.
        undoCenter.discardAll()
        // The route first: ending it shows its last progress, read from its models.
        routeStore.eraseAll()
        stopImportPins()
        // A count that can't be read counts as records: better to wait.
        let hadRecords = hasRecords()
        for model in models {
            attempt("\(model) records") { try deleteAll(model) }
        }
        // `delete(model:)` is documented to take effect at the next save. On
        // iOS 26 the records are already gone before this (a test that drops
        // the save stays green), so it is kept for the documented behaviour,
        // and so a failed save is reported rather than left to autosave.
        attempt("saving the deletions") {
            try context.save()
            // Taken the moment the last deletion is written (the save, or
            // on iOS 26 the last `delete(model:)` just before it), and
            // before anything else: the wait confirms only with an upload
            // that STARTED after this, which can't be missing any deletion.
            // An upload that started earlier, while the models were being
            // deleted one by one, may carry only some, so it never counts.
            // Round 1 took the time before the deletions so such an upload
            // wasn't missed; that let a partial one confirm. Missing it now
            // costs at most a false "iCloud hasn't confirmed" (if nothing
            // uploads after), never a false "confirmed".
            savedAt = now()
        }
        failures += eraseFromDevice()
        // The restore markers in iCloud: every record is gone, so there's
        // nothing left for them to guard; and this install's token.
        BackupMarkers.eraseAll(in: restoreMarkers, tokens: restoreTokens)
        // Before preferences: they say which calendar is PlowR's.
        attempt(Self.calendarStep) { try eraseCalendar() }
        return Erased(failures: failures, savedAt: savedAt, hadRecords: hadRecords)
    }

    /// Delete Everything's last step: the preferences, only when every
    /// other step worked. Returns `failures`.
    @discardableResult
    func finishErase(_ failures: [Failure]) -> [Failure] {
        if failures.isEmpty, let defaultsDomain {
            defaults.removePersistentDomain(forName: defaultsDomain)
            forgetSyncHealth()
            // After the preferences go: the tips store can be erased only at
            // the next launch, before TipKit opens it.
            PlowRTips.scheduleReset(defaults: defaults)
        }
        return failures
    }

    /// The preferences step and the sign-out, only when nothing failed.
    func finishErase(_ failures: [Failure], thenSignOut signOut: () -> Void) -> [Failure] {
        finishErase(failures)
        if failures.isEmpty { signOut() }
        return failures
    }

    /// Delete Everything with the wait for iCloud: the records go and are
    /// saved, then, with `wait` (the iCloud database open and sync on),
    /// `waiting()` puts up the "Removing your data from iCloud…" screen and
    /// this waits for an upload that started after the save to end
    /// (ICloudDeleteWait). The preferences step and the sign-out are left
    /// to `finishErase`, so whatever iCloud answered can be said first.
    ///
    /// Unless iCloud is definitely not in use (no wait), an empty store
    /// before this device's first import has worked deletes nothing at all
    /// (`.notArrived`), whatever iCloud says about the account: the data
    /// may be in iCloud and not here yet.
    func eraseAllWaitingForICloud(_ wait: ICloudDeleteWait?,
                                  waiting: () -> Void = {}) async -> (erased: Erased, iCloud: ICloudDeleteWait.Outcome) {
        if let wait, ICloudDeleteWait.notArrivedYet(account: wait.account, hasRecords: hasRecords(),
                                                     importSucceeded: wait.importSucceeded()) {
            return (Erased(failures: [], savedAt: nil, hadRecords: false), .notArrived)
        }
        // A crew this phone helps on is left first, then the existing
        // steps; a leave iCloud didn't confirm is a failure like any other
        // (the copy still goes below, and the leave stays owed).
        var crewFailures = await leaveHelpersCrew()
        // The crew zone in iCloud next, while the engine can still be
        // stopped before anything else saves. A delete iCloud didn't confirm
        // is a failure like any other: the zone ends every crew member's
        // share, and its records are the business's.
        crewFailures += await deleteCrewZone()
        var erased = eraseAllButPreferences()
        erased.failures = crewFailures + erased.failures
        guard let wait, let savedAt = erased.savedAt else { return (erased, .skipped) }
        // iCloud couldn't say whether this account is signed in: whether
        // the deletions reach it can't be known, so it's said at once.
        guard wait.accountKnown else { return (erased, .accountUnknown) }
        // Nothing was there to delete (and this device has iCloud's data):
        // nothing goes to iCloud to wait for.
        guard erased.hadRecords else { return (erased, .skipped) }
        waiting()
        return (erased, await wait.wait(forUploadAfter: savedAt))
    }

    /// Deletes crew sharing's zone in iCloud, if one may exist.
    func deleteCrewZone() async -> [Failure] {
        do {
            try await crew.deleteZone()
            return []
        } catch {
            return [Failure(step: Self.crewZoneStep, reason: error.localizedDescription)]
        }
    }

    /// Leaves a crew this phone helps on, if it is on one or owes a leave.
    func leaveHelpersCrew() async -> [Failure] {
        do {
            try await crew.leaveHelpersCrew()
            return []
        } catch {
            return [Failure(step: Self.crewLeaveStep, reason: error.localizedDescription)]
        }
    }

    /// Whether the store holds any record. One that can't be counted counts.
    private func hasRecords() -> Bool {
        models.contains { ((try? count($0)) ?? 1) > 0 }
    }

    /// Remove from This Device: everything PlowR keeps on this device only,
    /// and nothing in iCloud. No record is deleted through the database:
    /// that's what tells iCloud to delete it everywhere. Instead iCloud sync
    /// is turned off here and the database's files are removed at the next
    /// launch, before it opens (DeviceSync). The "PlowR" calendar is left:
    /// it's in the user's calendars, in iCloud for most, so removing it here
    /// would remove it on their other devices too.
    func removeFromThisDevice() -> [Failure] {
        var failures: [Failure] = []
        undoCenter.discardAll()
        routeStore.eraseAll()
        stopImportPins()
        // This install's own restore marker, before its token and list go:
        // it won't sweep again, so its marker mustn't hold another device
        // back. Other devices' markers, like everything in iCloud, stay.
        BackupMarkers.eraseOwn(in: restoreMarkers, tokens: restoreTokens)
        failures += eraseFromDevice()
        // Only when everything else went: the database can't be got back, and
        // the failures stay on screen (Settings) to retry.
        if failures.isEmpty {
            if let defaultsDomain { defaults.removePersistentDomain(forName: defaultsDomain) }
            forgetSyncHealth()
            // After the preferences go: these are about the device, not the account.
            DeviceSync.scheduleRemoval(defaults: defaults)
            PlowRTips.scheduleReset(defaults: defaults)
        }
        return failures
    }

    /// Erases, then signs out only if nothing failed (as `eraseAll(thenSignOut:)`).
    func removeFromThisDevice(thenSignOut signOut: () -> Void) -> [Failure] {
        let failures = removeFromThisDevice()
        if failures.isEmpty { signOut() }
        return failures
    }

    /// What's on this device only: files, notifications, geofences, the widget.
    private func eraseFromDevice() -> [Failure] {
        var failures: [Failure] = []
        func attempt(_ step: String, _ body: () throws -> Void) {
            do { try body() } catch { failures.append(Failure(step: step, reason: error.localizedDescription)) }
        }
        attempt("work orders") { try removeIfPresent(workOrdersFile) }
        attempt("restored records list") { try removeIfPresent(restoredList) }
        attempt("weather") { try weather.eraseAll() }
        // Crew sharing's saved state and the crew's photos kept here, and a
        // helper's copy of a crew (Application Support/CrewHelper); never the
        // owner's zone, which Delete Everything deletes in iCloud first.
        attempt("crew sharing") { try crew.eraseLocalState() }
        // Documents and exported spreadsheets (CSVExport) left from sharing.
        attempt("shared files") {
            for file in try Self.sharedFiles(in: temporaryDirectory, fileManager: fileManager) {
                attempt("shared file \(file.lastPathComponent)") { try removeIfPresent(file) }
            }
        }
        // Weather and elevation answers for client addresses (URLSession.shared;
        // MapKit keeps its own cache, which an app can't clear).
        urlCache.removeAllCachedResponses()
        for folder in archiveFolders {
            attempt("database archives in \(folder.lastPathComponent)") {
                let archives = try files(in: folder) { Self.isArchive($0) }
                for file in archives {
                    attempt("database archive \(file.lastPathComponent)") { try removeIfPresent(file) }
                }
            }
        }
        notifications.removeAllPendingNotificationRequests()
        notifications.removeAllDeliveredNotifications()
        for region in regions.monitoredRegions { regions.stopMonitoring(for: region) }
        sites.eraseAll()
        clearWidget()
        return failures
    }

    /// Erases everything, then signs out only if nothing failed, so what's
    /// left can be retried while still signed in. No wait for iCloud.
    func eraseAll(thenSignOut signOut: () -> Void) -> [Failure] {
        let failures = eraseAll()
        if failures.isEmpty { signOut() }
        return failures
    }

    /// The folders the database and its `.bak` archives can be in: the store's
    /// own (the app-group container on a signed build) and Application Support,
    /// where the archive step has been putting them.
    static func archiveFolders(for container: ModelContainer) -> [URL] {
        var folders = [URL.applicationSupportDirectory]
        for configuration in container.configurations where configuration.url.path != "/dev/null" {
            let folder = configuration.url.deletingLastPathComponent()
            if !folders.contains(where: { $0.standardizedFileURL.path == folder.standardizedFileURL.path }) {
                folders.append(folder)
            }
        }
        return folders
    }

    /// Documents and spreadsheets written to share: the PDFs and CSVs
    /// (CSVExport's) at the top level of `folder`, and the folder that
    /// `DocumentFile` writes each document's PDF under, which goes whole,
    /// with every document's folder in it; and a backup's own copies: a
    /// `.plowrbackup` and the backup work folder (Backup.workFolderName),
    /// where a backup is written and read. Nothing else in `folder`, and no
    /// other subfolder, is PlowR's to remove. No folder means none.
    nonisolated static func sharedFiles(in folder: URL, fileManager: FileManager = .default) throws -> [URL] {
        try files(in: folder, fileManager: fileManager) {
            ["pdf", "csv", Backup.fileExtension].contains($0.pathExtension.lowercased())
                || $0.lastPathComponent == DocumentFile.sharedFolderName
                || $0.lastPathComponent == Backup.workFolderName
        }
    }

    /// Shared documents left from last time: a PDF holds a client's name,
    /// address and money, and nothing else removes it. At launch, when no
    /// share sheet can still be using one. Returns how many were removed
    /// (the shared documents' folder counts as one).
    @discardableResult
    nonisolated static func removeSharedFiles(in folder: URL = FileManager.default.temporaryDirectory,
                                              fileManager: FileManager = .default) -> Int {
        ((try? sharedFiles(in: folder, fileManager: fileManager)) ?? []).reduce(0) { count, file in
            (try? fileManager.removeItem(at: file)) == nil ? count : count + 1
        }
    }

    /// A `.bak` archive that StoreArchive made: one of the database's files,
    /// or the folder of photos kept beside it.
    nonisolated static func isArchive(_ url: URL) -> Bool {
        let name = url.lastPathComponent
        return url.pathExtension == "bak" && (name.hasPrefix("default.store") || name.hasPrefix(".default_SUPPORT."))
    }

    private func deleteAll<T: PersistentModel>(_ model: T.Type) throws {
        try context.delete(model: model)
    }

    private func count<T: PersistentModel>(_ model: T.Type) throws -> Int {
        try context.fetchCount(FetchDescriptor<T>())
    }

    /// The files in `folder` that `keep` accepts. No folder means no files;
    /// a folder that can't be read is an error, not "nothing there".
    private func files(in folder: URL, where keep: (URL) -> Bool) throws -> [URL] {
        try Self.files(in: folder, fileManager: fileManager, where: keep)
    }

    private nonisolated static func files(in folder: URL, fileManager: FileManager,
                                          where keep: (URL) -> Bool) throws -> [URL] {
        do {
            return try fileManager.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil).filter(keep)
        } catch CocoaError.fileReadNoSuchFile {
            return []
        }
    }

    private func removeIfPresent(_ url: URL) throws {
        guard fileManager.fileExists(atPath: url.path) else { return }
        try fileManager.removeItem(at: url)
    }
}

/// Delete Everything's wait for iCloud. Saving the deletions only starts
/// their upload: going straight on to sign out, someone closing PlowR at
/// once could leave them unsent. So with the iCloud database open and sync
/// on, Settings waits, at most `limit`, for an upload that started after
/// the last deletion was saved to end (SyncHealth.uploads). Purging
/// iCloud's copy directly isn't possible: SwiftData doesn't expose the
/// CloudKit container's purge.
@MainActor
struct ICloudDeleteWait {
    /// The longest Delete Everything waits for iCloud.
    static let limit: TimeInterval = 60
    /// How often it looks.
    static let interval: TimeInterval = 0.5

    enum Outcome: Equatable {
        /// iCloud took the deletions.
        case confirmed
        /// The upload carrying them failed, and none worked before the limit.
        case failed
        /// No upload ended in time.
        case timedOut
        /// iCloud couldn't say whether this account is signed in (still
        /// checking, needs attention, or unknown): nothing to wait on, and
        /// nothing confirmed.
        case accountUnknown
        /// Nothing deleted: the store is empty, but this device's first
        /// import from iCloud hasn't worked, so iCloud's data may not be
        /// here yet. Preferences stay and the user stays signed in.
        case notArrived
        /// Nothing to wait for: sync off, no iCloud database, no iCloud
        /// account, nothing to delete, or the save failed.
        case skipped

        /// Deleted here, but iCloud hasn't confirmed it.
        var unconfirmed: Bool { self == .failed || self == .timedOut || self == .accountUnknown }
    }

    /// What the uploads say so far (`reading`).
    enum Reading: Equatable {
        case confirmed
        /// No upload after the save has worked, and one has failed.
        case failed
        case waiting
    }

    /// This launch's uploads (SyncHealth.uploads).
    var uploads: () -> SyncHealth.Uploads
    /// The iCloud account's state when Delete Everything was chosen
    /// (ICloudStatus): available, or one of `unknownAccountStates`.
    var account: ICloudStatus.State = .available
    /// False when iCloud couldn't say whether the account is signed in.
    var accountKnown: Bool { !Self.unknownAccountStates.contains(account) }
    /// Whether an import from iCloud has worked on this device since launch
    /// (CloudImportWatch.importSucceeded).
    var importSucceeded: () -> Bool = { true }
    var now: () -> Date = { Date() }
    var sleep: (TimeInterval) async -> Void = { try? await Task.sleep(for: .seconds($0)) }

    /// Whether there's an iCloud to wait for. The database opens with no
    /// iCloud account too, and then nothing uploads: the account must be
    /// available (ICloudStatus) as well.
    nonisolated static func applies(databaseOpened: Bool, syncOff: Bool, account: ICloudStatus.State) -> Bool {
        databaseOpened && !syncOff && account == .available
    }

    /// Account states where iCloud may hold the data but can't say: the
    /// deletion is reported unconfirmed at once, with no wait.
    nonisolated static let unknownAccountStates: Set<ICloudStatus.State> = [
        .checking, .temporarilyUnavailable, .couldNotDetermine
    ]

    /// The app's wait, or nil when there's nothing to wait for.
    static func forApp() -> ICloudDeleteWait? {
        forApp(databaseOpened: PlowRApp.isCloudKitAvailable, syncOff: PlowRApp.isSyncTurnedOff,
               iCloud: .shared, health: .shared, importSucceeded: { CloudImportWatch.shared.importSucceeded })
    }

    /// The wait for these conditions (tests pass their own). No account,
    /// or a restricted one: nil, nothing goes to iCloud.
    static func forApp(databaseOpened: Bool, syncOff: Bool, iCloud: ICloudStatus, health: SyncHealth,
                       importSucceeded: @escaping () -> Bool) -> ICloudDeleteWait? {
        let state = iCloud.state
        if applies(databaseOpened: databaseOpened, syncOff: syncOff, account: state) {
            return ICloudDeleteWait(uploads: { health.uploads }, account: state, importSucceeded: importSucceeded)
        }
        guard databaseOpened, !syncOff, unknownAccountStates.contains(state) else { return nil }
        return ICloudDeleteWait(uploads: { health.uploads }, account: state, importSucceeded: importSucceeded)
    }

    /// The one rule for "confirmed". `lastSave` is when the last deletion
    /// was written (AccountEraser). Confirmed only when an upload that
    /// STARTED at or after it has ended successfully, and no upload is
    /// still running: an upload exports everything written before it
    /// starts, so that one carried every deletion. An upload that started
    /// earlier, even one that ended after, may have carried only some.
    nonisolated static func reading(_ uploads: SyncHealth.Uploads, lastSave: Date) -> Reading {
        let after = uploads.ended.filter { $0.started >= lastSave }
        if after.contains(where: { $0.succeeded }) && uploads.inProgress.isEmpty { return .confirmed }
        if after.contains(where: { !$0.succeeded }) && !after.contains(where: { $0.succeeded }) { return .failed }
        return .waiting
    }

    /// Whether Delete Everything must not run: this device's store empty,
    /// and no import from iCloud has worked on it yet, so the user's data
    /// may be in iCloud and not here. That holds whether the account is
    /// available or iCloud can't say (`unknownAccountStates`); only with no
    /// account or a restricted one (or sync off, no iCloud database: no
    /// wait at all) is iCloud definitely not in use, and the empty store
    /// really is nothing to delete.
    nonisolated static func notArrivedYet(account: ICloudStatus.State, hasRecords: Bool, importSucceeded: Bool) -> Bool {
        let iCloudMayHoldData = account == .available || unknownAccountStates.contains(account)
        return iCloudMayHoldData && !importSucceeded && !hasRecords
    }

    /// Waits for an upload that started at or after `lastSave` to end
    /// successfully (`reading`). A failed one isn't the end: iCloud sync
    /// retries, so it waits on, and says `.failed` only at the limit.
    func wait(forUploadAfter lastSave: Date) async -> Outcome {
        guard accountKnown else { return .accountUnknown }
        let start = now()
        while true {
            let reading = Self.reading(uploads(), lastSave: lastSave)
            if reading == .confirmed { return .confirmed }
            if now().timeIntervalSince(start) >= Self.limit || Task.isCancelled {
                return reading == .failed ? .failed : .timedOut
            }
            await sleep(Self.interval)
        }
    }

    /// What Settings says before signing out when iCloud hasn't confirmed.
    static let unconfirmedMessage = "Your data was deleted from this device, but iCloud hasn't confirmed it has removed its copy yet. Keep PlowR installed and open it once more where you have a signal, so the deletion can reach iCloud and your other devices."

    /// What Settings says when the store is empty before iCloud's data has
    /// arrived (`.notArrived`). Nothing was deleted, and the user stays signed in.
    static let notArrivedMessage = "Your PlowR data in iCloud hasn't arrived on this device yet, so it can't be deleted from here now. Nothing was deleted. Try again in a few minutes with a signal, or use Delete Everything on another device. To take PlowR's data off this device now, use Remove from This Device; Delete Everything will work here once your iCloud data has arrived."
}
