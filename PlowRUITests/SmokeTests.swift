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

/// The app delegate and scene delegate added for crew invites
/// (`CrewSceneDelegate`) must leave links to SwiftUI: a request link still
/// opens the New Lead screen over the tabs, as it did before.
final class LinkTests: XCTestCase {
    override func setUp() {
        continueAfterFailure = false
    }

    @MainActor
    func testARequestLinkStillOpensNewLead() throws {
        let app = DemoApp.launch()
        XCTAssertTrue(app.navigationBars["Home"].waitForExistence(timeout: 30), "Home never showed")
        // A request link, with invented details.
        let link = "plowr://lead#n=Jamie%20Rivera&p=603-555-0199&a=14%20Elm%20St&s=Mowing&v=1"
        app.open(try XCTUnwrap(URL(string: link)))
        Shots.answerSystemPrompts()
        XCTAssertTrue(app.navigationBars["New Lead"].waitForExistence(timeout: 15), "The link didn't open New Lead")
        XCTAssertEqual(app.state, .runningForeground)
    }
}
