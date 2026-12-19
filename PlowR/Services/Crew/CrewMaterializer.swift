import Foundation
import SwiftData

/// Turns fetched crew records into the helper's copy: `CrewRoute` to
/// `PlowRoute`, `CrewStop` to `RouteStop`, `CrewService` to `ServiceItem`,
/// in the helper's own store (`CrewHelperStore`), and the `business` record
/// into the membership. Nothing here reaches iCloud: records in, changes to
/// the context and the membership out, so it is tested with a store in
/// memory.
///
/// - Upsert by ID: a second arrival of the same record changes the same row.
/// - A stop is the stop's copy for running it: `hasOwnServices` is always
///   on (there is no client here to follow), `propertyID` and `clientID`
///   are the owner's, and a run's fields (`actualMinutes`,
///   `completedServiceIDs`, `completedNotes`, `cantServiceReason`,
///   `cantServiceAt`) belong to this phone and are never touched.
/// - A service's price is always 0: the zone holds none, and none is kept.
/// - Every row's `operatorID` is `"crew:" + businessID`, which can never be
///   a Sign in with Apple ID, so no business can claim a helper's row.
/// - A stop that arrives before its route is held in the membership and
///   linked when the route arrives; until then it isn't in the store.
/// - A fetched deletion removes its row; a route takes its stops with it.
/// - A record of a higher format than this build knows isn't applied, and
///   the membership says so (`needsUpdate`).
/// - A `business` record with another business's ID leaves the copy alone.
/// - A fetch from nothing (`CrewMembership.startFullFetch`) replaces the
///   copy: once it finishes without error, `finishFullFetch` removes every
///   row it didn't bring. Until then nothing is removed for it.
@MainActor
struct CrewMaterializer {
    let context: ModelContext
    /// This build's version, kept with a skipped record so a later version
    /// knows to fetch it again.
    let appVersion: String

    static let operatorPrefix = "crew:"

    /// What a batch did, beyond the rows.
    struct Outcome: Equatable {
        /// A record of a higher format was skipped.
        var skippedNewerFormat = false
        /// The zone's `business` record is another business's: nothing applied.
        var otherBusiness = false
        /// The zone holds this business again after another's: what was held
        /// back is not sent again, so the copy needs a fetch from nothing.
        var businessReturned = false
    }

    static func operatorID(businessID: String) -> String { operatorPrefix + businessID }

    /// Applies one batch of a fetch: the records saved or changed, and the
    /// names of records deleted. Saves the context.
    @discardableResult
    func apply(saved records: [CrewRecord], deleted names: [String],
               to membership: inout CrewMembership) throws -> Outcome {
        var outcome = Outcome()
        let wasOtherBusiness = membership.otherBusinessSeen
        // Every record a fetch from nothing brings counts, applied or held
        // back: a row is removed at its end only if iCloud no longer has it.
        for record in records { note(record, in: &membership) }
        // The business first: whether this batch may touch the copy at all,
        // and whose rows these are.
        for record in records where record.type == CrewRecordType.business.rawValue {
            switch decode(CrewBusiness.self, record, &outcome) {
            case .some(let business):
                if !business.businessID.isEmpty, !membership.businessID.isEmpty,
                   business.businessID != membership.businessID {
                    membership.otherBusinessSeen = true
                } else {
                    membership.otherBusinessSeen = false
                    if membership.businessID.isEmpty, !business.businessID.isEmpty {
                        membership.businessID = business.businessID
                        try restamp(operatorID: Self.operatorID(businessID: business.businessID))
                    }
                    membership.companyName = business.companyName
                    membership.phone = business.phone
                    membership.crewActive = business.crewActive
                    membership.minimumAppVersion = business.minimumAppVersion
                }
            case .none:
                break
            }
        }
        outcome.businessReturned = wasOtherBusiness && !membership.otherBusinessSeen
        if membership.otherBusinessSeen {
            outcome.otherBusiness = true
            if outcome.skippedNewerFormat { membership.skippedNewerFormatOn = appVersion }
            return outcome
        }

        let operatorID = Self.operatorID(businessID: membership.businessID)
        var rows = try Rows(context)
        for record in records where record.type == CrewRecordType.service.rawValue {
            if let service = decode(CrewService.self, record, &outcome) { upsert(service, operatorID, &rows) }
        }
        for record in records where record.type == CrewRecordType.route.rawValue {
            if let route = decode(CrewRoute.self, record, &outcome) { upsert(route, operatorID, &rows) }
        }
        for record in records where record.type == CrewRecordType.stop.rawValue {
            if let stop = decode(CrewStop.self, record, &outcome) { place(stop, record, &rows, &membership) }
        }
        // Stops held for a route that is here now.
        for (name, held) in membership.heldStops.sorted(by: { $0.key < $1.key }) {
            guard let stop = try? CrewStop(record: held.record),
                  let routeID = UUID(uuidString: stop.routeID), rows.routes[routeID] != nil else { continue }
            membership.heldStops[name] = nil
            place(stop, held.record, &rows, &membership)
        }
        for name in deleted(names) {
            membership.fullFetch?.brought.remove(name)
            remove(name, &rows, &membership)
        }
        if outcome.skippedNewerFormat { membership.skippedNewerFormatOn = appVersion }
        try context.save()
        return outcome
    }

    /// A fetch from nothing finished without error: every route, stop, and
    /// service it didn't bring is removed, and it ends. Does nothing when
    /// none is in progress. Saves the context.
    func finishFullFetch(_ membership: inout CrewMembership) throws {
        guard let brought = membership.fullFetch?.brought else { return }
        if !membership.otherBusinessSeen {
            let rows = try Rows(context)
            for (id, route) in rows.routes where !brought.contains(CrewRecordType.route.name(id.uuidString)) {
                context.delete(route)
            }
            for (id, stop) in rows.stops where !brought.contains(CrewRecordType.stop.name(id.uuidString)) {
                context.delete(stop)
            }
            for (id, service) in rows.services where !brought.contains(CrewRecordType.service.name(id.uuidString)) {
                context.delete(service)
            }
            membership.heldStops = membership.heldStops.filter { brought.contains($0.key) }
        }
        membership.fullFetch = nil
        try context.save()
    }

    // MARK: Rows

    /// The helper's rows, by ID. The store holds one crew's copy, so it is
    /// read whole.
    private struct Rows {
        var routes: [UUID: PlowRoute] = [:]
        var stops: [UUID: RouteStop] = [:]
        var services: [UUID: ServiceItem] = [:]

        init(_ context: ModelContext) throws {
            for route in try context.fetch(FetchDescriptor<PlowRoute>()) { routes[route.id] = route }
            for stop in try context.fetch(FetchDescriptor<RouteStop>()) { stops[stop.id] = stop }
            for service in try context.fetch(FetchDescriptor<ServiceItem>()) { services[service.id] = service }
        }
    }

    private func upsert(_ crew: CrewService, _ operatorID: String, _ rows: inout Rows) {
        guard let id = UUID(uuidString: crew.serviceID) else { return }
        let item: ServiceItem
        if let existing = rows.services[id] {
            item = existing
        } else {
            item = ServiceItem(name: crew.name, category: crew.category, unitType: crew.unitType, pricePerUnit: 0,
                               operatorID: operatorID)
            item.id = id
            context.insert(item)
            rows.services[id] = item
        }
        item.name = crew.name
        item.category = crew.category
        item.unitType = crew.unitType
        item.unitLabel = crew.unitLabel
        item.isActive = crew.isActive
        item.sortOrder = crew.sortOrder
        item.pricePerUnit = 0
        item.operatorID = operatorID
    }

    private func upsert(_ crew: CrewRoute, _ operatorID: String, _ rows: inout Rows) {
        guard let id = UUID(uuidString: crew.routeID) else { return }
        let route: PlowRoute
        if let existing = rows.routes[id] {
            route = existing
        } else {
            route = PlowRoute(name: crew.name, operatorID: operatorID)
            route.id = id
            context.insert(route)
            rows.routes[id] = route
        }
        route.name = crew.name
        route.createdAt = crew.createdAt
        route.operatorID = operatorID
    }

    /// Upserts a stop onto its route, or holds it while its route isn't
    /// here (a row it already has is taken off any route until then).
    private func place(_ crew: CrewStop, _ record: CrewRecord, _ rows: inout Rows,
                       _ membership: inout CrewMembership) {
        guard let id = UUID(uuidString: crew.stopID) else { return }
        guard let routeID = UUID(uuidString: crew.routeID), let route = rows.routes[routeID] else {
            membership.heldStops[record.name] = CrewStoredRecord(record)
            rows.stops[id]?.route = nil
            return
        }
        membership.heldStops[record.name] = nil
        let stop: RouteStop
        if let existing = rows.stops[id] {
            stop = existing
        } else {
            stop = RouteStop(order: crew.order, customName: crew.name)
            stop.id = id
            context.insert(stop)
            rows.stops[id] = stop
        }
        stop.order = crew.order
        stop.clientName = crew.name
        stop.clientPhone = crew.phone
        stop.clientAddress = crew.address
        stop.latitude = crew.latitude
        stop.longitude = crew.longitude
        stop.isCustomStop = crew.isCustomStop
        stop.targetMinutes = crew.targetMinutes
        stop.stopNotes = crew.stopNotes
        stop.placeNotes = crew.placeNotes
        stop.equipmentNotes = crew.equipmentNotes
        stop.expectedServiceIDs = crew.expectedServiceIDs
        // Without it a stop's services would be asked of a client, and the
        // helper's store has none (StopServices.expected).
        stop.hasOwnServices = true
        stop.propertyID = crew.propertyID
        // A custom stop's is empty: the row keeps the ID it was made with.
        if let clientID = UUID(uuidString: crew.clientID) { stop.clientID = clientID }
        if stop.route !== route { stop.route = route }
    }

    private func remove(_ name: String, _ rows: inout Rows, _ membership: inout CrewMembership) {
        if let id = CrewRecordType.route.id(fromName: name).flatMap({ UUID(uuidString: $0) }),
           let route = rows.routes.removeValue(forKey: id) {
            for stop in route.stops ?? [] { rows.stops[stop.id] = nil }
            context.delete(route)
        } else if let id = CrewRecordType.stop.id(fromName: name).flatMap({ UUID(uuidString: $0) }) {
            membership.heldStops[name] = nil
            if let stop = rows.stops.removeValue(forKey: id) { context.delete(stop) }
        } else if let id = CrewRecordType.service.id(fromName: name).flatMap({ UUID(uuidString: $0) }),
                  let service = rows.services.removeValue(forKey: id) {
            context.delete(service)
        }
    }

    /// Only the names of the types the copy holds.
    private func deleted(_ names: [String]) -> [String] {
        names.filter { name in
            [CrewRecordType.route, .stop, .service].contains { $0.id(fromName: name) != nil }
        }
    }

    private func restamp(operatorID: String) throws {
        for route in try context.fetch(FetchDescriptor<PlowRoute>()) { route.operatorID = operatorID }
        for service in try context.fetch(FetchDescriptor<ServiceItem>()) { service.operatorID = operatorID }
    }

    /// A record a fetch from nothing has brought, applied or not: a skipped
    /// record keeps the row an earlier format made.
    private func note(_ record: CrewRecord, in membership: inout CrewMembership) {
        membership.fullFetch?.brought.insert(record.name)
    }

    /// The typed value, or nil: a later format is noted, and a record that
    /// can't be read (no ID) is left out.
    private func decode<Value: CrewRecordValue>(_ type: Value.Type, _ record: CrewRecord,
                                                _ outcome: inout Outcome) -> Value? {
        do {
            return try Value(record: record)
        } catch CrewDecodeError.needsNewerPlowR {
            outcome.skippedNewerFormat = true
            return nil
        } catch {
            return nil
        }
    }
}
