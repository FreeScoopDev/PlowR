import CoreLocation

/// Where the route screen's weather is for when there's no GPS fix to use
/// (a Mac, or location turned off): the current stop, or the first stop
/// after it, then before it, that's on the map. Stops are the job sites, so
/// their weather is the weather that matters. Nil: no stop has a pin.
nonisolated enum RouteWeatherSpot {
    /// Whether the weather comes from the stops: on a Mac (no route GPS) or
    /// with location refused. Not while the user hasn't answered yet, or
    /// while it's allowed: then the first GPS fix brings it.
    static func usesStops(isMac: Bool, status: CLAuthorizationStatus) -> Bool {
        isMac || RouteGPS.isOff(status: status, isMac: false)
    }

    static func coordinate(stops: [(latitude: Double, longitude: Double)],
                           currentIndex: Int) -> CLLocationCoordinate2D? {
        let ahead = stops.indices.filter { $0 >= currentIndex }
        let behind = stops.indices.filter { $0 < currentIndex }.reversed()
        for index in ahead + behind {
            let stop = stops[index]
            guard AddressPin.exists(latitude: stop.latitude, longitude: stop.longitude) else { continue }
            let coordinate = CLLocationCoordinate2D(latitude: stop.latitude, longitude: stop.longitude)
            if CLLocationCoordinate2DIsValid(coordinate) { return coordinate }
        }
        return nil
    }

    /// The route screen's GPS weather is for the place of a fix; once the
    /// phone is this far from it, a new fix's place replaces it. It kept
    /// the first fix's place all route long, however far the route went.
    static let movedFarMeters: CLLocationDistance = 10_000

    /// Whether a GPS fix should ask for weather in place of `place`: none
    /// yet, the stops' weather (GPS wins), or the phone is now
    /// `movedFarMeters` or more from it.
    static func gpsReplaces(_ place: WeatherPlace?, fromStops: Bool, fix: CLLocationCoordinate2D) -> Bool {
        guard let place else { return true }
        if fromStops { return true }
        let kept = CLLocation(latitude: place.latitude, longitude: place.longitude)
        return kept.distance(from: CLLocation(latitude: fix.latitude, longitude: fix.longitude)) >= movedFarMeters
    }
}
