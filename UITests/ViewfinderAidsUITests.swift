import XCTest

/// The capture screen's framing and exposure aids, on the stand-in camera
/// (`-JackdawFakeCamera`): frame guides, false colour (from the format menu), and re-taking
/// an earlier view.
/// The lens-smudge check needs real camera frames and is not covered here.
final class ViewfinderAidsUITests: XCTestCase {
    var app: XCUIApplication!

    override func setUp() {
        continueAfterFailure = false
        app = XCUIApplication()
    }

    func launch(_ extra: [String] = [], reset: Bool = true) {
        app.launchArguments = (reset ? ["-JackdawUITestReset"] : []) + ["-JackdawFakeCamera"] + extra
        app.launch()
        XCTAssertTrue(app.buttons.matching(NSPredicate(format: "label == 'Manual controls' AND enabled == true")).firstMatch.waitForExistence(timeout: 10), "the camera didn't come up")
    }

    func snap(_ name: String) {
        let shot = XCTAttachment(screenshot: app.screenshot())
        shot.name = name
        shot.lifetime = .keepAlways
        add(shot)
    }

    func eventually(timeout: TimeInterval = 5, _ condition: () -> Bool) -> Bool {
        let end = Date().addingTimeInterval(timeout)
        while Date() < end {
            if condition() { return true }
            RunLoop.current.run(until: Date().addingTimeInterval(0.2))
        }
        return condition()
    }

    var formatMenu: XCUIElement { app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Photo format' OR label BEGINSWITH 'Video format'")).firstMatch }
    var guide: XCUIElement { app.descendants(matching: .any)["frame-guide"].firstMatch }

    func chooseGuide(_ label: String) {
        XCTAssertTrue(formatMenu.waitForExistence(timeout: 5))
        formatMenu.tap()
        let picker = app.buttons["Frame guide"].firstMatch
        XCTAssertTrue(picker.waitForExistence(timeout: 5), "no frame guide in the format menu")
        picker.tap()
        let option = app.buttons[label].firstMatch
        XCTAssertTrue(option.waitForExistence(timeout: 5), "no \(label) guide")
        option.tap()
    }

    /// A guide is chosen from the format menu, drawn inside the picture at its shape, kept for
    /// its own mode only, and still there after a relaunch.
    func testFrameGuideIsKeptPerMode() {
        launch()
        XCTAssertFalse(guide.exists, "a guide shows before one is chosen")
        chooseGuide("4:5")
        XCTAssertTrue(guide.waitForExistence(timeout: 5), "the guide isn't drawn")
        XCTAssertTrue(eventually { (self.guide.value as? String) == "4:5" }, "guide reads \(guide.value ?? "nothing")")
        let frame = guide.frame
        XCTAssertEqual(frame.width / frame.height, 4.0 / 5, accuracy: 0.02, "guide \(frame) isn't 4:5")
        // The photo picture is 3:4 and full width: a 4:5 guide spans its width.
        XCTAssertEqual(frame.width, app.windows.firstMatch.frame.width, accuracy: 2)
        snap("frame-guide-4x5")

        app.buttons["VIDEO"].tap()
        XCTAssertTrue(eventually { !self.guide.exists }, "the photo guide followed into video")
        chooseGuide("2.39:1")
        XCTAssertTrue(guide.waitForExistence(timeout: 5))
        XCTAssertTrue(eventually { (self.guide.value as? String) == "2.39:1" }, "guide reads \(guide.value ?? "nothing")")
        XCTAssertEqual(guide.frame.width / guide.frame.height, 2.39, accuracy: 0.05)
        snap("frame-guide-scope-video")

        app.terminate()
        launch(reset: false)
        XCTAssertTrue(guide.waitForExistence(timeout: 5), "the guide wasn't kept")
        let shown = guide.value as? String
        XCTAssertTrue(shown == "4:5" || shown == "2.39:1", "kept guide reads \(shown ?? "nothing")")
        app.buttons["PHOTO"].tap()
        XCTAssertTrue(eventually { (self.guide.value as? String) == "4:5" }, "photo mode lost its guide")
        chooseGuide("None")
        XCTAssertTrue(eventually { !self.guide.exists }, "None still draws a guide")
    }

    /// False colour is off until switched on in the photo format menu, beside the frame guide;
    /// it shows its legend, gives way to focus peaking while the focus dial is open, and video
    /// (which has no frame analysis) doesn't offer it.
    func testFalseColourFromTheFormatMenu() {
        launch()
        let legend = app.otherElements["False colour"]
        XCTAssertFalse(legend.exists, "false colour is on by default")
        XCTAssertFalse(app.buttons["False colour"].exists, "false colour is still in the viewfinder's controls")
        formatMenu.tap()
        let toggle = app.buttons["False colour"]
        XCTAssertTrue(toggle.waitForExistence(timeout: 5), "no false colour in the format menu")
        toggle.tap()
        XCTAssertTrue(legend.waitForExistence(timeout: 5), "no legend")
        snap("false-colour")

        // The manual controls don't offer it any more; the focus dial still owns the picture.
        app.buttons["Manual controls"].tap()
        XCTAssertTrue(app.buttons["Shutter speed"].waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["False colour"].exists, "false colour is still a chip in the manual controls")
        app.buttons["Focus"].tap()
        XCTAssertTrue(eventually { !legend.exists }, "false colour stayed over focus peaking")
        app.buttons["All controls"].tap()
        XCTAssertTrue(legend.waitForExistence(timeout: 5), "false colour didn't come back after focusing")
        app.buttons["Manual controls"].tap()

        formatMenu.tap()
        XCTAssertTrue(toggle.waitForExistence(timeout: 5))
        toggle.tap()
        XCTAssertTrue(eventually { !legend.exists }, "false colour didn't switch off")

        // Video has no frame analysis: no false colour in its menu.
        app.buttons["VIDEO"].tap()
        XCTAssertTrue(eventually { (self.formatMenu.label).hasPrefix("Video format") })
        formatMenu.tap()
        XCTAssertTrue(app.buttons["Frame guide"].firstMatch.waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["False colour"].exists, "false colour offered in video")
    }

    func openSeededLibrary() {
        launch(["-JackdawSeed"])
        let library = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Library'")).firstMatch
        XCTAssertTrue(library.waitForExistence(timeout: 5))
        library.tap()
        XCTAssertTrue(app.navigationBars["Library"].waitForExistence(timeout: 5))
        let audio = app.buttons.matching(NSPredicate(format: "label CONTAINS 'WAV'")).firstMatch
        XCTAssertTrue(audio.waitForExistence(timeout: 30), "seed did not finish signing")
    }

    func checkRetakeControls() {
        let stop = app.buttons["Stop re-taking"]
        XCTAssertTrue(stop.waitForExistence(timeout: 10), "no earlier photo over the viewfinder")
        let opacity = app.sliders["Earlier photo opacity"]
        XCTAssertTrue(opacity.exists, "no opacity slider: \(app.debugDescription)")
        XCTAssertEqual(opacity.value as? String, "40 percent")
        opacity.adjust(toNormalizedSliderPosition: 0.9)
        XCTAssertTrue(eventually { (opacity.value as? String) != "40 percent" }, "opacity didn't change")
        let edges = app.switches["Edges only"]
        XCTAssertTrue(edges.exists, "no edges-only switch")
        XCTAssertEqual(edges.value as? String, "Off")
        edges.tap()
        XCTAssertTrue(eventually { (edges.value as? String) == "On" }, "edges only didn't turn on")
        snap("retake-edges")
        stop.tap()
        XCTAssertTrue(eventually { !stop.exists }, "the overlay didn't go")
    }

    /// "Re-take this view" in a photo's details closes the library and lays the photo over
    /// the viewfinder, with opacity, edges only and a way out.
    func testRetakeFromAPhotosDetails() {
        openSeededLibrary()
        app.buttons["Show as grid"].tap()
        let photo = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'photo'")).firstMatch
        XCTAssertTrue(photo.waitForExistence(timeout: 10))
        photo.tap()
        let details = app.buttons["Details"]
        XCTAssertTrue(details.waitForExistence(timeout: 10))
        details.tap()
        // Details opens the info panel; the full details, with the share menu, are one tap on.
        let full = app.buttons["info.details"]
        XCTAssertTrue(full.waitForExistence(timeout: 10))
        full.tap()
        let share = app.navigationBars.buttons["Share"].firstMatch
        XCTAssertTrue(share.waitForExistence(timeout: 10))
        share.tap()
        let retake = app.buttons["Re-take this view"]
        XCTAssertTrue(retake.waitForExistence(timeout: 5), "no Re-take this view in the photo's menu")
        retake.tap()
        XCTAssertTrue(eventually(timeout: 10) { !self.app.navigationBars["Library"].exists }, "the library stayed open")
        snap("retake-from-details")
        checkRetakeControls()
    }

    /// The capture screen's format menu opens the library's photos to choose one from.
    func testRetakeChosenOnTheCaptureScreen() {
        openSeededLibrary()
        app.buttons["Done"].tap()
        XCTAssertTrue(eventually { !self.app.navigationBars["Library"].exists }, "the library didn't close")
        XCTAssertTrue(formatMenu.waitForExistence(timeout: 5), "no format menu")
        formatMenu.tap()
        let entry = app.buttons["Re-take a view…"]
        XCTAssertTrue(entry.waitForExistence(timeout: 5), "no Re-take a view in the format menu")
        entry.tap()
        XCTAssertTrue(app.navigationBars["Re-take a view"].waitForExistence(timeout: 5), "no photo picker")
        let first = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Photo, '")).firstMatch
        XCTAssertTrue(first.waitForExistence(timeout: 5), "the picker shows no photos")
        snap("retake-picker")
        first.tap()
        checkRetakeControls()
    }
}
