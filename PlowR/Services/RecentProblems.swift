import Foundation

/// PlowR's last 20 problems, for Check PlowR and Send Diagnostics: when,
/// where ("Save", "Share", "iCloud", "Calendar", "Pins") and what, in
/// PlowR's own fixed words plus an error's domain and code. Never an
/// error's own description, which can hold a file name or a client's text,
/// and never anything from a record.
///
/// Kept in standard preferences (one small JSON value), so it survives a
/// relaunch and Delete Account & Data's removal of the preferences domain
/// takes it. Nothing is held in memory: every read goes to the preferences,
/// so a wiped domain reads empty at once. Recording is cheap and safe from
/// any thread (a lock around the read and write). The same problem again
/// straight after itself is counted on the newest entry rather than added,
/// so one failing sync can't push every other problem out.
nonisolated final class RecentProblems: @unchecked Sendable {
    nonisolated enum Area: String, Codable, Sendable, CaseIterable {
        case save = "Save"
        case share = "Share"
        case iCloud = "iCloud"
        case calendar = "Calendar"
        case pins = "Pins"
    }

    nonisolated struct Entry: Codable, Equatable, Sendable {
        var date: Date
        var area: Area
        var message: String
        /// How many times in a row it happened; `date` is the latest.
        var count: Int = 1
    }

    static let key = "recentProblems"
    static let limit = 20

    /// The app's, in standard preferences. Under tests, a suite of its own,
    /// so a test of a failure path doesn't write into the test host's
    /// preferences (tests that check recording pass their own).
    static let shared = RecentProblems(defaults: PlowRApp.isRunningUnderTests
                                       ? UserDefaults(suiteName: "PlowRTests.RecentProblems") ?? .standard
                                       : .standard)

    private let defaults: UserDefaults
    private let lock = NSLock()

    init(defaults: UserDefaults) {
        self.defaults = defaults
    }

    /// Newest first.
    var entries: [Entry] {
        lock.withLock { read() }.reversed()
    }

    /// Records `words` (PlowR's own, never interpolated record text), with
    /// `error`'s domain and code when there is one.
    func record(_ area: Area, _ words: String, error: Error? = nil, now: Date = .now) {
        let ns = error.map { $0 as NSError }
        add(area, Self.message(words, domain: ns?.domain, code: ns?.code), now: now)
    }

    /// Records `words` with a domain and code already taken from an error
    /// (iCloud sync keeps only those, SyncError).
    func record(_ area: Area, _ words: String, domain: String, code: Int, now: Date = .now) {
        add(area, Self.message(words, domain: domain, code: code), now: now)
    }

    private func add(_ area: Area, _ message: String, now: Date) {
        lock.withLock {
            var list = read()
            if var last = list.last, last.area == area, last.message == message {
                last.count += 1
                last.date = now
                list[list.count - 1] = last
            } else {
                list.append(Entry(date: now, area: area, message: message))
            }
            if list.count > Self.limit { list.removeFirst(list.count - Self.limit) }
            if let data = try? JSONEncoder().encode(list) { defaults.set(data, forKey: Self.key) }
        }
    }

    /// "A save failed (NSCocoaErrorDomain 134030)": the words, and the
    /// error's domain and code only.
    static func message(_ words: String, domain: String?, code: Int?) -> String {
        guard let domain, let code else { return words }
        return "\(words) (\(domain) \(code))"
    }

    /// Oldest first, as kept.
    private func read() -> [Entry] {
        guard let data = defaults.data(forKey: Self.key) else { return [] }
        return (try? JSONDecoder().decode([Entry].self, from: data)) ?? []
    }
}
