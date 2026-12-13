import XCTest

/// The dictaphone's waveform, named markers, live transcript and stereo option, and the
/// recording player, summary and disguised-voice copy. Clean app each time
/// (`-JackdawUITestReset`, debug builds only). Main actor: XCUIElement is isolated to it.
@MainActor
final class DictaphoneUITests: XCTestCase {
    var app: XCUIApplication!

    override func setUp() {
        continueAfterFailure = false
    }

    /// Each test launches here (XCTest's setUp isn't on the main actor, XCUIApplication is).
    func launch(_ extra: [String] = []) {
        app = XCUIApplication()
        app.launchArguments = ["-JackdawUITestReset"] + extra
        addUIInterruptionMonitor(withDescription: "Permissions") { alert in
            for label in ["Allow", "OK", "Allow While Using App"] where alert.buttons[label].exists {
                alert.buttons[label].tap()
                return true
            }
            return false
        }
        app.launch()
    }

    // MARK: Helpers

    func snap(_ name: String) {
        let shot = XCTAttachment(screenshot: app.screenshot())
        shot.name = name
        shot.lifetime = .keepAlways
        add(shot)
    }

    var intactBadge: XCUIElement { app.descendants(matching: .any).matching(NSPredicate(format: "label == 'INTACT'")).firstMatch }

    func any(_ format: String) -> XCUIElement {
        app.descendants(matching: .any).matching(NSPredicate(format: format)).firstMatch
    }

    func startRecording() {
        app.buttons["AUDIO"].tap()
        app.buttons["Record"].tap()
        app.tap()  // lets the interruption monitor answer the microphone prompt
        XCTAssertTrue(app.buttons["Stop"].waitForExistence(timeout: 10), "recording did not start")
    }

    func openLibrary() {
        let library = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Library'")).firstMatch
        XCTAssertTrue(library.waitForExistence(timeout: 5))
        library.tap()
        XCTAssertTrue(app.navigationBars["Library"].waitForExistence(timeout: 5))
    }

    func openNewestRecording() {
        openLibrary()
        let row = app.buttons.matching(NSPredicate(format: "label CONTAINS ' KB' OR label CONTAINS ' MB'")).firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 20), "no signed item appeared")
        row.tap()
        XCTAssertTrue(intactBadge.waitForExistence(timeout: 10), "item did not verify as intact")
    }

    func openSeededRecording(_ extra: [String] = []) {
        launch(["-JackdawSeed"] + extra)
        openLibrary()
        let audio = app.buttons.matching(NSPredicate(format: "label CONTAINS 'WAV'")).firstMatch
        XCTAssertTrue(audio.waitForExistence(timeout: 30), "seed did not finish signing")
        audio.tap()
        XCTAssertTrue(intactBadge.waitForExistence(timeout: 10), "item did not verify as intact")
    }

    func openPlayer() {
        let open = app.buttons["Open player"]
        XCTAssertTrue(open.waitForExistence(timeout: 5), "no player button")
        open.tap()
        XCTAssertTrue(app.navigationBars["Player"].waitForExistence(timeout: 5), "player did not open")
    }

    /// The player's own controls (the item's player and transcript are still behind it).
    var playerPlay: XCUIElement { app.buttons["player.play"] }
    func playerLine(_ text: String) -> XCUIElement {
        app.buttons.matching(NSPredicate(format: "identifier == 'player.line' AND label CONTAINS %@", text)).firstMatch
    }
    func playerMarker(_ label: String) -> XCUIElement {
        app.buttons.matching(NSPredicate(format: "identifier == 'player.marker' AND label BEGINSWITH %@", label)).firstMatch
    }
    /// The one on screen, where the item's own card behind the player has the same control.
    func onScreen(_ query: XCUIElementQuery) -> XCUIElement {
        query.allElementsBoundByIndex.first { $0.isHittable } ?? query.firstMatch
    }

    func waitForLabel(_ element: XCUIElement, _ label: String, timeout: TimeInterval = 3) -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if element.exists, element.label == label { return true }
            Thread.sleep(forTimeInterval: 0.2)
        }
        return false
    }

    func toggleSetting(_ label: String) {
        app.buttons["Settings"].tap()
        XCTAssertTrue(app.navigationBars["Settings"].waitForExistence(timeout: 5))
        let toggle = app.switches[label]
        for _ in 0..<8 where !(toggle.exists && toggle.isHittable) { app.swipeUp() }
        XCTAssertTrue(toggle.exists, "no \(label) setting")
        toggle.switches.firstMatch.exists ? toggle.switches.firstMatch.tap() : toggle.tap()
        app.tap()  // answers a permission prompt, if one opened
        XCTAssertEqual(toggle.value as? String, "1", "\(label) did not turn on")
        app.buttons["Done"].tap()
    }

    // MARK: Tests

    /// While recording: a waveform, a marker dropped with one tap and named from the list (one
    /// tap on the line under the waveform shows it); the name reaches the signed item (as a
    /// note), and the player jumps to it.
    func testMarkerNamedWhileRecordingReachesTheItemAndPlayer() {
        launch()
        startRecording()
        XCTAssertTrue(any("label == 'Input level'").waitForExistence(timeout: 3), "no live waveform")
        Thread.sleep(forTimeInterval: 1.5)
        app.buttons["Mark"].tap()
        let markers = app.buttons["dictaphone.markers"]
        XCTAssertTrue(markers.waitForExistence(timeout: 3), "no way to the markers")
        XCTAssertTrue(markers.label.contains("1 marker"), "the line doesn't count the marker")
        markers.tap()
        let row = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Marker 1 at'")).firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 3), "marker missing from the list")
        row.tap()
        let field = app.alerts.textFields.firstMatch
        XCTAssertTrue(field.waitForExistence(timeout: 5), "naming did not open")
        field.typeText("Boiler")
        app.alerts.buttons["Save"].tap()
        XCTAssertTrue(app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Marker 1 at' AND label CONTAINS 'Boiler'")).firstMatch
            .waitForExistence(timeout: 3), "marker name not shown")
        snap("dictaphone-recording")
        Thread.sleep(forTimeInterval: 1)
        app.buttons["Stop"].tap()

        openNewestRecording()
        XCTAssertTrue(app.staticTexts["Marker 1 · Boiler"].waitForExistence(timeout: 5), "marker name missing from the item")
        openPlayer()
        app.buttons["Markers"].tap()
        let marker = playerMarker("Marker 1, Boiler")
        XCTAssertTrue(marker.waitForExistence(timeout: 5), "marker missing from the player")
        XCTAssertTrue(any("label CONTAINS 'Names are notes kept with it, not signed'").exists)
        marker.tap()
        XCTAssertTrue(waitForLabel(playerPlay, "Pause"), "jumping to the marker did not play")
        snap("player-markers")
        playerPlay.tap()
    }

    /// Player transport: speed (pitch kept), ±15 s and voice boost, all on playback only.
    func testPlayerSpeedSkipAndVoiceBoost() {
        openSeededRecording()
        openPlayer()
        let speed = app.buttons["player.speed"]
        XCTAssertTrue(speed.waitForExistence(timeout: 5))
        speed.tap()
        app.buttons["0.5×"].tap()
        XCTAssertEqual(speed.value as? String, "0.5×")
        // Voice boost is in More; while on, the player says so with a control that turns it off.
        app.buttons["player.more"].tap()
        app.buttons["Voice boost"].tap()
        let boost = app.buttons["player.boost"]
        XCTAssertTrue(boost.waitForExistence(timeout: 3), "voice boost did not turn on")
        XCTAssertEqual(boost.value as? String, "On")
        XCTAssertTrue(app.staticTexts["Voice boost is for listening only. The recording is unchanged."].exists)
        playerPlay.tap()
        XCTAssertTrue(waitForLabel(playerPlay, "Pause"), "playback did not start")
        Thread.sleep(forTimeInterval: 1.5)
        // The full player's own buttons: the inline player behind it skips 15 s too.
        let forward = app.buttons["player.forward"]
        XCTAssertEqual(forward.label, "Forward 15 seconds")
        forward.tap()  // past the 14 s end: stops there
        XCTAssertTrue(waitForLabel(playerPlay, "Play", timeout: 5), "skipping past the end did not stop")
        let back = app.buttons["player.back"]
        XCTAssertEqual(back.label, "Back 15 seconds")
        back.tap()
        snap("player-transport")
        app.buttons["Done"].tap()
        // The original still verifies after all of that.
        XCTAssertTrue(intactBadge.waitForExistence(timeout: 10))
    }

    /// The transcript follows playback, tapping a line plays from it, search narrows the lines,
    /// and the summary is made on the device, labelled as generated and unsigned, and editable.
    func testTranscriptSearchAndGeneratedSummary() {
        openSeededRecording(["-JackdawSeedTranscript"])
        openPlayer()
        let line = playerLine("landlord at the flat")
        XCTAssertTrue(line.waitForExistence(timeout: 10), "transcript lines missing")
        let search = app.textFields["Search transcript"]
        search.tap()
        search.typeText("plumber")
        XCTAssertTrue(app.staticTexts["1 line"].waitForExistence(timeout: 3), "search did not narrow the lines")
        XCTAssertFalse(line.exists, "a line without the term is still shown")
        playerLine("Call the plumber").tap()
        XCTAssertTrue(waitForLabel(playerPlay, "Pause"), "tapping a line did not play from it")
        snap("player-transcript-search")
        playerPlay.tap()
        app.buttons["Clear search"].tap()

        app.buttons["Markers"].tap()
        XCTAssertTrue(playerMarker("Marker 1, Boiler noise").waitForExistence(timeout: 5), "seeded marker name missing")

        app.buttons["player.more"].tap()
        app.buttons["Summary"].tap()
        XCTAssertTrue(app.navigationBars["Summary"].waitForExistence(timeout: 5), "summary did not open from More")
        XCTAssertTrue(app.buttons["Summarise"].waitForExistence(timeout: 5))
        onScreen(app.buttons.matching(identifier: "Summarise")).tap()
        XCTAssertTrue(app.staticTexts["Action items"].waitForExistence(timeout: 30), "no summary")
        XCTAssertTrue(app.staticTexts["generated · not signed"].exists, "summary not labelled as unsigned")
        let how = any("label CONTAINS 'Not signed and not part of the recording'")
        XCTAssertTrue(how.exists, "summary does not say it isn't part of the recording")
        snap("player-summary")
        onScreen(app.buttons.matching(identifier: "Edit")).tap()
        // A multi-line field: a text view to XCUITest.
        let field = app.descendants(matching: .any).matching(identifier: "summary.text").firstMatch
        XCTAssertTrue(field.waitForExistence(timeout: 3), "summary editor did not open")
        field.tap()
        field.typeText(" Checked.")
        onScreen(app.buttons.matching(identifier: "Save summary")).tap()
        XCTAssertTrue(any("label CONTAINS 'then edited'").waitForExistence(timeout: 5), "edit not recorded")
        app.navigationBars["Summary"].buttons["Done"].tap()
        app.navigationBars["Player"].buttons["Done"].tap()
        XCTAssertTrue(intactBadge.waitForExistence(timeout: 10), "the original no longer verifies")
    }

    /// A disguised-voice copy is signed as a copy, the original untouched, with the warning
    /// that a pitch shift may not be enough.
    func testDisguisedVoiceCopyIsSignedAsACopy() {
        openSeededRecording()
        app.buttons["Share"].tap()
        app.buttons["Disguised voice copy…"].tap()
        XCTAssertTrue(app.navigationBars["Disguised voice copy"].waitForExistence(timeout: 5))
        XCTAssertTrue(any("label BEGINSWITH 'A pitch shift is not guaranteed to make a voice unrecognisable'").exists, "no warning")
        app.sliders["Pitch shift"].adjust(toNormalizedSliderPosition: 0.9)
        snap("disguise")
        app.buttons["Save copy"].tap()
        let banner = app.buttons.matching(NSPredicate(format: "label CONTAINS 'Copy saved and signed'")).firstMatch
        XCTAssertTrue(banner.waitForExistence(timeout: 30), "copy not saved")
        XCTAssertTrue(intactBadge.exists, "the original no longer verifies")
        banner.tap()
        XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH 'Voice pitch shifted up'")).firstMatch
            .waitForExistence(timeout: 10), "copy does not say what was done")
        XCTAssertTrue(intactBadge.waitForExistence(timeout: 10), "disguised copy did not verify")
        snap("disguised-copy")
    }

    /// The live transcript runs beside the recorder (or says plainly why it can't), and the
    /// recording is signed and intact either way.
    func testLiveTranscriptRunsBesideTheRecorder() {
        launch()
        toggleSetting("Live transcript")
        startRecording()
        let live = any("label == 'Live transcript'")
        let unavailable = any("label CONTAINS 'transcription isn' OR label CONTAINS 'Speech recognition is off' OR label CONTAINS 'live transcript couldn' OR label CONTAINS 'live transcript stopped'")
        let deadline = Date().addingTimeInterval(8)
        while Date() < deadline, !live.exists, !unavailable.exists { Thread.sleep(forTimeInterval: 0.25) }
        XCTAssertTrue(live.exists || unavailable.exists, "the live transcript neither runs nor says why")
        snap(live.exists ? "live-transcript" : "live-transcript-unavailable")
        Thread.sleep(forTimeInterval: 3)
        XCTAssertTrue(app.buttons["Stop"].exists, "recording stopped while the transcript ran")
        app.buttons["Stop"].tap()
        openNewestRecording()
        XCTAssertTrue(app.staticTexts["Length"].exists, "the recording has no length")
        snap("live-transcript-item")
    }

    /// Stereo where the microphones give it; otherwise mono, said on screen and signed.
    func testStereoOptionSignsTheChannelLayout() {
        launch()
        toggleSetting("Stereo")
        app.buttons["AUDIO"].tap()
        XCTAssertTrue(any("label CONTAINS 'stereo where the microphones allow'").waitForExistence(timeout: 3))
        app.buttons["Record"].tap()
        app.tap()
        XCTAssertTrue(app.buttons["Stop"].waitForExistence(timeout: 10))
        let state = any("label CONTAINS '· stereo' OR label CONTAINS 'stereo isn'")
        XCTAssertTrue(state.waitForExistence(timeout: 3), "the dictaphone doesn't say whether it records stereo")
        snap("stereo-recording")
        Thread.sleep(forTimeInterval: 2)
        app.buttons["Stop"].tap()
        openNewestRecording()
        let layout = app.staticTexts["Channel layout"]
        for _ in 0..<6 where !layout.exists { app.swipeUp() }
        XCTAssertTrue(layout.exists, "the channel layout isn't shown from the signed settings")
        snap("stereo-item")
    }
}
