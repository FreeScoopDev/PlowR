//
//  BillingEdgesTests.swift
//  PlowRTests
//

import Foundation
import SwiftData
import Testing
@testable import PlowR

/// Where money was billed wrong or never billed at the edges: a service
/// deleted from the catalog, a client discount gone stale on Edit, line
/// amounts that couldn't be read, jobs with nothing recorded, the bulk
/// button's total, and phone numbers in the CSV.
@MainActor
struct BillingEdgesTests {
    typealias Harness = ActiveRouteStoreTests.Harness

    // MARK: What uses a service

    @Test func aServicesUsageIsCountedByKind() throws {
        let h = try Harness(stopCount: 2)
        let plow = "plow-id"
        let now = h.clock
        // Signed and in force: counts. A draft, an ended and another
        // business's contract don't.
        func contract(signed: Bool, ending end: Date, operatorID: String = "op") -> Contract {
            let contract = Contract(name: "Winter", startDate: now.addingTimeInterval(-86_400 * 30), endDate: end,
                                    operatorID: operatorID)
            contract.serviceIDs = [plow, "other"]
            if signed { contract.signedAt = contract.startDate }
            h.context.insert(contract)
            return contract
        }
        let inForce = contract(signed: true, ending: now.addingTimeInterval(86_400 * 60))
        let draft = contract(signed: false, ending: now.addingTimeInterval(86_400 * 60))
        let ended = contract(signed: true, ending: now.addingTimeInterval(-86_400 * 2))
        let theirs = contract(signed: true, ending: now.addingTimeInterval(86_400 * 60), operatorID: "someone-else")
        let contracts = [inForce, draft, ended, theirs]
        // One client by their own usual services, one by a property's.
        h.client.expectedServiceIDs = [plow]
        let second = Client(name: "Lot Owner", phone: "", address: "", operatorID: "op")
        h.context.insert(second)
        let lot = Property(label: "North lot", address: "", operatorID: "op")
        lot.expectedServiceIDs = [plow]
        h.context.insert(lot)
        lot.client = second
        let unrelated = Client(name: "Nobody", phone: "", address: "", operatorID: "op")
        h.context.insert(unrelated)
        // A stop with its own list counts; one following its client doesn't.
        let stops = try h.context.fetch(FetchDescriptor<RouteStop>())
        #expect(stops.count == 2)
        stops[0].hasOwnServices = true
        stops[0].expectedServiceIDs = [plow]
        stops[1].expectedServiceIDs = [plow]
        // A coming visit counts; a past one and a done one don't.
        func visit(_ offset: Double, _ status: VisitStatus = .scheduled) -> ScheduledVisit {
            let visit = ScheduledVisit(operatorID: "op", clientID: h.client.id.uuidString, clientName: "C",
                                       clientAddress: "", scheduledDate: now.addingTimeInterval(offset))
            visit.expectedServiceIDs = [plow]
            visit.status = status
            h.context.insert(visit)
            return visit
        }
        let visits = [visit(86_400), visit(-86_400 * 3), visit(86_400 * 2, .completed)]
        let clients = try h.context.fetch(FetchDescriptor<Client>())
        let counts = ServiceUsage.counts(of: [plow], operatorID: "op", contracts: contracts, clients: clients,
                                         stops: stops, visits: visits, now: now)
        #expect(counts == ServiceUsage.Counts(contracts: 1, clients: 2, stops: 1, visits: 1))
        let unused = ServiceUsage.counts(of: ["unused"], operatorID: "op", contracts: contracts, clients: clients,
                                         stops: stops, visits: visits, now: now)
        #expect(unused.isUnused)
    }

    @Test func theDeleteWarningSaysWhatUsesIt() {
        let both = ServiceUsage.Counts(contracts: 3, clients: 12)
        #expect(ServiceUsage.warning(both)
                == "Used by 3 signed contracts and 12 clients. New jobs for those contracts won't count as covered.")
        let all = ServiceUsage.Counts(contracts: 1, clients: 1, stops: 2, visits: 4)
        #expect(ServiceUsage.warning(all)
                == "Used by 1 signed contract, 1 client, 2 route stops and 4 coming visits. New jobs for that contract won't count as covered.")
        #expect(ServiceUsage.warning(ServiceUsage.Counts(visits: 1)) == "Used by 1 coming visit.")
        #expect(ServiceUsage.warning(ServiceUsage.Counts()).isEmpty)
    }

    // MARK: A client discount on Edit

    private func document(_ h: Harness, lines amounts: [Double], discount: Double, percent: Double) -> Proposal {
        h.client.defaultDiscountPercent = percent
        let doc = Proposal(operatorID: "op", client: h.client)
        doc.invoiceNumber = "INV-0001"
        doc.discountAmount = discount
        doc.lineItems = amounts.enumerated().map { index, amount in
            let line = ProposalLineItem(serviceName: "Line \(index)", zoneLabel: "", quantity: 1, unitType: "flat",
                                        unitPrice: amount, sortOrder: index)
            h.context.insert(line)
            return line
        }
        h.context.insert(doc)
        return doc
    }

    private func lineID(_ doc: Proposal, _ index: Int) -> String {
        doc.sortedLineItems[index].id.uuidString
    }

    // 10% of $400 is $40; raised to $600, the discount follows to $60.
    @Test func aMatchingClientDiscountFollowsTheLines() throws {
        let h = try Harness(stopCount: 0)
        let doc = document(h, lines: [300, 100], discount: 40, percent: 10)
        var edits = DocumentEdits(editing: doc, termsDays: 30, client: h.client)
        #expect(edits.followedPercent == 10 && edits.followsLines)
        edits.lineTexts[lineID(doc, 0)] = "500"
        #expect(edits.discount(of: doc) == 60)
        #expect(edits.total(of: doc) == 540)                                       // the Total row follows while typing
        edits.apply(to: doc)
        #expect(doc.sortedLineItems[0].lineTotal == 500)
        #expect(doc.discountAmount == 60)
    }

    // To the cent: 10% of $333.35 is $33.34 (rounded as the app rounds).
    @Test func theMatchIsToTheCent() throws {
        let h = try Harness(stopCount: 0)
        let matching = document(h, lines: [333.35], discount: 33.34, percent: 10)
        #expect(DocumentEdits(editing: matching, termsDays: 30, client: h.client).followedPercent == 10)
        let offByACent = document(h, lines: [333.35], discount: 33.33, percent: 10)
        var edits = DocumentEdits(editing: offByACent, termsDays: 30, client: h.client)
        #expect(edits.followedPercent == nil)
        edits.lineTexts[lineID(offByACent, 0)] = "500"
        edits.apply(to: offByACent)
        #expect(offByACent.discountAmount == 33.33)
    }

    // A discount the user typed is theirs, even typed back to what it was.
    @Test func aTypedDiscountIsNeverTouched() throws {
        let h = try Harness(stopCount: 0)
        let doc = document(h, lines: [400], discount: 40, percent: 10)
        var edits = DocumentEdits(editing: doc, termsDays: 30, client: h.client)
        edits.discountTyped = true
        edits.lineTexts[lineID(doc, 0)] = "600"
        edits.apply(to: doc)
        #expect(doc.sortedLineItems[0].lineTotal == 600)
        #expect(doc.discountAmount == 40)
        var other = DocumentEdits(editing: doc, termsDays: 30, client: h.client)
        other.discountText = "25"
        other.apply(to: doc)
        #expect(doc.discountAmount == 25)
    }

    // A discount that wasn't the client's percent to begin with stays.
    @Test func aDiscountThatDidntMatchStays() throws {
        let h = try Harness(stopCount: 0)
        let doc = document(h, lines: [400], discount: 15, percent: 10)
        var edits = DocumentEdits(editing: doc, termsDays: 30, client: h.client)
        edits.lineTexts[lineID(doc, 0)] = "600"
        edits.apply(to: doc)
        #expect(doc.discountAmount == 15)
        let noPercent = document(h, lines: [400], discount: 40, percent: 0)
        #expect(DocumentEdits(editing: noPercent, termsDays: 30, client: h.client).followedPercent == nil)
    }

    // Opened and closed, a following discount isn't rewritten.
    @Test func openingAndClosingLeavesAFollowingDiscountAsItWas() throws {
        let h = try Harness(stopCount: 0)
        let doc = document(h, lines: [333.35], discount: 33.34, percent: 10)
        DocumentEdits(editing: doc, termsDays: 30, client: h.client).apply(to: doc)
        #expect(doc.discountAmount == 33.34)
        #expect(doc.sortedLineItems[0].lineTotal == 333.35)
    }

    // MARK: Edit's line amounts

    @Test func anUnreadableLineAmountIsSaidAndNotSaved() throws {
        let h = try Harness(stopCount: 0)
        let doc = document(h, lines: [100], discount: 0, percent: 0)
        var edits = DocumentEdits(editing: doc, termsDays: 30, client: h.client)
        #expect(edits.lineTexts[lineID(doc, 0)] == "100.00")
        edits.lineTexts[lineID(doc, 0)] = "12O"
        #expect(edits.lineUnreadable(lineID(doc, 0)))
        #expect(edits.unreadableFields == ["Amount"])
        #expect(edits.total(of: doc) == 100)
        edits.apply(to: doc)
        #expect(doc.sortedLineItems[0].lineTotal == 100)
        // Typed and saved straight away: saved.
        edits.lineTexts[lineID(doc, 0)] = "125.5"
        #expect(edits.unreadableFields.isEmpty)
        edits.apply(to: doc)
        #expect(doc.sortedLineItems[0].lineTotal == 125.5)
        // Emptied: $0, as the Discount field reads empty (it shows "0.00").
        var emptied = DocumentEdits(editing: doc, termsDays: 30, client: h.client)
        emptied.lineTexts[lineID(doc, 0)] = ""
        emptied.apply(to: doc)
        #expect(doc.sortedLineItems[0].lineTotal == 0)
    }

    // A $150 line cleared to comp it: $0 on the Total row while typing, and saved.
    @Test func anEmptiedLineAmountIsZeroOnScreenAndSaved() throws {
        let h = try Harness(stopCount: 0)
        let doc = document(h, lines: [150, 50], discount: 0, percent: 0)
        var edits = DocumentEdits(editing: doc, termsDays: 30, client: h.client)
        edits.lineTexts[lineID(doc, 0)] = "  "
        #expect(edits.unreadableFields.isEmpty)
        #expect(edits.typedLineAmount(lineID(doc, 0)) == 0)
        #expect(edits.subtotal(of: doc) == 50)
        let onScreen = edits.total(of: doc)
        #expect(onScreen == 50)
        edits.apply(to: doc)
        #expect(doc.sortedLineItems[0].lineTotal == 0)
        #expect(doc.subtotal == 50)
        #expect(doc.total == onScreen)
    }

    // MARK: Bill Unbilled Work

    private func job(_ h: Harness, lines: [ServiceRecord.Line]) -> ServiceRecord {
        let record = ServiceRecord(operatorID: "op", sourceKey: "manual:\(UUID().uuidString)", source: .manual)
        record.clientID = h.client.id.uuidString
        record.performedAt = h.clock
        record.lines = lines
        h.context.insert(record)
        return record
    }

    @Test func jobsWithNoServicesAreCountedNotBilled() throws {
        let h = try Harness(stopCount: 0)
        let empty = job(h, lines: [])
        _ = job(h, lines: [.init(serviceID: "mow", name: "Mowing", unitType: "flat", price: 45)])
        let notCharged = job(h, lines: [])
        notCharged.isBillable = false
        let before = job(h, lines: [])
        before.source = .beforeLog
        let needs = WorkBilling.jobsNeedingServices(in: nil, operatorID: "op", in: h.context)
        #expect(needs.map(\.id) == [empty.id])
        let works = WorkBilling.unbilledWork(in: nil, operatorID: "op", in: h.context)
        #expect(works.first?.records.count == 1)
        // Outside the period: not listed.
        let lastYear = h.clock.addingTimeInterval(-86_400 * 400)
        let range = lastYear..<lastYear.addingTimeInterval(86_400)
        #expect(WorkBilling.jobsNeedingServices(in: range, operatorID: "op", in: h.context).isEmpty)
    }

    @Test func theBulkButtonSaysBeforeTaxWhenAnyInvoiceIsTaxed() throws {
        let h = try Harness(stopCount: 0)
        _ = job(h, lines: [.init(serviceID: "mow", name: "Mowing", unitType: "flat", price: 1_200)])
        let works = WorkBilling.unbilledWork(in: nil, operatorID: "op", in: h.context)
        #expect(WorkBilling.chargesTax(works, defaultTaxRate: 8.25))
        #expect(!WorkBilling.chargesTax(works, defaultTaxRate: nil))
        h.client.taxExempt = true
        #expect(!WorkBilling.chargesTax(works, defaultTaxRate: 8.25))
        let taxed = WorkBilling.createTitle(count: 5, total: 1_200, beforeTax: true)
        #expect(taxed == "Create 5 Draft Invoices · \(Money.text(1_200)) before tax")
        let untaxed = WorkBilling.createTitle(count: 1, total: 1_200, beforeTax: false)
        #expect(untaxed == "Create 1 Draft Invoice · \(Money.text(1_200))")
    }

    // MARK: Phone numbers in the CSV

    @Test func aPhoneNumberIsntGuardedButAFormulaIs() {
        #expect(CSVExport.render(.text("+1 (603) 555-0100")) == "+1 (603) 555-0100")
        #expect(CSVExport.render(.text("+44 20.7946.0958")) == "+44 20.7946.0958")
        #expect(CSVExport.render(.text("+1+1")) == "'+1+1")
        #expect(CSVExport.render(.text("+1 603 555 0100+1")) == "'+1 603 555 0100+1")
        #expect(CSVExport.render(.text("+1 555")) == "'+1 555")                     // too short to be a phone
        #expect(CSVExport.render(.text("+SUM(1,2)")) == "\"'+SUM(1,2)\"")
        #expect(CSVExport.render(.text("=1+1")) == "'=1+1")
        #expect(CSVExport.render(.text("-1 603 555 0100")) == "'-1 603 555 0100")
    }
}
