import CoreLocation
import Foundation
import SwiftData
import UIKit
import UserNotifications

/// Gathers Check PlowR's facts (`CheckPlowR.Facts`) from what PlowR
/// already keeps: ICloudStatus and SyncHealth, the location and
/// notification settings, CalendarSync, Subscription, WeatherStore,
/// ImportPins and the photo folder's size. Only reads: no permission is
/// asked, nothing is fetched, no record changes. Under tests and in a
/// preview it asks the system nothing (no CoreLocation, EventKit or
/// notification centre): those lines say "Not checked".
@MainActor
enum CheckPlowRGathering {
    /// The system's settings may be read: not under tests, not in a preview.
    static var readsSystem: Bool {
        !PlowRApp.isRunningUnderTests && ProcessInfo.processInfo.environment["XCODE_RUNNING_FOR_PREVIEWS"] != "1"
    }

    static func facts(context: ModelContext, operatorID: String, access: Access, now: Date = .now) async -> CheckPlowR.Facts {
        let system = readsSystem
        let notifications = system ? await notificationSettings() : nil
        let storeURL = context.container.configurations.first?.url
        var photoBytes: Int64?
        if let storeURL, system {
            // File sizes only, off the main thread: no photo is loaded.
            photoBytes = await Task.detached(priority: .utility) {
                CheckPlowR.bytes(in: CheckPlowR.photoFolder(storeURL: storeURL))
            }.value
        }
        let pins = CheckPlowR.pinCounts(in: context, operatorID: operatorID)
        return CheckPlowR.Facts(
            iCloud: iCloud(),
            location: system ? location() : nil,
            notifications: notifications,
            calendar: calendar(readsSystem: system),
            plan: plan(access: access),
            weather: weather(operatorID: operatorID),
            pins: CheckPlowR.Pins(waiting: pins.waiting, notFound: pins.notFound,
                                  running: ImportPins.shared.isRunning, mapBusy: ImportPins.shared.isWaiting),
            photoBytes: photoBytes,
            now: now)
    }

    private static func iCloud() -> CheckPlowR.ICloud {
        let status = ICloudStatus.shared, health = status.health
        let account: CheckPlowR.ICloud.Account = switch status.state {
        case .checking: .checking
        case .available: .available
        case .noAccount: .noAccount
        case .restricted: .restricted
        case .temporarilyUnavailable: .needsAttention
        case .couldNotDetermine: .couldNotCheck
        case .localOnly: .notOpened
        case .turnedOff: .available     // said by `turnedOffHere`
        }
        return CheckPlowR.ICloud(
            account: account, turnedOffHere: PlowRApp.isSyncTurnedOff,
            lastUpload: health.lastExport, lastDownload: health.lastImport,
            failingSince: health.failingSince, uploadFailure: health.exportFailure,
            lastError: health.lastError.map { CheckPlowR.ICloud.LastError(at: $0.at, line: $0.error.line) })
    }

    /// Reads the settings only: a manager made here never asks.
    private static func location() -> CheckPlowR.Location {
        let manager = CLLocationManager()
        let access: CheckPlowR.Location.Access = switch manager.authorizationStatus {
        case .authorizedAlways: .always
        case .authorizedWhenInUse: .whileUsing
        case .denied, .restricted: .off
        default: .notAsked
        }
        return CheckPlowR.Location(access: access, precise: manager.accuracyAuthorization == .fullAccuracy,
                                   onMac: OnMac.isMac)
    }

    private static func notificationSettings() async -> CheckPlowR.Notifications {
        switch await UNUserNotificationCenter.current().notificationSettings().authorizationStatus {
        case .notDetermined: .notAsked
        case .denied: .off
        default: .allowed
        }
    }

    private static func calendar(readsSystem: Bool) -> CheckPlowR.Calendars {
        let sync = CalendarSync.shared
        var access: CheckPlowR.Calendars.Access?
        if readsSystem {
            access = switch EventKitVisitCalendarStore.currentAccess {
            case .full: .full
            case .canAsk: .canAsk
            case .denied: .denied
            }
        }
        return CheckPlowR.Calendars(enabled: sync.isEnabled, access: access, hasProblem: sync.problem != nil)
    }

    private static func plan(access: Access) -> CheckPlowR.Plan {
        let subscription = Subscription.shared
        let state: CheckPlowR.Plan.State = if access.needsPaymentFix {
            .proPaymentProblem
        } else {
            switch (access.plan, access.tier) {
            case (.pro, _): .pro
            case (.free, _): .free
            case (.lapsed, .readOnly): .readOnly
            case (.lapsed, _): .freeAfterCancelling
            }
        }
        return CheckPlowR.Plan(state: state, lastChecked: subscription.lastChecked,
                               proConfirmedAt: subscription.proConfirmedAt)
    }

    private static func weather(operatorID: String) -> CheckPlowR.Weather {
        let store = WeatherStore.shared
        guard let place = store.serviceArea(for: operatorID) else {
            return CheckPlowR.Weather(hasPlace: false, fetchedAt: nil, failed: false)
        }
        let entry = store.entries[place]
        return CheckPlowR.Weather(hasPlace: true, fetchedAt: entry?.fetchedAt, failed: entry?.failed ?? false)
    }

    /// The app and the device, for the diagnostics.
    static func appInfo(bundle: Bundle = .main) -> CheckPlowR.AppInfo {
        let info = bundle.infoDictionary ?? [:]
        return CheckPlowR.AppInfo(version: info["CFBundleShortVersionString"] as? String ?? "?",
                                  build: info["CFBundleVersion"] as? String ?? "?",
                                  system: UIDevice.current.systemVersion, model: modelIdentifier())
    }

    /// "iPhone17,3": the hardware model, never the device's own name.
    private static func modelIdentifier() -> String {
        if let simulated = ProcessInfo.processInfo.environment["SIMULATOR_MODEL_IDENTIFIER"] {
            return "\(simulated) (Simulator)"
        }
        var system = utsname()
        uname(&system)
        let name = withUnsafeBytes(of: &system.machine) { raw in
            String(bytes: raw.prefix { $0 != 0 }, encoding: .utf8)
        }
        return name ?? "unknown"
    }

    /// The diagnostics email's body, gathered now.
    static func diagnostics(context: ModelContext, operatorID: String, access: Access) async -> String {
        let facts = await facts(context: context, operatorID: operatorID, access: access)
        return CheckPlowR.diagnostics(app: appInfo(), facts: facts, counts: CheckPlowR.recordCounts(in: context),
                                      problems: RecentProblems.shared.entries)
    }
}
