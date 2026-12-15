import XCTest

final class AudioClockControlUITests: XCTestCase {
    func testEachForegroundAudioClockAdvances() {
        let app = XCUIApplication()
        var outcomes: [String] = []
        for mode in ["reference", "queue"] {
            app.launchArguments = ["--\(mode)-control"]
            app.launch()
            let result = app.staticTexts["audio-control-result"]
            let predicate = NSPredicate(format: "label BEGINSWITH %@", "\(mode):")
            let finished = XCTWaiter.wait(for: [XCTNSPredicateExpectation(predicate: predicate, object: result)],
                                          timeout: 28)
            let text = finished == .completed ? result.label : "\(mode): no foreground measurement"
            print("[AudioControl] \(text)")
            outcomes.append(text)
            app.terminate()
        }
        XCTAssertEqual(outcomes, ["reference: advanced", "queue: advanced"])
    }
}
