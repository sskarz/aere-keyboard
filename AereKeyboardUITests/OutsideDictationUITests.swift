import XCTest

/// Home › Dictate Anywhere, end to end in the app: Dictate Now records (a script stands in for the microphone and the
/// speech model, which the simulator lacks: `--outside-dictation-script`, Debug builds), Done runs the real text
/// pipeline (spoken symbols, formatting, cleanup) and the text shows as the last dictation, copied and held for the
/// keyboard; Cancel drops it; the setup sheet lists every way in. The Live Activity and the intents themselves are
/// covered by the unit tests (`OutsideDictationTests`) and the device checklist.
final class OutsideDictationUITests: XCTestCase {
    override func setUpWithError() throws {
        continueAfterFailure = false
        DuoPosture.applyRequested()
    }

    private func launch(script: String) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = ["--skip-onboarding", "--no-model-download", "--outside-dictation-script", script]
        app.launch()
        return app
    }

    /// Scrolls Home until `element` sits well inside the window (not under the navigation bar or the bottom edge),
    /// with short drags so it can't overshoot. On the wide layouts Home is the sidebar.
    private func reveal(_ element: XCUIElement, in app: XCUIApplication) {
        // Home is a lazy stack: the section below the Keyboard section exists only once it's scrolled near.
        XCTAssertTrue(app.navigationBars.firstMatch.waitForExistence(timeout: 8), "Home")
        // Stay on Home's own scroll view in both phases: on the unfolded iPhone Duo the middle of the screen is the
        // detail page beside Home.
        let homeScroll = app.scrollViews.containing(.any, identifier: "liveTestField").firstMatch
        let hasHomeScroll = homeScroll.waitForExistence(timeout: 4)
        let window = app.windows.firstMatch.frame
        if !hasHomeScroll, window.width >= 700 {
            XCTFail("Home scroll view containing liveTestField not found on wide layout (window \(window))")
            return
        }
        let homeFrame = hasHomeScroll ? homeScroll.frame : window
        let homeX = homeFrame.midX
        func point(_ height: CGFloat) -> XCUICoordinate {
            app.windows.firstMatch.coordinate(withNormalizedOffset: .zero)
                .withOffset(CGVector(dx: homeX - window.minX, dy: (homeFrame.minY - window.minY) + homeFrame.height * height))
        }
        for _ in 0..<10 where !element.waitForExistence(timeout: 1) {
            point(0.7).press(forDuration: 0.05, thenDragTo: point(0.3))
        }
        XCTAssertTrue(element.exists, "\(element) exists")
        let setupScroll = app.scrollViews.containing(.any, identifier: "outside.setup").firstMatch
        let useSetupScroll = setupScroll.exists
        let useHomeScroll = !useSetupScroll && homeScroll.exists
        for _ in 0..<12 {
            let frame = element.frame
            let up = frame.maxY > window.maxY - 160
            let down = frame.minY < window.minY + 160
            guard up || down else { break }
            let fromY: CGFloat = up ? 0.7 : 0.4
            let toY: CGFloat = up ? 0.4 : 0.7
            let (from, to): (XCUICoordinate, XCUICoordinate)
            if useSetupScroll {
                from = setupScroll.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: fromY))
                to = setupScroll.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: toY))
            } else if useHomeScroll {
                from = homeScroll.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: fromY))
                to = homeScroll.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: toY))
            } else {
                from = point(fromY)
                to = point(toY)
            }
            from.press(forDuration: 0.05, thenDragTo: to, withVelocity: .slow, thenHoldForDuration: 0.1)
        }
        XCTAssertTrue(element.isHittable, "\(element) on screen")
    }

    func testDictateNowCopiesThePolishedText() {
        let app = launch(script: "meet me at five thirty comma see you there period")
        let dictate = app.buttons["outside.dictate"]
        reveal(dictate, in: app)
        dictate.tap()

        let done = app.buttons["outside.stop"]
        XCTAssertTrue(done.waitForExistence(timeout: 10), "recording")
        let live = app.staticTexts["outside.liveText"]
        let heard = NSPredicate(format: "label CONTAINS 'five'")
        expectation(for: heard, evaluatedWith: live)
        waitForExpectations(timeout: 5)
        done.tap()

        let last = app.staticTexts["outside.lastText"]
        XCTAssertTrue(last.waitForExistence(timeout: 15), "the last dictation shows")
        XCTAssertTrue(last.label.contains("5:30"), "spoken formatting: \(last.label)")
        XCTAssertTrue(last.label.contains(","), "spoken comma: \(last.label)")
        XCTAssertFalse(last.label.lowercased().contains("comma"), "\(last.label)")
        XCTAssertTrue(app.buttons["outside.dictate"].waitForExistence(timeout: 3), "back to Dictate Now")
        let shot = XCTAttachment(screenshot: app.screenshot())
        shot.name = "outside-dictation-done"
        shot.lifetime = .keepAlways
        add(shot)
    }

    func testCancelDropsTheRecording() {
        let marker = "zebra crossing \(Int.random(in: 1000...9999))"
        let app = launch(script: marker)
        let dictate = app.buttons["outside.dictate"]
        reveal(dictate, in: app)
        dictate.tap()
        let cancel = app.buttons["outside.cancel"]
        XCTAssertTrue(cancel.waitForExistence(timeout: 10), "recording")
        cancel.tap()
        XCTAssertTrue(app.buttons["outside.dictate"].waitForExistence(timeout: 3), "back to Dictate Now")
        let last = app.staticTexts["outside.lastText"]
        if last.exists {
            XCTAssertFalse(last.label.contains(marker), "a cancelled dictation isn't kept")
        }
    }

    func testSetupSheetListsEveryWayIn() {
        let app = launch(script: "hello")
        let setup = app.buttons["outside.setup"]
        reveal(setup, in: app)
        setup.tap()
        for step in ["action", "control", "lock", "backtap", "siri"] {
            XCTAssertTrue(app.descendants(matching: .any)["outside.step.\(step)"].waitForExistence(timeout: 4), step)
        }
        let shot = XCTAttachment(screenshot: app.screenshot())
        shot.name = "outside-dictation-setup"
        shot.lifetime = .keepAlways
        add(shot)
        app.buttons["outside.setup.done"].tap()
        XCTAssertTrue(setup.waitForExistence(timeout: 3))
    }

    /// The Live Activity while recording, seen from the Home Screen (Dynamic Island on iPhones that have one): it
    /// shows as Aere's recording mark. Then back to Aere, and Done finishes as usual.
    func testLiveActivityShowsOutsideTheApp() throws {
        let app = launch(script: "this is the live activity check")
        let dictate = app.buttons["outside.dictate"]
        reveal(dictate, in: app)
        dictate.tap()
        XCTAssertTrue(app.buttons["outside.stop"].waitForExistence(timeout: 10), "recording")
        XCUIDevice.shared.press(.home)
        let springboard = XCUIApplication(bundleIdentifier: "com.apple.springboard")
        let mark = springboard.descendants(matching: .any).matching(NSPredicate(format: "label == 'Recording'")).firstMatch
        let found = mark.waitForExistence(timeout: 8)
        let shot = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        shot.name = "outside-dictation-live-activity"
        shot.lifetime = .keepAlways
        add(shot)
        app.activate()
        let done = app.buttons["outside.stop"]
        XCTAssertTrue(done.waitForExistence(timeout: 5))
        done.tap()
        XCTAssertTrue(app.staticTexts["outside.lastText"].waitForExistence(timeout: 15))
        if !found { throw XCTSkip("No Live Activity on this simulator's Home Screen (no Dynamic Island, or Live Activities off)") }
    }
}
