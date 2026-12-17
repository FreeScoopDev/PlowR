import XCTest

/// What the help screenshots share: how the app is launched for them, taps
/// by visible label (the app has no accessibility identifiers), and saving
/// the screen once it has stopped changing.
enum Shots {
    /// Where the images go: `PLOWR_SHOT_DIR`, a folder on the Mac (a
    /// simulator's test runner can write there). Nil when not taking any.
    static var directory: URL? {
        ProcessInfo.processInfo.environment["PLOWR_SHOT_DIR"].flatMap { $0.isEmpty ? nil : URL(fileURLWithPath: $0) }
    }

    /// The sample business, with Home's "iCloud sync may be off" card
    /// (an offline launch always has it) already hidden.
    @MainActor
    static func launch(pro: Bool = false, extra: [String] = [], environment: [String: String] = [:]) -> XCUIApplication {
        let app = DemoApp.launch(extra: ["-iCloudWarningDismissed", "localOnly"] + (pro ? ["-PlowRDemoPro", "YES"] : []) + extra,
                                 environment: environment)
        // The plan is read just after launch: a Pro screen tapped before that is still locked.
        if pro { Thread.sleep(forTimeInterval: 2) }
        return app
    }

    /// A brand-new business, in first-run setup.
    @MainActor
    static func launchNewBusiness() -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = ["-PlowRDemoNew", "YES", "-PlowRDemoOffline", "YES", "-iCloudWarningDismissed", "localOnly"]
        app.launch()
        return app
    }

    @MainActor
    static func wait(for element: XCUIElement, timeout: TimeInterval = 20, file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertTrue(element.firstMatch.waitForExistence(timeout: timeout), "Never showed: \(element)", file: file, line: line)
    }

    /// Taps the button with this label, or failing that the text that reads so,
    /// or the row whose label holds it.
    @MainActor
    static func tap(_ label: String, in app: XCUIApplication, file: StaticString = #filePath, line: UInt = #line) {
        let button = app.buttons[label].firstMatch
        if button.waitForExistence(timeout: 10) { return button.tap() }
        let text = app.staticTexts[label].firstMatch
        if text.waitForExistence(timeout: 3) { return text.tap() }
        // A row that is one button, its texts joined into the label.
        let row = app.buttons.matching(NSPredicate(format: "label CONTAINS %@", label)).firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 3), "Nothing to tap named \(label)", file: file, line: line)
        row.tap()
    }

    /// Scrolls down until a button with this label is on screen and can be
    /// tapped. A list only builds the rows near the screen, so a row below
    /// the bottom edge isn't there to find until it's scrolled to.
    @MainActor
    static func scroll(to label: String, in app: XCUIApplication, file: StaticString = #filePath, line: UInt = #line) {
        let button = app.buttons.matching(NSPredicate(format: "label == %@ OR label BEGINSWITH %@", label, label + ",")).firstMatch
        for _ in 0..<8 where !button.exists || !button.isHittable { app.swipeUp() }
        XCTAssertTrue(button.exists && button.isHittable, "Couldn't scroll to \(label)", file: file, line: line)
    }

    /// Flips a switch. In a form the switch's element is the whole row, and a
    /// tap in its middle lands on the label: the control is at the trailing end.
    @MainActor
    static func flip(_ label: String, in app: XCUIApplication, file: StaticString = #filePath, line: UInt = #line) {
        // By its label, or as a row whose switch reads its other texts too
        // ("Snow Plowing, $50.00").
        let toggle = app.switches.matching(NSPredicate(format: "label == %@ OR label BEGINSWITH %@", label, label + ",")).firstMatch
        XCTAssertTrue(toggle.waitForExistence(timeout: 10), "No switch named \(label)", file: file, line: line)
        let before = toggle.value as? String
        toggle.coordinate(withNormalizedOffset: CGVector(dx: 0.92, dy: 0.5)).tap()
        if (toggle.value as? String) == before { toggle.tap() }
    }

    /// An open invoice's page, ready to be read and tapped: its first PDF is
    /// written, so Share Invoice is a button rather than "Unavailable".
    /// Asked again after Mark Sent or a payment it says only that the page
    /// is up and answering: the button stays ready while a new PDF is drawn,
    /// so it's no proof of the redraw (`PDFKitViewTests` is).
    @MainActor
    static func waitForInvoicePage(in app: XCUIApplication, file: StaticString = #filePath, line: UInt = #line) {
        let share = app.buttons.matching(NSPredicate(format: "label == %@ AND NOT (value == %@)", "Share Invoice", "Unavailable")).firstMatch
        XCTAssertTrue(share.waitForExistence(timeout: 30), "The invoice's page never had its PDF ready to share", file: file, line: line)
    }

    /// From the recap: End Route, and its question when stops are left.
    @MainActor
    static func endRouteFromRecap(in app: XCUIApplication, stopsLeft: Bool) {
        let recap = app.navigationBars["Route Recap"]
        // The recap's End Route is at the foot of its list, and only there
        // once scrolled to; the route screen's own is behind the recap.
        let buttons = app.buttons.matching(NSPredicate(format: "label == %@", "End Route"))
        for _ in 0..<6 where !buttons.element(boundBy: buttons.count - 1).isHittable { app.swipeUp() }
        buttons.element(boundBy: buttons.count - 1).tap()
        if stopsLeft {
            let alert = app.alerts.firstMatch
            wait(for: alert, timeout: 5)
            alert.buttons["End Route"].tap()
        }
        let gone = XCTNSPredicateExpectation(predicate: NSPredicate(format: "exists == false"), object: recap)
        XCTAssertEqual(XCTWaiter.wait(for: [gone], timeout: 15), .completed, "The recap never closed")
        wait(for: app.navigationBars["Home"])
    }

    /// iOS's own permission alerts (notifications, location, opening a link),
    /// allowed, for as long as they keep coming.
    @MainActor
    static func answerSystemPrompts() {
        let springboard = XCUIApplication(bundleIdentifier: "com.apple.springboard")
        for _ in 0..<4 {
            let alert = springboard.alerts.firstMatch
            guard alert.waitForExistence(timeout: 3) else { return }
            let wanted = ["Allow While Using App", "Allow", "Open", "Change to Always Allow", "OK"]
            guard let button = wanted.map({ alert.buttons[$0] }).first(where: { $0.exists }) else {
                return XCTFail("An alert nobody expected: \(alert.debugDescription)")
            }
            button.tap()
        }
    }

    /// Saves the screen as `<name>.png` once two captures a second apart
    /// match (animations done, map tiles in); fails after 30 s of change.
    /// `settled: false` saves it as it is after a moment, for a screen that
    /// never stops changing (the route screen's stop timer).
    @MainActor
    static func save(_ name: String, settled: Bool = true, file: StaticString = #filePath, line: UInt = #line) {
        guard let directory else { return XCTFail("PLOWR_SHOT_DIR is not set", file: file, line: line) }
        Thread.sleep(forTimeInterval: 1.5)
        var last = XCUIScreen.main.screenshot().pngRepresentation
        for _ in 0..<(settled ? 30 : 0) {
            Thread.sleep(forTimeInterval: 1)
            let now = XCUIScreen.main.screenshot().pngRepresentation
            if now == last {
                do {
                    try now.write(to: directory.appendingPathComponent("\(name).png"))
                } catch {
                    XCTFail("Couldn't save \(name): \(error)", file: file, line: line)
                }
                return
            }
            last = now
        }
        guard settled else {
            do {
                try last.write(to: directory.appendingPathComponent("\(name).png"))
            } catch {
                XCTFail("Couldn't save \(name): \(error)", file: file, line: line)
            }
            return
        }
        XCTFail("\(name): the screen never stopped changing", file: file, line: line)
    }
}
