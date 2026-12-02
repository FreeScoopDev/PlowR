import Foundation
import SwiftData

/// Optimize Order on a route's page: one run of `RouteOptimizer.drivingOrder`
/// over the route's stops, written to their `order` only if the run finished,
/// wasn't cancelled and the stops are as they were when it began. The page
/// gives it MapKit's drive times, each leg cut off at
/// `RouteOptimizer.legTimeout`; a test gives it a fake.
enum RouteOptimizeRun {
    enum Outcome: Equatable {
        /// The stops were reordered: Undo puts `before` back
        /// (UndoCenter.optimized). `note` says when legs were estimated.
        case reordered(before: StopOrderSnapshot, note: String?)
        /// Cancel was tapped or the page went away: nothing changed.
        case cancelled
        /// The stops changed while it ran: nothing changed.
        case stopsChanged
        /// Fewer than two stops with a pin: nothing to order.
        case nothingToOrder
    }

    static func run(_ route: PlowRoute, travelTime: @escaping RouteOptimizer.TravelTimeProvider) async -> Outcome {
        let stops = route.sortedStops
        let before = snapshot(of: stops)
        let waypoints = stops.map { RouteOptimizer.Waypoint(latitude: $0.latitude, longitude: $0.longitude) }
        guard waypoints.filter(\.hasGPS).count >= 2 else { return .nothingToOrder }

        // drivingOrder throws when the task is cancelled: no order at all.
        guard let result = try? await RouteOptimizer.drivingOrder(of: waypoints, travelTime: travelTime),
              !Task.isCancelled else { return .cancelled }
        guard route.modelContext != nil, !route.isDeleted, snapshot(of: route.sortedStops) == before else {
            return .stopsChanged
        }

        let order = StopOrderSnapshot(stops)
        for (newOrder, origIdx) in result.order.enumerated() {
            stops[origIdx].order = newOrder
        }
        return .reordered(before: order,
                          note: RouteOptimizer.estimateNote(estimatedLegs: result.estimatedLegs, legs: result.legs))
    }

    /// The stops by ID, as they stand, for RouteOptimizer.stopSnapshot.
    private static func snapshot(of stops: [RouteStop]) -> [UUID: RouteOptimizer.StopPlace] {
        RouteOptimizer.stopSnapshot(stops.map {
            (id: $0.id, place: RouteOptimizer.StopPlace(order: $0.order, latitude: $0.latitude, longitude: $0.longitude))
        })
    }
}
