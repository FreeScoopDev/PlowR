import Foundation
import SwiftData

/// Settings → Help → Check PlowR: each thing PlowR needs, said in plain
/// words with a status colour and a fix, and the Send Diagnostics text.
///
/// Every line's wording and colour comes from one pure function,
/// `lines(from:)`, over `Facts`, a plain value the screen gathers
/// (`CheckPlowRGathering`). The diagnostics text is another,
/// `diagnostics(…)`. Neither ever sees a record: only states, dates, counts
/// and the recent problems' fixed words, so no client's name, phone, email,
/// address, amount, note, invoice number, route name, operator ID or
/// coordinates can reach them.
nonisolated enum CheckPlowR {

    // MARK: - Facts

    /// What the screen found. Nil where it couldn't look (under tests, in a
    /// preview): that line says "Not checked".
    struct Facts: Equatable, Sendable {
        var iCloud: ICloud
        var location: Location?
        var notifications: Notifications?
        var calendar: Calendars
        var plan: Plan
        var weather: Weather
        var pins: Pins
        /// Photos and receipts on disk, in bytes.
        var photoBytes: Int64?
        var now: Date
    }

    struct ICloud: Equatable, Sendable {
        var account: Account
        /// Off on this device by Remove from This Device (DeviceSync).
        var turnedOffHere: Bool
        /// SyncHealth's: the last upload and download that worked.
        var lastUpload: Date?
        var lastDownload: Date?
        /// Uploads failing since, and the latest failed upload's error.
        var failingSince: Date?
        var uploadFailure: SyncError?
        /// The last error, either way: when, and its plain line (SyncError.line).
        var lastError: LastError?
    }

    struct Location: Equatable, Sendable {
        var access: Access
        var precise: Bool
        /// A Mac follows no route: location isn't used there.
        var onMac: Bool
    }

    enum Notifications: Equatable, Sendable {
        case allowed, off, notAsked
    }

    struct Calendars: Equatable, Sendable {
        var enabled: Bool
        var access: Access?
        /// The last sync failed (CalendarSync.problem).
        var hasProblem: Bool
    }

    struct Plan: Equatable, Sendable {
        var state: State
        /// When StoreKit last gave a definite answer (Subscription.lastChecked).
        var lastChecked: Date?
        /// When StoreKit last said Pro (Subscription.proConfirmedAt).
        var proConfirmedAt: Date?
    }

    struct Weather: Equatable, Sendable {
        /// The business has a service area to get weather for.
        var hasPlace: Bool
        var fetchedAt: Date?
        /// The latest attempt failed.
        var failed: Bool
    }

    struct Pins: Equatable, Sendable {
        /// Clients and properties still waiting for a pin (ImportPins.waiting).
        var waiting: Int
        /// Addresses the map didn't know, marked to fix by hand.
        var notFound: Int
        /// Pins are being looked up now.
        var running: Bool
        /// The map kept refusing: it tries again when PlowR is back in front.
        var mapBusy: Bool
    }

    // MARK: - Lines

    struct Line: Identifiable, Equatable, Sendable {
        var area: Area
        var title: String
        var symbol: String
        /// One line, in plain words.
        var state: String
        /// A second line, when there's more to say.
        var detail: String?
        var health: Health
        var fix: Fix?

        var id: Area { area }
    }

    /// Weather older than this is worth refreshing (what screens stop showing).
    static let weatherStaleAfter = WeatherRules.shownFor
    /// Pro that StoreKit hasn't confirmed for this long is held offline.
    static let planUnconfirmedAfter: TimeInterval = 24 * 3_600

    static func lines(from facts: Facts) -> [Line] {
        [iCloudLine(facts.iCloud, now: facts.now),
         locationLine(facts.location),
         notificationsLine(facts.notifications),
         calendarLine(facts.calendar),
         planLine(facts.plan, now: facts.now),
         weatherLine(facts.weather, now: facts.now),
         pinsLine(facts.pins),
         photosLine(facts.photoBytes)]
    }

    static func iCloudLine(_ fact: ICloud, now: Date) -> Line {
        var line = Line(area: .iCloud, title: "iCloud", symbol: "icloud", state: "", health: .fine)
        let problem = fact.lastError.map { "Last problem: \($0.line), \(ago($0.at, now: now))" }
        if fact.turnedOffHere {
            line.state = "Off on this device: turn it back on in Data & Backup"
            line.health = .worthFixing
            return line
        }
        func broken(_ words: String) -> Line {
            var copy = line
            copy.state = words
            copy.health = .broken
            copy.fix = .openSettings
            copy.detail = problem
            return copy
        }
        switch fact.account {
        case .noAccount: return broken("Not signed in, or off for PlowR: only on this device")
        case .restricted: return broken("Restricted on this device: only on this device")
        case .needsAttention: return broken("Your Apple Account needs attention")
        case .notOpened: return broken("Couldn't open at launch: changes may not reach iCloud")
        case .checking, .couldNotCheck:
            line.state = fact.account == .checking ? "Checking…" : "Couldn't check just now"
            line.health = .info
            line.detail = problem
            return line
        case .available:
            break
        }
        switch SyncHealth.blockage(of: fact.uploadFailure, failingSince: fact.failingSince, now: now) {
        case .full: return broken("iCloud is full: changes aren't uploading")
        case .notReaching: return broken("Changes aren't reaching iCloud")
        case nil: break
        }
        let received = "received \(fact.lastDownload.map { ago($0, now: now) } ?? "never")"
        if fact.failingSince != nil {
            line.state = "Retrying the latest changes"
            line.health = .worthFixing
        } else if let upload = fact.lastUpload {
            line.state = "Uploaded \(ago(upload, now: now)), \(received)"
        } else {
            line.state = "No upload seen from this device yet"
            line.health = .info
        }
        line.detail = problem
        return line
    }

    static func locationLine(_ fact: Location?) -> Line {
        var line = Line(area: .location, title: "Location", symbol: "location", state: "", health: .fine)
        guard let fact else {
            line.state = "Not checked"
            line.health = .info
            return line
        }
        if fact.onMac {
            line.state = "Not used on a Mac"
            line.health = .info
            return line
        }
        let accuracy = fact.precise ? "Precise" : "Approximate"
        switch fact.access {
        case .notAsked:
            line.state = "Not asked yet: PlowR asks when you start a route"
            line.health = .info
        case .off:
            line.state = "Off: no arrival times or travel estimates"
            line.health = .broken
            line.fix = .openSettings
        case .whileUsing, .always:
            line.state = "\(fact.access == .always ? "Always" : "While Using"), \(accuracy)"
            // The route screen's own notes, in its order: Precise first.
            if !fact.precise {
                line.detail = RouteGPS.preciseNote
            } else if fact.access == .whileUsing {
                line.detail = RouteGPS.alwaysNote
            }
            if line.detail != nil {
                line.health = .worthFixing
                line.fix = .openSettings
            }
        }
        return line
    }

    static func notificationsLine(_ fact: Notifications?) -> Line {
        var line = Line(area: .notifications, title: "Notifications", symbol: "bell", state: "", health: .fine)
        switch fact {
        case nil:
            line.state = "Not checked"
            line.health = .info
        case .allowed:
            line.state = "Allowed"
        case .off:
            line.state = "Off: no weather alerts or reminders"
            line.health = .worthFixing
            line.fix = .openNotificationSettings
        case .notAsked:
            line.state = "Not turned on: no weather alerts or reminders"
            line.health = .worthFixing
            line.fix = .turnOnNotifications
        }
        return line
    }

    static func calendarLine(_ fact: Calendars) -> Line {
        var line = Line(area: .calendar, title: "Calendar", symbol: "calendar", state: "", health: .fine)
        guard fact.enabled else {
            line.state = "Off (optional)"
            return line
        }
        if let access = fact.access, access != .full {
            line.state = "On, but PlowR can't reach your calendars"
            line.health = .broken
            line.fix = .openSettings
        } else if fact.hasProblem {
            line.state = "On, but the last update failed"
            line.health = .broken
            line.fix = .openSettings
        } else {
            line.state = fact.access == nil ? "On" : "On, up to date"
        }
        return line
    }

    static func planLine(_ fact: Plan, now: Date) -> Line {
        var line = Line(area: .plan, title: "Plan", symbol: PlowRSymbol.pro.name, state: "", health: .fine,
                        fix: .restorePurchases)
        switch fact.state {
        case .pro:
            line.state = "Pro"
            if let confirmed = fact.proConfirmedAt, now.timeIntervalSince(confirmed) > planUnconfirmedAfter {
                line.state = "Pro for now: the App Store hasn't confirmed it \(SyncHealth.sinceText(confirmed, now: now))"
                line.health = .worthFixing
            }
        case .proPaymentProblem:
            line.state = "Pro, with a payment problem to fix in the App Store"
            line.health = .worthFixing
        case .free:
            line.state = "Free"
        case .freeAfterCancelling:
            line.state = "Free since your subscription ended"
        case .readOnly:
            line.state = "Read only since your subscription ended"
            line.health = .worthFixing
        }
        line.detail = fact.lastChecked.map { "App Store last answered \(ago($0, now: now))" }
            ?? "No answer from the App Store yet"
        return line
    }

    static func weatherLine(_ fact: Weather, now: Date) -> Line {
        var line = Line(area: .weather, title: "Weather", symbol: PlowRSymbol.weather.name, state: "",
                        health: .fine, fix: .refreshWeather)
        guard fact.hasPlace else {
            // The place comes from the clients' pins, the business address
            // or the phone's location: Refresh works it out again.
            line.state = "No place yet: add an address"
            line.health = .info
            return line
        }
        guard let fetched = fact.fetchedAt else {
            line.state = fact.failed ? "Couldn't update" : "Not updated yet"
            line.health = .worthFixing
            return line
        }
        let when = ago(fetched, now: now)
        if fact.failed {
            line.state = "Couldn't update; last updated \(when)"
            line.health = .worthFixing
        } else if now.timeIntervalSince(fetched) >= weatherStaleAfter {
            line.state = "Last updated \(when)"
            line.health = .worthFixing
        } else {
            line.state = "Updated \(when)"
        }
        return line
    }

    static func pinsLine(_ fact: Pins) -> Line {
        var line = Line(area: .pins, title: "Map Pins", symbol: "mappin", state: "", health: .fine)
        let missed = fact.notFound > 0
            ? "\(count(fact.notFound, "address", "addresses")) the map didn't know: fix them on the client's page"
            : nil
        if fact.waiting == 0 {
            line.state = "All found"
            if let missed {
                line.state = missed
                line.health = .worthFixing
            }
            return line
        }
        let waiting = "\(count(fact.waiting, "client or property", "clients and properties")) waiting for a pin"
        line.health = .worthFixing
        line.detail = missed
        if fact.running {
            line.state = "\(waiting): finding them now"
        } else if fact.mapBusy {
            line.state = "\(waiting): the map was busy"
            line.fix = .findPins
        } else {
            line.state = waiting
            line.fix = .findPins
        }
        return line
    }

    static func photosLine(_ bytes: Int64?) -> Line {
        Line(area: .photos, title: "Photo Storage", symbol: "internaldrive", state: bytes.map {
            "\(ByteCountFormatter.string(fromByteCount: $0, countStyle: .file)) of photos and receipts on this device"
        } ?? "Not measured", health: .info)
    }

    /// "2 hours ago", from `now`.
    static func ago(_ date: Date, now: Date) -> String {
        let formatter = RelativeDateTimeFormatter()
        formatter.unitsStyle = .full
        return formatter.localizedString(for: min(date, now), relativeTo: now)
    }

    private static func count(_ number: Int, _ one: String, _ many: String) -> String {
        number == 1 ? "1 \(one)" : "\(number) \(many)"
    }

    // MARK: - Send Diagnostics

    /// The support address Contact Support and Send Diagnostics mail.
    static let supportAddress = "support@getplowr.app"
    static let diagnosticsSubject = "PlowR diagnostics"

    /// The app and the device, nothing that names the user or the device.
    struct AppInfo: Equatable, Sendable {
        var version: String
        var build: String
        var system: String
        /// The model's identifier ("iPhone17,3"), never the device's name.
        var model: String
    }

    /// The longest mailto link Send Diagnostics opens; a longer one goes
    /// to the share sheet instead. Mail apps take far longer links, but
    /// none promises a limit, and the text is a few kilobytes.
    static let mailtoLimit = 16_000

    /// A `mailto:` link to `address` with `subject` and `body` filled in,
    /// for a mail app other than Apple Mail. Every character a mail link
    /// gives a meaning (`&`, `=`, `+`, `#`, `?`) is percent-encoded, so the
    /// body arrives as written. Nil if it can't be made or is longer than
    /// `mailtoLimit`.
    static func mailtoURL(to address: String, subject: String, body: String) -> URL? {
        var allowed = CharacterSet.urlQueryAllowed
        allowed.remove(charactersIn: "&=+#?/:;@,$!'()*")
        func encode(_ text: String) -> String? { text.addingPercentEncoding(withAllowedCharacters: allowed) }
        guard let subject = encode(subject), let body = encode(body) else { return nil }
        var components = URLComponents()
        components.scheme = "mailto"
        components.path = address
        components.percentEncodedQuery = "subject=\(subject)&body=\(body)"
        guard let url = components.url, url.absoluteString.count <= mailtoLimit else { return nil }
        return url
    }

    /// How many records of one model this device holds.
    struct RecordCount: Equatable, Sendable {
        var model: String
        var count: Int
    }

    /// The email body Send Diagnostics opens with: what the user sees in
    /// Mail before sending. Only states, dates, counts and the recent
    /// problems' fixed words.
    static func diagnostics(app: AppInfo, facts: Facts, counts: [RecordCount],
                            problems: [RecentProblems.Entry]) -> String {
        var out: [String] = [
            "Send to \(supportAddress)",
            "",
            "PlowR diagnostics",
            "Sent from Check PlowR. It holds no client details: no names, addresses, phone numbers, amounts or notes.",
            "",
            "App: \(app.version) (\(app.build))",
            "iOS: \(app.system)",
            "Device: \(app.model)",
            "Made: \(stamp(facts.now))",
            "iCloud sync on this device: \(facts.iCloud.turnedOffHere ? "off" : "on")",
            "App Store last answered: \(facts.plan.lastChecked.map(stamp) ?? "never")",
            "",
            "Check PlowR"
        ]
        for line in lines(from: facts) {
            out.append("- \(line.title) [\(line.health.rawValue)]: \(line.state)")
            if let detail = line.detail { out.append("  \(detail)") }
        }
        out += ["", "Records on this device"]
        out += counts.map { "- \($0.model): \($0.count < 0 ? "couldn't count" : String($0.count))" }
        out += ["", "Recent problems (newest first)"]
        if problems.isEmpty { out.append("- None") }
        out += problems.map { entry in
            "- \(stamp(entry.date)) \(entry.area.rawValue): \(entry.message)\(entry.count > 1 ? " (×\(entry.count))" : "")"
        }
        return out.joined(separator: "\n")
    }

    /// "2026-12-01 14:05 UTC": the same for Joe whatever the user's zone.
    static func stamp(_ date: Date) -> String {
        var style = Date.ISO8601FormatStyle(timeZone: .gmt)
        style = style.year().month().day().dateSeparator(.dash).time(includingFractionalSeconds: false)
            .timeSeparator(.colon).dateTimeSeparator(.space)
        return "\(date.formatted(style)) UTC"
    }

    // MARK: - From the store

    /// Records per model in `PlowRApp.models`, by count only (`fetchCount`).
    @MainActor
    static func recordCounts(in context: ModelContext) -> [RecordCount] {
        recordCounts(in: context, models: PlowRApp.models)
    }

    @MainActor
    static func recordCounts(in context: ModelContext, models: [any PersistentModel.Type]) -> [RecordCount] {
        models.map { RecordCount(model: String(describing: $0), count: count(of: $0, in: context)) }
    }

    @MainActor
    private static func count<T: PersistentModel>(of type: T.Type, in context: ModelContext) -> Int {
        (try? context.fetchCount(FetchDescriptor<T>())) ?? -1
    }

    /// The business's pins still waiting, and addresses the map didn't know
    /// (still without a pin), counted only.
    @MainActor
    static func pinCounts(in context: ModelContext, operatorID: String) -> (waiting: Int, notFound: Int) {
        guard !operatorID.isEmpty else { return (0, 0) }
        let waiting = ImportPins.waiting(in: context, operatorID: operatorID).count
        let clients = (try? context.fetchCount(FetchDescriptor<Client>(predicate: #Predicate {
            $0.operatorID == operatorID && $0.addressNotFoundAt != nil && $0.latitude == 0 && $0.longitude == 0
        }))) ?? 0
        let properties = (try? context.fetchCount(FetchDescriptor<Property>(predicate: #Predicate {
            $0.operatorID == operatorID && $0.addressNotFoundAt != nil && $0.latitude == 0 && $0.longitude == 0
        }))) ?? 0
        return (waiting, clients + properties)
    }

    /// The folder of photos and receipts SwiftData keeps as files beside
    /// the store (`.default_SUPPORT/_EXTERNAL_DATA`).
    static func photoFolder(storeURL: URL) -> URL {
        let base = storeURL.deletingPathExtension().lastPathComponent
        return storeURL.deletingLastPathComponent().appending(path: ".\(base)_SUPPORT/_EXTERNAL_DATA")
    }

    /// The bytes on disk in `folder`, from file sizes alone: no photo is
    /// read. Run it off the main thread. Zero when there's no folder yet.
    static func bytes(in folder: URL, fileManager: FileManager = .default) -> Int64 {
        let keys: [URLResourceKey] = [.isRegularFileKey, .totalFileAllocatedSizeKey, .fileSizeKey]
        guard let files = fileManager.enumerator(at: folder, includingPropertiesForKeys: keys) else { return 0 }
        var total: Int64 = 0
        for case let url as URL in files {
            guard let values = try? url.resourceValues(forKeys: Set(keys)), values.isRegularFile == true else { continue }
            total += Int64(values.totalFileAllocatedSize ?? values.fileSize ?? 0)
        }
        return total
    }
}

// Their kinds, here so the types above stay shallow.
nonisolated extension CheckPlowR.ICloud {
    enum Account: Equatable, Sendable {
        /// Not asked yet.
        case checking
        case available
        case noAccount
        case restricted
        /// Signed in, but the Apple Account needs attention.
        case needsAttention
        /// iCloud couldn't say.
        case couldNotCheck
        /// The iCloud database didn't open at launch.
        case notOpened
    }

    struct LastError: Equatable, Sendable {
        var at: Date
        var line: String
    }
}

nonisolated extension CheckPlowR.Location {
    enum Access: Equatable, Sendable {
        case notAsked, off, whileUsing, always
    }
}

nonisolated extension CheckPlowR.Calendars {
    enum Access: Equatable, Sendable {
        case full, canAsk, denied
    }
}

nonisolated extension CheckPlowR.Plan {
    enum State: Equatable, Sendable {
        case pro, proPaymentProblem, free, freeAfterCancelling, readOnly
    }
}

nonisolated extension CheckPlowR.Line {
    enum Area: String, CaseIterable, Sendable {
        case iCloud, location, notifications, calendar, plan, weather, pins, photos
    }

    /// The colour rule: fine is done green, worth fixing is owed amber,
    /// broken is overdue red; information has no colour.
    enum Health: String, Equatable, Sendable {
        case fine, worthFixing, broken, info
    }

    enum Fix: Equatable, Sendable {
        case openSettings, openNotificationSettings, turnOnNotifications
        case restorePurchases, refreshWeather, findPins

        var title: String {
            switch self {
            case .openSettings, .openNotificationSettings: "Open Settings"
            case .turnOnNotifications: "Turn On"
            case .restorePurchases: "Restore Purchases"
            case .refreshWeather: "Refresh"
            case .findPins: "Find Pins Now"
            }
        }
    }
}
