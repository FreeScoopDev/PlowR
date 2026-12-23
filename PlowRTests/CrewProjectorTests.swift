import Foundation
import SwiftData
import Testing
@testable import PlowR

/// What a business shares with its crew (`CrewProjector`), and above all
/// what it never does: money.
@MainActor
struct CrewProjectorTests {
    let container: ModelContainer
    let context: ModelContext
    let pro = Access(plan: .pro, clientCount: 3)

    init() throws {
        container = try ModelContainer(for: Schema(PlowRApp.models),
                                       configurations: ModelConfiguration(isStoredInMemoryOnly: true,
                                                                          cloudKitDatabase: .none))
        container.mainContext.autosaveEnabled = false   // see ActiveRouteStoreTests.Harness
        context = container.mainContext
    }

    // MARK: Helpers

    @discardableResult
    private func service(_ name: String, price: Double, active: Bool = true, order: Int = 0) -> ServiceItem {
        let item = ServiceItem(name: name, category: "lawn", unitType: "flat", pricePerUnit: price,
                               operatorID: "op", sortOrder: order)
        item.isActive = active
        context.insert(item)
        return item
    }

    private func client(_ name: String, services: [ServiceItem] = []) -> Client {
        let client = Client(name: name, phone: "603-555-0101", address: "\(name) Road", operatorID: "op")
        client.expectedServiceIDs = services.map(\.id.uuidString)
        context.insert(client)
        return client
    }

    private func route(_ name: String, stops: [RouteStop], createdAt: Date = Date(timeIntervalSince1970: 1_000)) -> PlowRoute {
        let route = PlowRoute(name: name, operatorID: "op")
        route.createdAt = createdAt
        context.insert(route)
        for stop in stops {
            context.insert(stop)
            stop.route = route
        }
        return route
    }

    private func project(_ routes: [PlowRoute], clients: [Client], catalog: [ServiceItem],
                         profile: BusinessProfile? = nil, access: Access? = nil,
                         isShared: CrewProjector.RouteRule? = nil) -> [CrewRecord] {
        CrewProjector.records(operatorID: "op", routes: routes, clients: clients, catalog: catalog, profile: profile,
                              access: access ?? pro, minimumAppVersion: "2.2.0", isShared: isShared)
    }

    private func ofType(_ type: CrewRecordType, _ records: [CrewRecord]) -> [CrewRecord] {
        records.filter { $0.type == type.rawValue }
    }

    private func stops(_ records: [CrewRecord]) throws -> [CrewStop] {
        try ofType(.stop, records).map { try CrewStop(record: $0) }
    }

    private func business(_ records: [CrewRecord]) throws -> CrewBusiness {
        let record = try #require(ofType(.business, records).first)
        return try CrewBusiness(record: record)
    }

    /// The rule `CrewSync` passes: the route's own Shared with Crew.
    @Test func aRouteSwitchedOffIsLeftOutWithItsStops() throws {
        let pat = client("Pat")
        let shared = route("Monday", stops: [RouteStop(order: 0, client: pat)])
        let kept = route("Private", stops: [RouteStop(order: 0, client: pat), RouteStop(order: 1, customName: "Depot")])
        kept.sharedWithCrew = false
        let records = project([shared, kept], clients: [pat], catalog: [], isShared: { $0.sharedWithCrew })
        #expect(ofType(.route, records).map(\.name) == [CrewRecordType.route.name(shared.id.uuidString)])
        #expect(try stops(records).map(\.routeID) == [shared.id.uuidString])
    }

    // MARK: The money allowlist

    /// Every field name the projector may write, per owner type. Adding one
    /// fails this test until it's added here on purpose, after asking: can a
    /// crew member see money through it?
    static let allowedFields: [String: Set<String>] = [
        "CrewBusiness": ["format", "businessID", "companyName", "phone", "crewActive", "minimumAppVersion"],
        "CrewRoute": ["format", "routeID", "name", "createdAt"],
        "CrewStop": ["format", "stopID", "routeID", "order", "clientID", "propertyID", "name", "phone",
                     "address", "latitude", "longitude", "isCustomStop", "targetMinutes", "stopNotes",
                     "placeNotes", "equipmentNotes", "expectedServiceIDs"],
        "CrewService": ["format", "serviceID", "name", "category", "unitType", "unitLabel", "isActive",
                        "sortOrder"],
        "CrewReceipt": ["format", "reportID", "importedAt", "serviceRecordID", "problem", "revision"]
    ]

    @Test func everyOwnerRecordWritesExactlyItsAllowedFields() throws {
        let mowing = service("Mowing", price: 45)
        let pat = client("Pat", services: [mowing])
        let shared = route("Monday", stops: [RouteStop(order: 0, client: pat),
                                             RouteStop(order: 1, customName: "Church lot")])
        let profile = BusinessProfile(operatorID: "op")
        context.insert(profile)
        var records = project([shared], clients: [pat], catalog: [mowing], profile: profile)
        records.append(CrewReceipt(reportID: "report-a-b", importedAt: Date(), serviceRecordID: "x").record)

        let ownerTypes = Set(CrewRecordType.ownerTypes.map(\.rawValue))
        let pinnedTypes = Set(Self.allowedFields.keys)
        #expect(ownerTypes == pinnedTypes)
        for type in CrewRecordType.ownerTypes {
            let ofThisType = ofType(type, records)
            #expect(!ofThisType.isEmpty, "no \(type.rawValue) projected")
            let allowed = Self.allowedFields[type.rawValue] ?? []
            for record in ofThisType {
                let written = Set(record.fields.keys)
                #expect(written == allowed, "\(type.rawValue) wrote \(written.symmetricDifference(allowed))")
            }
        }
    }

    @Test func noAmountInAStoreFullOfMoneyIsProjected() throws {
        // Distinctive amounts, none whole, so none can match a count or an order.
        let amounts: [Double] = [137.43, 58.19, 2468.13, 311.57, 19.29, 6.35, 287.61, 7.77, 12.45,
                                 5.55, 4321.75, 3.85, 96.31, 41.07, 73.88]
        let mowing = service("Mowing", price: 137.43, order: 1)
        let salting = service("Salting", price: 58.19, active: false, order: 2)
        service("Aeration", price: 96.31, order: 3)

        let pat = client("Pat", services: [mowing, salting])
        pat.defaultDiscountPercent = 12.45
        pat.notes = "Pays 41.07 cash, wants 73.88 for spring"
        pat.email = "pat@example.com"
        pat.taxExempt = true
        let zone = PropertyZone(label: "Driveway")
        zone.areaSquareFeet = 4321.75
        zone.elevationGrade = 3.85
        context.insert(zone)
        zone.client = pat

        let contract = Contract(name: "Season", startDate: Date(), endDate: Date().addingTimeInterval(86_400 * 90),
                                operatorID: "op")
        contract.price = 2468.13
        contract.taxRate = 6.35
        contract.clientID = pat.id.uuidString
        context.insert(contract)
        contract.client = pat

        let invoice = Proposal(operatorID: "op", client: pat)
        invoice.invoiceNumber = "INV-1"
        invoice.discountAmount = 19.29
        invoice.taxRate = 6.35
        context.insert(invoice)
        let line = ProposalLineItem(serviceName: "Mowing", zoneLabel: "", quantity: 1, unitType: "flat",
                                    unitPrice: 311.57)
        context.insert(line)
        line.proposal = invoice
        let payment = Payment(amount: 287.61, method: "cash", receivedAt: Date(), operatorID: "op")
        payment.tipAmount = 7.77
        context.insert(payment)
        payment.invoice = invoice

        let profile = BusinessProfile(operatorID: "op")
        profile.companyName = "Pat's Lawn & Snow"
        profile.defaultTaxRate = 5.55
        context.insert(profile)

        let stop = RouteStop(order: 0, client: pat)
        stop.stopNotes = "Side gate"
        _ = route("Monday", stops: [stop, RouteStop(order: 1, customName: "Church lot")])
        // Another business on the device, priced too: none of it is theirs to share.
        let other = ServiceItem(name: "Other", category: "lawn", unitType: "flat", pricePerUnit: 58.19,
                                operatorID: "someone-else")
        context.insert(other)
        let otherRoute = PlowRoute(name: "Theirs", operatorID: "someone-else")
        context.insert(otherRoute)
        try context.save()

        // As a sync pass would: everything the projector is handed, from the store.
        let routes = try context.fetch(FetchDescriptor<PlowRoute>())
        let clients = try context.fetch(FetchDescriptor<Client>())
        let catalog = try context.fetch(FetchDescriptor<ServiceItem>())
        let profiles = try context.fetch(FetchDescriptor<BusinessProfile>())
        let records = CrewProjector.records(operatorID: "op", routes: routes, clients: clients, catalog: catalog,
                                            profile: BusinessProfiles.current(profiles, operatorID: "op"),
                                            access: pro, minimumAppVersion: "2.2.0")

        let projectedServices = ofType(.service, records)
        #expect(projectedServices.count == 3)
        for record in records {
            for (key, value) in record.fields {
                let leaked = amounts.filter { Self.value(value, contains: $0) }
                #expect(leaked.isEmpty, "\(record.name).\(key) carries \(leaked)")
            }
        }
    }

    /// Whether `value` is `amount`, as a number or written anywhere in text.
    private static func value(_ value: CrewValue, contains amount: Double) -> Bool {
        let spellings = [String(format: "%.2f", amount), "\(amount)", String(format: "%.2f", amount)
            .replacingOccurrences(of: ".", with: ",")]
        func inText(_ text: String) -> Bool { spellings.contains { text.contains($0) } }
        switch value {
        case .decimal(let number): return abs(number - amount) < 0.000_1
        case .whole(let number): return abs(Double(number) - amount) < 0.000_1
        case .text(let text): return inText(text)
        case .textList(let list): return list.contains { inText($0) }
        case .bool, .date: return false
        }
    }

    // MARK: Projection

    @Test func aRouteWithACustomStopSharesItsOwnCopies() throws {
        let mowing = service("Mowing", price: 45)
        let custom = RouteStop(order: 1, customName: "Church lot", customAddress: "1 Main St", customPhone: "555")
        StopServices.setForThisRoute([mowing.id.uuidString], on: custom)
        custom.equipmentNotes = "Bring the blower"
        let pat = client("Pat")
        let monday = route("Monday", stops: [RouteStop(order: 0, client: pat), custom])

        let shared = try stops(project([monday], clients: [pat], catalog: [mowing]))
        let church = try #require(shared.first { $0.isCustomStop })
        #expect(shared.count == 2)
        #expect(church.name == "Church lot")
        #expect(church.address == "1 Main St")
        #expect(church.clientID == "")
        #expect(church.routeID == monday.id.uuidString)
        #expect(church.expectedServiceIDs == [mowing.id.uuidString])
        #expect(church.equipmentNotes == "Bring the blower")
    }

    @Test func aStopFollowsItsClientsServicesResolved() throws {
        let mowing = service("Mowing", price: 45)
        let edging = service("Edging", price: 30)
        let pat = client("Pat", services: [mowing, edging])
        let stop = RouteStop(order: 0, client: pat)
        stop.placeNotes = "Gate code 4411"
        let monday = route("Monday", stops: [stop])

        let shared = try #require(try stops(project([monday], clients: [pat], catalog: [mowing, edging])).first)
        #expect(shared.expectedServiceIDs == [mowing.id.uuidString, edging.id.uuidString])
        #expect(shared.clientID == pat.id.uuidString)
        #expect(shared.name == "Pat")
        #expect(shared.phone == "603-555-0101")
        #expect(shared.placeNotes == "Gate code 4411")
    }

    @Test func aStopWhoseClientWasDeletedKeepsItsCopies() throws {
        let mowing = service("Mowing", price: 45)
        let pat = client("Pat", services: [mowing])
        let stop = RouteStop(order: 0, client: pat)
        let monday = route("Monday", stops: [stop])

        // The client isn't handed over: gone.
        let shared = try #require(try stops(project([monday], clients: [], catalog: [mowing])).first)
        #expect(shared.name == "Pat")
        #expect(shared.address == "Pat Road")
        #expect(shared.expectedServiceIDs.isEmpty)
    }

    @Test func anInactiveServiceAStopStillNeedsIsShared() throws {
        let mowing = service("Mowing", price: 45)
        let salting = service("Salting", price: 25, active: false)
        let unused = service("Old thing", price: 10, active: false)
        let pat = client("Pat", services: [salting])
        let monday = route("Monday", stops: [RouteStop(order: 0, client: pat)])

        let records = project([monday], clients: [pat], catalog: [mowing, salting, unused])
        let services = try ofType(.service, records).map { try CrewService(record: $0) }
        let ids = Set(services.map(\.serviceID))
        #expect(ids == [mowing.id.uuidString, salting.id.uuidString])
        let shared = try #require(services.first { $0.serviceID == salting.id.uuidString })
        #expect(shared.isActive == false)
    }

    @Test func onlyRoutesTheRuleSharesAreProjected() throws {
        let pat = client("Pat")
        let monday = route("Monday", stops: [RouteStop(order: 0, client: pat)])
        let tuesday = route("Tuesday", stops: [RouteStop(order: 0, client: pat)])

        let records = project([monday, tuesday], clients: [pat], catalog: []) { $0.id == monday.id }
        let routeIDs = ofType(.route, records).compactMap { $0.text("routeID") }
        #expect(routeIDs == [monday.id.uuidString])
        let stopRoutes = try Set(stops(records).map(\.routeID))
        #expect(stopRoutes == [monday.id.uuidString])
    }

    @Test func sameInputSameOutputInAStableOrder() {
        let mowing = service("Mowing", price: 45, order: 2)
        let edging = service("Edging", price: 30, order: 1)
        let pat = client("Pat", services: [mowing])
        let sam = client("Sam", services: [edging])
        let monday = route("Monday", stops: [RouteStop(order: 0, client: pat), RouteStop(order: 1, client: sam)])
        let tuesday = route("Tuesday", stops: [RouteStop(order: 0, client: sam)])

        let first = project([monday, tuesday], clients: [pat, sam], catalog: [mowing, edging])
        let again = project([tuesday, monday], clients: [sam, pat], catalog: [edging, mowing])
        #expect(first == again)
        #expect(first.first?.name == CrewBusiness.recordName)
        let types = first.map(\.type)
        let expectedTypes = ["CrewBusiness", "CrewRoute", "CrewRoute", "CrewStop", "CrewStop", "CrewStop",
                             "CrewService", "CrewService"]
        #expect(types == expectedTypes)
    }

    @Test func theBusinessCarriesItsNameAndPhone() throws {
        let profile = BusinessProfile(operatorID: "op")
        profile.companyName = "Pat's Lawn & Snow"
        profile.phone = "603-555-0100"
        context.insert(profile)

        let shared = try business(project([], clients: [], catalog: [], profile: profile))
        #expect(shared.companyName == "Pat's Lawn & Snow")
        #expect(shared.phone == "603-555-0100")
        #expect(shared.minimumAppVersion == "2.2.0")
        #expect(shared.crewActive)
    }

    @Test func crewAreActiveOnlyOnPro() throws {
        let free = Access(plan: .free, clientCount: 3)
        let lapsedSmall = Access(plan: .lapsed, clientCount: 3)
        let lapsedBig = Access(plan: .lapsed, clientCount: 40)
        let proBilling = Access(plan: .pro, clientCount: 40, paymentIssue: true)

        #expect(try business(project([], clients: [], catalog: [], access: free)).crewActive == false)
        #expect(try business(project([], clients: [], catalog: [], access: lapsedSmall)).crewActive == false)
        #expect(try business(project([], clients: [], catalog: [], access: lapsedBig)).crewActive == false)
        #expect(try business(project([], clients: [], catalog: [], access: proBilling)).crewActive)
    }

    @Test func anotherBusinessesRoutesAndServicesAreLeftOut() throws {
        let mowing = service("Mowing", price: 45)
        let theirService = ServiceItem(name: "Theirs", category: "lawn", unitType: "flat", pricePerUnit: 10,
                                       operatorID: "someone-else")
        context.insert(theirService)
        let pat = client("Pat")
        let ours = route("Monday", stops: [RouteStop(order: 0, client: pat)])
        let theirs = PlowRoute(name: "Their Monday", operatorID: "someone-else")
        context.insert(theirs)
        let theirStop = RouteStop(order: 0, customName: "Their lot")
        context.insert(theirStop)
        theirStop.route = theirs
        let theirProfile = BusinessProfile(operatorID: "someone-else")
        theirProfile.companyName = "Someone Else Inc"
        context.insert(theirProfile)

        let records = project([ours, theirs], clients: [pat], catalog: [mowing, theirService], profile: theirProfile)
        let routeIDs = ofType(.route, records).compactMap { $0.text("routeID") }
        let serviceIDs = ofType(.service, records).compactMap { $0.text("serviceID") }
        let stopIDs = try stops(records).map(\.stopID)
        #expect(routeIDs == [ours.id.uuidString])
        #expect(serviceIDs == [mowing.id.uuidString])
        #expect(!stopIDs.contains(theirStop.id.uuidString))
        #expect(try business(records).companyName == "")
    }

    @Test func anotherBusinessesClientDoesNotGiveAStopItsServices() throws {
        let mowing = service("Mowing", price: 45)
        let theirs = Client(name: "Pat", phone: "555", address: "1 Main St", operatorID: "someone-else")
        theirs.expectedServiceIDs = [mowing.id.uuidString]
        context.insert(theirs)
        let monday = route("Monday", stops: [RouteStop(order: 0, client: theirs)])

        let shared = try #require(try stops(project([monday], clients: [theirs], catalog: [mowing])).first)
        #expect(shared.expectedServiceIDs.isEmpty)
    }

    // MARK: Diff

    @Test func unchangedRecordsAreNeitherSavedNorDeleted() {
        let pat = client("Pat")
        let monday = route("Monday", stops: [RouteStop(order: 0, client: pat)])
        let records = project([monday], clients: [pat], catalog: [])

        let diff = CrewDiff(sent: records, wanted: records)
        #expect(diff.isEmpty)
    }

    @Test func aChangedRecordIsSavedAndOnlyIt() {
        let pat = client("Pat")
        let stop = RouteStop(order: 0, client: pat)
        let monday = route("Monday", stops: [stop])
        let before = project([monday], clients: [pat], catalog: [])
        stop.stopNotes = "Dog in yard"
        let after = project([monday], clients: [pat], catalog: [])

        let diff = CrewDiff(sent: before, wanted: after)
        #expect(diff.saves.map(\.name) == [CrewRecordType.stop.name(stop.id.uuidString)])
        #expect(diff.deletes.isEmpty)
    }

    @Test func aDeletedRouteShowsUpAsDeletes() throws {
        let pat = client("Pat")
        let monday = route("Monday", stops: [RouteStop(order: 0, client: pat)])
        let gone = RouteStop(order: 0, client: pat)
        let tuesday = route("Tuesday", stops: [gone])
        let before = project([monday, tuesday], clients: [pat], catalog: [])

        let after = project([monday], clients: [pat], catalog: [])
        let diff = CrewDiff(sent: before, wanted: after)
        #expect(diff.saves.isEmpty)
        let expected = [CrewRecordType.route.name(tuesday.id.uuidString),
                        CrewRecordType.stop.name(gone.id.uuidString)].sorted()
        #expect(diff.deletes == expected)
    }

    @Test func receiptsAreNeverTheDiffsToDelete() {
        let pat = client("Pat")
        let monday = route("Monday", stops: [RouteStop(order: 0, client: pat)])
        let wanted = project([monday], clients: [pat], catalog: [service("Mowing", price: 45)])
        let receipt = CrewReceipt(reportID: "report-r-s", importedAt: Date(), serviceRecordID: "x").record
        let report = CrewStopReport(runID: "r", stopID: "s", routeID: "x", clientID: "c", clientName: "Pat",
                                    address: "", outcome: .done, memberID: "m", memberName: "Mike",
                                    appVersion: "2.2.0").record

        let diff = CrewDiff(sent: wanted + [receipt, report], wanted: wanted)
        #expect(diff.isEmpty)
        let projectedTypes = Set(wanted.map(\.type))
        #expect(projectedTypes == CrewRecordType.projectedTypes)
    }

    @Test func newRecordsAreSaved() {
        let pat = client("Pat")
        let monday = route("Monday", stops: [RouteStop(order: 0, client: pat)])
        let wanted = project([monday], clients: [pat], catalog: [])

        let diff = CrewDiff(sent: [], wanted: wanted)
        #expect(diff.saves == wanted)
        #expect(diff.deletes.isEmpty)
    }
}
