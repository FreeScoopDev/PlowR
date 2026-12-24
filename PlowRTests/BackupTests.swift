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
    /// iCloud's key-value storage, in memory: two harnesses given the same
    /// one are two devices on one iCloud account.
    let markers: MemoryMarkerStore
    /// This install's Keychain, in memory: it outlives a wipe of `defaults`.
    let tokens: MemoryTokenStore

    init(markers: MemoryMarkerStore = MemoryMarkerStore(), tokens: MemoryTokenStore = MemoryTokenStore()) throws {
        self.markers = markers
        self.tokens = tokens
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

    /// The restore's list file, this harness's token (in its preferences) and the markers.
    var ledger: BackupLedger {
        BackupLedger(file: folder.appending(path: "ledger").appending(path: BackupLedger.fileName), tokens: tokens,
                     markers: markers)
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
    func restore(_ file: URL, operatorID: String = "op", startFresh: Bool = false, now: Date = BackupHarness.madeAt,
                 save: (ModelContext) throws -> Void = { try $0.save() },
                 checkCancelled: () throws -> Void = {}) throws -> BackupRestore.Outcome {
        try restore(try open(file), operatorID: operatorID, startFresh: startFresh, now: now, save: save,
                    checkCancelled: checkCancelled)
    }

    @discardableResult
    func restore(_ opened: BackupRestore.Opened, operatorID: String = "op", startFresh: Bool = false,
                 now: Date = BackupHarness.madeAt,
                 save: (ModelContext) throws -> Void = { try $0.save() },
                 checkCancelled: () throws -> Void = {}) throws -> BackupRestore.Outcome {
        try BackupRestore.restore(opened, container: container, operatorID: operatorID, startFresh: startFresh,
                                  defaults: defaults, ledger: ledger, now: now, save: save, checkCancelled: checkCancelled,
                                  progress: { _ in })
    }

    /// Marks `models` as a restore here inserted them, at `now`.
    func markRestored(_ models: [any PersistentModel], at now: Date) throws {
        var list = try #require(ledger.starting(operatorID: "op", now: now))
        list.ids += models.compactMap { BackupDuplicates.key($0.persistentModelID) }
        try ledger.write(list)
    }

    /// Records arriving from iCloud: each record of `opened` inserted as it
    /// is (its own id, linked to the others that arrive with it), not as a
    /// restore, so nothing here marks them restored and nothing is skipped.
    func arrive(_ opened: BackupRestore.Opened) throws {
        var made: [String: [UUID: any PersistentModel]] = [:]
        var all: [(table: any BackupTableKind, record: Backup.Record, model: any PersistentModel)] = []
        for table in Backup.tables {
            for record in opened.records[table.name] ?? [] {
                guard let value = record["id"], let id = try? UUID(backupValue: value) else { continue }
                let model = try table.make(record, operatorID: "op")
                made[table.name, default: [:]][id] = model
                all.append((table, record, model))
            }
        }
        for item in all { item.table.insert(item.model, into: context) }
        for item in all { item.table.link(item.model, record: item.record, to: made) }
        try context.save()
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
    let record: ServiceRecord, property: Property, text: SentText, contract: Contract, check: TriggerCheck, missed: MissedStop
    let expense: Expense, trip: MileageEntry

    /// 2.5 MB: over two of the reader's 1 MiB chunks, and not a whole number of them.
    static let photoBytes = Data((0..<2_500_000).map { UInt8(($0 &* 31 &+ $0 / 4099) % 251) })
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
        route.createdAt = day(8); route.sharedWithCrew = false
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
        photo.capturedAt = day(23); photo.captureSourceRaw = "camera"; photo.crewReportID = "report-1"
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
        record.runDay = day(31.5)
        record.stopID = "stop-1"; record.visitID = "v-1"; record.isBillable = false; record.invoiceID = "inv-1"
        record.createdAt = day(31)
        record.performedByID = "_helper"; record.performedByName = "Mike"; record.crewReportID = "report-1"
        record.crewReportData = Data("{}".utf8); record.crewReviewRaw = "changed"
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
        check.performedByID = "_helper"; check.performedByName = "Mike"; check.crewReportRevision = 4
        ctx.insert(check)

        missed = MissedStop(operatorID: "op", clientID: "client-x", clientName: "Dana", placeID: "main", day: day(40))
        missed.address = "9 Side St"; missed.reportedAt = day(41); missed.arrivedAt = day(42); missed.reason = "Gate locked"
        missed.note = "Called"; missed.runID = "run-1"; missed.stopID = "stop-2"; missed.routeID = "route-x"
        missed.routeName = "North"; missed.performedByID = "_helper"; missed.performedByName = "Mike"
        missed.createdAt = day(43); missed.crewReportRevision = 5
        ctx.insert(missed)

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
        .init("id", \.id), .init("name", \.name), .init("operatorID", \.operatorID), .init("createdAt", \.createdAt),
        .init("sharedWithCrew", \.sharedWithCrew)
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
        .init("captureSourceRaw", \.captureSourceRaw), .init("imageData", \.imageData),
        .init("crewReportID", \.crewReportID)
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
        .init("runDay", \.runDay),
        .init("visitID", \.visitID), .init("isBillable", \.isBillable), .init("invoiceID", \.invoiceID),
        .init("createdAt", \.createdAt), .init("performedByID", \.performedByID),
        .init("performedByName", \.performedByName), .init("crewReportID", \.crewReportID),
        .init("crewReportData", \.crewReportData), .init("crewReviewRaw", \.crewReviewRaw)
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
        .init("note", \.note), .init("createdAt", \.createdAt), .init("performedByID", \.performedByID),
        .init("performedByName", \.performedByName), .init("crewReportRevision", \.crewReportRevision)
    ]
    private static let missedFields: [Field<MissedStop>] = [
        .init("id", \.id), .init("operatorID", \.operatorID), .init("clientID", \.clientID),
        .init("clientName", \.clientName), .init("placeID", \.placeID), .init("address", \.address), .init("day", \.day),
        .init("reportedAt", \.reportedAt), .init("arrivedAt", \.arrivedAt), .init("reason", \.reason),
        .init("note", \.note), .init("runID", \.runID), .init("stopID", \.stopID), .init("routeID", \.routeID),
        .init("routeName", \.routeName), .init("performedByID", \.performedByID),
        .init("performedByName", \.performedByName), .init("crewReportRevision", \.crewReportRevision),
        .init("createdAt", \.createdAt)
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
                "TriggerCheck": names(checkFields), "MissedStop": names(missedFields),
                "Expense": names(expenseFields), "MileageEntry": names(tripFields)]
    }

    /// The test's lists cover every attribute the schema has, for all 22.
    @Test func theTestsListsCoverTheSchema() {
        let schema = Schema(PlowRApp.models)
        #expect(schema.entities.count == 22)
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
        #expect(Self.photoBytes.count > 2 * BackupArchiveReader.chunk)
        let made = try source.backUp()
        let outcome = try target.restore(made.url)
        #expect(outcome.restoredTotal == 22)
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
        compare(missed, Self.missedFields, in: try target.all(MissedStop.self), id: \.id)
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

    /// A to-many list counted as covered (`rebuilt`) is really rebuilt: the
    /// model at its other end has a link (BackupParent) back to this one,
    /// under the inverse's name. A name merely typed into `rebuilt` fails
    /// (critic round 1, m4).
    @Test func everyRebuiltListHasALinkBack() {
        let schema = Schema(PlowRApp.models)
        for entity in schema.entities {
            guard let table = Backup.table(named: entity.name) else { continue }
            for name in table.rebuiltNames {
                guard let relationship = entity.relationships.first(where: { $0.name == name }) else {
                    Issue.record("\(entity.name).\(name) is rebuilt but isn't a relationship")
                    continue
                }
                let destination = schema.entities.first { $0.name == relationship.destination }
                let inverse = relationship.inverseName ?? destination?.relationships.first {
                    $0.destination == entity.name && ($0.inverseName == name || $0.inverseName == nil)
                }?.name
                guard let inverse, let child = Backup.table(named: relationship.destination) else {
                    Issue.record("\(entity.name).\(name) has no inverse or no table for \(relationship.destination)")
                    continue
                }
                #expect(child.parentModels[inverse] == entity.name,
                        "\(relationship.destination) has no link \(inverse) back to \(entity.name) for \(name)")
            }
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

    /// A job from a backup made before jobs kept their run's day: restored
    /// with none, not given one.
    @Test func anOlderBackupsJobHasNoRunDay() throws {
        let id = UUID()
        let job: Backup.Record = ["id": id.backupValue, "operatorID": .text("op"), "runID": .text("run-1"),
                                  "sourceKey": .text("stop:run-1:stop-1")]
        let url = try h.archive([Backup.recordsEntry: try records(["ServiceRecord": [job]])])
        try h.restore(url)
        let restored = try h.all(ServiceRecord.self)
        #expect(restored.map(\.id) == [id])
        #expect(restored.first?.runID == "run-1")
        #expect(restored.first?.runDay == nil)
    }

    /// A stop a helper passed, from a backup made before its report's version
    /// was kept: restored, and it doesn't say which it was.
    @Test func anOlderBackupsPassedStopsHaveNoVersion() throws {
        let check: Backup.Record = ["id": UUID().backupValue, "operatorID": .text("op"), "note": .text("An inch")]
        let missed: Backup.Record = ["id": UUID().backupValue, "operatorID": .text("op"), "reason": .text("Gate locked")]
        let url = try h.archive([Backup.recordsEntry: try records(["TriggerCheck": [check], "MissedStop": [missed]])])
        try h.restore(url)
        let checks = try h.all(TriggerCheck.self), stops = try h.all(MissedStop.self)
        #expect(checks.map(\.note) == ["An inch"] && checks.map(\.crewReportRevision) == [0])
        #expect(stops.map(\.reason) == ["Gate locked"] && stops.map(\.crewReportRevision) == [0])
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
        // The context the save failed in, saved again later (as anything
        // holding it might): only the rollback leaves nothing in it to save.
        var failed: ModelContext?
        #expect(throws: Backup.Problem.couldNotSave) {
            try target.restore(made.url, save: { context in
                failed = context
                throw Full()
            })
        }
        try failed?.save()
        #expect(try target.all(Client.self).map(\.name) == ["Already here"])
        #expect(try target.all(Proposal.self).isEmpty)
        #expect(try target.all(ProposalLineItem.self).isEmpty)
        #expect(target.ledger.list(now: BackupHarness.madeAt) == nil)
        // The marker that went up before the save is taken down again.
        #expect(BackupMarkers.all(in: target.markers).isEmpty)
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
        let list = target.ledger.list(now: BackupHarness.madeAt)
        #expect(list?.ids.count == 5)
        #expect(list?.operatorID == "op")
        #expect(list?.token == BackupMarkers.token(in: target.tokens))
        // In the file, not in preferences.
        #expect(target.defaults.dictionaryRepresentation().keys.filter { $0.hasPrefix("backupRestored") }.isEmpty)
        // And the marker for the other devices.
        let markers = BackupMarkers.all(in: target.markers)
        #expect(markers.count == 1)
        #expect(markers.first?.operatorID == "op")
        #expect(markers.first?.restoredAt == BackupHarness.madeAt)
        #expect(markers.first?.madeAt == BackupHarness.madeAt)
    }
}

/// Criterion 5: the duplicate sweep.
@MainActor
struct BackupDuplicatesTests {
    let h: BackupHarness
    let now = Date(timeIntervalSinceReferenceDate: 820_000_000)

    init() throws { h = try BackupHarness() }

    private func mark(_ models: [any PersistentModel], at date: Date? = nil) {
        // A day before, by default: a restore that old may be swept.
        try? h.markRestored(models, at: date ?? now.addingTimeInterval(-BackupMarkers.settleTime))
    }

    @discardableResult
    private func sweep(_ context: ModelContext? = nil, now: Date? = nil) -> Int {
        BackupDuplicates.sweep(in: context ?? h.context, ledger: h.ledger, now: now ?? self.now)
    }

    @Test func theRestoredCopyOfARecordGoes() throws {
        let fromICloud = Client(name: "Dana (iCloud)", phone: "", address: "", operatorID: "op")
        let restored = Client(name: "Dana (restored)", phone: "", address: "", operatorID: "op")
        restored.id = fromICloud.id
        let unrelated = Client(name: "Other, restored", phone: "", address: "", operatorID: "op")
        for client in [fromICloud, restored, unrelated] { h.context.insert(client) }
        try h.context.save()
        mark([restored, unrelated])
        #expect(sweep() == 1)
        #expect(try h.all(Client.self).map(\.name).sorted() == ["Dana (iCloud)", "Other, restored"])
    }

    @Test func nothingHappensWithoutARestore() throws {
        let one = Client(name: "One", phone: "", address: "", operatorID: "op")
        let two = Client(name: "Two", phone: "", address: "", operatorID: "op")
        two.id = one.id
        h.context.insert(one)
        h.context.insert(two)
        try h.context.save()
        #expect(sweep() == 0)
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
        #expect(sweep() == 0)
        #expect(try h.all(Client.self).count == 2)
        // And the list is forgotten.
        #expect(!FileManager.default.fileExists(atPath: h.ledger.file.path))
    }

    @Test func twoRestoredCopiesAreBothKept() throws {
        let one = Client(name: "One", phone: "", address: "", operatorID: "op")
        let two = Client(name: "Two", phone: "", address: "", operatorID: "op")
        two.id = one.id
        h.context.insert(one)
        h.context.insert(two)
        try h.context.save()
        mark([one, two])
        #expect(sweep() == 0)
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
        sweep()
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
        sweep()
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
        sweep(ModelContext(h.container), now: BackupHarness.madeAt.addingTimeInterval(BackupMarkers.settleTime))
        let left = try h.all(Client.self)
        #expect(left.count == 1)
        #expect(left.first?.persistentModelID == fromICloud.persistentModelID)
    }
}

/// Criterion 7: when Restore may start.
@MainActor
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

    /// Only an import that succeeded: a failed one (a new phone on a poor
    /// connection) proves nothing about what's here (critic round 1, M1).
    @Test func anImportSucceededThisLaunch() {
        let launch = Date(timeIntervalSinceReferenceDate: 1000)
        #expect(BackupRestoreGate.importFinishedThisLaunch(importSucceeded: true, lastImport: nil, launchedAt: launch))
        // SyncHealth keeps only a successful import's time.
        #expect(BackupRestoreGate.importFinishedThisLaunch(importSucceeded: false,
                                                           lastImport: launch.addingTimeInterval(5), launchedAt: launch))
        // Last launch's import doesn't count.
        #expect(!BackupRestoreGate.importFinishedThisLaunch(importSucceeded: false,
                                                            lastImport: launch.addingTimeInterval(-5), launchedAt: launch))
        #expect(!BackupRestoreGate.importFinishedThisLaunch(importSucceeded: false, lastImport: nil, launchedAt: launch))
        // The watch's own flags: a failed import ends setup's wait, not this one.
        let watch = CloudImportWatch(health: SyncHealth(defaults: UserDefaults(suiteName: "gate-\(UUID())") ?? .standard))
        watch.record(importEnded: true, succeeded: false)
        #expect(watch.importEnded)
        #expect(!BackupRestoreGate.importFinishedThisLaunch(watch, lastImport: nil))
        watch.record(importEnded: true, succeeded: true)
        #expect(BackupRestoreGate.importFinishedThisLaunch(watch, lastImport: nil))
        #expect(BackupRestoreGate.State.waitingForICloud.message == "Waiting for iCloud to finish…")
    }

    /// Another device restored this business under a day ago: refused, and said plainly.
    @Test func anotherDevicesRecentRestoreIsWaitedFor() {
        let then = Date(timeIntervalSinceReferenceDate: 900_000_000)
        let state = BackupRestoreGate.state(routeRunning: false, accountAvailable: true, syncOnHere: true,
                                            importFinishedThisLaunch: true, restoredElsewhereAt: then)
        #expect(state == .restoredElsewhere(then))
        #expect(state.message?.hasPrefix("Restored on another device on ") == true)
        #expect(state.message?.hasSuffix(". Wait for iCloud to bring it here.") == true)
        // A route still comes first; and with sync off here nothing is on its way.
        #expect(BackupRestoreGate.state(routeRunning: true, accountAvailable: true, syncOnHere: true,
                                        importFinishedThisLaunch: true, restoredElsewhereAt: then) == .endRouteFirst)
        #expect(BackupRestoreGate.state(routeRunning: false, accountAvailable: true, syncOnHere: false,
                                        importFinishedThisLaunch: true, restoredElsewhereAt: then) == .ready)
        #expect(BackupRestoreGate.oneDeviceLine == "Restore on one device only; your others get it from iCloud.")
    }

    /// The marker read: another install's restore of this business, under a day old.
    @Test func whatCountsAsAnotherDevicesRestore() throws {
        let now = Date(timeIntervalSinceReferenceDate: 900_000_000)
        let h = try BackupHarness()
        let store = h.markers
        let mine = try #require(BackupMarkers.token(in: h.tokens))
        func put(_ token: String, _ operatorID: String, hoursAgo: Double) {
            let at = now.addingTimeInterval(-hoursAgo * 3600)
            let marker = BackupRestoreMarker(operatorID: operatorID, token: token, firstRestoredAt: at, restoredAt: at,
                                             madeAt: at)
            store.set(BackupMarkers.encoded(marker), forKey: BackupMarkers.key(token: token))
        }
        put(mine, "op", hoursAgo: 1)
        put("other-business", "someone-else", hoursAgo: 1)
        put("old", "op", hoursAgo: 25)
        #expect(BackupMarkers.restoredElsewhere(h.ledger, operatorID: "op", now: now) == nil)
        put("phone", "op", hoursAgo: 2)
        #expect(BackupMarkers.restoredElsewhere(h.ledger, operatorID: "op", now: now) == now.addingTimeInterval(-2 * 3600))
        // The token is made once and kept, and survives a wipe of preferences.
        h.defaults.removePersistentDomain(forName: h.suite)
        #expect(BackupMarkers.token(in: h.tokens) == mine)
        // A locked Keychain gives no token, rather than a new one.
        #expect(BackupMarkers.token(in: LockedTokens()) == nil)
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
        // The backup row says it loads back, and what isn't in it.
        let backup = DeleteDataCopy.backupLines.joined(separator: " ")
        #expect(backup.contains("Restore from a File"))
        #expect(backup.contains("aren't in it"))
        // Delete Everything's last question names the only way back.
        #expect(DeleteDataCopy.deleteEverythingConfirmation(crewZoneKnown: false).contains("can't be undone"))
        #expect(DeleteDataCopy.deleteEverythingConfirmation(crewZoneKnown: false).contains("backup file"))
        #expect(DeleteDataCopy.deleteEverythingLines(crewZoneKnown: false).contains(DeleteDataCopy.backupFilesLine))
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

/// The sweep and a restored parent's children (critic round 1, C1): a child
/// with no twin moves to the copy that's kept; only twinned children go.
@MainActor
struct BackupSweepChildrenTests {
    let h: BackupHarness
    let now = Date(timeIntervalSinceReferenceDate: 820_000_000)

    init() throws { h = try BackupHarness() }

    /// An invoice that came from iCloud (kept) and its restored copy, each
    /// with the same line (twins).
    private func invoices() throws -> (kept: Proposal, copy: Proposal, copyLine: ProposalLineItem) {
        let client = Client(name: "Dana", phone: "", address: "", operatorID: "op")
        h.context.insert(client)
        let kept = Proposal(operatorID: "op", client: client)
        kept.notes = "kept"
        let copy = Proposal(operatorID: "op", client: client)
        copy.id = kept.id
        copy.notes = "restored copy"
        let line = ProposalLineItem(serviceName: "Mowing", zoneLabel: "", quantity: 1, unitType: "flat", unitPrice: 40)
        let copyLine = ProposalLineItem(serviceName: "Mowing copy", zoneLabel: "", quantity: 1, unitType: "flat",
                                        unitPrice: 40)
        copyLine.id = line.id
        for model in [kept, copy] as [any PersistentModel] { h.context.insert(model) }
        h.context.insert(line)
        h.context.insert(copyLine)
        line.proposal = kept
        copyLine.proposal = copy
        try h.context.save()
        return (kept, copy, copyLine)
    }

    private func payment(on invoice: Proposal, _ amount: Double) throws -> Payment {
        let payment = Payment(amount: amount, method: "cash", receivedAt: now, operatorID: "op")
        h.context.insert(payment)
        payment.invoice = invoice
        try h.context.save()
        return payment
    }

    /// A payment recorded on the restored copy after the restore: it isn't
    /// a restored record, and nothing else has it.
    @Test func aPaymentRecordedAfterTheRestoreMovesToTheKeptInvoice() throws {
        let (kept, copy, copyLine) = try invoices()
        _ = try payment(on: copy, 25)
        try h.markRestored([copy, copyLine], at: now.addingTimeInterval(-BackupMarkers.settleTime))
        BackupDuplicates.sweep(in: h.context, ledger: h.ledger, now: now)
        let documents = try h.all(Proposal.self)
        #expect(documents.map(\.notes) == ["kept"])
        let payments = try h.all(Payment.self)
        #expect(payments.map(\.amount) == [25])
        #expect(payments.first?.invoice?.persistentModelID == kept.persistentModelID)
        // The twinned line went with the copy; the kept one stays.
        #expect(try h.all(ProposalLineItem.self).map(\.serviceName) == ["Mowing"])
    }

    /// A restored payment that iCloud had lost: restored, but no twin.
    @Test func aRestoredPaymentWithNoTwinMovesToTheKeptInvoice() throws {
        let (kept, copy, copyLine) = try invoices()
        let restored = try payment(on: copy, 60)
        try h.markRestored([copy, copyLine, restored], at: now.addingTimeInterval(-BackupMarkers.settleTime))
        BackupDuplicates.sweep(in: h.context, ledger: h.ledger, now: now)
        let payments = try h.all(Payment.self)
        #expect(payments.map(\.amount) == [60])
        #expect(payments.first?.invoice?.persistentModelID == kept.persistentModelID)
    }

    /// A nullified child (a contract) with no twin moves to the kept client too.
    @Test func aContractWithNoTwinMovesToTheKeptClient() throws {
        let client = Client(name: "iCloud", phone: "", address: "", operatorID: "op")
        let copy = Client(name: "restored", phone: "", address: "", operatorID: "op")
        copy.id = client.id
        let contract = Contract(name: "Only on the copy", startDate: now, endDate: now, operatorID: "op")
        for model in [client, copy, contract] as [any PersistentModel] { h.context.insert(model) }
        contract.client = copy
        try h.context.save()
        try h.markRestored([copy, contract], at: now.addingTimeInterval(-BackupMarkers.settleTime))
        BackupDuplicates.sweep(in: h.context, ledger: h.ledger, now: now)
        #expect(try h.all(Client.self).map(\.name) == ["iCloud"])
        let contracts = try h.all(Contract.self)
        #expect(contracts.map(\.name) == ["Only on the copy"])
        #expect(contracts.first?.client?.name == "iCloud")
    }
}

/// The same backup restored on two devices before either's upload arrived
/// (critic round 1, C2): each gets the other's copies, both sweep, and a
/// copy of every record is still somewhere.
@MainActor
struct BackupTwoDevicesTests {
    let source: BackupHarness
    let t1 = Date(timeIntervalSinceReferenceDate: 815_000_000)
    var t2: Date { t1.addingTimeInterval(600) }
    /// A day and an hour after the first restore: past the minimum age.
    var later: Date { t1.addingTimeInterval(BackupMarkers.settleTime + 3600) }
    /// What the backup holds, by model.
    var expected: [String: Set<UUID>] = [:]

    init() throws {
        source = try BackupHarness()
        let ctx = source.context
        let client = Client(name: "Dana", phone: "", address: "", operatorID: "op")
        ctx.insert(client)
        let zone = PropertyZone(label: "Front")
        ctx.insert(zone)
        zone.client = client
        let contract = Contract(name: "Season", startDate: t1, endDate: t1, operatorID: "op")
        ctx.insert(contract)
        contract.client = client
        let invoice = Proposal(operatorID: "op", client: client)
        invoice.invoiceNumber = "INV-1"
        ctx.insert(invoice)
        let line = ProposalLineItem(serviceName: "Mowing", zoneLabel: "", quantity: 1, unitType: "flat", unitPrice: 40)
        ctx.insert(line)
        line.proposal = invoice
        let payment = Payment(amount: 40, method: "cash", receivedAt: t1, operatorID: "op")
        ctx.insert(payment)
        payment.invoice = invoice
        try ctx.save()
        expected = ["Client": [client.id], "PropertyZone": [zone.id], "Contract": [contract.id],
                    "Proposal": [invoice.id], "ProposalLineItem": [line.id], "Payment": [payment.id]]
    }

    /// `h`'s own restored objects still there, by model and id: what the
    /// other device ends up with too once deletes have synced (each
    /// device's copies of the other's are those same records).
    private func own(_ h: BackupHarness) throws -> [String: Set<UUID>] {
        let list = Set(h.ledger.list(now: later)?.ids ?? [])
        func ids<M: PersistentModel>(_ type: M.Type, _ id: KeyPath<M, UUID>) throws -> Set<UUID> {
            Set(try h.all(M.self).filter { BackupDuplicates.key($0.persistentModelID).map(list.contains) ?? false }
                .map { $0[keyPath: id] })
        }
        return ["Client": try ids(Client.self, \.id), "PropertyZone": try ids(PropertyZone.self, \.id),
                "Contract": try ids(Contract.self, \.id), "Proposal": try ids(Proposal.self, \.id),
                "ProposalLineItem": try ids(ProposalLineItem.self, \.id), "Payment": try ids(Payment.self, \.id)]
    }

    /// Both restore, then each gets the other's copies (records first; the
    /// markers as `deliver` says), and each sweeps twice. Returns what each
    /// swept, and checks a copy of every record survives.
    @discardableResult
    private func run(_ a: BackupHarness, _ b: BackupHarness,
                     deliver: () -> Void = {}) throws -> (a: Int, b: Int) {
        let file = try source.backUp().url
        try a.restore(file, now: t1)
        try b.restore(file, now: t2)
        let fromA = try a.open(try a.backUp().url)
        let fromB = try b.open(try b.backUp().url)
        try a.arrive(fromB)
        try b.arrive(fromA)
        deliver()
        var swept = (a: 0, b: 0)
        for _ in 0..<2 {
            swept.a += BackupDuplicates.sweep(in: ModelContext(a.container), ledger: a.ledger, now: later)
            swept.b += BackupDuplicates.sweep(in: ModelContext(b.container), ledger: b.ledger, now: later)
        }
        let ownA = try own(a)
        let ownB = try own(b)
        for (model, ids) in expected {
            let left = (ownA[model] ?? []).union(ownB[model] ?? [])
            #expect(left.isSuperset(of: ids), "\(model): no copy left of \(ids.subtracting(left))")
        }
        return swept
    }

    /// One iCloud account: each device has the other's marker. The one that
    /// restored first deletes its copies (once the other has said it knows
    /// of it); the later one keeps every one of its own.
    @Test func bothSeeEachOtherOnlyTheFirstDeletes() throws {
        let markers = MemoryMarkerStore()
        let a = try BackupHarness(markers: markers)
        let b = try BackupHarness(markers: markers)
        let swept = try run(a, b)
        // Its client, invoice and contract; the zone, line and payment
        // copies went with the client and invoice (cascade).
        #expect(swept.a == 3)
        #expect(swept.b == 0)
        #expect(try own(b) == expected)
    }

    /// iCloud hasn't brought one device the other's marker yet: the one
    /// without it deletes (it can't know), and the one with it keeps, so no
    /// worse than one side deleting. Either way round.
    @Test(arguments: [true, false])
    func oneMarkerNotDeliveredYet(firstIsBlind: Bool) throws {
        let a = try BackupHarness()
        let b = try BackupHarness()
        let swept = try run(a, b) {
            // Only one way: the other store keeps only its own marker.
            let (from, to) = firstIsBlind ? (a.markers, b.markers) : (b.markers, a.markers)
            for key in from.keys { to.set(from.data(forKey: key), forKey: key) }
        }
        // The blind one deleted; the other kept all of its own.
        #expect((firstIsBlind ? swept.a : swept.b) == 3)
        #expect((firstIsBlind ? swept.b : swept.a) == 0)
    }

    /// The rule itself, as both devices work it out.
    @Test func whoMayDelete() {
        let early = Date(timeIntervalSinceReferenceDate: 1000)
        let late = early.addingTimeInterval(60)
        let now = early.addingTimeInterval(BackupMarkers.settleTime + 600)
        func marker(_ token: String, _ at: Date, seen: [String]? = nil, deletingSince: Date? = nil) -> BackupRestoreMarker {
            BackupRestoreMarker(operatorID: "op", token: token, firstRestoredAt: at, restoredAt: at, madeAt: at,
                                seen: seen, deletingSince: deletingSince)
        }
        func may(_ at: Date, _ token: String, _ others: [BackupRestoreMarker], at moment: Date? = nil) -> Bool {
            BackupMarkers.mayDelete(firstRestoredAt: at, token: token, others: others, now: moment ?? now)
        }
        // Alone: only once its first restore is a day old.
        #expect(may(early, "a", []))
        #expect(!may(early, "a", [], at: early.addingTimeInterval(BackupMarkers.settleTime - 1)))
        // A blind delete holds the first restorer back for a day, then no longer.
        let blind = marker("b", late, seen: ["a"], deletingSince: now.addingTimeInterval(-60))
        #expect(!may(early, "a", [blind]))
        #expect(may(early, "a", [blind], at: now.addingTimeInterval(BackupMarkers.settleTime)))
        // Alone: deletes.
        #expect(may(early, "a", []))
        // First, and the other knows of it: deletes. The later one never does.
        #expect(BackupMarkers.mayDelete(firstRestoredAt: early, token: "a", others: [marker("b", late, seen: ["a"])], now: now))
        #expect(!BackupMarkers.mayDelete(firstRestoredAt: late, token: "b", others: [marker("a", early, seen: ["b"])], now: now))
        // First, but the other hasn't heard of it, or has deleted on its own: keeps.
        #expect(!BackupMarkers.mayDelete(firstRestoredAt: early, token: "a", others: [marker("b", late)], now: now))
        #expect(!BackupMarkers.mayDelete(firstRestoredAt: early, token: "a",
                                         others: [marker("b", late, seen: ["a"], deletingSince: now)], now: now))
        // The same time: the smaller token is first.
        #expect(BackupMarkers.mayDelete(firstRestoredAt: early, token: "a", others: [marker("b", early, seen: ["a"])], now: now))
        #expect(!BackupMarkers.mayDelete(firstRestoredAt: early, token: "b", others: [marker("a", early, seen: ["b"])], now: now))
    }

    /// A second restore within the 30 days keeps the first time, so the
    /// order between devices doesn't change under them; markers over 30
    /// days old are dropped.
    @Test func restoringAgainKeepsTheFirstTime() throws {
        let h = try BackupHarness()
        let stale = BackupRestoreMarker(operatorID: "op", token: "gone", firstRestoredAt: .distantPast,
                                        restoredAt: t1.addingTimeInterval(-BackupDuplicates.keptFor - 1),
                                        madeAt: .distantPast)
        h.markers.set(BackupMarkers.encoded(stale), forKey: BackupMarkers.key(token: "gone"))
        try h.restore(try source.backUp().url, now: t1)
        // Again, with one more record in the file (one that adds nothing
        // leaves the marker alone).
        source.context.insert(Client(name: "Lee", phone: "", address: "", operatorID: "op"))
        try source.context.save()
        try h.restore(try source.backUp().url, now: t2)
        let markers = BackupMarkers.all(in: h.markers)
        #expect(markers.count == 1)
        #expect(markers.first?.firstRestoredAt == t1)
        #expect(markers.first?.restoredAt == t2)
        #expect(h.ledger.list(now: t2)?.firstRestoredAt == t1)
    }
}

/// Critic round 1: M2 (expenses), M3 (setup), m1 (the list), m2 (messages), m3 (invoice numbers).
@MainActor
struct BackupRestoreRoundOneTests {
    let source: BackupHarness
    let target: BackupHarness
    let captured = Date(timeIntervalSinceReferenceDate: 812_345_678.25)

    init() throws {
        source = try BackupHarness()
        target = try BackupHarness()
    }

    private func expenseWithReceipt() throws -> Expense {
        let expense = Expense(operatorID: "op", amount: 87.65, category: .fuel)
        expense.receiptData = Data(repeating: 3, count: 5000)
        expense.receiptCapturedAt = captured
        source.context.insert(expense)
        try source.context.save()
        return expense
    }

    /// M2: the receipt's file is gone when the restore reads it; the expense
    /// is in anyway, with its amount, and without its receipt.
    @Test func anExpenseWhoseReceiptCantBeReadIsStillRestored() throws {
        let expense = try expenseWithReceipt()
        let opened = try target.open(try source.backUp().url)
        try FileManager.default.removeItem(at: opened.folder.appending(
            path: Backup.entry(folder: Backup.receiptsFolder, id: expense.id)))
        let outcome = try target.restore(opened)
        let restored = try target.all(Expense.self)
        #expect(restored.count == 1)
        #expect(restored.first?.amount == 87.65)
        #expect(restored.first?.receiptData == nil)
        #expect(restored.first?.receiptCapturedAt == captured)
        #expect(outcome.restored["Expense"] == 1)
        #expect(outcome.receiptsFailed == 1)
        #expect(outcome.picturesFailed == 0)
    }

    /// M2 and m1: the records' save works, then the receipts' fails (or
    /// PlowR is ended): the expense is in, and the list already names it.
    @Test func aFailedReceiptBatchKeepsTheExpenseAndTheList() throws {
        let expense = try expenseWithReceipt()
        var saves = 0
        struct Full: Error {}
        let outcome = try target.restore(try source.backUp().url, save: { context in
            saves += 1
            if saves > 1 { throw Full() }
            try context.save()
        })
        #expect(saves == 2)
        let restored = try target.all(Expense.self)
        #expect(restored.map(\.id) == [expense.id])
        #expect(restored.first?.receiptData == nil)
        #expect(outcome.receiptsFailed == 1)
        let list = target.ledger.list(now: BackupHarness.madeAt)
        #expect(list?.ids == restored.compactMap { BackupDuplicates.key($0.persistentModelID) })
    }

    /// M2: a receipt that reads is put on its expense.
    @Test func aReceiptIsPutOnItsExpense() throws {
        _ = try expenseWithReceipt()
        let outcome = try target.restore(try source.backUp().url)
        #expect(try target.all(Expense.self).first?.receiptData == Data(repeating: 3, count: 5000))
        #expect(outcome.receiptsFailed == 0)
    }

    /// m2: a cancel during a restore says "Cancelled", and nothing is in.
    @Test func aCancelDuringRestoreSaysCancelled() throws {
        let client = Client(name: "Dana", phone: "", address: "", operatorID: "op")
        source.context.insert(client)
        try source.context.save()
        #expect(throws: Backup.Problem.cancelled) {
            try target.restore(try source.backUp().url, checkCancelled: { throw CancellationError() })
        }
        #expect(try target.all(Client.self).isEmpty)
    }

    /// m2: free space is checked before anything is read in.
    @Test func notEnoughSpaceIsSaidBeforeReading() throws {
        let client = Client(name: "Dana", phone: "", address: "", operatorID: "op")
        source.context.insert(client)
        try source.context.save()
        let file = try source.backUp().url
        let size = Int64(try #require(try file.resourceValues(forKeys: [.fileSizeKey]).fileSize))
        let folder = target.folder.appending(path: "in-space")
        #expect(throws: Backup.Problem.notEnoughSpace(needed: size * 3)) {
            try BackupRestore.read(file, into: folder, checkCancelled: {}, available: size)
        }
        #expect(!FileManager.default.fileExists(atPath: folder.path))
        #expect(BackupRestore.spaceNeeded(fileSize: 100, available: 300) == nil)
        #expect(BackupRestore.spaceNeeded(fileSize: 100, available: 299) == 300)
        #expect(BackupRestore.spaceNeeded(fileSize: 100, available: nil) == nil)
    }

    /// m2: the disk filling while a backup is read in is said as that.
    @Test func aFullDiskWhileReadingIsSaidAsOne() {
        let posix = NSError(domain: NSPOSIXErrorDomain, code: Int(ENOSPC))
        let cocoa = NSError(domain: NSCocoaErrorDomain, code: NSFileWriteOutOfSpaceError)
        let wrapped = NSError(domain: NSCocoaErrorDomain, code: NSFileWriteUnknownError,
                              userInfo: [NSUnderlyingErrorKey: posix])
        #expect(BackupArchiveReader.problem(writing: posix) == .diskFull)
        #expect(BackupArchiveReader.problem(writing: cocoa) == .diskFull)
        #expect(BackupArchiveReader.problem(writing: wrapped) == .diskFull)
        #expect(BackupArchiveReader.problem(writing: NSError(domain: NSCocoaErrorDomain,
                                                             code: NSFileWriteNoPermissionError)) == .couldNotRead)
        #expect(Backup.Problem.diskFull.message.contains("ran out of space"))
        #expect(!Backup.Problem.couldNotRead.message.contains("written"))
    }

    /// m3: a restored invoice whose number an invoice here has is counted and said.
    @Test func aRestoredInvoiceWithANumberUsedHereIsCounted() throws {
        let client = Client(name: "Dana", phone: "", address: "", operatorID: "op")
        source.context.insert(client)
        let old = Proposal(operatorID: "op", client: client)
        old.invoiceNumber = "INV-7"
        source.context.insert(old)
        let other = Proposal(operatorID: "op", client: client)
        other.invoiceNumber = "INV-8"
        source.context.insert(other)
        try source.context.save()
        let made = try source.backUp()
        let here = Client(name: "Here", phone: "", address: "", operatorID: "op")
        target.context.insert(here)
        let reused = Proposal(operatorID: "op", client: here)
        reused.invoiceNumber = "INV-7"
        target.context.insert(reused)
        try target.context.save()
        let outcome = try target.restore(made.url)
        #expect(outcome.restored["Proposal"] == 2)
        #expect(outcome.invoiceNumbersReused == 1)
        #expect(RestoreBackupView.resultNote(outcome).contains("1 restored invoices have a number an invoice here already has"))
    }

    /// M3: setup's Restore from a Backup File ends setup, even for a backup
    /// with no clients or profile, and keeps Get Started away.
    @Test func setupFinishedByARestoreDoesntComeBack() throws {
        let suite = "setup-restore-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        #expect(FirstRun.needsSetup(profiles: [], clients: [], operatorID: "op",
                                    completed: defaults.bool(forKey: FirstRun.completedKey("op"))))
        FirstRun.finishByRestore(operatorID: "op", defaults: defaults)
        #expect(!FirstRun.needsSetup(profiles: [], clients: [], operatorID: "op",
                                     completed: defaults.bool(forKey: FirstRun.completedKey("op"))))
        #expect(FirstRun.isChecklistHidden(operatorID: "op", defaults: defaults))
        // Another business on the device is untouched.
        #expect(!defaults.bool(forKey: FirstRun.completedKey("other")))
    }

    /// M3: restoring from Settings after setup added its standard services:
    /// the same names twice are said on the result screen.
    @Test func servicesNamedAsOnesHereAreSaid() throws {
        source.context.insert(ServiceItem(name: "mowing", category: "lawn", unitType: "flat", pricePerUnit: 40,
                                          operatorID: "op"))
        source.context.insert(ServiceItem(name: "Aeration", category: "lawn", unitType: "flat", pricePerUnit: 90,
                                          operatorID: "op"))
        try source.context.save()
        let made = try source.backUp()
        target.context.insert(ServiceItem(name: "Mowing ", category: "lawn", unitType: "flat", pricePerUnit: 35,
                                          operatorID: "op"))
        // Another business's service doesn't count.
        target.context.insert(ServiceItem(name: "Aeration", category: "lawn", unitType: "flat", pricePerUnit: 90,
                                          operatorID: "someone-else"))
        try target.context.save()
        let outcome = try target.restore(made.url)
        #expect(outcome.restored["ServiceItem"] == 2)
        #expect(outcome.servicesSameName == 1)
        #expect(RestoreBackupView.resultNote(outcome).contains("may show some services twice"))
    }
}

/// A Keychain that can't be read (the phone locked since restart).
nonisolated final class LockedTokens: BackupTokenStore {
    func read() -> KeychainItem.Read { .unreadable }
    func save(_ token: String) -> Bool { false }
    func delete() {}
}

/// Critic round 2: a stale or empty marker, the minimum age, the blind
/// delete's expiry, the list write, and setup's way out.
@MainActor
struct BackupRoundTwoTests {
    let source: BackupHarness
    let t1 = Date(timeIntervalSinceReferenceDate: 815_000_000)
    var t2: Date { t1.addingTimeInterval(600) }
    var dayLater: Date { t1.addingTimeInterval(BackupMarkers.settleTime + 3600) }

    init() throws {
        source = try BackupHarness()
        let client = Client(name: "Dana", phone: "", address: "", operatorID: "op")
        source.context.insert(client)
        let invoice = Proposal(operatorID: "op", client: client)
        invoice.invoiceNumber = "INV-1"
        source.context.insert(invoice)
        try source.context.save()
    }

    private func count<M: PersistentModel>(_ type: M.Type, in h: BackupHarness) throws -> Int { try h.all(M.self).count }

    /// R2-1: a second restore on the same install carries on its own
    /// marker and list (one marker, not taken for another device's), and
    /// the doubles of both go.
    @Test func restoringAgainCarriesOnTheInstallsOwnMarker() throws {
        let a = try BackupHarness()
        try a.restore(try source.backUp().url, now: t1)
        a.defaults.removePersistentDomain(forName: a.suite)
        // A second backup with one more client, restored a little later.
        source.context.insert(Client(name: "Lee", phone: "", address: "", operatorID: "op"))
        try source.context.save()
        let second = try source.backUp().url
        let outcome = try a.restore(second, now: t2)
        #expect(outcome.restored["Client"] == 1)
        #expect(BackupMarkers.all(in: a.markers).count == 1)
        #expect(BackupMarkers.restoredElsewhere(a.ledger, operatorID: "op", now: t2) == nil)
        // iCloud's originals of every record arrive.
        try a.arrive(try a.open(second))
        #expect(try count(Client.self, in: a) == 4)
        BackupDuplicates.sweep(in: ModelContext(a.container), ledger: a.ledger, now: dayLater)
        #expect(try count(Client.self, in: a) == 2)
        #expect(try count(Proposal.self, in: a) == 1)
    }

    /// R3-1: a reinstall keeps the Keychain's token but not the list; its
    /// next sweep takes down the old marker, which held the later restorer
    /// back, and that one then deletes its doubles.
    @Test func aReinstallTakesDownItsOldMarker() throws {
        let markers = MemoryMarkerStore()
        let x = try BackupHarness(markers: markers)
        let a = try BackupHarness(markers: markers)
        let file = try source.backUp().url
        try x.restore(file, now: t1)
        try a.restore(file, now: t2)
        try a.arrive(try a.open(file))
        // X restored first and hasn't seen A: A keeps its doubles.
        #expect(BackupDuplicates.sweep(in: ModelContext(a.container), ledger: a.ledger, now: dayLater) == 0)
        // X reinstalled: the same token, a fresh folder with no list.
        let reinstalled = try BackupHarness(markers: markers, tokens: x.tokens)
        BackupDuplicates.sweep(in: ModelContext(reinstalled.container), ledger: reinstalled.ledger, now: dayLater)
        #expect(BackupMarkers.all(in: markers).map(\.token) == [a.ledger.list(now: dayLater)?.token])
        #expect(x.tokens.read() != .missing)
        #expect(BackupDuplicates.sweep(in: ModelContext(a.container), ledger: a.ledger, now: dayLater) == 2)
    }

    /// R3-3: after a reinstall (same token, no list), the old restore isn't
    /// "another device", and a new restore leaves one marker.
    @Test func aReinstallIsntAnotherDevice() throws {
        let x = try BackupHarness()
        try x.restore(try source.backUp().url, now: t1)
        let reinstalled = try BackupHarness(markers: x.markers, tokens: x.tokens)
        #expect(BackupMarkers.restoredElsewhere(reinstalled.ledger, operatorID: "op", now: t2) == nil)
        try reinstalled.restore(try source.backUp().url, now: t2)
        #expect(BackupMarkers.all(in: x.markers).count == 1)
        #expect(Backup.Problem.keychainLocked.message == "Unlock your phone, then try again.")
    }

    /// R3-2: the day counts from the latest restore: a re-restore five
    /// days on gets its day too, though the first restore is older.
    @Test func aReRestoreGetsItsOwnDay() throws {
        let a = try BackupHarness()
        try a.restore(try source.backUp().url, now: t1)
        source.context.insert(Client(name: "Lee", phone: "", address: "", operatorID: "op"))
        try source.context.save()
        let second = try source.backUp().url
        let fiveDays = t1.addingTimeInterval(5 * 86_400)
        try a.restore(second, now: fiveDays)
        try a.arrive(try a.open(second))
        #expect(BackupDuplicates.sweep(in: ModelContext(a.container), ledger: a.ledger,
                                       now: fiveDays.addingTimeInterval(3600)) == 0)
        #expect(try count(Client.self, in: a) == 4)
    }

    /// R2-1: a restore that adds nothing writes no marker and no list, so
    /// the device that did restore still deletes its doubles.
    @Test func aRestoreThatAddsNothingLeavesNoMarker() throws {
        let markers = MemoryMarkerStore()
        let a = try BackupHarness(markers: markers)
        let b = try BackupHarness(markers: markers)
        let file = try source.backUp().url
        try a.restore(file, now: t1)
        // B already has everything (from iCloud), then restores the same file.
        try b.arrive(try b.open(file))
        let nothing = try b.restore(file, now: t2)
        #expect(nothing.restoredTotal == 0)
        #expect(b.ledger.list(now: t2) == nil)
        #expect(BackupMarkers.all(in: markers).count == 1)
        // A gets the originals and, a day on, removes its doubles.
        try a.arrive(try a.open(file))
        #expect(BackupDuplicates.sweep(in: ModelContext(a.container), ledger: a.ledger, now: dayLater) == 2)
        #expect(try count(Client.self, in: a) == 1)
    }

    /// R2-2: two devices whose markers reach neither: neither deletes in
    /// the first day, and every record is there on both.
    @Test func neitherDeletesBeforeTheMinimumAge() throws {
        let a = try BackupHarness()
        let b = try BackupHarness()
        let file = try source.backUp().url
        try a.restore(file, now: t1)
        try b.restore(file, now: t2)
        let fromA = try a.open(try a.backUp().url)
        let fromB = try b.open(try b.backUp().url)
        try a.arrive(fromB)
        try b.arrive(fromA)
        let soon = t2.addingTimeInterval(3600)
        #expect(BackupDuplicates.sweep(in: ModelContext(a.container), ledger: a.ledger, now: soon) == 0)
        #expect(BackupDuplicates.sweep(in: ModelContext(b.container), ledger: b.ledger, now: soon) == 0)
        for h in [a, b] {
            #expect(try count(Client.self, in: h) == 2)
            #expect(try count(Proposal.self, in: h) == 2)
        }
    }

    /// R2-2: iCloud's first download dropped this install's marker; the
    /// change notice writes it again from the list, as it was. An install
    /// with no list gets none.
    @Test func theFirstDownloadGetsTheMarkerWrittenAgain() throws {
        let h = try BackupHarness()
        try h.restore(try source.backUp().url, now: t1)
        BackupMarkers.eraseAll(in: h.markers, tokens: MemoryTokenStore())
        BackupMarkers.changed(reason: NSUbiquitousKeyValueStoreInitialSyncChange, in: ModelContext(h.container),
                              ledger: h.ledger, now: t2)
        let markers = BackupMarkers.all(in: h.markers)
        #expect(markers.map(\.token) == [h.ledger.list(now: t2)?.token])
        #expect(markers.first?.firstRestoredAt == t1)
        #expect(markers.first?.madeAt == BackupHarness.madeAt)
        let other = try BackupHarness()
        BackupMarkers.changed(reason: NSUbiquitousKeyValueStoreInitialSyncChange, in: ModelContext(other.container),
                              ledger: other.ledger, now: t2)
        #expect(BackupMarkers.all(in: other.markers).isEmpty)
    }

    /// R2-4: the list can't be written before the save: nothing changes.
    @Test func aListThatCantBeWrittenFirstStopsTheRestore() throws {
        let h = try BackupHarness()
        // A file where the list's folder should be.
        try Data([1]).write(to: h.folder.appending(path: "ledger"))
        #expect(throws: Backup.Problem.couldNotSave) { try h.restore(try source.backUp().url, now: t1) }
        #expect(try count(Client.self, in: h) == 0)
        #expect(BackupMarkers.all(in: h.markers).isEmpty)
    }

    /// R2-4: the list can't be written after the save: the records stay,
    /// the marker comes down, and the result says doubles can't be removed.
    @Test func aListThatCantBeWrittenAfterTheSaveIsSaid() throws {
        let h = try BackupHarness()
        let ledgerFolder = h.folder.appending(path: "ledger")
        let outcome = try h.restore(try source.backUp().url, now: t1, save: { context in
            try context.save()
            // The list's folder goes, and a file takes its place.
            try FileManager.default.removeItem(at: ledgerFolder)
            try Data([1]).write(to: ledgerFolder)
        })
        #expect(outcome.doublesNotTracked)
        #expect(try count(Client.self, in: h) == 1)
        #expect(BackupMarkers.all(in: h.markers).isEmpty)
        #expect(RestoreBackupView.resultNote(outcome).contains("won't be able to remove doubles"))
    }

    /// R2-5: setup's restore exit saves nothing setup had on screen; its
    /// finish does (the same answers).
    @Test func setupsRestoreExitSavesNoneOfSetupsRecords() throws {
        let h = try BackupHarness()
        var answers = FirstRun.Answers()
        answers.companyName = "Typed before Restore"
        answers.taxRate = "8"
        answers.categories = Set(ServiceCatalog.standardCategories.map(\.key))
        FirstRun.leave(.restoredFromBackup(discarding: answers), operatorID: "op", in: h.context, defaults: h.defaults)
        #expect(try count(ServiceItem.self, in: h) == 0)
        #expect(try count(BusinessProfile.self, in: h) == 0)
        #expect(try count(PaymentMethod.self, in: h) == 0)
        #expect(h.defaults.bool(forKey: FirstRun.completedKey("op")))
        #expect(FirstRun.isChecklistHidden(operatorID: "op", defaults: h.defaults))
        // The control: setup's own finish saves them.
        let other = try BackupHarness()
        FirstRun.leave(.finished(answers), operatorID: "op", in: other.context, defaults: other.defaults)
        #expect(try count(ServiceItem.self, in: other) > 0)
        #expect(try count(BusinessProfile.self, in: other) == 1)
        #expect(!FirstRun.isChecklistHidden(operatorID: "op", defaults: other.defaults))
    }
}

/// Start Fresh or Keep Both (Joe, 2026-12-02; critic round 4): an app that
/// went through setup here but has no real records, restored from Settings.
/// Start Fresh replaces only what setup made on this install (recorded by
/// FirstRun.save), and only what the backup's records will take the place of.
@MainActor
struct BackupStartFreshTests {
    let source: BackupHarness
    let target: BackupHarness
    let file: URL
    /// The standard services setup added here.
    let setupServices: [String]

    init() throws {
        source = try BackupHarness()
        let profile = BusinessProfile(operatorID: "op")
        profile.companyName = "Backup Co"
        profile.phone = "555-0101"
        profile.defaultTaxRate = 6
        source.context.insert(profile)
        for name in ["Mowing (backup)", "Plowing (backup)"] {
            source.context.insert(ServiceItem(name: name, category: "lawn", unitType: "flat", pricePerUnit: 40,
                                              operatorID: "op"))
        }
        source.context.insert(PaymentMethod(operatorID: "op", label: "Venmo", value: "@backup", methodType: "venmo"))
        try source.context.save()
        file = try source.backUp().url

        // Setup on this phone (recorded), a payment method added by hand,
        // and another business's records.
        target = try BackupHarness()
        var answers = FirstRun.Answers()
        answers.companyName = "Setup Co"
        answers.taxRate = "8"
        answers.categories = [ServiceCatalog.standardCategories[0].key]
        FirstRun.save(answers, operatorID: "op", in: target.context, defaults: target.defaults,
                      now: BackupHarness.madeAt.addingTimeInterval(-3600))
        target.context.insert(PaymentMethod(operatorID: "op", label: "Zelle", value: "me", methodType: "zelle"))
        target.context.insert(ServiceItem(name: "Theirs", category: "lawn", unitType: "flat", pricePerUnit: 1,
                                          operatorID: "someone-else"))
        target.context.insert(PaymentMethod(operatorID: "someone-else", label: "Theirs", value: "x", methodType: "cash"))
        try target.context.save()
        setupServices = try target.all(ServiceItem.self).filter { $0.operatorID == "op" }.map(\.name).sorted()
    }

    private func services(_ operatorID: String = "op", in h: BackupHarness? = nil) throws -> [String] {
        try (h ?? target).all(ServiceItem.self).filter { $0.operatorID == operatorID }.map(\.name).sorted()
    }

    private func methods(in h: BackupHarness? = nil) throws -> [String] {
        try (h ?? target).all(PaymentMethod.self).map(\.label).sorted()
    }

    private func profiles(in h: BackupHarness? = nil) throws -> [BusinessProfile] {
        try (h ?? target).all(BusinessProfile.self).filter { $0.operatorID == "op" }
    }

    private func plan(in h: BackupHarness? = nil) throws -> BackupRestore.FreshPlan {
        let h = h ?? target
        return try BackupRestore.freshPlan(try h.open(file), in: h.context, operatorID: "op", defaults: h.defaults,
                                           now: BackupHarness.madeAt, iCloudInUse: false, lastImport: nil)
    }

    @Test func whichChoicesAreOffered() throws {
        #expect(BackupRestore.choice(isEmpty: true, canStartFresh: true, fromSetup: false) == .startFreshOrKeepBoth)
        #expect(BackupRestore.choice(isEmpty: true, canStartFresh: false, fromSetup: false) == .restore)
        #expect(BackupRestore.choice(isEmpty: true, canStartFresh: true, fromSetup: true) == .restore)
        #expect(BackupRestore.choice(isEmpty: false, canStartFresh: true, fromSetup: false) == .addWhatsMissing)
        #expect(BackupRestore.choice(isEmpty: false, canStartFresh: false, fromSetup: true) == .addWhatsMissing)
        #expect(!setupServices.isEmpty)
        let plan = try plan()
        #expect(plan.services.map(\.name).sorted() == setupServices)
        #expect(plan.profile?.companyName == "Setup Co")
    }

    /// Start Fresh: exactly the backup's services and one profile with the
    /// backup's values; payment methods (this business's and another's) and
    /// another business's services stay; setup's record is cleared.
    @Test func startFreshEndsWithExactlyTheBackups() throws {
        let outcome = try target.restore(file, startFresh: true)
        #expect(try services() == ["Mowing (backup)", "Plowing (backup)"])
        #expect(try methods() == ["Theirs", "Venmo", "Zelle"])
        let profile = try profiles()
        #expect(profile.count == 1)
        #expect(profile.first?.companyName == "Backup Co")
        #expect(profile.first?.defaultTaxRate == 6)
        #expect(profile.first?.phone == "555-0101")
        #expect(try services("someone-else") == ["Theirs"])
        #expect(outcome.servicesReplaced == setupServices.count)
        #expect(outcome.profileReplaced)
        #expect(outcome.servicesSameName == 0)
        #expect(FirstRun.SetupMade.read(operatorID: "op", defaults: target.defaults).isEmpty)
        #expect(RestoreBackupView.resultNote(outcome).contains(
            "\(setupServices.count) services set up on this phone and the business details setup made were replaced by the backup's."))
    }

    /// A failed save keeps setup's services and profile (the deletes were
    /// in that save), even if the context is saved later.
    @Test func aFailedSaveKeepsSetupsRecords() throws {
        struct Full: Error {}
        var failed: ModelContext?
        #expect(throws: Backup.Problem.couldNotSave) {
            try target.restore(file, startFresh: true, save: { context in
                failed = context
                throw Full()
            })
        }
        try failed?.save()
        #expect(try services() == setupServices)
        #expect(try profiles().map(\.companyName) == ["Setup Co"])
        #expect(!FirstRun.SetupMade.read(operatorID: "op", defaults: target.defaults).isEmpty)
    }

    /// Records arrived before the restore started: nothing changes.
    @Test func startFreshOnAnAppNoLongerEmptyChangesNothing() throws {
        target.context.insert(Client(name: "From iCloud", phone: "", address: "", operatorID: "op"))
        try target.context.save()
        #expect(throws: Backup.Problem.noLongerEmpty) { try target.restore(file, startFresh: true) }
        #expect(try services() == setupServices)
        #expect(try profiles().map(\.companyName) == ["Setup Co"])
        #expect(BackupMarkers.all(in: target.markers).isEmpty)
    }

    /// Records arrive after the restore started, before the deletes: the
    /// check right before deleting catches them, and nothing changes.
    @Test func recordsArrivingMidRestoreStopStartFresh() throws {
        var arrived = false
        #expect(throws: Backup.Problem.noLongerEmpty) {
            try target.restore(file, startFresh: true, checkCancelled: {
                guard !arrived else { return }
                arrived = true
                let other = ModelContext(target.container)
                other.insert(Client(name: "From iCloud", phone: "", address: "", operatorID: "op"))
                try other.save()
            })
        }
        #expect(arrived)
        #expect(try services() == setupServices)
        #expect(try profiles().map(\.companyName) == ["Setup Co"])
        #expect(try target.all(PaymentMethod.self).filter { $0.label == "Venmo" }.isEmpty)
    }

    /// A setup service with the same id as one of the backup's is replaced
    /// by the backup's, not lost and not skipped.
    @Test func aSetupServiceSharingTheBackupsIdIsRestored() throws {
        let setup = try #require(try target.all(ServiceItem.self).first { $0.operatorID == "op" })
        let shared = try BackupHarness()
        let service = ServiceItem(name: "Backup's own", category: "lawn", unitType: "flat", pricePerUnit: 99,
                                  operatorID: "op")
        service.id = setup.id
        shared.context.insert(service)
        try shared.context.save()
        let outcome = try target.restore(try shared.backUp().url, startFresh: true)
        let same = try target.all(ServiceItem.self).filter { $0.id == setup.id }
        #expect(same.map(\.name) == ["Backup's own"])
        #expect(outcome.restored["ServiceItem"] == 1)
        #expect(try services() == ["Backup's own"])
    }

    /// A profile, services and payment methods that are ordinary records
    /// (not recorded as setup's, as for a business set up before this
    /// version, or one that arrived from iCloud): no Start Fresh, and a
    /// restore asked for it anyway deletes nothing.
    @Test func ordinaryRecordsAreNeverStartedFresh() throws {
        let plain = try BackupHarness()
        let profile = BusinessProfile(operatorID: "op")
        profile.companyName = "Real Co"
        plain.context.insert(profile)
        plain.context.insert(ServiceItem(name: "Real service", category: "lawn", unitType: "flat", pricePerUnit: 1,
                                         operatorID: "op"))
        plain.context.insert(PaymentMethod(operatorID: "op", label: "Real", value: "x", methodType: "cash"))
        try plain.context.save()
        #expect(try plan(in: plain).isEmpty)
        #expect(throws: Backup.Problem.nothingToStartFresh) { try plain.restore(file, startFresh: true) }
        #expect(try services(in: plain) == ["Real service"])
        #expect(try methods(in: plain) == ["Real"])
        #expect(try profiles(in: plain).map(\.companyName) == ["Real Co"])
    }

    /// The backup's ids are on the device under another sign-in: its
    /// services and profile would be skipped, so Start Fresh isn't offered,
    /// and asked anyway it deletes nothing: the business keeps one profile
    /// and its services.
    @Test func backupIdsUnderAnotherSignInStopStartFresh() throws {
        for service in try source.all(ServiceItem.self) {
            let copy = ServiceItem(name: service.name, category: "lawn", unitType: "flat", pricePerUnit: 1,
                                   operatorID: "someone-else")
            copy.id = service.id
            target.context.insert(copy)
        }
        let theirs = BusinessProfile(operatorID: "someone-else")
        theirs.id = try #require(try source.all(BusinessProfile.self).first?.id)
        target.context.insert(theirs)
        try target.context.save()
        #expect(try plan().isEmpty)
        #expect(throws: Backup.Problem.nothingToStartFresh) { try target.restore(file, startFresh: true) }
        #expect(try profiles().map(\.companyName) == ["Setup Co"])
        #expect(try services() == setupServices)
    }

    /// Keep Both: as before; setup's stay beside the backup's.
    @Test func keepBothKeepsBoth() throws {
        let outcome = try target.restore(file)
        #expect(try services() == (setupServices + ["Mowing (backup)", "Plowing (backup)"]).sorted())
        #expect(try methods() == ["Theirs", "Venmo", "Zelle"])
        #expect(try profiles().map(\.companyName) == ["Setup Co"])
        #expect(outcome.servicesReplaced == 0)
        #expect(RestoreBackupView.replacedLine(outcome) == nil)
        #expect(!FirstRun.SetupMade.read(operatorID: "op", defaults: target.defaults).isEmpty)
    }

    /// Critic round 5: Start Fresh only shortly after setup here, and with
    /// iCloud in use only once an import has ended since.
    @Test func setupsRecordIsFreshOnlyBriefly() throws {
        let finished = BackupHarness.madeAt
        let made = FirstRun.SetupMade(services: [UUID()], finishedAt: finished)
        let day = FirstRun.SetupMade.freshFor
        #expect(made.isFresh(now: finished.addingTimeInterval(day - 1), iCloudInUse: false, lastImport: nil))
        #expect(!made.isFresh(now: finished.addingTimeInterval(day), iCloudInUse: false, lastImport: nil))
        // With sync on: only after an import that ended after setup.
        #expect(!made.isFresh(now: finished.addingTimeInterval(60), iCloudInUse: true, lastImport: nil))
        #expect(!made.isFresh(now: finished.addingTimeInterval(60), iCloudInUse: true,
                              lastImport: finished.addingTimeInterval(-1)))
        #expect(made.isFresh(now: finished.addingTimeInterval(60), iCloudInUse: true,
                             lastImport: finished.addingTimeInterval(1)))
        // With sync off the import doesn't matter.
        #expect(made.isFresh(now: finished.addingTimeInterval(60), iCloudInUse: false,
                             lastImport: finished.addingTimeInterval(-1)))
        // A record from before `finishedAt` was kept counts as expired.
        #expect(!FirstRun.SetupMade(services: [UUID()]).isFresh(now: finished, iCloudInUse: false, lastImport: nil))
    }

    /// The plan: empty past the day, or before an import (sync on).
    @Test func anOldOrUnsyncedSetupGivesNoPlan() throws {
        let opened = try target.open(file)
        func plan(now: Date, iCloud: Bool, lastImport: Date?) throws -> Bool {
            try BackupRestore.freshPlan(opened, in: target.context, operatorID: "op", defaults: target.defaults,
                                        now: now, iCloudInUse: iCloud, lastImport: lastImport).isEmpty
        }
        let setupAt = BackupHarness.madeAt.addingTimeInterval(-3600)
        #expect(try !plan(now: BackupHarness.madeAt, iCloud: false, lastImport: nil))
        #expect(try plan(now: setupAt.addingTimeInterval(FirstRun.SetupMade.freshFor + 1), iCloud: false, lastImport: nil))
        #expect(try plan(now: BackupHarness.madeAt, iCloud: true, lastImport: setupAt.addingTimeInterval(-60)))
        #expect(try !plan(now: BackupHarness.madeAt, iCloud: true, lastImport: setupAt.addingTimeInterval(60)))
        // And restore(startFresh:) follows the same rule.
        #expect(throws: Backup.Problem.nothingToStartFresh) {
            try BackupRestore.restore(opened, container: target.container, operatorID: "op", startFresh: true,
                                      iCloudInUse: true, lastImport: nil, defaults: target.defaults,
                                      ledger: target.ledger, now: BackupHarness.madeAt, save: { try $0.save() },
                                      checkCancelled: {}, progress: { _ in })
        }
        #expect(try services() == setupServices)
    }

    /// A business with records clears setup's record when a file is opened.
    @Test func aBusinessWithRecordsClearsSetupsRecord() throws {
        target.context.insert(Client(name: "Real", phone: "", address: "", operatorID: "op"))
        try target.context.save()
        #expect(try plan().isEmpty)
        #expect(FirstRun.SetupMade.read(operatorID: "op", defaults: target.defaults).isEmpty)
    }

    /// Setup records only what it made: not a profile it found.
    @Test func setupRecordsOnlyWhatItMade() throws {
        let h = try BackupHarness()
        h.context.insert(BusinessProfile(operatorID: "op"))
        try h.context.save()
        var answers = FirstRun.Answers()
        answers.companyName = "Found"
        answers.categories = [ServiceCatalog.standardCategories[0].key]
        FirstRun.save(answers, operatorID: "op", in: h.context, defaults: h.defaults)
        let made = FirstRun.SetupMade.read(operatorID: "op", defaults: h.defaults)
        #expect(made.profile == nil)
        #expect(made.services == Set(try h.all(ServiceItem.self).map(\.id)))
        #expect(!made.services.isEmpty)
    }
}
