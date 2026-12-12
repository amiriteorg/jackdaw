import XCTest

/// The craft details: the seal moment, the readout above the shutter and the hands-on first
/// run. Uses the stand-in camera (`-JackdawFakeCamera`, debug builds), whose photos are real
/// files that go through signing like any other.
final class CraftUITests: XCTestCase {
    var app: XCUIApplication!

    override func setUp() {
        continueAfterFailure = false
        app = XCUIApplication()
        addUIInterruptionMonitor(withDescription: "Permissions") { alert in
            for label in ["Allow", "OK", "Allow While Using App"] where alert.buttons[label].exists {
                alert.buttons[label].tap()
                return true
            }
            return false
        }
    }

    func launch(_ arguments: [String]) {
        app.launchArguments = ["-JackdawUITestReset", "-JackdawFakeCamera"] + arguments
        app.launch()
    }

    func snap(_ name: String) {
        let shot = XCTAttachment(screenshot: app.screenshot())
        shot.name = name
        shot.lifetime = .keepAlways
        add(shot)
    }

    var libraryButton: XCUIElement { app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Library'")).firstMatch }

    func readout(containing text: String) -> XCUIElement {
        app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", text)).firstMatch
    }

    /// Polls `condition` until it holds or `timeout` passes.
    func eventually(timeout: TimeInterval = 5, _ condition: () -> Bool) -> Bool {
        let end = Date().addingTimeInterval(timeout)
        while Date() < end {
            if condition() { return true }
            RunLoop.current.run(until: Date().addingTimeInterval(0.1))
        }
        return condition()
    }

    // MARK: Seal

    /// A photo signed: the thumbnail is marked (VoiceOver hears "Signed" on the library
    /// button), then settles back.
    func testPhotoIsMarkedSignedWhenItsSignatureLands() {
        launch([])
        let shutter = app.buttons["Take photo"]
        XCTAssertTrue(shutter.waitForExistence(timeout: 10))
        shutter.tap()
        XCTAssertTrue(eventually(timeout: 20) { (self.libraryButton.value as? String) == "Signed" }, "the seal didn't mark the thumbnail")
        snap("seal-moment")
        XCTAssertTrue(eventually(timeout: 8) { (self.libraryButton.value as? String ?? "").isEmpty }, "the mark didn't settle")
    }

    /// The setting has three choices; with feedback off the thumbnail still shows the seal,
    /// since it is the capture's state rather than a notification.
    func testSealFeedbackCanBeTurnedOff() {
        launch([])
        app.buttons["Settings"].tap()
        let picker = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Seal feedback'")).firstMatch
        XCTAssertTrue(picker.waitForExistence(timeout: 5), "no seal feedback setting")
        XCTAssertTrue(picker.label.contains("Sound and haptic"), picker.label)
        picker.tap()
        for choice in ["Sound and haptic", "Haptic only", "Off"] {
            XCTAssertTrue(app.buttons[choice].waitForExistence(timeout: 3), choice)
        }
        app.buttons["Off"].tap()
        XCTAssertTrue(eventually { picker.label.contains("Off") }, picker.label)
        snap("seal-setting")
        app.buttons["Done"].tap()
        let shutter = app.buttons["Take photo"]
        XCTAssertTrue(shutter.waitForExistence(timeout: 5))
        shutter.tap()
        XCTAssertTrue(eventually(timeout: 20) { (self.libraryButton.value as? String) == "Signed" }, "no seal on the thumbnail with feedback off")
    }
}
