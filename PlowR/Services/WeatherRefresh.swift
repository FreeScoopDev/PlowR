import BackgroundTasks
import CoreLocation
import Foundation
import SwiftData
import UIKit

/// Keeps the service area's weather, and the evening storm alert, up to
/// date: when the app comes to the front (if the result is stale) and in a
/// background app refresh, so a storm forecast while PlowR is closed is
/// still announced (Joe, 2026-11-30). iOS decides when, and how often, the
/// background refresh runs; it asks for one at least 4 hours after each
/// trip to the background.
///
/// Nothing runs signed out, in client mode, with the database being removed
/// (DeviceSync), or under tests. Location is never asked for.
@MainActor
final class WeatherRefresh {
    static let shared = WeatherRefresh()

    /// Also in `BGTaskSchedulerPermittedIdentifiers` (Info.plist).
    nonisolated static let taskIdentifier = "Scoops.PlowR.weatherRefresh"
    /// The earliest a background refresh is asked for after leaving the app.
    nonisolated static let backgroundInterval: TimeInterval = 4 * 3_600
    /// The business the background refresh is for: written when the app
    /// comes or goes with a business signed in, removed otherwise. A
    /// background launch can't read the sign-in from the Keychain while the
    /// phone is locked. Standard preferences, so Delete Account & Data
    /// removes it.
    nonisolated static let ownerKey = "weatherRefreshOwner"

    /// What a run works with; tests pass their own.
    struct Setup {
        var context: ModelContext
        var store: WeatherStore
        var alerts: any WeatherAlertPosting = SystemWeatherAlerts()
        var defaults: UserDefaults = .standard
        var phone: () -> CLLocationCoordinate2D? = { ServiceArea.phoneLocation() }
        var lookUpAddress: (String) async -> AddressPin.Lookup = { await AddressPin.lookUp($0) }
        var now: () -> Date = { Date() }
    }

    private var setup: Setup?
    private var observers: [NSObjectProtocol] = []

    // MARK: - Who it's for

    /// The business a refresh is for: a signed-in business, never a client.
    nonisolated static func owner(role: String?, signedInID: String?) -> String? {
        guard role == UserRole.business, let id = signedInID, !id.isEmpty else { return nil }
        return id
    }

    /// Whether the refresh may run at all.
    nonisolated static func mayRun(underTests: Bool, removalPending: Bool) -> Bool {
        !underTests && !removalPending
    }

    /// The business kept for the background refresh, if it may still run:
    /// readable with the phone locked (preferences), unlike the Keychain.
    nonisolated static func keptOwner(defaults: UserDefaults) -> String? {
        owner(role: defaults.string(forKey: UserRole.key), signedInID: defaults.string(forKey: ownerKey))
    }

    /// The business to keep after reading the sign-in: the one found, none
    /// when the Keychain says nothing is saved, and the one already kept
    /// when it gave no answer (locked): a failed read never signs out.
    nonisolated static func ownerAfterReading(_ read: KeychainSignIn.Read, role: String?,
                                              kept: String?) -> String? {
        switch read {
        case .found(let id): owner(role: role, signedInID: id)
        case .missing: nil
        case .unreadable: owner(role: role, signedInID: kept)
        }
    }

    /// Signing out (AuthManager.signOut): the business kept for the
    /// background refresh, its address's pin and its service area go, and
    /// no background refresh or storm alert is left waiting.
    static func signedOut(defaults: UserDefaults = .standard, store: WeatherStore? = nil,
                          cancelsTask: Bool = !PlowRApp.isRunningUnderTests) {
        defaults.removeObject(forKey: ownerKey)
        defaults.removeObject(forKey: ServiceArea.addressPinKey)
        (store ?? .shared).forgetServiceArea()
        if cancelsTask {
            BGTaskScheduler.shared.cancel(taskRequestWithIdentifier: taskIdentifier)
            // A storm alert already scheduled was this business's: it goes too.
            SystemWeatherAlerts().replaceWeatherAlert(with: nil)
        }
    }

    /// The background refresh asked for on leaving the app.
    nonisolated static func request(now: Date) -> BGAppRefreshTaskRequest {
        let request = BGAppRefreshTaskRequest(identifier: taskIdentifier)
        request.earliestBeginDate = now.addingTimeInterval(backgroundInterval)
        return request
    }

    // MARK: - Starting

    /// From `PlowRApp.init`, before launch ends (iOS requires the background
    /// task's handler by then). Does nothing under tests.
    func start(container: ModelContainer) {
        guard Self.mayRun(underTests: PlowRApp.isRunningUnderTests, removalPending: false), setup == nil else { return }
        setup = Setup(context: container.mainContext, store: .shared)
        BGTaskScheduler.shared.register(forTaskWithIdentifier: Self.taskIdentifier, using: .main) { task in
            MainActor.assumeIsolated { WeatherRefresh.shared.handle(task) }
        }
        let center = NotificationCenter.default
        observers.append(center.addObserver(forName: UIApplication.didBecomeActiveNotification, object: nil,
                                            queue: .main) { _ in
            MainActor.assumeIsolated { WeatherRefresh.shared.cameToFront() }
        })
        observers.append(center.addObserver(forName: UIApplication.didEnterBackgroundNotification, object: nil,
                                            queue: .main) { _ in
            MainActor.assumeIsolated { WeatherRefresh.shared.wentToBackground() }
        })
    }

    /// The signed-in business, from the Keychain and the role, kept for the
    /// background run. The Keychain can't be read while the phone is locked
    /// (a notification can come during a background launch): then the kept
    /// business stands, and is never removed for a failed read. Sign-out
    /// removes it (`signedOut`).
    private func foregroundOwner() -> String? {
        guard let setup else { return nil }
        let defaults = setup.defaults
        guard !DeviceSync.isRemovalPending() else {
            defaults.removeObject(forKey: Self.ownerKey)
            return nil
        }
        let owner = Self.ownerAfterReading(KeychainSignIn().read(), role: defaults.string(forKey: UserRole.key),
                                           kept: defaults.string(forKey: Self.ownerKey))
        if let owner {
            defaults.set(owner, forKey: Self.ownerKey)
        } else {
            defaults.removeObject(forKey: Self.ownerKey)
        }
        return owner
    }

    /// The role changed (into crew mode or back): nothing waits for the
    /// next trip to the background. Out of the business, the background
    /// refresh and a storm alert already scheduled go; back in, the area is
    /// refreshed (if stale) and its alert scheduled again.
    func roleChanged() {
        guard setup != nil else { return }
        if foregroundOwner() == nil {
            BGTaskScheduler.shared.cancel(taskRequestWithIdentifier: Self.taskIdentifier)
            SystemWeatherAlerts().replaceWeatherAlert(with: nil)
        } else {
            cameToFront()
        }
    }

    private func cameToFront() {
        Task { await refreshServiceArea() }
    }

    private func wentToBackground() {
        guard let setup else { return }
        if foregroundOwner() != nil {
            try? BGTaskScheduler.shared.submit(Self.request(now: setup.now()))
        } else {
            BGTaskScheduler.shared.cancel(taskRequestWithIdentifier: Self.taskIdentifier)
        }
    }

    // MARK: - Running

    /// The service area's weather, refreshed if stale (always, with
    /// `force`: a "try again" tap), then the alert. From the screens and on
    /// coming to the front.
    @discardableResult
    func refreshServiceArea(force: Bool = false) async -> Bool {
        guard let setup, let owner = foregroundOwner() else { return false }
        return await Self.run(owner: owner, force: force, setup: setup)
    }

    private func handle(_ task: BGTask) {
        guard let setup else { task.setTaskCompleted(success: false); return }
        // The next one, whatever this one does, while a business is kept:
        // signed out, the chain ends here.
        if Self.keptOwner(defaults: setup.defaults) != nil {
            try? BGTaskScheduler.shared.submit(Self.request(now: setup.now()))
        }
        let finished = Finished()
        let work = Task {
            let done = await Self.runInBackground(setup: setup,
                                                  removalPending: DeviceSync.isRemovalPending())
            finished.once { task.setTaskCompleted(success: done) }
        }
        task.expirationHandler = {
            work.cancel()
            Task { @MainActor in finished.once { task.setTaskCompleted(success: false) } }
        }
    }

    /// Completes a background task once, whichever comes first.
    private final class Finished {
        private var done = false
        func once(_ body: () -> Void) {
            guard !done else { return }
            done = true
            body()
        }
    }

    /// The background refresh: for the business kept from the last time the
    /// app was in front, if any. Always a fresh fetch unless the store's is
    /// under 20 minutes old.
    static func runInBackground(setup: Setup, removalPending: Bool,
                                underTests: Bool = false) async -> Bool {
        guard mayRun(underTests: underTests, removalPending: removalPending),
              let owner = keptOwner(defaults: setup.defaults) else { return false }
        return await run(owner: owner, force: false, setup: setup)
    }

    /// Works out the service area, refreshes it and schedules the storm
    /// alert from the result (`StormWatch.storm(in:owner:…)`, as Home's
    /// storm card). False when there's no place or no forecast; with no
    /// place, the kept area is cleared. A Delete Account & Data or a
    /// sign-out during an await ends the run with nothing written: the
    /// store's erase generation is checked after every await.
    static func run(owner: String, force: Bool, setup: Setup) async -> Bool {
        let context = setup.context, store = setup.store
        let generation = store.eraseGeneration
        let stillCurrent = { store.eraseGeneration == generation }
        guard let clients = try? context.fetch(FetchDescriptor<Client>()) else { return false }
        let pins = ServiceArea.clientPins(clients, owner: owner)
        var businessPin: (latitude: Double, longitude: Double)?
        if pins.isEmpty {
            let profiles = (try? context.fetch(FetchDescriptor<BusinessProfile>())) ?? []
            businessPin = await ServiceArea.businessPin(
                address: BusinessProfiles.current(profiles, operatorID: owner)?.address,
                defaults: setup.defaults, lookUp: setup.lookUpAddress, stillCurrent: stillCurrent)
            guard stillCurrent() else { return false }
        }
        let phone = pins.isEmpty && businessPin == nil ? setup.phone() : nil
        guard let area = ServiceArea.place(clientPins: pins, businessPin: businessPin, phone: phone) else {
            store.setServiceArea(nil, owner: owner)
            return false
        }
        store.setServiceArea(area.place, owner: owner)
        let report = await store.weather(for: area.place, force: force)
        guard stillCurrent(), let report else { return false }
        let now = setup.now()
        let storm = StormWatch.storm(in: report.days, owner: owner, clients: clients,
                                     contracts: (try? context.fetch(FetchDescriptor<Contract>())) ?? [],
                                     services: (try? context.fetch(FetchDescriptor<ServiceItem>())) ?? [],
                                     checks: (try? context.fetch(FetchDescriptor<TriggerCheck>())) ?? [], now: now)
        NotificationService.shared.scheduleWeatherAlert(for: report.days, storm: storm, now: now, center: setup.alerts)
        return true
    }
}
