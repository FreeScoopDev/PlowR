import CoreLocation
import Foundation
import Observation

/// A place weather is kept for: coordinates rounded to about 1 km
/// (`RoundedCoordinates`) when it's made, so nothing finer is ever sent.
nonisolated struct WeatherPlace: Hashable, Codable, Sendable {
    let latitude: Double
    let longitude: Double

    init(latitude: Double, longitude: Double) {
        self.latitude = RoundedCoordinates.round(latitude)
        self.longitude = RoundedCoordinates.round(longitude)
    }

    init(_ coordinate: CLLocationCoordinate2D) {
        self.init(latitude: coordinate.latitude, longitude: coordinate.longitude)
    }
}

/// Current conditions and the coming days, from one WeatherKit request.
nonisolated struct WeatherReport: Codable, Equatable, Sendable {
    var current: WeatherCondition
    var days: [DayForecast]
}

/// What the store knows about one place: the last result, when it was
/// fetched, and whether the latest attempt failed.
nonisolated struct WeatherEntry: Codable, Equatable, Sendable {
    var report: WeatherReport?
    var fetchedAt: Date?
    var failed = false
}

/// What a screen shows for a place's weather.
nonisolated enum WeatherStatus: Equatable {
    /// Nothing yet, and a request is out.
    case loading
    /// The newest result under a day old, its fetch time, and whether the
    /// latest refresh failed ("Couldn't update").
    case shown(WeatherReport, asOf: Date, failed: Bool)
    /// No result to show, and the latest attempt failed.
    case unavailable
}

/// The weather rules, pure so tests can hold the clock.
nonisolated enum WeatherRules {
    /// A result this young is used without asking WeatherKit again.
    static let freshFor: TimeInterval = 20 * 60
    /// A result this old isn't shown at all.
    static let shownFor: TimeInterval = 24 * 3_600

    /// Whether `entry` should be fetched again: none yet, or 20 minutes old.
    static func needsRefresh(_ entry: WeatherEntry?, now: Date) -> Bool {
        guard let fetchedAt = entry?.fetchedAt else { return true }
        return now.timeIntervalSince(fetchedAt) >= freshFor
    }

    /// The result to show, if it's under a day old.
    static func shownReport(_ entry: WeatherEntry?, now: Date) -> WeatherReport? {
        guard let entry, let report = entry.report, let fetchedAt = entry.fetchedAt,
              now.timeIntervalSince(fetchedAt) < shownFor else { return nil }
        return report
    }

    static func status(_ entry: WeatherEntry?, loading: Bool, now: Date) -> WeatherStatus? {
        if let report = shownReport(entry, now: now), let fetchedAt = entry?.fetchedAt {
            return .shown(report, asOf: fetchedAt, failed: entry?.failed ?? false)
        }
        if loading { return .loading }
        return entry?.failed == true ? .unavailable : nil
    }

    /// The line under the weather: "as of 6:40 PM", "Couldn't update · as of
    /// 6:40 PM", "Weather unavailable". Nil while loading.
    static func freshnessText(_ status: WeatherStatus?, now: Date, calendar: Calendar = .current,
                              locale: Locale = .current) -> String? {
        switch status {
        case let .shown(_, asOf, failed):
            var style = Date.FormatStyle(date: .omitted, time: .shortened)
            style.calendar = calendar
            style.timeZone = calendar.timeZone
            style.locale = locale
            let time = asOf.formatted(style)
            let day = calendar.isDate(asOf, inSameDayAs: now) ? "" : "yesterday "
            return (failed ? "Couldn't update · " : "") + "as of \(day)\(time)"
        case .unavailable:
            return "Weather unavailable"
        case .loading, nil:
            return nil
        }
    }
}

/// The app's one keeper of weather (Home, the Schedule, the route screen,
/// the storm card and the evening alert all read it): per rounded place, the
/// last result, its fetch time and whether the last attempt failed. A result
/// under 20 minutes old is used as it is; an older one is shown while a
/// refresh runs; asks for the same place at once share one request. The
/// last results are kept in one small file in Caches, read at launch, so
/// Home shows the last weather offline; anything over a day old is dropped.
@MainActor
@Observable
final class WeatherStore {
    typealias Fetcher = @Sendable (WeatherPlace) async throws -> WeatherReport

    static let shared = WeatherStore(fileURL: PlowRApp.isRunningUnderTests ? nil : WeatherStore.defaultFileURL)

    nonisolated static var defaultFileURL: URL { URL.cachesDirectory.appending(path: "Weather.json") }

    private(set) var entries: [WeatherPlace: WeatherEntry] = [:]
    private(set) var loading: Set<WeatherPlace> = []
    /// The business's service area (ServiceArea): the place Home, the
    /// Schedule, the storm card and the alert use. Kept in the file, so Home
    /// has it before the area is worked out again.
    var serviceArea: WeatherPlace? {
        didSet { if oldValue != serviceArea { save() } }
    }

    @ObservationIgnored private var requests: [WeatherPlace: Task<Void, Never>] = [:]
    @ObservationIgnored private let fetcher: Fetcher
    @ObservationIgnored private let now: () -> Date
    @ObservationIgnored let fileURL: URL?

    init(fetcher: @escaping Fetcher = { try await WeatherService.shared.fetchReport(for: $0) },
         now: @escaping () -> Date = { Date() }, fileURL: URL?) {
        self.fetcher = fetcher
        self.now = now
        self.fileURL = fileURL
        load()
    }

    // MARK: - Reading

    func status(for place: WeatherPlace?) -> WeatherStatus? {
        guard let place else { return nil }
        return WeatherRules.status(entries[place], loading: loading.contains(place), now: now())
    }

    /// The result to show for `place`, if under a day old.
    func report(for place: WeatherPlace?) -> WeatherReport? {
        guard let place else { return nil }
        return WeatherRules.shownReport(entries[place], now: now())
    }

    func freshnessText(for place: WeatherPlace?) -> String? {
        WeatherRules.freshnessText(status(for: place), now: now())
    }

    // MARK: - Refreshing

    /// Fetches `place` again if its result is 20 minutes old or there is
    /// none (always, with `force`), sharing a request already out for it.
    /// Returns when that request is done. A failure keeps the old result
    /// and marks it.
    func refresh(_ place: WeatherPlace, force: Bool = false) async {
        if let running = requests[place] {
            await running.value
            return
        }
        guard force || WeatherRules.needsRefresh(entries[place], now: now()) else { return }
        loading.insert(place)
        let fetcher = fetcher, generation = generation
        let task = Task { [weak self] in
            let result: Result<WeatherReport, Error>
            do { result = .success(try await fetcher(place)) } catch { result = .failure(error) }
            self?.finish(place, with: result, generation: generation)
        }
        requests[place] = task
        await task.value
    }

    /// `refresh`, then the result to show.
    func weather(for place: WeatherPlace, force: Bool = false) async -> WeatherReport? {
        await refresh(place, force: force)
        return report(for: place)
    }

    private func finish(_ place: WeatherPlace, with result: Result<WeatherReport, Error>, generation: Int) {
        // Erased meanwhile: an answer for the old data is dropped.
        guard generation == self.generation else { return }
        switch result {
        case .success(let report):
            entries[place] = WeatherEntry(report: report, fetchedAt: now(), failed: false)
        case .failure:
            entries[place, default: WeatherEntry()].failed = true
        }
        loading.remove(place)
        requests[place] = nil
        save()
    }

    // MARK: - The file

    private nonisolated struct Saved: Codable {
        var serviceArea: WeatherPlace?
        var places: [SavedPlace]
    }

    private nonisolated struct SavedPlace: Codable {
        var place: WeatherPlace
        var entry: WeatherEntry
    }

    private func load() {
        guard let fileURL, let data = try? Data(contentsOf: fileURL),
              let saved = try? JSONDecoder().decode(Saved.self, from: data) else { return }
        let time = now()
        for item in saved.places where WeatherRules.shownReport(item.entry, now: time) != nil {
            entries[item.place] = item.entry
        }
        withoutSaving { serviceArea = saved.serviceArea }
    }

    /// Only results still shown are written: the file stays small.
    private func save() {
        guard let fileURL, !savingPaused else { return }
        let time = now()
        let places = entries.filter { WeatherRules.shownReport($0.value, now: time) != nil }
            .map { SavedPlace(place: $0.key, entry: $0.value) }
        guard let data = try? JSONEncoder().encode(Saved(serviceArea: serviceArea, places: places)) else { return }
        try? FileManager.default.createDirectory(at: fileURL.deletingLastPathComponent(),
                                                 withIntermediateDirectories: true)
        try? data.write(to: fileURL, options: .atomic)
    }

    // MARK: - Delete Account & Data

    /// Forgets everything and removes the file (AccountEraser, both paths).
    func eraseAll() throws {
        generation += 1
        for request in requests.values { request.cancel() }
        requests = [:]
        loading = []
        entries = [:]
        let file = fileURL
        // Not through `serviceArea`'s didSet: that would write the file again.
        withoutSaving { serviceArea = nil }
        guard let file, FileManager.default.fileExists(atPath: file.path) else { return }
        try FileManager.default.removeItem(at: file)
    }

    @ObservationIgnored private var savingPaused = false
    /// Bumped by an erase, so a request already out can't bring data back.
    @ObservationIgnored private var generation = 0

    private func withoutSaving(_ body: () -> Void) {
        savingPaused = true
        body()
        savingPaused = false
    }
}
