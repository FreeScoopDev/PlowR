import XCTest

/// The QA pre-pass: the standing regression steps a simulator can make, one
/// test per check, each step saved as `<check>-<nn>-<step>.png` for reading.
/// `test_route_resume` is the check `route-resume`.
///
/// Run on one commit by `scripts/qa_prepass.sh`, which sets `PLOWR_SHOT_DIR`
/// (the run folder), boots its own simulator and writes the report from the
/// `<check>.status` file each test leaves. Without `PLOWR_SHOT_DIR` every
/// test is skipped, so a plain `scripts/test.sh --ui` doesn't run the
/// pre-pass. `docs/qa-prepass.md` says what a pass means, and which
/// regression steps still need a device.
///
/// A failure is reported with the step it happened in, and saves the screen
/// (`<check>-<nn>-FAILED.png`) and what was on it (`.txt`, every label).
final class QAPrepassTests: XCTestCase {
    private var check = ""
    private var stepNumber = 0
    private var stepName = "launch"
    private var failures: [String] = []
    private var app: XCUIApplication?

    override func setUpWithError() throws {
        continueAfterFailure = false
        try XCTSkipIf(Shots.directory == nil, "The pre-pass is run by scripts/qa_prepass.sh (PLOWR_SHOT_DIR)")
        // "-[QAPrepassTests test_route_resume]" is the check route-resume.
        check = name.components(separatedBy: " test_").last?
            .trimmingCharacters(in: CharacterSet(charactersIn: "]")).replacingOccurrences(of: "_", with: "-") ?? name
    }

    override func tearDown() {
        guard let directory = Shots.directory, !check.isEmpty else { return }
        let status = failures.isEmpty ? "passed" : (["failed"] + failures).joined(separator: "\n")
        try? status.write(to: directory.appendingPathComponent("\(check).status"), atomically: true, encoding: .utf8)
        if Thread.isMainThread {
            MainActor.assumeIsolated {
                XCUIDevice.shared.appearance = .light
                app?.terminate()
            }
        }
    }

    /// Every failure names its step, and the first leaves the screen behind.
    override func record(_ issue: XCTIssue) {
        var issue = issue
        let place = String(format: "step %02d %@", stepNumber, stepName)
        issue.compactDescription = "[\(check), \(place)] \(issue.compactDescription)"
        if failures.isEmpty, Thread.isMainThread, let directory = Shots.directory {
            let file = String(format: "%@-%02d-FAILED", check, stepNumber)
            MainActor.assumeIsolated {
                try? XCUIScreen.main.screenshot().pngRepresentation.write(to: directory.appendingPathComponent(file + ".png"))
                try? app?.debugDescription.write(to: directory.appendingPathComponent(file + ".txt"), atomically: true, encoding: .utf8)
            }
        }
        failures.append(issue.compactDescription.replacingOccurrences(of: "\n", with: " "))
        super.record(issue)
    }

    // MARK: Route in progress

    /// Start the route, complete a stop, end the app, open it again: the
    /// route is still running, on the next stop, and the first stop's job
    /// is on record.
    @MainActor func test_route_resume() {
        var app = launch(kept: .wiped)
        step("home") {
            Shots.wait(for: app.navigationBars["Home"], timeout: 30)
            XCTAssertTrue(DemoApp.shows(DemoApp.businessName, in: app), "Home doesn't name the sample business")
        }
        step("route-started", settled: false) {
            Shots.tap("Start Route", in: app)
            Shots.wait(for: app.navigationBars[DemoApp.routeName])
            Shots.tap("Start Route", in: app)
            Shots.answerSystemPrompts()
            expectCurrentStop(1, DemoApp.routeStops[0], done: 0, in: app)
        }
        step("first-stop-completed", settled: false) {
            completeStop(in: app)
            expectCurrentStop(2, DemoApp.routeStops[1], done: 1, in: app)
        }
        step("resumed-after-relaunch", settled: false) {
            // Ended as a force-quit ends it: no chance to save on the way out.
            app.terminate()
            app = launch(kept: .asLeft)
            expectCurrentStop(2, DemoApp.routeStops[1], done: 1, in: app)
        }
        step("second-stop-completed", settled: false) {
            // The resumed route goes on as the same run: a stop completed
            // after the relaunch joins the one completed before it.
            completeStop(in: app)
            expectCurrentStop(3, DemoApp.routeStops[2], done: 2, in: app)
        }
        step("recap-after-resume") {
            Shots.tap("End Route", in: app)
            Shots.wait(for: app.navigationBars["Route Recap"])
            XCTAssertTrue(DemoApp.shows("Serviced: 2", in: app), "The recap doesn't count the stops completed before and after the relaunch")
        }
        step("jobs-today") {
            Shots.endRouteFromRecap(in: app, stopsLeft: true)
            openTodaysJobs(in: app)
            XCTAssertEqual(jobsListed(in: app), Array(DemoApp.routeStops[0...1]).sorted(),
                           "Today's jobs aren't exactly the two completed stops, once each")
            XCTAssertTrue(jobCount(2, in: app), "The Jobs count for today isn't 2")
        }
    }

    /// Complete a stop, tap Undo: it is the current stop again.
    @MainActor func test_undo_stop() {
        let app = launch(extra: ["-PlowRDemoRoute", "YES"])
        step("route-running", settled: false) {
            Shots.answerSystemPrompts()
            expectCurrentStop(1, DemoApp.routeStops[0], done: 0, in: app)
        }
        step("stop-completed", settled: false) {
            completeStop(in: app)
            expectCurrentStop(2, DemoApp.routeStops[1], done: 1, in: app)
        }
        step("stop-restored", settled: false) {
            let undo = app.buttons["Undo completing \(DemoApp.routeStops[0])"]
            Shots.wait(for: undo, timeout: 5)
            // A tap in the half second after completing is ignored.
            Thread.sleep(forTimeInterval: 1)
            undo.tap()
            expectCurrentStop(1, DemoApp.routeStops[0], done: 0, in: app)
        }
        step("no-job-recorded") {
            Shots.tap("End Route", in: app)
            Shots.wait(for: app.navigationBars["Route Recap"])
            XCTAssertTrue(DemoApp.shows("Serviced: 0", in: app), "The recap still counts the stop that was undone")
            Shots.endRouteFromRecap(in: app, stopsLeft: true)
            openTodaysJobs(in: app)
            XCTAssertEqual(jobsListed(in: app), [], "The undone stop left a job on record")
        }
    }

    /// Complete every stop: the recap shows, and there is one job on record
    /// for each stop.
    @MainActor func test_route_recap() {
        let app = launch(extra: ["-PlowRDemoRoute", "YES"])
        let stops = DemoApp.routeStops
        step("route-running", settled: false) {
            Shots.answerSystemPrompts()
            expectCurrentStop(1, stops[0], done: 0, in: app)
        }
        for (index, client) in stops.enumerated().dropLast() {
            step("stop-\(index + 1)-completed", settled: false) {
                XCTAssertTrue(DemoApp.shows("NOW · STOP \(index + 1)", in: app), "\(client) isn't the current stop")
                completeStop(in: app)
                expectCurrentStop(index + 2, stops[index + 1], done: index + 1, in: app)
            }
        }
        step("recap") {
            completeStop(in: app, label: "Complete Route")
            Shots.wait(for: app.navigationBars["Route Recap"])
            // iOS's "Enjoying PlowR?" rating question comes over the recap a
            // moment later once a second route has been completed on this
            // simulator (not in a run by the script, which starts from no
            // preferences): answered Not Now, or it takes the taps below.
            let notNow = app.buttons["Not Now"]
            if notNow.waitForExistence(timeout: 5) { notNow.tap() }
            XCTAssertTrue(DemoApp.shows("Serviced: \(stops.count)", in: app), "The recap doesn't count every stop")
        }
        step("jobs-today") {
            Shots.endRouteFromRecap(in: app, stopsLeft: false)
            openTodaysJobs(in: app)
            XCTAssertEqual(jobsListed(in: app), stops.sorted(), "Today's jobs aren't one for each stop")
            XCTAssertTrue(jobCount(stops.count, in: app), "The Jobs count for today isn't \(stops.count)")
        }
    }

    // MARK: Money

    /// Make an invoice, Mark Sent, record its payment: what is owed and what
    /// came in move by the invoice's total, the same in Documents and on Home.
    @MainActor func test_invoice_totals() {
        let app = launch()
        var owedBefore = 0, inBefore = 0, draftsBefore = 0
        step("documents-before") {
            Shots.wait(for: app.navigationBars["Home"], timeout: 30)
            owedBefore = dollars("Owed", in: app)
            inBefore = dollars("In this month", in: app)
            DemoApp.openTab("Documents", in: app)
            XCTAssertEqual(dollars("Outstanding", in: app), owedBefore, "Documents and Home disagree on what is owed")
            draftsBefore = dollars("Drafts", in: app)
        }
        makeDraftInvoice(in: app) {
            XCTAssertEqual(dollars("Drafts", in: app), draftsBefore + 1, "The draft isn't counted")
            XCTAssertEqual(dollars("Outstanding", in: app), owedBefore, "A draft counts as owed")
        }
        step("home-draft") {
            DemoApp.openTab("Home", in: app)
            XCTAssertEqual(dollars("Owed", in: app), owedBefore, "Home counts a draft as owed")
            XCTAssertEqual(dollars("In this month", in: app), inBefore, "Home counts a draft as money in")
            DemoApp.openTab("Documents", in: app)
            Shots.wait(for: app.navigationBars["Documents"])
        }
        // Sent and paid from the row's own menu in Documents; invoice-page
        // does both on the invoice's own page.
        step("marked-sent") {
            invoiceRow(in: app).press(forDuration: 1.2)
            Shots.tap("Mark Sent", in: app)
            XCTAssertTrue(invoiceRow(in: app, status: "Sent").waitForExistence(timeout: 10), "The invoice's row doesn't say Sent")
            XCTAssertEqual(dollars("Outstanding", in: app), owedBefore + QAInvoice.wholeDollars, "Outstanding didn't rise by the invoice")
            XCTAssertEqual(dollars("Drafts", in: app), draftsBefore, "The sent invoice still counts as a draft")
        }
        step("home-owed") {
            DemoApp.openTab("Home", in: app)
            XCTAssertEqual(dollars("Owed", in: app), owedBefore + QAInvoice.wholeDollars, "Home's Owed didn't rise by the invoice")
            XCTAssertEqual(dollars("In this month", in: app), inBefore, "An unpaid invoice counts as money in")
        }
        step("mark-paid-question") {
            DemoApp.openTab("Documents", in: app)
            invoiceRow(in: app, status: "Sent").press(forDuration: 1.2)
            Shots.tap("Mark Paid", in: app)
            XCTAssertTrue(DemoApp.shows("Records a payment of \(QAInvoice.total) today", in: app), "Mark Paid doesn't ask with the invoice's total")
        }
        step("paid") {
            // The menu's item is gone: the question's own button.
            let buttons = app.buttons.matching(NSPredicate(format: "label == %@", "Mark Paid"))
            buttons.element(boundBy: buttons.count - 1).tap()
            XCTAssertTrue(invoiceRow(in: app, status: "Paid").waitForExistence(timeout: 10), "The invoice's row doesn't say Paid")
            XCTAssertEqual(dollars("Outstanding", in: app), owedBefore, "Outstanding didn't fall back once paid")
        }
        step("home-paid") {
            DemoApp.openTab("Home", in: app)
            XCTAssertEqual(dollars("Owed", in: app), owedBefore, "Home's Owed didn't fall back once paid")
            XCTAssertEqual(dollars("In this month", in: app), inBefore + QAInvoice.wholeDollars, "The payment isn't in this month's money in")
        }
        step("invoice-page") {
            // For reading: the paid invoice as the client gets it.
            DemoApp.openTab("Documents", in: app)
            invoiceRow(in: app, status: "Paid").tap()
            Shots.waitForInvoicePage(in: app)
            XCTAssertTrue(DemoApp.shows("Payments", in: app, timeout: 20), "The invoice didn't open")
        }
        step("invoice-payments") {
            // The invoice's own figures: the page is a drawn PDF, so they
            // are read from its Payments sheet.
            openPayments(in: app)
            XCTAssertEqual(sheetFigure("Invoice Total", in: app), QAInvoice.total, "The invoice's own total is wrong")
            XCTAssertEqual(sheetFigure("Paid", in: app), QAInvoice.total, "The invoice doesn't show its payment")
            XCTAssertEqual(sheetFigure("Balance Due", in: app), "$0.00", "The paid invoice still has a balance")
        }
    }

    /// The same invoice, sent and paid from its own page: the buttons it
    /// offers as a draft, sent and paid, Mark Sent and Record Payment pressed
    /// there, and its Payments sheet before and after. Email, Text and Share
    /// are never tapped.
    @MainActor func test_invoice_page() {
        let app = launch()
        var owedBefore = 0, inBefore = 0
        step("home-before") {
            Shots.wait(for: app.navigationBars["Home"], timeout: 30)
            owedBefore = dollars("Owed", in: app)
            inBefore = dollars("In this month", in: app)
            DemoApp.openTab("Documents", in: app)
        }
        makeDraftInvoice(in: app)
        step("draft-page") {
            invoiceRow(in: app).tap()
            Shots.waitForInvoicePage(in: app)
            let title = app.navigationBars.matching(NSPredicate(format: "identifier BEGINSWITH %@", "INV-")).firstMatch
            XCTAssertTrue(title.waitForExistence(timeout: 10), "The page isn't titled with the invoice's number")
            XCTAssertTrue(app.buttons["Mark Sent"].firstMatch.waitForExistence(timeout: 10), "A draft's page doesn't offer Mark Sent")
            XCTAssertFalse(app.buttons["Payments"].firstMatch.exists, "A draft's page offers Payments")
        }
        step("pdf-text-selected") {
            // Held on the client's name in the PDF, as someone copying it
            // would: Mark Sent then redraws a PDF that has the focus, which
            // once froze the app (PDFKitView).
            app.coordinate(withNormalizedOffset: .zero).withOffset(CGVector(dx: 75, dy: 358)).press(forDuration: 1.2)
            XCTAssertTrue(DemoApp.shows("Select All", in: app), "Nothing in the PDF was selected")
        }
        step("marked-sent") {
            app.buttons["Mark Sent"].firstMatch.tap()
            XCTAssertTrue(app.buttons["Payments"].firstMatch.waitForExistence(timeout: 10), "The sent invoice's page doesn't offer Payments")
            Shots.waitForInvoicePage(in: app)
            // "Sent Dec 11": with its day, so no other "Sent" passes for it.
            let sent = app.staticTexts.matching(NSPredicate(format: "label MATCHES %@", "Sent .*[0-9].*")).firstMatch
            XCTAssertTrue(sent.waitForExistence(timeout: 10), "The page doesn't say when the invoice was sent")
            XCTAssertFalse(app.buttons["Mark Sent"].firstMatch.exists, "The sent invoice's page still offers Mark Sent")
        }
        step("payments-owed") {
            openPayments(in: app)
            XCTAssertEqual(sheetFigure("Invoice Total", in: app), QAInvoice.total, "The invoice's own total is wrong")
            XCTAssertEqual(sheetFigure("Paid", in: app), "$0.00", "The unpaid invoice shows a payment")
            XCTAssertEqual(sheetFigure("Balance Due", in: app), QAInvoice.total, "The unpaid invoice doesn't owe its total")
            let record = app.buttons["Record Payment"].firstMatch
            for _ in 0..<4 where !record.exists || !record.isHittable { app.swipeUp() }
            XCTAssertTrue(record.isEnabled, "Record Payment isn't ready with the balance filled in")
        }
        step("payment-recorded") {
            app.buttons["Record Payment"].firstMatch.tap()
            let closed = XCTNSPredicateExpectation(predicate: NSPredicate(format: "exists == false"), object: app.navigationBars["Payments"])
            XCTAssertEqual(XCTWaiter.wait(for: [closed], timeout: 15), .completed, "Payments didn't close once the invoice was paid in full")
            Shots.waitForInvoicePage(in: app)
            XCTAssertTrue(app.buttons["Revise"].firstMatch.waitForExistence(timeout: 10), "The paid invoice's page doesn't offer Revise")
            // A sent invoice can offer Revise too; only a paid one stops offering Email.
            XCTAssertFalse(app.buttons["Email Invoice"].firstMatch.exists, "The paid invoice's page still offers to email it")
        }
        step("payments-paid") {
            openPayments(in: app)
            XCTAssertEqual(sheetFigure("Paid", in: app), QAInvoice.total, "The invoice doesn't show its payment")
            XCTAssertEqual(sheetFigure("Balance Due", in: app), "$0.00", "The paid invoice still has a balance")
        }
        step("documents-paid") {
            Shots.tap("Done", in: app)
            Shots.waitForInvoicePage(in: app)
            app.navigationBars.buttons.firstMatch.tap()
            Shots.wait(for: app.navigationBars["Documents"])
            XCTAssertTrue(invoiceRow(in: app, status: "Paid").waitForExistence(timeout: 10), "The invoice's row doesn't say Paid")
        }
        step("home-paid") {
            DemoApp.openTab("Home", in: app)
            XCTAssertEqual(dollars("Owed", in: app), owedBefore, "Home's Owed isn't what it was before the invoice")
            XCTAssertEqual(dollars("In this month", in: app), inBefore + QAInvoice.wholeDollars, "The payment isn't in this month's money in")
        }
    }

    /// Preview PDF on a new invoice, before it is saved: the first tap shows
    /// it (it once opened a blank sheet), and Save there saves the draft.
    @MainActor func test_invoice_preview() {
        previewNewDocument("Invoice", saveMenu: "Save Invoice")
    }

    /// The same on a new quote, which is made on the same screen.
    @MainActor func test_quote_preview() {
        previewNewDocument("Quote", saveMenu: "Save")
    }

    /// Builds a document, previews it, goes back and adds a service, previews
    /// it again and saves it from the preview. The PDF is drawn, so the check
    /// sees only that the second page differs from the first: what it says is
    /// for the screenshot's reader.
    @MainActor
    private func previewNewDocument(_ kind: String, saveMenu: String) {
        let app = launch()
        let builder = app.navigationBars["New \(kind)"], preview = app.navigationBars["\(kind) Preview"]
        step("built") {
            DemoApp.openTab("Documents", in: app)
            Shots.tap("New Document", in: app)
            Shots.tap("New \(kind)", in: app)
            Shots.wait(for: app.navigationBars["Select Client"])
            Shots.tap(DemoApp.aClient, in: app)
            Shots.wait(for: builder)
            Shots.flip("Snow Plowing", in: app)
            XCTAssertTrue(DemoApp.shows(QAInvoice.total, in: app), "The document being built doesn't total \(QAInvoice.total)")
        }
        step("first-preview") {
            builder.buttons[saveMenu].tap()
            Shots.tap("Preview PDF", in: app)
            XCTAssertTrue(preview.waitForExistence(timeout: 10), "The first Preview PDF opened a blank sheet")
            XCTAssertTrue(preview.buttons["Share \(kind)"].waitForExistence(timeout: 10), "The preview has no PDF to share")
        }
        let firstPage = screen(below: preview)
        step("changed") {
            preview.buttons["Back"].tap()
            Shots.wait(for: builder)
            Shots.flip("Salting / Ice Melt", in: app)
            XCTAssertTrue(DemoApp.shows(QAInvoice.totalWithSalting, in: app), "With a service added it doesn't total \(QAInvoice.totalWithSalting)")
        }
        step("second-preview") {
            builder.buttons[saveMenu].tap()
            Shots.tap("Preview PDF", in: app)
            XCTAssertTrue(preview.waitForExistence(timeout: 10), "The second Preview PDF opened a blank sheet")
        }
        XCTAssertNotNil(firstPage, "The first preview couldn't be captured")
        XCTAssertNotEqual(screen(below: preview), firstPage, "The second preview looks the same as the first: the added service isn't on it")
        step("saved") {
            preview.buttons["Save"].tap()
            Shots.wait(for: app.navigationBars["Documents"])
            let status = kind == "Invoice" ? "Draft Invoice" : "Quote"
            XCTAssertTrue(invoiceRow(in: app, total: QAInvoice.totalWithSalting, status: status).waitForExistence(timeout: 10),
                          "The document saved from the preview isn't in Documents as \(status) at \(QAInvoice.totalWithSalting)")
            // Once, and the first preview left nothing behind.
            for (total, count) in [(QAInvoice.totalWithSalting, 1), (QAInvoice.total, 0)] {
                XCTAssertEqual(app.buttons.matching(NSPredicate(format: "label CONTAINS %@", total)).count, count,
                               "Documents at \(total) after one Save")
            }
        }
    }

    /// The screen under this navigation bar, as pixels: without the clock.
    @MainActor
    private func screen(below bar: XCUIElement) -> Data? {
        let image = XCUIScreen.main.screenshot().image
        let top = bar.frame.maxY * image.scale
        guard let whole = image.cgImage else { return nil }
        let page = CGRect(x: 0, y: top, width: CGFloat(whole.width), height: CGFloat(whole.height) - top)
        return whole.cropping(to: page).flatMap { UIImage(cgImage: $0).pngData() }
    }

    /// From Documents: a draft invoice for `QAInvoice.total`, one catalog
    /// service at $50 and the sample business's 6% tax. `saved` is checked in
    /// the step that saves it, back in Documents.
    @MainActor
    private func makeDraftInvoice(in app: XCUIApplication, saved: () -> Void = {}) {
        step("invoice-built") {
            Shots.tap("New Document", in: app)
            Shots.tap("New Invoice", in: app)
            Shots.wait(for: app.navigationBars["Select Client"])
            Shots.tap(DemoApp.aClient, in: app)
            Shots.wait(for: app.navigationBars["New Invoice"])
            Shots.flip("Snow Plowing", in: app)
            XCTAssertTrue(DemoApp.shows(QAInvoice.total, in: app), "The invoice being built doesn't total \(QAInvoice.total)")
        }
        step("draft-saved") {
            Shots.tap("Save Invoice", in: app)
            Shots.tap("Save Draft", in: app)
            Shots.wait(for: app.navigationBars["Documents"])
            saved()
        }
    }

    /// The open invoice's Payments sheet.
    @MainActor
    private func openPayments(in app: XCUIApplication) {
        let payments = app.buttons.matching(NSPredicate(format: "label == %@", "Payments"))
        payments.element(boundBy: payments.count - 1).tap()
        XCTAssertTrue(DemoApp.shows("Balance Due", in: app, timeout: 20), "The invoice's Payments didn't open")
    }

    /// The row in Documents of the invoice this check made (the only one
    /// for its total), in the state named.
    @MainActor
    private func invoiceRow(in app: XCUIApplication, total: String = QAInvoice.total, status: String = "Draft Invoice") -> XCUIElement {
        let row = app.buttons.matching(NSPredicate(format: "label CONTAINS %@ AND label ENDSWITH %@", total, status)).firstMatch
        for _ in 0..<4 where !row.waitForExistence(timeout: 3) { app.swipeUp() }
        return row
    }

    // MARK: New in 2.1

    /// Send Reminders: one row for each client with an overdue invoice,
    /// however many they have, with how many and what they add up to; opened
    /// from Money Owed and from Documents' Overdue filter. A simulator can't
    /// text or email, so the rows say so and offer no buttons: the message
    /// itself, and its record once sent, are for a device.
    @MainActor func test_send_reminders() {
        let app = launch(extra: QARecords.argument)
        step("money-owed") {
            Shots.wait(for: app.navigationBars["Home"], timeout: 30)
            app.descendants(matching: .any).matching(NSPredicate(format: "label BEGINSWITH %@", "Owed: ")).firstMatch.tap()
            Shots.wait(for: app.navigationBars["Money Owed"])
            expectRemindersLink(in: app, from: "Money Owed")
        }
        step("reminders-from-money-owed") {
            Shots.tap("Send Reminders", in: app)
            expectReminderRows(in: app)
        }
        step("documents-overdue") {
            DemoApp.openTab("Documents", in: app)
            Shots.wait(for: app.navigationBars["Documents"])
            XCTAssertFalse(DemoApp.shows("Send Reminders", in: app, timeout: 2), "Documents offers Send Reminders before Overdue is chosen")
            Shots.tap("Filter and Sort", in: app)
            Shots.tap("Overdue", in: app)
            Shots.wait(for: app.navigationBars["Overdue"])
            expectRemindersLink(in: app, from: "Documents' Overdue filter")
        }
        step("reminders-from-documents") {
            Shots.tap("Send Reminders", in: app)
            expectReminderRows(in: app)
        }
    }

    /// The way in says how many clients are overdue: two, though they have
    /// three overdue invoices between them.
    @MainActor
    private func expectRemindersLink(in app: XCUIApplication, from place: String, file: StaticString = #filePath, line: UInt = #line) {
        let link = app.buttons.matching(NSPredicate(format: "label CONTAINS %@", "Send Reminders")).firstMatch
        XCTAssertTrue(link.waitForExistence(timeout: 10), "\(place) has no Send Reminders", file: file, line: line)
        XCTAssertTrue(link.label.contains("\(QARecords.overdue.count) clients are overdue"),
                      "\(place) doesn't count \(QARecords.overdue.count) overdue clients: \(link.label)", file: file, line: line)
    }

    /// Send Reminders is open and lists exactly `QARecords.overdue`: each
    /// client once, with their count of overdue invoices, how late the
    /// oldest is and what they add up to.
    @MainActor
    private func expectReminderRows(in app: XCUIApplication, file: StaticString = #filePath, line: UInt = #line) {
        Shots.wait(for: app.navigationBars["Send Reminders"], file: file, line: line)
        let rows = app.buttons.matching(NSPredicate(format: "label CONTAINS %@", "overdue invoice"))
        XCTAssertTrue(rows.firstMatch.waitForExistence(timeout: 10), "Send Reminders lists no one", file: file, line: line)
        let labels = rows.allElementsBoundByIndex.map(\.label)
        XCTAssertEqual(labels.count, QARecords.overdue.count, "Send Reminders doesn't list each overdue client once: \(labels)", file: file, line: line)
        for client in QARecords.overdue {
            let theirs = labels.filter { $0.hasPrefix(client.name) }
            XCTAssertEqual(theirs.count, 1, "\(client.name) isn't listed once: \(labels)", file: file, line: line)
            guard let row = theirs.first else { continue }
            XCTAssertTrue(row.contains(client.owed), "\(client.name)'s row doesn't total \(client.owed): \(row)", file: file, line: line)
            XCTAssertTrue(row.contains(client.late), "\(client.name)'s row doesn't say \"\(client.late)\": \(row)", file: file, line: line)
            // Where the check stops: nothing to send with in a simulator.
            XCTAssertTrue(row.contains("this device can't send texts"), "\(client.name)'s row doesn't say why it has no buttons: \(row)", file: file, line: line)
        }
        let send = app.buttons.matching(NSPredicate(format: "label ENDSWITH %@", "a Reminder"))
        XCTAssertEqual(send.count, 0, "Send Reminders offers to text or email in a simulator, which can do neither", file: file, line: line)
    }

    /// Photo labels: a label picked on one of a client's photos is on its
    /// thumbnail and becomes a filter of their Photos page, which then shows
    /// that photo alone. Labelling a photo while recording a stop's services
    /// needs a camera or the photo library, and the Service Report prints
    /// labels in a drawn PDF: both are for a device.
    @MainActor func test_photo_labels() {
        let app = launch(extra: QARecords.argument)
        let label = "Damage"
        let before = app.descendants(matching: .any).matching(NSPredicate(format: "label == %@", "Before photo")).firstMatch
        let after = app.descendants(matching: .any).matching(NSPredicate(format: "label == %@", "After photo")).firstMatch
        // Labelled already, with another label: never under this one's filter.
        let other = app.descendants(matching: .any).matching(NSPredicate(format: "label == %@", "After photo, \(QARecords.photoLabel)")).firstMatch
        let labelled = app.descendants(matching: .any).matching(NSPredicate(format: "label == %@", "Before photo, \(label)")).firstMatch
        let filter = app.buttons["Filter Photos"].firstMatch
        step("photos-unlabelled") {
            openClient(DemoApp.aClient, in: app)
            scroll(to: app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "Photos · 3")).firstMatch, in: app).tap()
            Shots.wait(for: app.navigationBars["Photos (3)"])
            XCTAssertTrue(before.waitForExistence(timeout: 10) && after.exists && other.exists,
                          "The sample client's photos aren't a Before, an After and an After labelled \(QARecords.photoLabel)")
        }
        step("filter-without-labels") {
            filter.tap()
            XCTAssertTrue(app.buttons["Before Only"].waitForExistence(timeout: 5), "The Photos filter didn't open")
            XCTAssertTrue(app.buttons[QARecords.photoLabel].exists, "The filter doesn't offer the label a photo already has")
            XCTAssertFalse(app.buttons[label].exists, "The filter offers \(label) before any photo has it")
            app.buttons["All Photos"].tap()
        }
        step("label-picked") {
            before.tap()
            Shots.wait(for: app.navigationBars["Before Photo"])
            let picker = app.buttons["Label"].firstMatch
            Shots.wait(for: picker)
            XCTAssertEqual(picker.value as? String, "None", "A photo with no label doesn't say None")
            picker.tap()
            Shots.tap(label, in: app)
            let picked = XCTNSPredicateExpectation(predicate: NSPredicate(format: "value == %@", label), object: picker)
            XCTAssertEqual(XCTWaiter.wait(for: [picked], timeout: 10), .completed, "The photo's page doesn't show the label picked")
        }
        step("label-on-thumbnail") {
            Shots.tap("Done", in: app)
            XCTAssertTrue(labelled.waitForExistence(timeout: 10), "The thumbnail doesn't carry the label")
            XCTAssertTrue(after.exists && other.exists, "Another photo is gone or changed")
            XCTAssertFalse(before.exists, "A photo still reads as unlabelled")
        }
        step("filter-offers-label") {
            filter.tap()
            XCTAssertTrue(app.buttons[label].waitForExistence(timeout: 5), "The Photos filter doesn't offer the label in use")
        }
        step("filtered-by-label") {
            app.buttons[label].tap()
            Shots.wait(for: app.navigationBars["Photos (1)"])
            XCTAssertTrue(labelled.exists, "The labelled photo isn't shown under its own filter")
            XCTAssertFalse(after.exists, "A photo without the label is shown under its filter")
            XCTAssertFalse(other.exists, "A photo with another label is shown under this one's filter")
            XCTAssertEqual(filter.value as? String, label, "The filter doesn't say which label is on")
        }
    }

    /// The Service Report's period: the one picked is the one the Period row
    /// names and the one counted, for a contract still running, This Year
    /// and Last 30 Days (each once left the row blank and reported another
    /// period). The PDF's own dates are drawn, and Make PDF asks the weather
    /// service: not made here.
    @MainActor func test_service_report_period() {
        let app = launch(pro: true, extra: QARecords.argument)
        step("report-on-the-contract") {
            openClient(DemoApp.aClient, in: app)
            scroll(to: app.buttons["Service Report"].firstMatch, in: app).tap()
            Shots.wait(for: app.navigationBars["Service Report"])
            // Nothing picked yet: the first offered, the contract.
            expectPeriod(QARecords.contract, visits: QARecords.visitsInContract, in: app)
        }
        let periods = [("this-year", "This Year", QARecords.visitsThisYear()), ("last-30-days", "Last 30 Days", QARecords.visitsLast30Days),
                       ("contract-again", QARecords.contract, QARecords.visitsInContract)]
        for (name, period, visits) in periods {
            step(name) {
                periodRow(in: app).tap()
                Shots.tap(period, in: app)
                expectPeriod(period, visits: visits, in: app)
            }
        }
    }

    @MainActor
    private func periodRow(in app: XCUIApplication) -> XCUIElement {
        app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "Period")).firstMatch
    }

    /// The report's Period row names `period`, and Visits counts `visits`.
    @MainActor
    private func expectPeriod(_ period: String, visits: Int, in app: XCUIApplication, file: StaticString = #filePath, line: UInt = #line) {
        let row = periodRow(in: app)
        XCTAssertTrue(row.waitForExistence(timeout: 10), "The report has no Period row", file: file, line: line)
        // Read once the menu has closed: "Period, This Year", or "Period"
        // with the choice as its value.
        var shown = ""
        for _ in 0..<20 {
            shown = [row.label, row.value as? String ?? ""].joined(separator: ", ")
            if shown.contains(period), formValue("Visits", in: app) == "\(visits)" { break }
            Thread.sleep(forTimeInterval: 0.5)
        }
        XCTAssertTrue(shown.contains(period), "The Period row doesn't say \(period): \"\(shown)\"", file: file, line: line)
        XCTAssertEqual(formValue("Visits", in: app), "\(visits)", "Visits isn't \(period)'s count", file: file, line: line)
    }

    /// A pay link pasted whole after the provider's start ("venmo.com/u/")
    /// is saved alone, not joined to it; a handle typed there still gets
    /// the start. Typed, not pasted: the field ends up holding the same.
    @MainActor func test_payment_link() {
        let app = launch()
        let link = "https://venmo.com/u/summitridge"
        step("no-methods") {
            openSettings(in: app)
            scroll(to: app.buttons["Payment Methods"].firstMatch, in: app).tap()
            Shots.wait(for: app.navigationBars["Payment Methods"])
            XCTAssertTrue(DemoApp.shows("No Payment Methods", in: app), "The sample business already has a payment method")
        }
        step("link-after-the-prefix") {
            typeIntoNewMethod(link, startsWith: "venmo.com/u/", in: app)
            let field = app.textFields.matching(NSPredicate(format: "value == %@", "venmo.com/u/" + link)).firstMatch
            XCTAssertTrue(field.waitForExistence(timeout: 5), "The field doesn't hold the link after the provider's start, as a paste leaves it")
        }
        step("link-saved-alone") {
            app.navigationBars["Add Payment Method"].buttons["Save"].tap()
            Shots.wait(for: app.navigationBars["Payment Methods"])
            XCTAssertTrue(app.staticTexts[link].waitForExistence(timeout: 10), "The method isn't saved as the link alone")
            XCTAssertFalse(DemoApp.shows("venmo.com/u/https", in: app, timeout: 2), "The link was saved joined to the provider's start")
        }
        step("handle-keeps-the-prefix") {
            typeIntoNewMethod("summitridge", startsWith: "venmo.com/u/", in: app)
            app.navigationBars["Add Payment Method"].buttons["Save"].tap()
            Shots.wait(for: app.navigationBars["Payment Methods"])
            XCTAssertTrue(app.staticTexts["venmo.com/u/summitridge"].waitForExistence(timeout: 10), "A handle isn't saved after the provider's start")
        }
    }

    /// From Payment Methods: Add, and `text` typed at the end of the Venmo
    /// field, which starts filled with `prefix`.
    @MainActor
    private func typeIntoNewMethod(_ text: String, startsWith prefix: String, in app: XCUIApplication) {
        app.buttons["Add Payment Method"].firstMatch.tap()
        Shots.wait(for: app.navigationBars["Add Payment Method"])
        let field = app.textFields.matching(NSPredicate(format: "value == %@", prefix)).firstMatch
        Shots.wait(for: field)
        // At its trailing end, so the cursor is after what's there.
        field.coordinate(withNormalizedOffset: CGVector(dx: 0.95, dy: 0.5)).tap()
        field.typeText(text)
    }

    /// The paywall offers Redeem Code (an offer code could otherwise only be
    /// redeemed in the App Store app). Not tapped: redeeming needs the App
    /// Store and a signed build.
    @MainActor func test_paywall_redeem() {
        let app = launch()
        step("settings-plan") {
            openSettings(in: app)
            Shots.wait(for: app.buttons["See PlowR Pro"])
        }
        step("paywall") {
            app.buttons["See PlowR Pro"].firstMatch.tap()
            XCTAssertTrue(DemoApp.shows("Unlimited clients and routes", in: app, timeout: 20), "The paywall didn't open")
            let redeem = app.buttons["Redeem Code"].firstMatch
            for _ in 0..<3 where !redeem.waitForExistence(timeout: 5) { app.swipeUp() }
            XCTAssertTrue(redeem.exists, "The paywall has no Redeem Code button")
        }
    }

    /// The route's date: shown for a route started between midnight and
    /// noon, with the day before on offer until a stop is recorded; not
    /// shown for one started later. The simulator keeps the Mac's clock, so
    /// each launch is given a time zone (`TZ`) where it is about 6 in the
    /// morning, then about 6 in the evening. Where exactly the line stops
    /// being offered (noon), and that a stop's job is kept on the chosen
    /// day, are `RouteDateTests`' to prove, not this check's.
    @MainActor func test_route_date() {
        let morning = QAClock(hour: 6), evening = QAClock(hour: 18)
        var app = launch(extra: ["-PlowRDemoRoute", "YES"], environment: ["TZ": morning.zoneName])
        let today = "Route date: \(morning.spoken(daysAgo: 0))", dayBefore = "Route date: \(morning.spoken(daysAgo: 1))"
        step("shown-in-the-morning", settled: false) {
            Shots.answerSystemPrompts()
            expectCurrentStop(1, DemoApp.routeStops[0], done: 0, in: app)
            XCTAssertTrue(app.buttons[today].firstMatch.waitForExistence(timeout: 10),
                          "A route started at about 6 AM doesn't show \"\(today)\" as a button")
        }
        step("two-days-offered", settled: false) {
            app.buttons[today].firstMatch.tap()
            XCTAssertTrue(app.buttons[morning.short(daysAgo: 1)].waitForExistence(timeout: 5), "The day before isn't offered")
            XCTAssertTrue(app.buttons[morning.short(daysAgo: 0)].exists, "The day the route started isn't offered")
        }
        step("day-before-set", settled: false) {
            app.buttons[morning.short(daysAgo: 1)].tap()
            XCTAssertTrue(app.buttons[dayBefore].firstMatch.waitForExistence(timeout: 10), "The route's date isn't the day before once chosen")
        }
        step("kept-once-a-stop-is-recorded", settled: false) {
            completeStop(in: app)
            expectCurrentStop(2, DemoApp.routeStops[1], done: 1, in: app)
            XCTAssertTrue(DemoApp.shows(dayBefore, in: app), "The route's date changed or went when a stop was completed")
            XCTAssertFalse(app.buttons[dayBefore].firstMatch.exists, "The date can still be changed after a stop was recorded")
        }
        step("route-ended") {
            Shots.tap("End Route", in: app)
            Shots.wait(for: app.navigationBars["Route Recap"])
            Shots.endRouteFromRecap(in: app, stopsLeft: true)
        }
        step("not-shown-in-the-evening", settled: false) {
            app.terminate()
            app = launch(extra: ["-PlowRDemoRoute", "YES"], environment: ["TZ": evening.zoneName])
            Shots.answerSystemPrompts()
            expectCurrentStop(1, DemoApp.routeStops[0], done: 0, in: app)
            XCTAssertFalse(DemoApp.shows("Route date", in: app, timeout: 3), "A route started at about 6 PM shows a route date")
        }
    }

    /// The Schedule's Invoiced chip: a visit says Invoiced once it's
    /// invoiced, and stops saying so when that invoice is deleted (it once
    /// went on saying it).
    @MainActor func test_schedule_invoiced() {
        let app = launch()
        let visit = app.buttons.matching(NSPredicate(format: "label CONTAINS %@", DemoApp.todaysVisit)).firstMatch
        step("visit-not-invoiced") {
            DemoApp.openTab("Schedule", in: app)
            Shots.wait(for: app.navigationBars["Schedule"])
            XCTAssertTrue(scroll(to: visit, in: app).exists, "Today's visit isn't on the Schedule")
            XCTAssertEqual(visit.value as? String, "Scheduled", "Today's visit doesn't read as Scheduled and nothing more")
        }
        step("invoice-built") {
            // Invoice is among the row's trailing actions.
            visit.swipeLeft()
            Shots.tap("Invoice", in: app)
            Shots.wait(for: app.navigationBars["New Invoice"])
            Shots.flip("Snow Plowing", in: app)
            XCTAssertTrue(DemoApp.shows(QAInvoice.total, in: app), "The invoice being built doesn't total \(QAInvoice.total)")
        }
        step("visit-invoiced") {
            Shots.tap("Save Invoice", in: app)
            Shots.tap("Save Draft", in: app)
            Shots.wait(for: app.navigationBars["Schedule"])
            let invoiced = XCTNSPredicateExpectation(predicate: NSPredicate(format: "value == %@", "Scheduled, Invoiced"), object: visit)
            XCTAssertEqual(XCTWaiter.wait(for: [invoiced], timeout: 10), .completed, "The invoiced visit doesn't say Invoiced")
            let another = app.buttons.matching(NSPredicate(format: "label CONTAINS %@", QARecords.otherVisitToday)).firstMatch
            XCTAssertTrue(another.exists, "Today's other visit isn't on the Schedule")
            XCTAssertEqual(another.value as? String, "Scheduled", "A visit that wasn't invoiced says more than Scheduled")
        }
        step("invoice-deleted") {
            DemoApp.openTab("Documents", in: app)
            Shots.wait(for: app.navigationBars["Documents"])
            invoiceRow(in: app).press(forDuration: 1.2)
            Shots.tap("Delete", in: app)
            // It asks first; the menu's item is gone, so the question's own button.
            XCTAssertTrue(DemoApp.shows("Delete this", in: app, timeout: 5), "Nothing asked before deleting")
            let buttons = app.buttons.matching(NSPredicate(format: "label == %@", "Delete"))
            buttons.element(boundBy: buttons.count - 1).tap()
            let gone = XCTNSPredicateExpectation(predicate: NSPredicate(format: "exists == false"),
                                                 object: app.buttons.matching(NSPredicate(format: "label CONTAINS %@", QAInvoice.total)).firstMatch)
            XCTAssertEqual(XCTWaiter.wait(for: [gone], timeout: 10), .completed, "The invoice wasn't deleted")
        }
        step("visit-not-invoiced-again") {
            DemoApp.openTab("Schedule", in: app)
            Shots.wait(for: app.navigationBars["Schedule"])
            XCTAssertTrue(scroll(to: visit, in: app).exists, "Today's visit isn't on the Schedule")
            XCTAssertEqual(visit.value as? String, "Scheduled", "The visit still says Invoiced after its invoice was deleted")
        }
    }

    /// Clients → this client's page.
    @MainActor
    private func openClient(_ name: String, in app: XCUIApplication) {
        Shots.wait(for: app.navigationBars["Home"], timeout: 30)
        DemoApp.openTab("Clients", in: app)
        Shots.wait(for: app.navigationBars["Clients"])
        Shots.tap(name, in: app)
        Shots.wait(for: app.navigationBars["Client"])
    }

    /// Home → Settings.
    @MainActor
    private func openSettings(in app: XCUIApplication) {
        Shots.wait(for: app.navigationBars["Home"], timeout: 30)
        Shots.tap("Settings", in: app)
        Shots.wait(for: app.navigationBars["Settings"])
    }

    /// Swipes up until `element` can be tapped (a list holds only the rows
    /// near the screen), failing if it never can.
    @MainActor @discardableResult
    private func scroll(to element: XCUIElement, in app: XCUIApplication, file: StaticString = #filePath, line: UInt = #line) -> XCUIElement {
        for _ in 0..<8 where !(element.waitForExistence(timeout: 2) && element.isHittable) { app.swipeUp() }
        XCTAssertTrue(element.exists && element.isHittable, "Never reached: \(element)", file: file, line: line)
        return element
    }

    /// What a form's row named so says: its value, the rest of its label
    /// ("Visits, 4"), or the very next text.
    @MainActor
    private func formValue(_ name: String, in app: XCUIApplication) -> String? {
        guard let snapshot = try? app.snapshot() else { return nil }
        var texts: [(label: String, value: String)] = []
        func gather(_ element: any XCUIElementSnapshot) {
            if !element.label.isEmpty { texts.append((element.label, element.value as? String ?? "")) }
            element.children.forEach { gather($0) }
        }
        gather(snapshot)
        if let joined = texts.first(where: { $0.label.hasPrefix(name + ", ") }) { return String(joined.label.dropFirst(name.count + 2)) }
        guard let title = texts.firstIndex(where: { $0.label == name }) else { return nil }
        if !texts[title].value.isEmpty { return texts[title].value }
        return title + 1 < texts.count ? texts[title + 1].label : nil
    }

    // MARK: Appearance (screenshots for reading)

    /// The main screens in dark appearance. Asserts that each opens, and
    /// that the screens with no map or document on them really are dark: a
    /// run once saved twelve light screenshots under this name and passed.
    /// (A simulator just created ignored the request, and asking again in
    /// the same run didn't help: `scripts/qa_prepass.sh` now boots a new
    /// one once, switching its appearance, before any run.)
    @MainActor func test_dark_mode() {
        XCUIDevice.shared.appearance = .dark
        walkMainScreens(in: launch()) { screen in
            guard ["home", "clients", "documents", "settings"].contains(screen) else { return }
            let brightness = self.screenBrightness()
            XCTAssertNotNil(brightness, "The \(screen) screen couldn't be measured")
            XCTAssertLessThan(brightness ?? 1, 0.25, "The \(screen) screen isn't in dark appearance (brightness \(brightness ?? 1) of 1)")
        }
    }

    /// The main screens at the largest accessibility text size. Asserts that
    /// each opens, and that the size took, on Home only: the business's name
    /// there is at least half as tall again as at the default size. A screen
    /// that ignores the size is for the screenshots' reader.
    @MainActor func test_large_text() {
        var usual: CGFloat = 0
        let first = launch()
        step("home-default-size") {
            Shots.wait(for: first.navigationBars["Home"], timeout: 30)
            usual = businessNameHeight(in: first)
            XCTAssertGreaterThan(usual, 0, "The business's name isn't on Home")
        }
        first.terminate()
        walkMainScreens(in: launch(extra: ["-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityXXXL"])) { screen in
            guard screen == "home" else { return }
            let large = self.businessNameHeight(in: self.app ?? XCUIApplication())
            XCTAssertGreaterThanOrEqual(large, usual * 1.5, "Home isn't at the largest text size: the business's name is \(large) points tall, \(usual) at the default size")
        }
    }

    /// How tall Home draws the business's name.
    @MainActor
    private func businessNameHeight(in app: XCUIApplication) -> CGFloat {
        let name = app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", DemoApp.businessName)).firstMatch
        return name.waitForExistence(timeout: 10) ? name.frame.height : 0
    }

    /// How bright the screen is, 0 (black) to 1 (white): the mean of its
    /// pixels, drawn small in grey.
    @MainActor
    private func screenBrightness() -> Double? {
        let side = 32
        guard let image = XCUIScreen.main.screenshot().image.cgImage,
              let context = CGContext(data: nil, width: side, height: side, bitsPerComponent: 8, bytesPerRow: side,
                                      space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue) else { return nil }
        context.draw(image, in: CGRect(x: 0, y: 0, width: side, height: side))
        guard let data = context.data else { return nil }
        let pixels = UnsafeBufferPointer(start: data.assumingMemoryBound(to: UInt8.self), count: side * side)
        return pixels.reduce(0.0) { $0 + Double($1) } / Double(side * side) / 255
    }

    // MARK: Service wording

    /// A new business that does lawn care only: no snow or plow wording in
    /// any label on the shared screens.
    @MainActor func test_service_wording() {
        let app = Shots.launchNewBusiness()
        self.app = app
        step("setup-lawn-only") {
            Shots.wait(for: app.staticTexts["Welcome to PlowR"], timeout: 30)
            Shots.tap("Skip", in: app)
            Shots.wait(for: app.staticTexts["What do you do?"])
            Shots.tap("Lawn Care", in: app)
        }
        step("home") {
            finishSetup(in: app, fromServices: true)
            expectNoSnowWording(in: app, on: "Home")
        }
        step("sample-data") {
            // The made-up clients, route, visits and documents, so the
            // screens below have rows to read.
            Shots.tap("Explore with sample data", in: app)
            XCTAssertTrue(DemoApp.shows(DemoApp.routeName, in: app, timeout: 20), "The sample data didn't arrive on Home")
            expectNoSnowWording(in: app, on: "Home with sample data")
        }
        step("clients") {
            DemoApp.openTab("Clients", in: app)
            Shots.wait(for: app.navigationBars["Clients"])
            XCTAssertTrue(DemoApp.shows(DemoApp.aClient, in: app), "The sample clients aren't listed")
            expectNoSnowWording(in: app, on: "Clients")
        }
        step("client-page") {
            Shots.tap(DemoApp.aClient, in: app)
            Shots.wait(for: app.navigationBars["Client"])
            expectNoSnowWording(in: app, on: "the client's page")
            app.navigationBars.buttons.firstMatch.tap()
        }
        step("new-client") {
            Shots.tap("Add Clients", in: app)
            Shots.tap("New Client", in: app)
            Shots.wait(for: app.navigationBars["New Client"])
            expectNoSnowWording(in: app, on: "New Client", backToTop: false)
            Shots.tap("Cancel", in: app)
        }
        step("routes") {
            DemoApp.openTab("Routes", in: app)
            Shots.wait(for: app.navigationBars["Routes"])
            expectNoSnowWording(in: app, on: "Routes")
        }
        step("documents") {
            DemoApp.openTab("Documents", in: app)
            Shots.wait(for: app.navigationBars["Documents"])
            expectNoSnowWording(in: app, on: "Documents")
        }
        step("schedule") {
            DemoApp.openTab("Schedule", in: app)
            Shots.wait(for: app.navigationBars["Schedule"])
            expectNoSnowWording(in: app, on: "Schedule")
        }
        step("schedule-visit") {
            Shots.tap("Schedule Visit", in: app)
            expectNoSnowWording(in: app, on: "Schedule Visit", backToTop: false)
            Shots.tap("Cancel", in: app)
        }
        step("settings") {
            DemoApp.openTab("Home", in: app)
            Shots.tap("Settings", in: app)
            Shots.wait(for: app.navigationBars["Settings"])
            expectNoSnowWording(in: app, on: "Settings", backToTop: false)
        }
        step("route-page") {
            Shots.tap("Done", in: app)
            DemoApp.openTab("Routes", in: app)
            Shots.tap(DemoApp.routeName, in: app)
            Shots.wait(for: app.buttons["Start Route"])
            expectNoSnowWording(in: app, on: "the route's page")
        }
        step("route-running", settled: false) {
            Shots.tap("Start Route", in: app)
            Shots.answerSystemPrompts()
            XCTAssertTrue(DemoApp.shows("Stop 1 of \(DemoApp.routeStops.count)", in: app, timeout: 30), "The route didn't start")
            expectNoSnowWording(in: app, on: "the route screen", scrolls: false)
        }
    }

    // MARK: Delete Account & Data

    /// Delete Everything: back at sign-in, still signed out after a
    /// relaunch, and signed in again the store holds no business: setup
    /// starts, and through it no client, route, document, visit or job.
    @MainActor func test_delete_account() {
        var app = launch(kept: .wiped)
        step("business-before") {
            Shots.wait(for: app.navigationBars["Home"], timeout: 30)
            XCTAssertTrue(DemoApp.shows(DemoApp.businessName, in: app), "Home doesn't name the sample business")
        }
        step("delete-screen") {
            Shots.tap("Settings", in: app)
            Shots.wait(for: app.navigationBars["Settings"])
            let row = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "Delete Account & Data")).firstMatch
            for _ in 0..<12 where !row.exists || !row.isHittable { app.swipeUp() }
            row.tap()
            Shots.wait(for: app.navigationBars["Delete Account & Data"])
        }
        step("confirm") {
            // Below the bottom of the screen since Back Up to a File First was added.
            Shots.scroll(to: "Delete Everything", in: app)
            Shots.tap("Delete Everything", in: app)
            XCTAssertTrue(DemoApp.shows("This can't be undone", in: app), "No confirmation before deleting")
        }
        step("signed-out") {
            // The row is still behind the confirmation: its button is the last.
            let buttons = app.buttons.matching(NSPredicate(format: "label == %@", "Delete Everything"))
            buttons.element(boundBy: buttons.count - 1).tap()
            XCTAssertTrue(DemoApp.shows(QASignIn.text, in: app, timeout: 30), "Not back at sign-in after Delete Everything")
        }
        step("relaunch-signed-out") {
            // A screenshot, not a check: launched without the sample sign-in,
            // a simulator build shows sign-in whether or not the saved sign-in
            // was removed. AccountEraserTests' deleteEverythingRemovesTheSavedSignIn
            // is what proves that; the Keychain itself is for the device.
            app.terminate()
            app = launch(kept: .asLeft, signedIn: false)
            _ = DemoApp.shows(QASignIn.text, in: app, timeout: 30)
        }
        step("relaunch-nothing-left") {
            // Signed in as the same business without adding the sample: with
            // no profile and no clients in the store, PlowR starts first-run setup.
            app.terminate()
            app = launch(kept: .asLeft, extra: ["-PlowRDemoNoSeed", "YES"])
            XCTAssertTrue(app.staticTexts["Welcome to PlowR"].waitForExistence(timeout: 30),
                          "The store still holds the business: first-run setup didn't start")
            XCTAssertFalse(DemoApp.shows(DemoApp.businessName, in: app, timeout: 2), "The business's name is still shown")
        }
        // Setup starting proves only that the profile and the clients went.
        // Through setup, the rest of the sample business must be gone too.
        step("setup-again") {
            finishSetup(in: app)
            XCTAssertFalse(DemoApp.shows(DemoApp.routeName, in: app, timeout: 2), "Home still shows the deleted business's route")
        }
        let leftovers = [("Clients", DemoApp.aClient, "a client"), ("Routes", DemoApp.routeName, "the route"),
                         ("Documents", DemoApp.invoicedClient, "a document"), ("Schedule", DemoApp.todaysVisit, "a visit")]
        for (tab, text, what) in leftovers {
            step("no-\(tab.lowercased())-left") {
                DemoApp.openTab(tab, in: app)
                Shots.wait(for: app.navigationBars[tab])
                XCTAssertFalse(DemoApp.shows(text, in: app, timeout: 3), "\(tab) still shows \(what) of the deleted business")
            }
        }
        step("no-jobs-left") {
            DemoApp.openTab("Home", in: app)
            let jobs = app.buttons["Jobs"].firstMatch
            for _ in 0..<6 where !jobs.exists || !jobs.isHittable { app.swipeUp() }
            jobs.tap()
            Shots.wait(for: app.navigationBars["Jobs"])
            let left = DemoApp.routeStops.filter { DemoApp.shows($0, in: app, timeout: 1) }
            XCTAssertEqual(left, [], "Jobs still lists work of the deleted business")
        }
    }

    /// First-run setup from its welcome screen to Home, as a business that
    /// does lawn care only. `fromServices`: Lawn Care is already chosen.
    @MainActor
    private func finishSetup(in app: XCUIApplication, fromServices: Bool = false) {
        if !fromServices {
            Shots.tap("Skip", in: app)
            Shots.wait(for: app.staticTexts["What do you do?"])
            Shots.tap("Lawn Care", in: app)
        }
        Shots.tap("Continue", in: app)
        Shots.wait(for: app.staticTexts["Sales tax"])
        Shots.tap("Skip", in: app)
        Shots.tap("Continue", in: app)
        Shots.answerSystemPrompts()
        Shots.tap("Not Now", in: app)
        Shots.wait(for: app.navigationBars["Home"])
    }

    // MARK: Steps

    /// One step of a check: a failure inside is reported under its name,
    /// and the screen it ends on is saved. `settled: false` for the route
    /// screen, whose stop timer never stops changing.
    @MainActor
    private func step(_ name: String, settled: Bool = true, _ body: () -> Void) {
        stepNumber += 1
        stepName = name
        body()
        Shots.save(String(format: "%@-%02d-%@", check, stepNumber, name), settled: settled)
    }

    private enum KeptStore { case none, wiped, asLeft }

    /// The sample business. `kept`: its store in a file that lasts between
    /// launches (`-PlowRDemoKeepStore YES`), new for `.wiped`, as the last
    /// launch left it for `.asLeft`. `signedIn: false` launches without the
    /// sample sign-in, to see what the app does by itself.
    @MainActor
    private func launch(kept: KeptStore = .none, signedIn: Bool = true, pro: Bool = false, extra: [String] = [],
                        environment: [String: String] = [:]) -> XCUIApplication {
        var arguments = extra
        if kept != .none { arguments += ["-PlowRDemoKeepStore", "YES"] }
        if kept == .wiped { arguments += ["-PlowRDemoWipeStore", "YES"] }
        let app: XCUIApplication
        if signedIn {
            app = Shots.launch(pro: pro, extra: arguments, environment: environment)
        } else {
            app = XCUIApplication()
            app.launchArguments = ["-PlowRDemoOffline", "YES"] + arguments
            app.launch()
        }
        self.app = app
        return app
    }

    // MARK: The route screen

    @MainActor
    private func expectCurrentStop(_ number: Int, _ client: String, done: Int, in app: XCUIApplication,
                                   file: StaticString = #filePath, line: UInt = #line) {
        let count = DemoApp.routeStops.count
        XCTAssertTrue(DemoApp.shows("Stop \(number) of \(count)", in: app, timeout: 30),
                      "The route screen isn't on stop \(number) of \(count)", file: file, line: line)
        XCTAssertTrue(DemoApp.shows("NOW · STOP \(number)", in: app), "Stop \(number) isn't the current stop", file: file, line: line)
        XCTAssertTrue(app.staticTexts[client].firstMatch.waitForExistence(timeout: 5), "\(client) isn't on the route screen", file: file, line: line)
        XCTAssertTrue(DemoApp.shows("\(done) done", in: app), "The route screen doesn't say \(done) done", file: file, line: line)
    }

    /// Taps the route screen's main button once it can be tapped (it is
    /// held off for a moment after each stop).
    @MainActor
    private func completeStop(in app: XCUIApplication, label: String = "Complete Stop", file: StaticString = #filePath, line: UInt = #line) {
        let button = app.buttons[label].firstMatch
        XCTAssertTrue(button.waitForExistence(timeout: 10), "No \(label) button", file: file, line: line)
        let enabled = XCTNSPredicateExpectation(predicate: NSPredicate(format: "isEnabled == true"), object: button)
        XCTAssertEqual(XCTWaiter.wait(for: [enabled], timeout: 10), .completed, "\(label) never became tappable", file: file, line: line)
        button.tap()
    }

    // MARK: Jobs

    /// Home → Jobs, showing today only (the sample business has older jobs).
    @MainActor
    private func openTodaysJobs(in app: XCUIApplication) {
        DemoApp.openTab("Home", in: app)
        let jobs = app.buttons["Jobs"].firstMatch
        for _ in 0..<6 where !jobs.exists || !jobs.isHittable { app.swipeUp() }
        jobs.tap()
        Shots.wait(for: app.navigationBars["Jobs"])
        Shots.tap("Filter Jobs", in: app)
        Shots.tap("Today", in: app)
        Thread.sleep(forTimeInterval: 1)
    }

    /// The route's clients that have a job listed on the Jobs screen,
    /// sorted, each as many times as it has a row: two jobs for one client
    /// are two entries.
    @MainActor
    private func jobsListed(in app: XCUIApplication) -> [String] {
        DemoApp.routeStops.flatMap { client -> [String] in
            guard DemoApp.shows(client, in: app, timeout: 2) else { return [] }
            let rows = app.buttons.matching(NSPredicate(format: "label CONTAINS %@", client)).count
            return Array(repeating: client, count: max(rows, 1))
        }.sorted()
    }

    /// Whether the Jobs screen's summary counts this many jobs: its "Jobs"
    /// row, read as one element ("Jobs, 5", or "Jobs" with the value 5) or
    /// as the text "Jobs" with the figure as the very next text.
    @MainActor
    private func jobCount(_ count: Int, in app: XCUIApplication) -> Bool {
        guard let snapshot = try? app.snapshot() else { return false }
        var texts: [(label: String, value: String)] = []
        func gather(_ element: any XCUIElementSnapshot) {
            if !element.label.isEmpty { texts.append((element.label, element.value as? String ?? "")) }
            element.children.forEach { gather($0) }
        }
        gather(snapshot)
        return texts.indices.contains { index in
            let text = texts[index]
            if text.label == "Jobs, \(count)" || (text.label == "Jobs" && text.value == "\(count)") { return true }
            return text.label == "Jobs" && index + 1 < texts.count && texts[index + 1].label == "\(count)"
        }
    }

    // MARK: Money

    /// The money in a form's row named so: in the row's own label
    /// ("Paid, $53.00") or the first figure after its title.
    @MainActor
    private func sheetFigure(_ name: String, in app: XCUIApplication) -> String? {
        var labels: [String] = []
        func gather(_ element: any XCUIElementSnapshot) {
            if !element.label.isEmpty { labels.append(element.label) }
            element.children.forEach(gather)
        }
        guard let snapshot = try? app.snapshot() else { return nil }
        gather(snapshot)
        func money(in text: String) -> String? {
            text.range(of: #"\$[0-9,]+\.[0-9]{2}"#, options: .regularExpression).map { String(text[$0]) }
        }
        if let joined = labels.first(where: { $0.hasPrefix(name + ",") }), let figure = money(in: joined) { return figure }
        guard let title = labels.firstIndex(of: name) else { return nil }
        return labels[(title + 1)...].prefix(3).compactMap { money(in: $0) }.first
    }

    /// The whole-dollar figure of the tile or row labelled "<name>: $1,234".
    @MainActor
    private func dollars(_ name: String, in app: XCUIApplication, file: StaticString = #filePath, line: UInt = #line) -> Int {
        let tile = app.descendants(matching: .any).matching(NSPredicate(format: "label BEGINSWITH %@", name + ": ")).firstMatch
        guard tile.waitForExistence(timeout: 10), let figure = Int(tile.label.dropFirst(name.count + 2).filter(\.isNumber)) else {
            XCTFail("No figure labelled \(name)", file: file, line: line)
            return -1
        }
        return figure
    }

    // MARK: Appearance

    /// Home, each tab, a client, the route, an invoice, Settings and the
    /// route in progress, saved one by one.
    @MainActor
    private func walkMainScreens(in app: XCUIApplication, check: @MainActor (String) -> Void = { _ in }) {
        step("home") {
            Shots.wait(for: app.navigationBars["Home"], timeout: 30)
            check("home")
        }
        step("home-lower") { app.swipeUp() }
        step("clients") {
            DemoApp.openTab("Clients", in: app)
            Shots.wait(for: app.navigationBars["Clients"])
            check("clients")
        }
        step("client-page") {
            Shots.tap(DemoApp.aClient, in: app)
            Shots.wait(for: app.navigationBars["Client"])
        }
        step("routes") {
            DemoApp.openTab("Routes", in: app)
            Shots.wait(for: app.navigationBars["Routes"])
        }
        step("route-page") {
            Shots.tap(DemoApp.routeName, in: app)
            // Not its navigation bar: at the largest text sizes the title is in the page.
            Shots.wait(for: app.buttons["Start Route"])
            expectReachable("Start Route", in: app)
        }
        step("documents") {
            DemoApp.openTab("Documents", in: app)
            Shots.wait(for: app.navigationBars["Documents"])
            check("documents")
        }
        step("invoice") {
            // Its row may be below the fold at the largest text sizes.
            let row = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", DemoApp.invoicedClient)).firstMatch
            for _ in 0..<5 where !row.waitForExistence(timeout: 3) { app.swipeUp() }
            row.tap()
            Shots.waitForInvoicePage(in: app)
            XCTAssertTrue(DemoApp.shows("Payments", in: app, timeout: 20), "The invoice didn't open")
        }
        step("schedule") {
            DemoApp.openTab("Schedule", in: app)
            Shots.wait(for: app.navigationBars["Schedule"])
        }
        step("settings") {
            DemoApp.openTab("Home", in: app)
            Shots.tap("Settings", in: app)
            Shots.wait(for: app.navigationBars["Settings"])
            check("settings")
        }
        step("settings-lower") { app.swipeUp() }
        step("route-running", settled: false) {
            Shots.tap("Done", in: app)
            DemoApp.openTab("Routes", in: app)
            Shots.tap("Start Route", in: app)
            Shots.answerSystemPrompts()
            XCTAssertTrue(DemoApp.shows("Stop 1 of \(DemoApp.routeStops.count)", in: app, timeout: 30), "The route didn't start")
            expectReachable("Complete Stop", in: app)
        }
    }

    /// The button named so is on screen, uncovered and big enough to tap
    /// (44 points each way), in whatever appearance and text size this is.
    /// Colour and legibility are still for the screenshot's reader.
    @MainActor
    private func expectReachable(_ label: String, in app: XCUIApplication, file: StaticString = #filePath, line: UInt = #line) {
        let button = app.buttons[label].firstMatch
        guard button.waitForExistence(timeout: 10) else { return XCTFail("No \(label) button", file: file, line: line) }
        XCTAssertTrue(button.isHittable, "\(label) is off screen or covered", file: file, line: line)
        XCTAssertTrue(button.frame.width >= 44 && button.frame.height >= 44, "\(label) is smaller than a tap: \(button.frame.size)", file: file, line: line)
        XCTAssertTrue(app.frame.contains(button.frame), "\(label) runs off the screen: \(button.frame)", file: file, line: line)
    }

    // MARK: Wording

    /// Fails if any label, value or placeholder on the screen has snow-only
    /// wording. "PlowR" itself is not a match. A list holds only the rows
    /// on screen, so the screen is read, scrolled and read again until a
    /// swipe brings nothing new. `backToTop: false` for a sheet, where a
    /// pull at the top would close it; `scrolls: false` for the route
    /// screen, whose timer never reads the same twice.
    @MainActor
    private func expectNoSnowWording(in app: XCUIApplication, on screen: String, scrolls: Bool = true, backToTop: Bool = true,
                                     file: StaticString = #filePath, line: UInt = #line) {
        Thread.sleep(forTimeInterval: 1)
        var all: Set<String> = []
        var swipes = 0
        while true {
            guard let snapshot = try? app.snapshot() else { return XCTFail("Couldn't read the \(screen) screen", file: file, line: line) }
            var texts: [String] = []
            func gather(_ element: any XCUIElementSnapshot) {
                texts += [element.label, element.title, element.placeholderValue ?? "", element.value as? String ?? ""]
                element.children.forEach { gather($0) }
            }
            gather(snapshot)
            let new = Set(texts.filter { !$0.isEmpty }).subtracting(all)
            all.formUnion(new)
            guard scrolls, !new.isEmpty, swipes < 10 else { break }
            app.swipeUp()
            swipes += 1
            Thread.sleep(forTimeInterval: 0.7)
        }
        if backToTop { for _ in 0..<swipes { app.swipeDown() } }
        XCTAssertGreaterThan(all.count, 5, "Hardly anything was read from the \(screen) screen", file: file, line: line)
        let found = all.filter { QAWording.isSnowOnly($0) }
        XCTAssertTrue(found.isEmpty, "Snow wording on \(screen) for a lawn-only business: \(found.sorted())", file: file, line: line)
    }
}

/// The invoice `makeDraftInvoice` makes: one $50 service and 6% tax.
private enum QAInvoice {
    static let total = "$53.00"
    static let wholeDollars = 53
    /// With Salting / Ice Melt ($25) added, for the preview checks.
    static let totalWithSalting = "$79.50"
}

/// What `-PlowRDemoQA YES` adds to the sample business (`DemoLaunch.seedQARecords`
/// in the app), as the checks of 2.1's screens expect to read it.
private enum QARecords {
    static let argument = ["-PlowRDemoQA", "YES"]
    /// Who Send Reminders lists. Marcus Hale: the sample's $254.40 invoice,
    /// due 15 days ago, and another for $127.20, due 40 days ago; a third
    /// for $42.40 isn't due yet and isn't in the total.
    static let overdue = [(name: "Marcus Hale", owed: "$381.60", late: "2 overdue invoices, oldest 40 days late"),
                          (name: "Tom Brewer", owed: "$95.40", late: "1 overdue invoice, 5 days late")]
    /// Dana Whitfield's contract, begun 20 days ago and still running.
    static let contract = "Season Plowing"
    /// Their jobs, in days back from today: a day each side of the
    /// contract's start (20 back) and of the last 30 days' (29 back).
    static let jobsDaysBack = [3, 10, 17, 19, 21, 24, 29, 30, 60]
    static let visitsInContract = jobsDaysBack.filter { $0 <= 20 }.count
    static let visitsLast30Days = jobsDaysBack.filter { $0 <= 29 }.count
    /// The label one of Dana Whitfield's photos already has.
    static let photoLabel = "Ice"
    /// Today's visit that `schedule-invoiced` leaves alone.
    static let otherVisitToday = "Tom Brewer"
    /// Those on or after January 1, by this Mac's calendar: the simulator's.
    static func visitsThisYear(now: Date = .now, calendar: Calendar = .current) -> Int {
        jobsDaysBack.filter { back in
            calendar.date(byAdding: .day, value: -back, to: now).map { calendar.isDate($0, equalTo: now, toGranularity: .year) } ?? false
        }.count
    }
}

/// A time zone where it is about `hour` o'clock right now, for a launch
/// whose screen depends on the hour (the route's date). The app is launched
/// with `TZ` set to it; nothing in the app is changed to make this work.
private struct QAClock {
    let zoneName: String
    private let calendar: Calendar

    init(hour: Int, now: Date = .now) {
        var utc = Calendar(identifier: .gregorian)
        utc.timeZone = TimeZone(identifier: "UTC") ?? .current
        // Hours east of UTC, between -11 and 12.
        var offset = (hour - utc.component(.hour, from: now) + 24) % 24
        if offset > 12 { offset -= 24 }
        // POSIX names run backwards: Etc/GMT-3 is three hours east.
        zoneName = offset == 0 ? "Etc/GMT" : "Etc/GMT\(offset > 0 ? "-" : "+")\(abs(offset))"
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: zoneName) ?? .current
        self.calendar = calendar
    }

    private func day(_ daysAgo: Int) -> Date { calendar.date(byAdding: .day, value: -daysAgo, to: .now) ?? .now }
    private var style: Date.FormatStyle {
        Date.FormatStyle(locale: Locale(identifier: "en_US"), calendar: calendar, timeZone: calendar.timeZone)
    }

    /// "Friday, December 11": how the route screen's date reads to a test.
    func spoken(daysAgo: Int) -> String { day(daysAgo).formatted(style.weekday(.wide).month(.wide).day()) }
    /// "Fri, Dec 11": a choice in the Route Date question.
    func short(daysAgo: Int) -> String { day(daysAgo).formatted(style.weekday(.abbreviated).month(.abbreviated).day()) }
}

private enum QASignIn {
    /// Only the sign-in screen says this.
    static let text = "Your data is kept in your private iCloud"
}

enum QAWording {
    /// Words only a snow business should meet. Matched as whole words, so
    /// "PlowR" is not "plow".
    static let pattern = #"\b(snow\w*|plow|plows|plowed|plowing|salt\w*|shovel\w*|ice melt|de-?ic\w*|storm\w*|blizzard\w*)\b"#

    static func isSnowOnly(_ text: String) -> Bool {
        text.range(of: pattern, options: [.regularExpression, .caseInsensitive]) != nil
    }
}
