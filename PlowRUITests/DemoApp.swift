import XCTest

/// PlowR as the UI tests launch it: the seeded demo business
/// (`-PlowRDemo YES`, see `DemoLaunch` in the app), kept off iCloud with a
/// store in memory (`-PlowRDemoOffline YES`), so every launch starts from the
/// same business and nothing depends on an iCloud account or the network.
enum DemoApp {
    /// What the demo business holds (`SampleData` in the app).
    static let aClient = "Dana Whitfield"
    static let routeName = "Monday North Side"

    /// Launches the demo business. `offline: false` leaves iCloud on: only
    /// for showing that the smoke test fails when the app is ended.
    @MainActor
    static func launch(offline: Bool = true, extra: [String] = []) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = ["-PlowRDemo", "YES"] + (offline ? ["-PlowRDemoOffline", "YES"] : []) + extra
        app.launch()
        return app
    }

    @MainActor
    static func openTab(_ name: String, in app: XCUIApplication) {
        let tab = app.tabBars.buttons[name]
        XCTAssertTrue(tab.waitForExistence(timeout: 10), "No \(name) tab")
        tab.tap()
    }
}
