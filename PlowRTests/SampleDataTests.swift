import Foundation
import SwiftData
import Testing
@testable import PlowR

/// First run, slice 2: no role screen, setup's Skip and Back, and Explore
/// with Sample Data with its Clear.
@MainActor
struct SampleDataTests {
    private let op = "op"
    private let now = Date(timeIntervalSince1970: 1_795_000_000)

    /// An in-memory store; the container is returned to keep it alive.
    private func store() throws -> (ModelContainer, ModelContext) {
        let container = try ModelContainer(
            for: Schema(PlowRApp.models),
            configurations: ModelConfiguration(isStoredInMemoryOnly: true, cloudKitDatabase: .none))
        let context = container.mainContext
        context.autosaveEnabled = false
        return (container, context)
    }

    private func defaults() throws -> UserDefaults {
        let name = "SampleDataTests.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: name))
        defaults.removePersistentDomain(forName: name)
        return defaults
    }

    private func count<T: PersistentModel>(_ type: T.Type, in context: ModelContext) -> Int {
        (try? context.fetchCount(FetchDescriptor<T>())) ?? -1
    }

    /// Every model's count, in `PlowRApp.models` order.
    private func counts(in context: ModelContext) -> [Int] {
        PlowRApp.models.map { count($0, in: context) }
    }

    private func fetch<T: PersistentModel>(_ type: T.Type, in context: ModelContext) throws -> [T] {
        try context.fetch(FetchDescriptor<T>())
    }

    // MARK: - Role

    @Test func anEmptyRoleIsABusinessAndClientStaysClient() {
        let empty = UserRole.resolved("")
        let client = UserRole.resolved(UserRole.client)
        let business = UserRole.resolved(UserRole.business)
        #expect(empty == "operator")
        #expect(client == "client")
        #expect(business == "operator")
        #expect(!UserRole.offersClientMode)
    }

    // MARK: - Setup's Skip

    @Test func typedThenSkippedSavesNothing() throws {
        let (container, context) = try store()
        defer { _ = container }
        var answers = FirstRun.Answers()
        answers.companyName = "Hillside Grounds"
        answers.address = "1 Main St"
        answers.categories = ["lawn"]
        answers.taxRate = "7"
        let skipped: Set<FirstRun.Part> = [.business, .services, .tax]
        let saved = FirstRun.toSave(answers, skipped: skipped)
        #expect(saved == FirstRun.Answers())
        // What was typed is still there for Back.
        #expect(answers.companyName == "Hillside Grounds")

        FirstRun.save(saved, operatorID: op, in: context)
        #expect(count(BusinessProfile.self, in: context) == 0)
        #expect(count(ServiceItem.self, in: context) == 0)
    }

    @Test func typedSkippedThenBackAndContinueSavesIt() throws {
        let (container, context) = try store()
        defer { _ = container }
        var answers = FirstRun.Answers()
        answers.companyName = "Hillside Grounds"
        answers.taxRate = "7"
        var skipped: Set<FirstRun.Part> = [.business, .tax]
        skipped.remove(.business)       // Back, then Continue on the business step
        let saved = FirstRun.toSave(answers, skipped: skipped)
        #expect(saved.companyName == "Hillside Grounds")
        #expect(saved.taxRate.isEmpty)  // tax is still skipped

        FirstRun.save(saved, operatorID: op, in: context)
        let profile = try #require(try fetch(BusinessProfile.self, in: context).first)
        #expect(profile.companyName == "Hillside Grounds")
        #expect(profile.defaultTaxRate == 0)
    }

    // MARK: - Adding

    @Test func sampleDataAddsWhatItSaysEveryClientTagged() throws {
        let (container, context) = try store()
        defer { _ = container }
        let prefs = try defaults()
        #expect(SampleData.add(operatorID: op, in: context, now: now, defaults: prefs))

        let clients = try fetch(Client.self, in: context)
        #expect(clients.count == 6)
        #expect(clients.allSatisfy { SampleData.isSample($0) && $0.operatorID == op })
        #expect(clients.allSatisfy { $0.phone.contains("555-01") && $0.address.hasSuffix("NH 03743") })
        let routes = try fetch(PlowRoute.self, in: context)
        #expect(routes.count == 1)
        #expect((routes.first?.stops ?? []).count == 5)
        #expect(prefs.string(forKey: SampleData.routeKey(op)) == routes.first?.id.uuidString)

        let visits = try fetch(ScheduledVisit.self, in: context)
        let today = visits.filter { Calendar.current.isDate($0.scheduledDate, inSameDayAs: now) }
        #expect(visits.count == 3)
        #expect(today.count == 2)
        let documents = try fetch(Proposal.self, in: context)
        let statuses = Set(documents.filter(\.isInvoice).map { $0.invoiceStatus(now: now) })
        #expect(statuses == [.overdue, .sent, .paid, .draft])
        #expect(documents.filter { !$0.isInvoice }.count == 1)
        #expect(count(ServiceRecord.self, in: context) == 22)
        #expect(count(SentText.self, in: context) == 3)
        // Not a business profile, not services, not settings.
        #expect(count(BusinessProfile.self, in: context) == 0)
        #expect(count(ServiceItem.self, in: context) == 0)
        // With no catalog, every line is "Service visit"; nothing snow-only.
        let lineNames = Set(try fetch(ProposalLineItem.self, in: context).map(\.serviceName))
        #expect(lineNames == ["Service visit"])
        let words = clients.map(\.name) + clients.map(\.address) + routes.map(\.name)
            + Array(lineNames) + (try fetch(SentText.self, in: context)).map(\.body)
        let snowy = words.filter { $0.lowercased().contains("plow") || $0.lowercased().contains("snow") }
        #expect(snowy.isEmpty)
    }

    @Test func theCatalogNamesTheLines() throws {
        let (container, context) = try store()
        defer { _ = container }
        context.insert(ServiceItem(name: "Lawn Mowing", category: "lawn", unitType: "flat", pricePerUnit: 45,
                                   operatorID: op, sortOrder: 0))
        context.insert(ServiceItem(name: "Edging", category: "lawn", unitType: "flat", pricePerUnit: 30,
                                   operatorID: op, sortOrder: 1))
        #expect(SampleData.add(operatorID: op, in: context, now: now, defaults: try defaults()))
        let lineNames = Set(try fetch(ProposalLineItem.self, in: context).map(\.serviceName))
        #expect(lineNames == ["Lawn Mowing", "Edging"])
    }

    @Test func sampleDataIsNeverAddedTwice() throws {
        let (container, context) = try store()
        defer { _ = container }
        let prefs = try defaults()
        #expect(SampleData.add(operatorID: op, in: context, now: now, defaults: prefs))
        let once = counts(in: context)
        #expect(!SampleData.add(operatorID: op, in: context, now: now, defaults: prefs))
        #expect(counts(in: context) == once)
    }

    @Test func notOfferedOnceARealClientOrRouteExists() throws {
        #expect(SampleData.isOffered(clientCount: 0, routeCount: 0, iCloudInUse: false, importEnded: false))
        #expect(!SampleData.isOffered(clientCount: 1, routeCount: 0, iCloudInUse: false, importEnded: false))
        #expect(!SampleData.isOffered(clientCount: 0, routeCount: 1, iCloudInUse: false, importEnded: false))

        let (container, context) = try store()
        defer { _ = container }
        context.insert(Client(name: "Real Person", phone: "", address: "", operatorID: op))
        try context.save()
        #expect(!SampleData.add(operatorID: op, in: context, now: now, defaults: try defaults()))
        #expect(count(Client.self, in: context) == 1)
        #expect(count(Proposal.self, in: context) == 0)
    }

    /// A new phone of a business already using PlowR looks empty until
    /// iCloud's first import ends: no offer before then where iCloud is in
    /// use, and still none once the import brought clients or routes.
    @Test func notOfferedBeforeICloudsFirstImportWhereICloudIsInUse() {
        #expect(!SampleData.isOffered(clientCount: 0, routeCount: 0, iCloudInUse: true, importEnded: false))
        #expect(SampleData.isOffered(clientCount: 0, routeCount: 0, iCloudInUse: true, importEnded: true))
        #expect(!SampleData.isOffered(clientCount: 3, routeCount: 0, iCloudInUse: true, importEnded: true))
        #expect(!SampleData.isOffered(clientCount: 0, routeCount: 1, iCloudInUse: true, importEnded: true))
        // Not in use: nothing to wait for.
        for state in [ICloudStatus.State.noAccount, .restricted, .localOnly, .turnedOff] {
            #expect(!SampleData.iCloudInUse(state))
        }
        // In use, or not known yet: wait.
        for state in [ICloudStatus.State.checking, .available, .temporarilyUnavailable, .couldNotDetermine] {
            #expect(SampleData.iCloudInUse(state))
        }
        #expect(SampleData.offerDetail.contains("before you add your own clients"))
    }

    /// Home's check reads the live iCloud state and the watch's SUCCEEDED
    /// import: a failed first import doesn't open the offer, a later
    /// successful one does, and with iCloud not in use nothing is waited for.
    @Test func theDashboardsOfferCheckUsesICloudStateAndASucceededImport() {
        let watch = CloudImportWatch()
        #expect(!SampleData.isOffered(clientCount: 0, routeCount: 0, iCloud: .available, watch: watch))
        #expect(SampleData.isOffered(clientCount: 0, routeCount: 0, iCloud: .noAccount, watch: watch))
        #expect(SampleData.isOffered(clientCount: 0, routeCount: 0, iCloud: .turnedOff, watch: watch))
        watch.record(importEnded: true, succeeded: false)          // failed
        #expect(watch.importEnded)
        #expect(!SampleData.isOffered(clientCount: 0, routeCount: 0, iCloud: .available, watch: watch))
        #expect(!SampleData.isOffered(clientCount: 0, routeCount: 0, iCloud: .checking, watch: watch))
        watch.record(importEnded: true, succeeded: true)
        #expect(SampleData.isOffered(clientCount: 0, routeCount: 0, iCloud: .available, watch: watch))
        #expect(!SampleData.isOffered(clientCount: 1, routeCount: 0, iCloud: .available, watch: watch))
        #expect(!SampleData.isOffered(clientCount: 0, routeCount: 1, iCloud: .available, watch: watch))
    }

    /// A sample route with no stops (not synced yet, or emptied) isn't the
    /// business's own; an empty route of its own still is.
    @Test func aStoplessSampleRouteTicksOffNoStep() throws {
        let prefs = try defaults()
        let sample = Client(name: "Dana Whitfield", phone: "", address: "", operatorID: op)
        sample.tags = [SampleData.tag]
        let named = PlowRoute(name: SampleData.routeName, operatorID: op)
        let recorded = PlowRoute(name: "Renamed", operatorID: op)
        prefs.set(recorded.id.uuidString, forKey: SampleData.routeKey(op))
        let own = PlowRoute(name: "Tuesday", operatorID: op)
        let real = SampleData.realRecords(clients: [sample], routes: [named, recorded, own], documents: [],
                                          defaults: prefs)
        #expect(real.routes.map(\.id) == [own.id])
        // With no sample clients, an empty route of the sample name is the
        // business's own (as Clear treats it).
        let none = SampleData.realRecords(clients: [], routes: [named], documents: [], defaults: try defaults())
        #expect(none.routes.map(\.id) == [named.id])
    }

    /// Sample records never tick off a Get Started step.
    @Test func sampleDataTicksOffNoGetStartedStep() throws {
        let (container, context) = try store()
        defer { _ = container }
        #expect(SampleData.add(operatorID: op, in: context, now: now, defaults: try defaults()))
        var list = FirstRun.checklist(operatorID: op, in: context, alertsUndecided: false)
        #expect(!list.clientAdded)
        #expect(!list.routeMade)
        #expect(!list.invoiceSent)

        // The business's own client, route and sent invoice do.
        let real = Client(name: "Real Person", phone: "", address: "", operatorID: op)
        context.insert(real)
        let route = PlowRoute(name: "Tuesday", operatorID: op)
        context.insert(route)
        let invoice = Proposal(operatorID: op, client: real)
        invoice.invoiceNumber = "INV-0100"
        invoice.invoiceSentAt = now
        context.insert(invoice)
        try context.save()
        list = FirstRun.checklist(operatorID: op, in: context, alertsUndecided: false)
        #expect(list.clientAdded)
        #expect(list.routeMade)
        #expect(list.invoiceSent)
    }

    // MARK: - What counts as sample

    @Test func aRealClientTaggedSampleIsNotSample() {
        let real = Client(name: "Jordan Reyes", phone: "555-867-5309", address: "", operatorID: op)
        real.tags = [SampleData.tag]
        #expect(!SampleData.isSample(real))
        #expect(!SampleData.showsNotice(clients: [real], operatorID: op))
        // Still a sample by name, or by phone after a rename.
        let byName = Client(name: "Dana Whitfield", phone: "", address: "", operatorID: op)
        byName.tags = [SampleData.tag]
        #expect(SampleData.isSample(byName))
        let byPhone = Client(name: "Dana W.", phone: "603-555-0101", address: "", operatorID: op)
        byPhone.tags = [SampleData.tag]
        #expect(SampleData.isSample(byPhone))
        #expect(SampleData.showsNotice(clients: [real, byPhone], operatorID: op))
        byPhone.tags = []
        #expect(!SampleData.isSample(byPhone))
    }

    // MARK: - Clearing

    /// A real client tagged Sample (tags are free text, and come in by CSV)
    /// and an untagged one keep their invoices and payments through Clear.
    @Test func clearLeavesRealClientsInvoicesAndPayments() throws {
        let (container, context) = try store()
        defer { _ = container }
        let prefs = try defaults()
        #expect(SampleData.add(operatorID: op, in: context, now: now, defaults: prefs))
        var owners: [Client] = []
        for (index, tags) in [[SampleData.tag], []].enumerated() {
            let client = Client(name: "Real Person \(index)", phone: "555-867-530\(index)", address: "", operatorID: op)
            client.tags = tags
            context.insert(client)
            let item = ProposalLineItem(serviceName: "Work", zoneLabel: "", quantity: 1, unitType: "flat", unitPrice: 100)
            context.insert(item)
            let invoice = Proposal(operatorID: op, client: client)
            invoice.invoiceNumber = "INV-09\(index)0"
            invoice.invoiceSentAt = now
            invoice.lineItems = [item]
            context.insert(invoice)
            #expect(Payments.record(40, method: "Check", receivedAt: now, on: invoice, in: context, now: now) != nil)
            owners.append(client)
        }
        try context.save()
        let ownerKeys = Set(owners.map(\.id.uuidString))
        #expect(!SampleData.showsNotice(clients: owners, operatorID: op))

        #expect(SampleData.clear(operatorID: op, in: context, now: now, defaults: prefs))
        #expect(Set(try fetch(Client.self, in: context).map(\.id)) == Set(owners.map(\.id)))
        let documents = try fetch(Proposal.self, in: context)
        #expect(documents.count == 2)
        #expect(Set(documents.map(\.clientID)) == ownerKeys)
        let payments = try fetch(Payment.self, in: context)
        #expect(payments.count == 2)
        #expect(Set(payments.map(\.clientID)) == ownerKeys)
        // Home's notice is gone, and the tagged real client didn't keep it up.
        #expect(!SampleData.showsNotice(clients: try fetch(Client.self, in: context), operatorID: op))
    }

    /// On another device, or after a reinstall, the route's stops may not
    /// have synced: a route with the sample name and no stops goes with the
    /// sample clients. With no sample clients left to clear, it's the
    /// business's own and stays.
    @Test func clearTakesAnEmptySampleNamedRouteOnlyWithSampleClients() throws {
        let (container, context) = try store()
        defer { _ = container }
        #expect(SampleData.add(operatorID: op, in: context, now: now, defaults: try defaults()))
        let route = try #require(try fetch(PlowRoute.self, in: context).first)
        for stop in route.stops ?? [] { context.delete(stop) }
        route.stops = []
        try context.save()
        #expect(SampleData.clear(operatorID: op, in: context, now: now, defaults: try defaults()))
        #expect(count(PlowRoute.self, in: context) == 0)

        context.insert(PlowRoute(name: SampleData.routeName, operatorID: op))
        try context.save()
        #expect(SampleData.clear(operatorID: op, in: context, now: now, defaults: try defaults()))
        #expect(count(PlowRoute.self, in: context) == 1)
    }

    /// Never a route with a stop that isn't a sample client's: not by name,
    /// and not even the one this device recorded.
    @Test func clearNeverTakesARouteWithARealStop() throws {
        let sample = UUID()
        let real = UUID()
        let recorded = UUID().uuidString
        #expect(!SampleData.isSampleRoute(id: recorded, name: "Renamed", stopClientIDs: [sample, real],
                                          sampleIDs: [sample], recordedID: recorded))
        #expect(!SampleData.isSampleRoute(id: "x", name: SampleData.routeName, stopClientIDs: [real],
                                          sampleIDs: [sample], recordedID: nil))
        #expect(SampleData.isSampleRoute(id: recorded, name: "Renamed", stopClientIDs: [sample],
                                         sampleIDs: [sample], recordedID: recorded))
        #expect(!SampleData.isSampleRoute(id: "x", name: "Renamed", stopClientIDs: [],
                                          sampleIDs: [sample], recordedID: nil))

        let (container, context) = try store()
        defer { _ = container }
        let prefs = try defaults()
        #expect(SampleData.add(operatorID: op, in: context, now: now, defaults: prefs))
        let client = Client(name: "Real Person", phone: "", address: "", operatorID: op)
        context.insert(client)
        let route = try #require(try fetch(PlowRoute.self, in: context).first)
        route.name = "My Monday"
        let stop = RouteStop(order: 9, client: client)
        context.insert(stop)
        route.stops = (route.stops ?? []) + [stop]
        try context.save()
        #expect(SampleData.clear(operatorID: op, in: context, now: now, defaults: prefs))
        let kept = try fetch(PlowRoute.self, in: context)
        #expect(kept.map(\.name) == ["My Monday"])
        #expect((kept.first?.stops ?? []).map(\.clientID) == [client.id])
    }

    @Test func clearBringsEveryModelBackToItsCountBefore() throws {
        let (container, context) = try store()
        defer { _ = container }
        let prefs = try defaults()
        let before = counts(in: context)
        #expect(SampleData.add(operatorID: op, in: context, now: now, defaults: prefs))
        // Something the user made for a sample client goes with them.
        let sample = try #require(try fetch(Client.self, in: context).first)
        context.insert(ScheduledVisit(operatorID: op, clientID: sample.id.uuidString, clientName: sample.name,
                                      clientAddress: sample.address, scheduledDate: now.addingTimeInterval(86_400 * 9)))
        try context.save()
        #expect(counts(in: context) != before)

        #expect(SampleData.clear(operatorID: op, in: context, now: now, defaults: prefs))
        let after = counts(in: context)
        #expect(after == before)
        #expect(prefs.string(forKey: SampleData.routeKey(op)) == nil)
    }

    @Test func clearLeavesARealClientAndOneWhoseTagWasRemoved() throws {
        let (container, context) = try store()
        defer { _ = container }
        let prefs = try defaults()
        #expect(SampleData.add(operatorID: op, in: context, now: now, defaults: prefs))
        let real = Client(name: "Real Person", phone: "", address: "", operatorID: op)
        context.insert(real)
        let clients = try fetch(Client.self, in: context)
        // Dana is on the route and has a visit coming; untagged, she's theirs.
        let kept = try #require(clients.first { $0.name == "Dana Whitfield" })
        kept.tags = []
        try context.save()
        let keptRecords = ServiceLog.records(ofClient: kept.id.uuidString, in: context).count
        #expect(keptRecords == 4)

        #expect(SampleData.clear(operatorID: op, in: context, now: now, defaults: prefs))
        let left = try fetch(Client.self, in: context)
        #expect(Set(left.map(\.name)) == ["Real Person", "Dana Whitfield"])
        #expect(ServiceLog.records(ofClient: kept.id.uuidString, in: context).count == keptRecords)
        // Her stop is still on the route, so the route is hers too.
        let route = try #require(try fetch(PlowRoute.self, in: context).first)
        #expect((route.stops ?? []).map(\.clientID) == [kept.id])
        #expect(SampleData.sampleClients(operatorID: op, in: context).isEmpty)
    }

    /// On another device (no route ID in its preferences) the route is found
    /// by its name while only sample clients are on it; a route of the same
    /// name with a real client's stop is left.
    @Test func clearFindsTheRouteByNameOnlyWhileItsStopsAreSample() throws {
        let (container, context) = try store()
        defer { _ = container }
        #expect(SampleData.add(operatorID: op, in: context, now: now, defaults: try defaults()))
        let elsewhere = try defaults()
        #expect(SampleData.clear(operatorID: op, in: context, now: now, defaults: elsewhere))
        #expect(count(PlowRoute.self, in: context) == 0)

        #expect(SampleData.add(operatorID: op, in: context, now: now, defaults: try defaults()))
        let real = Client(name: "Real Person", phone: "", address: "", operatorID: op)
        context.insert(real)
        let route = try #require(try fetch(PlowRoute.self, in: context).first)
        let stop = RouteStop(order: 9, client: real)
        context.insert(stop)
        route.stops = (route.stops ?? []) + [stop]
        try context.save()
        #expect(SampleData.clear(operatorID: op, in: context, now: now, defaults: try defaults()))
        let kept = try fetch(PlowRoute.self, in: context)
        #expect(kept.count == 1)
        #expect((kept.first?.stops ?? []).map(\.clientID) == [real.id])
    }

    // MARK: - Reminders

    @Test func sampleInvoicesNeverCountAsOverdueForTheReminder() throws {
        let (container, context) = try store()
        defer { _ = container }
        // Today: the reminder reads each invoice's status as of now.
        #expect(SampleData.add(operatorID: op, in: context, now: .now, defaults: try defaults()))
        let documents = try fetch(Proposal.self, in: context)
        let clients = try fetch(Client.self, in: context)
        #expect(documents.contains { $0.invoiceStatus == .overdue })
        #expect(NotificationService.overdueReminderCount(documents, clients: clients) == 0)

        // Once a client's Sample tag is off, their overdue invoice counts.
        let overdue = try #require(documents.first { $0.invoiceStatus == .overdue })
        let owner = try #require(clients.first { $0.id.uuidString == overdue.clientID })
        owner.tags = []
        #expect(NotificationService.overdueReminderCount(documents, clients: clients) == 1)
    }

    @Test func sampleClientsGetNoFollowUp() throws {
        let (container, context) = try store()
        defer { _ = container }
        // A sample client (tagged, and one of SampleData.clients by name).
        let quoted = Client(name: "Dana Whitfield", phone: "", address: "", operatorID: op)
        quoted.tags = [SampleData.tag]
        context.insert(quoted)
        context.insert(Proposal(operatorID: op, client: quoted))
        quoted.lastMessageSentAt = now.addingTimeInterval(-7 * 86_400)
        try context.save()
        #expect(FollowUpReminders.due(operatorID: op, in: context, now: now).isEmpty)

        quoted.tags = []
        let due = FollowUpReminders.due(operatorID: op, in: context, now: now)
        #expect(due.map(\.client.name) == ["Dana Whitfield"])
    }
}
