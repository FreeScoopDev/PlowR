//
//  ContractInstallmentsTests.swift
//  PlowRTests
//

import Foundation
import SwiftData
import Testing
@testable import PlowR

/// A contract's own payments: their schedule, and the draft invoices made
/// on their dates, once.
@MainActor
struct ContractInstallmentsTests {
    typealias Harness = ActiveRouteStoreTests.Harness

    private var calendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "America/New_York") ?? .current
        return calendar
    }

    private func date(_ y: Int, _ m: Int, _ d: Int, _ h: Int = 0) -> Date {
        calendar.date(from: DateComponents(year: y, month: m, day: d, hour: h)) ?? .distantPast
    }

    private func contract(_ h: Harness, _ pricing: Contracts.Pricing, price: Double, installments: Int = 1,
                          from start: Date, to end: Date, signed: Bool = true) -> Contract {
        let contract = Contract(name: "Winter", startDate: start, endDate: end, operatorID: "op")
        contract.pricingRaw = pricing.rawValue
        contract.price = price
        contract.installments = installments
        contract.serviceIDs = ["plow"]
        contract.placeIDs = [h.client.id.uuidString]
        contract.clientID = h.client.id.uuidString
        h.context.insert(contract)
        contract.client = h.client
        if signed { contract.signedAt = start }
        return contract
    }

    @Test func aSeasonPriceIsSplitIntoMonthlyPaymentsToTheCent() throws {
        let h = try Harness(stopCount: 0)
        let season = contract(h, .season, price: 100, installments: 3, from: date(2026, 11, 15), to: date(2027, 4, 15))
        let schedule = ContractInstallments.schedule(of: season, calendar: calendar)
        #expect(schedule.map(\.amount) == [33.33, 33.33, 33.34])
        #expect(schedule.map(\.date) == [date(2026, 11, 15), date(2026, 12, 15), date(2027, 1, 15)])
        #expect(ContractInstallments.title(of: schedule[1], in: season) == "Winter, payment 2 of 3")
        season.price = 199
        season.installments = 5
        #expect(ContractInstallments.schedule(of: season, calendar: calendar).map(\.amount) == [39.8, 39.8, 39.8, 39.8, 39.8])
        season.installments = 1
        season.price = 100
        #expect(ContractInstallments.schedule(of: season, calendar: calendar).map(\.amount) == [100])
    }

    @Test func aMonthlyContractBillsEachMonthThroughItsEnd() throws {
        let h = try Harness(stopCount: 0)
        let lawn = contract(h, .monthly, price: 160, from: date(2027, 4, 1), to: date(2027, 9, 1))
        let schedule = ContractInstallments.schedule(of: lawn, calendar: calendar)
        #expect(schedule.count == 6)                                              // its last day counts
        #expect(schedule.allSatisfy { $0.amount == 160 })
        #expect(schedule.last?.date == date(2027, 9, 1))
        #expect(ContractInstallments.title(of: schedule[0], in: lawn, calendar: calendar) == "Winter, April 2027")
        let perVisit = contract(h, .perVisit, price: 55, from: date(2027, 4, 1), to: date(2027, 9, 30))
        #expect(ContractInstallments.schedule(of: perVisit, calendar: calendar).isEmpty)
    }

    // Counted from the start each month: the 31st stays at the month's end.
    @Test func paymentsFromThe31stStayAtTheMonthsEnd() throws {
        let h = try Harness(stopCount: 0)
        let lawn = contract(h, .monthly, price: 160, from: date(2027, 1, 31), to: date(2027, 4, 30))
        #expect(ContractInstallments.schedule(of: lawn, calendar: calendar).map(\.date)
                == [date(2027, 1, 31), date(2027, 2, 28), date(2027, 3, 31), date(2027, 4, 30)])
    }

    // On its date a payment is due; Make Invoice makes its draft, once.
    @Test func aPaymentIsDueOnItsDateAndItsInvoiceIsMadeOnce() throws {
        let h = try Harness(stopCount: 0)
        let season = contract(h, .season, price: 900, installments: 3, from: date(2026, 11, 15), to: date(2027, 4, 15))
        #expect(ContractInstallments.due(season, now: date(2026, 11, 14, 12), calendar: calendar).isEmpty)
        let due = ContractInstallments.due(season, now: date(2026, 11, 15, 8), calendar: calendar)
        #expect(due.map(\.index) == [1])
        let invoice = try #require(ContractInstallments.makeInvoice(for: due[0], of: season, in: h.context,
                                                                     now: date(2026, 11, 15, 8), calendar: calendar))
        #expect(invoice.isInvoice && invoice.invoiceStatus == .draft)
        #expect(invoice.total == 300)
        #expect(invoice.contractID == season.id.uuidString && invoice.installmentIndex == 1)
        #expect(invoice.invoiceDueDate == nil)                                    // set when it's sent
        #expect(ContractInstallments.makeInvoice(for: due[0], of: season, in: h.context) == nil)
        #expect(ContractInstallments.due(season, now: date(2026, 11, 20), calendar: calendar).isEmpty)
        // Its draft deleted: due again (it used to stay made, from when
        // drafts were made in the background; Make Invoice is a person now).
        ServiceLog.delete(invoice, in: h.context)
        try h.context.save()
        #expect(season.installmentsMade.isEmpty)
        #expect(ContractInstallments.due(season, now: date(2026, 11, 21), calendar: calendar).map(\.index) == [1])
        // Away a while: everything since is due.
        #expect(ContractInstallments.due(season, now: date(2027, 2, 1), calendar: calendar).map(\.index) == [1, 2, 3])
        // Sent: due 30 days from sending, not from when the draft was made.
        let second = try #require(ContractInstallments.makeInvoice(
            for: ContractInstallments.due(season, now: date(2027, 2, 1), calendar: calendar)[0], of: season,
            in: h.context, now: date(2027, 2, 1), calendar: calendar))
        DocumentSent.markSent(second, in: h.context, now: date(2027, 3, 1))
        #expect(second.invoiceDueDate == InvoiceTerms.dueDate(from: date(2027, 3, 1)))
    }

    @Test func aDraftOrACancelledContractIsntDue() throws {
        let h = try Harness(stopCount: 0)
        let unsigned = contract(h, .monthly, price: 160, from: date(2027, 4, 1), to: date(2027, 9, 30), signed: false)
        #expect(ContractInstallments.due(unsigned, now: date(2027, 6, 1), calendar: calendar).isEmpty)
        let lawn = contract(h, .monthly, price: 160, from: date(2027, 4, 1), to: date(2027, 9, 30))
        lawn.cancelledAt = date(2027, 5, 10, 15)
        #expect(ContractInstallments.due(lawn, now: date(2027, 8, 1), calendar: calendar).map(\.index) == [1, 2])
        lawn.client = nil                                                         // kept after the client was deleted
        #expect(ContractInstallments.due(lawn, now: date(2027, 8, 1), calendar: calendar).isEmpty)
    }

    @Test func makeInvoicesMakesEverythingDueForThisBusiness() throws {
        let h = try Harness(stopCount: 0)
        let season = contract(h, .season, price: 900, installments: 3, from: date(2026, 11, 15), to: date(2027, 4, 15))
        let theirs = contract(h, .monthly, price: 100, from: date(2026, 11, 1), to: date(2027, 4, 1))
        theirs.operatorID = "someone-else"
        let now = date(2026, 12, 20)
        #expect(ContractInstallments.allDue([season, theirs], operatorID: "op", now: now, calendar: calendar).count == 2)
        let made = ContractInstallments.makeAllDue(operatorID: "op", in: h.context, now: now)
        #expect(made.count == 2)
        let documents = try h.context.fetch(FetchDescriptor<Proposal>())
        #expect(ContractInstallments.readyToSend(documents, operatorID: "op").count == 2)
        DocumentSent.markSent(made[0], in: h.context, now: now)
        #expect(ContractInstallments.readyToSend(documents, operatorID: "op").count == 1)
    }

    // A revised payment invoice is still that payment, and the page shows the revision.
    @Test func aRevisionIsStillThePayment() throws {
        let h = try Harness(stopCount: 0)
        let season = contract(h, .season, price: 900, installments: 3, from: date(2026, 11, 15), to: date(2027, 4, 15))
        let now = date(2026, 11, 15, 9)
        let original = try #require(ContractInstallments.makeInvoice(
            for: ContractInstallments.due(season, now: now, calendar: calendar)[0], of: season, in: h.context, now: now))
        let revision = ServiceLog.revise(original, client: h.client, in: h.context)
        #expect(revision.contractID == season.id.uuidString && revision.installmentIndex == 1)
        #expect(ContractInstallments.ledger(of: season, in: h.context, calendar: calendar).first?.invoice?.id == revision.id)
    }

    @Test func seasonPaymentsHaveToFitItsPeriod() throws {
        let h = try Harness(stopCount: 0)
        var draft = Contracts.Draft(for: h.client, now: date(2026, 11, 1))
        draft.priceText = "900"
        draft.serviceIDs = ["plow"]
        draft.installments = 6                                                    // Nov … Apr, inside Nov 1 – Apr 30
        #expect(draft.problem(now: date(2026, 11, 1), calendar: calendar) == nil)
        draft.installments = 7
        #expect(draft.problem(now: date(2026, 11, 1), calendar: calendar)?.hasPrefix("Its 7 monthly payments") == true)
    }

    // MARK: A payment billed on two devices

    /// One payment's invoice as a second device made it, before iCloud brought the first.
    private func secondCopy(of invoice: Proposal, _ h: Harness, at date: Date) -> Proposal {
        let copy = Proposal(operatorID: "op", client: h.client)
        copy.invoiceNumber = invoice.invoiceNumber + "-B"
        copy.contractID = invoice.contractID
        copy.installmentIndex = invoice.installmentIndex
        copy.createdAt = date
        h.context.insert(copy)
        return copy
    }

    private func firstPayment(_ h: Harness, _ season: Contract) throws -> Proposal {
        let due = ContractInstallments.due(season, now: date(2026, 11, 15, 8), calendar: calendar)
        return try #require(ContractInstallments.makeInvoice(for: due[0], of: season, in: h.context,
                                                              now: date(2026, 11, 15, 8), calendar: calendar))
    }

    // Billed twice: both copies say so and the Dashboard lists the payment
    // once. Nothing is deleted by itself: either may be with the client.
    @Test func aPaymentBilledTwiceIsPointedOutNotDeleted() throws {
        let h = try Harness(stopCount: 0)
        let season = contract(h, .season, price: 900, installments: 3, from: date(2026, 11, 15), to: date(2027, 4, 15))
        let first = try firstPayment(h, season)
        // Made at 8 (its createdAt is the real clock's): the copy, at 9, is
        // the later one. Left to the clock, this failed from 15 Nov 2026 on.
        first.createdAt = date(2026, 11, 15, 8)
        let second = secondCopy(of: first, h, at: date(2026, 11, 15, 9))
        let all = [first, second]
        #expect(ContractInstallments.hasDuplicate(first, among: all) && ContractInstallments.hasDuplicate(second, among: all))
        #expect(ContractInstallments.duplicates(all, operatorID: "op").map(\.id) == [first.id])
        #expect(ContractInstallments.otherInvoice(billing: first, among: all)?.id == second.id)
        // Voiding one clears it, and the payment stays billed by the other:
        // it isn't due again, so Make Invoices doesn't bill it a third time.
        second.invoiceSentAt = h.clock
        InvoiceRecords.void(second, note: "Billed twice", now: h.clock, in: h.context)
        #expect(!ContractInstallments.hasDuplicate(first, among: all))
        #expect(ContractInstallments.duplicates(all, operatorID: "op").isEmpty)
        #expect(season.installmentsMade == [1])
        #expect(ContractInstallments.due(season, now: date(2026, 11, 15, 8), calendar: calendar).isEmpty)
        // Voiding the last copy gives the payment back.
        first.invoiceSentAt = h.clock
        InvoiceRecords.void(first, note: "Wrong amount", now: h.clock, in: h.context)
        #expect(season.installmentsMade.isEmpty)
        #expect(ContractInstallments.due(season, now: date(2026, 11, 15, 8), calendar: calendar).map(\.index) == [1])
    }

    // A revision is its payment's live invoice: revising one of two copies
    // still leaves the payment billed twice.
    @Test func aRevisionStillBillsThePayment() throws {
        let h = try Harness(stopCount: 0)
        let season = contract(h, .season, price: 900, installments: 3, from: date(2026, 11, 15), to: date(2027, 4, 15))
        let first = try firstPayment(h, season)
        first.invoiceSentAt = date(2026, 11, 15, 9)
        let other = secondCopy(of: first, h, at: date(2026, 11, 15, 9))
        other.invoiceSentAt = date(2026, 11, 15, 10)
        let revision = ServiceLog.revise(first, client: h.client, now: h.clock, in: h.context)
        let all = [first, other, revision]
        #expect(ContractInstallments.hasDuplicate(revision, among: all) && ContractInstallments.hasDuplicate(other, among: all))
        // One revised alone isn't a duplicate of its void original.
        #expect(!ContractInstallments.hasDuplicate(revision, among: [first, revision]))
    }

    // A plain void gives the payment back; the invoice made again isn't a duplicate.
    @Test func aPaymentInvoicedAgainAfterAVoidIsntADuplicate() throws {
        let h = try Harness(stopCount: 0)
        let season = contract(h, .season, price: 900, installments: 3, from: date(2026, 11, 15), to: date(2027, 4, 15))
        let first = try firstPayment(h, season)
        first.invoiceSentAt = date(2026, 11, 15, 9)
        InvoiceRecords.void(first, note: "Wrong amount", now: h.clock, in: h.context)
        let again = try firstPayment(h, season)
        #expect(!ContractInstallments.hasDuplicate(again, among: [first, again]))
    }

    // Different payments, and different contracts' first payments, aren't duplicates.
    @Test func onlyTheSamePaymentOfTheSameContractCounts() throws {
        let h = try Harness(stopCount: 0)
        let winter = contract(h, .season, price: 900, installments: 3, from: date(2026, 11, 15), to: date(2027, 4, 15))
        let lawn = contract(h, .season, price: 600, installments: 3, from: date(2026, 11, 15), to: date(2027, 4, 15))
        let a = try firstPayment(h, winter)
        let b = try firstPayment(h, lawn)
        let c = secondCopy(of: a, h, at: date(2026, 11, 16))
        c.installmentIndex = 2
        let all = [a, b, c]
        #expect(all.allSatisfy { !ContractInstallments.hasDuplicate($0, among: all) })
        #expect(ContractInstallments.duplicates(all, operatorID: "op").isEmpty)
    }

    // A draft copy deleted, then the other voided: the payment is free again.
    @Test func deletingOneCopyAndVoidingTheOtherGivesThePaymentBack() throws {
        let h = try Harness(stopCount: 0)
        let season = contract(h, .season, price: 900, installments: 3, from: date(2026, 11, 15), to: date(2027, 4, 15))
        let first = try firstPayment(h, season)
        let copy = secondCopy(of: first, h, at: date(2026, 11, 15, 9))
        h.context.delete(copy)
        first.invoiceSentAt = h.clock
        InvoiceRecords.void(first, note: "Wrong amount", now: h.clock, in: h.context)
        #expect(season.installmentsMade.isEmpty)
    }

    // The banner names the copy to take back: the one with no money on it.
    @Test func theAdviceSparesTheCopyWithAPayment() throws {
        let h = try Harness(stopCount: 0)
        let season = contract(h, .season, price: 900, installments: 3, from: date(2026, 11, 15), to: date(2027, 4, 15))
        let first = try firstPayment(h, season)
        let other = secondCopy(of: first, h, at: date(2026, 11, 15, 9))
        #expect(ContractInstallments.duplicateAdvice(for: first, other: other).contains("Delete one that wasn't sent"))
        Payments.record(100, method: "", receivedAt: h.clock, on: first, in: h.context, now: h.clock)
        #expect(ContractInstallments.duplicateAdvice(for: first, other: other).contains("void the other one"))
        #expect(ContractInstallments.duplicateAdvice(for: other, other: first).contains("void this one"))
    }

    // MARK: Deleting a payment's draft, and the page after a void

    // A deleted draft gives the payment back, but not while another invoice
    // that isn't void (a copy from another device, sent) still bills it.
    @Test func deletingAPaymentsDraftMakesItDueUnlessAnotherStillBillsIt() throws {
        let h = try Harness(stopCount: 0)
        let season = contract(h, .season, price: 900, installments: 3, from: date(2026, 11, 15), to: date(2027, 4, 15))
        let first = try firstPayment(h, season)
        let copy = secondCopy(of: first, h, at: date(2026, 11, 15, 9))
        copy.invoiceSentAt = date(2026, 11, 15, 10)
        ServiceLog.delete(first, in: h.context)
        try h.context.save()
        #expect(season.installmentsMade == [1])
        let stillBilled = ContractInstallments.due(season, now: date(2026, 11, 16), calendar: calendar)
        #expect(stillBilled.isEmpty)
    }

    // A revision's draft deleted: its original is owed again and still bills
    // the payment, so the payment isn't due a second time.
    @Test func deletingARevisionsDraftKeepsThePaymentBilledByItsOriginal() throws {
        let h = try Harness(stopCount: 0)
        let season = contract(h, .season, price: 900, installments: 3, from: date(2026, 11, 15), to: date(2027, 4, 15))
        let original = try firstPayment(h, season)
        original.invoiceSentAt = date(2026, 11, 15, 9)
        let revision = ServiceLog.revise(original, client: h.client, now: h.clock, in: h.context)
        ServiceLog.delete(revision, in: h.context)
        try h.context.save()
        #expect(original.voidedAt == nil)
        #expect(season.installmentsMade == [1])
    }

    // Only a void invoice: the page shows it, and the payment is due again.
    @Test func theLedgerWithOnlyAVoidInvoiceOffersItAgain() throws {
        let h = try Harness(stopCount: 0)
        let season = contract(h, .season, price: 900, installments: 3, from: date(2026, 11, 15), to: date(2027, 4, 15))
        let first = try firstPayment(h, season)
        first.invoiceSentAt = date(2026, 11, 15, 9)
        InvoiceRecords.void(first, note: "Wrong amount", now: h.clock, in: h.context)
        let entry = try #require(ContractInstallments.ledger(of: season, in: h.context, calendar: calendar).first)
        #expect(entry.invoice?.id == first.id)
        #expect(entry.invoice?.voidedAt != nil)
        let due = ContractInstallments.due(season, now: date(2026, 11, 16), calendar: calendar)
        #expect(due.map(\.index) == [1])
        // The row the page draws: Make Invoice, naming the void one, not a link to it.
        let deleted = ContractInstallments.deletedInvoices(season, now: date(2026, 11, 16), calendar: calendar)
        let row = ContractInstallments.row(for: entry, due: due, deleted: deleted)
        #expect(row == .makeInvoice(voided: first))
    }

    // The page's rows: a live invoice opens; a payment to come is plain; a
    // void invoice of a payment not due (another copy bills it) still opens.
    @Test func eachPaymentRowShowsWhatThePageDoes() throws {
        let h = try Harness(stopCount: 0)
        let season = contract(h, .season, price: 900, installments: 3, from: date(2026, 11, 15), to: date(2027, 4, 15))
        let first = try firstPayment(h, season)
        let now = date(2026, 11, 16)
        let ledger = ContractInstallments.ledger(of: season, in: h.context, calendar: calendar)
        let due = ContractInstallments.due(season, now: now, calendar: calendar)
        let deleted = ContractInstallments.deletedInvoices(season, now: now, calendar: calendar)
        #expect(ContractInstallments.row(for: ledger[0], due: due, deleted: deleted) == .invoice(first))
        #expect(ContractInstallments.row(for: ledger[1], due: due, deleted: deleted) == .plain)
        let voidEntry = (installment: ledger[0].installment, invoice: Optional(first))
        first.voidedAt = now
        #expect(ContractInstallments.row(for: voidEntry, due: [], deleted: []) == .invoice(first))
    }

    // MARK: A live invoice keeps its payment made

    // Two devices each made payment 1's draft; A deleted its copy before B's
    // synced, so installmentsMade lost the payment. B's copy still bills it:
    // not due, and Make Invoice makes nothing. Once only void ones are left, due.
    @Test func aLiveInvoiceKeepsItsPaymentMadeWhateverInstallmentsMadeSays() throws {
        let h = try Harness(stopCount: 0)
        let season = contract(h, .season, price: 900, installments: 3, from: date(2026, 11, 15), to: date(2027, 4, 15))
        let first = try firstPayment(h, season)
        season.installmentsMade = []
        try h.context.save()
        let now = date(2026, 11, 16)
        let notDue = ContractInstallments.due(season, now: now, calendar: calendar)
        #expect(notDue.isEmpty)
        let payment = ContractInstallments.schedule(of: season, calendar: calendar)[0]
        let made = ContractInstallments.makeInvoice(for: payment, of: season, in: h.context, now: now, calendar: calendar)
        #expect(made == nil)
        let all = try h.context.fetch(FetchDescriptor<Proposal>())
        #expect(all.count == 1)
        #expect(ContractInstallments.makeAllDue(operatorID: "op", in: h.context, now: now).isEmpty)
        first.voidedAt = now
        let dueAgain = ContractInstallments.due(season, now: now, calendar: calendar)
        #expect(dueAgain.map(\.index) == [1])
    }

    // MARK: "Invoice deleted" from before deleting gave payments back

    // Payment made, its invoice deleted with nothing giving it back: not due
    // by itself (iCloud may bring the contract before its invoice), but the
    // page offers to make it again, and that makes one only while no live
    // invoice bills it.
    @Test func aDeletedInvoiceCanBeMadeAgainOnlyWithNoLiveOne() throws {
        let h = try Harness(stopCount: 0)
        let season = contract(h, .season, price: 900, installments: 3, from: date(2026, 11, 15), to: date(2027, 4, 15))
        let first = try firstPayment(h, season)
        let now = date(2026, 11, 16)
        let payment = ContractInstallments.schedule(of: season, calendar: calendar)[0]
        // While it exists: nothing to make again.
        #expect(ContractInstallments.deletedInvoices(season, now: now, calendar: calendar).isEmpty)
        #expect(ContractInstallments.makeInvoiceAgain(for: payment, of: season, in: h.context, now: now,
                                                      calendar: calendar) == nil)
        h.context.delete(first)                                  // as deleting did before this fix
        try h.context.save()
        #expect(season.installmentsMade == [1])
        #expect(ContractInstallments.due(season, now: now, calendar: calendar).isEmpty)
        let deleted = ContractInstallments.deletedInvoices(season, now: now, calendar: calendar)
        #expect(deleted.map(\.index) == [1])
        let entry = try #require(ContractInstallments.ledger(of: season, in: h.context, calendar: calendar).first)
        #expect(ContractInstallments.row(for: entry, due: [], deleted: deleted) == .makeAgain)
        // Made again once, then nothing more.
        let again = try #require(ContractInstallments.makeInvoiceAgain(for: payment, of: season, in: h.context,
                                                                       now: now, calendar: calendar))
        #expect(again.installmentIndex == 1)
        #expect(season.installmentsMade == [1])
        #expect(ContractInstallments.deletedInvoices(season, now: now, calendar: calendar).isEmpty)
        #expect(ContractInstallments.makeInvoiceAgain(for: payment, of: season, in: h.context, now: now,
                                                      calendar: calendar) == nil)
        let all = try h.context.fetch(FetchDescriptor<Proposal>())
        #expect(all.count == 1)
    }

    // Two devices: one voided copy A while the other deleted copy B. Only
    // the void one is left and the payment is "deleted": Make Invoice,
    // after asking, not a link to the void one.
    @Test func aVoidCopyLeftAfterTheLiveOneWasDeletedOffersMakeAgain() throws {
        let h = try Harness(stopCount: 0)
        let season = contract(h, .season, price: 900, installments: 3, from: date(2026, 11, 15), to: date(2027, 4, 15))
        let first = try firstPayment(h, season)
        let now = date(2026, 11, 16)
        first.voidedAt = now                                     // as the other device's void arrives
        try h.context.save()
        let entry = try #require(ContractInstallments.ledger(of: season, in: h.context, calendar: calendar).first)
        #expect(season.installmentsMade == [1])                  // neither device gave it back
        let due = ContractInstallments.due(season, now: now, calendar: calendar)
        let deleted = ContractInstallments.deletedInvoices(season, now: now, calendar: calendar)
        #expect(due.isEmpty)
        #expect(deleted.map(\.index) == [1])
        #expect(ContractInstallments.row(for: entry, due: due, deleted: deleted) == .makeAgain)
        // Not deleted (another live copy bills it): the void one still opens.
        #expect(ContractInstallments.row(for: entry, due: due, deleted: []) == .invoice(first))
    }

    // Before the first import here has worked, the question doesn't say
    // the payment hasn't been billed.
    @Test func makeAgainIsHedgedBeforeTheFirstImport() {
        let settled = ContractInstallments.makeAgainMessage(importSettled: true)
        let waiting = ContractInstallments.makeAgainMessage(importSettled: false)
        #expect(settled.contains("hasn't been billed"))
        #expect(!waiting.contains("hasn't been billed"))
        #expect(waiting.contains("iCloud"))
    }

    // A copy from another device arrives and bills it: nothing to make again.
    @Test func aDeletedInvoiceIsntMadeAgainWhileACopyBillsIt() throws {
        let h = try Harness(stopCount: 0)
        let season = contract(h, .season, price: 900, installments: 3, from: date(2026, 11, 15), to: date(2027, 4, 15))
        let first = try firstPayment(h, season)
        let copy = secondCopy(of: first, h, at: date(2026, 11, 15, 9))
        copy.invoiceSentAt = date(2026, 11, 15, 10)
        h.context.delete(first)
        try h.context.save()
        let now = date(2026, 11, 16)
        let payment = ContractInstallments.schedule(of: season, calendar: calendar)[0]
        #expect(ContractInstallments.deletedInvoices(season, now: now, calendar: calendar).isEmpty)
        #expect(ContractInstallments.makeInvoiceAgain(for: payment, of: season, in: h.context, now: now,
                                                      calendar: calendar) == nil)
        let all = try h.context.fetch(FetchDescriptor<Proposal>())
        #expect(all.count == 1)
    }

    // A void invoice and a live one: the live one, though the void is newer.
    @Test func theLedgerPrefersTheLiveInvoiceOverANewerVoidOne() throws {
        let h = try Harness(stopCount: 0)
        let season = contract(h, .season, price: 900, installments: 3, from: date(2026, 11, 15), to: date(2027, 4, 15))
        let first = try firstPayment(h, season)
        first.invoiceSentAt = date(2026, 11, 15, 9)
        InvoiceRecords.void(first, note: "Wrong amount", now: h.clock, in: h.context)
        let again = try firstPayment(h, season)
        first.createdAt = date(2026, 11, 15, 10)
        again.createdAt = date(2026, 11, 15, 9)
        let entry = ContractInstallments.ledger(of: season, in: h.context, calendar: calendar).first
        #expect(entry?.invoice?.id == again.id)
    }

    // Revised: the revision, not its void original, even when the original is newer.
    @Test func theLedgerShowsTheRevisionNotItsVoidOriginal() throws {
        let h = try Harness(stopCount: 0)
        let season = contract(h, .season, price: 900, installments: 3, from: date(2026, 11, 15), to: date(2027, 4, 15))
        let original = try firstPayment(h, season)
        original.invoiceSentAt = date(2026, 11, 15, 9)
        let revision = ServiceLog.revise(original, client: h.client, now: h.clock, in: h.context)
        original.createdAt = date(2026, 11, 15, 12)
        revision.createdAt = date(2026, 11, 15, 11)
        let entry = ContractInstallments.ledger(of: season, in: h.context, calendar: calendar).first
        #expect(entry?.invoice?.id == revision.id)
    }
}

