import XCTest

/// The everyday path on an iPhone, by touch: find lights, make a room, control
/// one light, compose and preview a Look, and find it again after a relaunch.
final class RoomSmokeTests: TouchTestCase {
    func testFreshLaunchToASavedLookAfterRelaunch() {
        launch("fresh")
        // Nothing is searched before it is asked for.
        XCTAssertTrue(see("try-sample-room").isHittable)
        tap("find-lights")
        // Straight away, while the search is still running, as people do.
        for name in ["Bedside", "Lamp", "Shelf", "Desk"] { tap("add-\(name)") }
        for name in ["Bedside", "Lamp", "Shelf", "Desk"] {
            XCTAssertEqual(value("add-\(name)"), "Added", "A tap meant for \(name) went somewhere else")
        }
        tap("setup-continue")
        let room = see("new-room-name")
        room.tap()
        room.typeText("Bedroom\n")
        tap("setup-continue")
        tap("setup-continue")

        // Open room really opens it.
        see("room-dock-title", "Setup left the room list showing")
        XCTAssertTrue(app.navigationBars["Bedroom"].waitForExistence(timeout: patience))

        let before = value("light-row-Lamp")
        tap("light-row-Bedside")
        XCTAssertEqual(see("room-dock-title").label, "Bedside")
        see("room-brightness").adjust(toNormalizedSliderPosition: 0.2)
        wait("value != %@", before, for: "light-row-Bedside")
        for name in ["Lamp", "Shelf", "Desk"] { XCTAssertEqual(value("light-row-\(name)"), before, "\(name) was changed too") }
        let bedside = value("light-row-Bedside")

        tap("compose")
        let name = see("composer-name")
        name.tap()
        name.press(forDuration: 1.2)
        if app.menuItems["Select All"].waitForExistence(timeout: 2) { app.menuItems["Select All"].tap() }
        name.typeText("Reading\n")
        XCTAssertEqual(value("composer-include-Bedside"), "Included")
        XCTAssertEqual(value("composer-include-Lamp"), "Not included")

        // Preview exactly the light that was chosen, then take it back.
        flip("composer-preview")
        wait("label CONTAINS %@", "Shown on 1 of 1 light", for: "composer-preview-status")
        flip("composer-preview")
        wait("label BEGINSWITH %@", "Preview off", for: "composer-preview-status")
        tap("composer-save")
        XCTAssertTrue(element("composer-save").waitForNonExistence(timeout: patience))
        wait("value == %@", bedside, for: "light-row-Bedside")
        for name in ["Lamp", "Shelf", "Desk"] { XCTAssertEqual(value("light-row-\(name)"), before) }

        app.terminate()
        app.launch()
        tap("room-row-Bedroom")
        let look = app.buttons["Apply Reading"]
        XCTAssertTrue(look.waitForExistence(timeout: patience), "The saved Look didn't survive the relaunch")
    }

    func testQuickLookStaysOnTheFocusedLight() {
        launch("bedroom")
        tap("room-row-Bedroom")
        tap("orb-Bedside")
        XCTAssertEqual(see("room-dock-title").label, "Bedside")
        let before = value("light-row-Bedside")
        let others = ["Lamp", "Shelf", "Strip", "Reading lamp behind the big green armchair by the window"]
        let untouched = others.map { value("light-row-\($0)") }
        tap("quick-look-movie")
        wait("value != %@", before, for: "light-row-Bedside")
        XCTAssertEqual(others.map { value("light-row-\($0)") }, untouched)
        XCTAssertEqual(see("room-dock-title").label, "Bedside")
    }

    func testGroupFocusAndReturnToWholeRoom() {
        launch("bedroom")
        tap("room-row-Bedroom")
        tap("begin-select")
        XCTAssertEqual(see("room-dock-title").label, "No lights selected")
        XCTAssertFalse(element("room-brightness").exists)
        tap("light-row-Bedside")
        XCTAssertEqual(see("room-dock-title").label, "Bedside")
        tap("light-row-Lamp")
        wait("label BEGINSWITH %@", "2 of ", for: "room-dock-title")
        let untouched = value("light-row-Shelf")
        see("room-brightness").adjust(toNormalizedSliderPosition: 0.2)
        wait("value != %@", untouched, for: "light-row-Bedside")
        XCTAssertEqual(value("light-row-Lamp"), value("light-row-Bedside"))
        XCTAssertEqual(value("light-row-Shelf"), untouched)
        tap("room-dock-whole")
        wait("label BEGINSWITH %@", "Whole room", for: "room-dock-title")
        XCTAssertTrue(see("begin-select").exists)
    }

    func testARoomOpensEveryTimeItIsTapped() {
        launch("bedroom")
        for _ in 0..<2 {
            tap("room-row-Bedroom")
            see("room-dock")
            goBack(from: "Bedroom")
            XCTAssertTrue(see("room-row-Bedroom").isHittable)
        }
        // From a light, Back lands on its room and not on the list. More than
        // once, because a dropped push only shows after some coming and going.
        tap("room-row-Bedroom")
        tap("light-row-Bedside")
        for _ in 0..<3 {
            tap("room-dock-open")
            goBack(from: "Bedside")
            see("room-dock")
        }
    }

    func testBackFromAPainterKeepsADraftAndAppliesNothing() {
        launch("bedroom")
        tap("room-row-Bedroom")
        tap("light-row-Strip")
        tap("room-dock-open")
        XCTAssertTrue(app.navigationBars["Strip"].waitForExistence(timeout: patience))
        tap("All")
        tap("Paint Red")
        goBack(from: "Strip")

        see("room-dock")
        tap("room-dock-open")
        XCTAssertTrue(app.staticTexts["Draft \u{00B7} not on the light"].firstMatch.waitForExistence(timeout: patience),
                      "Back should leave the paint as a draft")
    }

    func testClosingTheComposerWithChangesAsksFirst() {
        launch("bedroom")
        tap("room-row-Bedroom")
        tap("compose")
        tap("composer-include-Lamp")
        XCTAssertEqual(value("composer-include-Lamp"), "Not included")
        tap("composer-close")
        answer("Keep editing")
        see("composer-save")
        tap("composer-close")
        answer("Discard changes")
        see("room-dock")
    }

    func testEverySettingsPageCanBeReachedAndLeft() {
        launch("bedroom")
        let settings = app.buttons["Settings"].firstMatch
        XCTAssertTrue(settings.waitForExistence(timeout: patience))
        settings.tap()
        for page in ["General", "Live privacy", "Backup", "Sample Room", "Network", "Debug log"] {
            tap("settings-\(page)")
            XCTAssertTrue(app.navigationBars[page].waitForExistence(timeout: patience), page)
            XCTAssertTrue(app.buttons["settings-done"].firstMatch.isHittable, "Done is covered on \(page)")
            goBack(from: page)
        }
        app.buttons["settings-done"].firstMatch.tap()
        XCTAssertTrue(see("room-row-Bedroom").isHittable)
    }

    /// A scroll that starts on a light, or on the brightness track, is only a
    /// scroll.
    func testScrollingFromALightOrASliderChangesNothing() {
        launch("bedroom")
        tap("room-row-Bedroom")
        let orb = see("orb-Bedside")
        let output = value("light-row-Bedside")
        let title = see("room-dock-title").label
        let start = orb.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
        start.press(forDuration: 0.02, thenDragTo: start.withOffset(CGVector(dx: 0, dy: -220)))
        XCTAssertEqual(value("light-row-Bedside"), output)
        XCTAssertEqual(see("room-dock-title").label, title)

        tap("light-row-Bedside")
        tap("room-dock-open")
        XCTAssertTrue(app.navigationBars["Bedside"].waitForExistence(timeout: patience))
        app.swipeUp()
        app.swipeDown()
        goBack(from: "Bedside")
        XCTAssertEqual(value("light-row-Bedside"), output)
    }
}
