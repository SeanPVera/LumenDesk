import UIKit
import XCTest

/// What the touch tests share: an isolated launch, and finding and reaching
/// things the way a finger would.
///
/// Each test launches the app over simulated lights and storage of its own
/// (`UITestFixture`), so nothing here can reach a real light, a microphone or
/// a person's saved rooms.
@MainActor
class TouchTestCase: XCTestCase {
    private(set) var app: XCUIApplication!
    let patience: TimeInterval = 10

    override func setUp() async throws {
        continueAfterFailure = false
        app = XCUIApplication()
        app.launchEnvironment["LUMENDESK_UI_FIXTURE"] = UUID().uuidString
    }

    func launch(_ scenario: String) {
        app.launchEnvironment["LUMENDESK_UI_SCENARIO"] = scenario
        app.launch()
    }

    /// Attached whether or not the test passes, so somebody can look. Named
    /// for the device's width: "375pt-default-01-rooms". The whole screen,
    /// because a picture of the app alone is cropped in landscape.
    func keep(_ name: String) {
        let picture = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        picture.name = "\(Int(min(app.frame.width, app.frame.height)))pt-\(name)"
        picture.lifetime = .keepAlways
        add(picture)
    }

    func turn(_ orientation: UIDeviceOrientation) {
        XCUIDevice.shared.orientation = orientation
        let limit = Date().addingTimeInterval(patience)
        while (app.frame.width > app.frame.height) != orientation.isLandscape, Date() < limit { settle(0.3) }
        settle(1.5)
    }

    func settle(_ time: TimeInterval) { RunLoop.current.run(until: Date().addingTimeInterval(time)) }

    // MARK: Finding

    func element(_ identifier: String) -> XCUIElement {
        app.descendants(matching: .any).matching(identifier: identifier).firstMatch
    }

    @discardableResult
    func see(_ identifier: String, _ why: String = "", file: StaticString = #filePath, line: UInt = #line) -> XCUIElement {
        let found = element(identifier)
        XCTAssertTrue(found.exists || found.waitForExistence(timeout: patience),
                      "\(identifier) never appeared. \(why)", file: file, line: line)
        return found
    }

    func value(_ identifier: String) -> String { see(identifier).value as? String ?? "" }

    func wait(_ format: String, _ argument: String, for identifier: String, file: StaticString = #filePath, line: UInt = #line) {
        let target = see(identifier, file: file, line: line)
        let match = expectation(for: NSPredicate(format: format, argument), evaluatedWith: target)
        XCTAssertEqual(XCTWaiter.wait(for: [match], timeout: patience), .completed,
                       "\(identifier) reads \u{201C}\(target.label)\u{201D} / \u{201C}\(value(identifier))\u{201D}", file: file, line: line)
    }

    // MARK: Reaching

    /// Bars that stay put while the page scrolls under them, each with the
    /// controls that sit on it. XCTest calls a row hittable even when one of
    /// these is on top of it, and the tap then lands on the bar.
    private static let bottomBars: [String: Set<String>] = [
        "room-dock": ["room-dock", "room-dock-title", "room-dock-open", "room-power-on", "room-power-off",
                      "room-brightness", "room-dock-whole", "room-dock-lights", "room-dock-controls"],
        "composer-preview": ["composer-preview", "composer-preview-status"],
        "setup-continue": ["setup-continue"],
        "live-start": ["live-start"],
        "live-keep": ["live-keep", "live-stop"],
        "pairing-action": ["pairing-action"]
    ]
    private static let topBars: [String: Set<String>] = [
        "composer-name": ["composer-close", "composer-name", "composer-save"],
        "setup-cancel": ["setup-cancel"]
    ]

    /// One look at the screen: where something is, and the part of the page
    /// that no bar covers.
    private struct Sighting {
        var frame: CGRect?
        /// Known by what it says rather than by an identifier.
        var isByLabel = false
        /// On a bar itself, so nothing needs scrolling out of the way.
        var isOnBar = false
        var top: CGFloat = 0
        var bottom: CGFloat = 0
        var width: CGFloat = 0
        var height: CGFloat = 0

        var isReachable: Bool {
            guard let frame, frame.height > 0 else { return false }
            return isOnBar || (frame.midY > top && frame.midY < bottom)
        }
    }

    private func look(for name: String) -> Sighting {
        var sighting = Sighting()
        guard let screen = try? app.snapshot() else { return sighting }
        sighting.bottom = screen.frame.maxY
        sighting.height = screen.frame.height
        sighting.width = screen.frame.width
        sighting.isOnBar = Self.bottomBars.values.contains { $0.contains(name) } || Self.topBars.values.contains { $0.contains(name) }
        var byLabel: (frame: CGRect, isOnBar: Bool)?

        func visit(_ node: XCUIElementSnapshot, inNavigationBar: Bool) {
            let onBar = inNavigationBar || node.elementType == .navigationBar
            if node.frame.height > 0 {
                if node.elementType == .navigationBar { sighting.top = max(sighting.top, node.frame.maxY) }
                if node.elementType == .keyboard { sighting.bottom = min(sighting.bottom, node.frame.minY) }
                // Each bar's own padding starts a little beyond its controls.
                if Self.bottomBars[node.identifier] != nil { sighting.bottom = min(sighting.bottom, node.frame.minY - 12) }
                if Self.topBars[node.identifier] != nil { sighting.top = max(sighting.top, node.frame.maxY + 24) }
            }
            if sighting.frame == nil, node.identifier == name {
                sighting.frame = node.frame
                sighting.isOnBar = sighting.isOnBar || onBar
            } else if byLabel == nil, node.elementType == .button, node.label == name {
                byLabel = (node.frame, onBar)
            }
            for child in node.children { visit(child, inNavigationBar: onBar) }
        }
        visit(screen, inNavigationBar: false)

        if sighting.frame == nil, let byLabel {
            sighting.frame = byLabel.frame
            sighting.isByLabel = true
            sighting.isOnBar = sighting.isOnBar || byLabel.isOnBar
        }
        return sighting
    }

    /// Scrolls until something can really be touched, then touches it. The
    /// name is an identifier, or what a button says.
    func tap(_ name: String, file: StaticString = #filePath, line: UInt = #line) {
        var sighting = look(for: name)
        let arrival = Date().addingTimeInterval(4)
        while sighting.frame == nil, Date() < arrival {
            RunLoop.current.run(until: Date().addingTimeInterval(0.4))
            sighting = look(for: name)
        }
        for _ in 0..<16 where !sighting.isReachable {
            scroll(toward: sighting)
            sighting = look(for: name)
        }
        guard sighting.isReachable else {
            return XCTFail(sighting.frame == nil ? "\(name) never appeared" : "\(name) can\u{2019}t be reached", file: file, line: line)
        }
        let target = sighting.isByLabel ? app.buttons[name].firstMatch : element(name)
        XCTAssertTrue(target.isHittable, "\(name) is covered", file: file, line: line)
        target.tap()
    }

    /// Drags the page by its margin, where there is no slider or light to grab,
    /// and stops before letting go so it doesn't run on. Lazy rows don't exist
    /// until they are near the screen, so something not found is further down.
    private func scroll(toward sighting: Sighting) {
        let page = sighting.bottom - sighting.top
        let reach = max(60, page - 40)
        let wanted = sighting.frame.map { $0.midY - (sighting.top + sighting.bottom) / 2 } ?? reach * 0.7
        let distance = max(-reach, min(reach, abs(wanted) < 40 ? (wanted < 0 ? -40 : 40) : wanted))
        // The last strip of a screen without a Home button belongs to the
        // system: it can be tapped, but a drag from there never reaches the page.
        let start = distance > 0 ? min(sighting.bottom - 20, sighting.height - 50) : sighting.top + 20
        let origin = app.coordinate(withNormalizedOffset: .zero)
        let x = sighting.width - 9
        origin.withOffset(CGVector(dx: x, dy: start))
            .press(forDuration: 0.05, thenDragTo: origin.withOffset(CGVector(dx: x, dy: start - distance)),
                   withVelocity: .slow, thenHoldForDuration: 0.1)
    }

    /// A labelled switch only answers on the switch itself.
    func flip(_ identifier: String, file: StaticString = #filePath, line: UInt = #line) {
        see(identifier, file: file, line: line)
            .coordinate(withNormalizedOffset: CGVector(dx: 0.93, dy: 0.5)).tap()
    }

    /// Answers a question the app put over everything else.
    func answer(_ choice: String, file: StaticString = #filePath, line: UInt = #line) {
        let button = app.buttons[choice].firstMatch
        XCTAssertTrue(button.waitForExistence(timeout: patience), "Nothing offered \(choice)", file: file, line: line)
        button.tap()
    }

    /// The navigation bar's own Back button.
    func goBack(from title: String, file: StaticString = #filePath, line: UInt = #line) {
        let bar = app.navigationBars[title]
        XCTAssertTrue(bar.waitForExistence(timeout: patience), "\(title) isn\u{2019}t open", file: file, line: line)
        bar.buttons.firstMatch.tap()
    }
}
