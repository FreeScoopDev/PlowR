//
//  ClientCreditTests.swift
//  PlowRTests
//

import Foundation
import SwiftData
import Testing
@testable import PlowR

/// Tips and client credit (ClientCredits, Payments): money above a balance
/// recorded as a tip or kept as credit, credit given by hand and used on an
/// invoice after tax. Credit is never cash; a tip is cash, never toward the
/// invoice and never taxed.
@MainActor
struct ClientCreditTests {
    let container: ModelContainer
    var context: ModelContext { container.mainContext }
    let client: Client

    init() throws {
        container = try ModelContainer(for: Schema(PlowRApp.models),
                                       configurations: ModelConfiguration(isStoredInMemoryOnly: true,
                                                                          cloudKitDatabase: .none))
        container.mainContext.autosaveEnabled = false
        client = Client(name: "Dana", phone: "", address: "1 Main St", operatorID: "op")
        container.mainContext.insert(client)
    }

    private var calendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "America/New_York") ?? .current
        return calendar
    }

    private func date(_ y: Int, _ m: Int, _ d: Int, _ h: Int = 12) -> Date {
        calendar.date(from: DateComponents(year: y, month: m, day: d, hour: h)) ?? .distantPast
    }

    private var now: Date { date(2026, 11, 20) }
    private var id: String { client.id.uuidString }

    /// An invoice of one $`price` line taxed at `rate` percent.
    private func invoice(_ price: Double, rate: Double = 0, number: String = "INV-0001", sent: Bool = true) -> Proposal {
        let invoice = Proposal(operatorID: "op", client: client)
        invoice.invoiceNumber = number
        if sent { invoice.invoiceSentAt = date(2026, 11, 1) }
        invoice.taxRate = rate
        let item = ProposalLineItem(serviceName: "Service", zoneLabel: "", quantity: 1, unitType: "flat", unitPrice: price)
        context.insert(item)
        context.insert(invoice)
        invoice.lineItems = [item]
        return invoice
    }

    @discardableResult
    private func pay(_ amount: Double, _ invoice: Proposal, extra: Payments.Overpayment? = nil,
                     on day: Date? = nil) -> Payment? {
        Payments.record(amount, method: "Cash", receivedAt: day ?? date(2026, 11, 2), extra: extra, on: invoice,
                        in: context, now: now)
    }

    @discardableResult
    private func give(_ amount: Double, _ kind: ClientCredit.Kind = .goodwill, on day: Date? = nil) -> ClientCredit? {
        ClientCredits.give(amount, kind: kind, date: day ?? date(2026, 11, 3), to: client, in: context, now: now)
    }

    private func available() -> Double { ClientCredits.available(clientID: id, in: context) }

    // MARK: - Recording more than is owed

    @Test func theExtraCanBeATip() throws {
        let bill = invoice(100)
        let payment = try #require(pay(120, bill, extra: .tip))
        #expect(payment.amount == 100)
        #expect(payment.tipAmount == 20)
        #expect(payment.keptAsCredit == 0)
        #expect(bill.invoicePaidAt != nil)
        #expect(bill.amountPaid == 100)
        #expect(bill.overpaid == 0)
        #expect(available() == 0)
    }

    @Test func theExtraCanBeKeptAsCredit() throws {
        let bill = invoice(100)
        let payment = try #require(pay(120, bill, extra: .credit))
        #expect(payment.amount == 100)
        #expect(payment.keptAsCredit == 20)
        #expect(payment.tipAmount == 0)
        #expect(bill.balanceDue == 0)
        #expect(available() == 20)
    }

    @Test func moreThanOwedNeedsAChoiceAndZeroIsRefused() {
        let bill = invoice(100)
        #expect(pay(0, bill, extra: .tip) == nil)
        #expect(pay(-5, bill, extra: .tip) == nil)
        #expect(pay(120, bill) == nil)                       // no choice made
        #expect(Payments.live(bill).isEmpty)
    }

    @Test func creditIsntOfferedForADeletedClient() throws {
        let bill = invoice(100)
        context.delete(client)
        try context.save()
        #expect(!Payments.canKeepAsCredit(on: bill, in: context))
        #expect(pay(120, bill, extra: .credit) == nil)
        let tipped = try #require(pay(120, bill, extra: .tip))
        #expect(tipped.tipAmount == 20)
    }

    // MARK: - Cash received

    /// $108 invoice ($8 tax) paid $130 with a $22 tip; a second $108 paid
    /// $90 cash after $18 of credit. Received is cash: 130 + 90, the credit
    /// never; tax is 8 on the first (the tip carries none) and 8 on the
    /// second, the credit's share on its own entry with no cash.
    @Test func receivedCountsTipsAndKeptCreditOnceAndNeverAppliedCredit() throws {
        let first = invoice(100, rate: 8, number: "INV-0001")
        try #require(pay(130, first, extra: .tip))
        let second = invoice(100, rate: 8, number: "INV-0002")
        give(18)
        #expect(ClientCredits.apply(18, to: second, in: context, now: now) != nil)
        try #require(pay(90, second))
        #expect(second.invoicePaidAt != nil)
        #expect(Payments.received([first, second]) == 220)
        let period = DateInterval(start: date(2026, 11, 1), end: date(2026, 12, 1))
        #expect(Payments.tips([first, second], in: period) == 22)
        let receipts = Payments.receiptEntries([first, second])
        #expect(receipts.map(\.amount) == [130, 90])
        // The credit's entry first: R(18) = 1.33, no cash; then the cash,
        // 90 of 108 after 18 of credit: R(108) − R(18) = 8 − 1.33 = 6.67.
        let taxed = Payments.taxedReceipts([first, second])
        let taxes: [Double] = taxed.map(\.tax)
        let cash: [Double] = taxed.map(\.receipt.amount)
        #expect(taxes == [1.33, 8, 6.67])
        #expect(cash == [0, 130, 90])
        #expect(Payments.salesTax([first, second], in: period) == 16)
    }

    /// Credit from an overpayment: a $106 invoice ($6 tax) paid $120,
    /// keeping $14; a second $106 paid with that $14 and $92 cash. Each
    /// paid in full carries its whole $6: 12.00 in all. Money In is the
    /// cash, 120 + 92; Net before tax takes off the same 12.00, and the
    /// Payments file's Sales Tax adds up to it with a credit row of no cash.
    @Test func taxOnCreditFromAnOverpaymentIsCollectedInFull() throws {
        let first = invoice(100, rate: 6, number: "INV-0001")
        try #require(pay(120, first, extra: .credit))
        let second = invoice(100, rate: 6, number: "INV-0002")
        #expect(available() == 14)
        #expect(ClientCredits.apply(14, to: second, in: context, now: date(2026, 11, 4)) != nil)
        try #require(pay(92, second, on: date(2026, 11, 5)))
        #expect(second.invoicePaidAt != nil)
        let period = DateInterval(start: date(2026, 11, 1), end: date(2026, 12, 1))
        #expect(Payments.received([first, second], in: period) == 212)
        #expect(Payments.salesTax([first, second], in: period) == 12)
        let taxed = Payments.taxedReceipts([second])
        let taxes: [Double] = taxed.map(\.tax)
        #expect(taxes == [0.79, 5.21])
        let creditDay = try #require(taxed.first?.receipt.date)
        #expect(creditDay == date(2026, 11, 4))              // the applied row's date

        let figures = ExpenseSummary.figures(expenses: [], mileage: [], documents: [first, second], operatorID: "op",
                                             period: period, unit: .miles)
        #expect(figures.income == 212)
        #expect(figures.salesTax == 12)
        #expect(figures.net == 200)

        let table = rows(CSVExport.payments([first, second], operatorID: "op"))
        let body = Array(table.dropFirst())
        #expect(body.count == 3)
        let amounts: Double = body.compactMap { Double($0[3]) }.reduce(0, +)
        let tax: Double = body.compactMap { Double($0[8]) }.reduce(0, +)
        #expect(InvoiceLines.roundedToCent(amounts) == 212)
        #expect(InvoiceLines.roundedToCent(tax) == 12)
        let creditRow = try #require(body.first { $0[4] == "Client Credit" })
        #expect(creditRow[1] == "INV-0002")
        #expect(creditRow[3] == "0.00")
        #expect(creditRow[5] == "Credit applied: 14.00 (no money received)")
        #expect(creditRow[8] == "0.79")
    }

    /// Kept credit is cash received once, and stays received when it's used.
    @Test func keptCreditIsReceivedOnceAndNotAgainWhenUsed() throws {
        let first = invoice(100, number: "INV-0001")
        try #require(pay(125, first, extra: .credit))
        let second = invoice(50, number: "INV-0002")
        #expect(ClientCredits.apply(25, to: second, in: context, now: now) != nil)
        try #require(pay(25, second))
        #expect(Payments.received([first, second]) == 150)
        #expect(available() == 0)
    }

    // MARK: - Available credit

    /// Given 10.10 + 0.20, kept 0.10, used 5.05: 5.35, rounded once.
    @Test func availableIsGivenPlusKeptLessUsed() throws {
        give(10.10, .refundOwed)
        give(0.20, .referral)
        let first = invoice(100, number: "INV-0001")
        try #require(pay(100.10, first, extra: .credit))
        let second = invoice(40, number: "INV-0002")
        #expect(ClientCredits.apply(5.05, to: second, in: context, now: now) != nil)
        #expect(available() == 5.35)
        let entries = ClientCredits.entries(clientID: id, in: context)
        #expect(entries.count == 4)
        let sum = InvoiceLines.roundedToCent(entries.reduce(0) { $0 + $1.amount })
        #expect(sum == 5.35)
    }

    /// The invoice's total, tax and balance don't move because the client
    /// has credit, only once it's applied, and then only the balance.
    @Test func creditChangesNothingUntilAppliedAndThenOnlyTheBalance() throws {
        let bill = invoice(100, rate: 8)
        give(20)
        #expect(bill.total == 108)
        #expect(bill.taxAmount == 8)
        #expect(bill.balanceDue == 108)
        #expect(bill.creditApplied == 0)
        #expect(ClientCredits.apply(20, to: bill, in: context, now: now) != nil)
        #expect(bill.total == 108)
        #expect(bill.taxAmount == 8)
        #expect(bill.subtotal == 100)
        #expect(bill.creditApplied == 20)
        #expect(bill.amountPaid == 0)
        #expect(bill.balanceDue == 88)
        #expect(Payments.received([bill]) == 0)
    }

    @Test func applyIsCappedAtTheCreditAndTheBalance() {
        let bill = invoice(30)
        give(50)
        #expect(ClientCredits.mostToApply(to: bill, in: context) == 30)
        #expect(ClientCredits.apply(30.01, to: bill, in: context, now: now) == nil)
        #expect(ClientCredits.apply(0, to: bill, in: context, now: now) == nil)
        let big = invoice(100, number: "INV-0002")
        #expect(ClientCredits.mostToApply(to: big, in: context) == 50)
        #expect(ClientCredits.apply(50.01, to: big, in: context, now: now) == nil)
        #expect(ClientCredits.apply(20, to: big, in: context, now: now) != nil)
        #expect(ClientCredits.mostToApply(to: bill, in: context) == 30)
        #expect(ClientCredits.apply(31, to: bill, in: context, now: now) == nil)
        #expect(available() == 30)
    }

    // MARK: - Paid by credit

    @Test func creditAloneMarksPaidAndRemoveUnmarks() {
        let bill = invoice(40)
        give(40)
        #expect(ClientCredits.apply(40, to: bill, in: context, now: now) != nil)
        #expect(bill.invoicePaidAt == now)                   // dated by the row
        #expect(bill.invoiceStatus == .paid)
        #expect(bill.amountPaid == 0)
        #expect(bill.balanceDue == 0)
        ClientCredits.remove(from: bill, in: context)
        #expect(bill.invoicePaidAt == nil)
        #expect(bill.balanceDue == 40)
        #expect(available() == 40)
    }

    /// The sweep after sync settles an invoice paid by cash on one device
    /// and credit on the other.
    @Test func theSweepSettlesCreditAndAPaymentThatMeetAfterSync() throws {
        let bill = invoice(100)
        let part = Payment(amount: 60, method: "", receivedAt: date(2026, 11, 2), operatorID: "op")
        context.insert(part)
        part.invoice = bill
        give(40)
        let row = ClientCredit(kind: .applied, amount: 40, clientID: id, clientName: "Dana", operatorID: "op",
                               date: date(2026, 11, 4))
        context.insert(row)
        row.invoice = bill
        try context.save()
        Payments.settleAll(in: context)
        #expect(bill.invoicePaidAt == date(2026, 11, 4))
    }

    /// Two devices applied credit to one invoice before syncing: two rows.
    /// Only the larger counts, on the invoice and the client alike, and the
    /// next apply folds them into one.
    @Test func aDuplicateApplyCountsOnce() {
        let bill = invoice(100)
        give(50)
        for amount in [30.0, 20.0] {
            let row = ClientCredit(kind: .applied, amount: amount, clientID: id, clientName: "Dana", operatorID: "op",
                                   date: now)
            context.insert(row)
            row.invoice = bill
        }
        #expect(bill.creditApplied == 30)
        #expect(bill.balanceDue == 70)
        #expect(available() == 20)
        #expect(ClientCredits.apply(10, to: bill, in: context, now: now) != nil)
        #expect(bill.liveCreditUses.count == 1)
        #expect(bill.creditApplied == 40)
        #expect(available() == 10)
    }

    /// Two devices' rows of the same amount: each device keeps the same one
    /// (the lowest id), so neither deletes the row the other kept.
    @Test func equalDuplicateRowsFoldIntoTheSameRowEverywhere() throws {
        let bill = invoice(100)
        give(50)
        var made: [ClientCredit] = []
        for _ in 0..<2 {
            let row = ClientCredit(kind: .applied, amount: 20, clientID: id, clientName: "Dana", operatorID: "op",
                                   date: now)
            context.insert(row)
            row.invoice = bill
            made.append(row)
        }
        let lowest = try #require(made.min { $0.id.uuidString < $1.id.uuidString })
        #expect(ClientCredits.counting(made) === lowest)
        #expect(ClientCredits.counting(made.reversed()) === lowest)
        #expect(ClientCredits.apply(10, to: bill, in: context, now: now) != nil)
        let left = bill.liveCreditUses
        #expect(left.count == 1)
        #expect(left.first === lowest)
        #expect(bill.creditApplied == 30)
    }

    /// Paid wholly by credit is the business's doing: the client isn't
    /// marked as having responded. A payment still is their response.
    @Test func creditAloneIsntTheClientsResponse() throws {
        client.lastMessageSentAt = date(2026, 11, 1)
        let bill = invoice(40)
        give(40)
        #expect(ClientCredits.apply(40, to: bill, in: context, now: now) != nil)
        #expect(bill.invoicePaidAt == now)
        #expect(client.clientRespondedAt == nil)

        let other = invoice(40, number: "INV-0002")
        try #require(pay(40, other))
        #expect(client.clientRespondedAt != nil)
    }

    /// A list row's "$76.00 due": what's owed after credit, with no money in yet.
    @Test func aRowShowsWhatsDueAfterCreditAlone() {
        let bill = invoice(100, rate: 6)
        give(30)
        #expect(ClientCredits.apply(30, to: bill, in: context, now: now) != nil)
        #expect(bill.amountPaid == 0)
        #expect(bill.isPartlyPaid)
        #expect(bill.balanceDue == 76)
    }

    /// Used on two invoices on two devices: more than given, said, never
    /// removed by itself.
    @Test func overUsedCreditIsSaid() {
        give(20)
        for number in ["INV-0001", "INV-0002"] {
            let bill = invoice(50, number: number)
            let row = ClientCredit(kind: .applied, amount: 17.50, clientID: id, clientName: "Dana", operatorID: "op",
                                   date: now)
            context.insert(row)
            row.invoice = bill
        }
        #expect(available() == -15)
        #expect(ClientCredits.overUsedText(available()) == "$15.00 more used than given")
        #expect(ClientCredits.overUsedText(0) == nil)
    }

    // MARK: - Void, revise, delete

    @Test func voidingGivesTheCreditBack() {
        let bill = invoice(100)
        give(30)
        #expect(ClientCredits.apply(30, to: bill, in: context, now: now) != nil)
        #expect(available() == 0)
        InvoiceRecords.void(bill, note: "Voided", now: now, in: context)
        #expect(bill.liveCreditUses.isEmpty)
        #expect(bill.creditApplied == 0)
        #expect(available() == 30)
    }

    /// Revise moves the credit to the revision with the payments; deleting
    /// the revision's draft restores the original and hands it back.
    @Test func aRevisionTakesTheCreditAndDeletingItsDraftHandsItBack() {
        let original = invoice(100)
        give(30)
        #expect(ClientCredits.apply(30, to: original, in: context, now: now) != nil)
        let revision = ServiceLog.revise(original, client: client, now: now, in: context)
        #expect(original.liveCreditUses.isEmpty)
        #expect(revision.creditApplied == 30)
        #expect(revision.balanceDue == 70)
        #expect(available() == 0)
        #expect(InvoiceRecords.canDelete(revision))
        ServiceLog.delete(revision, in: context)
        #expect(original.voidedAt == nil)
        #expect(original.creditApplied == 30)
        #expect(original.balanceDue == 70)
        #expect(available() == 0)
    }

    @Test func deletingADraftGivesTheCreditBack() throws {
        let draft = invoice(100, sent: false)
        give(30)
        #expect(ClientCredits.apply(30, to: draft, in: context, now: now) != nil)
        ServiceLog.delete(draft, in: context)
        try context.save()
        #expect(available() == 30)
        #expect(try context.fetchCount(FetchDescriptor<ClientCredit>()) == 1)
    }

    @Test func aPaymentWhoseCreditWasUsedCantBeDeleted() throws {
        let first = invoice(100, number: "INV-0001")
        let payment = try #require(pay(120, first, extra: .credit))
        let second = invoice(50, number: "INV-0002")
        #expect(ClientCredits.apply(20, to: second, in: context, now: now) != nil)
        let why = ClientCredits.whyNotDelete(payment, in: context)
        #expect(why?.contains("INV-0002") == true)
        #expect(!Payments.delete(payment, in: context))
        #expect(!payment.isDeleted)
        ClientCredits.remove(from: second, in: context)
        #expect(Payments.delete(payment, in: context))
        #expect(available() == 0)
    }

    @Test func givenCreditUsedCantBeRemoved() throws {
        let row = try #require(give(20))
        let bill = invoice(50)
        #expect(ClientCredits.apply(15, to: bill, in: context, now: now) != nil)
        #expect(ClientCredits.whyNotRemove(row, in: context)?.contains("INV-0001") == true)
        #expect(!ClientCredits.removeGiven(row, in: context))
        let extra = try #require(give(15))
        #expect(ClientCredits.removeGiven(extra, in: context))
        #expect(available() == 5)
    }

    /// Void or revise an invoice marked paid with credit used: the money
    /// recorded for its "paid" is the rest after the credit, never the
    /// credit (InvoiceRecords.recordImpliedPayment).
    @Test func voidingAPaidInvoiceRecordsNoPaymentForItsCredit() {
        let bill = invoice(106)
        give(30)
        #expect(ClientCredits.apply(30, to: bill, in: context, now: now) != nil)
        bill.invoicePaidAt = date(2026, 11, 6)                // marked paid on an older PlowR
        InvoiceRecords.void(bill, note: "Voided", now: now, in: context)
        let implied: [Double] = Payments.live(bill).map(\.amount)
        #expect(implied == [76])
        #expect(available() == 30)

        let byCredit = invoice(50, number: "INV-0002")
        give(50)
        #expect(ClientCredits.apply(50, to: byCredit, in: context, now: now) != nil)
        #expect(byCredit.invoicePaidAt != nil)
        InvoiceRecords.void(byCredit, note: "Voided", now: now, in: context)
        #expect(Payments.live(byCredit).isEmpty)
    }

    @Test func revisingAPaidInvoiceRecordsNoPaymentForItsCredit() {
        let original = invoice(106)
        give(30)
        #expect(ClientCredits.apply(30, to: original, in: context, now: now) != nil)
        original.invoicePaidAt = date(2026, 11, 6)            // marked paid on an older PlowR
        let revision = ServiceLog.revise(original, client: client, now: now, in: context)
        let implied: [Double] = Payments.live(revision).map(\.amount)
        #expect(implied == [76])
        #expect(revision.creditApplied == 30)
        #expect(revision.balanceDue == 0)

        let byCredit = invoice(50, number: "INV-0002")
        give(50)
        #expect(ClientCredits.apply(50, to: byCredit, in: context, now: now) != nil)
        let second = ServiceLog.revise(byCredit, client: client, now: now, in: context)
        #expect(Payments.live(second).isEmpty)
        #expect(second.creditApplied == 50)
    }

    // MARK: - Undo

    /// Undo of Remove puts the credit back as it was, dated as it was, so
    /// the invoice's paid date comes back too.
    @Test func undoOfRemoveKeepsTheCreditsDate() {
        let center = UndoCenter(now: { self.now }, sleep: nil, announce: { _ in })
        center.configure(context: context)
        let bill = invoice(50)
        give(50)
        let applied = date(2026, 11, 5)
        #expect(ClientCredits.apply(50, to: bill, in: context, now: applied) != nil)
        #expect(bill.invoicePaidAt == applied)
        center.removeCredit(from: bill, now: now)
        #expect(bill.invoicePaidAt == nil)
        #expect(center.undo() == .undone)
        #expect(bill.creditApplied == 50)
        #expect(bill.liveCreditUses.first?.date == applied)
        #expect(bill.invoicePaidAt == applied)
    }

    @Test func undoPutsEachActionBack() throws {
        let center = UndoCenter(now: { self.now }, sleep: nil, announce: { _ in })
        center.configure(context: context)
        let bill = invoice(50)
        let row = try #require(center.giveCredit(40, kind: .goodwill, note: "Sorry", date: now, to: client, now: now))
        #expect(row.note == "Sorry")
        #expect(available() == 40)
        #expect(center.undo() == .undone)
        #expect(available() == 0)

        give(40)
        #expect(center.applyCredit(25, to: bill, now: now))
        #expect(bill.balanceDue == 25)
        #expect(center.applyCredit(15, to: bill, now: now))
        #expect(bill.creditApplied == 40)
        #expect(center.undo() == .undone)                    // back to the 25 applied before
        #expect(bill.creditApplied == 25)
        #expect(bill.liveCreditUses.count == 1)

        center.removeCredit(from: bill, now: now)
        #expect(bill.creditApplied == 0)
        #expect(available() == 40)
        #expect(center.undo() == .undone)
        #expect(bill.creditApplied == 25)

        give(10)                                             // 15 + 10 left: enough to pay it off
        #expect(center.applyCredit(25, to: bill, now: now))
        #expect(bill.invoicePaidAt != nil)
        #expect(center.undo() == .undone)
        #expect(bill.invoicePaidAt == nil)
        #expect(bill.creditApplied == 25)
    }

    // MARK: - Documents

    @Test func pdfRowsWithCredit() throws {
        let bill = invoice(100, rate: 8)
        give(20)
        #expect(ClientCredits.apply(20, to: bill, in: context, now: now) != nil)
        let unpaid = try #require(PDFGenerator.closingRows(for: bill, isInvoice: true))
        #expect(unpaid.map(\.label) == ["Total", "Client credit", "BALANCE DUE"])
        #expect(unpaid.map(\.value) == [108, 20, 88])

        try #require(pay(50, bill))
        let part = try #require(PDFGenerator.closingRows(for: bill, isInvoice: true))
        #expect(part.map(\.label) == ["Total", "Client credit", "Paid", "BALANCE DUE"])
        #expect(part.map(\.value) == [108, 20, 50, 38])

        try #require(pay(38, bill))
        let paid = try #require(PDFGenerator.closingRows(for: bill, isInvoice: true))
        #expect(paid.map(\.label) == ["Total", "Client credit", "Paid", "PAID · BALANCE DUE"])
        #expect(paid.map(\.value) == [108, 20, 88, 0])
        // Each row less the next adds up, to the cent.
        #expect(InvoiceLines.roundedToCent(paid[0].value - paid[1].value - paid[2].value) == paid[3].value)

        let negated = paid.map(\.negate)
        #expect(negated == [false, true, true, false])
    }

    @Test func pdfRowsPaidByCreditAloneAndWithout() throws {
        let bill = invoice(40)
        give(40)
        #expect(ClientCredits.apply(40, to: bill, in: context, now: now) != nil)
        let rows = try #require(PDFGenerator.closingRows(for: bill, isInvoice: true))
        #expect(rows.map(\.label) == ["Total", "Client credit", "PAID · BALANCE DUE"])
        let plain = invoice(60, number: "INV-0002")
        let owed = try #require(PDFGenerator.closingRows(for: plain, isInvoice: true))
        #expect(owed == [PDFGenerator.TotalsRow(label: "TOTAL DUE", value: 60)])
        InvoiceRecords.void(plain, note: "Voided", now: now, in: context)
        #expect(PDFGenerator.closingRows(for: plain, isInvoice: true) == nil)
    }

    private func rows(_ csv: String) -> [[String]] {
        csv.dropFirst().components(separatedBy: "\r\n").filter { !$0.isEmpty }
            .map { $0.components(separatedBy: ",") }
    }

    @Test func invoicesCSVHasCreditAppliedAndAddsUp() throws {
        let bill = invoice(100, rate: 8)
        give(20)
        #expect(ClientCredits.apply(20, to: bill, in: context, now: now) != nil)
        try #require(pay(50, bill))
        let table = rows(CSVExport.invoices([bill], operatorID: "op"))
        let header = try #require(table.first)
        let line = try #require(table.last)
        let total = try #require(header.firstIndex(of: "Total"))
        #expect(header[total + 1] == "Credit Applied")
        #expect(header[total + 2] == "Amount Paid")
        #expect(header[total + 3] == "Balance Due")
        let values = (0...3).compactMap { Double(line[total + $0]) }
        #expect(values == [108, 20, 50, 38])
    }

    @Test func paymentsCSVHasTipKeptAndSalesTaxLast() throws {
        let first = invoice(100, rate: 8, number: "INV-0001")
        try #require(pay(130, first, extra: .tip))
        let second = invoice(100, number: "INV-0002")
        try #require(pay(110, second, extra: .credit))
        let table = rows(CSVExport.payments([first, second], operatorID: "op"))
        #expect(table.first == ["Received", "Invoice", "Client", "Amount", "Method", "Note", "Tip", "Kept as Credit",
                                "Sales Tax"])
        let tipped = try #require(table.first { $0.contains("INV-0001") })
        #expect(tipped[3] == "130.00")
        #expect(tipped[6] == "22.00")
        #expect(tipped[7] == "0.00")
        #expect(tipped[8] == "8.00")
        let kept = try #require(table.first { $0.contains("INV-0002") })
        #expect(kept[3] == "110.00")
        #expect(kept[7] == "10.00")
    }

    /// The Client Credit file: given, kept and applied, its Amount summing
    /// to each client's available credit.
    @Test func clientCreditCSVSumsToAvailable() throws {
        give(12.34, .refundOwed)
        let first = invoice(100, number: "INV-0001")
        try #require(pay(110, first, extra: .credit))
        let second = invoice(30, number: "INV-0002")
        #expect(ClientCredits.apply(20, to: second, in: context, now: now) != nil)
        let credits = try context.fetch(FetchDescriptor<ClientCredit>())
        let payments = try context.fetch(FetchDescriptor<Payment>())
        let table = rows(CSVExport.clientCredit(credits: credits, payments: payments, operatorID: "op"))
        #expect(table.first == ["Date", "Client", "Kind", "Invoice", "Amount", "Note"])
        let body = Array(table.dropFirst())
        #expect(body.count == 3)
        let kinds = Set(body.map { $0[2] })
        #expect(kinds == ["Refund owed", "Kept from payment", "Applied"])
        let sum = InvoiceLines.roundedToCent(body.compactMap { Double($0[4]) }.reduce(0, +))
        #expect(sum == available())
        #expect(sum == 2.34)
    }

    @Test func seasonReportCountsTips() throws {
        let bill = invoice(100)
        try #require(pay(115, bill, extra: .tip, on: date(2026, 11, 2)))
        let period = DateInterval(start: date(2026, 1, 1), end: date(2027, 1, 1))
        let figures = SeasonReport.figures(clients: [client], proposals: [bill], records: [], period: period,
                                           calendar: calendar)
        #expect(figures.tips == 15)
        #expect(figures.collected == 115)
        let earlier = DateInterval(start: date(2025, 1, 1), end: date(2026, 1, 1))
        let none = SeasonReport.figures(clients: [client], proposals: [bill], records: [], period: earlier,
                                        calendar: calendar)
        #expect(none.tips == 0)
    }

    @Test func theReminderAsksForTheBalanceAfterCredit() {
        let bill = invoice(100)
        give(30)
        #expect(ClientCredits.apply(30, to: bill, in: context, now: now) != nil)
        let message = bill.reminderMessage(locale: Locale(identifier: "en_US"))
        #expect(message.contains("balance of $70.00"))
        #expect(!message.contains("$100.00"))
    }

    // MARK: - Asked before sending

    @Test func sendingAsksOnlyWithCreditAndABalance() throws {
        let bill = invoice(100)
        #expect(ClientCredits.offerBeforeSending(bill, in: context) == nil)
        give(30)
        let offer = try #require(ClientCredits.offerBeforeSending(bill, in: context))
        #expect(offer.amount == 30)
        #expect(offer.question == "Apply Dana's $30.00 credit first?")
        #expect(bill.creditApplied == 0)                      // asked, never applied by itself
        try #require(pay(100, bill))
        #expect(ClientCredits.offerBeforeSending(bill, in: context) == nil)
    }

    // MARK: - The timeline

    @Test func theTimelineShowsTipsKeptCreditAndCreditEvents() throws {
        let first = invoice(100, number: "INV-0001")
        try #require(pay(110, first, extra: .tip))
        let second = invoice(100, number: "INV-0002")
        try #require(pay(105, second, extra: .credit))
        give(5)
        let third = invoice(50, number: "INV-0003")
        #expect(ClientCredits.apply(10, to: third, in: context, now: now) != nil)
        let events = ClientTimeline.events(for: client, now: now, calendar: calendar, in: context)
        let details = events.filter { if case .payment = $0.kind { true } else { false } }.map(\.detail)
        #expect(details.contains { $0.contains("+ $10.00 tip") })
        #expect(details.contains { $0.contains("+ $5.00 kept as credit") })
        #expect(events.contains { $0.kind == .creditGiven && $0.amount == 5 })
        #expect(events.contains { $0.kind == .creditApplied(documentID: third.id) && $0.amount == 10 })
    }

    // MARK: - Removal

    @Test func deletingAClientDeletesOrKeepsTheirCredit() throws {
        give(10)
        let other = Client(name: "Sam", phone: "", address: "", operatorID: "op")
        context.insert(other)
        ClientCredits.give(5, kind: .other, date: now, to: other, in: context, now: now)
        ClientRemoval.delete(other, keepingRecords: true, in: context, now: now)
        #expect(try context.fetchCount(FetchDescriptor<ClientCredit>()) == 2)
        ClientRemoval.delete(client, keepingRecords: false, in: context, now: now)
        #expect(try context.fetchCount(FetchDescriptor<ClientCredit>()) == 1)
    }
}
