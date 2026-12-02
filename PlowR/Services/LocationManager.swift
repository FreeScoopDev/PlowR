import Foundation
import CoreLocation
import MapKit
import SwiftUI

@Observable
final class LocationManager: NSObject, CLLocationManagerDelegate {
    private let manager: CLLocationManager

    var currentLocation: CLLocation?
    var authorizationStatus: CLAuthorizationStatus = .notDetermined
    /// Approximate (Precise Location off) means no job-site areas: iOS
    /// watches them only with precise location (RouteGPS.needsPrecise).
    var accuracyAuthorization: CLAccuracyAuthorization = .fullAccuracy

    /// The route screen's GPS: the map's dot, arrival estimates, weather and
    /// the location a text can include. Only while the screen is on screen
    /// with PlowR in front: arrivals and departures are job-site areas
    /// (SiteMonitor), which iOS watches without it when Location is set to
    /// Always (on While Using, only on screen: RouteGPS.needsAlways). It followed the phone
    /// continuously in the background all route long, which cost crews
    /// battery and wasn't needed (pre-launch review, 2026-10-10).
    static let accuracy = kCLLocationAccuracyNearestTenMeters
    /// Metres moved before a new fix: enough for the map, far less work.
    static let distanceFilter: CLLocationDistance = 20

    init(manager: CLLocationManager = CLLocationManager()) {
        self.manager = manager
        super.init()
        manager.delegate = self
        manager.desiredAccuracy = Self.accuracy
        manager.distanceFilter = Self.distanceFilter
        authorizationStatus = manager.authorizationStatus
        accuracyAuthorization = manager.accuracyAuthorization
    }

    func requestPermission() {
        manager.requestAlwaysAuthorization()
    }

    /// No distance filter until a fresh fix arrives: the first one iOS
    /// hands over can be stale and skipped, and with the filter on, a fresh
    /// one within 20 m of it might not come until the truck moves.
    ///
    /// Never paused by iOS: with automatic pausing on, iOS stops updates when
    /// the phone sits still for a while (a long stop) and, in the foreground,
    /// may not resume them when the truck moves on, leaving the map's dot and
    /// "min away" stuck. This tracker runs only while the route screen is in
    /// front, so leaving it on costs little.
    func startTracking() {
        manager.activityType = .automotiveNavigation
        manager.pausesLocationUpdatesAutomatically = false
        manager.distanceFilter = kCLDistanceFilterNone
        manager.startUpdatingLocation()
    }

    /// Stops, and forgets the last fix: once PlowR is away it goes stale, and
    /// an arrival estimate or a text's location from where the phone was
    /// minutes ago would be wrong. The next fix comes within a second or two
    /// of coming back.
    func stopTracking() {
        manager.stopUpdatingLocation()
        currentLocation = nil
    }

    /// Asks iOS for Always once a route runs on While Using: arrivals and
    /// departures (SiteMonitor) reach PlowR in the background only with
    /// Always. iOS shows this once; after that only Settings can change it.
    func requestAlways() {
        manager.requestAlwaysAuthorization()
    }

    func calculateETA(to stop: RouteStop) async -> Int? {
        // A Mac isn't on the route: an estimate from where it is would mislead.
        guard !OnMac.isMac, let currentLocation,
              stop.latitude != 0.0 || stop.longitude != 0.0 else { return nil }

        let request = MKDirections.Request()
        request.source = MKMapItem(location: currentLocation, address: nil)
        request.destination = MKMapItem(
            location: CLLocation(latitude: stop.latitude, longitude: stop.longitude),
            address: nil
        )
        request.transportType = .automobile

        return await withCheckedContinuation { continuation in
            let directions = MKDirections(request: request)
            directions.calculate { response, _ in
                guard let seconds = response?.routes.first?.expectedTravelTime else {
                    continuation.resume(returning: nil)
                    return
                }
                continuation.resume(returning: max(1, Int(seconds / 60)))
            }
        }
    }

    // MARK: - CLLocationManagerDelegate

    func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
        // The first fix after GPS restarts can be one iOS kept from minutes
        // ago (where the phone was locked): skipped, so the estimate and a
        // text's location wait for a fresh one.
        guard let fix = locations.last(where: { RouteGPS.isFresh($0) }) else { return }
        currentLocation = fix
        manager.distanceFilter = Self.distanceFilter
    }

    func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
        authorizationStatus = manager.authorizationStatus
        accuracyAuthorization = manager.accuracyAuthorization
    }
}

/// What the route screen does with GPS as the app comes and goes. Kept out of
/// the view so it can be tested.
enum RouteGPS {
    enum Action: Equatable { case start, stop, none }

    /// On screen: on, if allowed and not a Mac. Away: off. In between (Control
    /// Center pulled down, a call): as it was.
    static func action(for phase: ScenePhase, isMac: Bool, status: CLAuthorizationStatus) -> Action {
        switch phase {
        case .active:
            return !isMac && (status == .authorizedAlways || status == .authorizedWhenInUse) ? .start : .none
        case .background:
            return .stop
        default:
            return .none
        }
    }

    /// A fix worth using: a real position from the last few seconds.
    static func isFresh(_ fix: CLLocation, now: Date = .now) -> Bool {
        fix.horizontalAccuracy >= 0 && now.timeIntervalSince(fix.timestamp) <= 10
    }

    /// What the route screen says on While Using, and Check PlowR beside it.
    nonisolated static let alwaysNote = "Arrival and departure times are recorded only while PlowR is on screen. Set Location to Always to record them with the app closed."
    /// What the route screen says with Approximate location, and Check PlowR beside it.
    nonisolated static let preciseNote = "Arrival and departure times aren't recorded: Precise Location is off for PlowR. Turn it on in Settings to record them."

    /// Arrival and departure times need Always: on While Using, iOS hands
    /// PlowR a job-site crossing only while it's on screen. The route screen
    /// says so (not on a Mac, which follows no route).
    static func needsAlways(status: CLAuthorizationStatus, isMac: Bool) -> Bool {
        !isMac && status == .authorizedWhenInUse
    }

    /// Location is off for PlowR (denied, or restricted by the device). The
    /// route carries on without it: stops are completed by hand, with no ETAs
    /// or arrival times. The route screen says so, ahead of the other notes
    /// (not on a Mac, which follows no route).
    /// The one place "off" is decided: RouteWeatherSpot's stop-weather fallback
    /// uses it too, so the note and the weather can't disagree.
    nonisolated static func isOff(status: CLAuthorizationStatus, isMac: Bool) -> Bool {
        !isMac && (status == .denied || status == .restricted)
    }

    /// Arrival and departure times need Precise Location: with approximate
    /// location iOS watches no job-site areas, on screen or off. The route
    /// screen says so, in place of the Always note (not on a Mac).
    /// `areasLimited`: iOS said so itself, on an area's event
    /// (`SiteMonitor.accuracyLimited`).
    static func needsPrecise(status: CLAuthorizationStatus, accuracy: CLAccuracyAuthorization,
                             areasLimited: Bool = false, isMac: Bool) -> Bool {
        !isMac && ((status == .authorizedAlways || status == .authorizedWhenInUse) && accuracy == .reducedAccuracy
            || areasLimited)
    }
}
