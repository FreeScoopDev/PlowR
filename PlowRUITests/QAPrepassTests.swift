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

    // MARK: Appearance (screenshots for reading)

    /// The main screens in dark appearance. Asserts only that each opens.
    @MainActor func test_dark_mode() {
        XCUIDevice.shared.appearance = .dark
        walkMainScreens(in: launch())
    }

    /// The main screens at the largest accessibility text size. Asserts only
    /// that each opens.
    @MainActor func test_large_text() {
        walkMainScreens(in: launch(extra: ["-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityXXXL"]))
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
    private func launch(kept: KeptStore = .none, signedIn: Bool = true, extra: [String] = []) -> XCUIApplication {
        var arguments = extra
        if kept != .none { arguments += ["-PlowRDemoKeepStore", "YES"] }
        if kept == .wiped { arguments += ["-PlowRDemoWipeStore", "YES"] }
        let app: XCUIApplication
        if signedIn {
            app = Shots.launch(extra: arguments)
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
    private func walkMainScreens(in app: XCUIApplication) {
        step("home") { Shots.wait(for: app.navigationBars["Home"], timeout: 30) }
        step("home-lower") { app.swipeUp() }
        step("clients") {
            DemoApp.openTab("Clients", in: app)
            Shots.wait(for: app.navigationBars["Clients"])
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
