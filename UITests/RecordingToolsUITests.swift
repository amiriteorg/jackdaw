import XCTest

/// Recording tools in the Simulator: the record lock, the timecode, the video segment check,
/// and the self-timer and intervalometer. Video and photos use the stand-in camera
/// (`-JackdawFakeCamera`), whose captures are generated pictures signed like real ones.
final class RecordingToolsUITests: XCTestCase {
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

    func launch(_ arguments: [String] = []) {
        app.launchArguments = ["-JackdawUITestReset"] + arguments
        app.launch()
    }

    func snap(_ name: String) {
        let shot = XCTAttachment(screenshot: app.screenshot())
        shot.name = name
        shot.lifetime = .keepAlways
        add(shot)
    }

    var libraryButton: XCUIElement { app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Library'")).firstMatch }
    var signedRows: XCUIElementQuery { app.buttons.matching(NSPredicate(format: "label CONTAINS ' KB' OR label CONTAINS ' MB'")) }
    var intactBadge: XCUIElement { app.descendants(matching: .any).matching(NSPredicate(format: "label == 'INTACT'")).firstMatch }

    /// Drags up from the middle of `element` by twice its height, as a thumb swipes.
    func swipeUp(from element: XCUIElement) {
        element.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
            .press(forDuration: 0.05, thenDragTo: element.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: -1.5)))
    }

    /// Polls `condition` until it holds or `timeout` passes.
    func eventually(timeout: TimeInterval = 5, _ condition: () -> Bool) -> Bool {
        let end = Date().addingTimeInterval(timeout)
        while Date() < end {
            if condition() { return true }
            RunLoop.current.run(until: Date().addingTimeInterval(0.2))
        }
        return condition()
    }

    // MARK: Record lock

    /// A swipe up from the shutter locks the recording. Locked, the shutter is its one stop
    /// control (the volume buttons and the Camera Control can't end it, which the Simulator
    /// can't press): no second Stop appears, the lock survives discreet mode, and the shutter
    /// ends it.
    func testSwipeUpLocksARecordingAndTheShutterIsItsOneStop() {
        launch()
        app.buttons["AUDIO"].tap()
        app.buttons["Record"].tap()
        app.tap()  // lets the interruption monitor answer the microphone prompt
        let shutter = app.buttons["Stop"]
        XCTAssertTrue(shutter.waitForExistence(timeout: 10), "recording did not start")
        let stop = app.buttons["Stop recording"]
        XCTAssertFalse(stop.exists, "unlocked, the shutter is a plain Stop")

        // A sideways drag (towards Mark) doesn't lock.
        shutter.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
            .press(forDuration: 0.05, thenDragTo: shutter.coordinate(withNormalizedOffset: CGVector(dx: -1.5, dy: 0.3)))
        XCTAssertFalse(stop.waitForExistence(timeout: 1), "a sideways drag locked")
        XCTAssertTrue(shutter.exists, "a sideways drag ended the recording")

        swipeUp(from: shutter)
        XCTAssertTrue(stop.waitForExistence(timeout: 3), "the swipe didn't lock the recording")
        XCTAssertEqual(stop.value as? String, "Locked")
        XCTAssertGreaterThanOrEqual(stop.frame.height, 44)
        // One stop control: the shutter, nothing beside it.
        let stops = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Stop'"))
        XCTAssertEqual(stops.count, 1, "more than one stop control once locked")
        snap("recording-locked")

        // Still locked after discreet mode and back.
        app.buttons["Discreet mode"].tap()
        let cover = app.buttons["Screen dark, still recording"]
        XCTAssertTrue(cover.waitForExistence(timeout: 3))
        snap("discreet-locked")
        cover.doubleTap()
        XCTAssertTrue(stop.waitForExistence(timeout: 3), "the lock didn't survive discreet mode")
        XCTAssertEqual(stop.value as? String, "Locked")

        stop.tap()
        XCTAssertTrue(app.buttons["Record"].waitForExistence(timeout: 10), "the shutter didn't end the locked recording")
        XCTAssertFalse(stop.exists)
        libraryButton.tap()
        XCTAssertTrue(signedRows.firstMatch.waitForExistence(timeout: 20), "the locked recording wasn't signed")
    }

    func testAnUnlockedRecordingStillStopsFromTheShutter() {
        launch()
        app.buttons["AUDIO"].tap()
        app.buttons["Record"].tap()
        app.tap()
        let shutter = app.buttons["Stop"]
        XCTAssertTrue(shutter.waitForExistence(timeout: 10))
        snap("recording")
        shutter.tap()
        XCTAssertTrue(app.buttons["Record"].waitForExistence(timeout: 10), "the shutter didn't stop an unlocked recording")
    }

    // MARK: Video: timecode and segments

    func testVideoShowsTimecodeAndItsSegmentsCheckInTheInspector() {
        launch(["-JackdawFakeCamera"])
        XCTAssertTrue(app.buttons.matching(NSPredicate(format: "label == 'Manual controls' AND enabled == true")).firstMatch.waitForExistence(timeout: 10), "the camera didn't come up")
        app.buttons["VIDEO"].tap()
        let record = app.buttons["Record"]
        XCTAssertTrue(record.waitForExistence(timeout: 5))
        record.tap()
        let timecode = app.descendants(matching: .any)["Timecode"]
        XCTAssertTrue(timecode.waitForExistence(timeout: 5), "no timecode while video records")
        // HH:MM:SS, frames per second.
        XCTAssertNotNil((timecode.value as? String)?.range(of: #"^\d\d:\d\d:\d\d, 30 frames per second$"#, options: .regularExpression),
                        "timecode reads \(timecode.value as? String ?? "–")")
        swipeUp(from: app.buttons["Stop"])
        XCTAssertTrue(app.buttons["Stop recording"].waitForExistence(timeout: 3), "video didn't lock")
        Thread.sleep(forTimeInterval: 4.5)
        snap("video-locked-timecode")
        app.buttons["Stop recording"].tap()
        XCTAssertTrue(record.waitForExistence(timeout: 15), "the video didn't stop")
        XCTAssertFalse(timecode.exists, "the timecode stayed after the recording")

        libraryButton.tap()
        let row = signedRows.firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 30), "the video wasn't signed")
        row.tap()
        XCTAssertTrue(intactBadge.waitForExistence(timeout: 15), "the video didn't verify")
        for _ in 0..<3 where !app.buttons["Inspect"].isHittable { app.swipeUp() }
        app.buttons["Inspect"].tap()
        XCTAssertTrue(app.navigationBars["Forensic inspector"].waitForExistence(timeout: 5))
        app.buttons["Analysis"].tap()
        let verdict = app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH 'All ' AND label CONTAINS 'segments match'")).firstMatch
        for _ in 0..<4 where !verdict.exists { app.swipeUp() }
        XCTAssertTrue(verdict.waitForExistence(timeout: 20), "segments didn't check against the signed list")
        XCTAssertTrue(app.staticTexts["00:00–00:02"].exists, "segments aren't listed by time")
        for _ in 0..<4 where !app.staticTexts["00:00–00:02"].isHittable { app.swipeUp() }
        snap("inspector-segments")
    }

    // MARK: Self-timer and intervalometer

    func chooseTimer(_ option: String) {
        let tag = app.buttons["Timer"]
        XCTAssertTrue(tag.waitForExistence(timeout: 10), "no timer tag")
        tag.tap()
        let item = app.buttons[option]
        XCTAssertTrue(item.waitForExistence(timeout: 3), "no \(option) in the timer menu")
        item.tap()
    }

    func testSelfTimerCountsDownCancelsAndTakesASignedPhoto() {
        launch(["-JackdawFakeCamera"])
        chooseTimer("Self-timer, 10 s")
        XCTAssertEqual(app.buttons["Timer"].value as? String, "Self-timer, 10 seconds")
        app.buttons["Take photo"].tap()
        let countdown = app.descendants(matching: .any)["Self-timer"]
        XCTAssertTrue(countdown.waitForExistence(timeout: 3), "no countdown")
        snap("self-timer-countdown")
        XCTAssertTrue(app.buttons["Cancel self-timer"].exists)
        app.buttons["Cancel self-timer"].tap()
        XCTAssertTrue(countdown.waitForNonExistence(timeout: 3), "the countdown didn't cancel")
        // Cancelled before the photo: none was taken.
        XCTAssertFalse(app.staticTexts["Photo saved · signing"].waitForExistence(timeout: 11), "a cancelled self-timer took a photo")

        chooseTimer("Self-timer, 3 s")
        app.buttons["Take photo"].tap()
        XCTAssertTrue(countdown.waitForExistence(timeout: 3))
        XCTAssertTrue(countdown.waitForNonExistence(timeout: 6), "the countdown didn't end")
        libraryButton.tap()
        let row = signedRows.firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 20), "the self-timer's photo wasn't signed")
        XCTAssertEqual(signedRows.count, 1)
        row.tap()
        XCTAssertTrue(intactBadge.waitForExistence(timeout: 15))
        let label = app.staticTexts["Self-timer"]
        for _ in 0..<4 where !label.exists { app.swipeUp() }
        XCTAssertTrue(label.exists, "the photo doesn't say it was taken on the self-timer")
        XCTAssertTrue(app.staticTexts["3 s"].exists)
        snap("self-timer-detail")
    }

    func testIntervalSeriesTakesItsPhotosEachSignedWithItsPlace() {
        launch(["-JackdawFakeCamera"])
        chooseTimer("Series")
        app.buttons["Timer"].tap()
        app.buttons["Every"].tap()
        app.buttons["2 s"].tap()
        app.buttons["Timer"].tap()
        app.buttons["Photos"].tap()
        app.buttons["5"].tap()
        XCTAssertEqual(app.buttons["Timer"].value as? String, "Every 2 seconds, 5 photos")
        app.buttons["Take photo"].tap()
        let stop = app.buttons["Stop series"]
        XCTAssertTrue(stop.waitForExistence(timeout: 3), "the series didn't start")
        // The mode picker stays in its place, dimmed and disabled, so the mode can't change.
        let video = app.buttons["VIDEO"]
        XCTAssertFalse(video.exists && video.isEnabled, "modes can be switched mid-series")
        XCTAssertTrue(app.buttons["Discreet mode"].exists, "no discreet mode during a series")
        snap("interval-running")
        // Five photos, 2 s apart: done after about 8 s.
        XCTAssertTrue(stop.waitForNonExistence(timeout: 15), "the series didn't end after its planned count")
        libraryButton.tap()
        XCTAssertTrue(eventually(timeout: 30) { self.signedRows.count == 5 }, "expected 5 signed photos, found \(signedRows.count)")
        signedRows.firstMatch.tap()
        XCTAssertTrue(intactBadge.waitForExistence(timeout: 15))
        let planned = app.staticTexts["Series planned"]
        for _ in 0..<4 where !planned.exists { app.swipeUp() }
        XCTAssertTrue(planned.exists, "the photo doesn't carry its series")
        XCTAssertTrue(app.staticTexts["Series photo"].exists)
        XCTAssertTrue(app.staticTexts["Series interval (s)"].exists)
        snap("interval-detail")
    }

    func testIntervalSeriesStopsWhenTheAppLeavesTheScreen() {
        launch(["-JackdawFakeCamera"])
        chooseTimer("Series")
        app.buttons["Take photo"].tap()
        XCTAssertTrue(app.buttons["Stop series"].waitForExistence(timeout: 3))
        XCUIDevice.shared.press(.home)
        Thread.sleep(forTimeInterval: 2)
        app.activate()
        XCTAssertTrue(app.buttons["Take photo"].waitForExistence(timeout: 10))
        XCTAssertFalse(app.buttons["Stop series"].exists, "the series kept running in the background")
    }
}
