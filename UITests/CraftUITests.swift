import XCTest

/// The craft details: the seal moment, what the shutter says it signs and the hands-on first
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

    // MARK: What the next capture signs

    /// What the next capture signs is the shutter's VoiceOver value, and shows above the shutter
    /// while it is held; a hold takes no photo, the line fades, and it follows the mode. Nothing
    /// is written over the viewfinder otherwise.
    func testHoldingTheShutterSaysWhatTheNextCaptureSigns() {
        launch([])
        let shutter = app.buttons["Take photo"]
        XCTAssertTrue(shutter.waitForExistence(timeout: 10))
        let spoken = shutter.value as? String ?? ""
        XCTAssertTrue(spoken.hasPrefix("RAW, 24 millimetres"), spoken)
        XCTAssertTrue(spoken.hasSuffix("timestamp"), spoken)
        XCTAssertFalse(readout(containing: "location off").exists, "a line is written over the viewfinder without a hold")

        shutter.press(forDuration: 1.2)
        let line = readout(containing: "location off")
        XCTAssertTrue(line.waitForExistence(timeout: 3), "holding the shutter showed nothing")
        XCTAssertTrue(line.label.hasPrefix("RAW, 24 millimetres"), line.label)
        XCTAssertTrue(line.label.hasSuffix("timestamp"), line.label)
        snap("readout")
        // It sits above the shutter, clear of it.
        XCTAssertLessThanOrEqual(line.frame.maxY, shutter.frame.minY, "the line overlaps the shutter")
        XCTAssertTrue(eventually(timeout: 5) { !line.exists }, "the line didn't fade")
        // The hold took no photo: nothing went to be signed.
        XCTAssertFalse(eventually(timeout: 2) { self.libraryButton.label.contains("signing") }, "holding the shutter took a photo")

        app.buttons["VIDEO"].tap()
        let record = app.buttons["Record"]
        XCTAssertTrue(record.waitForExistence(timeout: 5))
        XCTAssertTrue(eventually { (record.value as? String ?? "").contains("fps") }, "video doesn't say what it records")
        record.press(forDuration: 1.2)
        XCTAssertTrue(readout(containing: "fps").waitForExistence(timeout: 3), "holding the video shutter showed nothing")
        XCTAssertFalse(app.buttons["Stop"].exists, "holding the shutter started a recording")
        app.buttons["PHOTO"].tap()
        XCTAssertTrue(eventually { (shutter.value as? String ?? "").contains("RAW") })
    }

    /// The control tips live in the walkthrough now: its capture step teaches the shutter hold
    /// and, to someone who knows cameras, the manual controls. The hold it teaches works there.
    func testWalkthroughTeachesTheControls() {
        launch(["-JackdawShowIntro"])
        let start = app.buttons["Start"]
        XCTAssertTrue(start.waitForExistence(timeout: 10))
        start.tap()
        let knows = app.buttons["I know cameras"]
        XCTAssertTrue(knows.waitForExistence(timeout: 5))
        knows.tap()
        let tip = readout(containing: "Touch and hold the shutter")
        XCTAssertTrue(tip.waitForExistence(timeout: 5), "the capture step doesn't teach the hold")
        XCTAssertTrue(tip.label.contains("MANUAL"), tip.label)
        snap("walkthrough-tip")
        app.buttons["Take photo"].press(forDuration: 1.2)
        XCTAssertTrue(readout(containing: "location off").waitForExistence(timeout: 3), "the hold the walkthrough teaches showed nothing")
        XCTAssertTrue(app.buttons["Skip"].exists, "the hold moved the walkthrough on, as if a photo were taken")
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
