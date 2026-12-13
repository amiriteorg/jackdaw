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

    /// The INTACT badge: text on the details screen, a button (to the details) in the viewer.
    var intactBadge: XCUIElement { app.descendants(matching: .any).matching(NSPredicate(format: "label == 'INTACT'")).firstMatch }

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
        XCTAssertTrue(intactBadge.waitForExistence(timeout: 10), "item did not verify as intact")
        XCTAssertTrue(app.staticTexts["Marker 1"].exists, "marker missing from the item")
        snap("detail")
        // One player per recording: the marker opens it there; play and pause in it.
        app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Marker 1'")).firstMatch.tap()
        XCTAssertTrue(app.navigationBars["Player"].waitForExistence(timeout: 5), "the marker did not open the player")
        let play = app.buttons["player.play"]
        XCTAssertTrue(play.waitForExistence(timeout: 5), "no play control")
        if play.label == "Play" { play.tap() }
        XCTAssertTrue(play.wait(for: NSPredicate(format: "label == 'Pause'"), timeout: 3), "playback did not start")
        play.tap()
        app.navigationBars["Player"].buttons["Done"].tap()
        XCTAssertTrue(app.staticTexts["File"].waitForExistence(timeout: 5), "file facts missing")
        app.swipeUp()
        snap("detail-lower")
    }

    /// A folder chosen for new captures files them as they are made, and the viewfinder
    /// shows where they go.
    func testCapturesGoIntoTheChosenFolder() {
        app.buttons["Settings"].tap()
        XCTAssertTrue(app.navigationBars["Settings"].waitForExistence(timeout: 5))
        app.buttons["New folder for captures…"].tap()
        let name = app.alerts.textFields.firstMatch
        XCTAssertTrue(name.waitForExistence(timeout: 5))
        name.typeText("Flat 3")
        app.alerts.buttons["Use"].tap()
        app.buttons["Done"].tap()
        let tag = app.buttons["Filing new captures in Flat 3"]
        XCTAssertTrue(tag.waitForExistence(timeout: 5), "the viewfinder doesn't show the folder")
        snap("capture-folder")
        recordAudio(seconds: 2)
        openLibrary()
        _ = waitForSignedItem()
        let chip = app.buttons["Flat 3"]
        XCTAssertTrue(chip.waitForExistence(timeout: 5), "the recording wasn't filed in the folder")
        chip.tap()
        XCTAssertTrue(waitForSignedItem(timeout: 5).exists, "the folder is empty")
    }

    /// The first launch explains, once, what happens to a capture; Start goes to the camera.
    func testFirstLaunchExplainsOnce() {
        app.terminate()
        app.launchArguments = ["-JackdawUITestReset", "-JackdawShowIntro"]
        app.launch()
        let start = app.buttons["Start"]
        XCTAssertTrue(start.waitForExistence(timeout: 10), "no first-run screen")
        XCTAssertTrue(app.staticTexts["Signed when taken"].exists)
        snap("intro")
        start.tap()
        XCTAssertTrue(app.buttons["Take photo"].waitForExistence(timeout: 5), "Start didn't lead to the camera")
        app.terminate()
        app.launchArguments = ["-JackdawShowIntro"]
        app.launch()
        XCTAssertTrue(app.buttons["Take photo"].waitForExistence(timeout: 10))
        XCTAssertFalse(app.buttons["Start"].exists, "the first-run screen came back")
    }

    /// Manual controls on the stand-in camera (the Simulator has none): a turned shutter
    /// dial sets the speed by hand, the viewfinder says so, and AUTO hands it back.
    func testManualShutterIsSetAndHandedBack() {
        app.terminate()
        app.launchArguments = ["-JackdawUITestReset", "-JackdawFakeCamera"]
        app.launch()
        // Shown dimmed until the camera is ready; tapped once it is.
        let manual = app.buttons.matching(NSPredicate(format: "label == 'Manual controls' AND enabled == true")).firstMatch
        XCTAssertTrue(manual.waitForExistence(timeout: 10), "no manual controls button")
        manual.tap()
        let chip = app.buttons["Shutter speed"]
        XCTAssertTrue(chip.waitForExistence(timeout: 5), "the manual controls didn't open")
        XCTAssertTrue((chip.value as? String ?? "").contains("automatic"))
        chip.tap()
        // The dial takes the strip's place; it names its control and says how it is set.
        let dial = app.otherElements["Shutter speed"]
        XCTAssertTrue(dial.waitForExistence(timeout: 5), "no shutter dial")
        XCTAssertTrue((dial.value as? String ?? "").contains("automatic"))
        // Drag across the tick row (the lower part of the dial), as a thumb would.
        dial.coordinate(withNormalizedOffset: CGVector(dx: 0.75, dy: 0.75))
            .press(forDuration: 0.05, thenDragTo: dial.coordinate(withNormalizedOffset: CGVector(dx: 0.25, dy: 0.75)))
        XCTAssertTrue(eventually { (dial.value as? String ?? "").contains("set by hand") },
                      "the dial didn't set a speed: \(dial.value as? String ?? "–"), frame \(dial.frame)")
        snap("manual-shutter")
        app.buttons["All controls"].tap()
        XCTAssertTrue(eventually { (chip.value as? String ?? "").contains("set by hand") })
        manual.tap()
        let tag = app.buttons["Manual settings on"]
        XCTAssertTrue(tag.waitForExistence(timeout: 5), "the viewfinder doesn't say a setting is manual")
        tag.tap()
        XCTAssertTrue(chip.waitForExistence(timeout: 5))
        chip.tap()
        app.buttons["Automatic shutter speed"].tap()
        XCTAssertTrue(eventually { (dial.value as? String ?? "").contains("automatic") }, "AUTO didn't hand it back")
    }

    /// A tap on the viewfinder puts the focus box on the point touched, not beside it.
    func testFocusBoxSitsWhereTapped() {
        app.terminate()
        app.launchArguments = ["-JackdawUITestReset", "-JackdawFakeCamera"]
        app.launch()
        XCTAssertTrue(app.buttons.matching(NSPredicate(format: "label == 'Manual controls' AND enabled == true")).firstMatch.waitForExistence(timeout: 10), "the camera didn't come up")
        let point = app.windows.firstMatch.coordinate(withNormalizedOffset: CGVector(dx: 0.35, dy: 0.35))
        point.tap()
        let box = app.descendants(matching: .any)["Focus point"]
        XCTAssertTrue(box.waitForExistence(timeout: 3), "no focus box")
        let tapped = point.screenPoint
        XCTAssertEqual(box.frame.midX, tapped.x, accuracy: 3, "box \(box.frame), tap \(tapped)")
        XCTAssertEqual(box.frame.midY, tapped.y, accuracy: 3, "box \(box.frame), tap \(tapped)")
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
        XCTAssertTrue(intactBadge.waitForExistence(timeout: 10))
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

    func seededLibrary(_ extra: [String] = []) {
        app.terminate()
        app.launchArguments = ["-JackdawUITestReset", "-JackdawSeed"] + extra
        app.launch()
        openLibrary()
        // The seed is three photos then a recording; wait for the last one.
        let audio = app.buttons.matching(NSPredicate(format: "label CONTAINS 'WAV'")).firstMatch
        XCTAssertTrue(audio.waitForExistence(timeout: 30), "seed did not finish signing")
    }

    func testSelectionDropsItemsAFilterHides() {
        seededLibrary()
        app.buttons["Select"].tap()
        app.buttons["Select all"].tap()
        XCTAssertTrue(app.navigationBars["4 selected"].waitForExistence(timeout: 5))
        app.buttons["Audio"].tap()
        // Delete and Export act on the selection; it must not include photos no longer shown.
        XCTAssertTrue(app.navigationBars["1 selected"].waitForExistence(timeout: 5), "hidden items stayed selected")
        app.buttons["Cancel"].tap()
        app.buttons["All"].tap()
    }

    func testViewerItemMovedOutOfTheFolderCanStillBeDeleted() {
        seededLibrary()
        app.buttons["Show as grid"].tap()
        let photo = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'photo'")).firstMatch
        XCTAssertTrue(photo.waitForExistence(timeout: 10))
        photo.tap()
        app.buttons["Folder"].tap()
        app.buttons["New folder…"].tap()
        let field = app.textFields.firstMatch
        XCTAssertTrue(field.waitForExistence(timeout: 5))
        field.typeText("Dock")
        app.buttons["File"].tap()
        app.buttons["Close"].tap()
        // Library filtered to the folder: one photo. Open it and take it out of the folder.
        app.buttons["Dock"].tap()
        XCTAssertTrue(photo.waitForExistence(timeout: 5))
        let label = photo.label
        photo.tap()
        XCTAssertTrue(app.buttons["Details"].waitForExistence(timeout: 5))
        app.buttons["Folder"].tap()
        app.buttons["Remove from folder"].tap()
        // It no longer matches the folder the viewer was opened on, but the bar still acts on it.
        app.buttons["Delete"].tap()
        let confirm = app.sheets.buttons["Delete"].exists
            ? app.sheets.buttons["Delete"]
            : app.buttons.matching(NSPredicate(format: "label == 'Delete'")).element(boundBy: 1)
        XCTAssertTrue(confirm.waitForExistence(timeout: 5))
        confirm.tap()
        XCTAssertTrue(app.buttons[label].waitForNonExistence(timeout: 5), "delete did nothing")
        if app.buttons["Close"].exists { app.buttons["Close"].tap() }
        app.buttons["Show as list"].tap()
    }

    func testStarredItemsHaveTheirOwnFilter() {
        seededLibrary()
        let rows = app.buttons.matching(NSPredicate(format: "label CONTAINS ' KB' OR label CONTAINS ' MB'"))
        XCTAssertGreaterThan(rows.count, 1)
        rows.element(boundBy: 1).swipeRight()
        app.buttons["Star"].tap()
        let chip = app.buttons["Starred"]
        XCTAssertTrue(chip.waitForExistence(timeout: 5), "no Starred filter after starring")
        chip.tap()
        let starred = app.buttons.matching(NSPredicate(format: "label CONTAINS 'Starred' AND (label CONTAINS ' KB' OR label CONTAINS ' MB')"))
        XCTAssertTrue(starred.firstMatch.waitForExistence(timeout: 5))
        XCTAssertEqual(rows.count, 1, "the filter shows only the starred item")
        snap("starred-filter")
        // Unstar it from the viewer: the filter empties.
        app.buttons["Show as grid"].tap()
        app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'photo' OR label BEGINSWITH 'audio'")).firstMatch.tap()
        app.buttons["Unstar"].tap()
        XCTAssertTrue(app.buttons["Star"].waitForExistence(timeout: 5))
        app.buttons["Close"].tap()
        app.buttons["Show as list"].tap()
        app.buttons["Starred"].tap()
    }

    func testGridSelectModeSelectsInPlace() {
        app.terminate()
        app.launchArguments = ["-JackdawUITestReset", "-JackdawSeed"]
        app.launch()
        openLibrary()
        _ = waitForSignedItem()
        app.buttons["Show as grid"].tap()
        let photos = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'photo'"))
        XCTAssertTrue(photos.firstMatch.waitForExistence(timeout: 10))
        // Every cell is a square inside its column (thumbnails used to spill over their neighbours).
        let column = app.windows.firstMatch.frame.width / 3
        for index in 0..<photos.count {
            let frame = photos.element(boundBy: index).frame
            XCTAssertLessThanOrEqual(frame.width, column + 1, "cell \(index) is wider than its column: \(frame)")
            XCTAssertEqual(frame.width, frame.height, accuracy: 1, "cell \(index) is not square: \(frame)")
        }
        app.buttons["Select"].tap()
        // Selecting keeps the grid (it used to switch to the list) and counts the picks.
        XCTAssertTrue(app.buttons["Show as list"].exists, "select mode left the grid")
        photos.element(boundBy: 0).tap()
        photos.element(boundBy: 1).tap()
        XCTAssertTrue(app.navigationBars["2 selected"].waitForExistence(timeout: 5))
        XCTAssertTrue(photos.element(boundBy: 0).isSelected)
        snap("grid-select")
        app.buttons["Cancel"].tap()
        XCTAssertTrue(app.navigationBars["Library"].waitForExistence(timeout: 5))
        // Out of select mode a tap opens the viewer again.
        photos.element(boundBy: 0).tap()
        XCTAssertTrue(app.buttons["Details"].waitForExistence(timeout: 5))
        app.buttons["Close"].tap()
        app.buttons["Show as list"].tap()
    }

    func testGalleryJumpsToAMarker() {
        app.terminate()
        app.launchArguments = ["-JackdawUITestReset", "-JackdawSeed"]
        app.launch()
        openLibrary()
        _ = waitForSignedItem()
        app.buttons["Show as grid"].tap()
        let audio = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'audio'")).firstMatch
        XCTAssertTrue(audio.waitForExistence(timeout: 10))
        audio.tap()
        // The seeded recording has markers at 3.2 s and 9.5 s. The viewer shows the full
        // player inline (no second mini player): its markers list jumps and plays from there.
        let marker = app.buttons.matching(NSPredicate(format: "identifier == 'player.marker' AND label BEGINSWITH 'Marker 2, at 9 seconds'")).firstMatch
        XCTAssertTrue(marker.waitForExistence(timeout: 10), "marker list missing")
        marker.tap()
        let times = app.descendants(matching: .any).matching(identifier: "player.times").firstMatch
        XCTAssertTrue(times.wait(for: NSPredicate(format: "label BEGINSWITH '00:09' OR label BEGINSWITH '00:1'"), timeout: 5),
                      "did not jump to the marker")
        snap("gallery-marker")
        app.buttons["Close"].tap()
        app.buttons["Show as list"].tap()
    }

    func testCaptureTagsChangeSettingsWithoutLeavingTheViewfinder() {
        let format = app.buttons["Photo format, JPEG"]
        XCTAssertTrue(format.waitForExistence(timeout: 5), "format tag is not a control")
        format.tap()
        XCTAssertTrue(app.buttons["Grid and level"].waitForExistence(timeout: 5))
        app.buttons["Grid and level"].tap()
        // The change lands in Settings too.
        app.buttons["Settings"].tap()
        let grid = app.switches["Grid and level"]
        XCTAssertTrue(grid.waitForExistence(timeout: 5))
        XCTAssertEqual(grid.value as? String, "1")
        snap("settings-after-quick-toggle")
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
        XCTAssertTrue(intactBadge.waitForExistence(timeout: 10))
        // "Cover" is now "Hide areas", an icon without a caption.
        app.buttons["Hide areas"].tap()
        // Blur goes through the same signing as black; the preview is drawn by the renderer.
        let blur = app.buttons["Blur"]
        XCTAssertTrue(blur.waitForExistence(timeout: 10), "no cover styles")
        blur.tap()
        XCTAssertTrue(blur.isSelected, "blur not chosen")
        app.buttons["Text"].tap()
        let save = app.buttons["Save copy"]
        // Enabled once text was found and covered.
        for _ in 0..<30 where !save.isEnabled { Thread.sleep(forTimeInterval: 0.5) }
        XCTAssertTrue(save.isEnabled, "text detection covered nothing")
        snap("cover-areas")
        save.tap()
        XCTAssertTrue(app.staticTexts["COPY"].waitForExistence(timeout: 20), "gallery did not move to the copy")
        XCTAssertTrue(intactBadge.waitForExistence(timeout: 10), "copy did not verify")
        snap("gallery-copy")
        app.buttons["Close"].tap()
        // Copies take no place in the sequence, so it stays unbroken.
        XCTAssertTrue(app.staticTexts["Sequence unbroken"].waitForExistence(timeout: 5))
    }

    func testPreRollStartsTheRecordingEarlier() {
        // Microphone permission first, so arming (which never asks) can listen.
        recordAudio(seconds: 1)
        app.buttons["Settings"].tap()
        XCTAssertTrue(app.navigationBars["Settings"].waitForExistence(timeout: 5))
        let toggle = app.switches["Dictaphone pre-roll"]
        scrollTo(toggle)
        toggle.switches.firstMatch.exists ? toggle.switches.firstMatch.tap() : toggle.tap()
        app.buttons["Done"].tap()

        let armed = app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH 'Pre-roll on'")).firstMatch
        XCTAssertTrue(armed.waitForExistence(timeout: 5), "pre-roll did not arm on the dictaphone")
        Thread.sleep(forTimeInterval: 4)
        app.buttons["Record"].tap()
        XCTAssertTrue(app.buttons["Stop"].waitForExistence(timeout: 10))
        Thread.sleep(forTimeInterval: 2)
        app.buttons["Stop"].tap()

        openLibrary()
        // 2 s pressed, plus the 4 s or more the pre-roll was listening (up to its 10 s).
        let row = app.buttons.matching(NSPredicate(format: "label MATCHES '^([4-9]|1[0-9]) seconds,.*'")).firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 20), "recording does not include the pre-roll")
        row.tap()
        XCTAssertTrue(intactBadge.waitForExistence(timeout: 10))
        let note = app.staticTexts.matching(NSPredicate(format: "label CONTAINS 'before Record was pressed'")).firstMatch
        for _ in 0..<8 where !note.exists { app.swipeUp() }
        snap("pre-roll-detail")
        XCTAssertTrue(note.exists, "the file does not say it starts with pre-roll")
    }

    func testTrimmedRecordingIsSignedAsACopy() {
        seededLibrary()
        app.buttons["Show as grid"].tap()
        let audio = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'audio'")).firstMatch
        XCTAssertTrue(audio.waitForExistence(timeout: 10))
        audio.tap()
        XCTAssertTrue(intactBadge.waitForExistence(timeout: 10))
        app.buttons["Trim"].tap()
        let save = app.buttons["Save copy"]
        XCTAssertTrue(save.waitForExistence(timeout: 5))
        XCTAssertFalse(save.isEnabled, "nothing trimmed yet")
        app.sliders.element(boundBy: 0).adjust(toNormalizedSliderPosition: 0.3)
        app.sliders.element(boundBy: 1).adjust(toNormalizedSliderPosition: 0.7)
        snap("trim")
        XCTAssertTrue(save.isEnabled)
        save.tap()
        XCTAssertTrue(app.staticTexts["COPY"].waitForExistence(timeout: 20), "gallery did not move to the copy")
        XCTAssertTrue(intactBadge.waitForExistence(timeout: 10), "trimmed copy did not verify")
        // The seeded recording is 14 s; the copy is about 40 % of it. The inline player gives
        // position, then length.
        let length = app.descendants(matching: .any).matching(NSPredicate(format: "identifier == 'player.times' AND label MATCHES '.*00:0[0-9]\\.[0-9]$'")).firstMatch
        XCTAssertTrue(length.waitForExistence(timeout: 5), "copy is not shorter than the original")
        snap("trimmed-copy")
    }

    func testCleanCopyIsMadeForSharing() {
        seededLibrary()
        app.buttons["Show as grid"].tap()
        let photo = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'photo'")).firstMatch
        XCTAssertTrue(photo.waitForExistence(timeout: 10))
        photo.tap()
        XCTAssertTrue(intactBadge.waitForExistence(timeout: 10))
        app.buttons["Share"].tap()
        app.buttons["Clean copy (no location or device)"].tap()
        // The share sheet opens on the copy.
        let sheetTitle = app.descendants(matching: .any).matching(NSPredicate(format: "label BEGINSWITH 'copy-'")).firstMatch
        XCTAssertTrue(sheetTitle.waitForExistence(timeout: 20), "share sheet did not open on the copy")
        snap("clean-share")
        app.swipeDown(velocity: .fast)
        XCTAssertTrue(app.staticTexts["COPY"].waitForExistence(timeout: 10), "gallery did not move to the copy")
        XCTAssertTrue(intactBadge.waitForExistence(timeout: 10), "clean copy did not verify")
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
        XCTAssertTrue(intactBadge.waitForExistence(timeout: 10), "recovered recording did not verify")
        snap("recovered-detail")
        let note = app.staticTexts.matching(NSPredicate(format: "label CONTAINS 'recovered after the app stopped'")).firstMatch
        for _ in 0..<6 where !note.exists { app.swipeUp() }
        XCTAssertTrue(note.exists, "history does not say the recording was recovered")
        snap("recovered-history")
    }

    func testRecordingCutOffByAMediaServicesResetIsKeptAndSaysSo() {
        // iOS resets its media services mid-recording (`-JackdawUITestMediaReset` posts the
        // notice 2 s in): the recorder is gone, so the recording must end, not show as running.
        app.terminate()
        app.launchArguments = ["-JackdawUITestReset", "-JackdawUITestMediaReset"]
        app.launch()
        app.buttons["AUDIO"].tap()
        app.buttons["Record"].tap()
        app.tap()
        XCTAssertTrue(app.buttons["Stop"].waitForExistence(timeout: 10), "recording did not start")
        XCTAssertTrue(app.alerts.firstMatch.waitForExistence(timeout: 10), "the recording did not end when media services were reset")
        // What was recorded is kept: the title says it stopped, not that the capture failed.
        let alert = app.alerts["Recording stopped"]
        XCTAssertTrue(alert.exists, "the alert is titled \(app.alerts.firstMatch.label)")
        snap("media-reset-alert")
        alert.buttons.firstMatch.tap()
        XCTAssertTrue(app.buttons["Record"].waitForExistence(timeout: 5), "the dictaphone still shows as recording")

        openLibrary()
        waitForSignedItem().tap()
        XCTAssertTrue(intactBadge.waitForExistence(timeout: 10), "the partial recording did not verify")
        let ended = app.staticTexts.matching(NSPredicate(format: "label CONTAINS 'recording stopped early'")).firstMatch
        for _ in 0..<8 where !ended.exists { app.swipeUp() }
        snap("media-reset-detail")
        XCTAssertTrue(ended.exists, "the file does not say how it ended")
        // And it keeps the settings it was recorded with, not only how it ended.
        let encoding = app.staticTexts.matching(NSPredicate(format: "label CONTAINS 'linear PCM'")).firstMatch
        for _ in 0..<4 where !encoding.exists { app.swipeDown() }
        XCTAssertTrue(encoding.exists, "the partial recording lost its capture settings")
    }

    func testShutterWithTheCameraOffSaysWhy() {
        app.terminate()
        app.resetAuthorizationStatus(for: .camera)
        addTeardownBlock { [app] in app?.resetAuthorizationStatus(for: .camera) }
        app.launchArguments = ["-JackdawUITestReset"]
        app.launch()
        // Answer the camera prompt with no, before the permissions monitor can say yes.
        let springboard = XCUIApplication(bundleIdentifier: "com.apple.springboard")
        let deny = springboard.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Don'")).firstMatch
        XCTAssertTrue(deny.waitForExistence(timeout: 10), "no camera prompt")
        deny.tap()
        let off = app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH 'Camera access is off'")).firstMatch
        XCTAssertTrue(off.waitForExistence(timeout: 5), "the viewfinder does not say the camera is off")

        app.buttons["Take photo"].tap()
        let alert = app.alerts.firstMatch
        XCTAssertTrue(alert.waitForExistence(timeout: 10), "the shutter said nothing")
        snap("camera-off-shutter")
        let why = alert.staticTexts.matching(NSPredicate(format: "label BEGINSWITH 'Camera access is off'")).firstMatch
        XCTAssertTrue(why.exists, "the shutter did not say the camera is off")
        alert.buttons.firstMatch.tap()
        XCTAssertTrue(off.waitForExistence(timeout: 5), "the viewfinder lost the reason the camera is off")
    }

    func testDiscreetModeReadsAsOneControl() {
        app.buttons["AUDIO"].tap()
        app.buttons["Record"].tap()
        app.tap()
        XCTAssertTrue(app.buttons["Discreet mode"].waitForExistence(timeout: 10), "recording did not start")
        app.buttons["Discreet mode"].tap()
        // VoiceOver hears one thing: what the dark screen is and that it brings the controls back.
        let cover = app.buttons["Screen dark, still recording"]
        XCTAssertTrue(cover.waitForExistence(timeout: 5), "the dark screen has no clear label")
        XCTAssertEqual(app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Discreet mode.'")).count, 0,
                       "the dark screen carries a second, conflicting label")
        snap("discreet")
        cover.doubleTap()
        XCTAssertTrue(app.buttons["Stop"].waitForExistence(timeout: 5), "double tap did not bring the controls back")
        app.buttons["Stop"].tap()
    }

    func testVideoWithTheMicrophoneOffSaysNoSound() {
        app.terminate()
        app.resetAuthorizationStatus(for: .microphone)
        addTeardownBlock { [app] in app?.resetAuthorizationStatus(for: .microphone) }
        app.launchArguments = ["-JackdawUITestReset"]
        app.launch()
        app.buttons["VIDEO"].tap()
        // Allow the camera if asked; refuse the microphone.
        let springboard = XCUIApplication(bundleIdentifier: "com.apple.springboard")
        var refused = false
        for _ in 0..<2 where !refused {
            let prompt = springboard.alerts.firstMatch
            guard prompt.waitForExistence(timeout: 5) else { break }
            if prompt.label.localizedCaseInsensitiveContains("microphone") {
                prompt.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Don'")).firstMatch.tap()
                refused = true
            } else {
                prompt.buttons["Allow"].tap()
            }
        }
        XCTAssertTrue(refused, "no microphone prompt")
        let tag = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'No sound'")).firstMatch
        XCTAssertTrue(tag.waitForExistence(timeout: 5), "video mode does not say it records no sound")
        snap("no-sound")
        tag.tap()
        XCTAssertTrue(app.buttons["Allow microphone in Settings…"].waitForExistence(timeout: 5), "no way to Settings")
    }

    func testDictaphoneStartedAtLaunchIsNotTakenForAnInterruptedOne() {
        // Siri's "Start recording" on a cold launch: the recording starts while launch
        // recovery looks for recordings the last run left behind, in the same folder.
        app.terminate()
        app.launchArguments = ["-JackdawUITestReset", "-JackdawStartDictaphone"]
        app.launch()
        app.tap()
        XCTAssertTrue(app.buttons["Stop"].waitForExistence(timeout: 10), "recording did not start at launch")
        Thread.sleep(forTimeInterval: 4)
        app.buttons["Stop"].tap()
        XCTAssertFalse(app.alerts.firstMatch.waitForExistence(timeout: 3), "stopping showed an error")
        openLibrary()
        let cell = waitForSignedItem()
        let rows = app.buttons.matching(NSPredicate(format: "label CONTAINS ' KB' OR label CONTAINS ' MB'"))
        XCTAssertEqual(rows.count, 1, "the one recording became more than one item")
        cell.tap()
        XCTAssertTrue(intactBadge.waitForExistence(timeout: 10))
        for _ in 0..<6 { app.swipeUp() }
        snap("launch-dictaphone-detail")
        let note = app.staticTexts.matching(NSPredicate(format: "label CONTAINS 'recovered after the app stopped'")).firstMatch
        XCTAssertFalse(note.exists, "a recording made now was filed as recovered from a past run")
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

        // From then on the second PIN is the app's only PIN: it opens Settings, and Settings
        // doesn't give away that a second PIN was ever set.
        app.buttons["Done"].tap()
        Thread.sleep(forTimeInterval: 1)
        app.buttons["Settings"].tap()
        XCTAssertTrue(app.staticTexts["Enter PIN"].waitForExistence(timeout: 5))
        app.typeText("0000")
        app.buttons["Unlock"].tap()
        XCTAssertTrue(app.navigationBars["Settings"].waitForExistence(timeout: 10), "the second PIN no longer opens the app")
        let setSecond = app.buttons["Set second PIN"]
        scrollTo(setSecond)
        XCTAssertTrue(setSecond.exists, "Settings still shows a second PIN after the duress wipe")
        XCTAssertFalse(app.buttons["Remove second PIN"].exists, "Settings still offers to remove a second PIN")
    }

    func testTenWrongPINsClearTheLibraryWhenEnabled() {
        // Ten in a row needs the growing wait after the fifth switched off; the wait has its own test.
        app.terminate()
        app.launchArguments = ["-JackdawUITestReset", "-JackdawNoPINWait"]
        app.launch()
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

    /// A keychain that can't be read (before the first unlock after a restart, say) is not a
    /// keychain without a PIN: the library stays locked, and the PIN survives.
    func testUnreadableKeychainKeepsTheLibraryLocked() {
        app.buttons["Settings"].tap()
        XCTAssertTrue(app.navigationBars["Settings"].waitForExistence(timeout: 5))
        let setPIN = app.buttons["Set app PIN"]
        scrollTo(setPIN)
        setPIN.tap()
        enterNewPIN("4821")
        app.buttons["Done"].tap()

        app.terminate()
        app.launchArguments = ["-JackdawKeychainUnreadable"]
        app.launch()
        XCTAssertTrue(libraryButton.waitForExistence(timeout: 10))
        Thread.sleep(forTimeInterval: 1)
        libraryButton.tap()
        XCTAssertTrue(app.staticTexts["Enter PIN"].waitForExistence(timeout: 5), "the library opened without a PIN while the keychain couldn't be read")
        snap("keychain-unreadable")
        app.buttons["Cancel"].tap()

        app.terminate()
        app.launchArguments = []
        app.launch()
        XCTAssertTrue(libraryButton.waitForExistence(timeout: 10))
        Thread.sleep(forTimeInterval: 1)
        libraryButton.tap()
        XCTAssertTrue(app.staticTexts["Enter PIN"].waitForExistence(timeout: 5), "the PIN was lost")
        app.typeText("4821")
        app.buttons["Unlock"].tap()
        XCTAssertTrue(app.navigationBars["Library"].waitForExistence(timeout: 10), "the PIN no longer unlocks")
    }

    func testLibraryLocksAgainWhenClosed() {
        app.buttons["Settings"].tap()
        XCTAssertTrue(app.navigationBars["Settings"].waitForExistence(timeout: 5))
        let setPIN = app.buttons["Set app PIN"]
        scrollTo(setPIN)
        setPIN.tap()
        enterNewPIN("4821")
        app.buttons["Done"].tap()

        // Setting the PIN opened the lock; closing Settings closes it again.
        XCTAssertTrue(libraryButton.waitForExistence(timeout: 5))
        Thread.sleep(forTimeInterval: 1)  // let the sheet finish closing
        libraryButton.tap()
        XCTAssertTrue(app.staticTexts["Enter PIN"].waitForExistence(timeout: 5), "library opened without the PIN after Settings closed")
        app.typeText("4821")
        app.buttons["Unlock"].tap()
        XCTAssertTrue(app.navigationBars["Library"].waitForExistence(timeout: 10))
        app.buttons["Done"].tap()

        Thread.sleep(forTimeInterval: 1)
        libraryButton.tap()
        XCTAssertTrue(app.staticTexts["Enter PIN"].waitForExistence(timeout: 5), "library opened without the PIN after it was closed")
        snap("relocked")
        app.buttons["Cancel"].tap()
    }

    func testClearingResetsTheTimestampServer() {
        app.buttons["Settings"].tap()
        XCTAssertTrue(app.navigationBars["Settings"].waitForExistence(timeout: 5))
        let timestamp = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Trusted timestamp'")).firstMatch
        scrollTo(timestamp)
        timestamp.tap()
        let server = app.textFields["Server"]
        XCTAssertTrue(server.waitForExistence(timeout: 5))
        server.tap()
        let current = server.value as? String ?? ""
        server.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: current.count + 2))
        server.typeText("https://tsa.newsroom.example/")
        snap("custom-timestamp-server")
        app.navigationBars.buttons.element(boundBy: 0).tap()
        let custom = app.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS 'tsa.newsroom.example'")).firstMatch
        XCTAssertTrue(custom.waitForExistence(timeout: 5), "custom server not set")

        let hold = app.buttons["Hold to clear everything"]
        scrollTo(hold)
        hold.press(forDuration: 2.6)
        XCTAssertTrue(app.alerts.firstMatch.waitForExistence(timeout: 10))
        app.alerts.firstMatch.buttons.firstMatch.tap()
        let timestampRow = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Trusted timestamp'")).firstMatch
        for _ in 0..<4 where !timestampRow.isHittable { app.swipeDown() }
        XCTAssertTrue(timestampRow.waitForExistence(timeout: 5))
        XCTAssertFalse(custom.exists, "clearing kept the custom timestamp server")
        snap("cleared-settings")
    }

    /// A certificate name kept in preferences by an earlier version moves to Jackdaw's own,
    /// backup-excluded storage: it outlives the launch argument that supplied it.
    func testSignerNameMovesOutOfPreferences() {
        app.terminate()
        app.launchArguments = ["-JackdawUITestReset", "-signerName", "Legacy Name"]
        app.launch()
        XCTAssertTrue(libraryButton.waitForExistence(timeout: 5))
        app.terminate()
        app.launchArguments = []
        app.launch()
        app.buttons["Settings"].tap()
        let identity = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Identity'")).firstMatch
        scrollTo(identity)
        XCTAssertTrue(identity.label.contains("Legacy Name"), "certificate name was not kept: \(identity.label)")
    }

    /// The viewer and the details screen write the date the user's region's way.
    func testDatesFollowTheRegion() {
        seededLibrary(["-AppleLanguages", "(en)", "-AppleLocale", "en_GB"])
        app.buttons["Show as grid"].tap()
        let photo = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'photo'")).firstMatch
        XCTAssertTrue(photo.waitForExistence(timeout: 10))
        photo.tap()
        XCTAssertTrue(intactBadge.waitForExistence(timeout: 10))
        // en_GB: "Thu, 10 Dec 2026"; en_US would be "Thu, Dec 10, 2026".
        let british = app.staticTexts.matching(NSPredicate(format: "label MATCHES '^[A-Z][a-z]{2},? [0-9]{1,2} [A-Z][a-z]{2,3} [0-9]{4}$'")).firstMatch
        let american = app.staticTexts.matching(NSPredicate(format: "label MATCHES '^[A-Z][a-z]{2}, [A-Z][a-z]{2,3} [0-9]{1,2}, [0-9]{4}$'")).firstMatch
        snap("gallery-en-GB")
        XCTAssertFalse(american.exists, "viewer date is in US style")
        XCTAssertTrue(british.exists, "viewer date does not follow the region")
        // Details opens the info panel; the full details are one tap further.
        app.buttons["Details"].tap()
        app.buttons["info.details"].tap()
        let long = app.staticTexts.matching(NSPredicate(format: "label MATCHES '^[A-Z][a-z]+day,? [0-9]{1,2} [A-Z][a-z]+ [0-9]{4}$'")).firstMatch
        XCTAssertTrue(long.waitForExistence(timeout: 10), "details date does not follow the region")
        snap("details-en-GB")
    }

    func testFiveWrongPINsMakeTheNextOneWait() {
        app.buttons["Settings"].tap()
        XCTAssertTrue(app.navigationBars["Settings"].waitForExistence(timeout: 5))
        let setPIN = app.buttons["Set app PIN"]
        scrollTo(setPIN)
        setPIN.tap()
        enterNewPIN("4821")
        app.buttons["Done"].tap()

        XCUIDevice.shared.press(.home)
        app.activate()
        XCTAssertTrue(app.wait(for: .runningForeground, timeout: 10))
        Thread.sleep(forTimeInterval: 1.5)
        libraryButton.tap()
        XCTAssertTrue(app.staticTexts["Enter PIN"].waitForExistence(timeout: 5))
        let wait = app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH 'Too many wrong PINs'")).firstMatch
        for _ in 0..<4 {
            app.typeText("1111")
            app.buttons["Unlock"].tap()
            Thread.sleep(forTimeInterval: 0.8)
        }
        XCTAssertFalse(wait.exists, "four wrong PINs should not make anyone wait")
        app.typeText("1111")
        app.buttons["Unlock"].tap()
        XCTAssertTrue(wait.waitForExistence(timeout: 5), "no wait after five wrong PINs")
        snap("pin-wait")
        // Even the right PIN can't get in until the wait is over, and it survives a relaunch.
        app.typeText("4821")
        XCTAssertFalse(app.buttons["Unlock"].isEnabled)
        app.terminate()
        app.launchArguments = []
        app.launch()
        libraryButton.tap()
        XCTAssertTrue(wait.waitForExistence(timeout: 5), "the wait did not survive a relaunch")
    }

    /// Opens the seeded photo taken first (the oldest, at the bottom of the Photo filter).
    func openOldestPhoto() {
        app.buttons["Photo"].tap()
        let rows = app.buttons.matching(NSPredicate(format: "label CONTAINS ' KB' OR label CONTAINS ' MB'"))
        XCTAssertTrue(rows.firstMatch.waitForExistence(timeout: 5))
        rows.element(boundBy: rows.count - 1).tap()
        XCTAssertTrue(intactBadge.waitForExistence(timeout: 10))
    }

    func testCapturesThatNameTheSameNumberAreConnected() {
        // Two photos' notes give one number in two forms; the recording's notes hold a link.
        seededLibrary(["-JackdawSeedNotes"])
        openOldestPhoto()
        let mentioned = app.staticTexts["Mentioned"]
        scrollTo(mentioned)
        let number = app.staticTexts["+442079460958"]
        XCTAssertTrue(number.waitForExistence(timeout: 15), "the phone number was not found in the notes")
        XCTAssertTrue(app.staticTexts["Also in 1 other capture"].exists)
        XCTAssertTrue(app.staticTexts["tips@example.org"].exists)
        let connected = app.staticTexts["Connected captures"]
        scrollTo(connected)
        snap("mentioned")

        app.navigationBars.buttons.element(boundBy: 0).tap()  // back to the library
        app.buttons["Case tools"].tap()
        app.buttons["Connections"].tap()
        XCTAssertTrue(app.navigationBars["Connections"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["+442079460958"].waitForExistence(timeout: 15), "shared number missing from Connections")
        snap("connections-shared")
        app.buttons["Graph"].tap()
        XCTAssertTrue(app.otherElements.matching(NSPredicate(format: "label BEGINSWITH 'Graph of 2 captures'")).firstMatch.waitForExistence(timeout: 10))
        snap("connections-graph")
        app.navigationBars["Connections"].buttons["Done"].tap()
    }

    func testPocketToolsCleanALinkAndReadANumber() {
        seededLibrary()
        app.buttons["Case tools"].tap()
        app.buttons["Pocket tools"].tap()
        XCTAssertTrue(app.navigationBars["Pocket tools"].waitForExistence(timeout: 5))
        let link = app.textFields["Link to clean"]
        link.tap()
        link.typeText("https://www.google.com/url?q=https%3A%2F%2Fexample.com%2Fa%3Futm_source%3Dx%26id%3D3&sa=D")
        XCTAssertTrue(app.staticTexts["https://example.com/a?id=3"].waitForExistence(timeout: 5), "link was not cleaned")
        let phone = app.textFields["Phone number to read"]
        phone.tap()
        phone.typeText("+1 416 555 0199")
        XCTAssertTrue(app.staticTexts["+14165550199"].waitForExistence(timeout: 5), "number was not read")
        snap("pocket-tools")
        app.navigationBars["Pocket tools"].buttons["Done"].tap()
    }

    func testTextIsReadFromAPhoto() {
        seededLibrary()
        openOldestPhoto()  // the seeded plate "KX 4471 B"
        let read = app.buttons["Read text on device"]
        scrollTo(read)
        read.tap()
        let text = app.staticTexts.matching(NSPredicate(format: "label CONTAINS '4471'")).firstMatch
        XCTAssertTrue(text.waitForExistence(timeout: 120), "no text read from the photo")
        snap("text-in-photo")

        // The library's search finds the photo by the text read from it.
        app.navigationBars.buttons["Library"].tap()
        app.buttons["All"].tap()
        let search = app.searchFields.firstMatch
        if !search.waitForExistence(timeout: 2) { app.swipeDown() }
        XCTAssertTrue(search.waitForExistence(timeout: 5))
        search.tap()
        search.typeText("4471")
        let rows = app.buttons.matching(NSPredicate(format: "label CONTAINS ' KB' OR label CONTAINS ' MB'"))
        XCTAssertTrue(rows.firstMatch.waitForExistence(timeout: 5), "search did not find the photo by its text")
        snap("search-photo-text")
    }

    func testControlsStayUsableWithThePhoneOnItsSide() {
        // The Simulator has no gravity sensor; the debug build takes the orientation instead.
        app.terminate()
        app.launchArguments = ["-JackdawOrientation", "landscapeLeft"]
        app.launch()
        XCTAssertTrue(libraryButton.waitForExistence(timeout: 5))
        _ = app.staticTexts["never-appears"].waitForExistence(timeout: 1.5)  // let the icons turn
        snap("capture-landscape")
        libraryButton.tap()
        XCTAssertTrue(app.navigationBars["Library"].waitForExistence(timeout: 5), "library didn't open on its side")
    }

    func testForensicInspectorAndSignedSensors() {
        seededLibrary()
        // Open the oldest seeded photo (the one with Berlin location + environmental telemetry).
        app.buttons["Photo"].tap()
        let rows = app.buttons.matching(NSPredicate(format: "label CONTAINS ' KB' OR label CONTAINS ' MB'"))
        XCTAssertTrue(rows.firstMatch.waitForExistence(timeout: 5))
        rows.element(boundBy: rows.count - 1).tap()
        XCTAssertTrue(intactBadge.waitForExistence(timeout: 10))
        // Signed sensor card appears with barometric pressure.
        let sensorsHeader = app.staticTexts["Sensors & solar"]
        scrollTo(sensorsHeader)
        XCTAssertTrue(app.staticTexts["1013.25 hPa"].exists, "signed barometric pressure missing")
        snap("detail-sensors")

        // Scroll back up to tap Inspect.
        for _ in 0..<3 where !app.buttons["Inspect"].isHittable { app.swipeDown() }
        app.buttons["Inspect"].tap()
        XCTAssertTrue(app.navigationBars["Forensic inspector"].waitForExistence(timeout: 5))
        snap("forensic-metadata")

        app.buttons["Analysis"].tap()
        XCTAssertTrue(app.staticTexts["Pixel forensics"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.images["ELA map of the photo"].waitForExistence(timeout: 20), "ELA map did not render")
        snap("forensic-ela")
        app.buttons["Noise"].tap()
        XCTAssertTrue(app.images["Noise map of the photo"].waitForExistence(timeout: 20), "Noise residual map did not render")
        snap("forensic-noise")

        app.buttons["Solar"].tap()
        XCTAssertTrue(app.staticTexts["Solar geometry"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["Shadow bearing"].waitForExistence(timeout: 5))
        // Nothing is measured yet, so there is no verdict (1.2 opened on a green MATCH).
        XCTAssertTrue(app.staticTexts["Set the shadow's bearing below to compare it with the sun."].exists)
        XCTAssertFalse(app.staticTexts["CONSISTENT"].exists)
        let bearing = app.sliders["Measured shadow bearing"]
        scrollTo(bearing)
        bearing.adjust(toNormalizedSliderPosition: 0.1)
        XCTAssertFalse(app.staticTexts["Set the shadow's bearing below to compare it with the sun."].exists, "setting a bearing gives a verdict")
        snap("forensic-solar")
        app.buttons["Done"].tap()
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
