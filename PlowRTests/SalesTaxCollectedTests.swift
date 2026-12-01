//
//  SalesTaxCollectedTests.swift
//  PlowRTests
//

import Foundation
import SwiftData
import Testing
@testable import PlowR

/// The sales tax in money received (`Payments.taxedReceipts`): one rule for
/// Expenses' Sales tax collected, Net before tax and the Payments file's
/// Sales Tax column. An invoice's receipts carry, to the cent, the tax on
/// what's been paid toward it, so once it's paid in full they add up to
/// exactly its tax, however it was split.
@MainActor
struct SalesTaxCollectedTests {
    let container: ModelContainer
    var context: ModelContext { container.mainContext }
    let client: Client

    init() throws {
        container = try ModelContainer(for: Schema(PlowRApp.models),
                                       configurations: ModelConfiguration(isStoredInMemoryOnly: true,
                                                                          cloudKitDatabase: .none))
        container.mainContext.autosaveEnabled = false
        client = Client(name: "Avery", phone: "", address: "1 Main St", operatorID: "op")
        container.mainContext.insert(client)
    }

    private var calendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "America/New_York") ?? .current
        return calendar
    }

    private func date(_ y: Int, _ m: Int, _ d: Int, _ h: Int = 12, _ min: Int = 0, _ s: Int = 0) -> Date {
        calendar.date(from: DateComponents(year: y, month: m, day: d, hour: h, minute: min, second: s)) ?? .distantPast
    }

    private var later: Date { date(2027, 1, 1) }

    /// An invoice of `lines` (each a flat price), less `discount`, taxed at `rate` percent.
    private func invoice(_ lines: [Double], discount: Double = 0, rate: Double, number: String = "INV-0001") -> Proposal {
        let invoice = Proposal(operatorID: "op", client: client)
        invoice.invoiceNumber = number
        invoice.invoiceSentAt = date(2026, 10, 1)
        invoice.discountAmount = discount
        invoice.taxRate = rate
        let items = lines.map { price in
            ProposalLineItem(serviceName: "Service", zoneLabel: "", quantity: 1, unitType: "flat", unitPrice: price)
        }
        items.forEach { context.insert($0) }
        context.insert(invoice)
        invoice.lineItems = items
        return invoice
    }

    private func pay(_ amount: Double, _ invoice: Proposal, on day: Date) {
        Payments.record(amount, method: "Cash", receivedAt: day, on: invoice, in: context, now: later)
    }

    private func taxes(_ documents: [Proposal]) -> [Double] {
        Payments.taxedReceipts(documents).map(\.tax)
    }

    // MARK: - The rule

    /// $100 at 8%: $108.00, of which $8.00 is tax. One payment carries it all.
    @Test func oneFullPaymentCarriesTheInvoicesTax() {
        let bill = invoice([100], rate: 8)
        #expect(bill.total == 108)
        #expect(bill.taxAmount == 8)
        pay(108, bill, on: date(2026, 11, 2))
        let result = taxes([bill])
        #expect(result == [8])
    }

    /// $108.00 paid $10.00, $12.08, $85.92. Each part's own share rounds to
    /// 0.74 + 0.89 + 6.36 = 7.99, a cent short; the running rule gives
    /// 0.74, 0.90, 6.36 = 8.00, the invoice's tax.
    @Test func unevenPartsAddUpToTheInvoicesTaxToTheCent() {
        let bill = invoice([100], rate: 8)
        pay(10, bill, on: date(2026, 11, 2))
        pay(12.08, bill, on: date(2026, 11, 3))
        pay(85.92, bill, on: date(2026, 11, 4))
        let result = taxes([bill])
        #expect(result == [0.74, 0.90, 6.36])
        let sum = InvoiceLines.roundedToCent(result.reduce(0, +))
        #expect(sum == bill.taxAmount)
    }

    /// $50 of $108 paid: the tax on that part only, 50 × 8 / 108 = 3.7037 → $3.70.
    @Test func aPartPaymentCarriesTheTaxOnThatPart() {
        let bill = invoice([100], rate: 8)
        pay(50, bill, on: date(2026, 11, 2))
        let result = taxes([bill])
        #expect(result == [3.70])
    }

    /// Two lines ($60 and $45.50) less a $5.50 discount: $100.00 taxed at
    /// 6.35%, $6.35 tax, $106.35. $50 carries 2.985 → $2.99; the rest
    /// ($56.35), marked paid with no payment recorded, carries $3.36.
    @Test func linesAndADiscountWithAMarkedPaidRest() {
        let bill = invoice([60, 45.50], discount: 5.50, rate: 6.35)
        #expect(bill.discountedTotal == 100)
        #expect(bill.taxAmount == 6.35)
        #expect(bill.total == 106.35)
        pay(50, bill, on: date(2026, 11, 2))
        bill.invoicePaidAt = date(2026, 11, 9)
        let entries = Payments.taxedReceipts([bill])
        #expect(entries.count == 2)
        #expect(entries.last?.receipt.payment == nil)
        #expect(entries.last?.receipt.amount == 56.35)
        let result = entries.map(\.tax)
        #expect(result == [2.99, 3.36])
    }

    @Test func noTaxAtZeroPercentOrOnAZeroTotal() {
        let untaxed = invoice([100], rate: 0, number: "INV-0001")
        pay(100, untaxed, on: date(2026, 11, 2))
        let free = invoice([40], discount: 40, rate: 8, number: "INV-0002")   // all of it discounted
        free.invoicePaidAt = date(2026, 11, 3)
        #expect(free.total == 0)
        let result = taxes([untaxed, free])
        #expect(result == [0])
    }

    /// An overpaid invoice (two devices each recorded the payment): the
    /// extra carries no tax, so the invoice's receipts still add up to $8.00.
    @Test func anOverpaymentsExtraCarriesNoTax() {
        let bill = invoice([100], rate: 8)
        pay(108, bill, on: date(2026, 11, 2))
        let extra = Payment(amount: 20, method: "Cash", receivedAt: date(2026, 11, 3), operatorID: "op")
        context.insert(extra)
        extra.invoice = bill
        let result = taxes([bill])
        #expect(result == [8, 0])
    }

    /// A void invoice that kept its money keeps its own rate (8%: $54 of
    /// $108 carries $4.00); a payment moved to its revision is that
    /// invoice's, at the revision's rate (5%: $52.50 of $105 carries $2.50).
    @Test func aVoidInvoiceKeepsItsRateAndARevisionUsesItsOwn() {
        let void = invoice([100], rate: 8, number: "INV-0004")
        pay(54, void, on: date(2026, 11, 2))
        void.voidedAt = date(2026, 11, 5)
        let revision = invoice([100], rate: 5, number: "INV-0005")
        let moved = Payment(amount: 52.50, method: "", receivedAt: date(2026, 11, 3), operatorID: "op")
        context.insert(moved)
        moved.invoice = revision
        let result = taxes([void, revision])
        #expect(result == [4, 2.50])
    }

    // MARK: - The figures

    /// $108 paid $10.00 on Oct 31 at 23:59:59 and $98.00 on Nov 1 at
    /// midnight: October has $0.74 of tax, November $7.26.
    @Test func receiptsSplitAcrossAPeriodsEdge() {
        let bill = invoice([100], rate: 8)
        pay(10, bill, on: date(2026, 10, 31, 23, 59, 59))
        pay(98, bill, on: date(2026, 11, 1, 0, 0, 0))
        let november = ExpenseSummary.Period.thisMonth.interval(now: date(2026, 11, 15), seasonStartMonth: 0,
                                                                calendar: calendar)
        let october = ExpenseSummary.Period.lastMonth.interval(now: date(2026, 11, 15), seasonStartMonth: 0,
                                                               calendar: calendar)
        #expect(Payments.salesTax([bill], in: october) == 0.74)
        #expect(Payments.salesTax([bill], in: november) == 7.26)
    }

    /// $108 received ($8 of it tax), $20 spent: Income stays $108, Net
    /// before tax is $80. With $200 spent, a loss of $100.
    @Test func netIsIncomeLessTaxLessSpent() {
        let now = date(2026, 11, 15)
        let period = ExpenseSummary.Period.thisMonth.interval(now: now, seasonStartMonth: 0, calendar: calendar)
        let bill = invoice([100], rate: 8)
        pay(108, bill, on: date(2026, 11, 2))
        let fuel = Expense(operatorID: "op", date: date(2026, 11, 3), amount: 20, category: .fuel)
        context.insert(fuel)
        let result = ExpenseSummary.figures(expenses: [fuel], mileage: [], documents: [bill], operatorID: "op",
                                            period: period, unit: .miles)
        #expect(result.income == 108)
        #expect(result.salesTax == 8)
        #expect(result.net == 80)

        let truck = Expense(operatorID: "op", date: date(2026, 11, 4), amount: 180, category: .equipment)
        context.insert(truck)
        let loss = ExpenseSummary.figures(expenses: [fuel, truck], mileage: [], documents: [bill], operatorID: "op",
                                          period: period, unit: .miles)
        #expect(loss.salesTax == 8)
        #expect(loss.net == -100)
    }

    /// The Payments file's Sales Tax column, summed over the rows dated in
    /// November, is the screen's Sales tax collected for November.
    @Test func theCSVColumnSumsToTheScreensFigure() {
        let now = date(2026, 11, 15)
        let period = ExpenseSummary.Period.thisMonth.interval(now: now, seasonStartMonth: 0, calendar: calendar)
        let split = invoice([100], rate: 8, number: "INV-0001")
        pay(10, split, on: date(2026, 10, 20))
        pay(12.08, split, on: date(2026, 11, 3))
        pay(85.92, split, on: date(2026, 11, 4))
        let marked = invoice([60, 45.50], discount: 5.50, rate: 6.35, number: "INV-0002")
        pay(50, marked, on: date(2026, 11, 5))
        marked.invoicePaidAt = date(2026, 11, 9)
        let untaxed = invoice([75], rate: 0, number: "INV-0003")
        pay(75, untaxed, on: date(2026, 11, 6))
        let documents = [split, marked, untaxed]

        let figures = ExpenseSummary.figures(expenses: [], mileage: [], documents: documents, operatorID: "op",
                                             period: period, unit: .miles)
        // 0.90 + 6.36 + 2.99 + 3.36 + 0 (October's 0.74 is left out).
        #expect(figures.salesTax == 13.61)

        let csv = CSVExport.payments(documents, operatorID: "op")
        let lines = csv.dropFirst().components(separatedBy: "\r\n").filter { !$0.isEmpty }
        #expect(lines.first?.hasSuffix(",Sales Tax") == true)
        let novemberRows = lines.dropFirst().filter { $0.hasPrefix("2026-11-") }
        #expect(novemberRows.count == 5)
        let column: [Double] = novemberRows.compactMap { line in
            line.split(separator: ",").last.flatMap { Double($0) }
        }
        #expect(column.count == 5)
        let sum = InvoiceLines.roundedToCent(column.reduce(0, +))
        #expect(sum == figures.salesTax)
    }

    // MARK: - Carried in (the running rule's edge cases)

    /// $10.00 in October, $12.08 in November, $85.92 in December on
    /// $108/$8: November carries 0.90, the running rule's share (each period
    /// starting again at zero would give 0.89).
    @Test func aPeriodsShareRunsOnFromEarlierPeriods() {
        let bill = invoice([100], rate: 8)
        pay(10, bill, on: date(2026, 10, 15))
        pay(12.08, bill, on: date(2026, 11, 15))
        pay(85.92, bill, on: date(2026, 12, 15))
        let november = DateInterval(start: date(2026, 11, 1, 0), end: date(2026, 12, 1, 0))
        #expect(Payments.salesTax([bill], in: november) == 0.90)
    }

    /// A zero-total invoice with a payment synced from another device: the
    /// receipt is there, and carries no tax.
    @Test func aZeroTotalInvoicesSyncedPaymentCarriesNoTax() {
        let free = invoice([40], discount: 40, rate: 8)
        #expect(free.total == 0)
        let synced = Payment(amount: 5, method: "Cash", receivedAt: date(2026, 11, 2), operatorID: "op")
        context.insert(synced)
        synced.invoice = free
        let entries = Payments.taxedReceipts([free])
        #expect(entries.count == 1)
        #expect(entries.first?.tax == 0)
    }

    /// A payment moved to a revision by `ServiceLog.movePayments` is taxed
    /// at the revision's rate: $54 of a $105 (5%) revision carries $2.57.
    @Test func aPaymentMovedToARevisionUsesTheRevisionsRate() {
        let original = invoice([100], rate: 8, number: "INV-0006")
        pay(54, original, on: date(2026, 11, 2))
        let revision = invoice([100], rate: 5, number: "INV-0006-R1")
        revision.invoiceSentAt = nil
        ServiceLog.movePayments(from: original, to: revision, in: context)
        #expect(original.payments?.isEmpty ?? true)
        let result = taxes([original, revision])
        // 54 × 5 / 105 = 2.5714 → 2.57.
        #expect(result == [2.57])
    }

    /// A tip and credit kept carry no tax: only what went toward the invoice.
    @Test func aTipAndKeptCreditCarryNoTax() {
        let tipped = invoice([100], rate: 8, number: "INV-0007")
        Payments.record(130, method: "Cash", receivedAt: date(2026, 11, 2), extra: .tip, on: tipped, in: context,
                        now: later)
        let kept = invoice([100], rate: 8, number: "INV-0008")
        Payments.record(120, method: "Cash", receivedAt: date(2026, 11, 2), extra: .credit, on: kept, in: context,
                        now: later)
        let result = taxes([tipped, kept])
        #expect(result == [8, 8])
    }

    /// Two payments with the same dates keep one order, by ID, so the tax
    /// each carries is the same on every device.
    @Test func paymentsWithTheSameDatesSortByID() {
        let bill = invoice([100], rate: 8)
        let stamp = date(2026, 11, 2)
        let a = Payment(amount: 10, method: "", receivedAt: stamp, operatorID: "op")
        let b = Payment(amount: 98, method: "", receivedAt: stamp, operatorID: "op")
        a.createdAt = stamp
        b.createdAt = stamp
        for payment in [a, b] {
            context.insert(payment)
            payment.invoice = bill
        }
        let expected = [a, b].sorted { $0.id.uuidString < $1.id.uuidString }.map(\.id)
        #expect(bill.sortedPayments.map(\.id) == expected)
        bill.payments = [b, a]
        #expect(bill.sortedPayments.map(\.id) == expected)
    }
}
