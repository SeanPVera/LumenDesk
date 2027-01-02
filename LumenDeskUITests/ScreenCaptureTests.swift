import XCTest

/// Keeps a picture of each main screen, at the default text size and at a very
/// large one. The checks here are only the ones a picture can't be trusted for:
/// that what a screen is for can be reached, and that a long name doesn't push
/// a row off the side. Each screen starts from its own launch and a failure
/// doesn't stop the rest, so one run shows everything.
final class ScreenCaptureTests: TouchTestCase {
    private let long = "Reading lamp behind the big green armchair by the window"

    func testScreensAtTheDefaultTextSize() {
        captureEverything("default")
        openBedroom()
        turn(.landscapeLeft)
        defer { XCUIDevice.shared.orientation = .portrait }
        XCTAssertTrue(see("room-brightness").isHittable)
        keep("default-14-landscape")
    }

    private func checkQuickLooksClearTheDock() {
        let dock = see("room-dock")
        for key in ["evening", "reading", "movie", "bright"] {
            let tile = see("quick-look-\(key)")
            XCTAssertTrue(tile.isHittable)
            XCTAssertLessThanOrEqual(tile.frame.maxY, dock.frame.minY + 1, "\(key) behind the dock")
            XCTAssertLessThanOrEqual(tile.frame.maxX, app.frame.width)
        }
    }

    func testQuickLooksClearTheDockAndColorOpensInPlace() {
        openBedroom()
        settle(0.6)
        checkQuickLooksClearTheDock()
        tap("orb-Bedside")
        tap("room-dock-controls")
        XCTAssertTrue(see("room-output-mode").exists)
        XCTAssertTrue(see("orb-Bedside").isHittable)
        XCTAssertTrue(see("room-brightness").isHittable)
        XCTAssertEqual(see("room-dock-title").label, "Bedside")
        keep("default-16-inline-color")
        tap("room-dock-controls")
        XCTAssertTrue(see("quick-look-bright").isHittable)
    }

    /// A phone on its side shows less page than the plan is tall, so the
    /// controls have to be brought into view and not just opened.
    func testColorOpensInViewOnItsSide() {
        openBedroom()
        turn(.landscapeLeft)
        defer { XCUIDevice.shared.orientation = .portrait }
        tap("room-dock-controls")
        let mode = see("room-output-mode")
        settle(1)
        keep("default-17-landscape-color")
        XCTAssertGreaterThan(mode.frame.minY, 0, "Color opened above the screen")
        XCTAssertLessThanOrEqual(mode.frame.maxY, see("room-dock").frame.minY + 1, "Color opened behind the dock")
    }

    func testMovieLookOnTheWholeRoom() {
        openBedroom()
        let before = value("light-row-Bedside")
        tap("quick-look-movie")
        wait("value != %@", before, for: "light-row-Bedside")
        see("room-dismiss-summary").tap()
        // A short phone may have scrolled to reach the shelf.
        tap("orb-Bedside")
        XCTAssertEqual(see("room-dock-title").label, "Bedside")
        settle(1)
        // The longer command status must not put the tiles behind the dimmer.
        keep("default-15-movie")
        checkQuickLooksClearTheDock()
    }

    func testScreensAtAVeryLargeTextSize() {
        app.launchArguments += ["-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityXL"]
        captureEverything("large")
    }

    private func captureEverything(_ size: String) {
        continueAfterFailure = true

        launch("bedroom")
        see("room-row-Bedroom")
        keep("\(size)-01-rooms")

        openBedroom()
        settle(0.6) // Allow the navigation push to finish before taking the picture.
        let slider = see("room-brightness")
        XCTAssertEqual(slider.elementType, .slider, "The room dimmer must remain an adjustable slider")
        XCTAssertTrue(slider.isHittable)
        keep("\(size)-02-room")
        tap("light-row-\(long)")
        let row = see("light-row-\(long)").frame
        XCTAssertGreaterThanOrEqual(row.minX, 0)
        XCTAssertLessThanOrEqual(row.maxX, app.frame.width - 40, "The long name pushed Open light page off the side")
        XCTAssertTrue(see("room-brightness").isHittable)
        keep("\(size)-03-one-light")
        tap("room-dock-open")
        XCTAssertTrue(app.navigationBars[long].waitForExistence(timeout: patience))
        keep("\(size)-04-light-page")

        openBedroom()
        tap("compose")
        XCTAssertTrue(see("composer-save").isHittable)
        XCTAssertTrue(see("composer-close").isHittable)
        keep("\(size)-05-composer")
        tap("composer-include-\(long)")
        keep("\(size)-06-composer-lights")

        openBedroom()
        tap("light-row-Strip")
        tap("room-dock-open")
        XCTAssertTrue(app.navigationBars["Strip"].waitForExistence(timeout: patience))
        settle(1)
        keep("\(size)-07-strip")
        tap("All")
        keep("\(size)-08-painter")
        tap("Paint Red")
        keep("\(size)-08-painter-colours")

        openBedroom()
        tap("Live")
        XCTAssertTrue(see("live-start").isHittable)
        keep("\(size)-09-live")

        launch("bedroom")
        tap("Settings")
        XCTAssertTrue(app.navigationBars["Settings"].waitForExistence(timeout: patience))
        keep("\(size)-10-settings")
        tap("settings-Network")
        tap("pair-nanoleaf")
        XCTAssertTrue(see("pairing-action").isHittable)
        keep("\(size)-11-pairing")

        app.launchEnvironment["LUMENDESK_UI_FIXTURE"] = UUID().uuidString
        launch("fresh")
        XCTAssertTrue(see("find-lights").exists)
        keep("\(size)-12-first-launch")
        tap("find-lights")
        tap("add-Bedside")
        XCTAssertTrue(see("setup-continue").isHittable)
        keep("\(size)-13-find-lights")
    }

    private func openBedroom() {
        launch("bedroom")
        tap("room-row-Bedroom")
        see("room-dock")
    }
}
