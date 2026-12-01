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

    /// The signed-in business, from the Keychain and the role (the app is
    /// in front, so the Keychain is readable), kept for the background run.
    private func foregroundOwner() -> String? {
        guard let setup else { return nil }
        let owner = Self.owner(role: setup.defaults.string(forKey: UserRole.key), signedInID: KeychainSignIn().load())
        if let owner, !DeviceSync.isRemovalPending() {
            setup.defaults.set(owner, forKey: Self.ownerKey)
            return owner
        }
        setup.defaults.removeObject(forKey: Self.ownerKey)
        return nil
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
        // The next one, whatever this one does.
        try? BGTaskScheduler.shared.submit(Self.request(now: setup.now()))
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
              let owner = owner(role: setup.defaults.string(forKey: UserRole.key),
                                signedInID: setup.defaults.string(forKey: ownerKey)) else { return false }
        return await run(owner: owner, force: false, setup: setup)
    }

    /// Works out the service area, refreshes it and schedules the storm
    /// alert from the result (as Home's storm card works it out). False when
    /// there's no place or no forecast.
    static func run(owner: String, force: Bool, setup: Setup) async -> Bool {
        let context = setup.context
        guard let clients = try? context.fetch(FetchDescriptor<Client>()) else { return false }
        let mine = clients.filter { $0.operatorID == owner && $0.isActive }
        let pins = mine.map { (latitude: $0.latitude, longitude: $0.longitude) }
            .filter { AddressPin.exists(latitude: $0.latitude, longitude: $0.longitude) }
        var businessPin: (latitude: Double, longitude: Double)?
        if pins.isEmpty {
            let profiles = (try? context.fetch(FetchDescriptor<BusinessProfile>())) ?? []
            businessPin = await ServiceArea.businessPin(
                address: BusinessProfiles.current(profiles, operatorID: owner)?.address,
                defaults: setup.defaults, lookUp: setup.lookUpAddress)
        }
        let phone = pins.isEmpty && businessPin == nil ? setup.phone() : nil
        guard let area = ServiceArea.place(clientPins: pins, businessPin: businessPin, phone: phone) else { return false }
        setup.store.serviceArea = area.place
        guard let report = await setup.store.weather(for: area.place, force: force) else { return false }
        let book = StormWatch.Book(
            contracts: (try? context.fetch(FetchDescriptor<Contract>())) ?? [],
            services: (try? context.fetch(FetchDescriptor<ServiceItem>())) ?? [],
            activeClientIDs: Set(mine.map(\.id.uuidString)),
            operatorID: owner,
            checks: (try? context.fetch(FetchDescriptor<TriggerCheck>())) ?? [])
        let now = setup.now()
        let storm = StormWatch.storm(in: report.days, book: book, now: now)
        NotificationService.shared.scheduleWeatherAlert(for: report.days, storm: storm, now: now, center: setup.alerts)
        return true
    }
}
