import XCTest

/// The one check that the app starts and its main screens open: launched as
/// the seeded demo business, kept off iCloud (`DemoApp`), every tab is
/// reached and the app is still running afterwards.
///
/// Not part of the `PlowR` scheme, so neither `scripts/test.sh` nor CI runs
/// it: `scripts/test.sh --ui` does (the `PlowRUITests` scheme).
final class SmokeTests: XCTestCase {
    override func setUp() {
        continueAfterFailure = false
    }

    @MainActor
    func testEveryTabOpensAndTheAppKeepsRunning() {
        let app = DemoApp.launch()
        let launched = Date()

        // Each tab, with something only that tab shows for the demo business.
        // Home is where the app opens.
        let home = app.navigationBars["Home"]
        XCTAssertTrue(home.waitForExistence(timeout: 30), "Home never showed: \(app.debugDescription)")
        XCTAssertTrue(DemoApp.shows(DemoApp.businessName, in: app), "Home doesn't name the demo business")

        DemoApp.openTab("Clients", in: app)
        XCTAssertTrue(app.navigationBars["Clients"].waitForExistence(timeout: 10))
        XCTAssertTrue(DemoApp.shows(DemoApp.aClient, in: app), "The demo business's clients aren't listed")

        DemoApp.openTab("Routes", in: app)
        XCTAssertTrue(app.navigationBars["Routes"].waitForExistence(timeout: 10))
        XCTAssertTrue(DemoApp.shows(DemoApp.routeName, in: app), "The demo business's route isn't listed")

        DemoApp.openTab("Documents", in: app)
        XCTAssertTrue(app.navigationBars["Documents"].waitForExistence(timeout: 10))
        XCTAssertTrue(DemoApp.shows(DemoApp.invoicedClient, in: app), "The demo business's invoices aren't listed")

        DemoApp.openTab("Schedule", in: app)
        XCTAssertTrue(app.navigationBars["Schedule"].waitForExistence(timeout: 10))
        XCTAssertTrue(DemoApp.shows(DemoApp.todaysVisit, in: app), "Today's demo visits aren't on the Schedule")

        DemoApp.openTab("Home", in: app)
        XCTAssertTrue(home.waitForExistence(timeout: 10))

        // A launch that reaches iCloud without the entitlement is ended by
        // the system two or three seconds in, sometimes after the tabs have
        // shown: only an app still in front well after that has passed.
        let settle = 8 - Date().timeIntervalSince(launched)
        if settle > 0 { Thread.sleep(forTimeInterval: settle) }
        XCTAssertEqual(app.state, .runningForeground, "PlowR stopped running after launch")
        XCTAssertTrue(app.tabBars.buttons["Home"].exists)
    }
}
