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
/// any thread: one lock, shared by every instance (CalendarSync and
/// SyncHealth keep their own on the same key), around the read and write.
/// A problem already listed is moved up and counted rather than added
/// again, so two failures taking turns can't push every other problem out.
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
    static let shared = RecentProblems(defaults: defaults(underTests: PlowRApp.isRunningUnderTests))

    /// Standard preferences for the app; a suite of its own under tests.
    static func defaults(underTests: Bool) -> UserDefaults {
        underTests ? UserDefaults(suiteName: "PlowRTests.RecentProblems") ?? .standard : .standard
    }

    let defaults: UserDefaults
    /// One for every instance: they may share a defaults key.
    private static let lock = NSLock()

    init(defaults: UserDefaults) {
        self.defaults = defaults
    }

    /// Newest first.
    var entries: [Entry] {
        Self.lock.withLock { read() }.reversed()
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
        Self.lock.withLock {
            var list = read()
            var entry = Entry(date: now, area: area, message: message)
            if let index = list.firstIndex(where: { $0.area == area && $0.message == message }) {
                entry.count = list[index].count + 1
                list.remove(at: index)
            }
            list.append(entry)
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
