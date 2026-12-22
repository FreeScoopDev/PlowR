import XCTest

/// A tab's toolbar buttons can all be reached, upright and on its side. On an
/// iPad the tab bar sits in the navigation bar's row, so upright there is
/// room for only two of a tab's buttons: the rest go into the system's
/// "More" menu, which lists a button by its title. A button with a picture
/// and no title isn't listed (the gear was one until 2026-12-21, so an iPad
/// held upright had no way into Settings).
///
/// `scripts/test.sh --ui` runs on an iPhone, where nothing overflows: the
/// first test passes there with or without titles, and the second is skipped.
/// Run both on an iPad when a tab's toolbar changes:
/// `PLOWR_UI_TEST_SIM=<an iPad's UDID> scripts/test.sh --ui TabToolbarTests`.
final class TabToolbarTests: XCTestCase {
    private static let tabs = ["Home", "Clients", "Routes", "Documents", "Schedule"]

    override func setUp() {
        continueAfterFailure = false
    }

    override func tearDown() {
        if Thread.isMainThread {
            MainActor.assumeIsolated { XCUIDevice.shared.orientation = .portrait }
        }
    }

    @MainActor
    func testSettingsOpensFromEveryTabUprightAndSideways() {
        let app = DemoApp.launch()
        XCTAssertTrue(app.navigationBars["Home"].waitForExistence(timeout: 30), "Home never showed")

        for orientation in [UIDeviceOrientation.portrait, .landscapeLeft] {
            XCUIDevice.shared.orientation = orientation
            let upright = orientation == .portrait
            let held = upright ? "upright" : "sideways"
            for tab in Self.tabs {
                openTab(tab, in: app, where: held)
                // Sideways every button fits, on an iPhone and an iPad: the
                // gear must be in the bar itself.
                openFromToolbar("Settings", in: app, where: "\(tab), \(held)", menuAllowed: upright)
                let settings = app.navigationBars["Settings"]
                XCTAssertTrue(settings.waitForExistence(timeout: 10), "Settings didn't open from \(tab), \(held)")
                settings.buttons["Done"].tap()
                XCTAssertTrue(settings.waitForNonExistence(timeout: 10), "Settings didn't close on \(tab), \(held)")
            }
        }
    }

    /// What the More menu holds on an iPad held upright does what it does in
    /// the bar: Help opens its sheet and a tab's + opens what it adds. Search
    /// still pushes the search screen.
    @MainActor
    func testAnUprightIPadsMoreMenuWorks() throws {
        try XCTSkipUnless(UIDevice.current.userInterfaceIdiom == .pad,
                          "Only an iPad's tab bar crowds the toolbar: run on one with PLOWR_UI_TEST_SIM")
        let app = DemoApp.launch()
        XCTAssertTrue(app.navigationBars["Home"].waitForExistence(timeout: 30), "Home never showed")
        XCUIDevice.shared.orientation = .portrait

        for tab in Self.tabs {
            openTab(tab, in: app, where: "upright")
            openFromToolbar("Help", in: app, where: tab)
            let help = app.navigationBars["Help"]
            XCTAssertTrue(help.waitForExistence(timeout: 10), "Help didn't open from \(tab)")
            help.buttons["Done"].tap()
            XCTAssertTrue(help.waitForNonExistence(timeout: 10), "Help didn't close on \(tab)")
        }

        openTab("Schedule", in: app, where: "upright")
        openFromToolbar("Schedule Visit", in: app, where: "Schedule")
        let visit = app.navigationBars["Schedule Visit"]
        XCTAssertTrue(visit.waitForExistence(timeout: 10), "Schedule Visit didn't open from Schedule")
        visit.buttons["Cancel"].tap()

        openTab("Clients", in: app, where: "upright")
        openFromToolbar("Add Clients", in: app, where: "Clients")
        XCTAssertTrue(app.buttons["Import from Spreadsheet"].waitForExistence(timeout: 10),
                      "Add Clients showed no choices on Clients")
        // Away from the menu, to close it.
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.3, dy: 0.9)).tap()
        XCTAssertTrue(app.buttons["Import from Spreadsheet"].waitForNonExistence(timeout: 5), "The menu stayed open")

        // Last, because the search screen hides the tabs. Search is one of
        // the two buttons that stay in the bar on Routes; only Clients and
        // Documents move it into the menu, beside their own list's Search
        // button, which this can't tell apart: that one is checked by hand.
        openTab("Routes", in: app, where: "upright")
        openFromToolbar("Search", in: app, where: "Routes")
        XCTAssertTrue(app.searchFields["Search Clients, Documents, Routes, Jobs"].waitForExistence(timeout: 10),
                      "Search didn't open from Routes")
    }

    /// Taps a tab and waits for its screen. An iPad's tab bar, in the
    /// navigation bar's row, isn't a tab bar to XCUITest, so there the tab is
    /// found as a button by name.
    @MainActor
    private func openTab(_ name: String, in app: XCUIApplication, where place: String) {
        let inTabBar = app.tabBars.buttons[name]
        if inTabBar.waitForExistence(timeout: 3) {
            inTabBar.tap()
        } else {
            let tab = app.descendants(matching: .any)
                .matching(NSPredicate(format: "label == %@ AND (elementType == %d OR elementType == %d)",
                                      name, XCUIElement.ElementType.radioButton.rawValue,
                                      XCUIElement.ElementType.button.rawValue))
                .firstMatch
            XCTAssertTrue(tab.waitForExistence(timeout: 10), "No \(name) tab, \(place): \(app.debugDescription)")
            tab.tap()
        }
        XCTAssertTrue(app.navigationBars[name].waitForExistence(timeout: 10), "\(name) never showed, \(place)")
    }

    /// Taps a toolbar button: in the bar when it is there, otherwise (where
    /// `menuAllowed`) in the bar's "More" menu.
    @MainActor
    private func openFromToolbar(_ name: String, in app: XCUIApplication, where place: String,
                                 menuAllowed: Bool = true) {
        let inBar = app.navigationBars.buttons[name].firstMatch
        if inBar.waitForExistence(timeout: menuAllowed ? 3 : 10) {
            // A turn can leave the bar settling for a moment.
            let hittable = XCTNSPredicateExpectation(predicate: NSPredicate(format: "isHittable == true"), object: inBar)
            XCTAssertEqual(XCTWaiter().wait(for: [hittable], timeout: 5), .completed,
                           "\(name) is in the bar but can't be tapped on \(place)")
            inBar.tap()
            return
        }
        XCTAssertTrue(menuAllowed, "\(name) isn't in the bar on \(place)")
        let more = app.navigationBars.buttons["More"].firstMatch
        XCTAssertTrue(more.waitForExistence(timeout: 5), "No \(name) button and no More menu on \(place)")
        more.tap()
        let inMenu = app.buttons[name].firstMatch
        XCTAssertTrue(inMenu.waitForExistence(timeout: 5), "The More menu has no \(name) on \(place)")
        inMenu.tap()
    }
}
