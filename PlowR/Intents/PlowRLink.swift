import Foundation

/// PlowR's own links (`plowr://`). Compiled into the app and the widget
/// extension, so what the widgets open and what the app handles can't drift
/// apart.
nonisolated enum PlowRLink: Equatable {
    /// The route in progress.
    case activeRoute
    /// A visit (`plowr://visit/<id>`): every calendar event carries one
    /// (VisitCalendar), and the app opens the visit from it.
    case visit(UUID)

    static let scheme = "plowr"

    var url: URL? {
        var components = URLComponents()
        components.scheme = Self.scheme
        switch self {
        case .activeRoute:
            components.host = "activeRoute"
        case .visit(let id):
            components.host = "visit"
            components.path = "/" + id.uuidString
        }
        return components.url
    }

    init?(_ url: URL) {
        guard url.scheme == Self.scheme else { return nil }
        switch url.host {
        case "activeRoute":
            self = .activeRoute
        case "visit":
            let parts = url.pathComponents.filter { $0 != "/" }
            guard parts.count == 1, let id = UUID(uuidString: parts[0]) else { return nil }
            self = .visit(id)
        default:
            return nil
        }
    }
}
