import XCTest

/// Walks the main screens and keeps a picture of each one, at the default text
/// size and at a very large one. The checks here are only the ones a picture
/// can't be trusted for: that what a screen is for can be reached, and that a
/// long name doesn't push a row off the side.
final class ScreenCaptureTests: TouchTestCase {
    func testScreensAtTheDefaultTextSize() {
        walk("default")
    }

    func testScreensAtAVeryLargeTextSize() {
        app.launchArguments += ["-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityXL"]
        walk("large")
    }

    private func walk(_ size: String) {
        launch("bedroom")
        see("room-row-Bedroom")
        keep("\(size)-1-rooms")
        tap("room-row-Bedroom")
        see("room-dock")
        keep("\(size)-2-room")

        let long = "Reading lamp behind the big green armchair by the window"
        tap("light-row-\(long)")
        let row = see("light-row-\(long)").frame
        XCTAssertGreaterThanOrEqual(row.minX, 0)
        XCTAssertLessThanOrEqual(row.maxX, app.frame.width - 40, "The long name pushed Open light page off the side")
        XCTAssertTrue(see("room-brightness").isHittable)
        keep("\(size)-3-one-light")
        tap("room-dock-open")
        XCTAssertTrue(app.navigationBars[long].waitForExistence(timeout: patience))
        keep("\(size)-4-light-page")
        goBack(from: long)

        tap("compose")
        XCTAssertTrue(see("composer-save").isHittable)
        XCTAssertTrue(see("composer-close").isHittable)
        keep("\(size)-5-composer")
        tap("composer-include-\(long)")
        keep("\(size)-6-composer-lights")
        tap("composer-close")
        tap(app.buttons["Discard changes"].firstMatch, "Discard changes")

        see("room-dock")
        app.swipeDown()
        app.swipeDown()
        tap(app.buttons["Live"].firstMatch, "Live")
        XCTAssertTrue(see("live-start").isHittable)
        keep("\(size)-7-live")
        app.terminate()

        app.launch()
        tap(app.buttons["Settings"].firstMatch, "Settings")
        see("settings-Network")
        keep("\(size)-8-settings")
        tap("settings-Network")
        tap(app.buttons["Pair a Nanoleaf controller"].firstMatch, "Pair")
        XCTAssertTrue(see("pairing-action").isHittable)
        keep("\(size)-9-pairing")
    }

    /// Attached whether or not the test passes, so somebody can look.
    private func keep(_ name: String) {
        let picture = XCTAttachment(screenshot: app.screenshot())
        picture.name = name
        picture.lifetime = .keepAlways
        add(picture)
    }
}
