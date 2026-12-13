import XCTest

/// Drives the app on a real iPhone, without touching its data, so a trace can be recorded
/// while it runs: mode switches (timed), pinch zoom, the zoom stops, the manual dials and
/// swiping in the library. It never passes `-JackdawUITestReset`, takes no photo and deletes
/// nothing. Skipped in the Simulator, where the camera is a stand-in.
///
///     xcodebuild test … -destination 'id=<iPhone UDID>' -only-testing:JackdawUITests/DeviceDriveUITests
final class DeviceDriveUITests: XCTestCase {
    var app: XCUIApplication!

    override func setUpWithError() throws {
        #if targetEnvironment(simulator)
        throw XCTSkip("Real iPhone only: it exercises the real camera and leaves the library as it is.")
        #endif
        continueAfterFailure = true
        app = XCUIApplication()
        app.launchArguments = []
        app.launch()
        XCTAssertTrue(mode("Photo").waitForExistence(timeout: 15), "capture screen didn't appear")
    }

    /// A mode button by its label, in any case (the picker shows PHOTO, VIDEO, AUDIO).
    private func mode(_ name: String) -> XCUIElement {
        app.buttons.matching(NSPredicate(format: "label ==[c] %@", name)).firstMatch
    }

    /// Taps a mode and waits until the next tap would be taken (the app answers again).
    private func switchTo(_ mode: String) -> Double {
        let button = self.mode(mode)
        let start = Date()
        button.tap()
        // The main thread is free again once the app answers the next query.
        _ = self.mode("Photo").waitForExistence(timeout: 20)
        _ = self.mode("Photo").isHittable
        let seconds = Date().timeIntervalSince(start)
        print("JACKDAW-DRIVE switch to \(mode): \(String(format: "%.2f", seconds)) s")
        return seconds
    }

    func testModeSwitchesZoomDialsAndLibrary() {
        var worst = 0.0
        for _ in 0..<4 {
            for mode in ["Audio", "Photo", "Video", "Audio", "Photo"] {
                worst = max(worst, switchTo(mode))
                Thread.sleep(forTimeInterval: 0.8)
            }
        }
        print("JACKDAW-DRIVE worst switch: \(String(format: "%.2f", worst)) s")

        // Zoom: pinch out and in on the viewfinder, then each zoom stop.
        let viewfinder = app.otherElements["Viewfinder"]
        if viewfinder.waitForExistence(timeout: 5) {
            viewfinder.pinch(withScale: 3, velocity: 4)
            viewfinder.pinch(withScale: 0.3, velocity: -4)
        }
        for stop in app.buttons.matching(NSPredicate(format: "label ENDSWITH '×' OR label ENDSWITH 'zoom'")).allElementsBoundByIndex.prefix(5) where stop.isHittable {
            stop.tap()
            Thread.sleep(forTimeInterval: 0.6)
        }

        // Manual controls: open, then each dial.
        let manual = app.buttons["Manual controls"]
        if manual.waitForExistence(timeout: 5), manual.isHittable {
            manual.tap()
            for name in ["Focus", "Shutter", "ISO", "White balance", "Exposure"] {
                let chip = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", name)).firstMatch
                if chip.waitForExistence(timeout: 2), chip.isHittable { chip.tap(); Thread.sleep(forTimeInterval: 0.6) }
            }
            if manual.isHittable { manual.tap() }
        }

        // Library and gallery: open, open the newest item, swipe through a few.
        let library = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Library'")).firstMatch
        if library.waitForExistence(timeout: 5), library.isHittable {
            library.tap()
            let first = app.cells.firstMatch
            if first.waitForExistence(timeout: 8) {
                first.tap()
                Thread.sleep(forTimeInterval: 1)
                for _ in 0..<5 { app.swipeLeft(); Thread.sleep(forTimeInterval: 0.5) }
                app.swipeDown()
            }
        }
    }
}
