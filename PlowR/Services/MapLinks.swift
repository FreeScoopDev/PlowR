import Foundation
import UIKit

/// Where a drive or a call goes, and the links that open it. One place for the
/// route screen's Navigate and the client page's Directions, so both offer the
/// same apps and build the same links. Pure logic, except `installed`, `open`
/// and `canPlaceCalls`, which ask the system.
nonisolated enum MapLinks {
    /// A place to drive to: its pin when it has one, else its address.
    struct Destination: Equatable {
        var latitude: Double
        var longitude: Double
        var address: String

        var hasPin: Bool { AddressPin.exists(latitude: latitude, longitude: longitude) }
        /// The address without the spaces around it; only spaces is no address.
        var typedAddress: String { address.trimmingCharacters(in: .whitespacesAndNewlines) }
        /// Something to drive to: a pin, or an address with text in it.
        var isReachable: Bool { hasPin || !typedAddress.isEmpty }
    }

    /// Raw values are kept in preferences (`rememberedAppKey`): don't rename.
    enum App: String, CaseIterable {
        case appleMaps, googleMaps, waze

        var title: String {
            switch self {
            case .appleMaps: "Apple Maps"
            case .googleMaps: "Google Maps"
            case .waze: "Waze"
            }
        }

        /// The scheme to ask `canOpenURL` about; Apple Maps is always there.
        /// Each must be in `LSApplicationQueriesSchemes` (Info.plist).
        var probeScheme: String? {
            switch self {
            case .appleMaps: nil
            case .googleMaps: "comgooglemaps://"
            case .waze: "waze://"
            }
        }
    }

    /// What a query value may leave unencoded: `.urlQueryAllowed` keeps `&`,
    /// `=` and `+`, so "Smith & Sons, 5 Elm St" ended the address at "Smith ".
    private static let queryValueAllowed = CharacterSet.urlQueryAllowed.subtracting(CharacterSet(charactersIn: "&=+"))

    /// Driving directions in `app`, or nil when it can't be told where to go
    /// (no pin and no address, or Waze with no pin).
    static func url(for app: App, to place: Destination) -> URL? {
        guard place.isReachable else { return nil }
        switch app {
        case .appleMaps:
            if place.hasPin {
                return URL(string: "maps://?daddr=\(place.latitude),\(place.longitude)&dirflg=d")
            }
            let address = place.typedAddress.addingPercentEncoding(withAllowedCharacters: queryValueAllowed) ?? ""
            return URL(string: "maps://?daddr=\(address)")
        case .googleMaps:
            if place.hasPin {
                return URL(string: "comgooglemaps://?daddr=\(place.latitude),\(place.longitude)&directionsmode=driving")
            }
            // Encoded as for Apple Maps. The route screen used to leave "&"
            // and "#" as they were here, so "Smith & Sons, 5 Elm St" reached
            // Google Maps as "Smith " and "Unit #4" lost everything after it.
            let address = place.typedAddress.addingPercentEncoding(withAllowedCharacters: queryValueAllowed) ?? ""
            return URL(string: "comgooglemaps://?daddr=\(address)")
        case .waze:
            guard place.hasPin else { return nil }
            return URL(string: "waze://?ll=\(place.latitude),\(place.longitude)&navigate=yes")
        }
    }

    /// The apps to offer: Apple Maps always (when there is anywhere to go),
    /// Google Maps and Waze when `isInstalled` says so for their scheme. Waze
    /// takes a pin only, so a place with just an address isn't offered it.
    static func apps(for place: Destination, isInstalled: (String) -> Bool) -> [App] {
        guard place.isReachable else { return [] }
        return App.allCases.filter { app in
            guard url(for: app, to: place) != nil else { return false }
            guard let scheme = app.probeScheme else { return true }
            return isInstalled(scheme)
        }
    }

    /// `apps(for:isInstalled:)` asked of this device.
    @MainActor
    static func installedApps(for place: Destination) -> [App] {
        apps(for: place) { scheme in
            URL(string: scheme).map { UIApplication.shared.canOpenURL($0) } ?? false
        }
    }

    // MARK: - The route screen's remembered app

    /// Standard preferences: the app last picked in the route screen's
    /// "Open in Maps" dialog, used from then on (Navigate, Next Up).
    static let rememberedAppKey = "routeNavigationApp"

    /// What the route screen's Navigate does.
    enum NavigationChoice: Equatable {
        case open(App)
        /// Show "Open in Maps"; what's picked there is remembered.
        case ask
    }

    /// With one app (or none) to offer, Apple Maps opens, as it always did;
    /// otherwise the remembered app, while it's still offered for this place
    /// (installed, and able to take it: Waze needs a pin); otherwise ask.
    /// `choosing`: Navigate's long-press "Choose Map App…" asks whatever is
    /// remembered.
    static func navigationChoice(offered: [App], remembered: String?, choosing: Bool = false) -> NavigationChoice {
        if offered.count <= 1 { return .open(offered.first ?? .appleMaps) }
        if !choosing, let app = remembered.flatMap({ App(rawValue: $0) }), offered.contains(app) { return .open(app) }
        return .ask
    }

    @MainActor
    static func open(_ app: App, to place: Destination) {
        if let url = url(for: app, to: place) { UIApplication.shared.open(url) }
    }

    // MARK: - Calls

    /// The link that places a call to `phone`, nil when it holds no number.
    /// The one place a number is turned into a call, for every Call button.
    static func callLink(_ phone: String) -> URL? {
        let number = dialable(phone)
        return number.isEmpty ? nil : URL(string: "tel:\(number)")
    }

    /// A Messages link to the number, or nil when it has nothing to dial.
    static func textLink(_ phone: String) -> URL? {
        let number = dialable(phone)
        return number.isEmpty ? nil : URL(string: "sms:\(number)")
    }

    /// What to dial for a number as someone typed it: its digits (0 to 9
    /// only), with a leading "+" kept so a number from abroad still reaches
    /// its country. It starts at the first digit or "+", so "Cell: 555-0100"
    /// dials, and stops at the first letter, ";", "," or "#" after that: an
    /// extension ("555-010-0123 ext. 45") used to be dialed as part of the
    /// number, which rang nobody.
    static func dialable(_ phone: String) -> String {
        let isDigit: (Character) -> Bool = { $0.isASCII && $0.isNumber }
        let stops: Set<Character> = [";", ",", "#"]
        let start = phone.drop { !(isDigit($0) || $0 == "+") }
        let main = start.prefix { !($0.isLetter || stops.contains($0)) }
        let digits = main.filter(isDigit)
        if digits.isEmpty { return "" }
        return (start.hasPrefix("+") ? "+" : "") + digits
    }

    /// Whether to show Call: a number to dial, and a device that can place a
    /// call. `canOpenTel` is the system's answer for `tel:`.
    static func canCall(phone: String, isMac: Bool, canOpenTel: Bool) -> Bool {
        !isMac && canOpenTel && callLink(phone) != nil
    }

    /// `canCall` asked of this device (a Mac, or an iPad without calling, says no).
    @MainActor
    static func canCall(phone: String) -> Bool {
        let tel = URL(string: "tel:0").map { UIApplication.shared.canOpenURL($0) } ?? false
        return canCall(phone: phone, isMac: OnMac.isMac, canOpenTel: tel)
    }
}
