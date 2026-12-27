import XCTest

/// The everyday path on an iPhone, by touch: find lights, make a room, control
/// one light, compose and preview a Look, and find it again after a relaunch.
///
/// Each test launches the app over simulated lights and storage of its own
/// (`UITestFixture`), so nothing here can reach a real light, a microphone or
/// a person's saved rooms.
@MainActor
final class RoomSmokeTests: XCTestCase {
    private var app: XCUIApplication!
    private let patience: TimeInterval = 10

    override func setUp() async throws {
        continueAfterFailure = false
        app = XCUIApplication()
        app.launchEnvironment["LUMENDESK_UI_FIXTURE"] = UUID().uuidString
    }

    private func launch(_ scenario: String) {
        app.launchEnvironment["LUMENDESK_UI_SCENARIO"] = scenario
        app.launch()
    }

    // MARK: Finding things

    private func element(_ identifier: String) -> XCUIElement {
        app.descendants(matching: .any).matching(identifier: identifier).firstMatch
    }

    @discardableResult
    private func see(_ identifier: String, _ why: String = "", file: StaticString = #filePath, line: UInt = #line) -> XCUIElement {
        let found = element(identifier)
        XCTAssertTrue(found.waitForExistence(timeout: patience), "\(identifier) never appeared. \(why)", file: file, line: line)
        return found
    }

    /// Scrolls until an element can really be touched, then touches it.
    private func tap(_ identifier: String, file: StaticString = #filePath, line: UInt = #line) {
        let target = see(identifier, file: file, line: line)
        for _ in 0..<8 where !target.isHittable { app.swipeUp(velocity: .slow) }
        XCTAssertTrue(target.isHittable, "\(identifier) can't be reached", file: file, line: line)
        target.tap()
    }

    private func value(_ identifier: String) -> String { see(identifier).value as? String ?? "" }

    private func wait(for identifier: String, toRead expected: String, file: StaticString = #filePath, line: UInt = #line) {
        let match = expectation(for: NSPredicate(format: "value CONTAINS %@", expected), evaluatedWith: see(identifier))
        XCTAssertEqual(XCTWaiter.wait(for: [match], timeout: patience), .completed,
                       "\(identifier) reads \(value(identifier)), not \(expected)", file: file, line: line)
    }

    private func dim(to position: CGFloat) {
        see("room-brightness").adjust(toNormalizedSliderPosition: position)
    }

    // MARK: Tests

    func testFreshLaunchToASavedLookAfterRelaunch() {
        launch("fresh")
        // Nothing is searched before it is asked for.
        XCTAssertTrue(see("try-sample-room").isHittable)
        tap("find-lights")
        for name in ["Bedside", "Lamp", "Shelf", "Desk"] { tap("add-\(name)") }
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
        dim(to: 0.2)
        let dimmed = expectation(for: NSPredicate(format: "value != %@", before), evaluatedWith: see("light-row-Bedside"))
        wait(for: [dimmed], timeout: patience)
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
        app.switches["composer-preview"].firstMatch.tap()
        let shown = expectation(for: NSPredicate(format: "label CONTAINS %@", "Shown on 1 of 1 light"),
                                evaluatedWith: see("composer-preview-status"))
        wait(for: [shown], timeout: patience)
        app.switches["composer-preview"].firstMatch.tap()
        let off = expectation(for: NSPredicate(format: "label BEGINSWITH %@", "Preview off"),
                              evaluatedWith: see("composer-preview-status"))
        wait(for: [off], timeout: patience)
        tap("composer-save")
        XCTAssertTrue(element("composer-save").waitForNonExistence(timeout: patience))
        wait(for: "light-row-Bedside", toRead: bedside)
        for name in ["Lamp", "Shelf", "Desk"] { XCTAssertEqual(value("light-row-\(name)"), before) }

        app.terminate()
        app.launch()
        tap("room-row-Bedroom")
        let look = app.buttons["Apply Reading"]
        XCTAssertTrue(look.waitForExistence(timeout: patience), "The saved Look didn't survive the relaunch")
    }

    func testARoomOpensEveryTimeItIsTapped() {
        launch("bedroom")
        for _ in 0..<2 {
            tap("room-row-Bedroom")
            see("room-dock")
            app.navigationBars["Bedroom"].buttons.firstMatch.tap()
            XCTAssertTrue(see("room-row-Bedroom").isHittable)
        }
        // From a light, Back lands on its room and not on the list.
        tap("room-row-Bedroom")
        tap("light-row-Bedside")
        tap("room-dock-open")
        XCTAssertTrue(app.navigationBars["Bedside"].waitForExistence(timeout: patience))
        app.navigationBars["Bedside"].buttons.firstMatch.tap()
        see("room-dock")
    }

    func testBackFromAPainterKeepsADraftAndAppliesNothing() {
        launch("bedroom")
        tap("room-row-Bedroom")
        tap("light-row-Strip")
        tap("room-dock-open")
        XCTAssertTrue(app.navigationBars["Strip"].waitForExistence(timeout: patience))
        let all = app.buttons["All"].firstMatch
        for _ in 0..<8 where !all.isHittable { app.swipeUp(velocity: .slow) }
        all.tap()
        let red = app.buttons["Paint Red"].firstMatch
        for _ in 0..<8 where !red.isHittable { app.swipeUp(velocity: .slow) }
        red.tap()
        app.navigationBars["Strip"].buttons.firstMatch.tap()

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
        tap("composer-close")
        let keep = app.buttons["Keep editing"].firstMatch
        XCTAssertTrue(app.buttons["Discard changes"].firstMatch.waitForExistence(timeout: patience))
        if keep.exists { keep.tap() } else { app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.1)).tap() }
        see("composer-save")
        tap("composer-close")
        app.buttons["Discard changes"].firstMatch.tap()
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
            app.navigationBars[page].buttons.firstMatch.tap()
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
        app.navigationBars["Bedside"].buttons.firstMatch.tap()
        XCTAssertEqual(value("light-row-Bedside"), output)
    }
}
