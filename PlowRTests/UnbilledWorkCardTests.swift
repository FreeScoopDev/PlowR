//
//  UnbilledWorkCardTests.swift
//  PlowRTests
//

import Foundation
import SwiftData
import Testing
@testable import PlowR

/// Work done and not billed yet, on Home's Needs You and the route recap: one
/// figure, Bill Unbilled Work's own (WorkBilling.summary), never a second sum.
@MainActor
struct UnbilledWorkCardTests {
    typealias Harness = ActiveRouteStoreTests.Harness
    private let day: TimeInterval = 86_400

    private func signed(_ h: Harness, _ client: Client, _ pricing: Contracts.Pricing, price: String,
                        services: [String]) -> Contract {
        var draft = Contracts.Draft(for: client, now: h.clock.addingTimeInterval(-10 * day))
        draft.pricing = pricing
        draft.priceText = price
        draft.serviceIDs = Set(services)
        let contract = Contracts.save(draft, to: nil, of: client, in: h.context)
        Contracts.sign(contract, in: h.context, now: h.clock.addingTimeInterval(-10 * day))
        return contract
    }

    @discardableResult
    private func job(_ h: Harness, _ client: Client, _ lines: [(String, Double)]) -> ServiceRecord {
        let record = ServiceRecord(operatorID: "op", sourceKey: "manual:\(UUID().uuidString)", source: .manual)
        record.clientID = client.id.uuidString
        record.propertyID = client.id.uuidString
        record.performedAt = h.clock.addingTimeInterval(-day)
        record.lines = lines.map { .init(serviceID: $0.0, name: $0.0.capitalized, unitType: "flat", price: $0.1) }
        h.context.insert(record)
        return record
    }

    /// Two clients: one with a 10% discount under a per-visit contract (its
    /// price isn't discounted) and a $0 job, one under a season contract
    /// with a job it fully covers (left out). Plus a job with no services.
    private func twoClients() throws -> Harness {
        let h = try Harness(stopCount: 2)
        let (pat, sam) = (h.clients[0], h.clients[1])
        pat.defaultDiscountPercent = 10
        _ = signed(h, pat, .perVisit, price: "55", services: ["plow"])
        job(h, pat, [("plow", 60), ("salt", 25)])        // 55 visit + 25 salt, 2.50 off the salt: 77.50
        job(h, pat, [("check", 0)])                      // a $0 job: counted, adds nothing
        _ = signed(h, sam, .season, price: "900", services: ["plow"])
        job(h, sam, [("plow", 60)])                      // the season covers it: not unbilled
        job(h, sam, [("mow", 33.33)])
        job(h, sam, [])                                  // needs services
        let profile = BusinessProfile(operatorID: "op")
        profile.defaultTaxRate = 8
        h.context.insert(profile)
        return h
    }

    @Test func theSummaryIsWhatBillUnbilledWorkBills() throws {
        let h = try twoClients()
        let summary = WorkBilling.summary(operatorID: "op", now: h.clock, in: h.context)
        #expect(summary.clients == 2)
        #expect(summary.jobs == 3)
        #expect(summary.amount == 110.83)
        #expect(summary.beforeTax)
        #expect(summary.jobsNeedingServices == 1)

        // Bill Unbilled Work, All Unbilled, every client ticked: its button's figure.
        let works = WorkBilling.unbilledWork(in: WorkBilling.Period.everything.range(now: h.clock),
                                             operatorID: "op", in: h.context)
        let screenTotal = WorkBilling.total(of: works)
        #expect(summary.amount == screenTotal)
        let buttonTitle = WorkBilling.createTitle(count: works.count, total: screenTotal, beforeTax: summary.beforeTax)
        #expect(buttonTitle.contains(Money.text(summary.amount)))

        // And what it then bills, before tax, to the cent.
        let outcome = WorkBilling.invoiceAll(works, operatorID: "op", now: h.clock, in: h.context)
        let billed = InvoiceLines.roundedToCent(outcome.invoices.reduce(0) { $0 + $1.discountedTotal })
        #expect(outcome.invoices.count == 2)
        #expect(billed == summary.amount)

        // Billed: nothing left, and no row.
        let after = WorkBilling.summary(operatorID: "op", now: h.clock, in: h.context)
        #expect(after.amount == 0)
        #expect(!after.hasWork)
        let items = DashboardToday.attention(overdue: (0, 0), paymentsDue: (0, 0), unbilled: after,
                                             readyToSend: (0, 0), followUps: 0, billedTwice: 0, revisedTwice: 0,
                                             overpaid: 0)
        #expect(items.isEmpty)
    }

    @Test func theAmountIsRoundedOnceAfterAddingUp() throws {
        let h = try Harness(stopCount: 2)
        job(h, h.clients[0], [("salt", 0.1)])
        job(h, h.clients[1], [("salt", 0.2)])
        let summary = WorkBilling.summary(operatorID: "op", now: h.clock, in: h.context)
        #expect(summary.amount == 0.3)                    // 0.1 + 0.2 is 0.30000000000000004 unrounded
        #expect(!summary.beforeTax)                       // no tax rate
    }

    @Test func allClientsTaxExemptMeansNoBeforeTax() throws {
        let h = try twoClients()
        for client in h.clients { client.taxExempt = true }
        #expect(!WorkBilling.summary(operatorID: "op", now: h.clock, in: h.context).beforeTax)
    }

    private func row(clients: Int, amount: Double, beforeTax: Bool = false,
                     needingServices: Int = 0) -> DashboardAttention? {
        let summary = WorkBilling.Summary(clients: clients, jobs: clients, amount: amount, beforeTax: beforeTax,
                                          jobsNeedingServices: needingServices)
        let items = DashboardToday.attention(overdue: (0, 0), paymentsDue: (0, 0), unbilled: summary,
                                             readyToSend: (0, 0), followUps: 0, billedTwice: 0, revisedTwice: 0,
                                             overpaid: 0)
        return items.first { $0.kind == .unbilledWork }
    }

    @Test func theRowsTitleForOneAndManyClients() throws {
        let many = try #require(row(clients: 6, amount: 1_240))
        #expect(many.title == Money.text(1_240) + " not billed · 6 clients")
        #expect(many.detail == nil)
        let one = try #require(row(clients: 1, amount: 80, beforeTax: true, needingServices: 2))
        #expect(one.title == Money.text(80) + " not billed · 1 client · before tax")
        #expect(one.detail == "2 jobs need services")
        let oneJob = try #require(row(clients: 1, amount: 80, needingServices: 1))
        #expect(oneJob.detail == "1 job needs services")
    }

    @Test func noRowWithNothingToBill() {
        #expect(row(clients: 1, amount: 0) == nil)       // clients with only $0 work
        #expect(row(clients: 0, amount: 0) == nil)
        let notKnownYet = DashboardToday.attention(overdue: (0, 0), paymentsDue: (0, 0), readyToSend: (0, 0),
                                                   followUps: 0, billedTwice: 0, revisedTwice: 0, overpaid: 0)
        #expect(notKnownYet.isEmpty)
    }

    /// Money to bill: after the contract payments due, before invoices to send.
    @Test func theRowSitsAfterPaymentsDue() {
        let summary = WorkBilling.Summary(clients: 2, jobs: 3, amount: 100, beforeTax: false, jobsNeedingServices: 0)
        let items = DashboardToday.attention(overdue: (1, 10), paymentsDue: (1, 10), unbilled: summary,
                                             readyToSend: (1, 10), followUps: 1, billedTwice: 1, revisedTwice: 1,
                                             overpaid: 1)
        let kinds = items.map(\.kind)
        let expected: [DashboardAttention.Kind] = [.overdue, .paymentsDue, .unbilledWork, .readyToSend, .followUps,
                                                   .billedTwice, .revisedTwice, .overpaid]
        #expect(kinds == expected)
        #expect(items[2].amount == 100)
    }

    @Test func theRecapsButtonAndNote() {
        let summary = WorkBilling.Summary(clients: 6, jobs: 9, amount: 1_240, beforeTax: true, jobsNeedingServices: 1)
        #expect(summary.recapButtonTitle == "Bill Unbilled Work · " + Money.text(1_240) + " · 6 clients")
        let note = UnbilledWorkRecapSection.note(summary)
        #expect(note.contains("before tax"))
        #expect(note.contains("1 job needs services"))
    }

    /// Bill Unbilled Work open: saves don't touch the figure under it, and
    /// closing it works the figure out at once (the task's key changes).
    @Test func theFigureWaitsForTheSheetAndRefreshesWhenItCloses() {
        var refresh = UnbilledWorkRefresh(followsSaves: true, visible: true)
        #expect(refresh.mayRecompute)
        refresh.sheetOpen = true
        #expect(!refresh.mayRecompute)
        refresh.storeChanged()
        #expect(!refresh.mayRecompute)
        let whileOpen = refresh
        refresh.sheetOpen = false
        #expect(refresh != whileOpen)
        #expect(refresh.mayRecompute)
    }

    /// Home follows saves but not while hidden; the recap only when it
    /// appears and after the sheet closes.
    @Test func homeSkipsWhileHiddenAndTheRecapIgnoresSaves() {
        var home = UnbilledWorkRefresh(followsSaves: true)
        home.storeChanged()
        #expect(home.version == 1)
        #expect(!home.mayRecompute)
        home.visible = true
        #expect(home.mayRecompute)

        var recap = UnbilledWorkRefresh(followsSaves: false, visible: true)
        let shown = recap
        recap.storeChanged()
        recap.becameActive()
        #expect(recap == shown)
        recap.sheetOpen = true
        recap.sheetOpen = false
        #expect(recap.mayRecompute)
    }
}
