import CloudKit
import CoreData
import Foundation

/// One finished import or export, as iCloud sync (NSPersistentCloudKitContainer)
/// reported it. Never a record's contents: only when, which way, whether it
/// worked, and the error's domain and code.
nonisolated struct SyncEvent: Equatable, Sendable {
    enum Kind: String, Codable, Sendable {
        /// Changes brought from iCloud.
        case importing = "import"
        /// Changes sent to iCloud.
        case exporting = "export"
    }

    var kind: Kind
    var started: Date
    var ended: Date
    var succeeded: Bool
    var error: SyncError?
    /// The event's identifier: the same in the notice that it started and
    /// the one that it ended, so the two can be paired.
    var id: UUID?

    /// The finished import or export a CoreData event says, read on
    /// CoreData's thread. Nil for setup, and for one that hasn't ended.
    static func from(_ event: NSPersistentCloudKitContainer.Event) -> SyncEvent? {
        let kind: Kind
        switch event.type {
        case .import: kind = .importing
        case .export: kind = .exporting
        default: return nil
        }
        guard let ended = event.endDate else { return nil }
        return SyncEvent(kind: kind, started: event.startDate, ended: ended, succeeded: event.succeeded,
                         error: event.error.map { SyncError($0) }, id: event.identifier)
    }

    /// An upload that has started and not ended yet: CoreData posts the
    /// event once with no end date when it starts, and again, same
    /// identifier, with one when it ends.
    static func exportStart(_ event: NSPersistentCloudKitContainer.Event) -> (id: UUID, at: Date)? {
        guard event.type == .export, event.endDate == nil else { return nil }
        return (event.identifier, event.startDate)
    }
}

/// What went wrong with a sync, kept without anything the error may say
/// about a record: its domain and code, the CloudKit codes of the items in
/// a partial failure, and a plain line PlowR writes itself (never the
/// error's own description, which can name records).
nonisolated struct SyncError: Codable, Equatable, Sendable {
    var domain: String
    var code: Int
    /// The per-item CloudKit codes of a `partialFailure`.
    var itemCodes: [Int] = []

    init(domain: String, code: Int, itemCodes: [Int] = []) {
        self.domain = domain
        self.code = code
        self.itemCodes = itemCodes
    }

    /// The CloudKit error in `error` (CoreData may wrap it once), or the
    /// error itself when there is none.
    init(_ error: Error) {
        let top = error as NSError
        let cloud = top.domain == CKError.errorDomain ? top
            : (top.userInfo[NSUnderlyingErrorKey] as? NSError).flatMap { $0.domain == CKError.errorDomain ? $0 : nil }
        let found = cloud ?? top
        domain = found.domain
        code = found.code
        if let items = found.userInfo[CKPartialErrorsByItemIDKey] as? [AnyHashable: Error] {
            itemCodes = items.values.map { ($0 as NSError).code }.sorted()
        }
    }

    var isCloudKit: Bool { domain == CKError.errorDomain }

    /// The CloudKit codes that say what happened: a partial failure's
    /// items, or the error's own code. None for an error from elsewhere.
    var cloudCodes: [CKError.Code] {
        guard isCloudKit else { return [] }
        let codes = code == CKError.Code.partialFailure.rawValue && !itemCodes.isEmpty ? itemCodes : [code]
        return codes.compactMap { CKError.Code(rawValue: $0) }
    }

    /// One plain line for Settings.
    var line: String {
        let codes = cloudCodes
        if codes.contains(.quotaExceeded) { return "iCloud is full" }
        if codes.contains(where: { [.networkUnavailable, .networkFailure].contains($0) }) { return "No connection to iCloud" }
        if codes.contains(.notAuthenticated) { return "Not signed in to iCloud" }
        if codes.contains(where: { [.serviceUnavailable, .zoneBusy, .requestRateLimited].contains($0) }) {
            return "iCloud was busy"
        }
        return isCloudKit ? "iCloud error \(code)" : "Sync error (\(domain) \(code))"
    }
}

/// Why uploads to iCloud are blocked (SyncHealth.blockage).
nonisolated enum SyncBlockage: Equatable, Sendable {
    /// iCloud is full: nothing uploads until there's space.
    case full
    /// Uploads fail and won't fix themselves soon.
    case notReaching
}

/// Whether PlowR's changes are reaching iCloud. Settings said "Backed Up"
/// whenever the iCloud account was available, even with iCloud full and
/// nothing uploaded for weeks. This keeps what iCloud sync reports
/// (CloudImportWatch passes every finished import and export here): the
/// last upload and download that worked, the last error, and since when
/// uploads have been failing. Kept in standard preferences, so it survives
/// a relaunch and Delete Account & Data removes it with the rest. Fed only
/// by the app's own observer, never under tests: tests feed events in.
@MainActor @Observable
final class SyncHealth {
    static let shared = SyncHealth()

    static let lastExportKey = "syncLastExportAt"
    static let lastExportStartKey = "syncLastExportStartedAt"
    static let lastImportKey = "syncLastImportAt"
    static let failingSinceKey = "syncFailingSince"
    static let exportFailureKey = "syncExportFailure"
    static let lastErrorKey = "syncLastError"
    /// Every key kept, for Delete Account & Data's tests.
    static let keys = [lastExportKey, lastExportStartKey, lastImportKey, failingSinceKey, exportFailureKey, lastErrorKey]

    /// Errors iCloud has a passing reason for (no connection, busy, asked
    /// to wait): alone they block nothing until uploads have failed for
    /// this long.
    nonisolated static let transientLimit: TimeInterval = 24 * 60 * 60
    nonisolated static let transientCodes: Set<CKError.Code> = [
        .networkUnavailable, .networkFailure, .serviceUnavailable, .requestRateLimited, .zoneBusy
    ]
    /// Not blocking alone either, but not transient: account problems,
    /// which ICloudStatus already warns about, and what iCloud sync retries
    /// by itself (a record changed on another device first, the rest of a
    /// batch an item failed in, a cancelled request, a partial failure that
    /// named no items).
    nonisolated static let handledElsewhereCodes: Set<CKError.Code> = [
        .notAuthenticated, .accountTemporarilyUnavailable,
        .serverRecordChanged, .batchRequestFailed, .operationCancelled, .partialFailure
    ]

    /// The last error kept, with when and which way.
    struct RecordedError: Codable, Equatable {
        var at: Date
        var kind: SyncEvent.Kind
        var error: SyncError
    }

    /// The last upload to iCloud that worked.
    private(set) var lastExport: Date?
    /// When that upload started. It can't have missed anything saved before
    /// then; what was saved while it ran, it may have (`CrewCleanup`).
    private(set) var lastExportStart: Date?
    /// The last download from iCloud that worked.
    private(set) var lastImport: Date?
    /// The end of the first failed upload after the last one that worked;
    /// nil once one works again.
    private(set) var failingSince: Date?
    /// The latest failed upload's error, while uploads are failing.
    private(set) var exportFailure: SyncError?
    private(set) var lastError: RecordedError?
    /// The latest upload that ended this launch, worked or not (not kept):
    /// what Delete Everything waits for (ICloudDeleteWait).
    private(set) var latestExport: SyncEvent?

    /// This launch's uploads, for Delete Everything's wait (not kept): the
    /// latest that ended, and those started and not ended yet.
    nonisolated struct Uploads: Equatable, Sendable {
        /// The latest uploads that ended (at most `recentLimit`), oldest first.
        var ended: [SyncEvent] = []
        /// When each upload still running started.
        var inProgress: [Date] = []
    }

    static let recentLimit = 50

    @ObservationIgnored private var recentExports: [SyncEvent] = []
    @ObservationIgnored private var exportsInProgress: [UUID: Date] = [:]
    /// Uploads that have ended before their start notice was seen, so a
    /// start that arrives after its end (the two reach the main actor
    /// separately) doesn't count as running. Only what pairing needs: an ID
    /// goes once its start arrives, and the oldest go past `endedLimit`.
    @ObservationIgnored private var endedExportIDs: [UUID] = []
    static let endedLimit = 20

    var uploads: Uploads {
        Uploads(ended: recentExports, inProgress: exportsInProgress.values.sorted())
    }

    /// When the latest upload began, of the last that worked and those still
    /// running.
    var latestExportStart: Date? {
        (exportsInProgress.values + [lastExportStart].compactMap { $0 }).max()
    }

    /// An upload has started (SyncEvent.exportStart).
    func exportStarted(id: UUID, at: Date) {
        if let index = endedExportIDs.firstIndex(of: id) {
            endedExportIDs.remove(at: index)   // both seen: nothing left to pair
            return
        }
        exportsInProgress[id] = at
    }

    @ObservationIgnored private let defaults: UserDefaults
    /// Where a failed sync is listed for Check PlowR: the same preferences.
    @ObservationIgnored private let problems: RecentProblems

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        problems = RecentProblems(defaults: defaults)
        load()
    }

    private func load() {
        lastExport = defaults.object(forKey: Self.lastExportKey) as? Date
        lastExportStart = defaults.object(forKey: Self.lastExportStartKey) as? Date
        lastImport = defaults.object(forKey: Self.lastImportKey) as? Date
        failingSince = defaults.object(forKey: Self.failingSinceKey) as? Date
        exportFailure = defaults.data(forKey: Self.exportFailureKey)
            .flatMap { try? JSONDecoder().decode(SyncError.self, from: $0) }
        lastError = defaults.data(forKey: Self.lastErrorKey)
            .flatMap { try? JSONDecoder().decode(RecordedError.self, from: $0) }
    }

    func record(_ event: SyncEvent) {
        if event.kind == .exporting {
            latestExport = event
            recentExports.append(event)
            if recentExports.count > Self.recentLimit { recentExports.removeFirst(recentExports.count - Self.recentLimit) }
            if let id = event.id, exportsInProgress.removeValue(forKey: id) == nil {
                // Ended before its start was seen: keep it for the start.
                endedExportIDs.append(id)
                if endedExportIDs.count > Self.endedLimit {
                    endedExportIDs.removeFirst(endedExportIDs.count - Self.endedLimit)
                }
            }
        }
        if event.succeeded {
            switch event.kind {
            case .exporting:
                lastExport = event.ended
                lastExportStart = event.started
                failingSince = nil
                exportFailure = nil
            case .importing:
                lastImport = event.ended
            }
        } else {
            let error = event.error ?? SyncError(domain: "PlowR", code: 0)
            lastError = RecordedError(at: event.ended, kind: event.kind, error: error)
            // Check PlowR's list: which way, and the error's domain and code.
            problems.record(.iCloud, event.kind == .exporting ? "An upload to iCloud failed" : "A download from iCloud failed",
                            domain: error.domain, code: error.code, now: event.ended)
            if event.kind == .exporting {
                if failingSince == nil { failingSince = event.ended }
                exportFailure = error
            }
        }
        save()
    }

    private func save() {
        func put(_ value: Any?, _ key: String) {
            if let value { defaults.set(value, forKey: key) } else { defaults.removeObject(forKey: key) }
        }
        put(lastExport, Self.lastExportKey)
        put(lastExportStart, Self.lastExportStartKey)
        put(lastImport, Self.lastImportKey)
        put(failingSince, Self.failingSinceKey)
        put(exportFailure.flatMap { try? JSONEncoder().encode($0) }, Self.exportFailureKey)
        put(lastError.flatMap { try? JSONEncoder().encode($0) }, Self.lastErrorKey)
    }

    /// Delete Account & Data removed the preferences: what's held here goes too.
    func forget() {
        lastExport = nil
        lastExportStart = nil
        lastImport = nil
        failingSince = nil
        exportFailure = nil
        lastError = nil
        latestExport = nil
        recentExports = []
        exportsInProgress = [:]
        endedExportIDs = []
        for key in Self.keys { defaults.removeObject(forKey: key) }
    }

    /// Whether uploads are blocked now, and why.
    func blockage(now: Date = .now) -> SyncBlockage? {
        Self.blockage(of: exportFailure, failingSince: failingSince, now: now)
    }

    /// The one rule for which failures matter. A failed upload blocks when
    /// its error (inside a partial failure, its items' errors) is iCloud
    /// being full, or any CloudKit error that isn't transient or handled
    /// elsewhere (`transientCodes`, `handledElsewhereCodes`). Anything
    /// else blocks only once uploads have been failing for more than
    /// `transientLimit`.
    nonisolated static func blockage(of error: SyncError?, failingSince: Date?, now: Date) -> SyncBlockage? {
        guard let error, let failingSince else { return nil }
        let codes = error.cloudCodes
        if codes.contains(.quotaExceeded) { return .full }
        let passing = transientCodes.union(handledElsewhereCodes)
        if codes.contains(where: { !passing.contains($0) }) { return .notReaching }
        return now.timeIntervalSince(failingSince) > transientLimit ? .notReaching : nil
    }

    /// The Home card and Settings' wording for a blockage.
    nonisolated static func message(for blockage: SyncBlockage, since: Date, now: Date = .now,
                                    calendar: Calendar = .current) -> ICloudStatus.Warning {
        let when = sinceText(since, now: now, calendar: calendar)
        switch blockage {
        case .full:
            return ICloudStatus.Warning(
                title: "iCloud is full",
                message: "Your changes haven't reached iCloud \(when) because your iCloud storage is full. They're safe on this device and upload once there's space. Free some up, or get more, in Settings › your name › iCloud.")
        case .notReaching:
            return ICloudStatus.Warning(
                title: "Changes aren't reaching iCloud",
                message: "iCloud hasn't taken PlowR's changes \(when). They're safe on this device and upload once it's fixed. Check that you're online, and that iCloud is on for PlowR in Settings › your name › iCloud.")
        }
    }

    /// "since Tue 6:40 PM" within the last week, "since Nov 12" before that.
    nonisolated static func sinceText(_ date: Date, now: Date, calendar: Calendar = .current) -> String {
        let week: TimeInterval = 6 * 24 * 60 * 60
        let style: Date.FormatStyle = now.timeIntervalSince(date) < week
            ? .dateTime.weekday(.abbreviated).hour().minute()
            : .dateTime.month(.abbreviated).day()
        var withCalendar = style
        withCalendar.calendar = calendar
        withCalendar.timeZone = calendar.timeZone
        return "since \(date.formatted(withCalendar))"
    }

    /// Settings' "Last uploaded" and "Last received": relative, or "never".
    nonisolated static func relative(_ date: Date?, now: Date = .now) -> String {
        guard let date else { return "never" }
        return date.formatted(.relative(presentation: .named, unitsStyle: .wide))
    }
}
