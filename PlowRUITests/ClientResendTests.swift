import XCTest

/// Client mode's Past Requests: Resend opens the share sheet with that
/// request's text, the first time it is tapped and for each request after.
/// Nothing is sent: the sheet is read and closed.
///
/// Run by `scripts/test.sh --ui ClientResendTests`, not by CI.
final class ClientResendTests: XCTestCase {
    /// Newest first. Four, so See All shows (Past Requests lists three).
    private static let businesses = ["Alder Grounds", "Birch Outdoor", "Cedar Yardworks", "Dogwood Services"]

    override func setUp() {
        continueAfterFailure = false
    }

    @MainActor
    func testResendOpensWithTheRequestTapped() throws {
        let app = try launchAsClient()
        XCTAssertTrue(app.staticTexts["Past Requests"].waitForExistence(timeout: 30), "The saved requests aren't listed")

        resend(0, in: app)   // the first tap since launch
        resend(1, in: app)   // a different request

        app.buttons["See All"].tap()
        XCTAssertTrue(app.navigationBars["All Requests"].waitForExistence(timeout: 10))
        resend(3, in: app)   // one only this list shows
        resend(0, in: app)
    }

    @MainActor
    func testFirstResendFromSeeAll() throws {
        let app = try launchAsClient()
        XCTAssertTrue(app.buttons["See All"].waitForExistence(timeout: 30), "The saved requests aren't listed")
        app.buttons["See All"].tap()
        XCTAssertTrue(app.navigationBars["All Requests"].waitForExistence(timeout: 10))
        resend(2, in: app)
    }

    /// Taps Resend on row `index`, checks the share sheet shows that
    /// request's text and no other's, and closes it.
    @MainActor
    private func resend(_ index: Int, in app: XCUIApplication) {
        let name = Self.businesses[index]
        app.buttons.matching(NSPredicate(format: "label == 'Resend'")).element(boundBy: index).tap()
        let shown = DemoApp.shows("Request for \(name)", in: app)
        let picture = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        picture.name = "resend \(name)"
        picture.lifetime = .keepAlways
        add(picture)
        XCTAssertTrue(shown, "Resend for \(name) didn't open the share sheet with its text")
        for other in Self.businesses where other != name {
            XCTAssertFalse(DemoApp.shows("Request for \(other)", in: app, timeout: 0), "The share sheet shows \(other)'s request")
        }
        let close = app.buttons["header.closeButton"]
        XCTAssertTrue(close.waitForExistence(timeout: 5), "No Close in the share sheet: \(app.debugDescription)")
        close.tap()
        XCTAssertTrue(close.waitForNonExistence(timeout: 10), "The share sheet didn't close")
    }

    /// A device already in client mode with requests saved. They go in as
    /// launch arguments, under the key older versions kept them in, which
    /// PlowR moves to its file when there is none yet.
    @MainActor
    private func launchAsClient() throws -> XCUIApplication {
        let requests = Self.businesses.map { name in
            ["id": UUID().uuidString, "businessName": name, "businessPhone": "603-555-0100", "category": "Lawn Care",
             "propertyAddress": "12 Sample Lane", "totalAreaSqFt": 1_200, "notes": "",
             "submittedAt": 780_000_000, "messageText": "Request for \(name)"] as [String: Any]
        }
        let data = try JSONSerialization.data(withJSONObject: requests)
        let hex = "<" + data.map { String(format: "%02x", $0) }.joined() + ">"
        let app = XCUIApplication()
        app.launchArguments = ["-PlowRDemoOffline", "YES", "-userRole", "client", "-clientWorkOrders", hex]
        app.launch()
        return app
    }
}
