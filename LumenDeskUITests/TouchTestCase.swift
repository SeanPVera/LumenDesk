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

    func element(_ identifier: String) -> XCUIElement {
        app.descendants(matching: .any).matching(identifier: identifier).firstMatch
    }

    @discardableResult
    func see(_ identifier: String, _ why: String = "", file: StaticString = #filePath, line: UInt = #line) -> XCUIElement {
        let found = element(identifier)
        XCTAssertTrue(found.waitForExistence(timeout: patience), "\(identifier) never appeared. \(why)", file: file, line: line)
        return found
    }

    /// Bars that stay put while the page scrolls under them, each with the
    /// controls that sit on it. XCTest calls a row hittable even when one of
    /// these is on top of it, and the tap then lands on the bar.
    private static let pinned: [String: Set<String>] = [
        "room-dock": ["room-dock", "room-dock-title", "room-dock-open", "room-power-on", "room-power-off",
                      "room-brightness", "room-live-indicator"],
        "composer-preview": ["composer-preview", "composer-preview-status"],
        "setup-continue": ["setup-continue"],
        "live-start": ["live-start"],
        "live-keep": ["live-keep", "live-stop"],
        "pairing-action": ["pairing-action"]
    ]

    private func isReachable(_ target: XCUIElement, _ name: String) -> Bool {
        guard target.isHittable else { return false }
        for (identifier, controls) in Self.pinned where !controls.contains(name) {
            let bar = element(identifier)
            // The bar's own padding starts a little above its first control.
            if bar.exists, bar.frame.height > 0, target.frame.midY > bar.frame.minY - 12 { return false }
        }
        return true
    }

    /// Scrolls until an element can really be touched, then touches it.
    func tap(_ target: XCUIElement, _ name: String, file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertTrue(target.waitForExistence(timeout: patience), "\(name) never appeared", file: file, line: line)
        for _ in 0..<12 where !isReachable(target, name) {
            // Past it already? Come back.
            if target.frame.midY < app.frame.height * 0.25 {
                app.swipeDown(velocity: .slow)
            } else {
                app.swipeUp(velocity: .slow)
            }
        }
        XCTAssertTrue(isReachable(target, name), "\(name) can't be reached", file: file, line: line)
        target.tap()
    }

    func tap(_ identifier: String, file: StaticString = #filePath, line: UInt = #line) {
        tap(element(identifier), identifier, file: file, line: line)
    }

    /// A labelled switch only answers on the switch itself.
    func flip(_ identifier: String, file: StaticString = #filePath, line: UInt = #line) {
        see(identifier, file: file, line: line)
            .coordinate(withNormalizedOffset: CGVector(dx: 0.93, dy: 0.5)).tap()
    }

    func value(_ identifier: String) -> String { see(identifier).value as? String ?? "" }

    func wait(_ format: String, _ argument: String, for identifier: String, file: StaticString = #filePath, line: UInt = #line) {
        let target = see(identifier, file: file, line: line)
        let match = expectation(for: NSPredicate(format: format, argument), evaluatedWith: target)
        XCTAssertEqual(XCTWaiter.wait(for: [match], timeout: patience), .completed,
                       "\(identifier) reads \u{201C}\(target.label)\u{201D} / \u{201C}\(value(identifier))\u{201D}", file: file, line: line)
    }

    /// The navigation bar's own Back button.
    func goBack(from title: String, file: StaticString = #filePath, line: UInt = #line) {
        let bar = app.navigationBars[title]
        XCTAssertTrue(bar.waitForExistence(timeout: patience), "\(title) isn\u{2019}t open", file: file, line: line)
        bar.buttons.firstMatch.tap()
    }
}
