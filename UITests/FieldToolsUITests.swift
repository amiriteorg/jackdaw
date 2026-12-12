import XCTest

/// The field tools in the Simulator: the sound level meter (fed a steady test tone with
/// `-JackdawFakeNoise`, debug builds only, since the Simulator's microphone is unreliable),
/// its signed noise log and clip, the microphone being refused to the dictaphone meanwhile,
/// and a walkthrough step captured from the camera.
@MainActor
final class FieldToolsUITests: XCTestCase {
    var app: XCUIApplication!

    // Async, so it runs on the main actor like the rest of the class.
    override func setUp() async throws {
        continueAfterFailure = false
        app = XCUIApplication()
        app.launchArguments = ["-JackdawUITestReset", "-JackdawFakeNoise"]
        addUIInterruptionMonitor(withDescription: "Permissions") { alert in
            // UI interruption handlers are called on the main thread.
            MainActor.assumeIsolated {
                for label in ["Allow", "OK", "Allow While Using App"] where alert.buttons[label].exists {
                    alert.buttons[label].tap()
                    return true
                }
                return false
            }
        }
        app.launch()
    }

    func snap(_ name: String) {
        let shot = XCTAttachment(screenshot: app.screenshot())
        shot.name = name
        shot.lifetime = .keepAlways
        add(shot)
    }

    var libraryButton: XCUIElement { app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Library'")).firstMatch }

    func openLibrary() {
        XCTAssertTrue(libraryButton.waitForExistence(timeout: 10))
        libraryButton.tap()
        // Right after launch a tap can land before the screen takes it: try once more.
        if !app.navigationBars["Library"].waitForExistence(timeout: 5) { libraryButton.tap() }
        XCTAssertTrue(app.navigationBars["Library"].waitForExistence(timeout: 5))
    }

    func openTool(_ name: String) {
        app.buttons["Case tools"].tap()
        let item = app.buttons[name]
        XCTAssertTrue(item.waitForExistence(timeout: 5), "no \(name) in the tools menu")
        item.tap()
    }

    func scrollTo(_ element: XCUIElement, file: StaticString = #filePath, line: UInt = #line) {
        for _ in 0..<8 where !(element.exists && element.isHittable) { app.swipeUp() }
        XCTAssertTrue(element.waitForExistence(timeout: 3), "could not scroll to \(element)", file: file, line: line)
    }

    /// A library row by the format it names ("Noise log", "WAV").
    func row(_ format: String) -> XCUIElement {
        app.buttons.matching(NSPredicate(format: "label CONTAINS %@ AND label CONTAINS ' · '", ", \(format), ")).firstMatch
    }

    /// A noise log with clips on: the loud tone saves a clip, the dictaphone is refused the
    /// microphone while the log runs, and stopping saves the log; both are signed and intact.
    func testNoiseLogSavesASignedLogAndClip() {
        openLibrary()
        openTool("Sound level")
        XCTAssertTrue(app.navigationBars["Sound level"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH 'Approximate: phone microphones aren'")).firstMatch.exists,
                      "the meter doesn't say it is approximate")
        let level = app.otherElements["Level"].exists ? app.otherElements["Level"] : app.staticTexts["Level"]
        XCTAssertTrue(level.waitForExistence(timeout: 5))
        let reading = app.descendants(matching: .any).matching(NSPredicate(format: "label == 'Level' AND value CONTAINS 'decibels'")).firstMatch
        XCTAssertTrue(reading.waitForExistence(timeout: 5), "no live level")
        snap("sound-level")

        let clips = app.switches["Save a clip when it's loud"]
        scrollTo(clips)
        if (clips.value as? String) != "1" { clips.switches.firstMatch.tap() }
        // The default: above 55 dBA for 10 s (the tone is about 94 dBA).
        XCTAssertTrue(app.buttons.matching(NSPredicate(format: "label CONTAINS 'Loud for' AND label CONTAINS '10 s'")).firstMatch.exists)
        let start = app.buttons["Log noise"]
        scrollTo(start)
        start.tap()
        XCTAssertTrue(app.buttons["Stop and save log"].waitForExistence(timeout: 5), "the log didn't start")
        // 10 s above the threshold, then the clip runs.
        XCTAssertTrue(app.staticTexts["Saving a clip"].waitForExistence(timeout: 20), "no clip started")
        snap("noise-log-running")

        // While the log runs, the dictaphone is refused the microphone, plainly.
        app.navigationBars["Sound level"].buttons.element(boundBy: 0).tap()
        app.navigationBars["Pocket tools"].buttons["Done"].tap()
        app.navigationBars["Library"].buttons["Done"].tap()
        let logTag = app.buttons["Noise log running"]
        XCTAssertTrue(logTag.waitForExistence(timeout: 5), "the camera doesn't show the running log")
        app.buttons["AUDIO"].tap()
        app.buttons["Record"].tap()
        let alert = app.alerts.firstMatch
        XCTAssertTrue(alert.waitForExistence(timeout: 5), "the dictaphone started while the meter had the microphone")
        XCTAssertTrue(alert.staticTexts.matching(NSPredicate(format: "label CONTAINS 'sound level meter is using the microphone'")).firstMatch.exists)
        snap("dictaphone-refused")
        alert.buttons["OK"].tap()

        // The tag goes back to the meter; stop and save.
        logTag.tap()
        let stop = app.buttons["Stop and save log"]
        XCTAssertTrue(stop.waitForExistence(timeout: 10), "the log tag didn't open the meter")
        scrollTo(stop)
        stop.tap()
        XCTAssertTrue(app.buttons["Log noise"].waitForExistence(timeout: 5))

        app.navigationBars["Sound level"].buttons.element(boundBy: 0).tap()
        app.navigationBars["Pocket tools"].buttons["Done"].tap()
        let log = row("Noise log")
        XCTAssertTrue(log.waitForExistence(timeout: 30), "no noise log in the library")
        XCTAssertTrue(row("WAV").waitForExistence(timeout: 30), "no clip in the library")
        snap("library-noise")
        log.tap()
        let intact = app.descendants(matching: .any).matching(NSPredicate(format: "label == 'INTACT'")).firstMatch
        XCTAssertTrue(intact.waitForExistence(timeout: 15), "the noise log didn't verify as intact")
        XCTAssertTrue(app.otherElements["Chart of the noise log"].waitForExistence(timeout: 5), "no chart of the log")
        snap("noise-log-detail")
        app.navigationBars.buttons.element(boundBy: 0).tap()
        row("WAV").tap()
        XCTAssertTrue(intact.waitForExistence(timeout: 15), "the clip didn't verify as intact")
        snap("noise-clip-detail")
    }

    /// A walkthrough from a template: a step opens the camera filing into the walkthrough's
    /// folder, the capture marks the step done, and the summary counts it.
    func testWalkthroughStepIsCapturedIntoItsFolder() {
        openLibrary()
        openTool("Walkthroughs")
        XCTAssertTrue(app.navigationBars["Walkthroughs"].waitForExistence(timeout: 5))
        app.buttons["Start a walkthrough"].tap()
        XCTAssertTrue(app.navigationBars["Start a walkthrough"].waitForExistence(timeout: 5))
        app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Rental car'")).firstMatch.tap()
        let folder = app.textFields["New folder name"]
        folder.coordinate(withNormalizedOffset: CGVector(dx: 0.98, dy: 0.5)).tap()  // cursor at the end
        let current = folder.value as? String ?? ""
        folder.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: current.count + 2) + "Hire car")
        app.navigationBars["Start a walkthrough"].buttons["Start"].tap()
        XCTAssertTrue(app.navigationBars["Rental car"].waitForExistence(timeout: 5), "the walkthrough didn't open")
        XCTAssertTrue(app.staticTexts["0 of 9 steps"].exists)
        snap("walkthrough-new")

        // Notes on a step.
        app.buttons["Notes and captures for Front"].tap()
        let notes = app.textViews["Notes"].exists ? app.textViews["Notes"] : app.textFields["Notes"]
        XCTAssertTrue(notes.waitForExistence(timeout: 5))
        notes.tap()
        notes.typeText("Scratch on the bumper already")
        app.navigationBars["Front"].buttons["Done"].tap()
        XCTAssertTrue(app.buttons.matching(NSPredicate(format: "label == 'Front' AND value CONTAINS 'Scratch on the bumper'")).firstMatch
            .waitForExistence(timeout: 5), "the note wasn't kept")

        // Tap the step: the camera, filing for it.
        app.buttons["Front"].tap()
        let tag = app.buttons["Capturing for walkthrough step Front, filed in Hire car"]
        XCTAssertTrue(tag.waitForExistence(timeout: 10), "the camera doesn't show the step")
        snap("walkthrough-camera")
        // The Simulator has no camera: record with the dictaphone, which files the same way.
        app.buttons["AUDIO"].tap()
        app.buttons["Record"].tap()
        app.tap()
        XCTAssertTrue(app.buttons["Stop"].waitForExistence(timeout: 10), "recording did not start")
        Thread.sleep(forTimeInterval: 2)
        app.buttons["Stop"].tap()

        // Back to the walkthrough from the tag.
        XCTAssertTrue(tag.waitForExistence(timeout: 5))
        tag.tap()
        app.buttons["Back to walkthrough"].tap()
        XCTAssertTrue(app.navigationBars["Rental car"].waitForExistence(timeout: 10), "the tag didn't lead back to the walkthrough")
        XCTAssertTrue(app.staticTexts["1 of 9 steps"].waitForExistence(timeout: 30), "the capture didn't mark the step done")
        XCTAssertTrue(app.buttons.matching(NSPredicate(format: "label == 'Front' AND value BEGINSWITH 'Done'")).firstMatch.exists)
        snap("walkthrough-progress")

        // Reorder and add steps.
        app.navigationBars["Rental car"].buttons["Edit"].tap()
        XCTAssertTrue(app.navigationBars["Rental car"].buttons["Done"].waitForExistence(timeout: 3), "no edit mode")
        app.navigationBars["Rental car"].buttons["Done"].tap()
        let add = app.textFields["New step"]
        scrollTo(add)
        add.tap()
        add.typeText("Child seat: straps, base\n")
        XCTAssertTrue(app.buttons["Child seat"].waitForExistence(timeout: 5), "the step wasn't added")
        for _ in 0..<4 where !app.staticTexts["1 of 10 steps"].exists { app.swipeDown() }
        XCTAssertTrue(app.staticTexts["1 of 10 steps"].waitForExistence(timeout: 3), "the new step isn't counted")

        let finish = app.buttons["Finish walkthrough"]
        scrollTo(finish)
        finish.tap()
        XCTAssertTrue(app.navigationBars["Summary"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["1 of 10"].exists, "the summary doesn't count the step")
        snap("walkthrough-summary")
        app.navigationBars["Summary"].buttons["Done"].tap()

        // The capture is in the library, in the folder, under the step's name.
        app.navigationBars["Rental car"].buttons.element(boundBy: 0).tap()
        app.navigationBars["Walkthroughs"].buttons.element(boundBy: 0).tap()
        app.navigationBars["Pocket tools"].buttons["Done"].tap()
        let chip = app.buttons["Hire car"]
        XCTAssertTrue(chip.waitForExistence(timeout: 5), "the capture wasn't filed in the walkthrough's folder")
    }
}
