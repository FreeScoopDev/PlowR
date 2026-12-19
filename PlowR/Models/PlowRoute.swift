import Foundation
import SwiftData

@Model
final class PlowRoute {
    var id: UUID = UUID()
    var name: String = ""
    var operatorID: String = ""
    var createdAt: Date = Date()
    /// Whether crew see this route (`CrewSync` passes it to `CrewProjector`).
    /// On for new routes and for every route made before the field existed.
    /// Nothing reads it while crew sharing is unavailable (`CrewFeature`).
    var sharedWithCrew: Bool = true
    @Relationship(deleteRule: .cascade, inverse: \RouteStop.route) var stops: [RouteStop]?

    /// By `order`, then by ID: two devices that each added a stop can give
    /// two the same `order`, and without the tie-break they swapped places
    /// between renders.
    var sortedStops: [RouteStop] {
        (stops ?? []).sorted {
            $0.order != $1.order ? $0.order < $1.order : $0.id.uuidString < $1.id.uuidString
        }
    }

    init(name: String, operatorID: String) {
        self.name = name
        self.operatorID = operatorID
    }
}
