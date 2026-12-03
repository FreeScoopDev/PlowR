//
//  SendInvoiceTests.swift
//  PlowRTests
//

import Foundation
import MessageUI
import PDFKit
import SwiftData
import Testing
import UIKit
@testable import PlowR

/// Email and Text on a document's page: the message, the pay link, the
/// sends kept on the document, and the printed link.
@MainActor
struct SendInvoiceTests {
    let container: ModelContainer
    let context: ModelContext
    let dana: Client
    let locale = Locale(identifier: "en_US")
    let calendar: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC") ?? .gmt
        return calendar
    }()

    init() throws {
        container = try ModelContainer(for: Schema(PlowRApp.models),
                                       configurations: ModelConfiguration(isStoredInMemoryOnly: true,
                                                                          cloudKitDatabase: .none))
        container.mainContext.autosaveEnabled = false   // see ActiveRouteStoreTests.Harness
        context = container.mainContext
        dana = Client(name: "Dana Smith", phone: "555-0100", address: "1 Main St", operatorID: "op")
        dana.email = "dana@example.com"
        context.insert(dana)
    }

    private func day(_ year: Int, _ month: Int, _ day: Int, hour: Int = 12) -> Date {
        calendar.date(from: DateComponents(year: year, month: month, day: day, hour: hour)) ?? .distantPast
    }

    /// A $120.00 document for Dana: an invoice (INV-0042, due Dec 30, 2026)
    /// unless `invoice` is false.
    private func document(invoice: Bool = true, price: Double = 120, due: Date? = nil) -> Proposal {
        let document = Proposal(operatorID: "op", client: dana)
        let line = ProposalLineItem(serviceName: "Mowing", zoneLabel: "", quantity: 1, unitType: "flat", unitPrice: price)
        context.insert(document)
        context.insert(line)
        document.lineItems = [line]
        if invoice {
            document.invoiceNumber = "INV-0042"
            document.invoiceDueDate = due ?? day(2026, 12, 30)
        }
        return document
    }

    private func message(_ document: Proposal, payLink: URL? = nil, company: String = "Green Acres") -> DocumentMessage.Message {
        DocumentMessage.make(for: document, companyName: company, payLink: payLink, locale: locale, calendar: calendar)
    }

    private func link(_ label: String, _ value: String, order: Int, active: Bool = true,
                      type: String = "link") -> PaymentMethod {
        let method = PaymentMethod(operatorID: "op", label: label, value: value, methodType: type, sortOrder: order)
        method.isActive = active
        return method
    }

    private func count<T: PersistentModel>(_ type: T.Type) throws -> Int {
        try context.fetchCount(FetchDescriptor<T>())
    }

    /// The amount the PDF prints last (TOTAL DUE, BALANCE DUE, TOTAL).
    private func pdfFigure(_ document: Proposal) -> String {
        Money.text(PDFGenerator.closingRows(for: document, isInvoice: document.isInvoice)?.last?.value ?? -1)
    }

    // MARK: - The message (criterion 4)

    @Test func anInvoicesMessageHasTheAmountDueDateLinkAndCompany() throws {
        let invoice = document()
        let payLink = try #require(URL(string: "https://venmo.com/u/greenacres"))
        let made = message(invoice, payLink: payLink)
        #expect(made.subject == "Invoice INV-0042 from Green Acres")
        #expect(made.body == """
            Hi Dana, here's invoice INV-0042 for $120.00, due Dec 30, 2026.

            Pay online: https://venmo.com/u/greenacres

            Thank you, Green Acres
            """)
        #expect(made.body.contains(pdfFigure(invoice)))
    }

    @Test func withoutAPayLinkThereIsNoPayLine() {
        let made = message(document())
        #expect(!made.body.contains("Pay online"))
        #expect(made.body.hasPrefix("Hi Dana, here's invoice INV-0042 for $120.00, due Dec 30, 2026."))
    }

    @Test func aPartPaidInvoiceAsksForTheBalanceThePDFPrints() {
        let invoice = document()
        let payment = Payment(amount: 45.5, method: "Cash", receivedAt: day(2026, 12, 1), operatorID: "op")
        context.insert(payment)
        payment.invoice = invoice
        let body = message(invoice).body
        #expect(body.hasPrefix("Hi Dana, here's invoice INV-0042 with a balance of $74.50, due Dec 30, 2026."))
        #expect(pdfFigure(invoice) == "$74.50")
        #expect(Money.text(invoice.balanceDue) == "$74.50")
        #expect(!body.contains("$120.00"))
    }

    @Test func creditAppliedComesOffTheAmountAsked() {
        let invoice = document()
        let credit = ClientCredit(kind: .applied, amount: 20, clientID: dana.id.uuidString, clientName: dana.name,
                                  operatorID: "op", date: day(2026, 12, 1))
        context.insert(credit)
        credit.invoice = invoice
        let body = message(invoice).body
        #expect(body.contains("with a balance of $100.00"))
        #expect(pdfFigure(invoice) == "$100.00")
    }

    @Test func aProposalHasItsTotalAndValidUntilAndNoPayLink() throws {
        let proposal = document(invoice: false)
        proposal.taxRate = 8.875
        proposal.validUntil = day(2027, 1, 15)
        let made = message(proposal, payLink: try #require(URL(string: "https://venmo.com/u/x")))
        #expect(made.subject == "Quote from Green Acres")
        #expect(made.body == """
            Hi Dana, here's your quote for $130.65, valid until Jan 15, 2027.

            Thank you, Green Acres
            """)
        #expect(pdfFigure(proposal) == "$130.65")
    }

    @Test func noDueDateNoValidUntilAndNoCompanyAreLeftOut() {
        let invoice = document()
        invoice.invoiceDueDate = nil
        let made = message(invoice, company: " ")
        #expect(made.subject == "Invoice INV-0042")
        #expect(made.body == "Hi Dana, here's invoice INV-0042 for $120.00.\n\nThank you!")
        let proposal = document(invoice: false)
        #expect(message(proposal).body.hasPrefix("Hi Dana, here's your quote for $120.00.\n"))
    }

    @Test func theGreetingUsesTheFirstName() {
        #expect(DocumentMessage.greeting("Dana Smith") == "Hi Dana")
        #expect(DocumentMessage.greeting("  ") == "Hi")
    }

    /// The amount in the message is always the PDF's figure, cents included.
    @Test(arguments: [0.005, 10.995, 149.5, 1234.567])
    func theMessagesAmountIsThePDFs(_ price: Double) {
        let invoice = document(price: price)
        invoice.taxRate = 6.625
        invoice.discountAmount = 1.111
        #expect(message(invoice).body.contains("for \(pdfFigure(invoice)),"))
    }

    // MARK: - The pay link (criteria 6 and 7)

    @Test func thePayLinkIsTheFirstActiveLinkInOrder() {
        let methods = [
            link("PayPal", "paypal.me/green", order: 3),
            link("Old Venmo", "venmo.com/u/old", order: 0, active: false),
            link("Check", "Green Acres LLC", order: 1, type: "check"),
            link("Handle", "@green", order: 1),                 // a link method that isn't a web address
            link("Venmo", "venmo.com/u/green", order: 2),
        ]
        #expect(PayLink.method(in: methods)?.label == "Venmo")
        #expect(PayLink.url(in: methods)?.absoluteString == "https://venmo.com/u/green")
        #expect(PayLink.url(in: [link("Check", "x.com", order: 0, type: "check")]) == nil)
        #expect(PayLink.url(in: []) == nil)
    }

    @Test(arguments: [
        ("venmo.com/u/x", "https://venmo.com/u/x"),
        ("  https://paypal.me/green  ", "https://paypal.me/green"),
        ("http://square.link/u/abc", "http://square.link/u/abc"),
        ("HTTPS://cash.app/$green", "HTTPS://cash.app/$green"),
    ])
    func linksBecomeWebAddresses(_ typed: String, _ expected: String) {
        #expect(PayLink.url(from: typed)?.absoluteString == expected)
    }

    @Test(arguments: ["", "   ", "pay me online", "@green", "hello", "ftp://files.example.com",
                      "javascript://alert(1)", "venmo", ".com"])
    func textThatIsntAWebAddressIsNoLink(_ typed: String) {
        #expect(PayLink.url(from: typed) == nil)
    }

    /// Add Payment Method starts the field with the provider's prefix. What
    /// is saved must open: a whole link pasted after the prefix is kept
    /// alone, and a handle's "@" or doubled "$" goes.
    @Test(arguments: [
        ("venmo.com/u/green", "venmo.com/u/", "venmo.com/u/green"),
        ("venmo.com/u/https://venmo.com/u/green", "venmo.com/u/", "https://venmo.com/u/green"),
        ("venmo.com/u/venmo.com/u/green", "venmo.com/u/", "venmo.com/u/green"),
        ("venmo.com/u/ https://account.venmo.com/u/green ", "venmo.com/u/", "https://account.venmo.com/u/green"),
        ("paypal.me/paypal.com/paypalme/green", "paypal.me/", "paypal.com/paypalme/green"),
        ("venmo.com/u/@green", "venmo.com/u/", "venmo.com/u/green"),
        ("venmo.com/u/green.lawns", "venmo.com/u/", "venmo.com/u/green.lawns"),
        ("Venmo.com/u/green", "venmo.com/u/", "Venmo.com/u/green"),
        ("Venmo.com/u/https://venmo.com/u/green", "venmo.com/u/", "https://venmo.com/u/green"),
        ("VENMO.COM/U/@green", "venmo.com/u/", "VENMO.COM/U/green"),
        ("venmo.com/u/$green", "venmo.com/u/", "venmo.com/u/$green"),
        (" @green ", "", "@green"),
        ("cash.app/$$green", "cash.app/$", "cash.app/$green"),
        ("cash.app/$cash.app/$green", "cash.app/$", "cash.app/$green"),
        ("https://venmo.com/u/green", "venmo.com/u/", "https://venmo.com/u/green"),
        ("  green@example.com ", "", "green@example.com"),
        ("venmo.com/u/", "venmo.com/u/", ""),
        ("venmo.com/u/@", "venmo.com/u/", ""),
        ("   ", "venmo.com/u/", ""),
    ])
    func whatIsTypedAfterThePrefixIsTidied(_ typed: String, _ prefix: String, _ kept: String) {
        #expect(PayLink.tidied(typed, prefix: prefix) == kept)
    }

    /// The reported case end to end: the tidied value is the pay link.
    @Test func aWholeLinkPastedAfterThePrefixStillMakesThePayLink() {
        let joined = "venmo.com/u/https://venmo.com/u/green"
        #expect(PayLink.url(from: joined) == nil)
        let kept = PayLink.tidied(joined, prefix: "venmo.com/u/")
        #expect(PayLink.url(from: kept)?.absoluteString == "https://venmo.com/u/green")
    }

    /// The image Payment Options draws, read back by a QR reader.
    @Test func theQRCodeEncodesTheLinkWithItsScheme() throws {
        let methods = [link("Handle", "@green", order: 0), link("Venmo", "venmo.com/u/green", order: 1)]
        let image = try #require(PDFGenerator.paymentQRCode(for: methods, size: 400))
        let cgImage = try #require(image.cgImage)
        let detector = try #require(CIDetector(ofType: CIDetectorTypeQRCode, context: nil,
                                               options: [CIDetectorAccuracy: CIDetectorAccuracyHigh]))
        let found = detector.features(in: CIImage(cgImage: cgImage)).compactMap { ($0 as? CIQRCodeFeature)?.messageString }
        #expect(found == ["https://venmo.com/u/green"])
        #expect(PDFGenerator.paymentQRCode(for: [link("Handle", "@green", order: 0)], size: 400) == nil)
    }

    /// The figure the message asks for is printed on the PDF it's sent with.
    @Test func theMessagesAmountIsPrintedOnThePDF() throws {
        let partPaid = document(price: 149.5)
        let payment = Payment(amount: 45.25, method: "Cash", receivedAt: day(2026, 12, 1), operatorID: "op")
        context.insert(payment)
        payment.invoice = partPaid
        let withCredit = document(price: 88)
        let credit = ClientCredit(kind: .applied, amount: 12.34, clientID: dana.id.uuidString, clientName: dana.name,
                                  operatorID: "op", date: day(2026, 12, 1))
        context.insert(credit)
        credit.invoice = withCredit
        for (invoice, expected) in [(partPaid, "$104.25"), (withCredit, "$75.66")] {
            let body = message(invoice).body
            #expect(body.contains("with a balance of \(expected),"))
            let data = PDFGenerator.generate(proposal: invoice, profile: nil, forceIsInvoice: true, madeWithPlowR: false)
            let pdf = try #require(PDFDocument(data: data))
            let text = (0..<pdf.pageCount).compactMap { pdf.page(at: $0)?.string }.joined(separator: "\n")
            #expect(text.contains("BALANCE DUE"))
            #expect(text.contains(expected))
        }
    }

    // MARK: - Credit that pays it in full while it's being sent

    private func paidByCredit() throws -> Proposal {
        let invoice = document()
        _ = ClientCredits.give(120, kind: .goodwill, date: day(2026, 11, 1), to: dana, in: context)
        let offer = try #require(DocumentSends.prepare(invoice, in: context))
        #expect(offer.amount == 120)
        #expect(ClientCredits.apply(offer.amount, to: invoice, in: context) != nil)
        #expect(invoice.invoiceStatus == .paid)
        return invoice
    }

    @Test func anInvoiceCreditPaidInFullSaysSoWithNoLink() throws {
        let invoice = try paidByCredit()
        let body = message(invoice, payLink: try #require(URL(string: "https://venmo.com/u/x"))).body
        #expect(body.hasPrefix("Hi Dana, here's invoice INV-0042 for $120.00, paid in full."))
        #expect(!body.contains("$0.00"))
        #expect(!body.contains("Pay online"))
        #expect(!body.contains("due"))
    }

    @Test func aSendOfAnInvoiceCreditPaidInFullIsStillKept() throws {
        let invoice = try paidByCredit()
        let paidAt = invoice.invoicePaidAt
        #expect(!DocumentSends.composerFinished(.cancelled, document: invoice, via: .email, recipient: "dana@example.com",
                                                body: "Hi", in: context))
        #expect(DocumentSends.history(of: invoice).isEmpty)
        #expect(DocumentSends.composerFinished(.sent, document: invoice, via: .email, recipient: "dana@example.com",
                                               body: "Hi", in: context))
        #expect(DocumentSends.history(of: invoice).map(\.channel) == ["email"])
        // Still paid, its dates as they were.
        #expect(invoice.invoiceStatus == .paid)
        #expect(invoice.invoicePaidAt == paidAt)
        #expect(invoice.invoiceSentAt == nil)
    }

    // MARK: - The due date the client is told

    @Test func preparingADraftDueInThePastMakesItDueToday() {
        let now = Date()
        let invoice = document(due: Calendar.current.date(byAdding: .day, value: -3, to: now))
        #expect(DocumentSends.prepare(invoice, in: context, now: now) == nil)
        let due = invoice.invoiceDueDate
        #expect(due.map { Calendar.current.isDate($0, inSameDayAs: now) } == true)
        let today = now.formatted(Date.FormatStyle(date: .abbreviated, time: .omitted, locale: locale))
        #expect(DocumentMessage.make(for: invoice, companyName: "", payLink: nil, locale: locale)
            .body.contains("due \(today)."))
        // Marking it sent then changes nothing more.
        DocumentSent.markSent(invoice, in: context, now: now)
        #expect(invoice.invoiceDueDate == due)
    }

    @Test func preparingADraftWithNoDueDateGivesItTheTerms() {
        let now = Date()
        let invoice = document()
        invoice.invoiceDueDate = nil
        _ = DocumentSends.prepare(invoice, in: context, now: now)
        let due = InvoiceTerms.dueDate(from: now, operatorID: "op", in: context)
        #expect(invoice.invoiceDueDate == due)
        let text = due.formatted(Date.FormatStyle(date: .abbreviated, time: .omitted, locale: locale))
        #expect(DocumentMessage.make(for: invoice, companyName: "", payLink: nil, locale: locale)
            .body.contains("due \(text)."))
    }

    @Test func preparingLeavesASentInvoicesDueDate() {
        let now = Date()
        let past = Calendar.current.date(byAdding: .day, value: -3, to: now)
        let sent = document(due: past)
        sent.invoiceSentAt = Calendar.current.date(byAdding: .day, value: -10, to: now)
        _ = DocumentSends.prepare(sent, in: context, now: now)
        #expect(sent.invoiceDueDate == past)
        // A sent invoice with no due date keeps none: only a draft is settled.
        let sentNoDue = document()
        sentNoDue.invoiceDueDate = nil
        sentNoDue.invoiceSentAt = Calendar.current.date(byAdding: .day, value: -10, to: now)
        _ = DocumentSends.prepare(sentNoDue, in: context, now: now)
        #expect(sentNoDue.invoiceDueDate == nil)
        let proposal = document(invoice: false)
        _ = DocumentSends.prepare(proposal, in: context, now: now)
        #expect(proposal.invoiceDueDate == nil)
    }

    /// Sent after credit was applied: that Undo ends (the client was told
    /// the lower balance), and the credit stays. Another Undo is left alone.
    @Test func aSendEndsOnlyTheCreditUndo() throws {
        let invoice = document()
        _ = ClientCredits.give(20, kind: .goodwill, date: day(2026, 11, 1), to: dana, in: context)
        let undo = UndoCenter(sleep: nil, announce: { _ in })
        undo.configure(context: context)
        #expect(undo.applyCredit(20, to: invoice))
        #expect(undo.offer != nil)
        undo.endCreditUndo()
        #expect(undo.offer == nil)
        #expect(undo.undo() == .nothingToUndo)
        #expect(invoice.creditApplied == 20)

        undo.offer(title: "Skipped Pat", systemImage: "arrow.right", accessibilityLabel: "Undo skipping Pat") { .undone }
        undo.endCreditUndo()
        #expect(undo.offer?.title == "Skipped Pat")
    }

    @Test func theFallbackSheetGivesTheMessageOnlyToMailAndMessages() {
        #expect(DocumentShareSheet.MessageItem.takesMessage(.mail))
        #expect(DocumentShareSheet.MessageItem.takesMessage(.message))
        #expect(!DocumentShareSheet.MessageItem.takesMessage(.airDrop))
        #expect(!DocumentShareSheet.MessageItem.takesMessage(nil))
    }

    @Test func aClientWithNoPhoneFallsBackToTheDocumentsCopy() {
        #expect(DocumentSends.phone(onFile: "", copy: " 555-0199 ") == "555-0199")
        #expect(DocumentSends.phone(onFile: nil, copy: "555-0199") == "555-0199")
        #expect(DocumentSends.phone(onFile: "555-0100", copy: "555-0199") == "555-0100")
    }

    @Test func aShareToTheClientIsSaved() throws {
        let invoice = document()
        try context.save()
        DocumentSent.shareHandler(for: invoice, in: context)(true, .mail)
        #expect(!context.hasChanges)
    }

    @Test func thePrintedLinksAreRealLinks() throws {
        let invoice = document()
        let methods = [link("Venmo", "venmo.com/u/green", order: 0),
                       link("PayPal", "https://paypal.me/green", order: 1),
                       link("Handle", "@green", order: 2),
                       link("Zelle", "pay@example.com", order: 3, type: "text")]
        let data = PDFGenerator.generate(proposal: invoice, profile: nil, paymentMethods: methods,
                                         forceIsInvoice: true, madeWithPlowR: false)
        let pdf = try #require(PDFDocument(data: data))
        let links = (0..<pdf.pageCount).flatMap { pdf.page(at: $0)?.annotations ?? [] }.compactMap(\.url)
        #expect(Set(links.map(\.absoluteString)) == ["https://venmo.com/u/green", "https://paypal.me/green"])
        // Inside the page.
        let page = try #require(pdf.page(at: pdf.pageCount - 1))
        let box = page.bounds(for: .mediaBox)
        for annotation in page.annotations where annotation.url != nil {
            #expect(box.contains(annotation.bounds))
        }
    }

    // MARK: - Sends kept (criteria 2, 3, 5)

    @Test func anEmailIsRecordedOnlyWhenMailSaysSent() throws {
        let invoice = document()
        for result in [ComposerResult.saved, .cancelled, .failed] {
            #expect(!DocumentSends.composerFinished(result, document: invoice, via: .email, recipient: "dana@example.com",
                                                    body: "Hi", in: context))
        }
        #expect(try count(DocumentSend.self) == 0)
        #expect(invoice.invoiceStatus == .draft)
        #expect(dana.lastMessageSentAt == nil)

        let now = day(2026, 11, 30)
        #expect(DocumentSends.composerFinished(.sent, document: invoice, via: .email, recipient: "dana@example.com",
                                               body: "Hi", in: context, now: now))
        let sends = DocumentSends.history(of: invoice)
        #expect(sends.count == 1)
        #expect(sends.first?.channel == "email")
        #expect(sends.first?.recipient == "dana@example.com")
        #expect(sends.first?.sentAt == now)
        #expect(sends.first?.operatorID == "op")
        // Email counts as sent to the client: the draft is sent, the client awaits.
        #expect(invoice.invoiceSentAt == now)
        #expect(dana.lastMessageSentAt == now)
        // An email isn't a text.
        #expect(try count(SentText.self) == 0)
    }

    @Test func aTextIsRecordedAndKeptForTheTimeline() throws {
        let invoice = document()
        #expect(!DocumentSends.composerFinished(.cancelled, document: invoice, via: .text, recipient: "555-0100",
                                                body: "Hi Dana", in: context))
        #expect(try count(SentText.self) == 0)
        let now = day(2026, 11, 30)
        #expect(DocumentSends.composerFinished(.sent, document: invoice, via: .text, recipient: "555-0100",
                                               body: "Hi Dana", in: context, now: now))
        #expect(DocumentSends.history(of: invoice).map(\.channel) == ["text"])
        #expect(invoice.invoiceStatus == .sent)
        let texts = try context.fetch(FetchDescriptor<SentText>())
        #expect(texts.map(\.kind) == [TextLog.Kind.document.rawValue])
        #expect(texts.first?.body == "Hi Dana")
        #expect(texts.first?.clientID == dana.id.uuidString)
    }

    @Test func composerResultsMapOnlySentToSent() {
        #expect(ComposerResult(MFMailComposeResult.sent) == .sent)
        #expect(ComposerResult(MFMailComposeResult.saved) == .saved)
        #expect(ComposerResult(MFMailComposeResult.cancelled) == .cancelled)
        #expect(ComposerResult(MFMailComposeResult.failed) == .failed)
        #expect(ComposerResult(MessageOutcome.sent) == .sent)
        #expect(ComposerResult(MessageOutcome.cancelled) == .cancelled)
        #expect(ComposerResult(MessageOutcome.failed) == .failed)
    }

    @Test func aShareToTheClientIsRecordedWithItsApp() {
        let invoice = document()
        let onSent = DocumentSent.shareHandler(for: invoice, in: context)
        onSent(true, .mail)
        onSent(true, .message)
        onSent(true, .airDrop)
        #expect(Set(DocumentSends.history(of: invoice).map(\.channel)) == ["email", "text", "share"])
        #expect(DocumentSends.history(of: invoice).allSatisfy { $0.recipient.isEmpty })
    }

    @Test func aCopyNotGoingToTheClientIsNotRecorded() {
        let invoice = document()
        DocumentSent.shareHandler(for: invoice, in: context)(false, .mail)
        #expect(DocumentSends.history(of: invoice).isEmpty)
        #expect(invoice.invoiceStatus == .draft)
        // Nor a paid invoice (a receipt).
        invoice.invoicePaidAt = day(2026, 12, 1)
        DocumentSent.shareHandler(for: invoice, in: context)(true, .mail)
        #expect(DocumentSends.history(of: invoice).isEmpty)
    }

    @Test func theSharesAppNamesItsChannel() {
        #expect(DocumentSends.channel(for: .mail) == .email)
        #expect(DocumentSends.channel(for: .message) == .text)
        #expect(DocumentSends.channel(for: .airDrop) == .share)
        #expect(DocumentSends.channel(for: nil) == .share)
    }

    @Test func aDocumentSharedFromThePreviewKeepsHowAndWhen() {
        // Built, not yet in the store (inserted, it would count as taking its own number).
        let built = Proposal(operatorID: "op", client: dana)
        built.invoiceNumber = "INV-0042"
        let shared = day(2026, 11, 30, hour: 9)
        DocumentSent.saveBuilt(built, sharedID: built.id, sharedNumber: "INV-0042", sharedVia: .text,
                               sharedAt: shared, in: context, now: day(2026, 11, 30, hour: 10))
        let sends = DocumentSends.history(of: built)
        #expect(sends.map(\.channel) == ["text"])
        #expect(sends.first?.sentAt == shared)
    }

    @Test func deletingADraftDeletesItsSends() throws {
        let invoice = document()
        let other = document()
        DocumentSends.record(invoice, via: .email, recipient: "dana@example.com", in: context)
        DocumentSends.record(invoice, via: .text, recipient: "555-0100", in: context)
        DocumentSends.record(other, via: .share, recipient: "", in: context)
        try context.save()
        #expect(try count(DocumentSend.self) == 3)
        context.delete(invoice)
        try context.save()
        #expect(try count(DocumentSend.self) == 1)
    }

    @Test func deletingAClientAndTheirDocumentsDeletesTheSends() throws {
        let invoice = document()
        DocumentSends.record(invoice, via: .email, recipient: "dana@example.com", in: context)
        try context.save()
        ClientRemoval.delete(dana, keepingRecords: false, in: context)
        #expect(try count(Proposal.self) == 0)
        #expect(try count(DocumentSend.self) == 0)
    }

    // MARK: - The history line (criterion 5)

    @Test func theLineShowsTheLatestSend() {
        let invoice = document()
        let now = day(2026, 12, 1)
        DocumentSends.record(invoice, via: .text, recipient: "555-0100", in: context, now: day(2026, 11, 28))
        DocumentSends.record(invoice, via: .email, recipient: "dana@example.com", in: context, now: day(2026, 11, 30))
        invoice.invoiceSentAt = day(2026, 11, 28)
        #expect(DocumentSends.latestLine(for: invoice, now: now, locale: locale, calendar: calendar) == "Emailed Nov 30")
        #expect(DocumentSends.history(of: invoice).map(\.channel) == ["email", "text"])
        DocumentSends.record(invoice, via: .share, recipient: "", in: context, now: day(2026, 12, 1))
        #expect(DocumentSends.latestLine(for: invoice, now: now, locale: locale, calendar: calendar) == "Shared Dec 1")
    }

    @Test func anOlderInvoiceWithNoSendsSaysSent() {
        let invoice = document()
        let now = day(2026, 12, 1)
        #expect(DocumentSends.latestLine(for: invoice, now: now, locale: locale, calendar: calendar) == nil)
        invoice.invoiceSentAt = day(2026, 11, 30)
        #expect(DocumentSends.latestLine(for: invoice, now: now, locale: locale, calendar: calendar) == "Sent Nov 30")
        invoice.invoiceSentAt = day(2025, 11, 30)
        #expect(DocumentSends.latestLine(for: invoice, now: now, locale: locale, calendar: calendar) == "Sent Nov 30, 2025")
    }

    // MARK: - Preparing to send (criterion 9)

    @Test func preparingDatesADraftThenOffersCredit() {
        let invoice = document()
        invoice.invoiceDate = day(2026, 11, 1)
        let given = ClientCredits.give(15, kind: .goodwill, date: day(2026, 11, 1), to: dana, in: context)
        #expect(given != nil)
        let offer = DocumentSends.prepare(invoice, in: context)
        #expect(offer?.amount == 15)
        #expect(invoice.invoiceDate.map { Calendar.current.isDateInToday($0) } == true)
    }
}
