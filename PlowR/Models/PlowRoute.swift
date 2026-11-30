import Foundation
import SwiftData

@Model
final class PlowRoute {
    var id: UUID = UUID()
    var name: String = ""
    var operatorID: String = ""
    var createdAt: Date = Date()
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
