//
//  InvoicePDFLayoutTests.swift
//  PlowRTests
//

import CoreLocation
import Foundation
import PDFKit
import Testing
@testable import PlowR

/// The invoice and proposal PDF's layout: rows as tall as their text, rows
/// and the totals kept whole across pages, notes measured and carried on,
/// lines in catalog order, and the shared file's name.
@MainActor
struct InvoicePDFLayoutTests {
    /// The generator's content width: a letter page less two 54 pt margins.
    let contentW: CGFloat = 612 - 54 * 2
    /// Where content must end on every page, in PDF coordinates (y up):
    /// the generator's page bottom, 792 - 54 - 40 from the top.
    let lowestContentY: CGFloat = 54 + 40

    // MARK: Row heights

    @Test func aOneLineRowIsAsTallAsItAlwaysWas() {
        let plain = PDFGenerator.lineRow(name: "Roof Rake", note: "", zone: "Property", contentW: contentW)
        #expect(plain.height == 26)
        let noted = PDFGenerator.lineRow(name: "Roof Rake", note: "Done Nov 3, 2026", zone: "Property", contentW: contentW)
        #expect(noted.height == 34)
        #expect(noted.noteOffset == 14)
    }

    @Test func aWrappedNamePushesItsNoteAndTheRowDown() {
        let name = "Front Driveway and Walkway Clear"     // 32 characters: two lines
        let plain = PDFGenerator.lineRow(name: name, note: "", zone: "Property", contentW: contentW)
        #expect(plain.height > 26)
        let noted = PDFGenerator.lineRow(name: name, note: "Done Nov 3, 2026", zone: "Property", contentW: contentW)
        let nameHeight = PDFGenerator.textHeight(name, width: contentW * 0.44 - 15, font: PDFGenerator.rowNameFont)
        #expect(noted.noteOffset >= nameHeight)
        #expect(noted.height > 34)
        #expect(noted.height == plain.height + 8)
    }

    @Test func aWrappedNoteMakesTheRowTaller() {
        let note = "Done Nov 3, 2026 · Nov 9, 2026 · Nov 14, 2026 · Nov 20, 2026 · Nov 27, 2026"
        let row = PDFGenerator.lineRow(name: "Roof Rake", note: note, zone: "Property", contentW: contentW)
        let noteHeight = PDFGenerator.textHeight(note, width: contentW * 0.44 - 15, font: PDFGenerator.rowNoteFont)
        #expect(row.noteOffset == 14)
        #expect(row.height > 34)
        #expect(row.height >= 7 + row.noteOffset + noteHeight)
    }

    @Test func aWrappedNameAndNoteAddUp() {
        let name = "Front Driveway and Walkway Clear"
        let note = "Done Nov 3, 2026 · Nov 9, 2026 · Nov 14, 2026 · Nov 20, 2026 · Nov 27, 2026"
        let both = PDFGenerator.lineRow(name: name, note: note, zone: "Property", contentW: contentW)
        let nameOnly = PDFGenerator.lineRow(name: name, note: "Done", zone: "Property", contentW: contentW)
        let noteOnly = PDFGenerator.lineRow(name: "Roof Rake", note: note, zone: "Property", contentW: contentW)
        #expect(both.noteOffset == nameOnly.noteOffset)
        let expected = nameOnly.height + noteOnly.height - 34
        #expect(both.height == expected)
    }

    // MARK: Pages

    @Test func rowsFillPagesWithoutSplitting() {
        let heights = [CGFloat](repeating: 26, count: 60)
        let pages = PDFGenerator.rowsPerPage(heights, firstSpace: 300, pageSpace: 560, keepWithLast: 60)
        #expect(pages == [11, 21, 21, 7])
    }

    @Test func theLastRowGoesOverWithTheTotals() {
        // Two rows fit; the totals after them don't: the second row goes with them.
        let pages = PDFGenerator.rowsPerPage([26, 26], firstSpace: 60, pageSpace: 560, keepWithLast: 40)
        #expect(pages == [1, 1])
        // They fit: all on one page.
        let roomy = PDFGenerator.rowsPerPage([26, 26], firstSpace: 100, pageSpace: 560, keepWithLast: 40)
        #expect(roomy == [2])
    }

    @Test func textIsSplitBetweenPagesWithNothingLost() {
        let font = UIFont.systemFont(ofSize: 10.5)
        let text = (1...40).map { "Line \($0) of the note, which says a little more than a few words." }
            .joined(separator: "\n")
        let pieces = PDFGenerator.pagePieces(text, width: 300, font: font, firstSpace: 120, pageSpace: 400)
        #expect(pieces.count > 1)
        let first = PDFGenerator.textHeight(pieces[0], width: 300, font: font)
        #expect(first <= 120)
        for piece in pieces.dropFirst() {
            let height = PDFGenerator.textHeight(piece, width: 300, font: font)
            #expect(height <= 400)
        }
        let words = text.split(whereSeparator: \.isWhitespace)
        let rejoined = pieces.joined(separator: "\n").split(whereSeparator: \.isWhitespace)
        #expect(rejoined == words)
    }

    private func invoice(lines: [ProposalLineItem], notes: String = "") -> Proposal {
        let client = Client(name: "Dana Smith", phone: "(555) 010-7788", address: "48 Birch Hollow Lane", operatorID: "op")
        let invoice = Proposal(operatorID: "op", client: client)
        invoice.invoiceNumber = "INV-0042"
        invoice.notes = notes
        invoice.lineItems = lines
        return invoice
    }

    private func render(_ proposal: Proposal, zones: [PropertyZone] = []) throws -> PDFDocument {
        let data = PDFGenerator.generate(proposal: proposal, zones: zones, profile: nil, paymentMethods: [],
                                         forceIsInvoice: true, madeWithPlowR: false)
        return try #require(PDFDocument(data: data))
    }

    /// Where `text` is drawn: its page and bounds (PDF coordinates, y up).
    private func find(_ text: String, in document: PDFDocument) throws -> (page: Int, bounds: CGRect) {
        let found = document.findString(text, withOptions: [])
        let selection = try #require(found.first, "\(text) isn't in the PDF")
        let page = try #require(selection.pages.first)
        return (document.index(for: page), selection.bounds(for: page))
    }

    @Test func sixtyWrappedLinesNeverOverlapOrRunIntoTheFooter() throws {
        let lines = (1...60).map { n in
            ProposalLineItem(serviceName: String(format: "Row %02d Front Driveway and Walkway Clear", n), zoneLabel: "Property",
                             quantity: 1, unitType: "flat", unitPrice: 10, sortOrder: n,
                             itemNotes: String(format: "Done Nov 3, 2026 (%02d)", n))
        }
        // Every name wraps to a second line.
        let row = PDFGenerator.lineRow(name: "Row 01 Front Driveway and Walkway Clear", note: "Done",
                                       zone: "Property", contentW: contentW)
        #expect(row.noteOffset > 14)
        let document = try render(invoice(lines: lines))
        #expect(document.pageCount == 6)
        var previousNote: (page: Int, bounds: CGRect)?
        for n in 1...60 {
            let name = try find(String(format: "Row %02d", n), in: document)   // the name's first line
            let note = try find(String(format: "(%02d)", n), in: document)
            // The note under its name's second line (a line's room below
            // the first), on the same page.
            #expect(note.page == name.page)
            #expect(name.bounds.minY - note.bounds.maxY >= 10)
            #expect(note.bounds.minY >= lowestContentY)
            // Each row below the one before it.
            if let previous = previousNote, previous.page == name.page {
                #expect(name.bounds.maxY <= previous.bounds.minY)
            }
            previousNote = note
        }
        // The totals share their page with the last line.
        let total = try find("TOTAL DUE", in: document)
        let last = try find("Row 60", in: document)
        #expect(total.page == last.page)
    }

    @Test func aFortyLineNoteRunsOnToTheNextPage() throws {
        // Each line wraps once: eighty printed lines, more than a page holds.
        let notes = (1...40).map {
            String(format: "Note line %02d: the crew clears the front walk, salts the steps and the side path, then sweeps the porch.", $0)
        }
            .joined(separator: "\n")
        let lines = [ProposalLineItem(serviceName: "Roof Rake", zoneLabel: "Property", quantity: 1,
                                      unitType: "flat", unitPrice: 60)]
        let document = try render(invoice(lines: lines, notes: notes))
        #expect(document.pageCount == 3)
        for n in 1...40 {
            let line = try find(String(format: "Note line %02d:", n), in: document)
            #expect(line.bounds.minY >= lowestContentY)
        }
    }

    @Test func aLineNoteLongerThanAPageIsNotCutOff() throws {
        let note = (1...90).map { String(format: "Visit %02d done.", $0) }.joined(separator: "\n")
        let lines = [ProposalLineItem(serviceName: "Roof Rake", zoneLabel: "Property", quantity: 1,
                                      unitType: "flat", unitPrice: 60, itemNotes: note)]
        let document = try render(invoice(lines: lines))
        for n in 1...90 {
            let line = try find(String(format: "Visit %02d done.", n), in: document)
            #expect(line.bounds.minY >= lowestContentY)
        }
    }

    @Test func aLongAddressBesideTheMapPushesThePhoneDown() throws {
        let zone = PropertyZone(label: "Front")
        zone.setCoordinates([CLLocationCoordinate2D(latitude: 44.0, longitude: -72.0),
                             CLLocationCoordinate2D(latitude: 44.001, longitude: -72.0),
                             CLLocationCoordinate2D(latitude: 44.001, longitude: -72.001)])
        let proposal = invoice(lines: [])
        proposal.clientAddress = "1200 Long Meadow Road Extension, Unit 14B, North Maple Falls Township, VT 05401"
        proposal.clientPhone = "(555) 010-7788"
        let document = try render(proposal, zones: [zone])
        let address = try find("05401", in: document)
        let phone = try find("(555) 010-7788", in: document)
        #expect(phone.bounds.maxY <= address.bounds.minY)
    }

    // MARK: Line order

    @Test func linesFollowTheCatalogThenTheZoneNumber() {
        // The catalog lists Plowing before Salting; their IDs sort the other way.
        let plowing = DocumentDraft.Service(id: "zz-plowing", name: "Plowing", unitType: "flat", pricePerUnit: 50)
        let salting = DocumentDraft.Service(id: "aa-salting", name: "Salting", unitType: "flat", pricePerUnit: 20)
        let zones = (0...10).map { DocumentDraft.Zone(label: "Zone \($0)", areaSquareFeet: 100) }
        var draft = DocumentDraft(services: [plowing, salting], zones: zones)
        draft.selections = [DocumentDraft.key(serviceID: "aa-salting", zoneIndex: 0),
                            DocumentDraft.key(serviceID: "zz-plowing", zoneIndex: 10),
                            DocumentDraft.key(serviceID: "zz-plowing", zoneIndex: 2)]
        let lines = draft.lines()
        let names = lines.map(\.serviceName)
        let zoneLabels = lines.map(\.zoneLabel)
        let orders = lines.map(\.sortOrder)
        #expect(names == ["Plowing", "Plowing", "Salting"])
        #expect(zoneLabels == ["Zone 2", "Zone 10", "Zone 0"])
        #expect(orders == [0, 1, 2])
    }

    // MARK: File name

    @Test func theFileNameCarriesTheKindAndNumber() {
        let invoice = DocumentFile.name(isInvoice: true, number: "INV-0042", clientName: "Dana Smith")
        #expect(invoice == "Invoice INV-0042 – Dana Smith.pdf")
        let proposal = DocumentFile.name(isInvoice: false, number: "", clientName: "Dana Smith")
        #expect(proposal == "Proposal – Dana Smith.pdf")
        let draft = DocumentFile.name(isInvoice: true, number: "", clientName: "Dana Smith")
        #expect(draft == "Invoice – Dana Smith.pdf")
        let unsafe = DocumentFile.name(isInvoice: true, number: "INV-0042", clientName: "Smith/Jones: Lawn Co")
        #expect(unsafe == "Invoice INV-0042 – Smith Jones Lawn Co.pdf")
        let noClient = DocumentFile.name(isInvoice: true, number: "INV-0042", clientName: " ")
        #expect(noClient == "Invoice INV-0042.pdf")
    }

    @Test func twoDocumentsForOneClientGetTwoFiles() {
        let client = Client(name: "Dana Smith", phone: "", address: "", operatorID: "op")
        let first = Proposal(operatorID: "op", client: client)
        let second = Proposal(operatorID: "op", client: client)
        let firstURL = DocumentFile.url(for: first)
        let secondURL = DocumentFile.url(for: second)
        #expect(firstURL != secondURL)
        #expect(firstURL.lastPathComponent == "Proposal – Dana Smith.pdf")
    }
}
