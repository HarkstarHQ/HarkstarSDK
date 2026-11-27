import XCTest

/// The library's notification handling, on the Simulator, as a person meets it: banners shown, tapped
/// and opened.
///
/// Run by `scripts/check-ios.sh`, which sends a Firebase-shaped notification to the sample every few
/// seconds while these run (`xcrun simctl push`) — titled "Harkstar test", with a campaign and a
/// deeplink — and then checks the fake server heard each open. Nothing here sends one itself: a UI test
/// cannot.
final class NotificationTests: XCTestCase {
    private let springboard = XCUIApplication(bundleIdentifier: "com.apple.springboard")

    override func setUp() {
        continueAfterFailure = false
    }

    private func launch(_ arguments: [String] = []) -> XCUIApplication {
        let app = XCUIApplication()
        // The fake server, even on a Mac whose sample is set up for a real one.
        app.launchArguments = ["-fakeServer"] + arguments
        app.launch()
        allowNotifications(app)
        return app
    }

    /// Grants permission to notify the first time it is asked; after that, iOS asks no more.
    private func allowNotifications(_ app: XCUIApplication) {
        app.buttons["askPermission"].tap()
        let allow = springboard.alerts.buttons["Allow"]
        if allow.waitForExistence(timeout: 3) { allow.tap() }
    }

    /// A Harkstar notification's banner, whichever iOS draws it with.
    private func banner() -> XCUIElement {
        springboard.descendants(matching: .any)
            .matching(NSPredicate(format: "label CONTAINS[c] %@", "Harkstar test"))
            .firstMatch
    }

    /// Taps a Harkstar banner. One slides away by itself after a few seconds, so one that goes between
    /// being found and being tapped is followed by the next: notifications keep arriving.
    private func tapBanner(timeout: TimeInterval = 40) {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            let shown = banner()
            if shown.waitForExistence(timeout: 5), shown.isHittable {
                shown.tap()
                return
            }
        }
        XCTFail("no notification could be tapped")
    }

    /// Flips `showForegroundNotifications` off, and waits for banners already up to go by themselves.
    private func switchOffForeground(_ app: XCUIApplication) {
        let toggle = app.switches["showForeground"]
        // The switch itself, at the row's trailing edge: a tap on the label does not flip it.
        let control = toggle.switches.firstMatch.exists ? toggle.switches.firstMatch : toggle
        control.tap()
        if toggle.value as? String != "0" { toggle.coordinate(withNormalizedOffset: CGVector(dx: 0.9, dy: 0.5)).tap() }
        XCTAssertEqual(toggle.value as? String, "0")
        sleep(8)
    }

    /// Switches back on and sees a banner: proof notifications were arriving all along, so the quiet
    /// before it was the switch, not an empty sky.
    private func switchBackOn(_ app: XCUIApplication) {
        let toggle = app.switches["showForeground"]
        let control = toggle.switches.firstMatch.exists ? toggle.switches.firstMatch : toggle
        control.tap()
        if toggle.value as? String != "1" { toggle.coordinate(withNormalizedOffset: CGVector(dx: 0.9, dy: 0.5)).tap() }
        XCTAssertTrue(banner().waitForExistence(timeout: 15), "no notification arrived at all, so the quiet proved nothing")
    }

    private func waitFor(_ element: XCUIElement, labelContaining text: String, timeout: TimeInterval = 15) {
        let predicate = NSPredicate(format: "label CONTAINS[c] %@", text)
        let expectation = XCTNSPredicateExpectation(predicate: predicate, object: element)
        XCTAssertEqual(XCTWaiter.wait(for: [expectation], timeout: timeout), .completed, "\(element) never said \(text): \(element.label)")
    }

    /// Shown while the app is open, by the library's own delegate; tapped, its deeplink opens in the app.
    func testAForegroundNotificationShowsAndItsTapOpensTheDeeplink() {
        let app = launch()
        XCTAssertTrue(banner().waitForExistence(timeout: 30), "no notification was shown while the app was open")
        tapBanner()
        waitFor(app.staticTexts["lastLink"], labelContaining: "opened harkstarsample://promo")
    }

    /// The app sets its own notification delegate after Harkstar: both still hear the tap.
    func testTheAppsOwnDelegateStillHearsTheTap() {
        let app = launch(["-ownDelegate"])
        XCTAssertTrue(banner().waitForExistence(timeout: 30), "no notification was shown with the app's own delegate")
        tapBanner()
        waitFor(app.staticTexts["delegateNote"], labelContaining: "app delegate saw Harkstar test 1×")
        waitFor(app.staticTexts["lastLink"], labelContaining: "opened harkstarsample://promo")
    }

    /// The app's delegate set first, then a delegate wrapping Harkstar's — firebase_messaging's way — set
    /// after: the tap reaches the wrapper and the app's own delegate, and the library counts it.
    func testADelegateWrappingHarkstarsKeepsTheAppsInTheChain() {
        let app = launch(["-delegateFirst", "-wrapper"])
        tapBanner()
        // Each heard the tap exactly once: library → wrapper → library → the app's delegate.
        waitFor(app.staticTexts["delegateNote"], labelContaining: "app delegate saw Harkstar test 1×, wrapper 1×")
        waitFor(app.staticTexts["lastLink"], labelContaining: "opened harkstarsample://promo")
    }

    /// Switched off, nothing shows while open even when the app's own delegate would show it — though
    /// the delegate still hears each notification arrive.
    func testZSwitchedOffBeatsTheAppsOwnDelegate() {
        let app = launch(["-ownDelegate"])
        switchOffForeground(app)
        let heard = app.staticTexts["heardNote"].label
        XCTAssertFalse(banner().waitForExistence(timeout: 12), "the app's delegate showed a notification with the switch off")
        XCTAssertNotEqual(app.staticTexts["heardNote"].label, heard, "the app's delegate stopped hearing notifications")
        switchBackOn(app)
    }

    /// With `onDeeplink` set, the link goes to the app's router and the library opens nothing.
    func testOnDeeplinkRoutesTheLinkInstead() {
        let app = launch(["-routeLinks"])
        tapBanner()
        waitFor(app.staticTexts["lastLink"], labelContaining: "routed harkstarsample://promo")
    }

    /// A tap with the app in the background brings it forward and opens the deeplink.
    func testATapFromTheBackgroundOpensTheDeeplink() {
        let app = launch()
        XCUIDevice.shared.press(.home)
        tapBanner()
        XCTAssertTrue(app.wait(for: .runningForeground, timeout: 10))
        waitFor(app.staticTexts["lastLink"], labelContaining: "opened harkstarsample://promo")
    }

    /// Switched off, nothing shows while the app is open — though notifications keep arriving.
    func testZSwitchedOffNothingShowsWhileOpen() {
        let app = launch()
        switchOffForeground(app)
        XCTAssertFalse(banner().waitForExistence(timeout: 12), "a notification was shown with showForegroundNotifications off")
        switchBackOn(app)
    }
}
