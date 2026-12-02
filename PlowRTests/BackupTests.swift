//
//  BackupTests.swift
//  PlowRTests
//
//  Back Up to a File and Restore from a File (specs: feat/backup-file).
//

import Foundation
import SwiftData
import Testing
@testable import PlowR

/// An in-memory store (never CloudKit, autosave off), a temp folder and
/// preferences of its own.
@MainActor
final class BackupHarness {
    let container: ModelContainer
    let context: ModelContext
    let folder: URL
    let defaults: UserDefaults
    let suite: String

    init() throws {
        container = try ModelContainer(for: Schema(PlowRApp.models),
                                       configurations: ModelConfiguration(isStoredInMemoryOnly: true,
                                                                          cloudKitDatabase: .none))
        container.mainContext.autosaveEnabled = false
        context = container.mainContext
        folder = FileManager.default.temporaryDirectory.appending(path: "BackupTests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        suite = "BackupTests-\(UUID().uuidString)"
        defaults = UserDefaults(suiteName: suite) ?? .standard
    }

    deinit {
        try? FileManager.default.removeItem(at: folder)
        UserDefaults().removePersistentDomain(forName: suite)
    }

    static let about = BackupExport.About(appVersion: "2.0", appBuild: "300")
    static let madeAt = Date(timeIntervalSinceReferenceDate: 815_000_000)

    func backUp(operatorID: String = "op", withPictures: Bool = true,
                checkCancelled: () throws -> Void = {}) throws -> BackupExport.Made {
        try BackupExport.make(container: container, operatorID: operatorID, withPictures: withPictures,
                              now: Self.madeAt, about: Self.about, folder: folder.appending(path: "out"),
                              checkCancelled: checkCancelled, progress: { _ in })
    }

    func open(_ file: URL) throws -> BackupRestore.Opened {
        try BackupRestore.read(file, into: folder.appending(path: "in-\(UUID().uuidString)"), checkCancelled: {})
    }

    @discardableResult
    func restore(_ file: URL, operatorID: String = "op",
                 save: (ModelContext) throws -> Void = { try $0.save() }) throws -> BackupRestore.Outcome {
        try BackupRestore.restore(try open(file), container: container, operatorID: operatorID, defaults: defaults,
                                  now: Self.madeAt, save: save, checkCancelled: {}, progress: { _ in })
    }

    func all<M: PersistentModel>(_ type: M.Type) throws -> [M] {
        // A fresh context: what's saved, not what this one holds.
        try ModelContext(container).fetch(FetchDescriptor<M>())
    }

    /// An archive made by hand: `entries` as given, and a manifest listing
    /// `listed` (by default, the entries' own checksums).
    func archive(_ entries: [String: Data], manifest: (inout Backup.Manifest) -> Void = { _ in }) throws -> URL {
        let url = folder.appending(path: "hand-\(UUID().uuidString).plowrbackup")
        let writer = try BackupArchiveWriter(url: url)
        for (path, data) in entries { try writer.add(path, data: data) }
        var made = Backup.Manifest(appVersion: "2.0", appBuild: "300", madeAt: Self.madeAt, operatorID: "op",
                                   counts: [:], hasPhotos: false, entries: writer.entries, photosLeftOut: 0)
        manifest(&made)
        try writer.add(Backup.manifestEntry, data: try Backup.Manifest.encoded(made))
        try writer.finish()
        return url
    }

    func filesLeft(in sub: String) -> [String] {
        (try? FileManager.default.contentsOfDirectory(atPath: folder.appending(path: sub).path)) ?? []
    }
}

private func day(_ n: Double) -> Date { Date(timeIntervalSinceReferenceDate: 800_000_000.123_456 + n * 86_400.25) }

/// One stored property, read for comparing: its Swift name and its value.
private struct Field<M> {
    let name: String
    let value: (M) -> AnyHashable?
    init<V: Hashable>(_ name: String, _ path: KeyPath<M, V>) {
        self.name = name
        value = { AnyHashable($0[keyPath: path]) }
    }
}

/// Criterion 3: every stored property of every model, set to a value that
/// isn't its default, comes back the same in a second, empty store. The
/// lists here are the test's own (not Backup.tables), and each is checked
/// against the schema, so neither can drop a property unnoticed.
@MainActor
struct BackupRoundTripTests {
    let source: BackupHarness
    let target: BackupHarness

    // The source's records, every property set by hand.
    let client: Client, route: PlowRoute, stop: RouteStop, service: ServiceItem, zone: PropertyZone
    let profile: BusinessProfile, invoice: Proposal, payment: Payment, credit: ClientCredit, send: DocumentSend
    let line: ProposalLineItem, method: PaymentMethod, photo: StopPhoto, visit: ScheduledVisit
    let record: ServiceRecord, property: Property, text: SentText, contract: Contract, check: TriggerCheck
    let expense: Expense, trip: MileageEntry

    static let photoBytes = Data((0..<3000).map { UInt8($0 % 251) })
    static let receiptBytes = Data((0..<2000).map { UInt8(($0 * 7) % 256) })
    static let logoBytes = Data([0x89, 0x50, 0x4E, 0x47, 1, 2, 3])

    // swiftlint:disable:next function_body_length
    init() throws {
        source = try BackupHarness()
        target = try BackupHarness()
        let ctx = source.context
        client = Client(name: "Dana Smith", phone: "555-0100", address: "1 Main St", operatorID: "op")
        client.latitude = 43.123_456_789; client.longitude = -76.987_654_321; client.createdAt = day(1)
        client.totalVisits = 7; client.totalServiceMinutes = 312.75; client.lastServiceDate = day(2)
        client.skipNotificationPrompt = true; client.goalMinutes = 25; client.defaultStopNotes = "Gate code 12"
        client.preferredPayment = "zelle"; client.isComped = true; client.taxExempt = true
        client.defaultDiscountPercent = 12.5; client.email = "dana@example.com"; client.tags = ["vip", "corner"]
        client.notes = "Dog in yard"; client.isActive = false; client.lastMessageSentAt = day(3)
        client.clientRespondedAt = day(4); client.lostAt = day(5); client.customerSince = day(6)
        client.addressNotFoundAt = day(7); client.expectedServiceIDs = ["svc-1", "svc-2"]
        ctx.insert(client)

        route = PlowRoute(name: "North Loop", operatorID: "op")
        route.createdAt = day(8)
        ctx.insert(route)

        stop = RouteStop(order: 3, client: client)
        stop.clientID = UUID(); stop.clientName = "Stop copy"; stop.clientPhone = "555-0101"
        stop.clientAddress = "2 Side St"; stop.latitude = 44.5; stop.longitude = -75.25; stop.isCustomStop = true
        stop.targetMinutes = 15; stop.actualMinutes = 17; stop.completedServiceIDs = ["a"]; stop.completedNotes = "Done"
        stop.cantServiceReason = "Blocked"; stop.cantServiceAt = day(9); stop.stopNotes = "Back door"
        stop.placeNotes = "Ramp"; stop.equipmentNotes = "Small blade"; stop.expectedServiceIDs = ["b", "c"]
        stop.hasOwnServices = true; stop.propertyID = "prop-9"
        ctx.insert(stop); stop.route = route

        service = ServiceItem(name: "Edging", category: "lawn", unitType: "perUnit", pricePerUnit: 0.1 + 0.2,
                              isBuiltIn: true, operatorID: "op", sortOrder: 4)
        service.unitLabel = "ft"; service.isActive = false
        ctx.insert(service)

        zone = PropertyZone(label: "Front", rateType: "flat", sortOrder: 2)
        zone.areaSquareFeet = 1234.5; zone.coordinatesData = Data("[[1,2],[3,4],[5,6]]".utf8); zone.elevationGrade = 3.25
        ctx.insert(zone); zone.client = client

        profile = BusinessProfile(operatorID: "op")
        profile.companyName = "Acme Grounds"; profile.phone = "555-0199"; profile.email = "hi@acme.test"
        profile.tagline = "We show up"; profile.licenseNumber = "L-1"; profile.taxNumber = "T-2"
        profile.address = "9 Yard Rd"; profile.paymentTermsDays = 21; profile.logoData = Self.logoBytes
        profile.defaultDisclaimer = "No refunds"; profile.defaultTaxRate = 8.875; profile.accentColorHex = "#112233"
        profile.colorPDFs = false; profile.compactHeader = true; profile.customVisitReasons = ["Storm"]
        profile.requestServices = ["Edging"]; profile.requestServicesChosen = true; profile.requestWelcome = "Hello"
        profile.seasonStartMonth = 10
        ctx.insert(profile)

        invoice = Proposal(operatorID: "op", client: client)
        invoice.clientID = "client-x"; invoice.clientName = "Dana S."; invoice.clientAddress = "1 Main"
        invoice.clientPhone = "555"; invoice.notes = "Thanks"; invoice.discountAmount = 10.01; invoice.taxRate = 7.125
        invoice.disclaimer = "Due in 30"; invoice.validUntil = day(10); invoice.createdAt = day(11)
        invoice.invoiceNumber = "INV-0042"; invoice.invoiceDate = day(12); invoice.invoiceDateSetByHand = true
        invoice.invoiceDueDate = day(13); invoice.invoiceSentAt = day(14); invoice.invoicePaidAt = day(15)
        invoice.revisionOf = "old-id"; invoice.voidedAt = day(16); invoice.voidNote = "Typo"; invoice.visitID = "v-1"
        invoice.contractID = "c-1"; invoice.installmentIndex = 2
        ctx.insert(invoice)

        line = ProposalLineItem(serviceName: "Mowing", zoneLabel: "Back", quantity: 2.5, unitType: "perSqFt",
                                unitPrice: 0.07, sortOrder: 1, itemNotes: "Tall grass")
        line.lineTotal = 1234.565
        ctx.insert(line); line.proposal = invoice

        payment = Payment(amount: 99.99, method: "check", receivedAt: day(17), operatorID: "op")
        payment.clientID = "client-x"; payment.note = "#1001"; payment.createdAt = day(18); payment.tipAmount = 5.55
        payment.keptAsCredit = 0.33
        ctx.insert(payment); payment.invoice = invoice

        credit = ClientCredit(kind: .applied, amount: 12.34, clientID: "client-x", clientName: "Dana",
                              operatorID: "op", date: day(19))
        credit.note = "Goodwill"; credit.createdAt = day(20)
        ctx.insert(credit); credit.invoice = invoice

        send = DocumentSend(operatorID: "op", sentAt: day(21), channel: "email", recipient: "dana@example.com")
        ctx.insert(send); send.document = invoice

        method = PaymentMethod(operatorID: "op", label: "Venmo", value: "@acme", methodType: "handle", sortOrder: 3)
        method.isActive = false
        ctx.insert(method)

        photo = StopPhoto(operatorID: "op", clientID: "client-x", routeID: "route-x", isBefore: false,
                          imageData: Self.photoBytes)
        photo.recordID = "rec-1"; photo.checkID = "chk-1"; photo.caption = "After"; photo.takenAt = day(22)
        photo.capturedAt = day(23); photo.captureSourceRaw = "camera"
        ctx.insert(photo)

        visit = ScheduledVisit(operatorID: "op", clientID: "client-x", clientName: "Dana", clientAddress: "1 Main",
                               scheduledDate: day(24))
        visit.estimatedMinutes = 45; visit.statusRaw = VisitStatus.completed.rawValue; visit.notes = "Side gate"
        visit.visitReason = "Storm"; visit.expectedServiceIDs = ["svc-1"]; visit.completedAt = day(25)
        visit.proposalID = "p-1"; visit.isAfterHours = true; visit.afterHoursMultiplier = 1.75
        visit.externalCalendarID = "cal-1"; visit.isRecurring = true
        visit.recurrenceTypeRaw = RecurrenceType.monthly.rawValue; visit.recurrenceInterval = 3
        visit.recurrenceWeekdays = [2, 4]; visit.recurrenceEndDate = day(26); visit.seriesID = "series-1"
        visit.serviceLogged = true; visit.propertyID = "prop-1"
        ctx.insert(visit)

        record = ServiceRecord(operatorID: "op", sourceKey: "route:1", source: .route)
        record.clientID = "client-x"; record.propertyID = "prop-1"; record.clientName = "Dana"
        record.propertyAddress = "1 Main"; record.startedAt = day(27); record.performedAt = day(28)
        record.arrivedAt = day(29); record.leftAt = day(30); record.minutes = 33.5
        record.lines = [ServiceRecord.Line(serviceID: "svc-1", name: "Edging", unitType: "flat", price: 40.01)]
        record.notes = "All good"; record.routeID = "route-x"; record.routeName = "North"; record.runID = "run-1"
        record.stopID = "stop-1"; record.visitID = "v-1"; record.isBillable = false; record.invoiceID = "inv-1"
        record.createdAt = day(31)
        ctx.insert(record)

        property = Property(label: "Shop", address: "5 Mill Rd", operatorID: "op")
        property.latitude = 42.1; property.longitude = -77.2; property.stopNotes = "Loading dock"; property.goalMinutes = 30
        property.expectedServiceIDs = ["svc-2"]; property.isActive = false; property.sortOrder = 5
        property.createdAt = day(32); property.addressNotFoundAt = day(33)
        ctx.insert(property); property.client = client

        text = SentText(clientID: "client-x", kind: "onTheWay", body: "On my way", sentAt: day(34))
        text.operatorID = "op"; text.clientName = "Dana"
        ctx.insert(text)

        contract = Contract(name: "Winter 2026", startDate: day(35), endDate: day(36), operatorID: "op")
        contract.clientID = "client-x"; contract.clientName = "Dana"; contract.placeIDs = ["main"]
        contract.serviceIDs = ["svc-1"]; contract.serviceNames = ["Edging"]; contract.pricingRaw = "perVisit"
        contract.price = 1500.5; contract.installments = 3; contract.taxRate = 6.5; contract.scheduleWeekdays = [2, 5]
        contract.scheduleIntervalWeeks = 2; contract.triggerInches = 2.5; contract.notes = "Signed on paper"
        contract.signedAt = day(37); contract.cancelledAt = day(38); contract.renewedFromID = "c-0"
        contract.sourceProposalID = "p-0"; contract.installmentsMade = [0, 1]; contract.createdAt = day(39)
        ctx.insert(contract); contract.client = client

        check = TriggerCheck(operatorID: "op", clientID: "client-x", clientName: "Dana", placeID: "main", day: day(40))
        check.checkedAt = day(41); check.sourceRaw = "stop"; check.runID = "run-1"; check.stopID = "stop-1"
        check.routeName = "North"; check.arrivedAt = day(42); check.note = "1 inch"; check.createdAt = day(43)
        ctx.insert(check)

        expense = Expense(operatorID: "op", date: day(44), amount: 87.65, category: .fuel)
        expense.item = "Diesel"; expense.quantity = 23.4; expense.unit = "gal"; expense.note = "Fill up"
        expense.clientID = "client-x"; expense.clientName = "Dana"; expense.routeID = "route-x"; expense.routeName = "North"
        expense.setReceipt(Self.receiptBytes, capturedAt: day(45)); expense.createdAt = day(46)
        ctx.insert(expense)

        trip = MileageEntry(operatorID: "op", date: day(47), distance: 42.195, unit: .kilometers, purpose: "Supply run")
        trip.routeID = "route-x"; trip.routeName = "North"; trip.clientID = "client-x"; trip.clientName = "Dana"
        trip.note = "Toll road"; trip.createdAt = day(48)
        ctx.insert(trip)
        try ctx.save()
    }

    // The test's own field lists, by model.
    private static let clientFields: [Field<Client>] = [
        .init("id", \.id), .init("name", \.name), .init("phone", \.phone), .init("address", \.address),
        .init("latitude", \.latitude), .init("longitude", \.longitude), .init("operatorID", \.operatorID),
        .init("createdAt", \.createdAt), .init("totalVisits", \.totalVisits),
        .init("totalServiceMinutes", \.totalServiceMinutes), .init("lastServiceDate", \.lastServiceDate),
        .init("skipNotificationPrompt", \.skipNotificationPrompt), .init("goalMinutes", \.goalMinutes),
        .init("defaultStopNotes", \.defaultStopNotes), .init("preferredPayment", \.preferredPayment),
        .init("isComped", \.isComped), .init("taxExempt", \.taxExempt),
        .init("defaultDiscountPercent", \.defaultDiscountPercent), .init("email", \.email), .init("tags", \.tags),
        .init("notes", \.notes), .init("isActive", \.isActive), .init("lastMessageSentAt", \.lastMessageSentAt),
        .init("clientRespondedAt", \.clientRespondedAt), .init("lostAt", \.lostAt),
        .init("customerSince", \.customerSince), .init("addressNotFoundAt", \.addressNotFoundAt),
        .init("expectedServiceIDs", \.expectedServiceIDs)
    ]
    private static let routeFields: [Field<PlowRoute>] = [
        .init("id", \.id), .init("name", \.name), .init("operatorID", \.operatorID), .init("createdAt", \.createdAt)
    ]
    private static let stopFields: [Field<RouteStop>] = [
        .init("id", \.id), .init("order", \.order), .init("clientID", \.clientID), .init("clientName", \.clientName),
        .init("clientPhone", \.clientPhone), .init("clientAddress", \.clientAddress), .init("latitude", \.latitude),
        .init("longitude", \.longitude), .init("isCustomStop", \.isCustomStop), .init("targetMinutes", \.targetMinutes),
        .init("actualMinutes", \.actualMinutes), .init("completedServiceIDs", \.completedServiceIDs),
        .init("completedNotes", \.completedNotes), .init("cantServiceReason", \.cantServiceReason),
        .init("cantServiceAt", \.cantServiceAt), .init("stopNotes", \.stopNotes), .init("placeNotes", \.placeNotes),
        .init("equipmentNotes", \.equipmentNotes), .init("expectedServiceIDs", \.expectedServiceIDs),
        .init("hasOwnServices", \.hasOwnServices), .init("propertyID", \.propertyID)
    ]
    private static let serviceFields: [Field<ServiceItem>] = [
        .init("id", \.id), .init("name", \.name), .init("category", \.category), .init("unitType", \.unitType),
        .init("pricePerUnit", \.pricePerUnit), .init("unitLabel", \.unitLabel), .init("isActive", \.isActive),
        .init("isBuiltIn", \.isBuiltIn), .init("operatorID", \.operatorID), .init("sortOrder", \.sortOrder)
    ]
    private static let zoneFields: [Field<PropertyZone>] = [
        .init("id", \.id), .init("label", \.label), .init("areaSquareFeet", \.areaSquareFeet),
        .init("rateType", \.rateType), .init("coordinatesData", \.coordinatesData),
        .init("elevationGrade", \.elevationGrade), .init("sortOrder", \.sortOrder)
    ]
    private static let profileFields: [Field<BusinessProfile>] = [
        .init("id", \.id), .init("operatorID", \.operatorID), .init("companyName", \.companyName), .init("phone", \.phone),
        .init("email", \.email), .init("tagline", \.tagline), .init("licenseNumber", \.licenseNumber),
        .init("taxNumber", \.taxNumber), .init("address", \.address), .init("paymentTermsDays", \.paymentTermsDays),
        .init("logoData", \.logoData), .init("defaultDisclaimer", \.defaultDisclaimer),
        .init("defaultTaxRate", \.defaultTaxRate), .init("accentColorHex", \.accentColorHex),
        .init("colorPDFs", \.colorPDFs), .init("compactHeader", \.compactHeader),
        .init("customVisitReasons", \.customVisitReasons), .init("requestServices", \.requestServices),
        .init("requestServicesChosen", \.requestServicesChosen), .init("requestWelcome", \.requestWelcome),
        .init("seasonStartMonth", \.seasonStartMonth)
    ]
    private static let documentFields: [Field<Proposal>] = [
        .init("id", \.id), .init("operatorID", \.operatorID), .init("clientID", \.clientID),
        .init("clientName", \.clientName), .init("clientAddress", \.clientAddress), .init("clientPhone", \.clientPhone),
        .init("notes", \.notes), .init("discountAmount", \.discountAmount), .init("taxRate", \.taxRate),
        .init("disclaimer", \.disclaimer), .init("validUntil", \.validUntil), .init("createdAt", \.createdAt),
        .init("invoiceNumber", \.invoiceNumber), .init("invoiceDate", \.invoiceDate),
        .init("invoiceDateSetByHand", \.invoiceDateSetByHand), .init("invoiceDueDate", \.invoiceDueDate),
        .init("invoiceSentAt", \.invoiceSentAt), .init("invoicePaidAt", \.invoicePaidAt),
        .init("revisionOf", \.revisionOf), .init("voidedAt", \.voidedAt), .init("voidNote", \.voidNote),
        .init("visitID", \.visitID), .init("contractID", \.contractID), .init("installmentIndex", \.installmentIndex)
    ]
    private static let lineFields: [Field<ProposalLineItem>] = [
        .init("id", \.id), .init("serviceName", \.serviceName), .init("zoneLabel", \.zoneLabel),
        .init("quantity", \.quantity), .init("unitType", \.unitType), .init("unitPrice", \.unitPrice),
        .init("lineTotal", \.lineTotal), .init("sortOrder", \.sortOrder), .init("itemNotes", \.itemNotes)
    ]
    private static let paymentFields: [Field<Payment>] = [
        .init("id", \.id), .init("operatorID", \.operatorID), .init("clientID", \.clientID), .init("amount", \.amount),
        .init("receivedAt", \.receivedAt), .init("method", \.method), .init("note", \.note),
        .init("createdAt", \.createdAt), .init("tipAmount", \.tipAmount), .init("keptAsCredit", \.keptAsCredit)
    ]
    private static let creditFields: [Field<ClientCredit>] = [
        .init("id", \.id), .init("operatorID", \.operatorID), .init("clientID", \.clientID),
        .init("clientName", \.clientName), .init("kind", \.kind), .init("amount", \.amount), .init("date", \.date),
        .init("note", \.note), .init("createdAt", \.createdAt)
    ]
    private static let sendFields: [Field<DocumentSend>] = [
        .init("id", \.id), .init("operatorID", \.operatorID), .init("sentAt", \.sentAt), .init("channel", \.channel),
        .init("recipient", \.recipient)
    ]
    private static let methodFields: [Field<PaymentMethod>] = [
        .init("id", \.id), .init("operatorID", \.operatorID), .init("label", \.label), .init("value", \.value),
        .init("methodType", \.methodType), .init("isActive", \.isActive), .init("sortOrder", \.sortOrder)
    ]
    private static let photoFields: [Field<StopPhoto>] = [
        .init("id", \.id), .init("operatorID", \.operatorID), .init("clientID", \.clientID), .init("routeID", \.routeID),
        .init("recordID", \.recordID), .init("checkID", \.checkID), .init("isBefore", \.isBefore),
        .init("caption", \.caption), .init("takenAt", \.takenAt), .init("capturedAt", \.capturedAt),
        .init("captureSourceRaw", \.captureSourceRaw), .init("imageData", \.imageData)
    ]
    private static let visitFields: [Field<ScheduledVisit>] = [
        .init("id", \.id), .init("operatorID", \.operatorID), .init("clientID", \.clientID),
        .init("clientName", \.clientName), .init("clientAddress", \.clientAddress),
        .init("scheduledDate", \.scheduledDate), .init("estimatedMinutes", \.estimatedMinutes),
        .init("statusRaw", \.statusRaw), .init("notes", \.notes), .init("visitReason", \.visitReason),
        .init("expectedServiceIDs", \.expectedServiceIDs), .init("completedAt", \.completedAt),
        .init("proposalID", \.proposalID), .init("isAfterHours", \.isAfterHours),
        .init("afterHoursMultiplier", \.afterHoursMultiplier), .init("externalCalendarID", \.externalCalendarID),
        .init("isRecurring", \.isRecurring), .init("recurrenceTypeRaw", \.recurrenceTypeRaw),
        .init("recurrenceInterval", \.recurrenceInterval), .init("recurrenceWeekdays", \.recurrenceWeekdays),
        .init("recurrenceEndDate", \.recurrenceEndDate), .init("seriesID", \.seriesID),
        .init("serviceLogged", \.serviceLogged), .init("propertyID", \.propertyID)
    ]
    private static let recordFields: [Field<ServiceRecord>] = [
        .init("id", \.id), .init("operatorID", \.operatorID), .init("sourceKey", \.sourceKey),
        .init("sourceRaw", \.sourceRaw), .init("clientID", \.clientID), .init("propertyID", \.propertyID),
        .init("clientName", \.clientName), .init("propertyAddress", \.propertyAddress), .init("startedAt", \.startedAt),
        .init("performedAt", \.performedAt), .init("arrivedAt", \.arrivedAt), .init("leftAt", \.leftAt),
        .init("minutes", \.minutes), .init("servicesData", \.servicesData), .init("notes", \.notes),
        .init("routeID", \.routeID), .init("routeName", \.routeName), .init("runID", \.runID), .init("stopID", \.stopID),
        .init("visitID", \.visitID), .init("isBillable", \.isBillable), .init("invoiceID", \.invoiceID),
        .init("createdAt", \.createdAt)
    ]
    private static let propertyFields: [Field<Property>] = [
        .init("id", \.id), .init("operatorID", \.operatorID), .init("label", \.label), .init("address", \.address),
        .init("latitude", \.latitude), .init("longitude", \.longitude), .init("stopNotes", \.stopNotes),
        .init("goalMinutes", \.goalMinutes), .init("expectedServiceIDs", \.expectedServiceIDs),
        .init("isActive", \.isActive), .init("sortOrder", \.sortOrder), .init("createdAt", \.createdAt),
        .init("addressNotFoundAt", \.addressNotFoundAt)
    ]
    private static let textFields: [Field<SentText>] = [
        .init("id", \.id), .init("operatorID", \.operatorID), .init("clientID", \.clientID),
        .init("clientName", \.clientName), .init("sentAt", \.sentAt), .init("kind", \.kind), .init("body", \.body)
    ]
    private static let contractFields: [Field<Contract>] = [
        .init("id", \.id), .init("operatorID", \.operatorID), .init("clientID", \.clientID),
        .init("clientName", \.clientName), .init("name", \.name), .init("startDate", \.startDate),
        .init("endDate", \.endDate), .init("placeIDs", \.placeIDs), .init("serviceIDs", \.serviceIDs),
        .init("serviceNames", \.serviceNames), .init("pricingRaw", \.pricingRaw), .init("price", \.price),
        .init("installments", \.installments), .init("taxRate", \.taxRate), .init("scheduleWeekdays", \.scheduleWeekdays),
        .init("scheduleIntervalWeeks", \.scheduleIntervalWeeks), .init("triggerInches", \.triggerInches),
        .init("notes", \.notes), .init("signedAt", \.signedAt), .init("cancelledAt", \.cancelledAt),
        .init("renewedFromID", \.renewedFromID), .init("sourceProposalID", \.sourceProposalID),
        .init("installmentsMade", \.installmentsMade), .init("createdAt", \.createdAt)
    ]
    private static let checkFields: [Field<TriggerCheck>] = [
        .init("id", \.id), .init("operatorID", \.operatorID), .init("clientID", \.clientID),
        .init("clientName", \.clientName), .init("placeID", \.placeID), .init("day", \.day),
        .init("checkedAt", \.checkedAt), .init("sourceRaw", \.sourceRaw), .init("runID", \.runID),
        .init("stopID", \.stopID), .init("routeName", \.routeName), .init("arrivedAt", \.arrivedAt),
        .init("note", \.note), .init("createdAt", \.createdAt)
    ]
    private static let expenseFields: [Field<Expense>] = [
        .init("id", \.id), .init("operatorID", \.operatorID), .init("date", \.date), .init("amount", \.amount),
        .init("categoryRaw", \.categoryRaw), .init("item", \.item), .init("quantity", \.quantity), .init("unit", \.unit),
        .init("note", \.note), .init("clientID", \.clientID), .init("clientName", \.clientName),
        .init("routeID", \.routeID), .init("routeName", \.routeName), .init("receiptData", \.receiptData),
        .init("receiptCapturedAt", \.receiptCapturedAt), .init("createdAt", \.createdAt)
    ]
    private static let tripFields: [Field<MileageEntry>] = [
        .init("id", \.id), .init("operatorID", \.operatorID), .init("date", \.date), .init("distance", \.distance),
        .init("unitRaw", \.unitRaw), .init("purpose", \.purpose), .init("routeID", \.routeID),
        .init("routeName", \.routeName), .init("clientID", \.clientID), .init("clientName", \.clientName),
        .init("note", \.note), .init("createdAt", \.createdAt)
    ]

    private static var attributeNames: [String: [String]] {
        func names<M>(_ fields: [Field<M>]) -> [String] { fields.map(\.name) }
        return ["Client": names(clientFields), "PlowRoute": names(routeFields), "RouteStop": names(stopFields),
                "ServiceItem": names(serviceFields), "PropertyZone": names(zoneFields),
                "BusinessProfile": names(profileFields), "Proposal": names(documentFields),
                "ProposalLineItem": names(lineFields), "Payment": names(paymentFields),
                "ClientCredit": names(creditFields), "DocumentSend": names(sendFields),
                "PaymentMethod": names(methodFields), "StopPhoto": names(photoFields),
                "ScheduledVisit": names(visitFields), "ServiceRecord": names(recordFields),
                "Property": names(propertyFields), "SentText": names(textFields), "Contract": names(contractFields),
                "TriggerCheck": names(checkFields), "Expense": names(expenseFields), "MileageEntry": names(tripFields)]
    }

    /// The test's lists cover every attribute the schema has, for all 21.
    @Test func theTestsListsCoverTheSchema() {
        let schema = Schema(PlowRApp.models)
        #expect(schema.entities.count == 21)
        for entity in schema.entities {
            let listed = Set(Self.attributeNames[entity.name] ?? [])
            #expect(listed == Set(entity.attributes.map(\.name)), "\(entity.name)")
        }
    }

    /// Each restored property equals the source's, and isn't the model's default.
    private func compare<M: PersistentModel>(_ original: M, _ fields: [Field<M>], in restored: [M],
                                             id: KeyPath<M, UUID>) {
        guard let copy = restored.first(where: { $0[keyPath: id] == original[keyPath: id] }) else {
            Issue.record("\(M.self) wasn't restored")
            return
        }
        let fresh = (Backup.table(named: String(describing: M.self))
            .flatMap { try? $0.make([:], operatorID: "") }) as? M
        for field in fields {
            #expect(field.value(copy) == field.value(original), "\(M.self).\(field.name)")
            if let fresh, field.name != "operatorID" {
                #expect(field.value(original) != field.value(fresh), "\(M.self).\(field.name) is left at its default")
            }
        }
    }

    @Test func everyStoredPropertyComesBack() throws {
        let made = try source.backUp()
        let outcome = try target.restore(made.url)
        #expect(outcome.restoredTotal == 21)
        #expect(outcome.skippedTotal == 0)
        compare(client, Self.clientFields, in: try target.all(Client.self), id: \.id)
        compare(route, Self.routeFields, in: try target.all(PlowRoute.self), id: \.id)
        compare(stop, Self.stopFields, in: try target.all(RouteStop.self), id: \.id)
        compare(service, Self.serviceFields, in: try target.all(ServiceItem.self), id: \.id)
        compare(zone, Self.zoneFields, in: try target.all(PropertyZone.self), id: \.id)
        compare(profile, Self.profileFields, in: try target.all(BusinessProfile.self), id: \.id)
        compare(invoice, Self.documentFields, in: try target.all(Proposal.self), id: \.id)
        compare(line, Self.lineFields, in: try target.all(ProposalLineItem.self), id: \.id)
        compare(payment, Self.paymentFields, in: try target.all(Payment.self), id: \.id)
        compare(credit, Self.creditFields, in: try target.all(ClientCredit.self), id: \.id)
        compare(send, Self.sendFields, in: try target.all(DocumentSend.self), id: \.id)
        compare(method, Self.methodFields, in: try target.all(PaymentMethod.self), id: \.id)
        compare(photo, Self.photoFields, in: try target.all(StopPhoto.self), id: \.id)
        compare(visit, Self.visitFields, in: try target.all(ScheduledVisit.self), id: \.id)
        compare(record, Self.recordFields, in: try target.all(ServiceRecord.self), id: \.id)
        compare(property, Self.propertyFields, in: try target.all(Property.self), id: \.id)
        compare(text, Self.textFields, in: try target.all(SentText.self), id: \.id)
        compare(contract, Self.contractFields, in: try target.all(Contract.self), id: \.id)
        compare(check, Self.checkFields, in: try target.all(TriggerCheck.self), id: \.id)
        compare(expense, Self.expenseFields, in: try target.all(Expense.self), id: \.id)
        compare(trip, Self.tripFields, in: try target.all(MileageEntry.self), id: \.id)
    }

    /// Every relationship is rebuilt, from both sides.
    @Test func everyRelationshipComesBack() throws {
        try target.restore(try source.backUp().url)
        let context = ModelContext(target.container)
        let clients = try context.fetch(FetchDescriptor<Client>())
        let routes = try context.fetch(FetchDescriptor<PlowRoute>())
        let documents = try context.fetch(FetchDescriptor<Proposal>())
        #expect(clients.first?.zones?.map(\.id) == [zone.id])
        #expect(clients.first?.properties?.map(\.id) == [property.id])
        #expect(clients.first?.contracts?.map(\.id) == [contract.id])
        #expect(routes.first?.stops?.map(\.id) == [stop.id])
        #expect(documents.first?.lineItems?.map(\.id) == [line.id])
        #expect(documents.first?.payments?.map(\.id) == [payment.id])
        #expect(documents.first?.creditUses?.map(\.id) == [credit.id])
        #expect(documents.first?.sends?.map(\.id) == [send.id])
        #expect(try context.fetch(FetchDescriptor<RouteStop>()).first?.route?.id == route.id)
        #expect(try context.fetch(FetchDescriptor<PropertyZone>()).first?.client?.id == client.id)
        #expect(try context.fetch(FetchDescriptor<Property>()).first?.client?.id == client.id)
        #expect(try context.fetch(FetchDescriptor<Contract>()).first?.client?.id == client.id)
        #expect(try context.fetch(FetchDescriptor<ProposalLineItem>()).first?.proposal?.id == invoice.id)
        #expect(try context.fetch(FetchDescriptor<Payment>()).first?.invoice?.id == invoice.id)
        #expect(try context.fetch(FetchDescriptor<ClientCredit>()).first?.invoice?.id == invoice.id)
        #expect(try context.fetch(FetchDescriptor<DocumentSend>()).first?.document?.id == invoice.id)
    }

    /// Money is written as exact text, never a JSON number.
    @Test func moneyIsWrittenAsExactText() throws {
        let opened = try target.open(try source.backUp().url)
        let service = opened.records["ServiceItem"]?.first
        #expect(service?["pricePerUnit"] == .text("0.30000000000000004"))
        #expect(opened.records["ProposalLineItem"]?.first?["lineTotal"] == .text("1234.565"))
    }

    /// Without photos: no job photos, and an expense keeps everything but its receipt.
    @Test func withoutPhotosTheRecordsStillComeBack() throws {
        let made = try source.backUp(withPictures: false)
        let opened = try target.open(made.url)
        #expect(opened.manifest.hasPhotos == false)
        #expect(opened.records["StopPhoto"]?.isEmpty == true)
        #expect(opened.pictures == [Backup.logoEntry])
        try target.restore(made.url)
        let restored = try target.all(Expense.self)
        #expect(restored.first?.amount == 87.65)
        #expect(restored.first?.receiptData == nil)
        #expect(restored.first?.receiptCapturedAt == nil)
        #expect(try target.all(StopPhoto.self).isEmpty)
        #expect(try target.all(BusinessProfile.self).first?.logoData == Self.logoBytes)
    }

    /// Another business's records stay out of the backup.
    @Test func onlyTheSignedInBusinessIsBackedUp() throws {
        let other = Client(name: "Not mine", phone: "", address: "", operatorID: "someone-else")
        source.context.insert(other)
        let zone = PropertyZone(label: "Theirs")
        source.context.insert(zone)
        zone.client = other
        try source.context.save()
        let opened = try target.open(try source.backUp().url)
        #expect(opened.records["Client"]?.count == 1)
        #expect(opened.records["PropertyZone"]?.count == 1)
    }
}

/// Criterion 4: a stored property or relationship added to a model can't be
/// left out of the backup unnoticed.
@MainActor
struct BackupCatalogTests {
    /// Stored names deliberately not in a backup, each with why. None today:
    /// the pictures are files of their own, and to-many lists are rebuilt
    /// from their children's links, and both are counted as covered.
    static let notBackedUp: [String: Set<String>] = [:]

    @Test func everyStoredPropertyAndRelationshipIsBackedUp() {
        let schema = Schema(PlowRApp.models)
        #expect(Backup.tables.count == PlowRApp.models.count)
        for entity in schema.entities {
            guard let table = Backup.table(named: entity.name) else {
                Issue.record("\(entity.name) has no backup table")
                continue
            }
            let stored = Set(entity.attributes.map(\.name)).union(entity.relationships.map(\.name))
            let missing = stored.subtracting(table.coveredNames).subtracting(Self.notBackedUp[entity.name] ?? [])
            #expect(missing.isEmpty, "\(entity.name) doesn't back up \(missing.sorted())")
            let unknown = table.coveredNames.subtracting(stored)
            #expect(unknown.isEmpty, "\(entity.name)'s table names \(unknown.sorted()), which the model hasn't")
        }
    }

    /// A parent comes before its children, so a skipped parent can take them with it.
    @Test func parentsComeBeforeTheirChildren() {
        let order = Backup.tables.map(\.name)
        for table in Backup.tables {
            for parent in table.parentModels.values {
                guard let child = order.firstIndex(of: table.name), let index = order.firstIndex(of: parent) else {
                    Issue.record("\(parent) isn't a table")
                    continue
                }
                #expect(index < child, "\(parent) must come before \(table.name)")
            }
        }
    }
}

/// Criterion 6: format, missing keys and damage.
@MainActor
struct BackupVersionTests {
    let h: BackupHarness

    init() throws { h = try BackupHarness() }

    private func records(_ records: Backup.Records) throws -> Data { try Backup.encodedRecords(records) }

    @Test func aNewerFormatIsRefusedWithTheUpdateMessage() throws {
        let url = try h.archive([Backup.recordsEntry: try records([:])]) { $0.format = 2 }
        #expect(throws: Backup.Problem.newerFormat) { try h.open(url) }
        #expect(Backup.Problem.newerFormat.message == "Made by a newer PlowR. Update PlowR, then try again.")
        // The work folder went with it.
        #expect(h.filesLeft(in: ".").allSatisfy { !$0.hasPrefix("in-") })
    }

    @Test func aMissingKeyTakesTheModelsDefault() throws {
        let id = UUID()
        // An older file: no isActive, notes or tags; an unknown key too.
        let client: Backup.Record = ["id": id.backupValue, "name": .text("Pat"), "operatorID": .text("op"),
                                     "addedIn2_1": .text("ignored")]
        let url = try h.archive([Backup.recordsEntry: try records(["Client": [client]])])
        try h.restore(url)
        let restored = try h.all(Client.self)
        #expect(restored.count == 1)
        #expect(restored.first?.id == id)
        #expect(restored.first?.name == "Pat")
        #expect(restored.first?.isActive == true)
        #expect(restored.first?.notes == "")
        #expect(restored.first?.tags == [])
    }

    @Test func aTamperedEntryFailsItsChecksumAndRestoresNothing() throws {
        let good = try records(["Client": [["id": UUID().backupValue, "name": .text("Pat")]]])
        let bad = try records(["Client": [["id": UUID().backupValue, "name": .text("Mallory")]]])
        let url = try h.archive([Backup.recordsEntry: bad]) { manifest in
            manifest.entries[Backup.recordsEntry] = Backup.sha256(good)
        }
        #expect(throws: Backup.Problem.self) { try h.restore(url) }
        #expect(try h.all(Client.self).isEmpty)
    }

    @Test func anAddedEntryIsCaught() throws {
        let url = try h.archive([Backup.recordsEntry: try records([:]), "photos/\(UUID().uuidString)": Data([1])]) {
            $0.entries = [Backup.recordsEntry: $0.entries[Backup.recordsEntry] ?? ""]
        }
        #expect(throws: Backup.Problem.self) { try h.open(url) }
    }

    @Test func aLinkToARecordNotInTheFileIsCaught() throws {
        let line: Backup.Record = ["id": UUID().backupValue, "proposal": UUID().backupValue]
        let url = try h.archive([Backup.recordsEntry: try records(["ProposalLineItem": [line]])])
        #expect(throws: Backup.Problem.self) { try h.open(url) }
        #expect(try h.all(ProposalLineItem.self).isEmpty)
    }

    @Test func aValueOfTheWrongKindIsCaughtBeforeAnythingIsAdded() throws {
        let ok: Backup.Record = ["id": UUID().backupValue, "name": .text("Fine")]
        let wrong: Backup.Record = ["id": UUID().backupValue, "totalVisits": .text("seven")]
        let url = try h.archive([Backup.recordsEntry: try records(["Client": [ok, wrong]])])
        #expect(throws: Backup.Problem.self) { try h.restore(url) }
        #expect(try h.all(Client.self).isEmpty)
    }

    @Test func aFileThatIsntABackupIsDamaged() throws {
        let url = h.folder.appending(path: "notes.plowrbackup")
        try Data("hello".utf8).write(to: url)
        #expect(throws: Backup.Problem.self) { try h.open(url) }
    }

    @Test func aJobPhotoWithoutItsPhotoIsCaught() throws {
        let photo: Backup.Record = ["id": UUID().backupValue, "caption": .text("Lost")]
        let url = try h.archive([Backup.recordsEntry: try records(["StopPhoto": [photo]])])
        #expect(throws: Backup.Problem.self) { try h.open(url) }
    }
}

/// Criterion 10: Add What's Missing, another sign-in, a failed save, a cancel.
@MainActor
struct BackupRestoreTests {
    let source: BackupHarness
    let target: BackupHarness

    init() throws {
        source = try BackupHarness()
        target = try BackupHarness()
    }

    /// An invoice with two lines and a payment, for client Dana.
    @discardableResult
    private func invoice(in h: BackupHarness, operatorID: String = "op") throws -> (Client, Proposal) {
        let client = Client(name: "Dana", phone: "", address: "", operatorID: operatorID)
        h.context.insert(client)
        let invoice = Proposal(operatorID: operatorID, client: client)
        invoice.invoiceNumber = "INV-1"
        invoice.notes = "From the backup"
        h.context.insert(invoice)
        for name in ["Mowing", "Edging"] {
            let line = ProposalLineItem(serviceName: name, zoneLabel: "", quantity: 1, unitType: "flat", unitPrice: 40)
            h.context.insert(line)
            line.proposal = invoice
        }
        let payment = Payment(amount: 80, method: "cash", receivedAt: Date(), operatorID: operatorID)
        h.context.insert(payment)
        payment.invoice = invoice
        try h.context.save()
        return (client, invoice)
    }

    @Test func addWhatsMissingSkipsAnExistingInvoiceAndItsLines() throws {
        let (client, invoice) = try invoice(in: source)
        let made = try source.backUp()
        // Here: the same invoice (by id), changed since, with one line of its own.
        let local = Proposal(operatorID: "op", client: Client(name: "x", phone: "", address: "", operatorID: "op"))
        local.id = invoice.id
        local.invoiceNumber = "INV-1"
        local.notes = "Changed here"
        target.context.insert(local)
        let mine = ProposalLineItem(serviceName: "Local line", zoneLabel: "", quantity: 1, unitType: "flat", unitPrice: 5)
        target.context.insert(mine)
        mine.proposal = local
        try target.context.save()

        let outcome = try target.restore(made.url)
        let documents = try target.all(Proposal.self)
        #expect(documents.count == 1)
        #expect(documents.first?.notes == "Changed here")
        #expect(documents.first?.lineItems?.map(\.serviceName) == ["Local line"])
        #expect(try target.all(ProposalLineItem.self).count == 1)
        #expect(try target.all(Payment.self).isEmpty)
        // The client wasn't here: it's added.
        #expect(try target.all(Client.self).map(\.id).contains(client.id))
        #expect(outcome.skipped["Proposal"] == 1)
        #expect(outcome.skipped["ProposalLineItem"] == 2)
        #expect(outcome.skipped["Payment"] == 1)
        #expect(outcome.restored["Client"] == 1)
    }

    @Test func restoringTwiceAddsNothingTheSecondTime() throws {
        try invoice(in: source)
        let made = try source.backUp()
        let first = try target.restore(made.url)
        let again = try target.restore(try source.backUp().url)
        #expect(first.restoredTotal == 5)
        #expect(again.restoredTotal == 0)
        #expect(again.skippedTotal == 5)
        #expect(try target.all(ProposalLineItem.self).count == 2)
    }

    @Test func anotherSignInsBackupGetsTheCurrentOperatorID() throws {
        try invoice(in: source, operatorID: "old-sign-in")
        let made = try source.backUp(operatorID: "old-sign-in")
        let opened = try target.open(made.url)
        #expect(opened.madeUnderAnotherSignIn(than: "op"))
        #expect(!opened.madeUnderAnotherSignIn(than: "old-sign-in"))
        try target.restore(made.url, operatorID: "op")
        #expect(try target.all(Client.self).map(\.operatorID) == ["op"])
        #expect(try target.all(Proposal.self).map(\.operatorID) == ["op"])
        #expect(try target.all(Payment.self).map(\.operatorID) == ["op"])
    }

    @Test func aFailedRecordSaveLeavesTheStoreAsItWas() throws {
        try invoice(in: source)
        let made = try source.backUp()
        let mine = Client(name: "Already here", phone: "", address: "", operatorID: "op")
        target.context.insert(mine)
        try target.context.save()
        struct Full: Error {}
        #expect(throws: Backup.Problem.couldNotSave) {
            try target.restore(made.url, save: { _ in throw Full() })
        }
        #expect(try target.all(Client.self).map(\.name) == ["Already here"])
        #expect(try target.all(Proposal.self).isEmpty)
        #expect(try target.all(ProposalLineItem.self).isEmpty)
        #expect(BackupDuplicates.restored(defaults: target.defaults, now: BackupHarness.madeAt) == nil)
    }

    @Test func aCancelledExportLeavesNoTempFile() throws {
        try invoice(in: source)
        var calls = 0
        #expect(throws: Backup.Problem.cancelled) {
            try source.backUp(checkCancelled: {
                calls += 1
                if calls == 4 { throw CancellationError() }
            })
        }
        #expect(calls == 4)
        #expect(source.filesLeft(in: "out").isEmpty)
    }

    @Test func aFinishedExportLeavesOnlyTheBackup() throws {
        try invoice(in: source)
        let made = try source.backUp()
        #expect(source.filesLeft(in: "out") == [made.url.lastPathComponent])
        #expect(made.url.pathExtension == "plowrbackup")
    }

    @Test func anEmptyAppsProfileIsFilledNotDoubled() throws {
        let profile = BusinessProfile(operatorID: "op")
        profile.companyName = "Acme"
        profile.defaultTaxRate = 8
        source.context.insert(profile)
        try source.context.save()
        let made = try source.backUp()
        let setup = BusinessProfile(operatorID: "op")
        setup.phone = "555-0100"
        target.context.insert(setup)
        try target.context.save()
        let outcome = try target.restore(made.url)
        let profiles = try target.all(BusinessProfile.self)
        #expect(profiles.count == 1)
        #expect(profiles.first?.companyName == "Acme")
        #expect(profiles.first?.phone == "555-0100")
        #expect(outcome.profileFilled)
    }

    @Test func anAppWithDataKeepsItsOwnProfile() throws {
        let profile = BusinessProfile(operatorID: "op")
        profile.companyName = "Acme"
        source.context.insert(profile)
        try source.context.save()
        let made = try source.backUp()
        let mine = BusinessProfile(operatorID: "op")
        target.context.insert(mine)
        target.context.insert(Client(name: "Here", phone: "", address: "", operatorID: "op"))
        try target.context.save()
        let outcome = try target.restore(made.url)
        #expect(try target.all(BusinessProfile.self).map(\.companyName) == [""])
        #expect(!outcome.profileFilled)
        #expect(outcome.skipped["BusinessProfile"] == 1)
    }

    @Test func aRestoreIsRememberedForTheSweep() throws {
        try invoice(in: source)
        try target.restore(try source.backUp().url)
        let marked = BackupDuplicates.restored(defaults: target.defaults, now: BackupHarness.madeAt)
        #expect(marked?.count == 5)
    }
}

/// Criterion 5: the duplicate sweep.
@MainActor
struct BackupDuplicatesTests {
    let h: BackupHarness
    let now = Date(timeIntervalSinceReferenceDate: 820_000_000)

    init() throws { h = try BackupHarness() }

    private func mark(_ models: [any PersistentModel], at date: Date? = nil) {
        BackupDuplicates.markRestored(models.map(\.persistentModelID), at: date ?? now, defaults: h.defaults)
    }

    @Test func theRestoredCopyOfARecordGoes() throws {
        let fromICloud = Client(name: "Dana (iCloud)", phone: "", address: "", operatorID: "op")
        let restored = Client(name: "Dana (restored)", phone: "", address: "", operatorID: "op")
        restored.id = fromICloud.id
        let unrelated = Client(name: "Other, restored", phone: "", address: "", operatorID: "op")
        for client in [fromICloud, restored, unrelated] { h.context.insert(client) }
        try h.context.save()
        mark([restored, unrelated])
        #expect(BackupDuplicates.sweep(in: h.context, defaults: h.defaults, now: now) == 1)
        #expect(try h.all(Client.self).map(\.name).sorted() == ["Dana (iCloud)", "Other, restored"])
    }

    @Test func nothingHappensWithoutARestore() throws {
        let one = Client(name: "One", phone: "", address: "", operatorID: "op")
        let two = Client(name: "Two", phone: "", address: "", operatorID: "op")
        two.id = one.id
        h.context.insert(one)
        h.context.insert(two)
        try h.context.save()
        #expect(BackupDuplicates.sweep(in: h.context, defaults: h.defaults, now: now) == 0)
        #expect(try h.all(Client.self).count == 2)
    }

    @Test func nothingHappensThirtyDaysAfterTheRestore() throws {
        let one = Client(name: "One", phone: "", address: "", operatorID: "op")
        let two = Client(name: "Two", phone: "", address: "", operatorID: "op")
        two.id = one.id
        h.context.insert(one)
        h.context.insert(two)
        try h.context.save()
        mark([two], at: now.addingTimeInterval(-BackupDuplicates.keptFor - 1))
        #expect(BackupDuplicates.sweep(in: h.context, defaults: h.defaults, now: now) == 0)
        #expect(try h.all(Client.self).count == 2)
        // And the list is forgotten.
        #expect(h.defaults.object(forKey: BackupDuplicates.restoredKey) == nil)
    }

    @Test func twoRestoredCopiesAreBothKept() throws {
        let one = Client(name: "One", phone: "", address: "", operatorID: "op")
        let two = Client(name: "Two", phone: "", address: "", operatorID: "op")
        two.id = one.id
        h.context.insert(one)
        h.context.insert(two)
        try h.context.save()
        mark([one, two])
        #expect(BackupDuplicates.sweep(in: h.context, defaults: h.defaults, now: now) == 0)
        #expect(try h.all(Client.self).count == 2)
    }

    @Test func aRestoredParentTakesItsCascadedChildrenWithIt() throws {
        let client = Client(name: "iCloud", phone: "", address: "", operatorID: "op")
        let zone = PropertyZone(label: "Front")
        let copy = Client(name: "restored", phone: "", address: "", operatorID: "op")
        copy.id = client.id
        let zoneCopy = PropertyZone(label: "Front copy")
        zoneCopy.id = zone.id
        h.context.insert(client)
        h.context.insert(copy)
        h.context.insert(zone)
        h.context.insert(zoneCopy)
        zone.client = client
        zoneCopy.client = copy
        try h.context.save()
        mark([copy, zoneCopy])
        BackupDuplicates.sweep(in: h.context, defaults: h.defaults, now: now)
        #expect(try h.all(Client.self).map(\.name) == ["iCloud"])
        let zones = try h.all(PropertyZone.self)
        #expect(zones.map(\.label) == ["Front"])
        #expect(zones.first?.client?.name == "iCloud")
    }

    @Test func aNullifiedContractCopyIsSweptToo() throws {
        let client = Client(name: "iCloud", phone: "", address: "", operatorID: "op")
        let contract = Contract(name: "Season", startDate: now, endDate: now, operatorID: "op")
        let copy = Client(name: "restored", phone: "", address: "", operatorID: "op")
        copy.id = client.id
        let contractCopy = Contract(name: "Season copy", startDate: now, endDate: now, operatorID: "op")
        contractCopy.id = contract.id
        h.context.insert(client)
        h.context.insert(copy)
        h.context.insert(contract)
        h.context.insert(contractCopy)
        contract.client = client
        contractCopy.client = copy
        try h.context.save()
        mark([copy, contractCopy])
        BackupDuplicates.sweep(in: h.context, defaults: h.defaults, now: now)
        #expect(try h.all(Client.self).map(\.name) == ["iCloud"])
        let contracts = try h.all(Contract.self)
        #expect(contracts.map(\.name) == ["Season"])
        #expect(contracts.first?.client?.name == "iCloud")
    }

    /// A restore followed by the same records arriving from iCloud: the
    /// sweep that runs after the restore leaves one of each.
    @Test func aRestoreThenICloudsCopyLeavesOne() throws {
        let source = try BackupHarness()
        let client = Client(name: "Dana", phone: "", address: "", operatorID: "op")
        source.context.insert(client)
        try source.context.save()
        let made = try source.backUp()
        try h.restore(made.url)
        // iCloud brings the same client afterwards.
        let fromICloud = Client(name: "Dana", phone: "", address: "", operatorID: "op")
        fromICloud.id = client.id
        h.context.insert(fromICloud)
        try h.context.save()
        #expect(try h.all(Client.self).count == 2)
        BackupDuplicates.sweep(in: ModelContext(h.container), defaults: h.defaults, now: BackupHarness.madeAt)
        let left = try h.all(Client.self)
        #expect(left.count == 1)
        #expect(left.first?.persistentModelID == fromICloud.persistentModelID)
    }
}

/// Criterion 7: when Restore may start.
struct BackupRestoreGateTests {
    @Test(arguments: [
        // route, account, sync on, import finished → state
        (true, true, true, true, BackupRestoreGate.State.endRouteFirst),
        (true, false, false, false, .endRouteFirst),
        (false, true, true, false, .waitingForICloud),
        (false, true, true, true, .ready),
        (false, false, true, false, .ready),
        (false, true, false, false, .ready),
        (false, false, false, false, .ready)
    ])
    func theRule(_ route: Bool, _ account: Bool, _ sync: Bool, _ imported: Bool, _ expected: BackupRestoreGate.State) {
        #expect(BackupRestoreGate.state(routeRunning: route, accountAvailable: account, syncOnHere: sync,
                                        importFinishedThisLaunch: imported) == expected)
    }

    @Test func anImportFinishedThisLaunch() {
        let launch = Date(timeIntervalSinceReferenceDate: 1000)
        #expect(BackupRestoreGate.importFinishedThisLaunch(importEnded: true, lastImport: nil, launchedAt: launch))
        #expect(BackupRestoreGate.importFinishedThisLaunch(importEnded: false, lastImport: launch.addingTimeInterval(5),
                                                           launchedAt: launch))
        // Last launch's import doesn't count.
        #expect(!BackupRestoreGate.importFinishedThisLaunch(importEnded: false, lastImport: launch.addingTimeInterval(-5),
                                                            launchedAt: launch))
        #expect(!BackupRestoreGate.importFinishedThisLaunch(importEnded: false, lastImport: nil, launchedAt: launch))
        #expect(BackupRestoreGate.State.waitingForICloud.message == "Waiting for iCloud to finish…")
        #expect(BackupRestoreGate.State.endRouteFirst.message == "End the route first.")
    }
}

/// Criterion 8, and PlowR's own copies of a backup.
@MainActor
struct BackupWordingAndFilesTests {
    @Test func deleteDataSaysWhereABackupIs() {
        let lines = DeleteDataCopy.exportLines.joined(separator: " ")
        #expect(lines.contains("can't be loaded back into PlowR"))
        #expect(lines.contains("Back Up to a File"))
        #expect(DeleteDataCopy.deleteEverythingLines.contains(DeleteDataCopy.backupFilesLine))
        #expect(DeleteDataCopy.removeLines(syncOff: true).contains(DeleteDataCopy.backupFilesLine))
        #expect(DeleteDataCopy.backupFilesLine.contains("PlowR can't reach them"))
    }

    @Test func helpSaysTheFileIsntEncrypted() throws {
        let topic = HelpGuide.shared.topics.first { $0.id == "backup" }
        #expect(topic?.title == "Back up and restore")
        #expect(topic?.note?.contains("isn't encrypted") == true)
        #expect(topic?.note?.contains("clients' names") == true)
    }

    @Test func backupCopiesAreRemovedWithTheSharedFiles() throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: "BackupShared-\(UUID().uuidString)")
        let work = folder.appending(path: Backup.workFolderName)
        try FileManager.default.createDirectory(at: work.appending(path: "x"), withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        try Data([0]).write(to: folder.appending(path: "PlowR Backup 2026-11-30.plowrbackup"))
        try Data([0]).write(to: work.appending(path: "x/records.json"))
        try Data([0]).write(to: folder.appending(path: "keep.txt"))
        #expect(AccountEraser.removeSharedFiles(in: folder) == 2)
        #expect(try FileManager.default.contentsOfDirectory(atPath: folder.path) == ["keep.txt"])
    }

    @Test func theFileIsNamedForTheDay() {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "America/New_York") ?? .current
        // Late evening in New York is already the next day in UTC.
        let date = calendar.date(from: DateComponents(year: 2026, month: 11, day: 30, hour: 23)) ?? .distantPast
        #expect(Backup.fileName(on: date, calendar: calendar) == "PlowR Backup 2026-11-30.plowrbackup")
    }
}
