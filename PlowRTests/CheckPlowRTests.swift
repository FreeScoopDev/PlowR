import CoreLocation
import Foundation
import SwiftData
import Testing
@testable import PlowR

/// Check PlowR's lines (wording, colour, fix) for each fine, worth fixing
/// and broken case; the diagnostics text, which must never carry a client
/// detail; the photo folder's size; and the route screen's weather place.
@MainActor
struct CheckPlowRTests {
    static let now = Date(timeIntervalSinceReferenceDate: 813_000_000)

    /// Everything fine.
    static func fine() -> CheckPlowR.Facts {
        CheckPlowR.Facts(
            iCloud: CheckPlowR.ICloud(account: .available, turnedOffHere: false,
                                      lastUpload: now.addingTimeInterval(-600), lastDownload: now.addingTimeInterval(-300),
                                      failingSince: nil, uploadFailure: nil, lastError: nil),
            location: CheckPlowR.Location(access: .always, precise: true, onMac: false),
            notifications: .allowed,
            calendar: CheckPlowR.Calendars(enabled: false, access: .canAsk, hasProblem: false),
            plan: CheckPlowR.Plan(state: .pro, lastChecked: now.addingTimeInterval(-3_600),
                                  proConfirmedAt: now.addingTimeInterval(-3_600)),
            weather: CheckPlowR.Weather(hasPlace: true, fetchedAt: now.addingTimeInterval(-900), failed: false),
            pins: CheckPlowR.Pins(waiting: 0, notFound: 0, running: false, mapBusy: false),
            photoBytes: 2_500_000,
            now: now)
    }

    private func line(_ area: CheckPlowR.Line.Area, _ facts: CheckPlowR.Facts) throws -> CheckPlowR.Line {
        try #require(CheckPlowR.lines(from: facts).first { $0.area == area })
    }

    @Test func everyAreaHasOneLineInOrder() {
        #expect(CheckPlowR.lines(from: Self.fine()).map(\.area) == CheckPlowR.Line.Area.allCases)
    }

    @Test func allFineIsGreenWithNothingToFix() throws {
        let lines = CheckPlowR.lines(from: Self.fine())
        for line in lines where line.area != .photos {
            #expect(line.health == .fine, "\(line.area): \(line.state)")
        }
        // Fine lines offer no fix, except the plan's Restore and the weather's Refresh.
        #expect(lines.filter { $0.fix != nil }.map(\.area) == [.plan, .weather])
        #expect(try line(.location, Self.fine()).state == "Always, Precise")
        #expect(try line(.notifications, Self.fine()).state == "Allowed")
        #expect(try line(.calendar, Self.fine()).state == "Off (optional)")
        #expect(try line(.pins, Self.fine()).state == "All found")
        #expect(try line(.iCloud, Self.fine()).state.hasPrefix("Uploaded "))
        #expect(try line(.weather, Self.fine()).state.hasPrefix("Updated "))
    }

    // MARK: iCloud

    @Test func iCloudCases() throws {
        var facts = Self.fine()
        facts.iCloud.account = .noAccount
        var icloud = try line(.iCloud, facts)
        #expect(icloud.health == .broken && icloud.fix == .openSettings)

        facts = Self.fine()
        facts.iCloud.failingSince = Self.now.addingTimeInterval(-60)
        facts.iCloud.uploadFailure = SyncError(domain: "CKErrorDomain", code: 25)     // quota exceeded
        icloud = try line(.iCloud, facts)
        #expect(icloud.health == .broken && icloud.state.contains("full"))

        // A passing error, for a minute: worth watching, not broken.
        facts.iCloud.uploadFailure = SyncError(domain: "CKErrorDomain", code: 4)      // network failure
        icloud = try line(.iCloud, facts)
        #expect(icloud.health == .worthFixing && icloud.fix == nil)

        facts = Self.fine()
        facts.iCloud.turnedOffHere = true
        icloud = try line(.iCloud, facts)
        #expect(icloud.health == .worthFixing && icloud.state.contains("Data & Backup"))

        facts = Self.fine()
        facts.iCloud.lastError = CheckPlowR.ICloud.LastError(at: Self.now.addingTimeInterval(-7_200), line: "iCloud was busy")
        #expect(try line(.iCloud, facts).detail?.hasPrefix("Last problem: iCloud was busy") == true)
    }

    // MARK: Location

    @Test func locationCases() throws {
        var facts = Self.fine()
        facts.location = CheckPlowR.Location(access: .whileUsing, precise: true, onMac: false)
        var location = try line(.location, facts)
        #expect(location.state == "While Using, Precise")
        #expect(location.detail == RouteGPS.alwaysNote)
        #expect(location.health == .worthFixing && location.fix == .openSettings)

        facts.location = CheckPlowR.Location(access: .always, precise: false, onMac: false)
        location = try line(.location, facts)
        #expect(location.state == "Always, Approximate" && location.health == .worthFixing)
        #expect(location.detail == RouteGPS.preciseNote)
        // While Using and Approximate: the route screen's Precise note first.
        facts.location = CheckPlowR.Location(access: .whileUsing, precise: false, onMac: false)
        #expect(try line(.location, facts).detail == RouteGPS.preciseNote)

        facts.location = CheckPlowR.Location(access: .off, precise: true, onMac: false)
        location = try line(.location, facts)
        #expect(location.health == .broken && location.fix == .openSettings)

        // Never asked from here: no button that could ask.
        facts.location = CheckPlowR.Location(access: .notAsked, precise: true, onMac: false)
        #expect(try line(.location, facts).fix == nil)

        facts.location = nil
        #expect(try line(.location, facts).state == "Not checked")
    }

    // MARK: Notifications

    @Test func notificationCases() throws {
        var facts = Self.fine()
        facts.notifications = .off
        var notifications = try line(.notifications, facts)
        #expect(notifications.health == .worthFixing && notifications.fix == .openNotificationSettings)
        #expect(notifications.state.hasPrefix("Off: no weather alerts"))
        facts.notifications = .notAsked
        notifications = try line(.notifications, facts)
        #expect(notifications.health == .worthFixing && notifications.fix == .turnOnNotifications)
        facts.notifications = nil
        #expect(try line(.notifications, facts).health == .info)
    }

    // MARK: Calendar

    @Test func calendarCases() throws {
        var facts = Self.fine()
        facts.calendar = CheckPlowR.Calendars(enabled: true, access: .full, hasProblem: false)
        #expect(try line(.calendar, facts).health == .fine)
        facts.calendar = CheckPlowR.Calendars(enabled: true, access: .denied, hasProblem: false)
        var calendar = try line(.calendar, facts)
        #expect(calendar.health == .broken && calendar.fix == .openSettings)
        facts.calendar = CheckPlowR.Calendars(enabled: true, access: .full, hasProblem: true)
        calendar = try line(.calendar, facts)
        #expect(calendar.health == .broken && calendar.state.contains("failed"))
        // Off is fine whatever the access.
        facts.calendar = CheckPlowR.Calendars(enabled: false, access: .denied, hasProblem: true)
        #expect(try line(.calendar, facts).health == .fine)
    }

    // MARK: Plan

    @Test func planCases() throws {
        var facts = Self.fine()
        #expect(try line(.plan, facts).detail?.hasPrefix("App Store last answered ") == true)
        facts.plan.state = .readOnly
        var plan = try line(.plan, facts)
        #expect(plan.health == .worthFixing && plan.fix == .restorePurchases && plan.state.hasPrefix("Read only"))
        facts.plan.state = .proPaymentProblem
        #expect(try line(.plan, facts).health == .worthFixing)
        facts.plan.state = .free
        #expect(try line(.plan, facts).health == .fine)
        // Pro StoreKit hasn't confirmed for over a day: held offline.
        facts.plan = CheckPlowR.Plan(state: .pro, lastChecked: nil, proConfirmedAt: Self.now.addingTimeInterval(-2 * 86_400))
        plan = try line(.plan, facts)
        #expect(plan.health == .worthFixing && plan.state.hasPrefix("Pro for now"))
        #expect(plan.detail == "No answer from the App Store yet")
        // Restore is offered on every plan.
        for state in [CheckPlowR.Plan.State.pro, .proPaymentProblem, .free, .freeAfterCancelling, .readOnly] {
            facts.plan.state = state
            #expect(try line(.plan, facts).fix == .restorePurchases)
        }
    }

    // MARK: Weather

    @Test func weatherCases() throws {
        var facts = Self.fine()
        facts.weather = CheckPlowR.Weather(hasPlace: true, fetchedAt: nil, failed: false)
        var weather = try line(.weather, facts)
        #expect(weather.state == "Not updated yet" && weather.health == .worthFixing && weather.fix == .refreshWeather)
        facts.weather = CheckPlowR.Weather(hasPlace: true, fetchedAt: Self.now.addingTimeInterval(-90_000), failed: false)
        weather = try line(.weather, facts)
        #expect(weather.state.hasPrefix("Last updated") && weather.health == .worthFixing)
        facts.weather = CheckPlowR.Weather(hasPlace: true, fetchedAt: Self.now.addingTimeInterval(-600), failed: true)
        weather = try line(.weather, facts)
        #expect(weather.state.hasPrefix("Couldn't update") && weather.health == .worthFixing)
        facts.weather = CheckPlowR.Weather(hasPlace: false, fetchedAt: nil, failed: false)
        weather = try line(.weather, facts)
        #expect(weather.health == .info && weather.fix == .refreshWeather)
        #expect(weather.state == "No place yet: add an address")
    }

    // MARK: Pins

    @Test func pinCases() throws {
        var facts = Self.fine()
        facts.pins = CheckPlowR.Pins(waiting: 3, notFound: 0, running: false, mapBusy: false)
        var pins = try line(.pins, facts)
        #expect(pins.state.hasPrefix("3 clients and properties waiting") && pins.health == .worthFixing)
        #expect(pins.fix == .findPins)
        facts.pins.running = true
        pins = try line(.pins, facts)
        #expect(pins.fix == nil && pins.state.contains("finding them now"))
        facts.pins = CheckPlowR.Pins(waiting: 1, notFound: 0, running: false, mapBusy: true)
        pins = try line(.pins, facts)
        #expect(pins.state.hasPrefix("1 client or property waiting") && pins.fix == .findPins)
        facts.pins = CheckPlowR.Pins(waiting: 0, notFound: 2, running: false, mapBusy: false)
        pins = try line(.pins, facts)
        #expect(pins.health == .worthFixing && pins.fix == nil && pins.state.hasPrefix("2 addresses"))
    }

    @Test func photoStorageIsInformationOnly() throws {
        var facts = Self.fine()
        #expect(try line(.photos, facts).health == .info)
        #expect(try line(.photos, facts).fix == nil)
        facts.photoBytes = nil
        #expect(try line(.photos, facts).state == "Not measured")
    }

    /// The view's colour rule: fine done, worth fixing owed, broken overdue.
    @Test func coloursComeFromTheStatusTokens() {
        #expect(CheckPlowRLineRow.status(for: .fine) == .done)
        #expect(CheckPlowRLineRow.status(for: .worthFixing) == .owed)
        #expect(CheckPlowRLineRow.status(for: .broken) == .overdue)
        #expect(CheckPlowRLineRow.status(for: .info) == nil)
    }

    // MARK: - The mail link without Apple Mail

    @Test func theMailLinkRoundTripsSubjectAndBody() throws {
        let body = "Send to x\nA & B = C + D # E? 100% sûr, naïve ☃︎\r\nlast/line;@,$!'()*"
        let url = try #require(CheckPlowR.mailtoURL(to: CheckPlowR.supportAddress, subject: "PlowR diagnostics",
                                                    body: body))
        #expect(url.scheme == "mailto")
        let parts = try #require(URLComponents(url: url, resolvingAgainstBaseURL: false))
        #expect(parts.path == CheckPlowR.supportAddress)
        let items = parts.queryItems ?? []
        #expect(items.map(\.name) == ["subject", "body"])
        #expect(items.first { $0.name == "subject" }?.value == "PlowR diagnostics")
        #expect(items.first { $0.name == "body" }?.value == body)
        // No character a mail link gives a meaning is left bare in the body.
        let query = parts.percentEncodedQuery ?? ""
        #expect(query.components(separatedBy: "&").count == 2)
        #expect(!query.contains("+") && !query.contains("#"))
    }

    @Test func aMailLinkTooLongIsNotMade() {
        let long = String(repeating: "é", count: CheckPlowR.mailtoLimit)
        #expect(CheckPlowR.mailtoURL(to: CheckPlowR.supportAddress, subject: "s", body: long) == nil)
        let fits = CheckPlowR.diagnostics(app: CheckPlowR.AppInfo(version: "1", build: "1", system: "26", model: "x"),
                                          facts: Self.fine(), counts: [], problems: [])
        #expect(CheckPlowR.mailtoURL(to: CheckPlowR.supportAddress, subject: "s", body: fits) != nil)
    }

    // MARK: - The photo folder

    @Test func photoBytesAreSummedFromFilesAlone() throws {
        let root = FileManager.default.temporaryDirectory.appending(path: "CheckPlowRTests-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        let store = root.appending(path: "default.store")
        let folder = CheckPlowR.photoFolder(storeURL: store)
        #expect(folder.path.hasSuffix(".default_SUPPORT/_EXTERNAL_DATA"))
        #expect(CheckPlowR.bytes(in: folder) == 0)        // none yet
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try Data(repeating: 1, count: 50_000).write(to: folder.appending(path: "A"))
        try Data(repeating: 2, count: 70_000).write(to: folder.appending(path: "B"))
        #expect(CheckPlowR.bytes(in: folder) >= 120_000)
    }

    // MARK: - The route screen's weather place

    @Test func theRouteWeatherFollowsAFarMove() {
        let place = WeatherPlace(latitude: 43.0, longitude: -72.0)
        let near = CLLocationCoordinate2D(latitude: 43.05, longitude: -72.0)     // about 5.6 km
        let far = CLLocationCoordinate2D(latitude: 43.1, longitude: -72.0)       // about 11 km
        #expect(!RouteWeatherSpot.gpsReplaces(place, fromStops: false, fix: near))
        #expect(RouteWeatherSpot.gpsReplaces(place, fromStops: false, fix: far))
        #expect(RouteWeatherSpot.gpsReplaces(nil, fromStops: false, fix: near))
        #expect(RouteWeatherSpot.gpsReplaces(place, fromStops: true, fix: near))
        #expect(RouteWeatherSpot.movedFarMeters == 10_000)
    }

    // MARK: - Never gated

    @Test func checkPlowRIsNeverGated() throws {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        let view = try String(contentsOf: root.appending(path: "PlowR/Views/Settings/CheckPlowRView.swift"), encoding: .utf8)
        #expect(!view.contains("ProGate"))
        #expect(!view.contains("editsNeedPro"))
        #expect(!view.contains("requestAlways"))
    }
}
