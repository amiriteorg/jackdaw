import XCTest

/// Library tools in the Simulator: the timeline, the proof report and comparing two captures.
/// Each test starts from a clean app seeded with signed samples (three photos, a recording).
final class LibraryToolsUITests: XCTestCase {
    var app: XCUIApplication!

    override func setUp() {
        continueAfterFailure = false
        app = XCUIApplication()
        app.launchArguments = ["-JackdawUITestReset", "-JackdawSeed"]
        app.launch()
        let library = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Library'")).firstMatch
        XCTAssertTrue(library.waitForExistence(timeout: 10))
        library.tap()
        XCTAssertTrue(app.navigationBars["Library"].waitForExistence(timeout: 5))
        let audio = app.buttons.matching(NSPredicate(format: "label CONTAINS 'WAV'")).firstMatch
        XCTAssertTrue(audio.waitForExistence(timeout: 40), "seed did not finish signing")
    }

    func snap(_ name: String) {
        let shot = XCTAttachment(screenshot: app.screenshot())
        shot.name = name
        shot.lifetime = .keepAlways
        add(shot)
    }

    func labelled(_ text: String) -> XCUIElement {
        app.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS %@", text)).firstMatch
    }

    func caseTool(_ name: String) {
        app.buttons["Case tools"].tap()
        let item = app.buttons[name]
        XCTAssertTrue(item.waitForExistence(timeout: 5), "\(name) missing from the case tools")
        item.tap()
    }

    /// Captures sit on the axis with what their time rests on; gaps fold; zoom changes the ticks.
    func testTimelineShowsCapturesGapsAndClockSource() {
        caseTool("Timeline")
        XCTAssertTrue(app.navigationBars["Timeline"].waitForExistence(timeout: 5))
        let photo = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'photo,'")).firstMatch
        XCTAssertTrue(photo.waitForExistence(timeout: 5), "no photo on the timeline")
        // Each capture says plainly whether its time rests on a timestamp or the phone alone.
        XCTAssertTrue(photo.label.contains("Phone clock only") || photo.label.contains("Trusted timestamp"), photo.label)
        XCTAssertTrue(labelled("without captures").exists, "the 28-minute stretches between samples weren't folded")
        snap("timeline-fit")

        let ticks = labelled("Ticks every")
        XCTAssertTrue(ticks.exists)
        let before = ticks.label
        app.buttons["Zoom in"].tap()
        app.buttons["Zoom in"].tap()
        XCTAssertNotEqual(labelled("Ticks every").label, before, "zooming in didn't change the scale")
        snap("timeline-zoomed")

        app.buttons["Filter"].tap()
        app.buttons["Recordings"].tap()
        let audio = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'audio,'")).firstMatch
        XCTAssertTrue(audio.waitForExistence(timeout: 5), "the recording isn't shown")
        XCTAssertFalse(app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'photo,'")).firstMatch.exists, "photos weren't filtered out")
        audio.tap()
        XCTAssertTrue(app.descendants(matching: .any).matching(NSPredicate(format: "label == 'INTACT'")).firstMatch.waitForExistence(timeout: 10),
                      "the timeline didn't open the item")
    }

    /// A report for a selection checks each file and states the counts it found.
    func testProofReportForASelection() {
        app.buttons["Select"].tap()
        app.buttons["Select all"].tap()
        XCTAssertTrue(app.navigationBars["4 selected"].waitForExistence(timeout: 5))
        app.buttons["More actions"].tap()
        app.buttons["Proof report (PDF)"].tap()
        XCTAssertTrue(app.navigationBars["Proof report"].waitForExistence(timeout: 5))
        XCTAssertTrue(labelled("4 intact").waitForExistence(timeout: 30), "the report didn't count four intact items")
        XCTAssertTrue(labelled("0 altered").exists)
        XCTAssertTrue(app.buttons["Share report"].isEnabled)
        snap("proof-report")
        app.buttons["Share report"].tap()
        XCTAssertTrue(app.otherElements["ActivityListView"].waitForExistence(timeout: 10) || app.cells.firstMatch.waitForExistence(timeout: 5),
                      "no share sheet")
        snap("proof-report-share")
    }

    /// The export menu carries the report as a checkbox that stays checked.
    func testExportCanIncludeTheReport() {
        app.buttons["Select"].tap()
        app.buttons["Select all"].tap()
        app.buttons["Export"].tap()
        let option = app.buttons["Include proof report (PDF)"].exists ? app.buttons["Include proof report (PDF)"] : app.switches["Include proof report (PDF)"]
        XCTAssertTrue(option.waitForExistence(timeout: 5), "no report option in the export menu")
        option.tap()
        snap("export-menu-checked")
        let export = app.buttons["Export 4 items"]
        XCTAssertTrue(export.waitForExistence(timeout: 3), "the menu closed when the checkbox was ticked")
        export.tap()
        XCTAssertTrue(app.otherElements["ActivityListView"].waitForExistence(timeout: 40) || app.cells.firstMatch.waitForExistence(timeout: 5),
                      "the export didn't reach the share sheet")
        snap("export-with-report")
    }

    /// Two selected photos open side by side with their states; a wipe is saved as a signed copy.
    func testCompareTwoPhotosAndSaveACopy() {
        app.buttons["Select"].tap()
        let photos = app.buttons.matching(NSPredicate(format: "label CONTAINS 'JPEG' AND (label CONTAINS ' KB' OR label CONTAINS ' MB')"))
        XCTAssertTrue(photos.element(boundBy: 1).waitForExistence(timeout: 5))
        photos.element(boundBy: 0).tap()
        photos.element(boundBy: 1).tap()
        XCTAssertTrue(app.navigationBars["2 selected"].waitForExistence(timeout: 5))
        app.buttons["More actions"].tap()
        app.buttons["Compare"].tap()
        XCTAssertTrue(app.navigationBars["Compare"].waitForExistence(timeout: 5))
        let a = labelled("A: photo"), b = labelled("B: photo")
        XCTAssertTrue(a.waitForExistence(timeout: 10) && b.exists, "both sides should be shown")
        let intact = NSPredicate(format: "label CONTAINS 'intact'")
        for side in [a, b] {
            let done = expectation(for: intact, evaluatedWith: side)
            wait(for: [done], timeout: 15)
        }
        XCTAssertTrue(a.label.contains("Back Wide"), "lens missing: \(a.label)")
        snap("compare-side-by-side")
        app.buttons["Wipe"].tap()
        XCTAssertTrue(app.sliders["Wipe"].waitForExistence(timeout: 3))
        app.buttons["Difference"].tap()
        snap("compare-difference")
        app.buttons["Wipe"].tap()
        app.buttons["Save as a copy"].tap()
        XCTAssertTrue(labelled("Saved and signed as a copy").waitForExistence(timeout: 30), "the comparison wasn't saved")
        snap("compare-saved")
        app.navigationBars["Compare"].buttons["Done"].tap()
        app.buttons["Cancel"].tap()
        XCTAssertTrue(app.staticTexts["COPY"].waitForExistence(timeout: 10), "the copy isn't in the library")
        // Copies take no place in the sequence.
        XCTAssertTrue(app.staticTexts["Sequence unbroken"].exists)
    }

    /// An item's share menu offers to compare it with another, chosen from the library.
    func testCompareWithFromAnItem() {
        app.buttons.matching(NSPredicate(format: "label CONTAINS 'JPEG' AND (label CONTAINS ' KB' OR label CONTAINS ' MB')")).firstMatch.tap()
        XCTAssertTrue(app.descendants(matching: .any).matching(NSPredicate(format: "label == 'INTACT'")).firstMatch.waitForExistence(timeout: 10))
        app.buttons["Share"].tap()
        app.buttons["Compare with…"].tap()
        XCTAssertTrue(app.navigationBars["Compare with"].waitForExistence(timeout: 5), "no picker for the other side")
        let choice = app.buttons.matching(NSPredicate(format: "label CONTAINS 'JPEG' AND (label CONTAINS ' KB' OR label CONTAINS ' MB')")).firstMatch
        XCTAssertTrue(choice.waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons.matching(NSPredicate(format: "label CONTAINS 'WAV'")).firstMatch.exists, "a recording can't be compared")
        choice.tap()
        XCTAssertTrue(labelled("B: photo").waitForExistence(timeout: 10), "the chosen item isn't B")
        snap("compare-from-item")
    }
}
