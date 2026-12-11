//
//  VisitActionsTests.swift
//  PlowRTests
//

import Foundation
import SwiftData
import Testing
@testable import PlowR

/// The visit sheet's rule book (VisitActions): which actions a visit gets,
/// and why any it could have aren't there.
@MainActor
struct VisitActionsTests {
    private func facts(_ status: VisitStatus = .scheduled, hasClient: Bool = true, active: Bool = true,
                       comped: Bool = false, hasRecord: Bool = false, lines: Bool = false,
                       billing: ServiceLog.BillingStatus? = nil, invoice: String? = nil,
                       canEdit: Bool = true) -> VisitActions.Facts {
        VisitActions.Facts(status: status, hasClient: hasClient, clientName: "Pat Doe", clientIsActive: active,
                           clientIsComped: comped, hasRecord: hasRecord, recordHasLines: lines,
                           recordBilling: billing, invoiceNumber: invoice, canEdit: canEdit)
    }

    @Test func aScheduledVisitCanBeCompletedRecordedAndInvoiced() {
        let plan = VisitActions(facts())
        #expect(plan.actions == [.complete, .recordServices, .completeAndInvoice, .editVisit, .openClient])
        #expect(plan.primary == .complete)
        #expect(plan.reasons.isEmpty)
        #expect(plan.inactiveNote == nil)
        #expect(!plan.needsPro)
    }

    @Test func aScheduledVisitAlreadyBilledShowsItsInvoiceInstead() {
        let plan = VisitActions(facts(invoice: "INV-0007"))
        #expect(plan.actions == [.complete, .recordServices, .viewInvoice, .editVisit, .openClient])
        #expect(plan.title(of: .viewInvoice) == "View Invoice INV-0007")
    }

    @Test func aCompletedVisitWithARecordEditsItsServices() {
        let plan = VisitActions(facts(.completed, hasRecord: true, lines: true, billing: .notBilled))
        #expect(plan.actions == [.editServices, .invoiceWork, .editVisit, .openClient])
        #expect(!plan.actions.contains(.complete))
        #expect(plan.primary == nil)
    }

    @Test func aCompletedVisitWithoutARecordRecordsServices() {
        let plan = VisitActions(facts(.completed))
        #expect(plan.actions == [.recordServices, .editVisit, .openClient])
    }

    @Test func invoiceWorkNeedsUnbilledBillableLines() {
        // No lines.
        let empty = VisitActions(facts(.completed, hasRecord: true, lines: false, billing: .notBilled))
        #expect(!empty.actions.contains(.invoiceWork))
        #expect(empty.reasons == ["No services recorded yet, so there's nothing to bill."])
        // No charge, covered by a contract, from before the log.
        for billing in [ServiceLog.BillingStatus.noCharge, .covered, .notTracked] {
            let plan = VisitActions(facts(.completed, hasRecord: true, lines: true, billing: billing))
            #expect(!plan.actions.contains(.invoiceWork))
            #expect(plan.reasons.count == 1)
        }
    }

    @Test func aCompletedBilledVisitShowsItsInvoice() {
        let plan = VisitActions(facts(.completed, hasRecord: true, lines: true, billing: .invoiced, invoice: "INV-0002"))
        #expect(plan.actions == [.editServices, .viewInvoice, .editVisit, .openClient])
    }

    @Test func skippedAndCancelledVisitsHaveNoFieldActions() {
        for status in [VisitStatus.skipped, .cancelled] {
            let plan = VisitActions(facts(status, hasRecord: true, lines: true, billing: .notBilled))
            #expect(plan.actions == [.editVisit, .openClient])
            #expect(plan.reasons.count == 1)
        }
        let noClient = VisitActions(facts(.skipped, hasClient: false))
        #expect(noClient.actions == [.editVisit])
    }

    @Test func aVisitWithNoClientOnlyCompletes() {
        let plan = VisitActions(facts(hasClient: false))
        #expect(plan.actions == [.complete, .editVisit])
        #expect(plan.reasons == ["No client on file, so there's nothing to record or bill."])
        #expect(plan.primary == .complete)
        let done = VisitActions(facts(.completed, hasClient: false))
        #expect(done.actions == [.editVisit])
    }

    // Recording work done doesn't bring the client back: every action as
    // for an active client, and a note.
    @Test func anInactiveClientsVisitWorksAsUsual() {
        let plan = VisitActions(facts(active: false))
        #expect(plan.actions == VisitActions(facts()).actions)
        #expect(plan.inactiveNote == "Pat Doe is inactive.")
    }

    @Test func aCompedClientsVisitIsNeverInvoiced() {
        let plan = VisitActions(facts(comped: true))
        #expect(plan.actions == [.complete, .recordServices, .editVisit, .openClient])
        #expect(plan.reasons == ["Pat Doe is comped, so their work isn't billed."])
        let done = VisitActions(facts(.completed, comped: true, hasRecord: true, lines: true, billing: .noCharge))
        #expect(!done.actions.contains(.invoiceWork))
        #expect(done.reasons == ["Pat Doe is comped, so their work isn't billed."])
    }

    // Read only: the actions still show, the changes ask ProGate.edit, and
    // viewing is never gated.
    @Test func readOnlyGatesChangesButNotViewing() {
        let plan = VisitActions(facts(invoice: "INV-0001", canEdit: false))
        #expect(plan.actions == [.complete, .recordServices, .viewInvoice, .editVisit, .openClient])
        #expect(plan.needsPro)
        #expect(plan.isGated(.complete))
        #expect(plan.isGated(.recordServices))
        #expect(plan.isGated(.completeAndInvoice))
        #expect(plan.isGated(.invoiceWork))
        #expect(plan.isGated(.editServices))
        #expect(!plan.isGated(.viewInvoice))
        #expect(!plan.isGated(.openClient))
        #expect(!VisitActions(facts()).isGated(.complete))
    }

    // MARK: - Facts from the store

    @Test func billingIsTheVisitsInvoiceThenTheRecords() throws {
        let v = try ServiceLogTests.Visits()
        let visit = v.visit(hoursFromNow: -1)
        // A stale proposalID doesn't count.
        visit.proposalID = UUID().uuidString
        #expect(VisitActions.facts(for: visit, client: v.client, canEdit: true, in: v.context).invoiceNumber == nil)

        let invoice = ServiceLog.newDraftInvoice(for: v.client, items: [], operatorID: "op", now: v.now, in: v.context)
        visit.proposalID = invoice.id.uuidString
        let facts = VisitActions.facts(for: visit, client: v.client, canEdit: true, in: v.context)
        #expect(facts.invoiceNumber == invoice.invoiceNumber)
        #expect(!facts.hasRecord)

        // No visit invoice: the record's.
        let other = v.visit(hoursFromNow: -2)
        let record = try #require(ServiceLog.complete(other, among: try v.all(), in: v.context, now: v.now))
        record.invoiceID = invoice.id.uuidString
        let recordFacts = VisitActions.facts(for: other, client: v.client, canEdit: true, in: v.context)
        #expect(recordFacts.hasRecord)
        #expect(recordFacts.invoiceNumber == invoice.invoiceNumber)
        #expect(recordFacts.recordBilling == .invoiced)
    }

    // MARK: - The Schedule's rows: the same answer for many visits at once

    private func invoiced(_ visits: [ScheduledVisit], in context: ModelContext) -> Set<UUID> {
        ServiceLog.invoicedForRows(visits, in: context)
    }

    /// A store with a visit of each kind.
    private struct Kinds {
        let v: ServiceLogTests.Visits
        let stale, ownInvoice, ownInvoiceAndRecord, recordOnly, quoted, recordStale, neither: ScheduledVisit
        let staleButBilled, quotedButBilled: ScheduledVisit
        var all: [ScheduledVisit] {
            [stale, ownInvoice, ownInvoiceAndRecord, recordOnly, quoted, recordStale, neither, staleButBilled,
             quotedButBilled]
        }

        @MainActor init() throws {
            let v = try ServiceLogTests.Visits()
            self.v = v
            let invoice = ServiceLog.newDraftInvoice(for: v.client, items: [], operatorID: "op", now: v.now, in: v.context)
            let quote = Proposal(operatorID: "op", client: v.client)
            v.context.insert(quote)
            func record(of visit: ScheduledVisit, invoiceID: String) {
                let record = ServiceRecord(operatorID: "op", sourceKey: ServiceLog.visitKey(visit.id), source: .visit)
                record.invoiceID = invoiceID
                v.context.insert(record)
            }
            stale = v.visit(hoursFromNow: 1)
            stale.proposalID = UUID().uuidString
            ownInvoice = v.visit(hoursFromNow: 2)
            ownInvoice.proposalID = invoice.id.uuidString
            ownInvoiceAndRecord = v.visit(hoursFromNow: 3)
            ownInvoiceAndRecord.proposalID = invoice.id.uuidString
            record(of: ownInvoiceAndRecord, invoiceID: "")
            recordOnly = v.visit(hoursFromNow: 4)
            record(of: recordOnly, invoiceID: invoice.id.uuidString)
            quoted = v.visit(hoursFromNow: 5)
            quoted.proposalID = quote.id.uuidString
            recordStale = v.visit(hoursFromNow: 6)
            record(of: recordStale, invoiceID: UUID().uuidString)
            neither = v.visit(hoursFromNow: 7)
            staleButBilled = v.visit(hoursFromNow: 10)
            staleButBilled.proposalID = UUID().uuidString
            record(of: staleButBilled, invoiceID: invoice.id.uuidString)
            quotedButBilled = v.visit(hoursFromNow: 11)
            quotedButBilled.proposalID = quote.id.uuidString
            record(of: quotedButBilled, invoiceID: invoice.id.uuidString)
            try v.context.save()
        }
    }

    @Test func aDeletedDocumentsIDDoesntMarkTheVisitInvoiced() throws {
        let kinds = try Kinds()
        #expect(invoiced([kinds.stale], in: kinds.v.context).isEmpty)
        #expect(invoiced([kinds.recordStale], in: kinds.v.context).isEmpty)
    }

    @Test func theVisitsOwnInvoiceMarksItWithOrWithoutARecord() throws {
        let kinds = try Kinds()
        #expect(invoiced([kinds.ownInvoice], in: kinds.v.context) == [kinds.ownInvoice.id])
        #expect(invoiced([kinds.ownInvoiceAndRecord], in: kinds.v.context) == [kinds.ownInvoiceAndRecord.id])
    }

    @Test func theRecordsInvoiceMarksAVisitWithNoneOfItsOwn() throws {
        let kinds = try Kinds()
        #expect(kinds.recordOnly.proposalID.isEmpty)
        #expect(invoiced([kinds.recordOnly], in: kinds.v.context) == [kinds.recordOnly.id])
    }

    // Its own ID names no invoice, but the work is on one: offering Invoice
    // would bill it twice.
    @Test func theRecordsInvoiceCountsWhateverTheVisitsOwnIDNames() throws {
        let kinds = try Kinds()
        #expect(invoiced([kinds.staleButBilled, kinds.quotedButBilled], in: kinds.v.context)
            == [kinds.staleButBilled.id, kinds.quotedButBilled.id])
    }

    @Test func aQuoteIsntAnInvoice() throws {
        let kinds = try Kinds()
        #expect(invoiced([kinds.quoted], in: kinds.v.context).isEmpty)
    }

    @Test func oneVisitsInvoiceDoesntMarkAnother() throws {
        let kinds = try Kinds()
        #expect(invoiced([kinds.neither], in: kinds.v.context).isEmpty)
        #expect(invoiced(kinds.all, in: kinds.v.context)
            == [kinds.ownInvoice.id, kinds.ownInvoiceAndRecord.id, kinds.recordOnly.id,
                kinds.staleButBilled.id, kinds.quotedButBilled.id])
    }

    // Two devices each made the visit's record: the oldest decides, as
    // ServiceLog.record(forKey:in:) does, whichever way round they are.
    @Test func ofTwoRecordsTheOldestDecides() throws {
        let kinds = try Kinds()
        let context = kinds.v.context
        let invoiceID = kinds.ownInvoice.proposalID
        func twoRecords(of visit: ScheduledVisit, oldest: String, newest: String) {
            for (invoice, age) in [(newest, 0.0), (oldest, 60.0)] {
                let record = ServiceRecord(operatorID: "op", sourceKey: ServiceLog.visitKey(visit.id), source: .visit)
                record.invoiceID = invoice
                record.createdAt = kinds.v.now.addingTimeInterval(-age)
                context.insert(record)
            }
        }
        let oldestBilled = kinds.v.visit(hoursFromNow: 8)
        twoRecords(of: oldestBilled, oldest: invoiceID, newest: "")
        let newestBilled = kinds.v.visit(hoursFromNow: 9)
        twoRecords(of: newestBilled, oldest: "", newest: invoiceID)
        try context.save()
        #expect(invoiced([oldestBilled, newestBilled], in: context) == [oldestBilled.id])
        for visit in [oldestBilled, newestBilled] { try expectSheetAgrees(visit, kinds) }
    }

    // Criterion: the row and the sheet, over every kind in one store.
    @Test func theRowsAgreeWithTheSheet() throws {
        let kinds = try Kinds()
        for visit in kinds.all { try expectSheetAgrees(visit, kinds) }
    }

    private func expectSheetAgrees(_ visit: ScheduledVisit, _ kinds: Kinds) throws {
        let all = try kinds.v.all()
        let sheet = VisitActions.facts(for: visit, client: kinds.v.client, canEdit: true, in: kinds.v.context)
        #expect(invoiced(all, in: kinds.v.context).contains(visit.id) == (sheet.invoiceNumber != nil))
    }
}

extension ServiceLog {
    /// What the Schedule works out for its rows, from the store.
    @MainActor
    static func invoicedForRows(_ visits: [ScheduledVisit], in context: ModelContext) -> Set<UUID> {
        invoicedVisitIDs(visits, invoiceIDs: invoiceIDs(in: context), records: visitRecords(of: visits, in: context))
    }

    /// Whether the Schedule's row says Invoiced, and so offers no Invoice swipe.
    @MainActor
    static func showsInvoiced(_ visit: ScheduledVisit, in context: ModelContext) -> Bool {
        !invoicedForRows([visit], in: context).isEmpty
    }
}
