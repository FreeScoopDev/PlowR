import Foundation
import SwiftData
import SwiftUI

/// Edit Route's sheet (EditRouteView): the stops' order is the sheet's own
/// until Save. It used to be written onto the saved stops as they were
/// dragged, so Cancel left the route reordered, and Save deleted every stop
/// missing from the sheet's list, including one another device added
/// while it was open.
@MainActor
enum RouteEdit {
    /// What the sheet opened with, taken once when it opens and kept (the
    /// view holds it in `@State`). Taken again on a re-render, after iCloud
    /// changed the route, it would no longer match the sheet's list: Save
    /// would delete a stop added elsewhere and put back one deleted elsewhere.
    struct Opened: Equatable {
        /// Every stop the route had.
        let ids: Set<UUID>
        let name: String
        /// The stops' IDs in their order.
        let order: [UUID]

        init(_ route: PlowRoute) {
            let sorted = route.sortedStops
            ids = Set((route.stops ?? []).map(\.id))
            name = route.name
            order = sorted.map(\.id)
        }
    }

    /// A drag in the sheet: the list's order only, nothing saved.
    static func move(_ stops: inout [RouteStop], from source: IndexSet, to destination: Int) {
        stops.move(fromOffsets: source, toOffset: destination)
    }

    /// Whether the sheet differs from the route it opened with: its name,
    /// or which stops in which order.
    static func hasChanges(name: String, stops: [RouteStop], openedName: String, openedOrder: [UUID]) -> Bool {
        name != openedName || stops.map(\.id) != openedOrder
    }

    static func hasChanges(name: String, stops: [RouteStop], opened: Opened) -> Bool {
        hasChanges(name: name, stops: stops, openedName: opened.name, openedOrder: opened.order)
    }

    /// Save: the name, and the stops as the sheet has them. Deleted are only
    /// the stops the user removed here (there when it opened, not kept);
    /// a stop added on another device meanwhile is kept, after the others,
    /// and one deleted on another device meanwhile is skipped, not written
    /// to or put back.
    static func save(_ route: PlowRoute, name: String, stops edited: [RouteStop], opened: Opened,
                     in context: ModelContext) {
        route.name = name
        let live = route.sortedStops.filter { !$0.isDeleted }
        let liveIDs = Set(live.map(\.id))
        let keptIDs = Set(edited.map(\.id))

        for stop in live where opened.ids.contains(stop.id) && !keptIDs.contains(stop.id) {
            context.delete(stop)
        }

        var final: [RouteStop] = []
        for stop in edited where !stop.isDeleted {
            if opened.ids.contains(stop.id) {
                guard liveIDs.contains(stop.id) else { continue }   // gone behind the sheet
            } else {
                context.insert(stop)
            }
            final.append(stop)
        }
        final += live.filter { !opened.ids.contains($0.id) && !keptIDs.contains($0.id) }

        for (index, stop) in final.enumerated() where stop.order != index { stop.order = index }
        route.stops = final
    }
}
