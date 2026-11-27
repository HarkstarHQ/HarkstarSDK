import XCTest

/// A real push, through Firebase and APNs, from a real Harkstar, to the React Native sample — run by
/// hand, not by `scripts/check-react-native.sh`, and skipped unless asked for:
///
/// ```
/// TEST_RUNNER_HARKSTAR_REAL_PUSH=1 TEST_RUNNER_HARKSTAR_APP=<bundle id> xcodebuild test \
///   -project samples/react-native/e2e/HarkstarRNUITests.xcodeproj -scheme HarkstarRNUITests \
///   -destination 'id=<simulator>' -only-testing:HarkstarRNUITests/RNRealPushTests
/// ```
///
/// The sample must be built against the real server (`harkstar.local.json` with `apiKey` and
/// `endpoint`) and installed. It signs in as alice, leaves the app, and waits — fifteen minutes at
/// most — for a notification whose title contains `HARKSTAR_PUSH_TITLE` ("RN real push" unless set):
/// send one to alice from Harkstar meanwhile. It photographs the banner and, held open, its image;
/// taps it; and sees the deeplink reach the app's router.
final class RNRealPushTests: XCTestCase {
    private let springboard = XCUIApplication(bundleIdentifier: "com.apple.springboard")

    override func setUp() {
        continueAfterFailure = false
    }

    func testARealPushArrivesAndRoutes() throws {
        let environment = ProcessInfo.processInfo.environment
        try XCTSkipUnless(environment["HARKSTAR_REAL_PUSH"] == "1", "a real push is run by hand")
        let title = environment["HARKSTAR_PUSH_TITLE"] ?? "RN real push"

        let app = XCUIApplication(bundleIdentifier: environment["HARKSTAR_APP"] ?? "com.harkstar.sample")
        app.launch()
        let ask = app.buttons["askPermission"]
        XCTAssertTrue(ask.waitForExistence(timeout: 60), "the sample's screen never appeared")
        ask.tap()
        let allow = springboard.alerts.buttons["Allow"]
        if allow.waitForExistence(timeout: 3) { allow.tap() }
        app.buttons["signIn"].tap()
        // Long enough for the identify — and with it the push token — to be sent.
        sleep(8)
        XCUIDevice.shared.press(.home)

        let banner = springboard.descendants(matching: .any)
            .matching(NSPredicate(format: "label CONTAINS[c] %@", title))
            .firstMatch
        XCTAssertTrue(banner.waitForExistence(timeout: 900), "no notification titled \(title) arrived")
        sleep(1)
        snap("banner")
        banner.press(forDuration: 1.5)
        sleep(2)
        snap("expanded")

        let expanded = springboard.descendants(matching: .any)
            .matching(NSPredicate(format: "label CONTAINS[c] %@", title))
            .firstMatch
        XCTAssertTrue(expanded.waitForExistence(timeout: 5), "the expanded notification went away")
        expanded.tap()
        XCTAssertTrue(app.wait(for: .runningForeground, timeout: 10), "the tap did not open the app")
        let link = app.staticTexts["lastLink"]
        let routed = XCTNSPredicateExpectation(predicate: NSPredicate(format: "label BEGINSWITH %@", "routed "), object: link)
        XCTAssertEqual(XCTWaiter.wait(for: [routed], timeout: 30), .completed, "the deeplink never reached the router")
        snap("opened")
    }

    private func snap(_ name: String) {
        let shot = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        shot.name = name
        shot.lifetime = .keepAlways
        add(shot)
    }
}
