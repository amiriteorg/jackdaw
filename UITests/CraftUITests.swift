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

    // MARK: Readout

    /// The line above the shutter says what the next capture signs, fades, and comes back when
    /// a setting changes or a control is touched.
    func testReadoutSaysWhatTheNextCaptureSigns() {
        launch([])
        // It shows as the screen opens too, but that can fade before the test gets to look:
        // change mode and back to bring it up.
        XCTAssertTrue(app.buttons["VIDEO"].waitForExistence(timeout: 10))
        app.buttons["VIDEO"].tap()
        app.buttons["PHOTO"].tap()
        let line = readout(containing: "location off")
        XCTAssertTrue(line.waitForExistence(timeout: 5), "no readout above the shutter")
        XCTAssertTrue(line.label.hasPrefix("RAW, 24 millimetres"), line.label)
        XCTAssertTrue(line.label.hasSuffix("timestamp"), line.label)
        snap("readout")
        // It sits above the shutter, clear of it.
        XCTAssertLessThanOrEqual(line.frame.maxY, app.buttons["Take photo"].frame.minY, "the readout overlaps the shutter")
        XCTAssertTrue(eventually(timeout: 4) { !line.exists }, "the readout didn't fade")

        app.buttons["VIDEO"].tap()
        XCTAssertTrue(readout(containing: "fps").waitForExistence(timeout: 5), "switching to video didn't say what it records")
        app.buttons["PHOTO"].tap()
        XCTAssertTrue(readout(containing: "RAW").waitForExistence(timeout: 5))
    }

    /// Touching a manual control says what it does. (`-JackdawReadoutHold` keeps the line up
    /// longer than the 2 s a person gets: opening the panel animates, and the test can't look
    /// until it settles.)
    func testReadoutSaysWhatAControlDoes() {
        launch(["-JackdawReadoutHold"])
        let manual = app.buttons["Manual controls"]
        XCTAssertTrue(manual.waitForExistence(timeout: 10))
        manual.tap()
        XCTAssertTrue(readout(containing: "signed with each capture").waitForExistence(timeout: 5), "the manual tool didn't say what it does")
        app.buttons["Shutter speed"].tap()
        XCTAssertTrue(readout(containing: "how long the sensor gathers light").waitForExistence(timeout: 5))
    }

    // MARK: First run

    /// Start leads into the hands-on run: take a photo, watch it seal, check it (INTACT), then
    /// a copy with one byte changed (ALTERED); the photo itself stays intact.
    func testFirstRunTakesSealsAndChecksAPhoto() {
        launch(["-JackdawShowIntro"])
        let start = app.buttons["Start"]
        XCTAssertTrue(start.waitForExistence(timeout: 10), "no first-run screen")
        start.tap()
        let new = app.buttons["New to this"]
        XCTAssertTrue(new.waitForExistence(timeout: 5), "the walkthrough didn't ask")
        XCTAssertTrue(app.buttons["I know cameras"].exists)
        snap("first-run-ask")
        new.tap()
        XCTAssertTrue(readout(containing: "round button").waitForExistence(timeout: 5), "no line for the capture step")
        app.buttons["Take photo"].tap()
        let check = app.buttons["Check it"]
        XCTAssertTrue(check.waitForExistence(timeout: 30), "the walkthrough didn't see the photo sealed")
        snap("first-run-sealed")
        check.tap()
        let intact = app.staticTexts["INTACT"]
        XCTAssertTrue(intact.waitForExistence(timeout: 15), "the photo didn't check as intact")
        let alter = app.buttons["Change one byte in a copy"]
        XCTAssertTrue(alter.waitForExistence(timeout: 5))
        alter.tap()
        XCTAssertTrue(app.staticTexts["ALTERED"].waitForExistence(timeout: 15), "the altered copy didn't check as altered")
        XCTAssertTrue(intact.exists, "the original stopped being intact")
        snap("first-run-altered")
        app.buttons["Done"].tap()
        XCTAssertTrue(app.buttons["Take photo"].waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["Check it"].exists)

        // The library holds the one photo, still intact: the altered copy never went there.
        libraryButton.tap()
        XCTAssertTrue(app.navigationBars["Library"].waitForExistence(timeout: 5))
        let rows = app.buttons.matching(NSPredicate(format: "label CONTAINS ' KB' OR label CONTAINS ' MB'"))
        XCTAssertTrue(rows.firstMatch.waitForExistence(timeout: 5))
        XCTAssertEqual(rows.count, 1, "the library should hold only the walkthrough's photo")
        rows.firstMatch.tap()
        XCTAssertTrue(app.descendants(matching: .any).matching(NSPredicate(format: "label == 'INTACT'")).firstMatch
            .waitForExistence(timeout: 15), "the photo in the library isn't intact")
    }

    /// Every step can be left, and Settings starts the walkthrough again.
    func testFirstRunCanBeSkippedAndReopened() {
        launch(["-JackdawShowIntro"])
        let start = app.buttons["Start"]
        XCTAssertTrue(start.waitForExistence(timeout: 10))
        start.tap()
        XCTAssertTrue(app.buttons["Not now"].waitForExistence(timeout: 5))
        app.buttons["Not now"].tap()
        XCTAssertTrue(eventually { !self.app.buttons["New to this"].exists }, "Not now didn't end it")

        app.buttons["Settings"].tap()
        let again = app.buttons["Hands-on walkthrough"]
        XCTAssertTrue(app.navigationBars["Settings"].waitForExistence(timeout: 5))
        for _ in 0..<6 where !again.isHittable { app.swipeUp() }
        again.tap()
        let knows = app.buttons["I know cameras"]
        XCTAssertTrue(knows.waitForExistence(timeout: 5), "Settings didn't start the walkthrough")
        knows.tap()
        XCTAssertTrue(readout(containing: "signed on this iPhone").waitForExistence(timeout: 5), "no line for someone who knows cameras")
        app.buttons["Skip"].tap()
        XCTAssertTrue(eventually { !self.app.buttons["Skip"].exists }, "Skip didn't end it")
        XCTAssertTrue(app.buttons["Take photo"].exists)
    }
}
