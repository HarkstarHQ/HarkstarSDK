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

    /// The whole loop a customer's app goes through, against a real Harkstar (run by hand, as above,
    /// with `TEST_RUNNER_HARKSTAR_FULL_LOOP=1`): sign in as alice and buy; wait for a campaign whose
    /// title contains `HARKSTAR_PUSH_TITLE`, sent to alice meanwhile; tap it, buy again — the open and
    /// the purchase then show on the campaign's results screen — and sign out. Then run
    /// `testSignedOutReceivesNothing` and send alice the campaign again.
    func testFullLoopSignedInAsAlice() throws {
        let environment = ProcessInfo.processInfo.environment
        try XCTSkipUnless(environment["HARKSTAR_FULL_LOOP"] == "1", "the full loop is run by hand")
        let title = environment["HARKSTAR_PUSH_TITLE"] ?? "iOS real push"

        let app = XCUIApplication()
        app.launch()
        app.buttons["askPermission"].tap()
        let allow = springboard.alerts.buttons["Allow"]
        if allow.waitForExistence(timeout: 3) { allow.tap() }
        app.buttons["signIn"].tap()
        app.buttons["buy"].tap()
        app.buttons["Send now"].tap()
        sleep(5)
        XCUIDevice.shared.press(.home)
        print("HARKSTAR-LOOP: signed in as alice; send the campaign now")

        let banner = springboard.descendants(matching: .any)
            .matching(NSPredicate(format: "label CONTAINS[c] %@", title))
            .firstMatch
        XCTAssertTrue(banner.waitForExistence(timeout: 900), "no notification titled \(title) arrived")
        print("HARKSTAR-LOOP: the notification arrived")
        sleep(1)
        snap("banner")
        banner.tap()
        XCTAssertTrue(app.wait(for: .runningForeground, timeout: 10), "the tap did not open the app")
        snap("opened")
        sleep(2)

        app.buttons["buy"].tap()
        app.buttons["Send now"].tap()
        sleep(5)
        app.buttons["signOut"].tap()
        app.buttons["Send now"].tap()
        sleep(5)
        print("HARKSTAR-LOOP: bought after the open, and signed out")
    }

    /// The second half of the loop: signed out, the phone no longer receives alice's campaigns. Waits
    /// `HARKSTAR_QUIET_SECONDS` (180 unless set) and fails if one titled `HARKSTAR_PUSH_TITLE` arrives.
    func testSignedOutReceivesNothing() throws {
        let environment = ProcessInfo.processInfo.environment
        try XCTSkipUnless(environment["HARKSTAR_FULL_LOOP"] == "1", "the full loop is run by hand")
        let title = environment["HARKSTAR_PUSH_TITLE"] ?? "iOS real push"
        let quiet = TimeInterval(environment["HARKSTAR_QUIET_SECONDS"] ?? "") ?? 180

        let app = XCUIApplication()
        app.launch()
        XCTAssertTrue(app.staticTexts["Signed out"].waitForExistence(timeout: 5), "not signed out")
        XCUIDevice.shared.press(.home)
        print("HARKSTAR-LOOP: signed out; send alice the campaign again now")

        let banner = springboard.descendants(matching: .any)
            .matching(NSPredicate(format: "label CONTAINS[c] %@", title))
            .firstMatch
        XCTAssertFalse(banner.waitForExistence(timeout: quiet), "alice's campaign reached a signed-out phone")
        print("HARKSTAR-LOOP: nothing arrived")
    }

    private func snap(_ name: String) {
        let shot = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        shot.name = name
        shot.lifetime = .keepAlways
        add(shot)
    }
}
