import CloudKit
import Foundation
import SwiftData
import Testing
@testable import PlowR

/// Send Diagnostics' text: counts and states, and never a client detail.
/// Every model in `PlowRApp.models` is filled with unique planted strings,
/// numbers and coordinates, failures carrying planted words go through the
/// real recording sites, and none of it may reach the text.
extension CheckPlowRTests {

    /// A word nothing else in the text could contain.
    private nonisolated static func plant(_ field: String) -> String { "Qz\(field)\(UUID().uuidString.prefix(6))" }

    /// An error whose own description carries a planted string, as a system
    /// error naming a client's file would.
    struct PlantedError: LocalizedError {
        var errorDescription: String?
    }

    /// A store with one of every model, every user-entered text planted.
    @MainActor
    final class PlantedStore {
        let container: ModelContainer
        var context: ModelContext { container.mainContext }
        let operatorID = CheckPlowRTests.plant("Operator")
        var planted: [String] = []
        /// Amounts, phone digits and coordinates, as they'd be written out.
        let numbers = ["98765", "98,765", "41.98765", "71.12345", "5550199", "555-0199"]

        private func p(_ field: String) -> String {
            let word = CheckPlowRTests.plant(field)
            planted.append(word)
            return word
        }

        init() throws {
            container = try ModelContainer(for: Schema(PlowRApp.models),
                                           configurations: ModelConfiguration(isStoredInMemoryOnly: true,
                                                                              cloudKitDatabase: .none))
            container.mainContext.autosaveEnabled = false   // see ActiveRouteStoreTests.Harness
            let op = operatorID
            planted.append(op)
            let context = container.mainContext

            // An imported client whose address the map didn't know, and one waiting for a pin.
            let client = Client(name: p("ClientName"), phone: "555-0199", address: p("ClientAddress"), operatorID: op)
            client.email = p("ClientEmail")
            client.notes = p("ClientNotes")
            client.defaultStopNotes = p("RouteNotes")
            client.preferredPayment = p("PreferredPayment")
            client.tags = [ClientImport.tag(for: Date()), p("ClientTag")]
            let waiting = Client(name: p("WaitingName"), phone: p("WaitingPhone"), address: p("WaitingAddress"),
                                 operatorID: op)
            waiting.tags = [ClientImport.tag(for: Date())]
            let pinned = Client(name: p("PinnedName"), phone: "", address: p("PinnedAddress"), operatorID: op)
            pinned.latitude = 41.987654
            pinned.longitude = -71.123456
            client.addressNotFoundAt = Date()
            let zone = PropertyZone(label: p("ZoneLabel"))
            let route = PlowRoute(name: p("RouteName"), operatorID: op)
            let stop = RouteStop(order: 0, client: client)
            stop.completedNotes = p("StopNotes")
            stop.placeNotes = p("PlaceNotes")
            stop.cantServiceReason = p("CantService")
            stop.stopNotes = p("StopReminder")
            stop.equipmentNotes = p("Equipment")
            stop.clientPhone = p("StopPhone")
            stop.clientAddress = p("StopAddress")
            let proposal = Proposal(operatorID: op, client: client)
            proposal.notes = p("InvoiceNotes")
            proposal.invoiceNumber = p("InvoiceNumber")
            proposal.voidNote = p("VoidNote")
            proposal.disclaimer = p("Disclaimer")
            proposal.clientPhone = p("InvoicePhone")
            proposal.clientAddress = p("InvoiceAddress")
            let line = ProposalLineItem(serviceName: p("LineService"), zoneLabel: p("LineZone"), quantity: 1,
                                        unitType: "flat", unitPrice: 98_765.43)
            line.itemNotes = p("LineNotes")
            let related: [any PersistentModel] = [client, waiting, pinned, zone, route, stop, proposal, line]
            related.forEach { context.insert($0) }
            zone.client = client
            stop.route = route
            proposal.lineItems = [line]

            let profile = BusinessProfile(operatorID: op)
            profile.companyName = p("Company")
            profile.phone = p("BusinessPhone")
            profile.email = p("BusinessEmail")
            profile.address = p("BusinessAddress")
            profile.tagline = p("Tagline")
            profile.licenseNumber = p("License")
            profile.taxNumber = p("TaxNumber")
            profile.defaultDisclaimer = p("DefaultDisclaimer")
            profile.requestWelcome = p("RequestWelcome")
            profile.customVisitReasons = [p("VisitReasonPreset")]
            profile.requestServices = [p("RequestService")]
            let photo = StopPhoto(operatorID: op, clientID: client.id.uuidString, routeID: route.id.uuidString,
                                  isBefore: true, imageData: Data([1, 2, 3]))
            photo.caption = p("Caption")
            let visit = ScheduledVisit(operatorID: op, clientID: client.id.uuidString, clientName: p("VisitClient"),
                                       clientAddress: p("VisitAddress"), scheduledDate: Date())
            visit.notes = p("VisitNotes")
            visit.visitReason = p("VisitReason")
            let record = ServiceRecord(operatorID: op, sourceKey: "visit:\(UUID().uuidString)", source: .visit)
            record.clientName = p("RecordClient")
            record.propertyAddress = p("RecordAddress")
            record.notes = p("RecordNotes")
            record.routeName = p("RecordRoute")
            let text = SentText(clientID: client.id.uuidString, kind: "text", body: p("TextBody"), sentAt: Date())
            text.clientName = p("TextClient")
            let check = TriggerCheck(operatorID: op, clientID: client.id.uuidString, clientName: p("CheckClient"),
                                     placeID: client.id.uuidString, day: Date())
            check.note = p("CheckNote")
            check.routeName = p("CheckRoute")
            let missed = MissedStop(operatorID: op, clientID: client.id.uuidString, clientName: p("MissedClient"),
                                    placeID: client.id.uuidString, day: Date())
            (missed.address, missed.routeName) = (p("MissedAddress"), p("MissedRoute"))
            (missed.reason, missed.note, missed.performedByName) = (p("MissedReason"), p("MissedNote"), p("MissedHelper"))
            let expense = Expense(operatorID: op, amount: 98_765.43, category: .fuel)
            expense.item = p("ExpenseItem")
            expense.note = p("ExpenseNote")
            expense.clientName = p("ExpenseClient")
            expense.routeName = p("ExpenseRoute")
            expense.unit = p("ExpenseUnit")
            let service = ServiceItem(name: p("ServiceName"), category: "Lawn", unitType: "perUnit",
                                      pricePerUnit: 98_765.43, operatorID: op)
            service.unitLabel = p("UnitLabel")
            let mileage = MileageEntry(operatorID: op, distance: 98_765, unit: .miles, purpose: p("TripPurpose"))
            mileage.note = p("TripNote")
            mileage.routeName = p("TripRoute")
            mileage.clientName = p("TripClient")
            let others: [any PersistentModel] = [
                service,
                profile,
                PaymentMethod(operatorID: op, label: p("MethodLabel"), value: p("MethodValue"), methodType: "venmo"),
                photo, visit, record, text, check, missed, expense, mileage,
            ]
            others.forEach { context.insert($0) }
            let property = Property(label: p("PropertyLabel"), address: p("PropertyAddress"), operatorID: op)
            property.stopNotes = p("PropertyNotes")
            context.insert(property)
            property.client = client
            let contract = Contract(name: p("ContractName"), startDate: Date(), endDate: Date(), operatorID: op)
            contract.notes = p("ContractNotes")
            contract.serviceNames = [p("ContractService")]
            contract.clientName = p("ContractClient")
            context.insert(contract)
            contract.client = client
            let payment = Payment(amount: 98_765.43, method: p("PaymentMethod"), receivedAt: Date(), operatorID: op)
            payment.note = p("PaymentNote")
            context.insert(payment)
            payment.invoice = proposal
            let credit = ClientCredit(kind: .applied, amount: 98_765.43, clientID: client.id.uuidString,
                                      clientName: p("CreditClient"), operatorID: op, date: Date())
            credit.note = p("CreditNote")
            context.insert(credit)
            credit.invoice = proposal
            let send = DocumentSend(operatorID: op, sentAt: Date(), channel: "email", recipient: p("SendRecipient"))
            context.insert(send)
            send.document = proposal
            try context.save()
        }
    }

    /// The diagnostics text as Send Diagnostics makes it, from a planted
    /// store and planted failures sent through the recording sites.
    private func plantedText() async throws -> (text: String, store: PlantedStore) {
        let store = try PlantedStore()
        let suite = "CheckPlowRDiagnostics-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let problems = RecentProblems(defaults: defaults)
        let fileName = Self.plant("FileName")
        let saveLine = Self.plant("SaveLine")
        // A save, a share and an iCloud sync failing with planted words.
        _ = SaveOrAlert.attempt(line: saveLine, save: { throw PlantedError(errorDescription: fileName) },
                                problems: problems)
        let url = FileManager.default.temporaryDirectory.appending(path: "\(fileName).pdf")
        _ = ShareFile.write(Data([1]), to: url, problems: problems) { _, _ in
            throw PlantedError(errorDescription: "Couldn't write \(fileName)")
        }
        let health = SyncHealth(defaults: defaults)
        let cloudError = NSError(domain: CKError.errorDomain, code: CKError.Code.quotaExceeded.rawValue,
                                 userInfo: [NSLocalizedDescriptionKey: fileName])
        health.record(SyncEvent(kind: .exporting, started: Self.now, ended: Self.now, succeeded: false,
                                error: SyncError(cloudError)))
        // The map not knowing a planted address.
        let pins = ImportPins(lookUp: { _ in .failed(.notFound) }, pause: { _ in }, problems: problems)
        await pins.run(in: store.context, operatorID: store.operatorID)
        let counts = CheckPlowR.pinCounts(in: store.context, operatorID: store.operatorID)
        var facts = Self.fine()
        facts.pins = CheckPlowR.Pins(waiting: counts.waiting, notFound: counts.notFound, running: false, mapBusy: false)
        let app = CheckPlowR.AppInfo(version: "2.0.0", build: "300", system: "26.1", model: "iPhone17,3")
        let text = CheckPlowR.diagnostics(app: app, facts: facts, counts: CheckPlowR.recordCounts(in: store.context),
                                          problems: problems.entries)
        store.planted += [fileName, saveLine]
        return (text, store)
    }

    @Test func theDiagnosticsHaveCountsAndStates() async throws {
        let (text, _) = try await plantedText()
        // Shared outside Mail, the text says where it goes.
        #expect(text.hasPrefix("Send to \(CheckPlowR.supportAddress)\n"))
        #expect(text.contains("\nPlowR diagnostics\n"))
        #expect(text.contains("App: 2.0.0 (300)"))
        #expect(text.contains("iOS: 26.1"))
        #expect(text.contains("Device: iPhone17,3"))
        #expect(text.contains("iCloud sync on this device: on"))
        #expect(text.contains("App Store last answered: "))
        #expect(text.contains("- Location [fine]: Always, Precise"))
        #expect(text.contains("- Notifications [fine]: Allowed"))
        #expect(text.contains("- Plan [fine]: Pro"))
        // Every model, by count: three clients, one of each of the rest.
        #expect(text.contains("- Client: 3"))
        for model in PlowRApp.models where model != Client.self {
            #expect(text.contains("- \(String(describing: model)): 1"), "\(model)")
        }
        // The planted failures, in PlowR's words with their domain and code.
        #expect(text.contains("Save: A save failed ("))
        #expect(text.contains("Share: Couldn't make a PDF to share ("))
        #expect(text.contains("iCloud: An upload to iCloud failed (CKErrorDomain 25)"))
        #expect(text.contains("Pins: The map didn't know an address"))
        // The pins the store has: the import-tagged client without one.
        #expect(text.contains("Map Pins [worthFixing]: "))
    }

    /// The same, with the facts the screen itself gathers from the store.
    @Test func theGatheredDiagnosticsHaveNoClientDetail() async throws {
        let store = try PlantedStore()
        let facts = await CheckPlowRGathering.facts(context: store.context, operatorID: store.operatorID,
                                                    access: Access(plan: .free, clientCount: 3))
        #expect(facts.pins.notFound == 1 && facts.pins.waiting == 1)
        let app = CheckPlowR.AppInfo(version: "2.0.0", build: "300", system: "26.1", model: "iPhone17,3")
        let text = CheckPlowR.diagnostics(app: app, facts: facts, counts: CheckPlowR.recordCounts(in: store.context),
                                          problems: [])
        #expect(text.contains("Map Pins [worthFixing]: 1 client or property waiting for a pin"))
        for word in store.planted + store.numbers {
            #expect(!text.contains(word), "\(word) leaked into the diagnostics")
        }
    }

    @Test func theDiagnosticsHaveNoClientDetail() async throws {
        let (text, store) = try await plantedText()
        // Every model was filled, so a leak through any of them would show.
        for model in PlowRApp.models {
            #expect(CheckPlowR.recordCounts(in: store.context, models: [model]).first?.count ?? 0 > 0, "\(model) not planted")
        }
        #expect(store.planted.count > 50)
        for word in store.planted {
            #expect(!text.contains(word), "\(word) leaked into the diagnostics")
        }
        for number in store.numbers {
            #expect(!text.contains(number), "\(number) leaked into the diagnostics")
        }
    }
}

