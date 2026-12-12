import XCTest

/// Signed notes, timestamps added later and the witness sheets, in the Simulator. The radio
/// link between two phones isn't exercised here: it needs two devices.
@MainActor
final class TrustUITests: XCTestCase {
    var app: XCUIApplication!

    override func setUp() async throws {
        continueAfterFailure = false
        app = XCUIApplication()
        addUIInterruptionMonitor(withDescription: "Permissions") { alert in
            MainActor.assumeIsolated {
                for label in ["Allow", "OK", "Allow While Using App"] where alert.buttons[label].exists {
                    alert.buttons[label].tap()
                    return true
                }
                return false
            }
        }
    }

    func snap(_ name: String) {
        let shot = XCTAttachment(screenshot: app.screenshot())
        shot.name = name
        shot.lifetime = .keepAlways
        add(shot)
    }

    /// Launches with seeded samples and opens the recording's details.
    func openSeededRecording(_ extra: [String] = []) {
        app.launchArguments = ["-JackdawUITestReset", "-JackdawSeed"] + extra
        app.launch()
        let library = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Library'")).firstMatch
        XCTAssertTrue(library.waitForExistence(timeout: 10))
        library.tap()
        let audio = app.buttons.matching(NSPredicate(format: "label CONTAINS 'WAV'")).firstMatch
        XCTAssertTrue(audio.waitForExistence(timeout: 40), "seed did not finish signing")
        audio.tap()
        XCTAssertTrue(app.buttons["Verify again"].waitForExistence(timeout: 10), "details did not open")
    }

    func scrollTo(_ element: XCUIElement, file: StaticString = #filePath, line: UInt = #line) {
        for _ in 0..<10 where !(element.exists && element.isHittable) { app.swipeUp() }
        XCTAssertTrue(element.waitForExistence(timeout: 3), "could not scroll to \(element)", file: file, line: line)
    }

    func testNotesAreSignedAndEditingAddsAnEntry() {
        openSeededRecording()
        let field = app.textFields["notesField"].exists ? app.textFields["notesField"] : app.textViews["notesField"]
        scrollTo(field)
        field.tap()
        field.typeText("Door was open")
        let save = app.buttons["Sign and save note"]
        XCTAssertTrue(save.waitForExistence(timeout: 3))
        save.tap()
        let first = app.staticTexts["Entry 1"]
        XCTAssertTrue(first.waitForExistence(timeout: 10), "the signed entry isn't shown")
        let signed = app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH 'Signed · key'")).firstMatch
        XCTAssertTrue(signed.waitForExistence(timeout: 5), "the entry's signature state isn't shown")
        snap("notes-one-entry")

        scrollTo(field)
        field.tap()
        field.typeText(", window broken")
        XCTAssertTrue(save.waitForExistence(timeout: 3))
        save.tap()
        XCTAssertTrue(app.staticTexts["Entry 2"].waitForExistence(timeout: 10), "editing didn't add an entry")
        XCTAssertTrue(app.staticTexts["Entry 1"].exists, "the first entry was replaced")
        XCTAssertTrue(app.staticTexts["Door was open"].exists, "the first entry's text changed")
        snap("notes-two-entries")
    }

    func testCaptureSignedOfflineShowsItsTimestampWaiting() {
        openSeededRecording(["-JackdawUnreachableTimestamp"])
        let card = app.otherElements["laterTimestampCard"]
        let waiting = app.staticTexts["Waiting for a connection"]
        XCTAssertTrue(waiting.waitForExistence(timeout: 10) || card.waitForExistence(timeout: 1),
                      "a capture signed offline doesn't say its timestamp is waiting")
        XCTAssertTrue(waiting.exists)
        XCTAssertTrue(app.staticTexts["waiting"].exists, "the Timestamp fact doesn't say waiting")
        snap("timestamp-waiting")
    }

    func testCaptureTimestampedOrNotShowsNoWaitingCard() {
        // Timestamping off: nothing is owed, so nothing waits.
        app.launchArguments = ["-JackdawUITestReset"]
        app.launch()
        app.buttons["Settings"].tap()
        let timestamp = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Trusted timestamp'")).firstMatch
        scrollTo(timestamp)
        timestamp.tap()
        let toggle = app.switches["Trusted timestamp"]
        XCTAssertTrue(toggle.waitForExistence(timeout: 5))
        if toggle.value as? String == "1" { toggle.switches.firstMatch.exists ? toggle.switches.firstMatch.tap() : toggle.tap() }
        XCTAssertEqual(toggle.value as? String, "0")
        app.terminate()
        app.launchArguments = ["-JackdawSeed"]
        app.launch()
        let library = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Library'")).firstMatch
        XCTAssertTrue(library.waitForExistence(timeout: 10))
        library.tap()
        let audio = app.buttons.matching(NSPredicate(format: "label CONTAINS 'WAV'")).firstMatch
        XCTAssertTrue(audio.waitForExistence(timeout: 40))
        audio.tap()
        XCTAssertTrue(app.buttons["Verify again"].waitForExistence(timeout: 10))
        XCTAssertFalse(app.staticTexts["Waiting for a connection"].exists)
        XCTAssertTrue(app.staticTexts["none"].exists, "the Timestamp fact should say none")
    }

    func testWitnessSheetsShowWhatIsSentAndStopWhenClosed() {
        openSeededRecording()
        let ask = app.buttons["Ask a witness"]
        scrollTo(ask)
        ask.tap()
        XCTAssertTrue(app.navigationBars["Ask a witness"].waitForExistence(timeout: 5))
        app.tap()  // lets the interruption monitor answer the local network prompt
        XCTAssertTrue(app.staticTexts["Fingerprint"].waitForExistence(timeout: 10), "what is sent isn't shown")
        XCTAssertTrue(app.staticTexts["Signing key"].exists)
        snap("ask-witness")
        app.buttons["Cancel"].tap()
        XCTAssertFalse(app.navigationBars["Ask a witness"].waitForExistence(timeout: 2))

        app.navigationBars.buttons.element(boundBy: 0).tap()  // back to the library
        let tools = app.buttons["Case tools"]
        XCTAssertTrue(tools.waitForExistence(timeout: 5))
        tools.tap()
        app.buttons["Be a witness"].tap()
        XCTAssertTrue(app.navigationBars["Be a witness"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["This phone shows as"].waitForExistence(timeout: 5))
        // The row reads as one element: "This phone shows as, Jackdaw 65D4".
        let name = app.staticTexts.matching(NSPredicate(format: "label MATCHES 'This phone shows as, Jackdaw [0-9A-F]{4}'")).firstMatch
        snap("be-witness")
        XCTAssertTrue(name.exists, "the random name this phone shows as isn't there")
        app.buttons["Close"].tap()
        XCTAssertFalse(app.navigationBars["Be a witness"].waitForExistence(timeout: 2))
    }
}
