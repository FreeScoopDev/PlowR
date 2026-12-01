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
        store.serviceArea = place
        await store.refresh(place)
        #expect(FileManager.default.fileExists(atPath: file.path))

        let relaunched = makeStore(FakeFetcher(), clock: clock, file: file)
        #expect(relaunched.serviceArea == place)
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
        store.serviceArea = place
        await store.refresh(place)
        #expect(FileManager.default.fileExists(atPath: file.path))
        try store.eraseAll()
        #expect(!FileManager.default.fileExists(atPath: file.path))
        #expect(store.report(for: place) == nil)
        #expect(store.serviceArea == nil)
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
        #expect(store.serviceArea == WeatherPlace(latitude: 43.1, longitude: -72.4))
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
