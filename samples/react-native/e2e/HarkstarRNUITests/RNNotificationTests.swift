import XCTest

/// The React Native and Flutter samples' notifications on the Simulator, as a person meets them:
/// banners shown, tapped, and their deeplinks reaching the app's router — from the foreground, from
/// the background, and from a tap that launches the app before any JavaScript or Dart runs.
///
/// Run by `scripts/check-react-native.sh` and `scripts/check-flutter.sh`, which build and install a
/// sample, send it a Firebase-shaped notification every few seconds while these run (`xcrun simctl
/// push`), and then ask the fake server what it heard: one open per tap. The tests drive the
/// installed app by its bundle id (`HARKSTAR_APP`), and expect the link the script sends
/// (`HARKSTAR_LINK`), so this project has no app of its own. Both samples name their controls alike.
final class RNNotificationTests: XCTestCase {
    private let springboard = XCUIApplication(bundleIdentifier: "com.apple.springboard")
    private let bundleId = ProcessInfo.processInfo.environment["HARKSTAR_APP"] ?? "com.harkstar.sample"
    private let link = ProcessInfo.processInfo.environment["HARKSTAR_LINK"] ?? "harkstarrn://promo"

    override func setUp() {
        continueAfterFailure = false
    }

    private func launch() -> XCUIApplication {
        let app = XCUIApplication(bundleIdentifier: bundleId)
        app.launch()
        // JavaScript or Dart draws the screen: it can take a moment after launch.
        let ask = app.buttons["askPermission"]
        XCTAssertTrue(ask.waitForExistence(timeout: 60), "the sample's screen never appeared")
        ask.tap()
        let allow = springboard.alerts.buttons["Allow"]
        if allow.waitForExistence(timeout: 3) { allow.tap() }
        return app
    }

    /// A Harkstar notification's banner.
    private func banner() -> XCUIElement {
        springboard.descendants(matching: .any)
            .matching(NSPredicate(format: "label CONTAINS[c] %@", "Harkstar test"))
            .firstMatch
    }

    /// Taps a banner; one that slides away before the tap is followed by the next.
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

    private func waitForRoutedLink(_ app: XCUIApplication, timeout: TimeInterval = 30) {
        let text = app.staticTexts["lastLink"]
        let predicate = NSPredicate(format: "label BEGINSWITH %@", "routed \(link)")
        let expectation = XCTNSPredicateExpectation(predicate: predicate, object: text)
        XCTAssertEqual(XCTWaiter.wait(for: [expectation], timeout: timeout), .completed,
                       "the deeplink never reached the router: \(text.exists ? text.label : "no lastLink")")
    }

    private func setForeground(_ app: XCUIApplication, on: Bool) {
        let toggle = app.switches["showForeground"]
        XCTAssertTrue(toggle.waitForExistence(timeout: 10))
        if (toggle.value as? String == "1") != on { toggle.tap() }
        XCTAssertEqual(toggle.value as? String, on ? "1" : "0")
    }

    func testAForegroundNotificationShowsAndItsTapRoutesTheLink() {
        let app = launch()
        tapBanner()
        waitForRoutedLink(app)
    }

    func testBTapFromTheBackgroundRoutesTheLink() {
        let app = launch()
        XCUIDevice.shared.press(.home)
        tapBanner()
        XCTAssertTrue(app.wait(for: .runningForeground, timeout: 10))
        waitForRoutedLink(app)
    }

    /// The tap comes before any JavaScript runs: the link is held natively until the router asks.
    func testCTapThatLaunchesTheAppRoutesTheLink() {
        let app = launch()
        app.terminate()
        tapBanner()
        XCTAssertTrue(app.wait(for: .runningForeground, timeout: 20))
        waitForRoutedLink(app, timeout: 60)
    }

    func testZSwitchedOffNothingShowsWhileOpen() {
        let app = launch()
        setForeground(app, on: false)
        // Banners already up go by themselves — and one decided just before the switch reached the
        // native library (JavaScript sits between them) waits its turn behind them. Then quiet: three
        // more notifications arrive in the next twelve seconds, none of which may show.
        let gone = XCTNSPredicateExpectation(predicate: NSPredicate(format: "exists == false"), object: banner())
        XCTAssertEqual(XCTWaiter.wait(for: [gone], timeout: 30), .completed, "banners kept showing after the switch went off")
        if banner().waitForExistence(timeout: 12) {
            let shot = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
            shot.lifetime = .keepAlways
            add(shot)
            XCTFail("a notification showed while switched off: \(banner().elementType.rawValue) \(banner().label) \(banner().frame) hittable=\(banner().isHittable)")
        }
        setForeground(app, on: true)
        XCTAssertTrue(banner().waitForExistence(timeout: 15), "no notification arrived at all, so the quiet proved nothing")
    }
}
