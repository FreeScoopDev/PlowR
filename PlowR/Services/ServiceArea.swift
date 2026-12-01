import CoreLocation
import Foundation

/// Where the business works, for its weather (Joe, 2026-11-30): Home, the
/// Schedule, the storm card and the evening alert all use this one place.
/// The middle of the active clients' pins (the median latitude and
/// longitude, so one far-off client doesn't drag it); with none, the
/// business address; with neither, the phone, if location is already
/// allowed. Never asks for location.
nonisolated enum ServiceArea {
    enum Source: Equatable {
        case clients, businessAddress, phone
    }

    /// The business address's pin, kept in standard preferences with the
    /// address it came from (Delete Account & Data removes the domain).
    static let addressPinKey = "serviceAreaAddressPin"

    /// The pins the area is the middle of: `owner`'s active clients that
    /// have one. An inactive client, or another business's, never counts.
    @MainActor
    static func clientPins(_ clients: [Client], owner: String) -> [(latitude: Double, longitude: Double)] {
        clients.filter { $0.operatorID == owner && $0.isActive }
            .map { (latitude: $0.latitude, longitude: $0.longitude) }
            .filter { AddressPin.exists(latitude: $0.latitude, longitude: $0.longitude) }
    }

    /// The place for `owner`'s clients (`clientPins`), else the business
    /// address, else the phone.
    @MainActor
    static func place(clients: [Client], owner: String, businessPin: (latitude: Double, longitude: Double)?,
                      phone: CLLocationCoordinate2D?) -> (place: WeatherPlace, source: Source)? {
        place(clientPins: clientPins(clients, owner: owner), businessPin: businessPin, phone: phone)
    }

    /// The place, and what it came from. Nil when there's nothing to go on.
    static func place(clientPins: [(latitude: Double, longitude: Double)],
                      businessPin: (latitude: Double, longitude: Double)?,
                      phone: CLLocationCoordinate2D?) -> (place: WeatherPlace, source: Source)? {
        let pins = clientPins.filter { AddressPin.exists(latitude: $0.latitude, longitude: $0.longitude) }
        if let latitude = median(pins.map(\.latitude)), let longitude = median(pins.map(\.longitude)) {
            return (WeatherPlace(latitude: latitude, longitude: longitude), .clients)
        }
        if let businessPin, AddressPin.exists(latitude: businessPin.latitude, longitude: businessPin.longitude) {
            return (WeatherPlace(latitude: businessPin.latitude, longitude: businessPin.longitude), .businessAddress)
        }
        if let phone, CLLocationCoordinate2DIsValid(phone) {
            return (WeatherPlace(phone), .phone)
        }
        return nil
    }

    /// The middle value; the mean of the two middle ones for an even count.
    static func median(_ values: [Double]) -> Double? {
        guard !values.isEmpty else { return nil }
        let sorted = values.sorted()
        let middle = sorted.count / 2
        return sorted.count.isMultiple(of: 2) ? (sorted[middle - 1] + sorted[middle]) / 2 : sorted[middle]
    }

    private struct SavedPin: Codable {
        var address: String
        var latitude: Double
        var longitude: Double
    }

    /// The business address's pin: the one kept, if it's for this address,
    /// else looked up once and kept. Nil for no address, or a failed lookup
    /// (tried again next time). Nothing is kept, and nil comes back, when
    /// `stillCurrent` says the data was erased or the business signed out
    /// during the lookup.
    @MainActor
    static func businessPin(address: String?, defaults: UserDefaults,
                            lookUp: (String) async -> AddressPin.Lookup,
                            stillCurrent: () -> Bool = { true }) async -> (latitude: Double, longitude: Double)? {
        let address = (address ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !address.isEmpty else { return nil }
        if let data = defaults.data(forKey: addressPinKey),
           let saved = try? JSONDecoder().decode(SavedPin.self, from: data), saved.address == address {
            return (saved.latitude, saved.longitude)
        }
        let lookup = await lookUp(address)
        guard stillCurrent(), case let .found(latitude, longitude) = lookup else { return nil }
        if let data = try? JSONEncoder().encode(SavedPin(address: address, latitude: latitude, longitude: longitude)) {
            defaults.set(data, forKey: addressPinKey)
        }
        return (latitude, longitude)
    }

    /// The phone's last known place, only if location is already allowed.
    /// Making a manager without asking for anything shows no prompt.
    @MainActor
    static func phoneLocation() -> CLLocationCoordinate2D? {
        let manager = CLLocationManager()
        switch manager.authorizationStatus {
        case .authorizedAlways, .authorizedWhenInUse: return manager.location?.coordinate
        default: return nil
        }
    }
}
