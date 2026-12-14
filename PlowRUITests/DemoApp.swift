import XCTest

/// PlowR as the UI tests launch it: the seeded demo business
/// (`-PlowRDemo YES`, see `DemoLaunch` in the app), kept off iCloud with a
/// store in memory (`-PlowRDemoOffline YES`), so every launch starts from the
/// same business and nothing depends on an iCloud account, the App Store or
/// the weather service (the maps still load their tiles when there is a network).
enum DemoApp {
    /// What the demo business holds (`SampleData` in the app).
    static let businessName = "Summit Ridge Grounds"
    static let aClient = "Dana Whitfield"
    static let routeName = "Monday North Side"
    /// The route's stops, in order.
    static let routeStops = ["Dana Whitfield", "Marcus Hale", "Ellen Park", "Sam Ortega", "Tom Brewer"]
    /// The client whose invoice is overdue.
    static let invoicedClient = "Marcus Hale"
    /// A client with a visit today who is not on the route.
    static let todaysVisit = "Pat Calloway"

    /// Launches the demo business. `offline: false` leaves iCloud on: only
    /// for showing that the smoke test fails when the app is ended.
    /// `environment` is added to the app's own (`TZ`, for a check that
    /// depends on the hour).
    @MainActor
    static func launch(offline: Bool = true, extra: [String] = [], environment: [String: String] = [:]) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchEnvironment.merge(environment) { _, new in new }
        app.launchArguments = ["-PlowRDemo", "YES"] + (offline ? ["-PlowRDemoOffline", "YES"] : []) + extra
        app.launch()
        return app
    }

    /// Whether anything on screen is labelled with `text` (a row often reads
    /// as one element, its texts joined; a heading may be drawn in capitals),
    /// waiting up to `timeout`.
    @MainActor
    static func shows(_ text: String, in app: XCUIApplication, timeout: TimeInterval = 10) -> Bool {
        app.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS[c] %@", text))
            .firstMatch.waitForExistence(timeout: timeout)
    }

    @MainActor
    static func openTab(_ name: String, in app: XCUIApplication) {
        let tab = app.tabBars.buttons[name]
        XCTAssertTrue(tab.waitForExistence(timeout: 10), "No \(name) tab")
        tab.tap()
    }
}
