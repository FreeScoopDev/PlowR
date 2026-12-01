//
//  InvoiceDateTests.swift
//  PlowRTests
//

import Foundation
import PDFKit
import SwiftData
import Testing
import UIKit
@testable import PlowR

/// An invoice's own date (InvoiceDates): set when it's made, moved to the
/// send day unless set by hand, printed and exported. Also the Tax ID on
/// invoices, and the "NOTES" heading that never stays alone at a page bottom.
@MainActor
struct InvoiceDateTests {
    typealias Harness = ActiveRouteStoreTests.Harness
    private let day: TimeInterval = 86_400
    /// 2026-09-25, midday.
    private let made = Date(timeIntervalSinceReferenceDate: 812_030_400)

    private func draftInvoice(_ h: Harness, number: String = "INV-0001") -> Proposal {
        let invoice = Proposal(operatorID: "op", client: h.client)
        invoice.invoiceNumber = number
        invoice.createdAt = made
        h.context.insert(invoice)
        return invoice
    }

    // MARK: The one rule

    @Test func theDateOfAnInvoiceAndAProposal() {
        let created = made
        let sent = made.addingTimeInterval(3 * day)
        let chosen = made.addingTimeInterval(5 * day)
        // No date of its own, never sent: the day it was made.
        let unsent = InvoiceDates.date(isInvoice: true, invoiceDate: nil, sentAt: nil, createdAt: created)
        #expect(unsent == created)
        // No date of its own, sent (an invoice from before): the send day.
        let old = InvoiceDates.date(isInvoice: true, invoiceDate: nil, sentAt: sent, createdAt: created)
        #expect(old == sent)
        // Its own date wins.
        let own = InvoiceDates.date(isInvoice: true, invoiceDate: chosen, sentAt: sent, createdAt: created)
        #expect(own == chosen)
        // A proposal: the day it was made, whatever else is set.
        let proposal = InvoiceDates.date(isInvoice: false, invoiceDate: chosen, sentAt: sent, createdAt: created)
        #expect(proposal == created)
    }

    // MARK: Made today

    @Test func everyWayAnInvoiceIsMadeDatesItNow() throws {
        let h = try Harness(stopCount: 0)
        let now = made.addingTimeInterval(10 * day)
        // Record Services, Bill Unbilled Work, contract payments.
        let drafted = ServiceLog.newDraftInvoice(for: h.client, items: [], operatorID: "op", now: now, in: h.context)
        #expect(drafted.invoiceDate == now)
        #expect(drafted.invoiceDateSetByHand == false)
        // Convert to Invoice: the conversion day, not the day it was made.
        let proposal = Proposal(operatorID: "op", client: h.client)
        proposal.createdAt = made
        h.context.insert(proposal)
        #expect(InvoiceRecords.convertToInvoice(proposal, now: now, in: h.context))
        #expect(proposal.invoiceDate == now)
        #expect(proposal.invoiceDateSetByHand == false)
        // Revise: the revision is dated the day it's made.
        let original = draftInvoice(h, number: "INV-0009")
        original.invoiceDate = made
        original.invoiceSentAt = made
        let revised = now.addingTimeInterval(day)
        let revision = ServiceLog.revise(original, client: h.client, now: revised, in: h.context)
        #expect(revision.invoiceDate == revised)
        #expect(revision.invoiceDateSetByHand == false)
        #expect(original.invoiceDate == made)       // the original keeps its own
        // The builder's (and any other) new invoice: dateNew.
        let built = draftInvoice(h, number: "INV-0010")
        built.invoiceDateSetByHand = true
        InvoiceDates.dateNew(built, now: now)
        #expect(built.invoiceDate == now)
        #expect(built.invoiceDateSetByHand == false)
    }

    // MARK: Sending

    @Test func sendingADraftMovesItsDefaultDateToTheSendDay() throws {
        let h = try Harness(stopCount: 0)
        let invoice = draftInvoice(h)
        invoice.invoiceDate = made
        let sent = made.addingTimeInterval(3 * day)
        DocumentSent.markSent(invoice, in: h.context, now: sent)
        #expect(invoice.invoiceDate == sent)
        #expect(invoice.createdAt == made)          // createdAt is never touched
    }

    @Test func aDateSetByHandIsKeptWhenSent() throws {
        let h = try Harness(stopCount: 0)
        let invoice = draftInvoice(h)
        let chosen = made.addingTimeInterval(-2 * day)
        invoice.invoiceDate = chosen
        invoice.invoiceDateSetByHand = true
        DocumentSent.markSent(invoice, in: h.context, now: made.addingTimeInterval(3 * day))
        #expect(invoice.invoiceDate == chosen)
    }

    @Test func resendingASentInvoiceNeverMovesItsDate() throws {
        let h = try Harness(stopCount: 0)
        let invoice = draftInvoice(h)
        invoice.invoiceDate = made
        DocumentSent.markSent(invoice, in: h.context, now: made)
        DocumentSent.markSent(invoice, in: h.context, now: made.addingTimeInterval(9 * day))
        #expect(invoice.invoiceDate == made)
        let old = draftInvoice(h, number: "INV-0002")
        old.invoiceSentAt = made
        DocumentSent.markSent(old, in: h.context, now: made.addingTimeInterval(9 * day))
        // An old sent invoice (no date of its own) keeps the date it showed.
        #expect(InvoiceDates.date(of: old) == made)
    }

    @Test func sharingToTheClientDatesADraftTheSendDay() throws {
        let h = try Harness(stopCount: 0)
        let invoice = draftInvoice(h)
        invoice.invoiceDate = made
        let sent = made.addingTimeInterval(4 * day)
        DocumentSent.shared(invoice, toClient: true, in: h.context, now: sent)
        #expect(invoice.invoiceDate == sent)
    }

    // MARK: Share preparation

    @Test func preparingToShareDatesAnUnsentDefaultToday() throws {
        let h = try Harness(stopCount: 0)
        let today = made.addingTimeInterval(6 * day)
        let draft = draftInvoice(h)
        draft.invoiceDate = made
        #expect(InvoiceDates.prepareToShare(draft, now: today))
        #expect(draft.invoiceDate == today)
        #expect(draft.invoiceDateSetByHand == false)     // still a default: sending moves it again
        // Already today: nothing to change, no new PDF needed.
        #expect(!InvoiceDates.prepareToShare(draft, now: today.addingTimeInterval(60)))
        // An old draft with no date of its own gets today.
        let old = draftInvoice(h, number: "INV-0002")
        #expect(InvoiceDates.prepareToShare(old, now: today))
        #expect(old.invoiceDate == today)
    }

    @Test func preparingToShareLeavesEverythingElse() throws {
        let h = try Harness(stopCount: 0)
        let today = made.addingTimeInterval(6 * day)
        let byHand = draftInvoice(h)
        byHand.invoiceDate = made
        byHand.invoiceDateSetByHand = true
        #expect(!InvoiceDates.prepareToShare(byHand, now: today))
        #expect(byHand.invoiceDate == made)
        let sent = draftInvoice(h, number: "INV-0002")
        sent.invoiceDate = made
        sent.invoiceSentAt = made
        #expect(!InvoiceDates.prepareToShare(sent, now: today))
        #expect(sent.invoiceDate == made)
        let void = draftInvoice(h, number: "INV-0003")
        void.invoiceDate = made
        void.voidedAt = made
        #expect(!InvoiceDates.prepareToShare(void, now: today))
        #expect(void.invoiceDate == made)
        let proposal = Proposal(operatorID: "op", client: h.client)
        h.context.insert(proposal)
        #expect(!InvoiceDates.prepareToShare(proposal, now: today))
        #expect(proposal.invoiceDate == nil)
    }

    // MARK: The Edit screen

    @Test func theEditScreenSavesOnlyAChangedDateAndMarksItByHand() throws {
        let h = try Harness(stopCount: 0)
        let invoice = draftInvoice(h)
        invoice.invoiceDate = made
        invoice.invoiceDueDate = made.addingTimeInterval(30 * day)
        // Opened and closed: nothing saved, still a default.
        let untouched = DocumentEdits(editing: invoice, termsDays: 30)
        untouched.apply(to: invoice)
        #expect(invoice.invoiceDate == made)
        #expect(invoice.invoiceDateSetByHand == false)
        // Changed: saved, and set by hand.
        var edits = DocumentEdits(editing: invoice, termsDays: 30)
        let chosen = made.addingTimeInterval(-3 * day)
        edits.invoiceDate = chosen
        edits.apply(to: invoice)
        #expect(invoice.invoiceDate == chosen)
        #expect(invoice.invoiceDateSetByHand == true)
    }

    @Test func anOldDraftShowsItsDayMadeAndKeepsNilUntilChanged() throws {
        let h = try Harness(stopCount: 0)
        let invoice = draftInvoice(h)
        let edits = DocumentEdits(editing: invoice, termsDays: 30)
        #expect(edits.invoiceDate == made)
        edits.apply(to: invoice)
        #expect(invoice.invoiceDate == nil)
    }

    @Test func aSentInvoicesDateIsNeverSavedFromTheEditScreen() throws {
        let h = try Harness(stopCount: 0)
        let invoice = draftInvoice(h)
        invoice.invoiceDate = made
        invoice.invoiceSentAt = made
        var edits = DocumentEdits(editing: invoice, termsDays: 30)
        edits.invoiceDate = made.addingTimeInterval(5 * day)
        edits.apply(to: invoice)
        #expect(invoice.invoiceDate == made)
        #expect(invoice.invoiceDateSetByHand == false)
    }

    @Test func theScreenSaysWhenTheDueDateIsBeforeTheInvoiceDate() {
        var edits = DocumentEdits(discount: 0, taxRate: 0, dueDate: made.addingTimeInterval(10 * day), now: made,
                                  invoiceDate: made)
        #expect(!edits.dueBeforeInvoiceDate())
        edits.invoiceDate = made.addingTimeInterval(11 * day)
        #expect(edits.dueBeforeInvoiceDate())
        // The same day isn't before.
        edits.invoiceDate = made.addingTimeInterval(10 * day)
        #expect(!edits.dueBeforeInvoiceDate())
    }

    // MARK: The PDF

    private func pdfText(_ proposal: Proposal, profile: BusinessProfile? = nil, isInvoice: Bool) throws -> String {
        let data = PDFGenerator.generate(proposal: proposal, profile: profile, forceIsInvoice: isInvoice,
                                         madeWithPlowR: false)
        let document = try #require(PDFDocument(data: data))
        return document.string ?? ""
    }

    private func short(_ date: Date) -> String {
        let fmt = DateFormatter(); fmt.dateStyle = .short
        return fmt.string(from: date)
    }

    @Test func thePDFPrintsTheInvoiceDateAndCountsTermsFromIt() throws {
        let h = try Harness(stopCount: 0)
        let invoice = draftInvoice(h)
        let dated = made.addingTimeInterval(20 * day)
        invoice.invoiceDate = dated
        invoice.invoiceDueDate = InvoiceTerms.dueDate(from: dated, days: 30)
        let text = try pdfText(invoice, isInvoice: true)
        #expect(text.contains(short(dated)))
        #expect(!text.contains(short(made)))
        // Net 30 from the invoice date; from the day made it would be 50
        // days, which states no terms.
        #expect(text.contains("Net 30"))
        let header = PDFGenerator.headerDate(of: invoice, isInvoice: true)
        #expect(header == dated)
    }

    @Test func aProposalPrintsTheDayItWasMade() throws {
        let h = try Harness(stopCount: 0)
        let proposal = Proposal(operatorID: "op", client: h.client)
        proposal.createdAt = made
        proposal.invoiceDate = made.addingTimeInterval(20 * day)    // never set on one; ignored if it were
        h.context.insert(proposal)
        let text = try pdfText(proposal, isInvoice: false)
        #expect(text.contains(short(made)))
        let header = PDFGenerator.headerDate(of: proposal, isInvoice: false)
        #expect(header == made)
    }

    // MARK: Tax ID

    @Test func theTaxIDPrintsOnInvoicesOnly() throws {
        let h = try Harness(stopCount: 0)
        let profile = BusinessProfile(operatorID: "op")
        profile.companyName = "Green Acres"
        profile.taxNumber = "12-3456789"
        h.context.insert(profile)
        let invoice = draftInvoice(h)
        let invoiceText = try pdfText(invoice, profile: profile, isInvoice: true)
        #expect(invoiceText.contains("Tax ID: 12-3456789"))
        // A void (or paid) invoice too.
        invoice.voidedAt = made
        let voidText = try pdfText(invoice, profile: profile, isInvoice: true)
        #expect(voidText.contains("Tax ID: 12-3456789"))
        let proposal = Proposal(operatorID: "op", client: h.client)
        h.context.insert(proposal)
        let proposalText = try pdfText(proposal, profile: profile, isInvoice: false)
        #expect(!proposalText.contains("12-3456789"))
        // Empty prints nothing.
        profile.taxNumber = "  "
        let line = PDFGenerator.taxIDLine(profile: profile, isInvoice: true)
        #expect(line == nil)
        let emptyText = try pdfText(invoice, profile: profile, isInvoice: true)
        #expect(!emptyText.contains("Tax ID"))
    }

    @Test func duplicateProfilesKeepATaxNumber() {
        let keep = BusinessProfile(operatorID: "op")
        let other = BusinessProfile(operatorID: "op")
        other.taxNumber = "98-7654321"
        BusinessProfiles.fill(keep, from: other)
        #expect(keep.taxNumber == "98-7654321")
        let own = BusinessProfile(operatorID: "op")
        own.taxNumber = "11-1111111"
        BusinessProfiles.fill(own, from: other)
        #expect(own.taxNumber == "11-1111111")
    }

    // MARK: Notes heading

    // A note longer than a page (so it isn't moved whole) whose first word
    // is longer than a line, starting low on a page: nothing of it fits
    // under the heading, so the heading goes over with it.
    @Test func theNotesHeadingIsNeverLeftAloneAtAPageBottom() throws {
        let word = String(repeating: "q", count: 240)
        let rest = (1...70).map { "Note line \($0): the crew clears the front walk and salts the steps." }
        let notes = ([word] + rest).joined(separator: "\n")
        var moved = 0
        for count in 1...30 {
            let invoice = Proposal(operatorID: "op", client: Client(name: "Dana Smith", phone: "", address: "",
                                                                   operatorID: "op"))
            invoice.invoiceNumber = "INV-0042"
            invoice.notes = notes
            invoice.lineItems = (1...count).map {
                ProposalLineItem(serviceName: "Row \($0)", zoneLabel: "Property", quantity: 1, unitType: "flat",
                                 unitPrice: 10, sortOrder: $0)
            }
            let data = PDFGenerator.generate(proposal: invoice, profile: nil, forceIsInvoice: true, madeWithPlowR: false)
            let document = try #require(PDFDocument(data: data))
            let heading = try #require(document.findString("NOTES", withOptions: []).first?.pages.first)
            let note = try #require(document.findString("qqqqqqqqqq", withOptions: []).first?.pages.first)
            #expect(document.index(for: heading) == document.index(for: note), "\(count) rows")
            let total = try #require(document.findString("TOTAL DUE", withOptions: []).first?.pages.first)
            if document.index(for: heading) > document.index(for: total) { moved += 1 }
        }
        // Some row count put the note on the next page (so the case was met).
        #expect(moved > 0)
    }

    @Test func notesStartNextPageOnlyWhenNothingFits() {
        let font = UIFont.systemFont(ofSize: 10.5)
        let word = String(repeating: "q", count: 240)
        let low = PDFGenerator.notesStartNextPage(word + " end", y: 650, contentW: 504, font: font,
                                                  pageBottom: 698, pageTop: 64)
        #expect(low)
        let high = PDFGenerator.notesStartNextPage(word + " end", y: 300, contentW: 504, font: font,
                                                   pageBottom: 698, pageTop: 64)
        #expect(!high)
        let plain = PDFGenerator.notesStartNextPage("Gate code 1234.", y: 650, contentW: 504, font: font,
                                                    pageBottom: 698, pageTop: 64)
        #expect(!plain)
    }

    // MARK: The export

    @Test func theInvoicesExportHasTheDateAndTheVoid() throws {
        let h = try Harness(stopCount: 0)
        let invoice = draftInvoice(h, number: "INV-0007")
        let dated = made.addingTimeInterval(2 * day)
        invoice.invoiceDate = dated
        invoice.invoiceSentAt = made.addingTimeInterval(3 * day)
        invoice.voidedAt = made.addingTimeInterval(9 * day)
        invoice.voidNote = "=HYPERLINK(\"x\")"
        let old = draftInvoice(h, number: "INV-0008")
        old.invoiceSentAt = made.addingTimeInterval(4 * day)        // no date of its own
        let csv = CSVExport.invoices([invoice, old], operatorID: "op")
        #expect(csv.hasPrefix("\u{FEFF}"))
        let lines = csv.dropFirst().components(separatedBy: "\r\n").filter { !$0.isEmpty }
        let header = "Invoice,Client,Status,Invoice Date,Created,Sent,Due,Paid,Voided,Void Reason,Subtotal,Discount,"
            + "Tax Rate %,Tax,Total,Amount Paid,Balance Due,Revision Of"
        #expect(lines.first == header)
        let row = try #require(lines.first { $0.hasPrefix("INV-0007,") })
        let expected = "INV-0007,Client 0,Void,\(day(dated)),\(day(made)),\(day(made.addingTimeInterval(3 * day))),,,"
            + "\(day(made.addingTimeInterval(9 * day))),\"'=HYPERLINK(\"\"x\"\")\",0.00,"
        #expect(row.hasPrefix(expected))
        // An invoice from before reads as its send day.
        let oldRow = try #require(lines.first { $0.hasPrefix("INV-0008,") })
        let sentDay = day(made.addingTimeInterval(4 * day))
        #expect(oldRow.contains(",\(sentDay),\(day(made)),\(sentDay),"))
    }

    private func day(_ date: Date) -> String {
        let c = Calendar.current.dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", c.year ?? 0, c.month ?? 0, c.day ?? 0)
    }
}

/// A signed contract keeps a copy of its services' names, so deleting a
/// service from the catalog doesn't take them off its page, PDF and export.
@MainActor
struct ContractServiceNamesTests {
    typealias Harness = ActiveRouteStoreTests.Harness

    private func setUp(_ h: Harness) -> (contract: Contract, mow: ServiceItem, trim: ServiceItem) {
        let trim = ServiceItem(name: "Trim", category: "lawn", unitType: "flat", pricePerUnit: 20,
                               operatorID: "op", sortOrder: 2)
        let mow = ServiceItem(name: "Mow", category: "lawn", unitType: "flat", pricePerUnit: 40,
                              operatorID: "op", sortOrder: 1)
        h.context.insert(trim)
        h.context.insert(mow)
        let contract = Contract(name: "Season", startDate: h.clock, endDate: h.clock.addingTimeInterval(86_400 * 90),
                                operatorID: "op")
        contract.serviceIDs = [trim.id.uuidString, mow.id.uuidString]
        contract.price = 900
        h.context.insert(contract)
        return (contract, mow, trim)
    }

    @Test func signingWritesTheNamesInCatalogOrder() throws {
        let h = try Harness(stopCount: 0)
        let (contract, _, _) = setUp(h)
        #expect(contract.serviceNames.isEmpty)
        Contracts.sign(contract, in: h.context, now: h.clock)
        #expect(contract.serviceNames == ["Mow", "Trim"])
    }

    @Test func aSignedContractShowsItsNamesAfterAServiceIsDeleted() throws {
        let h = try Harness(stopCount: 0)
        let (contract, mow, trim) = setUp(h)
        Contracts.sign(contract, in: h.context, now: h.clock)
        h.context.delete(mow)
        try h.context.save()
        let catalog: [ServiceItem] = [trim]
        let names = Contracts.serviceNames(of: contract, catalog: catalog)
        #expect(names == ["Mow", "Trim"])
        let sections = ContractPDF.sections(of: contract, client: nil, catalog: catalog, defaultTaxRate: nil)
        let covered = try #require(sections.first { $0.heading == "Services Covered" })
        #expect(covered.lines == ["Mow", "Trim"])
        let csv = CSVExport.contracts([contract], operatorID: "op", catalog: catalog, now: h.clock)
        #expect(csv.contains(",Mow; Trim,"))
        // Coverage still goes by ID.
        #expect(contract.serviceIDs.contains(mow.id.uuidString))
    }

    @Test func aDraftReadsTheCatalog() throws {
        let h = try Harness(stopCount: 0)
        let (contract, _, trim) = setUp(h)
        contract.serviceNames = ["Stale"]                 // never on a draft; ignored if it were
        let names = Contracts.serviceNames(of: contract, catalog: [trim])
        #expect(names == ["Trim"])
    }

    @Test func theUpkeepFillsOnlyEmptyCopies() throws {
        let h = try Harness(stopCount: 0)
        let (old, mow, trim) = setUp(h)
        old.signedAt = h.clock                            // signed before names were kept
        let kept = Contract(name: "Kept", startDate: h.clock, endDate: h.clock, operatorID: "op")
        kept.serviceIDs = [mow.id.uuidString]
        kept.signedAt = h.clock
        kept.serviceNames = ["Mowing (old name)"]
        h.context.insert(kept)
        let draft = Contract(name: "Draft", startDate: h.clock, endDate: h.clock, operatorID: "op")
        draft.serviceIDs = [trim.id.uuidString]
        h.context.insert(draft)
        // A service gone before the upgrade can't be recovered: the rest are kept.
        h.context.delete(trim)
        try h.context.save()
        Contracts.keepServiceNames(in: h.context)
        #expect(old.serviceNames == ["Mow"])
        #expect(kept.serviceNames == ["Mowing (old name)"])
        #expect(draft.serviceNames.isEmpty)
        #expect(!h.context.hasChanges)                    // saved
        // Nothing left to fill: nothing changes.
        Contracts.keepServiceNames(in: h.context)
        #expect(!h.context.hasChanges)
    }
}
