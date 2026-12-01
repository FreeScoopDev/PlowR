import Foundation
import CoreLocation

/// Terrain grade for property zones, from Open Topo Data's free, keyless public
/// API (SRTM 30 m data). Only coordinates are sent: no identity.
///
/// The host was `api.open-topo-data.com`, which does not exist, so every lookup
/// failed silently and every zone read as flat.
///
/// The public API allows 100 locations per request and one request per second,
/// so all of a property's zones go in one request (three sample points each),
/// and every request waits its turn, across calls as well as within one.
actor ElevationService {
    static let shared = ElevationService()

    nonisolated static let host = "api.opentopodata.org"
    nonisolated static let maxLocationsPerRequest = 100
    nonisolated static let samplesPerZone = 3
    /// A little over the API's one request per second.
    nonisolated static let defaultPause: Duration = .seconds(1.1)
    /// How long one request may take before it counts as failed: a slow or
    /// stuck lookup used to hold the property scanner's Save.
    nonisolated static let requestTimeout: Duration = .seconds(10)

    typealias Fetch = @Sendable (URL) async throws -> (Data, URLResponse)
    typealias Sleep = @Sendable (ContinuousClock.Instant) async throws -> Void
    private let fetch: Fetch
    private let sleep: Sleep
    /// The gap between requests. Readable so a test can check the app's own instance.
    nonisolated let pause: Duration
    /// How long a request may take (`requestTimeout`; shorter in tests).
    nonisolated let timeout: Duration
    /// When the latest request actually went.
    private var lastRequest: ContinuousClock.Instant?

    /// `fetch`, `pause` and `sleep` exist for tests; the app uses the defaults.
    init(fetch: @escaping Fetch = {
             try await URLSession.shared.data(for: URLRequest(
                url: $0, timeoutInterval: ElevationService.requestTimeout.timeInterval))
         },
         pause: Duration = ElevationService.defaultPause,
         timeout: Duration = ElevationService.requestTimeout,
         sleep: @escaping Sleep = { try await ContinuousClock().sleep(until: $0) }) {
        self.fetch = fetch
        self.pause = pause
        self.timeout = timeout
        self.sleep = sleep
    }

    private nonisolated struct TimedOut: Error {}

    /// `fetch`, given up after `timeout` even if the fetch itself never
    /// returns (a task group would wait for it).
    private func fetchWithTimeout(_ url: URL) async throws -> (Data, URLResponse) {
        let fetch = fetch, timeout = timeout
        let answer = FirstAnswer<(Data, URLResponse)>()
        return try await withCheckedThrowingContinuation { continuation in
            answer.continuation = continuation
            let work = Task {
                do { answer.resume(with: .success(try await fetch(url))) } catch { answer.resume(with: .failure(error)) }
            }
            Task {
                try? await Task.sleep(for: timeout)
                work.cancel()
                answer.resume(with: .failure(TimedOut()))
            }
        }
    }

    private nonisolated struct Response: Decodable {
        let results: [Result]
        struct Result: Decodable {
            // null where the dataset has no data (e.g. open water).
            let elevation: Double?
        }
    }

    /// Percent grade for each zone, in order (0 = flat). nil where the grade
    /// couldn't be looked up (offline, rate-limited, no data), so a caller can
    /// keep a value it already has rather than resetting it to flat.
    func fetchGrades(for zones: [[CLLocationCoordinate2D]]) async -> [Double?] {
        let samples = zones.map(Self.samplePoints)
        let zonesPerRequest = Self.maxLocationsPerRequest / Self.samplesPerZone
        var grades: [Double?] = Array(repeating: nil, count: zones.count)
        var start = 0
        while start < zones.count {
            let end = min(start + zonesPerRequest, zones.count)
            let batch = Array(samples[start..<end])
            if let elevations = await elevations(for: batch.flatMap { $0 }) {
                var offset = 0
                for (i, points) in batch.enumerated() {
                    let slice = Array(elevations[offset..<(offset + points.count)])
                    grades[start + i] = points.isEmpty ? 0 : Self.grade(samples: points, elevations: slice)
                    offset += points.count
                }
            }
            start = end
        }
        return grades
    }

    /// One zone's grade, or nil if it couldn't be looked up.
    func fetchGrade(for coordinates: [CLLocationCoordinate2D]) async -> Double? {
        await fetchGrades(for: [coordinates]).first ?? nil
    }

    private func elevations(for points: [CLLocationCoordinate2D]) async -> [Double?]? {
        guard !points.isEmpty else { return [] }
        guard let url = Self.requestURL(for: points) else { return nil }
        guard await waitForTurn() else { return nil }
        guard let (data, response) = try? await fetchWithTimeout(url),
              (response as? HTTPURLResponse)?.statusCode == 200,
              let decoded = try? JSONDecoder().decode(Response.self, from: data),
              decoded.results.count == points.count else { return nil }
        return decoded.results.map(\.elevation)
    }

    /// Waits until `pause` has passed since the previous request actually
    /// went, then records this one as going now. It used to book a slot and
    /// measure from that, so a wait that ended late (a busy phone) let the
    /// next request follow at once. It checks again after every wait, so
    /// callers that wake together still go one at a time. False if cancelled.
    private func waitForTurn() async -> Bool {
        let clock = ContinuousClock()
        while let last = lastRequest, clock.now < last.advanced(by: pause) {
            do { try await sleep(last.advanced(by: pause)) } catch { return false }
        }
        lastRequest = clock.now
        return true
    }

    // MARK: - Pure parts, tested

    /// A zone's start, middle and end corners, used as a proxy for its slope.
    nonisolated static func samplePoints(_ coordinates: [CLLocationCoordinate2D]) -> [CLLocationCoordinate2D] {
        guard coordinates.count >= 2 else { return [] }
        return [0, coordinates.count / 2, coordinates.count - 1].map { coordinates[$0] }
    }

    /// Coordinates go out rounded to five decimals, about a metre: the 30 m
    /// dataset gains nothing from more.
    nonisolated static func requestURL(for points: [CLLocationCoordinate2D]) -> URL? {
        var components = URLComponents()
        components.scheme = "https"
        components.host = host
        components.path = "/v1/srtm30m"
        components.queryItems = [URLQueryItem(
            name: "locations",
            value: points.map { String(format: "%.5f,%.5f", $0.latitude, $0.longitude) }.joined(separator: "|")
        )]
        return components.url
    }

    /// Rise over run, as a percentage: the spread between the highest and lowest
    /// known sample, over the distance from the first sample to the last.
    nonisolated static func grade(samples: [CLLocationCoordinate2D], elevations: [Double?]) -> Double? {
        let known = elevations.compactMap { $0 }
        guard known.count >= 2 else { return nil }
        guard let minE = known.min(), let maxE = known.max(), maxE > minE,
              let first = samples.first, let last = samples.last else { return 0 }
        let distance = CLLocation(latitude: first.latitude, longitude: first.longitude)
            .distance(from: CLLocation(latitude: last.latitude, longitude: last.longitude))
        guard distance > 0 else { return 0 }
        return (maxE - minE) / distance * 100
    }
}

private extension Duration {
    nonisolated var timeInterval: TimeInterval {
        let parts = components
        return TimeInterval(parts.seconds) + TimeInterval(parts.attoseconds) / 1e18
    }
}

/// Resumes a continuation with whichever answer comes first.
private nonisolated final class FirstAnswer<T: Sendable>: @unchecked Sendable {
    private let lock = NSLock()
    var continuation: CheckedContinuation<T, Error>?

    func resume(with result: Result<T, Error>) {
        lock.lock()
        let waiting = continuation
        continuation = nil
        lock.unlock()
        waiting?.resume(with: result)
    }
}
