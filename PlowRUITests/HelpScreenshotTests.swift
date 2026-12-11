import CoreLocation
import XCTest

/// Takes the help page's screenshots: each test drives the sample business to
/// one screen and saves it as `<file>.png`, where the test
/// `test_clients_client_page` saves `clients-client-page`.
///
/// Run by `scripts/help_screenshots.sh`, which sets `PLOWR_SHOT_DIR` (where
/// the images go), the simulator's status bar and appearance, and shrinks the
/// results into `docs/help/`. Without `PLOWR_SHOT_DIR` every test is skipped,
/// so a plain `scripts/test.sh --ui` takes no screenshots.
/// `docs/help/SCREENSHOTS.md` lists the screens that still can't be scripted.
final class HelpScreenshotTests: XCTestCase {
    override func setUpWithError() throws {
        continueAfterFailure = false
        try XCTSkipIf(Shots.directory == nil, "Screenshots are taken by scripts/help_screenshots.sh (PLOWR_SHOT_DIR)")
    }

    // MARK: Getting started (a brand-new business)

    @MainActor func test_start_welcome_to_plowr_setup() {
        let app = Shots.launchNewBusiness()
        Shots.wait(for: app.staticTexts["Welcome to PlowR"])
        Shots.save("start-welcome-to-plowr-setup")
    }

    @MainActor func test_start_what_do_you_do() {
        let app = Shots.launchNewBusiness()
        Shots.wait(for: app.staticTexts["Welcome to PlowR"])
        Shots.tap("Continue", in: app)
        Shots.wait(for: app.staticTexts["What do you do?"])
        Shots.save("start-what-do-you-do")
    }

    @MainActor func test_start_home_get_started_card() {
        let app = Shots.launchNewBusiness()
        Shots.wait(for: app.staticTexts["Welcome to PlowR"])
        // Setup's first three pages skipped; the alerts page has no Skip, and
        // its Continue asks for notifications and location.
        for _ in 0..<3 { Shots.tap("Skip", in: app) }
        Shots.tap("Continue", in: app)
        Shots.answerSystemPrompts()
        Shots.tap("Not Now", in: app)
        Shots.wait(for: app.navigationBars["Home"])
        XCTAssertTrue(DemoApp.shows("Get Started", in: app), "No Get Started card on Home")
        Shots.save("start-home-get-started-card")
    }

    // MARK: Adding clients

    @MainActor func test_clients_clients_tab_menu() {
        let app = Shots.launch()
        openAddClientsMenu(in: app)
        Shots.save("clients-clients-tab-menu")
    }

    @MainActor func test_clients_new_client_form() {
        let app = Shots.launch()
        openAddClientsMenu(in: app)
        Shots.tap("New Client", in: app)
        Shots.wait(for: app.navigationBars["New Client"])
        Shots.save("clients-new-client-form")
    }

    @MainActor func test_clients_client_page() {
        let app = Shots.launch()
        DemoApp.openTab("Clients", in: app)
        Shots.tap(DemoApp.aClient, in: app)
        Shots.wait(for: app.navigationBars["Client"])
        Shots.save("clients-client-page")
    }

    @MainActor func test_clients_import_from_spreadsheet() {
        let app = Shots.launch(pro: true)
        openAddClientsMenu(in: app)
        Shots.tap("Import from Spreadsheet", in: app)
        Shots.wait(for: app.navigationBars["Import from Spreadsheet"])
        Shots.save("clients-import-from-spreadsheet")
    }

    /// The file is handed over by the app (`-PlowRDemoImport YES`), since the
    /// system's picker can't be worked from a test; reading it and the
    /// preview are the real thing. Stops there: nothing is imported.
    @MainActor func test_clients_import_preview() {
        let app = Shots.launch(pro: true, extra: ["-PlowRDemoImport", "YES"])
        openAddClientsMenu(in: app)
        Shots.tap("Import from Spreadsheet", in: app)
        Shots.wait(for: app.navigationBars["Import from Spreadsheet"])
        Shots.tap("Choose a CSV File", in: app)
        XCTAssertTrue(DemoApp.shows("Client List.csv", in: app), "The file wasn't loaded")
        let importButton = app.buttons["Import 4 Clients"].firstMatch
        for _ in 0..<6 where !importButton.exists || !importButton.isHittable { app.swipeUp() }
        app.swipeUp()   // to the foot of the list
        Shots.wait(for: importButton, timeout: 5)
        XCTAssertTrue(DemoApp.shows("Duplicates (Skipped)", in: app), "The preview doesn't show the client PlowR already has")
        Shots.save("clients-import-preview")
    }

    @MainActor func test_clients_request_link_screen() {
        let app = Shots.launch(pro: true)
        Shots.wait(for: app.navigationBars["Home"])
        Shots.tap("Settings", in: app)
        Shots.wait(for: app.navigationBars["Settings"])
        Shots.tap("Request Link", in: app)
        Shots.wait(for: app.navigationBars["Request Link"])
        XCTAssertTrue(DemoApp.shows("Share Link", in: app), "The Request Link screen has no link to share")
        Shots.save("clients-request-link-screen")
    }

    @MainActor func test_clients_new_lead_from_a_request() throws {
        let app = Shots.launch()
        Shots.wait(for: app.navigationBars["Home"])
        // What a client's request link opens: invented details.
        let link = "plowr://lead#n=Jamie%20Rivera&p=603-555-0199&a=14%20Elm%20St%2C%20Claremont%2C%20NH&s=Snow%20Plowing&w=season&t=Corner%20lot&v=1"
        app.open(try XCTUnwrap(URL(string: link)))
        Shots.answerSystemPrompts()
        Shots.wait(for: app.navigationBars["New Lead"])
        Shots.save("clients-new-lead-from-a-request")
    }

    // MARK: Building a route

    @MainActor func test_routes_new_route_sheet() {
        let app = Shots.launch(pro: true)
        openNewRoute(in: app)
        Shots.save("routes-new-route-sheet")
    }

    @MainActor func test_routes_add_stops_client_picker() {
        let app = Shots.launch(pro: true)
        openNewRoute(in: app)
        Shots.tap("Add Stop", in: app)
        Shots.wait(for: app.navigationBars["Add Stops"])
        Shots.save("routes-add-stops-client-picker")
    }

    @MainActor func test_routes_route_page() {
        let app = Shots.launch()
        openRoutePage(in: app)
        Shots.save("routes-route-page")
    }

    @MainActor func test_routes_stop_sheet_expected_services() {
        let app = Shots.launch()
        openStopSheet(in: app)
        Shots.save("routes-stop-sheet-expected-services")
    }

    @MainActor func test_routes_only_on_this_route_choice() {
        let app = Shots.launch()
        openStopSheet(in: app)
        Shots.flip("Snow Plowing", in: app)
        Shots.tap("Save", in: app)
        Shots.wait(for: app.buttons["Only on This Route"])
        Shots.save("routes-only-on-this-route-choice")
    }

    @MainActor func test_routes_schedule_tab() {
        let app = Shots.launch()
        DemoApp.openTab("Schedule", in: app)
        Shots.wait(for: app.navigationBars["Schedule"])
        Shots.save("routes-schedule-tab")
    }

    @MainActor func test_routes_add_visit_recurrence() {
        let app = Shots.launch()
        DemoApp.openTab("Schedule", in: app)
        Shots.tap("Schedule Visit", in: app)
        Shots.wait(for: app.navigationBars["Schedule Visit"])
        let repeats = app.switches["Repeat"].firstMatch
        for _ in 0..<6 where !repeats.isHittable { app.swipeUp() }
        Shots.flip("Repeat", in: app)
        app.swipeUp()
        Shots.save("routes-add-visit-recurrence")
    }

    // MARK: Running a route

    @MainActor func test_run_start_route_on_home() {
        let app = Shots.launch()
        Shots.wait(for: app.navigationBars["Home"])
        Shots.wait(for: app.buttons["Start Route"])
        Shots.save("run-start-route-on-home")
    }

    @MainActor func test_run_route_screen_current_stop() {
        let app = Shots.launch(extra: ["-PlowRDemoRoute", "YES"])
        Shots.answerSystemPrompts()
        Shots.wait(for: app.buttons["Record Services"])
        Shots.save("run-route-screen-current-stop")
    }

    @MainActor func test_run_record_services() {
        let app = Shots.launch(extra: ["-PlowRDemoRoute", "YES"])
        Shots.answerSystemPrompts()
        Shots.tap("Record Services", in: app)
        Shots.wait(for: app.navigationBars["Record Services"])
        Shots.save("run-record-services")
    }

    /// PlowR is told it can text (`-PlowRDemoCanText YES`), which a simulator
    /// can't: the offer is the real one. Send Message is never tapped.
    @MainActor func test_run_notify_next_client() {
        // However the test ends: a place left set would reach the next one.
        addTeardownBlock { @MainActor in XCUIDevice.shared.location = nil }
        // At the first stop, so the prompt has a drive time to show.
        XCUIDevice.shared.location = XCUILocation(location: CLLocation(latitude: 43.378, longitude: -72.344))
        let app = Shots.launch(extra: ["-PlowRDemoRoute", "YES", "-PlowRDemoCanText", "YES"])
        Shots.answerSystemPrompts()
        if DemoApp.shows("Notify First Client?", in: app, timeout: 5) { Shots.tap("Cancel", in: app) }
        let complete = app.buttons["Complete Stop"].firstMatch
        Shots.wait(for: complete)
        complete.tap()
        XCTAssertTrue(DemoApp.shows("Notify Next Client?", in: app, timeout: 15), "The next client's text wasn't offered")
        Shots.wait(for: app.staticTexts[DemoApp.routeStops[1]])
        Shots.wait(for: app.buttons["Send Message"])
        Shots.save("run-notify-next-client")
        // End the route before the location is taken away. A route left
        // running leaves its job-site areas with iOS, which then opens PlowR
        // in the background for leaving one: without the demo's launch
        // arguments an unsigned build is ended for reaching iCloud, in the
        // middle of whichever test comes next.
        Shots.tap("Cancel", in: app)
        Shots.tap("End Route", in: app)
        Shots.wait(for: app.navigationBars["Route Recap"])
        Shots.endRouteFromRecap(in: app, stopsLeft: true)
        Thread.sleep(forTimeInterval: 2)
    }

    // MARK: Paths shared by several screens

    @MainActor private func openAddClientsMenu(in app: XCUIApplication) {
        DemoApp.openTab("Clients", in: app)
        Shots.wait(for: app.navigationBars["Clients"])
        Shots.tap("Add Clients", in: app)
        Shots.wait(for: app.buttons["New Client"])
    }

    @MainActor private func openNewRoute(in app: XCUIApplication) {
        DemoApp.openTab("Routes", in: app)
        Shots.wait(for: app.navigationBars["Routes"])
        Shots.tap("New Route", in: app)
        Shots.wait(for: app.navigationBars["New Route"])
    }

    @MainActor private func openRoutePage(in app: XCUIApplication) {
        DemoApp.openTab("Routes", in: app)
        Shots.tap(DemoApp.routeName, in: app)
        Shots.wait(for: app.navigationBars[DemoApp.routeName])
    }

    @MainActor private func openStopSheet(in app: XCUIApplication) {
        openRoutePage(in: app)
        app.swipeUp()   // the stops are below the map and the totals
        Shots.tap(DemoApp.aClient, in: app)
        Shots.wait(for: app.navigationBars["Stop"])
        XCTAssertTrue(DemoApp.shows("Expected Services", in: app), "The stop sheet has no Expected Services")
    }
}
