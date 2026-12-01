import Foundation
import SwiftData

/// Explore with sample data: a new business with nothing yet can fill PlowR
/// with six made-up clients and what a few weeks of work leaves behind (a
/// route, today's and coming visits, invoices in each state, a quote, jobs
/// and texts), look around, then remove it all with Clear Sample Data.
///
/// Nothing on a model says "sample" (no CloudKit schema change): a sample
/// client is one tagged `tag`, which the user can see, search and take off
/// (then the client is theirs and Clear leaves it). Everything else made
/// here hangs off a sample client and goes with it, through the same
/// `ClientRemoval.delete` a client delete uses. The route is found by the
/// ID kept in preferences on this device, or by its name, and goes only
/// while every stop on it is a sample client's.
///
/// No business profile, services or settings are made: the business's own
/// catalog names the lines, and with none they read "Service visit".
/// Sample clients and the route count toward the free plan like any others
/// (Access is unchanged). The same seed fills the Debug demo business
/// (`DemoLaunch`), untagged, with its own lines.
enum SampleData {
    /// The tag every sample client carries.
    static let tag = "Sample"
    static let routeName = "Monday North Side"
    /// A line's name when the business has no services in its catalog.
    static let fallbackLine = Line(name: "Service visit", price: 60, serviceID: "")

    /// Invented names, streets and 555-01xx phones in Claremont, NH (this
    /// repo is public, and the demo's shots go on the App Store); the pins
    /// are real but rounded to about 100 m, so no address is a real household's.
    static let clients: [(name: String, phone: String, address: String, lat: Double, lon: Double)] = [
        ("Dana Whitfield", "603-555-0101", "231 Orchard Ln, Claremont, NH 03743", 43.378, -72.344),
        ("Marcus Hale", "603-555-0102", "55 Birchwood Way, Claremont, NH 03743", 43.376, -72.349),
        ("Ellen Park", "603-555-0103", "7 Alder Ct, Claremont, NH 03743", 43.376, -72.346),
        ("Sam Ortega", "603-555-0104", "88 Larkspur Rd, Claremont, NH 03743", 43.374, -72.348),
        ("Tom Brewer", "603-555-0105", "14 Cedar Hollow Dr, Claremont, NH 03743", 43.377, -72.345),
        ("Pat Calloway", "603-555-0106", "12 Meadowview Ave, Claremont, NH 03743", 43.373, -72.342)
    ]

    /// A service on the sample invoices, quote and jobs.
    struct Line: Equatable {
        var name: String
        var price: Double
        var serviceID: String
    }

    /// The one test of "sample": the client carries the Sample tag. Overdue
    /// and follow-up reminders skip such clients.
    static func isSample(_ client: Client) -> Bool {
        client.tags.contains(tag)
    }

    /// Offered on Get Started only to a business with no clients and no routes.
    static func isOffered(clientCount: Int, routeCount: Int) -> Bool {
        clientCount == 0 && routeCount == 0
    }

    /// What Home's card and Settings' Clear ask before clearing.
    static let clearMessage = "Remove the sample clients and everything made for them? "
        + "Anything you added for a sample client, like a visit or a job, goes with them. "
        + "A sample client you took the Sample tag off is yours and stays."

    // MARK: - Adding

    /// Adds the sample data for `operatorID`, once: nothing when the
    /// business already has a client or a route (so never twice). Returns
    /// whether it added.
    @MainActor @discardableResult
    static func add(operatorID: String, in context: ModelContext, now: Date = .now,
                    defaults: UserDefaults = .standard) -> Bool {
        guard !operatorID.isEmpty,
              isOffered(clientCount: count(Client.self, operatorID: operatorID, in: context),
                        routeCount: count(PlowRoute.self, operatorID: operatorID, in: context)) else { return false }
        let route = seed(in: context, operatorID: operatorID, now: now,
                         lines: lines(operatorID: operatorID, in: context), tag: tag)
        defaults.set(route.id.uuidString, forKey: routeKey(operatorID))
        do {
            try context.save()
        } catch {
            context.rollback()
            defaults.removeObject(forKey: routeKey(operatorID))
            return false
        }
        return true
    }

    /// The business's own services, first two active ones in catalog order,
    /// or "Service visit".
    @MainActor
    static func lines(operatorID: String, in context: ModelContext) -> [Line] {
        let services = (try? context.fetch(FetchDescriptor<ServiceItem>(
            predicate: #Predicate { $0.operatorID == operatorID && $0.isActive },
            sortBy: [SortDescriptor(\.sortOrder)]))) ?? []
        let lines = services.prefix(2).map {
            Line(name: $0.name, price: $0.pricePerUnit > 0 ? $0.pricePerUnit : fallbackLine.price,
                 serviceID: $0.id.uuidString)
        }
        return lines.isEmpty ? [fallbackLine] : Array(lines)
    }

    /// The records themselves, unsaved. Each client gets `tag` when given
    /// (the demo business's aren't tagged). Returns the route.
    @MainActor @discardableResult
    static func seed(in context: ModelContext, operatorID: String, now: Date, lines: [Line],
                     tag: String?) -> PlowRoute {
        let lines = lines.isEmpty ? [fallbackLine] : lines
        let calendar = Calendar.current
        let day: (Int) -> Date = { calendar.date(byAdding: .day, value: $0, to: now) ?? now }
        let at: (Int, Int) -> Date = { hour, minute in
            calendar.date(bySettingHour: hour, minute: minute, second: 0, of: now) ?? now
        }

        let clients = Self.clients.map { name, phone, address, lat, lon in
            let client = Client(name: name, phone: phone, address: address, operatorID: operatorID)
            client.latitude = lat
            client.longitude = lon
            client.customerSince = day(-200)
            if let tag { client.tags = [tag] }
            context.insert(client)
            return client
        }

        let route = PlowRoute(name: routeName, operatorID: operatorID)
        context.insert(route)
        route.stops = clients.prefix(5).enumerated().map { RouteStop(order: $0.offset, client: $0.element) }

        for (client, time) in zip(clients.suffix(2), [(9, 0), (13, 30)]) {
            let visit = ScheduledVisit(operatorID: operatorID, clientID: client.id.uuidString, clientName: client.name,
                                       clientAddress: client.address, scheduledDate: at(time.0, time.1))
            visit.estimatedMinutes = 45
            context.insert(visit)
        }
        let coming = ScheduledVisit(operatorID: operatorID, clientID: clients[0].id.uuidString,
                                    clientName: clients[0].name, clientAddress: clients[0].address,
                                    scheduledDate: day(2))
        context.insert(coming)

        // Flat lines: a flat line's total is its price, so the first line
        // carries `visits` visits' worth.
        func items(_ visits: Double, _ withSecond: Bool) -> [ProposalLineItem] {
            let used = withSecond ? lines : [lines[0]]
            return used.enumerated().map { index, line in
                let item = ProposalLineItem(serviceName: line.name, zoneLabel: "", quantity: 1, unitType: "flat",
                                            unitPrice: index == 0 ? line.price * visits : line.price,
                                            sortOrder: index)
                context.insert(item)
                return item
            }
        }
        func invoice(_ client: Client, visits: Double, created: Int, withSecond: Bool = false) -> Proposal {
            let document = Proposal(operatorID: operatorID, client: client)
            document.invoiceNumber = InvoiceNumbering.next(operatorID: operatorID, in: context)
            document.createdAt = day(created)
            document.lineItems = items(visits, withSecond)
            context.insert(document)
            return document
        }
        let overdue = invoice(clients[1], visits: 4, created: -45)
        overdue.invoiceSentAt = day(-45)
        overdue.invoiceDueDate = day(-15)
        let owed = invoice(clients[2], visits: 3, created: -6)
        owed.invoiceSentAt = day(-6)
        owed.invoiceDueDate = day(24)
        let paid = invoice(clients[3], visits: 5, created: -20)
        paid.invoiceSentAt = day(-20)
        paid.invoiceDueDate = day(10)
        Payments.record(paid.total, method: "Check", receivedAt: day(-3), on: paid, in: context, now: now)
        _ = invoice(clients[4], visits: 1, created: -1, withSecond: true)       // a draft
        let quote = Proposal(operatorID: operatorID, client: clients[5])
        quote.lineItems = items(10, false)
        context.insert(quote)

        // A few weeks of finished route work and texts, so a client's page,
        // Timeline and All Work have something in them.
        let routeStops = Dictionary((route.stops ?? []).map { ($0.clientID.uuidString, $0) },
                                    uniquingKeysWith: { first, _ in first })
        for (clientIndex, client) in clients.enumerated() {
            let daysBack = [3, 10, 17, 24].prefix(clientIndex == 5 ? 2 : 4)
            for (visitIndex, back) in daysBack.enumerated() {
                let key = "sample:\(client.id.uuidString):\(back)"
                let record = ServiceRecord(operatorID: operatorID, sourceKey: key, source: .route)
                record.clientID = client.id.uuidString
                record.propertyID = client.id.uuidString
                record.clientName = client.name
                record.propertyAddress = client.address
                let start = calendar.date(bySettingHour: 8 + clientIndex, minute: 10, second: 0, of: day(-back)) ?? day(-back)
                let minutes = Double(24 + (clientIndex * 3 + visitIndex * 5) % 17)
                record.startedAt = start
                record.arrivedAt = start
                record.performedAt = start.addingTimeInterval(minutes * 60)
                record.leftAt = record.performedAt
                record.minutes = minutes
                // Only a client on the route has route work; the sixth is off it.
                let stop = routeStops[client.id.uuidString]
                record.routeName = stop == nil ? "" : route.name
                record.routeID = stop == nil ? "" : route.id.uuidString
                record.stopID = stop?.id.uuidString ?? ""
                record.lines = (visitIndex % 2 == 0 ? lines : [lines[0]]).map {
                    ServiceRecord.Line(serviceID: $0.serviceID, name: $0.name, unitType: "flat", price: $0.price)
                }
                context.insert(record)
                client.totalVisits += 1
                client.totalServiceMinutes += minutes
                if client.lastServiceDate == nil { client.lastServiceDate = record.performedAt }
            }
        }
        // Texts read from the records they're about, so they stay true
        // whatever the day.
        let first: (Client) -> String = { $0.name.split(separator: " ").first.map(String.init) ?? $0.name }
        let dueDay = (owed.invoiceDueDate ?? day(24)).formatted(.dateTime.month(.abbreviated).day())
        let heading = calendar.date(bySettingHour: 8, minute: 0, second: 0, of: day(-3)) ?? day(-3)
        let texts: [(Client, String, Date)] = [
            (clients[2], "Hi \(first(clients[2])), your invoice \(owed.invoiceNumber) is due \(dueDay). Thanks!", day(-2)),
            (clients[1], "Hi \(first(clients[1])), a friendly reminder that \(overdue.invoiceNumber) is past due.", day(-2)),
            (clients[0], "Hi \(first(clients[0])), we're on our way. See you in about 10 minutes.", heading)
        ]
        for (client, body, sentAt) in texts {
            let text = SentText(clientID: client.id.uuidString, kind: TextLog.Kind.text.rawValue, body: body,
                                sentAt: sentAt)
            text.operatorID = operatorID
            text.clientName = client.name
            context.insert(text)
        }
        return route
    }

    // MARK: - Clearing

    /// `operatorID`'s clients still tagged Sample.
    @MainActor
    static func sampleClients(operatorID: String, in context: ModelContext) -> [Client] {
        let mine = (try? context.fetch(FetchDescriptor<Client>(predicate: #Predicate { $0.operatorID == operatorID }))) ?? []
        return mine.filter { isSample($0) }
    }

    /// Clear Sample Data: every client still tagged Sample, with everything
    /// of theirs (`ClientRemoval.delete`, records not kept: a visit or a job
    /// the user added for one goes too), and the sample route while every
    /// stop left on it is a sample client's. A client whose tag was taken
    /// off stays, and so do their records. Never gated by the plan.
    @MainActor @discardableResult
    static func clear(operatorID: String, in context: ModelContext, now: Date = .now,
                      defaults: UserDefaults = .standard) -> Bool {
        let samples = sampleClients(operatorID: operatorID, in: context)
        let sampleIDs = Set(samples.map(\.id))
        let recorded = defaults.string(forKey: routeKey(operatorID))
        let routes = (try? context.fetch(FetchDescriptor<PlowRoute>(predicate: #Predicate { $0.operatorID == operatorID }))) ?? []
        let sampleRoutes = routes.filter { route in
            let stops = route.stops ?? []
            let onlySampleStops = stops.allSatisfy { sampleIDs.contains($0.clientID) }
            // By name only when it still has sample stops: an empty route
            // of the same name may be the business's own.
            return onlySampleStops && (route.id.uuidString == recorded || (route.name == routeName && !stops.isEmpty))
        }
        for client in samples {
            ClientRemoval.delete(client, keepingRecords: false, in: context, now: now, saving: false)
        }
        for route in sampleRoutes { context.delete(route) }
        do {
            try context.save()
        } catch {
            context.rollback()
            return false
        }
        defaults.removeObject(forKey: routeKey(operatorID))
        return true
    }

    /// Where this device keeps the sample route's ID (standard preferences,
    /// which Delete Account & Data removes whole).
    static func routeKey(_ operatorID: String) -> String { "sampleRoute.\(operatorID)" }

    @MainActor
    private static func count(_ type: Client.Type, operatorID: String, in context: ModelContext) -> Int {
        (try? context.fetchCount(FetchDescriptor<Client>(predicate: #Predicate { $0.operatorID == operatorID }))) ?? 0
    }

    @MainActor
    private static func count(_ type: PlowRoute.Type, operatorID: String, in context: ModelContext) -> Int {
        (try? context.fetchCount(FetchDescriptor<PlowRoute>(predicate: #Predicate { $0.operatorID == operatorID }))) ?? 0
    }
}
