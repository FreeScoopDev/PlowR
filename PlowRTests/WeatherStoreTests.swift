import BackgroundTasks
import CoreLocation
import Foundation
import SwiftData
import Testing
import UserNotifications
@testable import PlowR

/// The one weather store: freshness, shared requests, failures, the file on
/// disk, the service area, and the background refresh's storm alert. No
/// test asks WeatherKit: every fetcher here is a stand-in.
@MainActor
struct WeatherStoreTests {

    /// A clock the test moves.
    final class Clock: @unchecked Sendable {
        var now = Date(timeIntervalSince1970: 1_800_000_000)
    }

    /// Counts calls and answers with `report`, or fails, after `delay`.
    actor FakeFetcher {
        var calls: [WeatherPlace] = []
        var failing = false
        let delay: Duration
        init(delay: Duration = .zero) { self.delay = delay }
        func setFailing(_ value: Bool) { failing = value }
        func fetch(_ place: WeatherPlace, report: WeatherReport) async throws -> WeatherReport {
            calls.append(place)
            if delay > .zero { try? await Task.sleep(for: delay) }
            if failing { throw URLError(.notConnectedToInternet) }
            return report
        }
    }

    nonisolated static func report(temperature: Double = 30, days: [DayForecast] = []) -> WeatherReport {
        WeatherReport(current: WeatherCondition(temperatureF: temperature, description: "Snow", symbolName: "cloud.snow.fill",
                                                windSpeedMph: 5, windDirectionDegrees: 0),
                      days: days)
    }

    private let place = WeatherPlace(latitude: 43.123, longitude: -72.456)

    private func makeStore(_ fake: FakeFetcher, clock: Clock, report: WeatherReport = WeatherStoreTests.report(),
                           file: URL? = nil) -> WeatherStore {
        WeatherStore(fetcher: { try await fake.fetch($0, report: report) }, now: { clock.now }, fileURL: file)
    }

    private func tempFile() -> URL {
        FileManager.default.temporaryDirectory.appending(path: "WeatherStoreTests-\(UUID().uuidString)/Weather.json")
    }

    // MARK: - Rounding

    @Test func placesAreRoundedToAboutAKilometre() {
        #expect(place.latitude == 43.12)
        #expect(place.longitude == -72.46)
        #expect(WeatherPlace(latitude: 43.1249, longitude: -72.4551) == place)
    }

    // MARK: - Freshness

    @Test func aFreshResultIsUsedWithoutAsking() async {
        let fake = FakeFetcher(), clock = Clock()
        let store = makeStore(fake, clock: clock)
        await store.refresh(place)
        clock.now += WeatherRules.freshFor - 1
        await store.refresh(place)
        let calls = await fake.calls.count
        #expect(calls == 1)
    }

    @Test func aStaleResultIsShownWhileItRefreshes() async {
        let fake = FakeFetcher(delay: .milliseconds(200)), clock = Clock()
        let store = makeStore(fake, clock: clock)
        await store.refresh(place)
        let first = clock.now
        clock.now += WeatherRules.freshFor
        let refreshing = Task { await store.refresh(place) }
        try? await Task.sleep(for: .milliseconds(50))
        // Still the old result, with its time, while the new one comes.
        let during = store.status(for: place)
        #expect(during == .shown(Self.report(), asOf: first, failed: false))
        await refreshing.value
        let calls = await fake.calls.count
        #expect(calls == 2)
        #expect(store.status(for: place) == .shown(Self.report(), asOf: clock.now, failed: false))
    }

    @Test func aResultOverADayOldIsNotShown() async {
        let fake = FakeFetcher(), clock = Clock()
        let store = makeStore(fake, clock: clock)
        await store.refresh(place)
        clock.now += WeatherRules.shownFor - 1
        #expect(store.report(for: place) != nil)
        clock.now += 1
        #expect(store.report(for: place) == nil)
        #expect(store.status(for: place) == nil)
    }

    @Test func asksForTheSamePlaceAtOnceShareOneRequest() async {
        let fake = FakeFetcher(delay: .milliseconds(100)), clock = Clock()
        let store = makeStore(fake, clock: clock)
        async let first: Void = store.refresh(place)
        async let second: Void = store.refresh(place, force: true)
        async let third = store.weather(for: place)
        _ = await (first, second, third)
        let calls = await fake.calls.count
        #expect(calls == 1)
        #expect(store.report(for: place) == Self.report())
    }

    @Test func aFailedRefreshKeepsTheOldResultAndSaysSo() async {
        let fake = FakeFetcher(), clock = Clock()
        let store = makeStore(fake, clock: clock)
        await store.refresh(place)
        let fetched = clock.now
        await fake.setFailing(true)
        clock.now += 3_600
        await store.refresh(place)
        #expect(store.status(for: place) == .shown(Self.report(), asOf: fetched, failed: true))
        let text = store.freshnessText(for: place) ?? ""
        #expect(text.hasPrefix("Couldn't update · as of "))
        // Tried again and working: the mark goes.
        await fake.setFailing(false)
        await store.refresh(place, force: true)
        #expect(store.status(for: place) == .shown(Self.report(), asOf: clock.now, failed: false))
    }

    @Test func noResultAndAFailureIsUnavailable() async {
        let fake = FakeFetcher(), clock = Clock()
        await fake.setFailing(true)
        let store = makeStore(fake, clock: clock)
        #expect(store.status(for: place) == nil)
        await store.refresh(place)
        #expect(store.status(for: place) == .unavailable)
        #expect(store.freshnessText(for: place) == "Weather unavailable")
    }

    @Test func aFailedPlaceWaitsFiveMinutesUnlessTapped() async {
        let fake = FakeFetcher(), clock = Clock()
        await fake.setFailing(true)
        let store = makeStore(fake, clock: clock)
        await store.refresh(place)
        // The route screen's next fixes: not due, so no request each time.
        let failed = store.entries[place]
        #expect(failed?.failedAt == clock.now && failed?.fetchedAt == nil)
        #expect(!WeatherRules.needsRefresh(failed, now: clock.now + WeatherRules.retryAfter - 1))
        clock.now += WeatherRules.retryAfter - 1
        await store.refresh(place)
        #expect(await fake.calls.count == 1)
        // A tap asks at once.
        await store.refresh(place, force: true)
        #expect(await fake.calls.count == 2)
        // Five minutes after the last failure it's due again by itself.
        #expect(WeatherRules.needsRefresh(store.entries[place], now: clock.now + WeatherRules.retryAfter))
        clock.now += WeatherRules.retryAfter
        await store.refresh(place)
        #expect(await fake.calls.count == 3)
        // The route screen's own pacing across places.
        #expect(WeatherRules.mayAskAgain(lastAsked: nil, now: clock.now))
        #expect(!WeatherRules.mayAskAgain(lastAsked: clock.now - 60, now: clock.now))
        #expect(WeatherRules.mayAskAgain(lastAsked: clock.now - WeatherRules.retryAfter, now: clock.now))
    }

    @Test func theLineSaysWhenItsFrom() {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "America/New_York") ?? .current
        let locale = Locale(identifier: "en_US")
        let asOf = calendar.date(from: DateComponents(year: 2027, month: 1, day: 12, hour: 18, minute: 40)) ?? .now
        let report = Self.report()
        let today = WeatherRules.freshnessText(.shown(report, asOf: asOf, failed: false),
                                               now: asOf + 600, calendar: calendar, locale: locale)
        #expect(today == "as of 6:40\u{202F}PM" || today == "as of 6:40 PM")
        let failed = WeatherRules.freshnessText(.shown(report, asOf: asOf, failed: true),
                                                now: asOf + 600, calendar: calendar, locale: locale) ?? ""
        #expect(failed.hasPrefix("Couldn't update · as of 6:40"))
        let nextDay = WeatherRules.freshnessText(.shown(report, asOf: asOf, failed: false),
                                                 now: asOf + 8 * 3_600, calendar: calendar, locale: locale) ?? ""
        #expect(nextDay.hasPrefix("as of yesterday 6:40"))
        #expect(WeatherRules.freshnessText(.loading, now: asOf) == nil)
    }

    // MARK: - On disk

    @Test func theLastResultsSurviveALaunch() async throws {
        let fake = FakeFetcher(), clock = Clock(), file = tempFile()
        defer { try? FileManager.default.removeItem(at: file.deletingLastPathComponent()) }
        let store = makeStore(fake, clock: clock, file: file)
        store.setServiceArea(place, owner: "op")
        await store.refresh(place)
        #expect(FileManager.default.fileExists(atPath: file.path))

        let relaunched = makeStore(FakeFetcher(), clock: clock, file: file)
        #expect(relaunched.serviceArea(for: "op") == place)
        #expect(relaunched.report(for: place) == Self.report())
        // A day later the file's result isn't shown.
        clock.now += WeatherRules.shownFor
        let dayLater = makeStore(FakeFetcher(), clock: clock, file: file)
        #expect(dayLater.report(for: place) == nil)
    }

    @Test func erasingForgetsEverythingAndRemovesTheFile() async throws {
        let fake = FakeFetcher(), clock = Clock(), file = tempFile()
        defer { try? FileManager.default.removeItem(at: file.deletingLastPathComponent()) }
        let store = makeStore(fake, clock: clock, file: file)
        store.setServiceArea(place, owner: "op")
        await store.refresh(place)
        #expect(FileManager.default.fileExists(atPath: file.path))
        try store.eraseAll()
        #expect(!FileManager.default.fileExists(atPath: file.path))
        #expect(store.report(for: place) == nil)
        #expect(store.serviceArea(for: "op") == nil)
        #expect(makeStore(FakeFetcher(), clock: clock, file: file).report(for: place) == nil)
    }

    // MARK: - The service area

    @Test func theServiceAreaIsTheMiddleOfTheClientsPins() {
        let pins: [(latitude: Double, longitude: Double)] = [(43.10, -72.40), (43.20, -72.50), (43.30, -72.60)]
        let area = ServiceArea.place(clientPins: pins, businessPin: (40, -70), phone: CLLocationCoordinate2D(latitude: 1, longitude: 1))
        #expect(area?.source == .clients)
        #expect(area?.place == WeatherPlace(latitude: 43.20, longitude: -72.50))
    }

    @Test func oneFarClientDoesNotMoveTheArea() {
        // A median, not a mean: a client two states away leaves it at home.
        let pins: [(latitude: Double, longitude: Double)] = [(43.10, -72.40), (43.12, -72.42), (43.14, -72.44),
                                                            (30.00, -90.00)]
        let area = ServiceArea.place(clientPins: pins, businessPin: nil, phone: nil)
        #expect(area?.place == WeatherPlace(latitude: 43.11, longitude: -72.43))
    }

    @Test func withoutPinsTheBusinessAddressThenThePhone() {
        let unpinned: [(latitude: Double, longitude: Double)] = [(0, 0)]
        let phone = CLLocationCoordinate2D(latitude: 44.5, longitude: -73.2)
        let fromAddress = ServiceArea.place(clientPins: unpinned, businessPin: (42.0, -71.0), phone: phone)
        #expect(fromAddress?.source == .businessAddress)
        #expect(fromAddress?.place == WeatherPlace(latitude: 42.0, longitude: -71.0))
        let fromPhone = ServiceArea.place(clientPins: unpinned, businessPin: nil, phone: phone)
        #expect(fromPhone?.source == .phone)
        #expect(fromPhone?.place == WeatherPlace(phone))
        #expect(ServiceArea.place(clientPins: [], businessPin: nil, phone: nil) == nil)
    }

    @Test func inactiveAndOtherBusinessesClientsDoNotCount() throws {
        let w = try world()
        defer { w.defaults.removePersistentDomain(forName: w.suite) }
        let inactive = Client(name: "Far", phone: "", address: "", operatorID: "op")
        inactive.latitude = 30
        inactive.longitude = -90
        inactive.isActive = false
        let theirs = Client(name: "Theirs", phone: "", address: "", operatorID: "other")
        theirs.latitude = 35
        theirs.longitude = -80
        w.context.insert(inactive)
        w.context.insert(theirs)
        let clients = try w.context.fetch(FetchDescriptor<Client>())
        #expect(clients.count == 3)
        let pins = ServiceArea.clientPins(clients, owner: "op")
        #expect(pins.count == 1 && pins.first?.latitude == 43.1 && pins.first?.longitude == -72.4)
        let area = ServiceArea.place(clients: clients, owner: "op", businessPin: nil, phone: nil)
        #expect(area?.source == .clients)
        #expect(area?.place == WeatherPlace(latitude: 43.1, longitude: -72.4))
    }

    @Test func anotherBusinesssAreaIsNone() async throws {
        let clock = Clock(), file = tempFile()
        defer { try? FileManager.default.removeItem(at: file.deletingLastPathComponent()) }
        let store = makeStore(FakeFetcher(), clock: clock, file: file)
        store.setServiceArea(place, owner: "op")
        #expect(store.serviceArea(for: "op") == place)
        #expect(store.serviceArea(for: "other") == nil)
        #expect(store.serviceArea(for: "") == nil)
        #expect(store.serviceArea(for: nil) == nil)
        // The owner survives a launch with the area.
        let relaunched = makeStore(FakeFetcher(), clock: clock, file: file)
        #expect(relaunched.serviceArea(for: "op") == place)
        #expect(relaunched.serviceArea(for: "other") == nil)
    }

    @Test func theBusinessAddressIsLookedUpOnceUntilItChanges() async throws {
        let suite = "WeatherStoreTests-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        var lookups: [String] = []
        let lookUp: (String) async -> AddressPin.Lookup = { address in
            lookups.append(address)
            return .found(latitude: 42.5, longitude: -71.5)
        }
        let first = await ServiceArea.businessPin(address: "1 Main St", defaults: defaults, lookUp: lookUp)
        let again = await ServiceArea.businessPin(address: "1 Main St", defaults: defaults, lookUp: lookUp)
        #expect(first?.latitude == 42.5 && again?.longitude == -71.5)
        #expect(lookups == ["1 Main St"])
        _ = await ServiceArea.businessPin(address: "9 Elm St", defaults: defaults, lookUp: lookUp)
        #expect(lookups == ["1 Main St", "9 Elm St"])
        let none = await ServiceArea.businessPin(address: "  ", defaults: defaults, lookUp: lookUp)
        #expect(none == nil)
        #expect(lookups.count == 2)
    }

    // MARK: - The background refresh and the alert

    /// Records what the alert would be.
    final class FakeAlerts: WeatherAlertPosting {
        var posted: [UNNotificationRequest?] = []
        func replaceWeatherAlert(with request: UNNotificationRequest?) { posted.append(request) }
    }

    private struct World {
        let container: ModelContainer
        let context: ModelContext
        let defaults: UserDefaults
        let suite: String
    }

    /// A snow business ("op") with one pinned active client.
    private func world() throws -> World {
        let container = try ModelContainer(
            for: Schema(PlowRApp.models),
            configurations: ModelConfiguration(isStoredInMemoryOnly: true, cloudKitDatabase: .none))
        let context = container.mainContext
        context.autosaveEnabled = false
        let client = Client(name: "Ann", phone: "", address: "1 Main St", operatorID: "op")
        client.latitude = 43.1
        client.longitude = -72.4
        context.insert(client)
        context.insert(ServiceItem(name: "Clearing", category: ServiceCatalog.snowKey, unitType: "flat",
                                   pricePerUnit: 50, operatorID: "op"))
        try context.save()
        let suite = "WeatherStoreTests-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        return World(container: container, context: context, defaults: defaults, suite: suite)
    }

    /// Three inches of snow the day after tomorrow.
    private func stormReport(now: Date) -> WeatherReport {
        let today = Calendar.current.startOfDay(for: now)
        let days = (0..<3).map { offset in
            DayForecast(date: Calendar.current.date(byAdding: .day, value: offset, to: today) ?? today,
                        maxTempF: 30, minTempF: 20, weatherCode: offset == 2 ? 73 : 0,
                        precipitationMm: offset == 2 ? 20 : 0, snowfallInches: offset == 2 ? 3 : 0)
        }
        return Self.report(days: days)
    }

    @Test func theBackgroundRefreshSchedulesTheStormAlert() async throws {
        let w = try world()
        defer { w.defaults.removePersistentDomain(forName: w.suite) }
        w.defaults.set(UserRole.business, forKey: UserRole.key)
        w.defaults.set("op", forKey: WeatherRefresh.ownerKey)
        let clock = Clock()
        let fake = FakeFetcher()
        let report = stormReport(now: clock.now)
        let store = WeatherStore(fetcher: { try await fake.fetch($0, report: report) }, now: { clock.now }, fileURL: nil)
        let alerts = FakeAlerts()
        let setup = WeatherRefresh.Setup(context: w.context, store: store, alerts: alerts, defaults: w.defaults,
                                         phone: { nil }, lookUpAddress: { _ in .failed(.notFound) }, now: { clock.now })
        let ran = await WeatherRefresh.runInBackground(setup: setup, removalPending: false)
        #expect(ran)
        let calls = await fake.calls
        #expect(calls == [WeatherPlace(latitude: 43.1, longitude: -72.4)])
        #expect(store.serviceArea(for: "op") == WeatherPlace(latitude: 43.1, longitude: -72.4))
        let request = try #require(alerts.posted.last ?? nil)
        #expect(request.identifier == "weather_alert")
        let trigger = try #require(request.trigger as? UNCalendarNotificationTrigger)
        #expect(trigger.dateComponents.hour == 18)
        #expect(request.content.body.contains("3"))
    }

    @Test func nothingRunsSignedOutInClientModeOrUnderTests() async throws {
        let w = try world()
        defer { w.defaults.removePersistentDomain(forName: w.suite) }
        let clock = Clock()
        let fake = FakeFetcher()
        let report = stormReport(now: clock.now)
        let store = WeatherStore(fetcher: { try await fake.fetch($0, report: report) }, now: { clock.now }, fileURL: nil)
        let alerts = FakeAlerts()
        let setup = WeatherRefresh.Setup(context: w.context, store: store, alerts: alerts, defaults: w.defaults,
                                         phone: { nil }, lookUpAddress: { _ in .failed(.notFound) }, now: { clock.now })
        // Signed out: no business kept for the background.
        w.defaults.set(UserRole.business, forKey: UserRole.key)
        #expect(await WeatherRefresh.runInBackground(setup: setup, removalPending: false) == false)
        // Client mode.
        w.defaults.set("op", forKey: WeatherRefresh.ownerKey)
        w.defaults.set(UserRole.client, forKey: UserRole.key)
        #expect(await WeatherRefresh.runInBackground(setup: setup, removalPending: false) == false)
        // The database about to be removed, or under tests.
        w.defaults.set(UserRole.business, forKey: UserRole.key)
        #expect(await WeatherRefresh.runInBackground(setup: setup, removalPending: true) == false)
        #expect(await WeatherRefresh.runInBackground(setup: setup, removalPending: false, underTests: true) == false)
        let calls = await fake.calls.count
        #expect(calls == 0)
        #expect(alerts.posted.isEmpty)
        #expect(WeatherRefresh.owner(role: UserRole.business, signedInID: "") == nil)
        #expect(WeatherRefresh.owner(role: UserRole.business, signedInID: "op") == "op")
    }

    private func setup(_ w: World, store: WeatherStore, alerts: FakeAlerts, clock: Clock,
                       lookUp: @escaping (String) async -> AddressPin.Lookup = { _ in .failed(.notFound) })
        -> WeatherRefresh.Setup {
        WeatherRefresh.Setup(context: w.context, store: store, alerts: alerts, defaults: w.defaults,
                             phone: { nil }, lookUpAddress: lookUp, now: { clock.now })
    }

    @Test func noPlaceClearsTheKeptArea() async throws {
        let w = try world()
        defer { w.defaults.removePersistentDomain(forName: w.suite) }
        let clock = Clock(), fake = FakeFetcher()
        let store = makeStore(fake, clock: clock)
        let refresh = setup(w, store: store, alerts: FakeAlerts(), clock: clock)
        #expect(await WeatherRefresh.run(owner: "op", force: false, setup: refresh))
        #expect(store.serviceArea(for: "op") != nil)
        // The one client goes inactive; no address, no phone: no area.
        try w.context.fetch(FetchDescriptor<Client>()).forEach { $0.isActive = false }
        #expect(await WeatherRefresh.run(owner: "op", force: false, setup: refresh) == false)
        #expect(store.serviceArea(for: "op") == nil)
    }

    @Test func signingOutForgetsTheBusiness() async throws {
        let w = try world()
        defer { w.defaults.removePersistentDomain(forName: w.suite) }
        let clock = Clock(), fake = FakeFetcher(), file = tempFile()
        defer { try? FileManager.default.removeItem(at: file.deletingLastPathComponent()) }
        let store = makeStore(fake, clock: clock, file: file)
        w.defaults.set(UserRole.business, forKey: UserRole.key)
        w.defaults.set("op", forKey: WeatherRefresh.ownerKey)
        w.defaults.set(Data([1]), forKey: ServiceArea.addressPinKey)
        store.setServiceArea(place, owner: "op")
        #expect(WeatherRefresh.keptOwner(defaults: w.defaults) == "op")
        WeatherRefresh.signedOut(defaults: w.defaults, store: store, cancelsTask: false)
        // No business kept: the background task isn't asked for again.
        #expect(WeatherRefresh.keptOwner(defaults: w.defaults) == nil)
        #expect(w.defaults.object(forKey: WeatherRefresh.ownerKey) == nil)
        #expect(w.defaults.object(forKey: ServiceArea.addressPinKey) == nil)
        #expect(store.serviceArea(for: "op") == nil)
        #expect(makeStore(FakeFetcher(), clock: clock, file: file).serviceArea(for: "op") == nil)
        let refresh = setup(w, store: store, alerts: FakeAlerts(), clock: clock)
        #expect(await WeatherRefresh.runInBackground(setup: refresh, removalPending: false) == false)
        #expect(await fake.calls.isEmpty)
    }

    @Test func aLockedKeychainNeverSignsOut() {
        let business = UserRole.business
        #expect(WeatherRefresh.ownerAfterReading(.unreadable, role: business, kept: "op") == "op")
        #expect(WeatherRefresh.ownerAfterReading(.unreadable, role: business, kept: nil) == nil)
        #expect(WeatherRefresh.ownerAfterReading(.missing, role: business, kept: "op") == nil)
        #expect(WeatherRefresh.ownerAfterReading(.found("new"), role: business, kept: "op") == "new")
        #expect(WeatherRefresh.ownerAfterReading(.found("op"), role: UserRole.client, kept: "op") == nil)
    }

    @Test func anEraseDuringTheAddressLookupWritesNothing() async throws {
        let w = try world()
        defer { w.defaults.removePersistentDomain(forName: w.suite) }
        try w.context.fetch(FetchDescriptor<Client>()).forEach { $0.isActive = false }
        let profile = BusinessProfile(operatorID: "op")
        profile.address = "1 Main St"
        w.context.insert(profile)
        let clock = Clock(), fake = FakeFetcher(), file = tempFile(), alerts = FakeAlerts()
        defer { try? FileManager.default.removeItem(at: file.deletingLastPathComponent()) }
        let store = makeStore(fake, clock: clock, report: stormReport(now: clock.now), file: file)
        store.setServiceArea(place, owner: "op")
        // Delete Account & Data lands while the address is being looked up.
        let refresh = setup(w, store: store, alerts: alerts, clock: clock) { _ in
            try? store.eraseAll()
            w.defaults.removePersistentDomain(forName: w.suite)
            return .found(latitude: 42.5, longitude: -71.5)
        }
        #expect(await WeatherRefresh.run(owner: "op", force: false, setup: refresh) == false)
        #expect(!FileManager.default.fileExists(atPath: file.path))
        #expect(w.defaults.object(forKey: ServiceArea.addressPinKey) == nil)
        #expect(store.serviceArea(for: "op") == nil)
        #expect(await fake.calls.isEmpty)
        #expect(alerts.posted.isEmpty)
    }

    /// A sign-out while the forecast is fetched, with a forecast already
    /// kept for the place: the kept one is still there when the fetch
    /// returns, so only the erase generation stops the run. Nothing is
    /// written and no alert is posted.
    @Test func aSignOutDuringTheFetchPostsNothing() async throws {
        let w = try world()
        defer { w.defaults.removePersistentDomain(forName: w.suite) }
        let clock = Clock(), file = tempFile(), alerts = FakeAlerts(), box = StoreBox()
        defer { try? FileManager.default.removeItem(at: file.deletingLastPathComponent()) }
        let report = stormReport(now: clock.now)
        let signsOut = Flag()
        let store = WeatherStore(fetcher: { _ in
            if await MainActor.run(body: { signsOut.on }) {
                await MainActor.run {
                    if let store = box.store { WeatherRefresh.signedOut(defaults: w.defaults, store: store, cancelsTask: false) }
                }
            }
            return report
        }, now: { clock.now }, fileURL: file)
        box.store = store
        let refresh = setup(w, store: store, alerts: alerts, clock: clock)
        // A first run keeps a forecast for the place.
        #expect(await WeatherRefresh.run(owner: "op", force: false, setup: refresh))
        let place = WeatherPlace(latitude: 43.1, longitude: -72.4)
        #expect(store.report(for: place) != nil)
        alerts.posted = []
        // Stale, so the next run fetches again; the sign-out lands meanwhile.
        clock.now += WeatherRules.freshFor
        signsOut.on = true
        #expect(await WeatherRefresh.run(owner: "op", force: false, setup: refresh) == false)
        #expect(alerts.posted.isEmpty)
        #expect(store.serviceArea(for: "op") == nil)
        // The file holds no area for the business either.
        #expect(WeatherStore(fileURL: file).serviceArea(for: "op") == nil)
    }

    /// Signing out reaches the weather (AuthManager.signOut → WeatherRefresh.signedOut).
    @Test func signingOutOfTheAppForgetsTheWeathersBusiness() throws {
        let owner = "WeatherStoreTests-\(UUID().uuidString)"
        let place = WeatherPlace(latitude: 43.1, longitude: -72.4)
        WeatherStore.shared.setServiceArea(place, owner: owner)
        UserDefaults.standard.set(owner, forKey: WeatherRefresh.ownerKey)
        defer {
            WeatherStore.shared.setServiceArea(nil, owner: owner)
            UserDefaults.standard.removeObject(forKey: WeatherRefresh.ownerKey)
        }
        #expect(WeatherStore.shared.serviceArea(for: owner) == place)
        let auth = AuthManager(saved: WeatherSignInStub())
        auth.signOut()
        #expect(WeatherStore.shared.serviceArea(for: owner) == nil)
        #expect(UserDefaults.standard.string(forKey: WeatherRefresh.ownerKey) == nil)
    }

    final class Flag: @unchecked Sendable {
        var on = false
    }

    /// A sign-in kept nowhere.
    struct WeatherSignInStub: SavedSignIn {
        func save(_ userID: String) {}
        func load() -> String? { nil }
        func delete() {}
    }

    /// Lets a fetcher reach the store it belongs to.
    final class StoreBox: @unchecked Sendable {
        var store: WeatherStore?
    }

    @Test func anEraseDuringTheFetchWritesNothing() async throws {
        let w = try world()
        defer { w.defaults.removePersistentDomain(forName: w.suite) }
        let clock = Clock(), file = tempFile(), alerts = FakeAlerts(), box = StoreBox()
        defer { try? FileManager.default.removeItem(at: file.deletingLastPathComponent()) }
        let report = stormReport(now: clock.now)
        let store = WeatherStore(fetcher: { _ in
            await MainActor.run { try? box.store?.eraseAll() }
            return report
        }, now: { clock.now }, fileURL: file)
        box.store = store
        let refresh = setup(w, store: store, alerts: alerts, clock: clock)
        #expect(await WeatherRefresh.run(owner: "op", force: false, setup: refresh) == false)
        #expect(!FileManager.default.fileExists(atPath: file.path))
        #expect(store.serviceArea(for: "op") == nil)
        #expect(store.report(for: WeatherPlace(latitude: 43.1, longitude: -72.4)) == nil)
        #expect(alerts.posted.isEmpty)
    }

    @Test func theStormIsTheBusinesssActiveClientsOnly() throws {
        let w = try world()
        defer { w.defaults.removePersistentDomain(forName: w.suite) }
        let now = Clock().now
        let ann = try #require(try w.context.fetch(FetchDescriptor<Client>()).first)
        let gone = Client(name: "Gone", phone: "", address: "", operatorID: "op")
        gone.isActive = false
        w.context.insert(gone)
        func contract(for client: Client) -> Contract {
            let contract = Contract(name: "Season", startDate: now.addingTimeInterval(-30 * 86_400),
                                    endDate: now.addingTimeInterval(60 * 86_400), operatorID: "op")
            contract.clientID = client.id.uuidString
            contract.clientName = client.name
            contract.placeIDs = [client.id.uuidString]
            contract.triggerInches = 2
            contract.signedAt = contract.startDate
            w.context.insert(contract)
            return contract
        }
        let contracts = [contract(for: ann), contract(for: gone)]
        let clients = try w.context.fetch(FetchDescriptor<Client>())
        let services = try w.context.fetch(FetchDescriptor<ServiceItem>())
        let days = stormReport(now: now).days
        let storm = try #require(StormWatch.storm(in: days, owner: "op", clients: clients, contracts: contracts,
                                                  services: services, checks: [], now: now))
        #expect(storm.inches == 3)
        #expect(storm.met.map(\.clientName) == ["Ann"])
        #expect(storm.notMet.isEmpty)
        // Another business: none of these records are its own.
        #expect(StormWatch.storm(in: days, owner: "other", clients: clients, contracts: contracts,
                                 services: services, checks: [], now: now) == nil)
    }

    @Test func theNextBackgroundRefreshIsFourHoursOut() {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let request = WeatherRefresh.request(now: now)
        #expect(request.identifier == WeatherRefresh.taskIdentifier)
        #expect(request.earliestBeginDate == now.addingTimeInterval(4 * 3_600))
    }

    // MARK: - The built Info.plist (the test host is the app)

    @Test func theBuiltInfoPlistAllowsTheRefreshAndTheWeatherApp() {
        let info = Bundle.main.infoDictionary ?? [:]
        let modes = info["UIBackgroundModes"] as? [String] ?? []
        let ids = info["BGTaskSchedulerPermittedIdentifiers"] as? [String] ?? []
        let schemes = info["LSApplicationQueriesSchemes"] as? [String] ?? []
        #expect(modes.contains("fetch"))
        #expect(!modes.contains("location"))
        #expect(ids.contains(WeatherRefresh.taskIdentifier))
        #expect(schemes.contains("weather"))
    }

    @Test func theWeatherLinkFallsBackToTheWeb() {
        #expect(WeatherLink.destination(canOpenWeatherApp: true)?.scheme == "weather")
        #expect(WeatherLink.destination(canOpenWeatherApp: false)?.scheme == "https")
    }
}
