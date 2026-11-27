import XCTest

/// A real push, through Firebase and APNs, from a real Harkstar — run by hand, not by
/// `scripts/check-ios.sh`, and skipped unless asked for:
///
/// ```
/// TEST_RUNNER_HARKSTAR_REAL_PUSH=1 xcodebuild test -project samples/ios/HarkstarSample.xcodeproj \
///   -scheme HarkstarSample -destination 'id=<simulator>' -allowProvisioningUpdates \
///   -only-testing:HarkstarSampleUITests/RealPushTests
/// ```
///
/// Needs `Harkstar.plist`, `GoogleService-Info.plist` and `Local.xcconfig` (see the README). It signs
/// in as alice, leaves the app, and waits — fifteen minutes at most — for a notification whose title
/// contains `HARKSTAR_PUSH_TITLE` ("iOS real push" unless set): send one to alice from Harkstar
/// meanwhile. It photographs the banner, holds it open to photograph the image at full size, taps
/// it, and sees the app open. Whether the open was counted is for the campaign's results screen.
final class RealPushTests: XCTestCase {
    private let springboard = XCUIApplication(bundleIdentifier: "com.apple.springboard")

    func testARealPushArrivesAndOpens() throws {
        let environment = ProcessInfo.processInfo.environment
        try XCTSkipUnless(environment["HARKSTAR_REAL_PUSH"] == "1", "a real push is run by hand")
        let title = environment["HARKSTAR_PUSH_TITLE"] ?? "iOS real push"

        let app = XCUIApplication()
        app.launch()
        app.buttons["askPermission"].tap()
        let allow = springboard.alerts.buttons["Allow"]
        if allow.waitForExistence(timeout: 3) { allow.tap() }
        app.buttons["signIn"].tap()
        // Long enough for the identify — and with it the push token — to be sent.
        sleep(5)
        XCUIDevice.shared.press(.home)

        let banner = springboard.descendants(matching: .any)
            .matching(NSPredicate(format: "label CONTAINS[c] %@", title))
            .firstMatch
        XCTAssertTrue(banner.waitForExistence(timeout: 900), "no notification titled \(title) arrived")
        // A moment after it is found — it is there to find before it has slid into view — and before it
        // slides away again by itself.
        sleep(1)
        snap("banner")

        // Held, it opens out, showing the image at full width rather than as a thumbnail.
        banner.press(forDuration: 1.5)
        sleep(2)
        snap("expanded")

        let expanded = springboard.descendants(matching: .any)
            .matching(NSPredicate(format: "label CONTAINS[c] %@", title))
            .firstMatch
        XCTAssertTrue(expanded.waitForExistence(timeout: 5), "the expanded notification went away")
        expanded.tap()
        XCTAssertTrue(app.wait(for: .runningForeground, timeout: 10), "the tap did not open the app")
        snap("opened")
    }

    private func snap(_ name: String) {
        let shot = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        shot.name = name
        shot.lifetime = .keepAlways
        add(shot)
    }
}
