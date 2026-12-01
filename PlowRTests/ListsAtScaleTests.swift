import Foundation
import SwiftData
import Testing
@testable import PlowR

/// Screens that worked in proportion to everything on file, on every
/// redraw, now do less (fix/lists-at-scale). Every figure shown must be
/// exactly what it was: each new one-pass or memoized answer is compared
/// with the per-row rule it replaced, on a mixed set of records.
@MainActor
struct ListsAtScaleTests {
    typealias Harness = ActiveRouteStoreTests.Harness

    // MARK: - A mixed set of documents

    private func invoice(_ h: Harness, for client: Client, total: Double, number: String,
                         operatorID: String = "op", sentDaysAgo: Double? = 1, dueDaysAgo: Double? = nil) -> Proposal {
        let invoice = Proposal(operatorID: operatorID, client: client)
        invoice.invoiceNumber = number
        if let sentDaysAgo { invoice.invoiceSentAt = h.clock.addingTimeInterval(-86_400 * sentDaysAgo) }
        // Overdue goes by today's real date (`invoiceStatus`), not the harness clock.
        if let dueDaysAgo { invoice.invoiceDueDate = Date().addingTimeInterval(-86_400 * dueDaysAgo) }
        let item = ProposalLineItem(serviceName: "Clear", zoneLabel: "", quantity: 1, unitType: "flat", unitPrice: total)
        h.context.insert(item)
        h.context.insert(invoice)
        invoice.lineItems = [item]
        return invoice
    }

    /// Clients 0-5 of "op", one client of "other", and documents of every
    /// kind: owed, part-paid, paid, void, overdue, a draft nobody has seen,
    /// a proposal, a revised invoice, a deleted client's, another business's.
    private func mixedDocuments(_ h: Harness) throws -> (mine: [Client], theirs: Client) {
        let mine = h.clients
        let theirs = Client(name: "Elsewhere", phone: "", address: "1 Far Rd", operatorID: "other")
        h.context.insert(theirs)
        // 0: owed and part-paid, one of them overdue.
        _ = invoice(h, for: mine[0], total: 120, number: "INV-1")
        let partPaid = invoice(h, for: mine[0], total: 200.10, number: "INV-2", sentDaysAgo: 40, dueDaysAgo: 10)
        try #require(Payments.record(50.05, method: "cash", receivedAt: h.clock, on: partPaid, in: h.context,
                                     now: h.clock) != nil)
        // 1: paid in full, and a void one.
        let paid = invoice(h, for: mine[1], total: 80, number: "INV-3")
        try #require(Payments.record(80, method: "cash", receivedAt: h.clock, on: paid, in: h.context,
                                     now: h.clock) != nil)
        let void = invoice(h, for: mine[1], total: 999, number: "INV-4")
        void.voidedAt = h.clock
        // 2: a draft nobody has seen (not owed), and a proposal.
        _ = invoice(h, for: mine[2], total: 75, number: "INV-5", sentDaysAgo: nil)
        let proposal = Proposal(operatorID: "op", client: mine[2])
        h.context.insert(proposal)
        // 3: revised (the original void, the revision owed).
        let original = invoice(h, for: mine[3], total: 300, number: "INV-6", sentDaysAgo: 30, dueDaysAgo: 5)
        _ = ServiceLog.revise(original, client: mine[3], now: h.clock, in: h.context)
        // 4: nothing at all. A client deleted, their documents kept.
        let gone = Client(name: "Gone", phone: "", address: "", operatorID: "op")
        h.context.insert(gone)
        _ = invoice(h, for: gone, total: 45, number: "INV-7", sentDaysAgo: 60, dueDaysAgo: 30)
        h.context.delete(gone)
        // Another business's, for their own client.
        _ = invoice(h, for: theirs, total: 500, number: "X-1", operatorID: "other", sentDaysAgo: 60, dueDaysAgo: 30)
        try h.context.save()
        return (mine, theirs)
    }

    private func documents(_ h: Harness) throws -> [Proposal] {
        try h.context.fetch(FetchDescriptor<Proposal>())
    }

    // The rules the Clients list used per row before this change, kept here
    // to hold the new figures to.
    private func oldOutstandingBalance(for client: Client, in all: [Proposal]) -> Double {
        Payments.owed(all.filter { $0.clientID == client.id.uuidString })
    }

    private func oldHasOverdue(for client: Client, in all: [Proposal]) -> Bool {
        all.contains { $0.clientID == client.id.uuidString && $0.invoiceStatus == .overdue }
    }

    // MARK: - 1. The Clients list's money, in one pass

    @Test func theOnePassFiguresEqualThePerRowOnes() throws {
        let h = try Harness(stopCount: 6)
        let (mine, _) = try mixedDocuments(h)
        let all = try documents(h)
        let figures = ClientMoney.byClient(all, operatorID: "op")
        for client in mine {
            let new = ClientMoney.figures(for: client.id.uuidString, in: figures)
            let oldOwed = oldOutstandingBalance(for: client, in: all)
            let oldOverdue = oldHasOverdue(for: client, in: all)
            #expect(new.owed == oldOwed, "\(client.name)")
            #expect(new.isOverdue == oldOverdue, "\(client.name)")
        }
        // The set has something to compare: owed, part-paid, overdue.
        let first = ClientMoney.figures(for: mine[0].id.uuidString, in: figures)
        #expect(first == ClientMoney.Figures(owed: 270.05, isOverdue: true))
        let second = ClientMoney.figures(for: mine[1].id.uuidString, in: figures)
        #expect(second == ClientMoney.none)
        let third = ClientMoney.figures(for: mine[2].id.uuidString, in: figures)
        #expect(third == ClientMoney.none)
        let revised = ClientMoney.figures(for: mine[3].id.uuidString, in: figures)
        #expect(revised.owed == 300)
        #expect(ClientMoney.figures(for: mine[4].id.uuidString, in: figures) == ClientMoney.none)
    }

    @Test func anotherBusinesssDocumentsAreLeftOut() throws {
        let h = try Harness(stopCount: 1)
        _ = invoice(h, for: h.client, total: 100, number: "INV-1")
        // Carrying this client's ID, but not this business's.
        _ = invoice(h, for: h.client, total: 900, number: "X-1", operatorID: "other", sentDaysAgo: 60, dueDaysAgo: 30)
        try h.context.save()
        let figures = ClientMoney.byClient(try documents(h), operatorID: "op")
        let mine = ClientMoney.figures(for: h.client.id.uuidString, in: figures)
        #expect(mine == ClientMoney.Figures(owed: 100, isOverdue: false))
    }

    @Test func theFiguresAreWorkedOutAgainOnlyWhenTheDocumentsMayHaveChanged() {
        let memo = ClientMoneyMemo()
        let day = Date(timeIntervalSince1970: 1_800_000_000)
        let key = ClientMoneyMemo.Key(operatorID: "op", documentCount: 3, day: day, dataVersion: 0)
        let one = ["a": ClientMoney.Figures(owed: 1, isOverdue: false)]
        _ = memo.figures(for: key) { one }
        let again = memo.figures(for: key) { [:] }
        #expect(again == one)
        #expect(memo.computed == 1)
        var saved = key
        saved.dataVersion = 1
        #expect(memo.figures(for: saved) { [:] }.isEmpty)
        var nextDay = saved
        nextDay.day = day.addingTimeInterval(86_400)
        _ = memo.figures(for: nextDay) { [:] }
        #expect(memo.computed == 3)
    }

    // MARK: - 2. Debounced search

    @Test func theSearchWaitsForTypingToStop() async {
        var waited: [Duration] = []
        let typed = await ClientListSearch.settled("smi", sleep: { waited.append($0) })
        #expect(typed == "smi")
        #expect(waited == [.milliseconds(250)])
        #expect(ClientListSearch.delay == .milliseconds(250))
        // More typed: the wait is cancelled, and this search never applies.
        let cancelled = await ClientListSearch.settled("smit", sleep: { _ in throw CancellationError() })
        #expect(cancelled == nil)
    }

    @Test func clearingTheSearchAppliesAtOnce() async {
        var waited = 0
        let cleared = await ClientListSearch.settled("", sleep: { _ in waited += 1 })
        let spaces = await ClientListSearch.settled("   ", sleep: { _ in waited += 1 })
        #expect(cleared == "")
        #expect(spaces == "   ")
        #expect(waited == 0)
    }

    // MARK: - 3. One name order

    @Test func clientsSortByOneNameOrder() throws {
        let h = try Harness(stopCount: 0)
        let names = ["Zimmer", "de Vries", "Client 10", "Émile", "Client 2", "adams", "Emile"]
        let clients = names.map { Client(name: $0, phone: "", address: "", operatorID: "op") }
        clients.forEach { h.context.insert($0) }
        let sorted = ClientSearch.sortedByName(clients).map(\.name)
        #expect(Array(sorted.prefix(4)) == ["adams", "Client 2", "Client 10", "de Vries"])
        #expect(sorted.last == "Zimmer")
        // "Émile" and "Emile" are equal names: by ID, the same way every time.
        let emiles = clients.filter { $0.name == "Émile" || $0.name == "Emile" }
            .sorted { $0.id.uuidString < $1.id.uuidString }.map(\.name)
        let shown = sorted.filter { $0 == "Émile" || $0 == "Emile" }
        #expect(shown == emiles)
        #expect(ClientSearch.sortedByName(clients.reversed()).map(\.name) == sorted)
        // Route building uses it too.
        let routable = Client.routable(from: clients, operatorID: "op").map(\.name)
        #expect(routable == sorted)
    }

    // MARK: - 4. Remembered sort and filter

    @Test func theSortFilterAndTagAreRemembered() throws {
        let defaults = try #require(UserDefaults(suiteName: "ListsAtScaleTests-\(UUID().uuidString)"))
        let empty = ClientListPrefs.load(from: defaults, availableTags: [])
        #expect(empty == ClientListPrefs.Choice(sort: .name, filter: .all, tag: nil))
        defaults.set(ClientSortOption.mostVisits.rawValue, forKey: ClientListPrefs.sortKey)
        defaults.set(ClientFilterOption.owesMoney.rawValue, forKey: ClientListPrefs.filterKey)
        defaults.set("Weekly", forKey: ClientListPrefs.tagKey)
        let kept = ClientListPrefs.load(from: defaults, availableTags: ["Monthly", "Weekly"])
        #expect(kept == ClientListPrefs.Choice(sort: .mostVisits, filter: .owesMoney, tag: "Weekly"))
        // No client has the tag any more: no tag filter.
        let stale = ClientListPrefs.load(from: defaults, availableTags: ["Monthly"])
        #expect(stale.tag == nil)
        #expect(stale.sort == .mostVisits)
        // A value this version doesn't know: the default.
        defaults.set("Sorted Somehow", forKey: ClientListPrefs.sortKey)
        #expect(ClientListPrefs.load(from: defaults, availableTags: []).sort == .name)
    }

    // MARK: - 5. Owes Money

    @Test func owesMoneyIsABalanceAboveZero() throws {
        let h = try Harness(stopCount: 6)
        let (mine, _) = try mixedDocuments(h)
        let figures = ClientMoney.byClient(try documents(h), operatorID: "op")
        let owing = mine.filter { ClientMoney.figures(for: $0.id.uuidString, in: figures).owed > 0 }
        #expect(Set(owing.map(\.id)) == Set([mine[0].id, mine[3].id]))
        #expect(ClientFilterOption.allCases.contains(.owesMoney))
        #expect(ClientFilterOption.owesMoney.rawValue == "Owes Money")
    }

    // MARK: - 6. Home loads only the business's rows

    /// What Home shows, worked out by the same functions DashboardView
    /// calls, from whatever the queries loaded.
    private struct HomeFigures: Equatable {
        var profileID: UUID?
        var clientIDs: [UUID]
        var outstanding: Double
        var overdueCount: Int
        var attention: [DashboardAttention]
        var todayVisitIDs: [UUID]
        var upcomingVisitIDs: [UUID]
        var routeIDs: [UUID]
        var lastRuns: [UUID: Date]
        var pipeline: [String]
        var storm: StormWatch.Storm?
        var startable: [UUID]
    }

    private func homeFigures(profiles: [BusinessProfile], clients: [Client], visits: [ScheduledVisit],
                             routes: [PlowRoute], documents: [Proposal], records: [ServiceRecord],
                             contracts: [Contract], services: [ServiceItem], checks: [TriggerCheck],
                             forecast: [DayForecast], now: Date) -> HomeFigures {
        let op = "op"
        let myClients = clients.filter { $0.operatorID == op }
        let myDocuments = documents.filter { $0.operatorID == op }
        let overdue = myDocuments.filter { $0.invoiceStatus == .overdue }
        let due = ContractInstallments.allDue(contracts, operatorID: op, now: now)
        let drafts = myDocuments.filter { $0.isInvoice && $0.invoiceStatus == .draft }
        let pipeline = Pipeline.entries(clients, operatorID: op,
                                        facts: Pipeline.Facts(documents: documents, records: records, visits: visits,
                                                              stops: routes.flatMap { $0.stops ?? [] }),
                                        now: now)
        let profile = BusinessProfiles.current(profiles, operatorID: op)
        let attention = DashboardToday.attention(
            overdue: (overdue.count, Payments.balance(of: overdue)),
            paymentsDue: (due.count, ContractInstallments.amountDue(due, defaultTaxRate: profile?.defaultTaxRate)),
            readyToSend: (drafts.count, Payments.balance(of: drafts)),
            followUps: pipeline.filter(\.needsFollowUp).count,
            billedTwice: ContractInstallments.duplicates(myDocuments, operatorID: op).count,
            revisedTwice: InvoiceRevisions.revisedTwice(myDocuments, operatorID: op).count,
            overpaid: Payments.overpaid(myDocuments).count)
        let sortedVisits = visits.sorted { $0.scheduledDate < $1.scheduledDate }
        let today = sortedVisits.filter {
            $0.operatorID == op && $0.status == .scheduled && Calendar.current.isDate($0.scheduledDate, inSameDayAs: now)
        }
        let tomorrow = Calendar.current.startOfDay(for: now).addingTimeInterval(86_400)
        let upcoming = sortedVisits.filter {
            $0.operatorID == op && $0.status == .scheduled && $0.scheduledDate >= tomorrow
                && $0.scheduledDate < tomorrow.addingTimeInterval(86_400 * 7)
        }.prefix(5)
        let myRoutes = routes.filter { $0.operatorID == op }
            .sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
        let runs = RouteFacts.lastRuns(in: records)
        var lastRuns: [UUID: Date] = [:]
        for route in myRoutes { lastRuns[route.id] = runs[route.id.uuidString] }
        let storm = StormWatch.storm(in: forecast, book: StormWatch.Book(
            contracts: contracts, services: services,
            activeClientIDs: Set(myClients.filter(\.isActive).map(\.id.uuidString)),
            operatorID: op, checks: checks), now: now)
        let free = Access(plan: .free, clientCount: myClients.count)
        let startable = myRoutes.filter { free.canStartRoute($0, among: routes, operatorID: op) }.map(\.id)
        return HomeFigures(profileID: profile?.id, clientIDs: myClients.map(\.id).sorted { $0.uuidString < $1.uuidString },
                           outstanding: Payments.owed(myDocuments), overdueCount: overdue.count,
                           attention: attention, todayVisitIDs: today.map(\.id), upcomingVisitIDs: upcoming.map(\.id),
                           routeIDs: myRoutes.map(\.id), lastRuns: lastRuns,
                           pipeline: pipeline.map { "\($0.client.id)|\($0.stage)|\($0.waitingDays ?? -1)" },
                           storm: storm, startable: startable)
    }

    /// Two businesses' records of every kind Home reads.
    private func twoBusinesses(_ h: Harness) throws -> [DayForecast] {
        _ = try mixedDocuments(h)
        for op in ["op", "other"] {
            h.context.insert(BusinessProfile(operatorID: op))
            let snow = ServiceItem(name: "Plowing", category: ServiceCatalog.snowKey, unitType: "flat",
                                   pricePerUnit: 50, operatorID: op, sortOrder: 1)
            h.context.insert(snow)
            let client = Client(name: "Customer \(op)", phone: "", address: "", operatorID: op)
            h.context.insert(client)
            // A lead with no work at all: the Pipeline lists them.
            h.context.insert(Client(name: "Lead \(op)", phone: "", address: "", operatorID: op))
            let route = PlowRoute(name: "Route \(op)", operatorID: op)
            h.context.insert(route)
            let stop = RouteStop(order: 0, client: client)
            stop.route = route
            h.context.insert(stop)
            let record = ServiceRecord(operatorID: op, sourceKey: "stop:\(op)", source: .route)
            record.routeID = route.id.uuidString
            record.clientID = client.id.uuidString
            record.startedAt = h.clock.addingTimeInterval(-3_600)
            record.performedAt = h.clock.addingTimeInterval(-3_000)
            h.context.insert(record)
            for offset in [0.0, 2] {
                let visit = ScheduledVisit(operatorID: op, clientID: client.id.uuidString, clientName: client.name,
                                           clientAddress: "", scheduledDate: h.clock.addingTimeInterval(86_400 * offset))
                h.context.insert(visit)
            }
            let contract = Contract(name: "Season", startDate: h.clock.addingTimeInterval(-86_400 * 60),
                                    endDate: h.clock.addingTimeInterval(86_400 * 60), operatorID: op)
            contract.clientID = client.id.uuidString
            contract.clientName = client.name
            contract.placeIDs = [client.id.uuidString]
            contract.serviceIDs = [snow.id.uuidString]
            contract.triggerInches = 2
            contract.price = 600
            contract.installments = 3
            contract.signedAt = contract.startDate
            h.context.insert(contract)
            contract.client = client
            h.context.insert(TriggerCheck(operatorID: op, clientID: client.id.uuidString, clientName: client.name,
                                          placeID: client.id.uuidString, day: h.clock))
        }
        try h.context.save()
        return [DayForecast(date: h.clock.addingTimeInterval(86_400), maxTempF: 30, minTempF: 20, weatherCode: 73,
                            precipitationMm: 5, snowfallInches: 4)]
    }

    private func fetch<T: PersistentModel>(_ h: Harness, _ predicate: Predicate<T>?) throws -> [T] {
        try h.context.fetch(FetchDescriptor<T>(predicate: predicate))
    }

    @Test func homeShowsTheSameFromTheBusinesssRowsAlone() throws {
        let h = try Harness(stopCount: 6)
        let forecast = try twoBusinesses(h)
        let op = "op"
        let everything = homeFigures(
            profiles: try fetch(h, nil), clients: try fetch(h, nil), visits: try fetch(h, nil),
            routes: try fetch(h, nil), documents: try fetch(h, nil), records: try fetch(h, nil),
            contracts: try fetch(h, nil), services: try fetch(h, nil), checks: try fetch(h, nil),
            forecast: forecast, now: h.clock)
        let theirs = homeFigures(
            profiles: try fetch(h, HomeQueries.profiles(op)), clients: try fetch(h, HomeQueries.clients(op)),
            visits: try fetch(h, HomeQueries.visits(op)), routes: try fetch(h, HomeQueries.routes(op)),
            documents: try fetch(h, HomeQueries.documents(op)), records: try fetch(h, HomeQueries.records(op)),
            contracts: try fetch(h, HomeQueries.contracts(op)), services: try fetch(h, HomeQueries.services(op)),
            checks: try fetch(h, HomeQueries.checks(op)), forecast: forecast, now: h.clock)
        #expect(theirs == everything)
        // The set has something on every card.
        #expect(everything.outstanding > 0)
        #expect(everything.overdueCount > 0)
        #expect(!everything.attention.isEmpty)
        #expect(!everything.todayVisitIDs.isEmpty)
        #expect(!everything.upcomingVisitIDs.isEmpty)
        #expect(!everything.lastRuns.isEmpty)
        #expect(!everything.pipeline.isEmpty)
        #expect(everything.storm != nil)
        #expect(everything.profileID != nil)
    }

    @Test func homesQueriesLoadOnlyTheBusinesssRows() throws {
        let h = try Harness(stopCount: 6)
        _ = try twoBusinesses(h)
        let clients: [Client] = try fetch(h, HomeQueries.clients("op"))
        let documents: [Proposal] = try fetch(h, HomeQueries.documents("op"))
        let records: [ServiceRecord] = try fetch(h, HomeQueries.records("op"))
        let routes: [PlowRoute] = try fetch(h, HomeQueries.routes("op"))
        let contracts: [Contract] = try fetch(h, HomeQueries.contracts("op"))
        #expect(!clients.isEmpty && clients.allSatisfy { $0.operatorID == "op" })
        #expect(!documents.isEmpty && documents.allSatisfy { $0.operatorID == "op" })
        #expect(!records.isEmpty && records.allSatisfy { $0.operatorID == "op" })
        #expect(!routes.isEmpty && routes.allSatisfy { $0.operatorID == "op" })
        #expect(!contracts.isEmpty && contracts.allSatisfy { $0.operatorID == "op" })
        let allClients: [Client] = try fetch(h, nil)
        let theirClients = allClients.filter { $0.operatorID == "op" }
        #expect(clients.count == theirClients.count)
    }

    // MARK: - Carried in: contract payments due, one fetch

    @Test func paymentsDueFromOneFetchEqualEachContractsOwn() throws {
        let h = try Harness(stopCount: 3)
        var contracts: [Contract] = []
        for (i, client) in h.clients.enumerated() {
            let contract = Contract(name: "C\(i)", startDate: h.clock.addingTimeInterval(-86_400 * 100),
                                    endDate: h.clock.addingTimeInterval(86_400 * 100), operatorID: "op")
            contract.pricingRaw = Contracts.Pricing.season.rawValue
            contract.price = 900
            contract.installments = 4
            contract.clientID = client.id.uuidString
            contract.placeIDs = [client.id.uuidString]
            contract.signedAt = contract.startDate
            h.context.insert(contract)
            contract.client = client
            contracts.append(contract)
        }
        let other = Contract(name: "Theirs", startDate: h.clock.addingTimeInterval(-86_400 * 100),
                             endDate: h.clock.addingTimeInterval(86_400 * 100), operatorID: "other")
        other.pricingRaw = Contracts.Pricing.season.rawValue
        other.price = 400
        other.installments = 2
        other.signedAt = other.startDate
        h.context.insert(other)
        other.client = h.clients[0]
        try h.context.save()
        // Contract 0: its first payment billed. Contract 1: billed, then voided
        // (the payment is due again). Contract 2: nothing billed.
        let first = try #require(ContractInstallments.schedule(of: contracts[0]).first)
        try #require(ContractInstallments.makeInvoice(for: first, of: contracts[0], in: h.context) != nil)
        let second = try #require(ContractInstallments.schedule(of: contracts[1]).first)
        let voided = try #require(ContractInstallments.makeInvoice(for: second, of: contracts[1], in: h.context))
        voided.voidedAt = h.clock
        contracts[1].installmentsMade = []
        try h.context.save()
        let all: [Contract] = try fetch(h, nil)
        let together = ContractInstallments.allDue(all, operatorID: "op", now: h.clock)
        let oneByOne = all.filter { $0.operatorID == "op" }.flatMap { contract in
            ContractInstallments.due(contract, now: h.clock).map { (contract, $0) }
        }
        let togetherKeys = together.map { "\($0.contract.id)|\($0.installment.index)" }
        let oneByOneKeys = oneByOne.map { "\($0.0.id)|\($0.1.index)" }
        #expect(togetherKeys == oneByOneKeys)
        #expect(!togetherKeys.isEmpty)
        // Contract 0's billed payment isn't due; contract 1's voided one is.
        let firstKey = "\(contracts[0].id)|\(first.index)"
        let secondKey = "\(contracts[1].id)|\(second.index)"
        #expect(!togetherKeys.contains(firstKey))
        #expect(togetherKeys.contains(secondKey))
    }

    // MARK: - 7. The route screen's two reads, memoized

    @Test func theStopChecksAreReadAgainOnlyWhenSomethingChanged() throws {
        let h = try Harness(stopCount: 2)
        let store = h.makeStore()
        store.start(h.route)
        let stop = try #require(store.currentStop)
        let memo = StopChecksMemo()
        func draw(_ version: Int) -> StopChecks.Answer {
            StopChecks.answer(for: stop, client: h.client, store: store, contracts: [], services: [],
                              in: h.context, memo: memo, dataVersion: version)
        }
        #expect(!draw(0).isWorkRecorded)
        // GPS fixes: nothing changed, nothing read.
        _ = draw(0)
        _ = draw(0)
        #expect(memo.computed == 1)
        // A record for this stop saved elsewhere: read at the next version.
        let visit = ScheduledVisit(operatorID: "op", clientID: h.client.id.uuidString, clientName: h.client.name,
                                   clientAddress: h.client.address, scheduledDate: h.clock)
        h.context.insert(visit)
        _ = try #require(ServiceLog.complete(visit, among: [visit], in: h.context, now: h.clock))
        try h.context.save()
        let unmemoized = StopChecks.answer(for: stop, client: h.client, store: store, contracts: [], services: [],
                                           in: h.context)
        let after = draw(1)
        #expect(after.isWorkRecorded == unmemoized.isWorkRecorded)
        #expect(after.isWorkRecorded)
        #expect(memo.computed == 2)
        // The stop's own services are part of the key.
        stop.completedServiceIDs = ["x"]
        _ = draw(1)
        #expect(memo.computed == 3)
    }

    // MARK: - 8. "This & all future" leaves finished visits alone

    @Test func thisAndAllFutureSkipsFinishedVisits() throws {
        let h = try Harness(stopCount: 1)
        func visit(_ days: Double, _ status: VisitStatus) -> ScheduledVisit {
            let visit = ScheduledVisit(operatorID: "op", clientID: h.client.id.uuidString, clientName: h.client.name,
                                       clientAddress: "", scheduledDate: h.clock.addingTimeInterval(86_400 * days))
            visit.seriesID = "series"
            visit.statusRaw = status.rawValue
            h.context.insert(visit)
            return visit
        }
        let before = visit(-7, .scheduled)
        let editing = visit(0, .scheduled)
        let completed = visit(7, .completed)
        let cancelled = visit(14, .cancelled)
        let skipped = visit(21, .skipped)
        let ahead = visit(28, .scheduled)
        let series = [before, editing, completed, cancelled, skipped, ahead]
        let changed = AddVisitView.futureVisitsToChange(series, editing: editing).map(\.id)
        #expect(changed == [editing.id, ahead.id])
        // The visit being edited is saved whatever its status.
        editing.statusRaw = VisitStatus.completed.rawValue
        let editedDone = AddVisitView.futureVisitsToChange(series, editing: editing).map(\.id)
        #expect(editedDone == [editing.id, ahead.id])
    }
}
