//
//  WordingTests.swift
//  PlowRTests
//

import Foundation
import PDFKit
import Testing
@testable import PlowR

/// One word per thing (feat/wording-quote-job): a client, not a customer; a
/// quote, not a proposal; a job, not Service History or Work Log. Only the
/// words changed: the stored values behind them did not.
@MainActor
struct WordingTests {

    // MARK: Words on screen

    @Test func thePipelineStagesAreLeadQuotedClientLost() {
        #expect(Pipeline.Stage.allCases.map(\.title) == ["Lead", "Quoted", "Client", "Lost"])
    }

    @Test func aQuotesChipSaysQuote() {
        #expect(InvoiceStatus.proposal.title == "Quote")
        // The other chips say what they always did.
        for status in [InvoiceStatus.draft, .sent, .paid, .overdue, .void] {
            #expect(status.title == status.rawValue)
        }
    }

    @Test func newClientOffersAnExistingClientOrANewLead() {
        #expect(NewClientDraft.Kind.allCases.map(\.title) == ["Existing Client", "New Lead"])
    }

    // MARK: The PDF's title

    private func pdfText(_ document: Proposal) throws -> String {
        let data = PDFGenerator.generate(proposal: document, profile: nil, madeWithPlowR: false)
        let pdf = try #require(PDFDocument(data: data))
        // The title is drawn letter-spaced; read it without the spacing.
        return (0..<pdf.pageCount).compactMap { pdf.page(at: $0)?.string }.joined(separator: "\n")
            .filter { !$0.isWhitespace }
    }

    private func document(invoiceNumber: String) -> Proposal {
        let client = Client(name: "Dana Smith", phone: "", address: "", operatorID: "op")
        let document = Proposal(operatorID: "op", client: client)
        document.invoiceNumber = invoiceNumber
        return document
    }

    @Test func aQuotesPDFSaysQuote() throws {
        let text = try pdfText(document(invoiceNumber: ""))
        #expect(text.contains("QUOTE"))
        #expect(!text.contains("PROPOSAL"))
        #expect(!text.contains("INVOICE"))
    }

    @Test func anInvoicesPDFSaysInvoice() throws {
        let text = try pdfText(document(invoiceNumber: "INV-0042"))
        #expect(text.contains("INVOICE"))
        #expect(!text.contains("QUOTE"))
    }

    // MARK: The client spreadsheet still comes back

    // Export Data's Clients file, read back by Import Clients: every column
    // lands on the field it did before the wording changed.
    @Test func theClientsExportImportsColumnForColumn() throws {
        let pat = Client(name: "Pat Doe", phone: "603-555-0100", address: "1 Main St, Claremont, NH 03743",
                         operatorID: "op")
        pat.email = "pat@example.com"
        pat.tags = ["Weekly", "VIP"]
        pat.notes = "Gate 1234"
        let table = try CSVReader.read(Data(CSVExport.clients([pat], operatorID: "op").utf8))
        #expect(table.header == ["Name", "Phone", "Email", "Address", "Status", "Tags", "No Charge",
                                 "Tax Exempt", "Discount %", "Route Visits", "Last Service", "Added", "Notes"])
        let fields = ClientImport.guess(table.header, rows: table.rows)
        #expect(fields == [.name, .phone, .email, .address, .ignore, .tags, .ignore,
                           .ignore, .ignore, .ignore, .ignore, .ignore, .notes])
        let draft = ClientImport.draft(from: try #require(table.rows.first), fields: fields)
        #expect(draft == ClientImport.Draft(name: "Pat Doe", phone: "603-555-0100", email: "pat@example.com",
                                            address: "1 Main St, Claremont, NH 03743", routeNotes: "Gate 1234",
                                            tags: ["Weekly", "VIP"]))
    }
}
