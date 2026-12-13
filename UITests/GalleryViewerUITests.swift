import XCTest

/// The viewer's own tools: the info panel, the video player, filters and search, select mode,
/// rotate and crop, and the noise log chart. Starts from a clean app seeded with signed samples.
final class GalleryViewerUITests: XCTestCase {
    var app: XCUIApplication!

    override func setUp() {
        continueAfterFailure = false
        app = XCUIApplication()
    }

    /// Opens the library as a grid once `items` captures are signed.
    func launch(_ extra: [String] = [], items: Int = 4) {
        app.launchArguments = ["-JackdawUITestReset", "-JackdawSeed"] + extra
        app.launch()
        let library = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Library'")).firstMatch
        XCTAssertTrue(library.waitForExistence(timeout: 10))
        library.tap()
        XCTAssertTrue(app.navigationBars["Library"].waitForExistence(timeout: 5))
        let done = app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", "–\(items) ·")).firstMatch
        XCTAssertTrue(done.waitForExistence(timeout: 180), "seed did not finish signing")
        app.buttons["Show as grid"].tap()
    }

    func snap(_ name: String) {
        let shot = XCTAttachment(screenshot: app.screenshot())
        shot.name = name
        shot.lifetime = .keepAlways
        add(shot)
    }

    func any(_ label: String) -> XCUIElement {
        app.descendants(matching: .any).matching(NSPredicate(format: "label == %@", label)).firstMatch
    }

    func cell(_ kind: String) -> XCUIElement {
        app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", kind)).firstMatch
    }

    /// The filmstrip thumbnail of the item showing.
    var showing: XCUIElement {
        app.buttons.matching(NSPredicate(format: "selected == true AND (label BEGINSWITH 'photo' OR label BEGINSWITH 'audio' OR label BEGINSWITH 'video' OR label BEGINSWITH 'log')")).firstMatch
    }

    func open(_ kind: String) {
        let target = cell(kind)
        XCTAssertTrue(target.waitForExistence(timeout: 10), "no \(kind) in the grid")
        target.tap()
        XCTAssertTrue(app.buttons["Details"].waitForExistence(timeout: 5), "the viewer did not open")
    }

    var intact: XCUIElement { any("INTACT") }

    // MARK: Info panel

    /// Swiping up on a photo opens its facts: state, time and clock, signer, camera, place;
    /// one tap goes on to the full details.
    func testSwipeUpOpensTheInfoPanel() {
        launch()
        open("photo")
        XCTAssertTrue(intact.waitForExistence(timeout: 20))
        app.swipeUp()
        XCTAssertTrue(app.navigationBars["Info"].waitForExistence(timeout: 5), "swiping up did not open the info panel")
        XCTAssertTrue(any("Signature intact").waitForExistence(timeout: 10))
        for label in ["Taken", "Clock", "Signed by", "Place", "Format", "Size"] {
            XCTAssertTrue(any(label).waitForExistence(timeout: 5), "no \(label) in the info panel")
        }
        snap("info-panel")
        app.buttons["info.details"].tap()
        XCTAssertTrue(app.buttons["Verify again"].waitForExistence(timeout: 10), "Full details did not open")
        snap("info-full-details")
        app.navigationBars.buttons.element(boundBy: 0).tap()
        app.buttons["Done"].firstMatch.tap()
        XCTAssertTrue(app.navigationBars["Info"].waitForNonExistence(timeout: 5))
        // Details opens the same panel.
        app.buttons["Details"].tap()
        XCTAssertTrue(app.navigationBars["Info"].waitForExistence(timeout: 5), "Details did not open the info panel")
        app.buttons["Done"].firstMatch.tap()
        XCTAssertTrue(app.buttons["Details"].waitForExistence(timeout: 5))
    }

    /// The first seeded photo carries a place: written as coordinates and accuracy, no map.
    func testInfoPanelGivesThePlaceAsCoordinates() {
        launch()
        let photos = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'photo'"))
        XCTAssertTrue(photos.firstMatch.waitForExistence(timeout: 10))
        // The grid is newest first; the photo with a place was taken first.
        photos.element(boundBy: photos.count - 1).tap()
        XCTAssertTrue(app.buttons["Details"].waitForExistence(timeout: 5))
        app.buttons["Details"].tap()
        let place = app.staticTexts["52.516275, 13.377704 · ±8 m"]
        XCTAssertTrue(place.waitForExistence(timeout: 10), "coordinates missing")
        XCTAssertFalse(app.maps.firstMatch.exists, "a map would load tiles from a server")
        snap("info-place")
    }

    // MARK: Video

    /// The player steps single frames, changes speed and mute, jumps to markers, scrubs on
    /// its filmstrip, and saves the frame showing as a signed copy.
    func testVideoPlayerStepsScrubsAndSavesAFrame() {
        launch(["-JackdawSeedVideo"], items: 5)
        open("video")
        let scrubber = app.otherElements["video.scrubber"]
        XCTAssertTrue(scrubber.waitForExistence(timeout: 10), "no filmstrip scrubber")
        let frame = app.staticTexts["video.frame"]
        XCTAssertTrue(frame.waitForExistence(timeout: 5))
        XCTAssertEqual(frame.label, "Frame 1")
        app.buttons["video.frameForward"].tap()
        XCTAssertTrue(frame.wait(for: NSPredicate(format: "label == 'Frame 2'"), timeout: 5), "next frame did not step: \(frame.label)")
        app.buttons["video.frameForward"].tap()
        XCTAssertTrue(frame.wait(for: NSPredicate(format: "label == 'Frame 3'"), timeout: 5))
        app.buttons["video.frameBack"].tap()
        XCTAssertTrue(frame.wait(for: NSPredicate(format: "label == 'Frame 2'"), timeout: 5), "previous frame did not step back")

        app.buttons["video.speed"].tap()
        app.buttons["0.25×"].tap()
        // The speed menu's own label shows the speed chosen.
        XCTAssertTrue(app.staticTexts["0.25×"].waitForExistence(timeout: 5) || app.buttons["0.25×"].exists, "speed not set")
        app.buttons["video.mute"].tap()
        XCTAssertEqual(app.buttons["video.mute"].label, "Unmute")

        // The second marker is at 4 s.
        app.buttons["Marker 2, at 4 seconds"].tap()
        let time = app.staticTexts["video.time"]
        XCTAssertTrue(time.wait(for: NSPredicate(format: "label BEGINSWITH '00:04'"), timeout: 5), "did not jump to the marker: \(time.label)")

        // Scrub to the middle of the strip: about 3 s into 6.
        let start = scrubber.coordinate(withNormalizedOffset: CGVector(dx: 0.05, dy: 0.5))
        start.press(forDuration: 0.1, thenDragTo: scrubber.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)))
        XCTAssertTrue(time.wait(for: NSPredicate(format: "label BEGINSWITH '00:02' OR label BEGINSWITH '00:03'"), timeout: 5),
                      "scrubbing did not move to the middle: \(time.label)")
        snap("video-player")

        app.buttons["video.saveFrame"].tap()
        XCTAssertTrue(app.staticTexts["COPY"].waitForExistence(timeout: 30), "the viewer did not move to the frame copy")
        XCTAssertTrue(showing.label.hasPrefix("photo"), "the frame copy is not a photo: \(showing.label)")
        XCTAssertTrue(intact.waitForExistence(timeout: 20), "the frame copy did not verify")
        snap("video-frame-copy")
    }

    // MARK: Filters and search

    /// Filters inside the viewer narrow what it pages through; clearing them brings all back.
    func testFiltersAndSearchNarrowTheViewer() {
        launch()
        open("photo")
        app.buttons["Filter and search"].tap()
        let recordings = app.switches["Recordings"]
        XCTAssertTrue(recordings.waitForExistence(timeout: 5))
        recordings.switches.firstMatch.exists ? recordings.switches.firstMatch.tap() : recordings.tap()
        snap("filter-sheet")
        app.buttons["Done"].firstMatch.tap()
        XCTAssertTrue(app.buttons["Filtered, 1 shown"].waitForExistence(timeout: 5), "the kind filter did not narrow the viewer")
        XCTAssertTrue(showing.label.hasPrefix("audio"), "the viewer did not move to what matches: \(showing.label)")
        snap("viewer-filtered")

        // A signature filter waits for each check, then shows what is intact.
        app.buttons["Filtered, 1 shown"].tap()
        recordings.switches.firstMatch.exists ? recordings.switches.firstMatch.tap() : recordings.tap()
        // The sheet opens at half height; the signature picker is further down.
        let signature = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Signature'")).firstMatch
        for _ in 0..<3 where !(signature.exists && signature.isHittable) {
            app.collectionViews.firstMatch.swipeUp()
        }
        XCTAssertTrue(signature.waitForExistence(timeout: 5))
        signature.tap()
        app.buttons["Intact"].tap()
        app.buttons["Done"].firstMatch.tap()
        XCTAssertTrue(app.buttons["Filtered, 4 shown"].waitForExistence(timeout: 60), "the signature filter did not show the intact items")

        // Search: a hash fragment no item has empties it; Clear brings everything back.
        app.buttons["Filtered, 4 shown"].tap()
        let search = app.textFields["filter.search"]
        XCTAssertTrue(search.waitForExistence(timeout: 5))
        search.tap()
        search.typeText("zzzz-no-match")
        XCTAssertTrue(app.navigationBars["0 items"].waitForExistence(timeout: 5), "search did not narrow")
        app.buttons["Clear"].tap()
        XCTAssertTrue(app.navigationBars["4 items"].waitForExistence(timeout: 5), "Clear did not bring everything back")
        app.buttons["Done"].firstMatch.tap()
        XCTAssertFalse(app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Filtered'")).firstMatch.exists)
    }

    // MARK: Select mode

    /// Select inside the viewer: pick from the filmstrip, star them, delete them (after asking).
    func testSelectModeStarsAndDeletesTogether() {
        launch()
        open("photo")
        app.buttons["More"].tap()
        app.buttons["Select"].tap()
        let count = app.staticTexts["viewer.selectedCount"]
        XCTAssertTrue(count.waitForExistence(timeout: 5))
        XCTAssertEqual(count.label, "1 selected", "the item showing starts selected")
        let others = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'photo' AND value == 'Not selected'"))
        XCTAssertTrue(others.firstMatch.waitForExistence(timeout: 5))
        others.firstMatch.tap()
        XCTAssertTrue(count.wait(for: NSPredicate(format: "label == '2 selected'"), timeout: 5))
        snap("viewer-select")

        app.buttons["Star selected"].tap()
        XCTAssertTrue(app.buttons["Unstar selected"].waitForExistence(timeout: 5), "starring the selection did nothing")
        XCTAssertTrue(app.buttons["Share selected"].isEnabled)
        XCTAssertTrue(app.buttons["Export selected"].isEnabled)

        app.buttons["Delete selected"].tap()
        let confirm = app.sheets.buttons["Delete"].exists ? app.sheets.buttons["Delete"]
            : app.buttons.matching(NSPredicate(format: "label == 'Delete'")).firstMatch
        XCTAssertTrue(confirm.waitForExistence(timeout: 5), "delete did not ask first")
        confirm.tap()
        XCTAssertTrue(app.buttons["Details"].waitForExistence(timeout: 10), "the viewer closed with items left")
        XCTAssertFalse(app.staticTexts["viewer.selectedCount"].exists, "select mode stayed on with nothing selected")
        app.buttons["Close"].tap()
        XCTAssertTrue(app.buttons["Show as list"].waitForExistence(timeout: 5))
        XCTAssertEqual(app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'photo'")).count, 1, "two photos were not deleted")
    }

    // MARK: Edits as copies

    /// Rotate and crop saves a signed copy; the original stays in the library.
    func testRotateAndCropSavesASignedCopy() {
        launch()
        open("photo")
        XCTAssertTrue(intact.waitForExistence(timeout: 20))
        app.buttons["Rotate and crop"].tap()
        let save = app.buttons["Save copy"]
        XCTAssertTrue(save.waitForExistence(timeout: 10))
        XCTAssertFalse(save.isEnabled, "nothing changed yet")
        app.buttons["Rotate right"].tap()
        XCTAssertTrue(save.isEnabled)
        snap("rotate-crop")
        save.tap()
        XCTAssertTrue(app.staticTexts["COPY"].waitForExistence(timeout: 30), "the viewer did not move to the copy")
        XCTAssertTrue(intact.waitForExistence(timeout: 20), "the copy did not verify")
        app.buttons["Details"].tap()
        XCTAssertTrue(any("Rotated 90° right").waitForExistence(timeout: 10), "the copy doesn't say what was done")
        app.buttons["Done"].firstMatch.tap()
        app.buttons["Close"].tap()
        XCTAssertEqual(app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'photo'")).count, 4, "the original went missing")
    }

    // MARK: Other files

    /// A noise log is a native chart read from the readings inside the signed file.
    func testNoiseLogIsAChartReadFromTheSignedFile() {
        launch(["-JackdawSeedLog"], items: 5)
        open("log")
        XCTAssertTrue(any("read from the signed file (JSON)").waitForExistence(timeout: 10), "the chart doesn't say where it was read from")
        XCTAssertTrue(app.otherElements["log.chart"].exists || any("Sound level over time").exists)
        snap("noise-log-chart")
    }

    /// Photos have a slideshow and a histogram in the More menu.
    func testSlideshowAndHistogram() {
        launch()
        open("photo")
        app.buttons["More"].tap()
        app.switches["Histogram"].exists ? app.switches["Histogram"].tap() : app.buttons["Histogram"].tap()
        XCTAssertTrue(app.otherElements["photo.histogram"].waitForExistence(timeout: 5) || any("Histogram").exists)
        snap("photo-histogram")
        let first = showing.label
        app.buttons["More"].tap()
        app.buttons["Slideshow"].tap()
        XCTAssertTrue(app.buttons["Details"].waitForNonExistence(timeout: 5), "the controls stayed up in the slideshow")
        sleep(5)
        app.tap()
        XCTAssertTrue(app.buttons["Details"].waitForExistence(timeout: 5), "a tap did not stop the slideshow")
        XCTAssertNotEqual(showing.label, first, "the slideshow did not move on")
    }
}
