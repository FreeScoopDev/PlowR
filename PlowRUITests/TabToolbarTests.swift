import XCTest

/// Settings opens from every tab, upright and on its side. On an iPad the
/// tab bar sits in the navigation bar's row, so upright there is room for
/// only two of a tab's buttons: the rest go into the system's "More" menu,
/// which lists a button by its title. A button with a picture and no title
/// isn't listed (the gear was one until 2026-12-21, so an iPad held upright
/// had no way into Settings).
///
/// Worth running on an iPad as well as the iPhone the other UI tests use:
/// `PLOWR_UI_TEST_SIM=<an iPad's UDID> scripts/test.sh --ui TabToolbarTests`.
final class TabToolbarTests: XCTestCase {
    override func setUp() {
        continueAfterFailure = false
    }

    override func tearDown() {
        XCUIDevice.shared.orientation = .portrait
    }

    @MainActor
    func testSettingsOpensFromEveryTabUprightAndSideways() {
        let app = DemoApp.launch()
        XCTAssertTrue(app.navigationBars["Home"].waitForExistence(timeout: 30), "Home never showed")

        for orientation in [UIDeviceOrientation.portrait, .landscapeLeft] {
            XCUIDevice.shared.orientation = orientation
            let held = orientation == .portrait ? "upright" : "sideways"
            for tab in ["Home", "Clients", "Routes", "Documents", "Schedule"] {
                openTab(tab, in: app, where: held)
                XCTAssertTrue(app.navigationBars[tab].waitForExistence(timeout: 10), "\(tab) never showed, \(held)")
                openFromToolbar("Settings", in: app, where: "\(tab), \(held)")
                let settings = app.navigationBars["Settings"]
                XCTAssertTrue(settings.waitForExistence(timeout: 10), "Settings didn't open from \(tab), \(held)")
                settings.buttons["Done"].tap()
                XCTAssertTrue(settings.waitForNonExistence(timeout: 10), "Settings didn't close on \(tab), \(held)")
            }
        }
    }

    /// Taps a tab. An iPad's tab bar, in the navigation bar's row, isn't a
    /// tab bar to XCUITest, so there the tab is found as a button by name.
    @MainActor
    private func openTab(_ name: String, in app: XCUIApplication, where place: String) {
        let inTabBar = app.tabBars.buttons[name]
        if inTabBar.waitForExistence(timeout: 3) {
            inTabBar.tap()
            return
        }
        let tab = app.descendants(matching: .any)
            .matching(NSPredicate(format: "label == %@ AND (elementType == %d OR elementType == %d)",
                                  name, XCUIElement.ElementType.radioButton.rawValue,
                                  XCUIElement.ElementType.button.rawValue))
            .firstMatch
        XCTAssertTrue(tab.waitForExistence(timeout: 10), "No \(name) tab, \(place): \(app.debugDescription)")
        tab.tap()
    }

    /// Taps a toolbar button: in the bar when it is there, otherwise in the
    /// bar's "More" menu.
    @MainActor
    private func openFromToolbar(_ name: String, in app: XCUIApplication, where place: String) {
        let inBar = app.navigationBars.buttons[name]
        if inBar.waitForExistence(timeout: 3), inBar.isHittable {
            inBar.tap()
            return
        }
        let more = app.navigationBars.buttons["More"]
        XCTAssertTrue(more.waitForExistence(timeout: 5), "No \(name) button and no More menu on \(place)")
        more.tap()
        let inMenu = app.buttons[name]
        XCTAssertTrue(inMenu.waitForExistence(timeout: 5), "The More menu has no \(name) on \(place)")
        inMenu.tap()
    }
}
