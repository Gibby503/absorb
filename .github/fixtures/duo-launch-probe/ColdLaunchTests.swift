import XCTest

final class ColdLaunchTests: XCTestCase {
    override func setUp() {
        continueAfterFailure = false
    }

    func testUIKitColdLaunch() throws {
        try coldLaunch(
            bundle: "com.gibby503.duolaunchprobe.native",
            iconName: "UIKit Probe",
            readyText: "UIKit ready"
        )
    }

    func testFlutterColdLaunch() throws {
        try coldLaunch(
            bundle: "com.gibby503.duolaunchprobe.flutter",
            iconName: "Flutter Probe",
            readyText: "Flutter ready"
        )
    }

    private func coldLaunch(bundle: String, iconName: String, readyText: String) throws {
        let app = XCUIApplication(bundleIdentifier: bundle)
        if app.state != .notRunning {
            app.terminate()
        }
        XCTAssertTrue(app.wait(for: .notRunning, timeout: 12))
        XCUIDevice.shared.press(.home)

        let springboard = XCUIApplication(bundleIdentifier: "com.apple.springboard")
        let icon = springboard.icons.matching(NSPredicate(format: "label == %@", iconName)).firstMatch
        for _ in 0..<4 {
            if icon.waitForExistence(timeout: 2), icon.isHittable {
                break
            }
            springboard.swipeLeft()
        }
        XCTAssertTrue(icon.isHittable, "The Home Screen icon could not be located")
        print("DUO_PROBE_HOME_TAP \(bundle) \(Date().timeIntervalSince1970)")
        icon.tap()
        XCTAssertTrue(app.wait(for: .runningForeground, timeout: 20))

        let ready = app.descendants(matching: .any)
            .matching(NSPredicate(format: "label == %@", readyText)).firstMatch
        let reachedReady = ready.waitForExistence(timeout: 25)
        let screenshot = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        screenshot.name = "\(iconName)-cold-launch"
        screenshot.lifetime = .keepAlways
        add(screenshot)
        XCTAssertTrue(reachedReady, "The expected initial view did not appear")
        print("DUO_PROBE_READY \(bundle) \(Date().timeIntervalSince1970)")
    }
}
