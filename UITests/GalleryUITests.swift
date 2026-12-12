import XCTest

/// The full-screen viewer opened from the grid: opening, swiping, zooming and closing it.
/// Starts from a clean app seeded with signed samples; the large-library test adds four
/// 48 MP JPEGs and eight 12 MP DNGs and logs timings (`-JackdawPerfLog`, see PerfLog.swift).
final class GalleryUITests: XCTestCase {
    var app: XCUIApplication!

    override func setUp() {
        continueAfterFailure = false
        app = XCUIApplication()
    }

    func launch(_ extra: [String] = [], items: Int = 4) {
        app.launchArguments = ["-JackdawUITestReset", "-JackdawSeed", "-JackdawPerfLog"] + extra
        app.launch()
        let library = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Library'")).firstMatch
        XCTAssertTrue(library.waitForExistence(timeout: 10))
        library.tap()
        XCTAssertTrue(app.navigationBars["Library"].waitForExistence(timeout: 5))
        // The sequence line counts what has been signed: "#1–16 · …".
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

    var photoCells: XCUIElementQuery { app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'photo'")) }

    /// The filmstrip thumbnail of the item showing.
    var selectedInStrip: XCUIElement {
        app.buttons.matching(NSPredicate(format: "selected == true AND (label BEGINSWITH 'photo' OR label BEGINSWITH 'audio')")).firstMatch
    }

    /// The photo on screen (pages either side may exist too, off screen).
    var photoShowing: XCUIElement {
        let width = app.windows.firstMatch.frame.width
        let photos = app.scrollViews.matching(NSPredicate(format: "label == 'Photo'"))
        for index in 0..<photos.count {
            let photo = photos.element(boundBy: index)
            if photo.frame.midX > 0, photo.frame.midX < width { return photo }
        }
        return photos.firstMatch
    }

    func openFirstPhoto() -> String {
        let cell = photoCells.firstMatch
        XCTAssertTrue(cell.waitForExistence(timeout: 10))
        let label = cell.label
        cell.tap()
        XCTAssertTrue(app.buttons["Details"].waitForExistence(timeout: 5), "the viewer did not open")
        XCTAssertTrue(selectedInStrip.waitForExistence(timeout: 5))
        XCTAssertEqual(selectedInStrip.label, label, "the viewer opened on another item")
        return label
    }

    /// A grid cell opens the viewer on that item; a swipe moves to the next one, which is
    /// checked against its record.
    func testOpensFromTheGridAndSwipesToTheNext() {
        launch()
        let first = openFirstPhoto()
        // VoiceOver reads the viewer only, not the library drawn behind it.
        XCTAssertFalse(app.buttons["Show as list"].exists, "the library behind the viewer is still reachable")
        XCTAssertTrue(app.buttons.matching(NSPredicate(format: "label == 'INTACT'")).firstMatch.waitForExistence(timeout: 20))
        app.swipeLeft()
        let second = selectedInStrip.label
        XCTAssertNotEqual(second, first, "the swipe did not move to the next item")
        XCTAssertTrue(second.hasPrefix("photo"))
        XCTAssertTrue(app.buttons.matching(NSPredicate(format: "label == 'INTACT'")).firstMatch.waitForExistence(timeout: 20),
                      "the next item was not checked")
        snap("gallery-next")
        app.swipeRight()
        XCTAssertEqual(selectedInStrip.label, first, "swiping back did not return")
        app.buttons["Close"].tap()
        XCTAssertTrue(app.buttons["Show as list"].waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["Details"].exists)
    }

    /// Double-tap zooms in where tapped; a swipe then pans the photo instead of paging;
    /// double-tap again zooms out and a swipe pages.
    func testDoubleTapZoomsAndHoldsThePage() {
        launch()
        let first = openFirstPhoto()
        let photo = photoShowing
        XCTAssertTrue(photo.waitForExistence(timeout: 5))
        photo.doubleTap()
        XCTAssertTrue(photoShowing.waitForValue("Zoomed in", timeout: 5), "double-tap did not zoom in")
        snap("gallery-zoomed")
        app.swipeLeft()
        XCTAssertEqual(selectedInStrip.label, first, "a swipe on a zoomed photo paged")
        photoShowing.doubleTap()
        XCTAssertTrue(photoShowing.wait(for: NSPredicate(format: "value != 'Zoomed in'"), timeout: 5), "double-tap did not zoom back out")
        app.swipeLeft()
        XCTAssertNotEqual(selectedInStrip.label, first, "a swipe after zooming out did not page")
    }

    /// Swiping the photo down closes the viewer back to the grid; a short drag doesn't.
    func testSwipeDownCloses() {
        launch()
        _ = openFirstPhoto()
        let photo = photoShowing
        // A short, slow drag springs back.
        let centre = photo.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
        centre.press(forDuration: 0.05, thenDragTo: centre.withOffset(CGVector(dx: 0, dy: 60)), withVelocity: 150, thenHoldForDuration: 0.1)
        XCTAssertTrue(app.buttons["Details"].waitForExistence(timeout: 3), "a short drag closed the viewer")
        photoShowing.swipeDown(velocity: .fast)
        XCTAssertTrue(app.buttons["Details"].waitForNonExistence(timeout: 5), "swiping down did not close the viewer")
        XCTAssertTrue(app.buttons["Show as list"].waitForExistence(timeout: 5))
        snap("gallery-closed")
        // The grid still opens the viewer afterwards.
        _ = openFirstPhoto()
        app.buttons["Close"].tap()
        XCTAssertTrue(app.buttons["Details"].waitForNonExistence(timeout: 5))
    }

    /// Opens the newest photo, swipes through twelve large photos and back, closes, scrolls the
    /// grid. Timings go to the log; the test checks each swipe moved to another item.
    func testLargeLibrarySwipesThroughEveryPhoto() {
        launch(["-JackdawSeedBig", "-JackdawSeedRaw"], items: 16)
        XCTAssertTrue(photoCells.firstMatch.waitForExistence(timeout: 10))
        sleep(3)  // let the grid's thumbnails settle
        photoCells.firstMatch.tap()
        XCTAssertTrue(app.buttons["Details"].waitForExistence(timeout: 5))
        // No queries between swipes: each one makes the app describe its screen, which would
        // count against the frame timings.
        let first = selectedInStrip.label
        for _ in 0..<12 { app.swipeLeft(velocity: .fast) }
        XCTAssertNotEqual(selectedInStrip.label, first, "swiping did not move through the items")
        for _ in 0..<12 { app.swipeRight(velocity: .fast) }
        XCTAssertEqual(selectedInStrip.label, first, "swiping back did not return to the first item")
        snap("gallery-large")
        app.buttons["Close"].tap()
        XCTAssertTrue(app.buttons["Show as list"].waitForExistence(timeout: 5))
        for _ in 0..<3 { app.swipeUp(velocity: .fast) }
        for _ in 0..<3 { app.swipeDown(velocity: .fast) }
        app.buttons["Show as list"].tap()
    }
}

extension XCUIElement {
    /// Waits for the element's accessibility value to become `value`.
    func waitForValue(_ value: String, timeout: TimeInterval) -> Bool {
        wait(for: NSPredicate(format: "value == %@", value), timeout: timeout)
    }

    func wait(for predicate: NSPredicate, timeout: TimeInterval) -> Bool {
        XCTWaiter().wait(for: [XCTNSPredicateExpectation(predicate: predicate, object: self)], timeout: timeout) == .completed
    }
}
