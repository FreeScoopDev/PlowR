import Foundation

/// What a business's crew zone should hold: worked out from its routes, the
/// catalog and the profile, and nothing else. Pure: the same input gives the
/// same records, in the same order, and nothing is saved or sent.
///
/// The one place that decides what crew can see. Money is left out by
/// construction: it isn't handed proposals, invoices, payments, contracts,
/// zones, expenses or the Service Log, and of what it is handed it never
/// reads a price, a tax rate, a logo, document settings or a client's money
/// and CRM fields. A client is read only for its ID and its business, and
/// otherwise only through `StopServices`, for the services a stop needs. `CrewProjectorTests` pins every owner type's field
/// names and checks that no amount in a store full of them comes out.
enum CrewProjector {
    /// Which routes are shared with crew. `CrewSync` passes the route's own
    /// `sharedWithCrew`; a nil rule shares every one.
    typealias RouteRule = (PlowRoute) -> Bool

    /// The owner records the zone should hold, in a stable order (by type,
    /// then name). Never a `CrewReceipt`: those are written as reports are
    /// imported and tracked apart (`CrewRecordType.projectedTypes`).
    /// - Parameters:
    ///   - operatorID: the business. Routes, services, clients and a profile
    ///     of any other business on the device are left out.
    ///   - routes: the routes; those `isShared` passes (all, when nil) are shared.
    ///   - clients: the clients whose stops are on them, for the services
    ///     each stop needs (`StopServices.expected`). A stop whose client
    ///     isn't here (deleted) keeps its own copies.
    ///   - catalog: the services. Shared: every active one, and any a shared
    ///     stop needs, each without its price.
    ///   - profile: the business's profile (`BusinessProfiles.current`).
    ///   - access: the plan; crew can start routes only on Pro.
    ///   - minimumAppVersion: the oldest PlowR that can run these routes.
    static func records(operatorID: String, routes: [PlowRoute], clients: [Client], catalog: [ServiceItem],
                        profile: BusinessProfile?, access: Access, minimumAppVersion: String,
                        isShared: RouteRule? = nil) -> [CrewRecord] {
        var clientsByID: [UUID: Client] = [:]
        for client in clients where client.operatorID == operatorID && clientsByID[client.id] == nil {
            clientsByID[client.id] = client
        }
        let ownProfile = profile?.operatorID == operatorID ? profile : nil

        var records = [business(operatorID: operatorID, profile: ownProfile, access: access,
                                minimumAppVersion: minimumAppVersion).record]
        var neededServiceIDs = Set<String>()
        for route in routes where route.operatorID == operatorID && (isShared?(route) ?? true) {
            records.append(CrewRoute(routeID: route.id.uuidString, name: route.name,
                                     createdAt: route.createdAt).record)
            for stop in route.sortedStops {
                let crewStop = self.stop(stop, routeID: route.id, client: clientsByID[stop.clientID])
                neededServiceIDs.formUnion(crewStop.expectedServiceIDs)
                records.append(crewStop.record)
            }
        }
        for item in catalog
        where item.operatorID == operatorID && (item.isActive || neededServiceIDs.contains(item.id.uuidString)) {
            records.append(service(item).record)
        }
        return sorted(records)
    }

    static func business(operatorID: String, profile: BusinessProfile?, access: Access,
                         minimumAppVersion: String) -> CrewBusiness {
        CrewBusiness(businessID: CrewBusiness.id(for: operatorID), companyName: profile?.companyName ?? "",
                     phone: profile?.phone ?? "",
                     crewActive: access.canShareWithCrew, minimumAppVersion: minimumAppVersion)
    }

    /// `stop` as crew see it: its own copies, and its services resolved.
    static func stop(_ stop: RouteStop, routeID: UUID, client: Client?) -> CrewStop {
        CrewStop(stopID: stop.id.uuidString, routeID: routeID.uuidString, order: stop.order,
                 clientID: stop.isCustomStop ? "" : stop.clientID.uuidString, propertyID: stop.propertyID,
                 name: stop.clientName, phone: stop.clientPhone, address: stop.clientAddress,
                 latitude: stop.latitude, longitude: stop.longitude, isCustomStop: stop.isCustomStop,
                 targetMinutes: stop.targetMinutes, stopNotes: stop.stopNotes, placeNotes: stop.placeNotes,
                 equipmentNotes: stop.equipmentNotes,
                 expectedServiceIDs: StopServices.expected(for: stop, client: stop.isCustomStop ? nil : client))
    }

    /// A catalog service by name: never `pricePerUnit`.
    static func service(_ item: ServiceItem) -> CrewService {
        CrewService(serviceID: item.id.uuidString, name: item.name, category: item.category,
                    unitType: item.unitType, unitLabel: item.unitLabel, isActive: item.isActive,
                    sortOrder: item.sortOrder)
    }

    /// By type (the business first), then by name.
    static func sorted(_ records: [CrewRecord]) -> [CrewRecord] {
        let rank = Dictionary(uniqueKeysWithValues: CrewRecordType.allCases.enumerated().map { ($1.rawValue, $0) })
        return records.sorted { a, b in
            let ra = rank[a.type] ?? Int.max, rb = rank[b.type] ?? Int.max
            return ra != rb ? ra < rb : a.name < b.name
        }
    }
}

/// What to send to bring the zone from the records last sent to the records
/// wanted now. Pure. A record that hasn't changed is in neither list.
///
/// Only the projector's types are compared (`CrewRecordType.projectedTypes`):
/// a `CrewReceipt` or a crew record among those sent is never deleted or
/// saved here, since the projector never wants one. Receipts are tracked
/// apart.
nonisolated struct CrewDiff: Equatable {
    /// New or changed records, in the order they were wanted.
    var saves: [CrewRecord]
    /// Names of records sent before and no longer wanted, sorted.
    var deletes: [String]

    var isEmpty: Bool { saves.isEmpty && deletes.isEmpty }

    init(saves: [CrewRecord] = [], deletes: [String] = []) {
        self.saves = saves
        self.deletes = deletes
    }

    init(sent: [CrewRecord], wanted: [CrewRecord]) {
        let types = CrewRecordType.projectedTypes
        var sentByName: [String: CrewRecord] = [:]
        for record in sent where types.contains(record.type) { sentByName[record.name] = record }
        let wantedNames = Set(wanted.map(\.name))
        saves = wanted.filter { types.contains($0.type) && sentByName[$0.name] != $0 }
        deletes = sentByName.keys.filter { !wantedNames.contains($0) }.sorted()
    }
}
