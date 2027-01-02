import UIKit
import XCTest

/// The split-view side of the app: a room, one light, its page and back, and
/// the Composer, on an iPad each way up. An iPhone never shows this layout.
final class TabletTests: TouchTestCase {
    override func setUp() async throws {
        try XCTSkipUnless(UIDevice.current.userInterfaceIdiom == .pad, "Only an iPad shows the split view")
        try await super.setUp()
    }

    override func tearDown() async throws {
        XCUIDevice.shared.orientation = .portrait
    }

    func testARoomAndOneLightInPortrait() { walk(.portrait, "portrait") }
    func testARoomAndOneLightInLandscape() { walk(.landscapeLeft, "landscape") }

    func testRotationKeepsThePairAndTheirLevels() {
        launch("bedroom")
        turn(.portrait)
        openBedroom()
        tap("begin-select")
        tap("light-row-Bedside")
        tap("light-row-Lamp")
        let before = value("room-brightness")
        let levels = ["Bedside", "Lamp", "Shelf"].map { value("light-row-\($0)") }
        turn(.landscapeLeft)
        XCTAssertEqual(value("room-brightness"), before)
        XCTAssertEqual(["Bedside", "Lamp", "Shelf"].map { value("light-row-\($0)") }, levels)
        XCTAssertTrue(see("light-row-Bedside").isSelected)
        XCTAssertTrue(see("light-row-Lamp").isSelected)
        XCTAssertFalse(see("light-row-Shelf").isSelected)
        keep("landscape-05-two-lights")
    }

    private func walk(_ orientation: UIDeviceOrientation, _ name: String) {
        launch("bedroom")
        turn(orientation)
        openBedroom()
        XCTAssertTrue(see("begin-select").isHittable)
        if orientation.isLandscape {
            XCTAssertTrue(see("room-row-Bedroom").isHittable, "Choosing a room put the list away")
        }
        keep("\(name)-01-room")

        let before = value("light-row-Lamp")
        tap("light-row-Bedside")
        see("room-brightness").adjust(toNormalizedSliderPosition: 0.2)
        wait("value != %@", before, for: "light-row-Bedside")
        for other in ["Lamp", "Shelf", "Strip"] { XCTAssertEqual(value("light-row-\(other)"), before, "\(other) was changed too") }
        keep("\(name)-02-one-light")

        // In and out of the light more than once, and back to its room.
        for _ in 0..<2 {
            tap("Open Bedside\u{2019}s page")
            // Only a light's page has this button, unlike its power and name.
            XCTAssertTrue(app.buttons["Back to Bedroom"].firstMatch.waitForExistence(timeout: patience), "The light\u{2019}s page didn\u{2019}t open")
            keep("\(name)-03-light-page")
            answer("Back to Bedroom")
            see("begin-select", "Back from a light should land on its room")
        }

        tap("compose")
        XCTAssertTrue(see("composer-save").isHittable)
        XCTAssertTrue(see("composer-close").isHittable)
        keep("\(name)-04-composer")
    }

    /// The sidebar starts hidden when the iPad is upright.
    private func openBedroom() {
        let row = element("room-row-Bedroom")
        if !row.waitForExistence(timeout: 3) || !row.isHittable {
            let toggle = app.buttons.matching(NSPredicate(format: "identifier == %@ OR label CONTAINS[c] %@", "ToggleSidebar", "sidebar")).firstMatch
            XCTAssertTrue(toggle.waitForExistence(timeout: patience), "No way to the list of rooms")
            toggle.tap()
        }
        tap("room-row-Bedroom")
        // Upright, the list lies over the room until it is put away.
        if !element("begin-select").isHittable {
            app.coordinate(withNormalizedOffset: CGVector(dx: 0.9, dy: 0.5)).tap()
        }
    }
}
