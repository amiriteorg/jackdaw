import XCTest

/// End-to-end flows in the Simulator. Each test starts from a clean app
/// (`-JackdawUITestReset`, debug builds only) and saves screenshots for review.
/// The Simulator has no camera, so camera capture is covered on devices only;
/// the recorder, signing, library, detail, protection and recovery run here.
final class JackdawUITests: XCTestCase {
    var app: XCUIApplication!

    override func setUp() {
        continueAfterFailure = false
        app = XCUIApplication()
        app.launchArguments = ["-JackdawUITestReset"]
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

    var libraryButton: XCUIElement { app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Library'")).firstMatch }

    func recordAudio(seconds: Double, mark: Bool = false) {
        app.buttons["AUDIO"].tap()
        app.buttons["Record"].tap()
        app.tap()  // lets the interruption monitor answer the microphone prompt
        XCTAssertTrue(app.buttons["Stop"].waitForExistence(timeout: 10), "recording did not start")
        Thread.sleep(forTimeInterval: seconds / 2)
        if mark { app.buttons["Mark"].tap() }
        Thread.sleep(forTimeInterval: seconds / 2)
        snap("recording")
        app.buttons["Stop"].tap()
    }

    func openLibrary() {
        XCTAssertTrue(libraryButton.waitForExistence(timeout: 5))
        libraryButton.tap()
        XCTAssertTrue(app.navigationBars["Library"].waitForExistence(timeout: 5))
    }

    func waitForSignedItem(timeout: TimeInterval = 20) -> XCUIElement {
        // A capture row: its label carries the short hash and the size ("90C7924C · 740 KB").
        let row = app.buttons.matching(NSPredicate(format: "label CONTAINS ' KB' OR label CONTAINS ' MB'")).firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: timeout), "no signed item appeared")
        return row
    }

    // MARK: Tests

    func testCaptureScreenOpensOnTheShutter() {
        XCTAssertTrue(app.buttons["Take photo"].waitForExistence(timeout: 5))
        for mode in ["PHOTO", "VIDEO", "AUDIO"] { XCTAssertTrue(app.buttons[mode].exists, mode) }
        app.buttons["AUDIO"].tap()
        XCTAssertTrue(app.buttons["Record"].waitForExistence(timeout: 3))
        snap("capture-audio-idle")
        app.buttons["Settings"].tap()
        XCTAssertTrue(app.navigationBars["Settings"].waitForExistence(timeout: 5))
        snap("settings")
        let identity = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Identity'")).firstMatch
        scrollTo(identity)
        identity.tap()
        XCTAssertTrue(app.navigationBars["Signing identity"].waitForExistence(timeout: 5))
        snap("signing-identity")
    }

    func testRecordingIsSignedAndVerifiedWithItsMarker() {
        recordAudio(seconds: 3, mark: true)
        openLibrary()
        let cell = waitForSignedItem()
        snap("library")
        cell.tap()
        XCTAssertTrue(app.staticTexts["INTACT"].waitForExistence(timeout: 10), "item did not verify as intact")
        XCTAssertTrue(app.staticTexts["Marker 1"].exists, "marker missing from the item")
        snap("detail")
        // Player: play, pause, jump to the marker.
        let play = app.buttons["Play"]
        XCTAssertTrue(play.waitForExistence(timeout: 5), "no play control")
        play.tap()
        XCTAssertTrue(app.buttons["Pause"].waitForExistence(timeout: 3), "playback did not start")
        app.buttons["Pause"].tap()
        app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Marker 1'")).firstMatch.tap()
        XCTAssertTrue(app.staticTexts["FILE"].waitForExistence(timeout: 5), "file facts missing")
        app.swipeUp()
        snap("detail-lower")
    }

    func testGridOpensItems() {
        recordAudio(seconds: 2)
        openLibrary()
        _ = waitForSignedItem()
        app.buttons["Show as grid"].tap()
        let cell = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'audio'")).firstMatch
        XCTAssertTrue(cell.waitForExistence(timeout: 5), "grid cell missing")
        snap("grid")
        cell.tap()
        // The grid opens the full-screen gallery, which checks the item as it opens.
        XCTAssertTrue(app.staticTexts["INTACT"].waitForExistence(timeout: 10))
        XCTAssertTrue(app.buttons["Details"].exists)
        snap("gallery-audio")
        app.buttons["Close"].tap()
        XCTAssertTrue(app.buttons["Show as list"].waitForExistence(timeout: 5))
        app.buttons["Show as list"].tap()
    }

    func testSelectModeSelectsAndFilesIntoAFolder() {
        app.terminate()
        app.launchArguments = ["-JackdawUITestReset", "-JackdawSeed"]
        app.launch()
        openLibrary()
        _ = waitForSignedItem()
        app.buttons["Select"].tap()
        XCTAssertTrue(app.buttons["Select all"].waitForExistence(timeout: 5), "select mode shows no action bar")
        app.buttons["Select all"].tap()
        XCTAssertTrue(app.buttons["Select none"].waitForExistence(timeout: 5), "select all selected nothing")
        app.buttons["File selected in a folder"].tap()
        app.buttons["New folder…"].tap()
        let field = app.textFields.firstMatch
        XCTAssertTrue(field.waitForExistence(timeout: 5))
        field.typeText("Harbour")
        app.buttons["File"].tap()
        app.buttons["Cancel"].tap()
        XCTAssertTrue(app.buttons["Harbour"].waitForExistence(timeout: 5), "folder chip missing")
        snap("folders")
    }

    func testCoveredCopyIsSignedWithoutTouchingTheOriginal() {
        app.terminate()
        app.launchArguments = ["-JackdawUITestReset", "-JackdawSeed"]
        app.launch()
        openLibrary()
        let photo = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'photo'")).firstMatch
        if !photo.waitForExistence(timeout: 3) { app.buttons["Show as grid"].tap() }
        XCTAssertTrue(photo.waitForExistence(timeout: 20), "seeded photos did not appear")
        photo.tap()
        XCTAssertTrue(app.staticTexts["INTACT"].waitForExistence(timeout: 10))
        app.buttons["Cover"].tap()
        app.buttons["Text"].tap()
        let save = app.buttons["Save copy"]
        // Enabled once text was found and covered.
        for _ in 0..<30 where !save.isEnabled { Thread.sleep(forTimeInterval: 0.5) }
        XCTAssertTrue(save.isEnabled, "text detection covered nothing")
        snap("cover-areas")
        save.tap()
        XCTAssertTrue(app.staticTexts["COPY"].waitForExistence(timeout: 20), "gallery did not move to the copy")
        XCTAssertTrue(app.staticTexts["INTACT"].waitForExistence(timeout: 10), "copy did not verify")
        snap("gallery-copy")
        app.buttons["Close"].tap()
        // Copies take no place in the sequence, so it stays unbroken.
        XCTAssertTrue(app.staticTexts["Sequence unbroken"].waitForExistence(timeout: 5))
    }

    func testRecordingInterruptedByAKillIsRecovered() {
        app.buttons["AUDIO"].tap()
        app.buttons["Record"].tap()
        app.tap()
        XCTAssertTrue(app.buttons["Stop"].waitForExistence(timeout: 10))
        Thread.sleep(forTimeInterval: 3)
        app.terminate()                   // the app dies mid-recording

        app.launchArguments = []          // relaunch without resetting
        app.launch()
        openLibrary()
        let cell = waitForSignedItem()
        cell.tap()
        XCTAssertTrue(app.staticTexts["INTACT"].waitForExistence(timeout: 10), "recovered recording did not verify")
        snap("recovered-detail")
        let note = app.staticTexts.matching(NSPredicate(format: "label CONTAINS 'recovered after the app stopped'")).firstMatch
        for _ in 0..<6 where !note.exists { app.swipeUp() }
        XCTAssertTrue(note.exists, "history does not say the recording was recovered")
        snap("recovered-history")
    }

    func testSecondPINOpensAnEmptyLibrary() {
        recordAudio(seconds: 2)
        openLibrary()
        _ = waitForSignedItem()
        app.buttons["Done"].tap()

        app.buttons["Settings"].tap()
        XCTAssertTrue(app.navigationBars["Settings"].waitForExistence(timeout: 5))
        let setPIN = app.buttons["Set app PIN"]
        scrollTo(setPIN)
        setPIN.tap()
        enterNewPIN("4821")
        let second = app.buttons["Set second PIN"]
        scrollTo(second)
        second.tap()
        enterNewPIN("0000")
        snap("settings-protection")
        app.buttons["Done"].tap()

        // Leave and come back: the app locks.
        XCUIDevice.shared.press(.home)
        app.activate()
        XCTAssertTrue(app.wait(for: .runningForeground, timeout: 10))
        Thread.sleep(forTimeInterval: 1.5)  // let the scene settle before presenting a sheet
        libraryButton.tap()
        XCTAssertTrue(app.staticTexts["Enter PIN"].waitForExistence(timeout: 5))
        snap("pin-pad")
        app.typeText("0000")
        app.buttons["Unlock"].tap()
        XCTAssertTrue(app.navigationBars["Library"].waitForExistence(timeout: 10))
        XCTAssertTrue(app.staticTexts["Nothing here yet"].waitForExistence(timeout: 5), "second PIN did not clear the library")
        snap("after-second-pin")
    }

    func testTenWrongPINsClearTheLibraryWhenEnabled() {
        recordAudio(seconds: 2)
        openLibrary()
        _ = waitForSignedItem()
        app.buttons["Done"].tap()

        app.buttons["Settings"].tap()
        XCTAssertTrue(app.navigationBars["Settings"].waitForExistence(timeout: 5))
        let setPIN = app.buttons["Set app PIN"]
        scrollTo(setPIN)
        setPIN.tap()
        enterNewPIN("4821")
        let toggle = app.switches["Clear after 10 wrong PINs"]
        scrollTo(toggle)
        toggle.switches.firstMatch.exists ? toggle.switches.firstMatch.tap() : toggle.tap()
        app.buttons["Done"].tap()

        XCUIDevice.shared.press(.home)
        app.activate()
        XCTAssertTrue(app.wait(for: .runningForeground, timeout: 10))
        Thread.sleep(forTimeInterval: 1.5)
        libraryButton.tap()
        XCTAssertTrue(app.staticTexts["Enter PIN"].waitForExistence(timeout: 5))
        for _ in 0..<10 {
            app.typeText("1111")
            app.buttons["Unlock"].tap()
            Thread.sleep(forTimeInterval: 0.8)
        }
        app.typeText("4821")
        app.buttons["Unlock"].tap()
        XCTAssertTrue(app.navigationBars["Library"].waitForExistence(timeout: 10))
        XCTAssertTrue(app.staticTexts["Nothing here yet"].waitForExistence(timeout: 5), "ten wrong PINs did not clear the library")
        snap("after-ten-wrong-pins")
    }

    func testHoldToClearEmptiesTheLibrary() {
        recordAudio(seconds: 2)
        openLibrary()
        _ = waitForSignedItem()
        app.buttons["Done"].tap()
        app.buttons["Settings"].tap()
        XCTAssertTrue(app.navigationBars["Settings"].waitForExistence(timeout: 5))
        let hold = app.buttons["Hold to clear everything"]
        scrollTo(hold)
        hold.press(forDuration: 2.6)
        XCTAssertTrue(app.alerts.firstMatch.waitForExistence(timeout: 10))
        app.alerts.firstMatch.buttons.firstMatch.tap()
        app.buttons["Done"].tap()
        openLibrary()
        XCTAssertTrue(app.staticTexts["Nothing here yet"].waitForExistence(timeout: 5))
    }

    /// Lists load rows lazily: scroll until the element exists and is on screen.
    func scrollTo(_ element: XCUIElement, file: StaticString = #filePath, line: UInt = #line) {
        for _ in 0..<8 where !(element.exists && element.isHittable) {
            app.swipeUp()
        }
        XCTAssertTrue(element.waitForExistence(timeout: 3), "could not scroll to \(element)", file: file, line: line)
    }

    func enterNewPIN(_ pin: String) {
        let first = app.secureTextFields["New PIN (4–12 digits)"]
        XCTAssertTrue(first.waitForExistence(timeout: 5))
        first.tap(); first.typeText(pin)
        let second = app.secureTextFields["Repeat PIN"]
        second.tap(); second.typeText(pin)
        app.buttons["Save"].tap()
    }
}
