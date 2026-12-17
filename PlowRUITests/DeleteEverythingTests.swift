import XCTest

/// Delete Everything while it waits for iCloud: the sample business, with
/// its quotes and invoices, is deleted, the app waits (an offline launch has
/// no iCloud, so `-PlowRDemoDeleteWait` stands one in that confirms after a
/// few seconds), and PlowR is still running and back at sign-in afterwards.
/// A screen left reading the deleted records during that wait stopped the
/// app on a real phone (`AccountErase`).
final class DeleteEverythingTests: XCTestCase {
    override func setUp() {
        continueAfterFailure = false
    }

    @MainActor
    func testDeleteEverythingWaitingForICloudKeepsRunning() {
        let app = DemoApp.launch(extra: ["-PlowRDemoDeleteWait", "6"])
        Shots.wait(for: app.navigationBars["Home"], timeout: 30)
        XCTAssertTrue(DemoApp.shows(DemoApp.businessName, in: app), "Home doesn't name the sample business")

        Shots.tap("Settings", in: app)
        Shots.wait(for: app.navigationBars["Settings"])
        let row = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "Delete Account & Data")).firstMatch
        for _ in 0..<12 where !row.exists || !row.isHittable { app.swipeUp() }
        row.tap()
        Shots.wait(for: app.navigationBars["Delete Account & Data"])
        // Below the bottom of the screen since Back Up to a File First was added.
        Shots.scroll(to: "Delete Everything", in: app)
        Shots.tap("Delete Everything", in: app)
        XCTAssertTrue(DemoApp.shows("This can't be undone", in: app), "No confirmation before deleting")
        // The row is still behind the confirmation: its button is the last.
        let buttons = app.buttons.matching(NSPredicate(format: "label == %@", "Delete Everything"))
        buttons.element(boundBy: buttons.count - 1).tap()

        XCTAssertTrue(DemoApp.shows("Removing your data from iCloud", in: app, timeout: 15),
                      "The wait for iCloud never showed (app state \(app.state.rawValue))")
        XCTAssertTrue(DemoApp.shows("Your data is kept in your private iCloud", in: app, timeout: 30),
                      "Not back at sign-in after Delete Everything (app state \(app.state.rawValue))")
        XCTAssertEqual(app.state, .runningForeground, "PlowR stopped during Delete Everything")
    }
}
