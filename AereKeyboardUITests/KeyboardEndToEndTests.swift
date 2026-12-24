import XCTest

/// Lean end-to-end UI tests running against the real `Aere` app & embedded
/// `AereKeyboard.appex` extension on the iOS Simulator.
final class KeyboardEndToEndTests: XCTestCase {
    /// Home's navigation title: the app name (`AppBrand.appName`). Change here when the app is renamed.
    static let appTitle = "Aere"

    override func setUpWithError() throws {
        continueAfterFailure = false
        DuoPosture.applyRequested() // TEST_RUNNER_DUO_POSTURE=open|closed (see DuoUnfoldedKeyboardTests.swift)
    }

    func testAppLaunchLiveFieldFocusAndClear() {
        let app = XCUIApplication()
        app.launchArguments = ["--focus-test-field", "--prefill-text", "I think whst"]
        app.launch()

        XCTAssertTrue(app.navigationBars[Self.appTitle].waitForExistence(timeout: 5))

        let field = app.textViews["liveTestField"].exists
            ? app.textViews["liveTestField"]
            : app.textFields["liveTestField"]
        XCTAssertTrue(field.waitForExistence(timeout: 4), "Live Test Field must appear")

        let clearButton = app.buttons["Clear Text"]
        XCTAssertTrue(clearButton.waitForExistence(timeout: 3), "Clear Text button must appear when text is prefilled")
        clearButton.tap()
        XCTAssertFalse(clearButton.waitForExistence(timeout: 2), "Clear Text button must disappear after clearing text")
    }

    func testKeyboardSettingsPersistAcrossRelaunch() {
        let app = XCUIApplication()
        app.launchArguments = ["--skip-onboarding"]
        app.launch()
        XCTAssertTrue(app.navigationBars[Self.appTitle].waitForExistence(timeout: 5))

        openPage("nav.layout", in: app)
        let numRowSwitch = toggle("toggle.numberRow", in: app)
        scrollToElementIfNeeded(numRowSwitch, in: app)
        XCTAssertTrue(numRowSwitch.waitForExistence(timeout: 4))

        let beforeVal = (numRowSwitch.value as? String) ?? "0"
        tapSwitch(numRowSwitch)
        let toggledVal = (numRowSwitch.value as? String) ?? ""
        XCTAssertNotEqual(beforeVal, toggledVal, "Number Row toggle must change state")

        // Relaunch and confirm App Group persistence
        app.terminate()
        app.launch()
        XCTAssertTrue(app.navigationBars[Self.appTitle].waitForExistence(timeout: 5))

        openPage("nav.layout", in: app)
        let persistedSwitch = toggle("toggle.numberRow", in: app)
        scrollToElementIfNeeded(persistedSwitch, in: app)
        XCTAssertTrue(persistedSwitch.waitForExistence(timeout: 4))
        XCTAssertEqual((persistedSwitch.value as? String) ?? "", toggledVal, "Setting must persist in App Group across relaunch")

        // Restore original toggle state
        tapSwitch(persistedSwitch)
    }

    /// Layout › When Unfolded has a split toggle per orientation of the unfolded display; each one changes on its own
    /// and persists across a relaunch.
    func testUnfoldedSplitTogglesPerOrientationPersist() {
        let app = XCUIApplication()
        app.launchArguments = ["--skip-onboarding"]
        app.launch()
        XCTAssertTrue(app.navigationBars[Self.appTitle].waitForExistence(timeout: 5))

        func toggles() -> (landscape: XCUIElement, portrait: XCUIElement) {
            openPage("nav.layout", in: app)
            let portrait = toggle("toggle.splitKeyboardPortrait", in: app)
            scrollToElementIfNeeded(portrait, in: app)
            return (toggle("toggle.splitKeyboardLandscape", in: app), portrait)
        }
        let first = toggles()
        XCTAssertTrue(first.landscape.waitForExistence(timeout: 4), "Split in Landscape toggle")
        XCTAssertTrue(first.portrait.waitForExistence(timeout: 4), "Split in Portrait toggle")
        XCTAssertFalse(app.descendants(matching: .any)["toggle.splitKeyboard"].exists, "the single toggle is gone")
        let landscapeBefore = (first.landscape.value as? String) ?? ""
        let portraitBefore = (first.portrait.value as? String) ?? ""
        tapSwitch(first.portrait)
        let portraitToggled = (first.portrait.value as? String) ?? ""
        XCTAssertNotEqual(portraitBefore, portraitToggled, "Split in Portrait must change state")
        XCTAssertEqual((first.landscape.value as? String) ?? "", landscapeBefore, "Split in Landscape is separate")

        app.terminate()
        app.launch()
        XCTAssertTrue(app.navigationBars[Self.appTitle].waitForExistence(timeout: 5))
        let again = toggles()
        XCTAssertTrue(again.portrait.waitForExistence(timeout: 4))
        XCTAssertEqual((again.portrait.value as? String) ?? "", portraitToggled, "Split in Portrait persists")
        XCTAssertEqual((again.landscape.value as? String) ?? "", landscapeBefore, "Split in Landscape unchanged")
        tapSwitch(again.portrait) // restore
    }

    /// First run shows onboarding; "Not Now" dismisses it to Home.
    func testOnboardingShowsOnFirstRunAndCanBeDismissed() {
        let app = XCUIApplication()
        app.launchArguments = ["--reset-onboarding"]
        app.launch()

        let notNow = app.buttons["onboarding.notNow"]
        XCTAssertTrue(notNow.waitForExistence(timeout: 5), "Onboarding must show on first run")
        XCTAssertTrue(app.buttons["onboarding.continue"].exists)
        app.buttons["onboarding.continue"].tap()
        XCTAssertTrue(app.buttons["onboarding.back"].waitForExistence(timeout: 2))
        if !notNow.exists {
            // The speech model step (where this iPhone can run Parakeet) has "Use Apple for Now" in its place.
            XCTAssertTrue(app.buttons["onboarding.useApple"].exists, "speech model step")
            app.buttons["onboarding.back"].tap()
            XCTAssertTrue(notNow.waitForExistence(timeout: 3))
        }
        notNow.tap()

        XCTAssertTrue(app.navigationBars[Self.appTitle].waitForExistence(timeout: 5), "Not Now must land on Home")
        XCTAssertFalse(app.buttons["onboarding.notNow"].exists)

        // Dismissed onboarding stays dismissed on the next launch (which mustn't start the 464 MB download).
        app.terminate()
        app.launchArguments = ["--no-model-download"]
        app.launch()
        XCTAssertTrue(app.navigationBars[Self.appTitle].waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["onboarding.notNow"].exists)
    }

    /// The Developer menu is hidden by default, and the old dictation mode picker is gone.
    func testDeveloperMenuHiddenByDefault() {
        let app = XCUIApplication()
        app.launchArguments = ["--skip-onboarding", "--reset-developer"]
        app.launch()
        XCTAssertTrue(app.navigationBars[Self.appTitle].waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["nav.about"].waitForExistence(timeout: 3) || scrolledTo(app.buttons["nav.about"], in: app))
        XCTAssertFalse(app.buttons["nav.developer"].exists)
        XCTAssertFalse(app.buttons["Copy Trace"].exists)
        XCTAssertFalse(app.buttons["Direct"].exists)
        XCTAssertFalse(app.buttons["Bridge"].exists)
    }

    /// Developer tools keep their exact labels; the shared diagnostic log can be cleared.
    func testDeveloperToolsTraceAndLogControls() {
        let app = XCUIApplication()
        app.launchArguments = ["--skip-onboarding", "--developer"]
        app.launch()
        XCTAssertTrue(app.navigationBars[Self.appTitle].waitForExistence(timeout: 5))

        openPage("nav.developer", in: app)
        XCTAssertTrue(app.buttons["Copy Trace"].waitForExistence(timeout: 4))
        XCTAssertTrue(app.buttons["Clear Trace"].exists)
        XCTAssertTrue(toggle("toggle.touchTrace", in: app).exists)

        let clearLog = app.buttons["Clear Log"]
        scrollToElementIfNeeded(clearLog, in: app)
        XCTAssertTrue(clearLog.waitForExistence(timeout: 4))
        XCTAssertTrue(app.buttons["Copy Log"].exists)
        clearLog.tap()
    }

    /// About › Acknowledgements lists the bundled data sources and opens their licence text.
    func testAcknowledgementsListSources() {
        let app = XCUIApplication()
        app.launchArguments = ["--skip-onboarding"]
        app.launch()
        XCTAssertTrue(app.navigationBars[Self.appTitle].waitForExistence(timeout: 5))

        openPage("nav.about", in: app)
        let acknowledgements = app.buttons["about.acknowledgements"]
        XCTAssertTrue(acknowledgements.waitForExistence(timeout: 4))
        acknowledgements.tap()

        let tatoeba = app.buttons.containing(NSPredicate(format: "label CONTAINS %@", "Tatoeba")).firstMatch
        scrollToElementIfNeeded(tatoeba, in: app)
        XCTAssertTrue(tatoeba.waitForExistence(timeout: 4), "Acknowledgements must list Tatoeba")
        tatoeba.tap()
        XCTAssertTrue(app.staticTexts.containing(NSPredicate(format: "label CONTAINS %@", "CC BY")).firstMatch.waitForExistence(timeout: 4),
                      "Licence text must open")
    }

    /// Appearance offers the keyboard's Dictation Effect; the app has one look, so there is no App Style picker.
    func testAppearancePageShowsDictationEffect() {
        let app = XCUIApplication()
        app.launchArguments = ["--skip-onboarding"]
        app.launch()
        XCTAssertTrue(app.navigationBars[Self.appTitle].waitForExistence(timeout: 5))

        openPage("nav.appearance", in: app)
        let effect = app.buttons["picker.dictationEffect"]
        XCTAssertTrue(effect.waitForExistence(timeout: 4))
        XCTAssertTrue(["Scribble", "Bars", "Dither", "Light"].contains((effect.value as? String) ?? ""),
                      "Dictation Effect shows its current value, got \(String(describing: effect.value))")
        XCTAssertFalse(app.buttons["picker.appStyle"].exists, "The App Style picker is gone")
    }

    /// Dictation Cleanup page: status, style picker (Custom shows its instruction field), and "Try It" producing
    /// cleaned text (Apple Intelligence when available, built-in rules otherwise).
    func testDictationCleanupPage() {
        // "Try It" runs through the real on-device model (a rewrite can take 7–12 s), on top of launching and
        // scrolling a lazy page, so it needs more than the suite's default 45–60 s allowance.
        executionTimeAllowance = 180
        checkCleanupPage()
    }

    /// Onboarding: steps advance and go back, every step's hero shows, "Not Now" lands on Home.
    func testOnboardingStepsAndHeroes() {
        let app = XCUIApplication()
        app.launchArguments = ["--show-onboarding"]
        app.launch()

        XCTAssertTrue(app.descendants(matching: .any)["onboarding.welcome"].waitForExistence(timeout: 5), "welcome")
        attachScreenshot("onboarding-welcome", app: app)
        app.buttons["onboarding.continue"].tap()
        // Where this iPhone can run Parakeet and it isn't downloaded, the speech model step comes second.
        let speechModel = app.descendants(matching: .any)["onboarding.speechModel"]
        let addKeyboard = app.descendants(matching: .any)["onboarding.addKeyboard"]
        XCTAssertTrue(speechModel.waitForExistence(timeout: 3) || addKeyboard.exists, "speech model or add keyboard")
        XCTAssertTrue(app.buttons["onboarding.back"].isHittable, "back")
        if speechModel.exists {
            XCTAssertTrue(app.buttons["onboarding.continue"].exists, "speech model: Download")
            XCTAssertTrue(app.buttons["onboarding.useApple"].exists || app.buttons["onboarding.notNow"].exists,
                          "speech model: Use Apple for Now")
            attachScreenshot("onboarding-speechModel", app: app)
        } else {
            attachScreenshot("onboarding-addKeyboard", app: app)
        }
        app.buttons["onboarding.back"].tap()
        XCTAssertTrue(app.descendants(matching: .any)["onboarding.welcome"].waitForExistence(timeout: 3), "back to welcome")
        app.buttons["onboarding.notNow"].tap()
        XCTAssertTrue(app.navigationBars[Self.appTitle].waitForExistence(timeout: 5), "Not Now lands on Home")
        app.terminate()

        // The later steps' Continue buttons open Settings or ask for permissions, so open them directly.
        for (step, hero) in [(1, "onboarding.addKeyboard"), (2, "onboarding.fullAccess"), (3, "onboarding.dictation"),
                             (4, "onboarding.tryIt")] {
            app.launchArguments = ["--onboarding-step", "\(step)"]
            app.launch()
            XCTAssertTrue(app.descendants(matching: .any)[hero].waitForExistence(timeout: 5), hero)
            XCTAssertTrue(app.buttons["onboarding.continue"].exists, "\(hero): Continue")
            XCTAssertTrue(app.buttons["onboarding.notNow"].exists, "\(hero): Not Now")
            attachScreenshot(hero, app: app)
            app.terminate()
        }
    }

    private func checkCleanupPage() {
        let app = XCUIApplication()
        app.launchArguments = ["--skip-onboarding", "--open-page", "cleanup"]
        app.launch()

        XCTAssertTrue(toggle("toggle.dictationCleanup", in: app).waitForExistence(timeout: 5), "master toggle")
        XCTAssertTrue(app.descendants(matching: .any)["cleanup.availability"].waitForExistence(timeout: 3),
                      "Apple Intelligence status")
        attachScreenshot("cleanup-top", app: app)

        let custom = app.buttons["picker.cleanupStyle.custom"]
        scrollToElementIfNeeded(custom, in: app)
        XCTAssertTrue(custom.waitForExistence(timeout: 3), "Custom style row")
        custom.tap()
        let field = app.textViews["field.cleanupCustomPrompt"]
        // The field appears below the style list; on a slow run it can still be off screen (lazy stack).
        var found = field.waitForExistence(timeout: 3)
        for _ in 0..<3 where !found {
            app.swipeUp()
            found = field.waitForExistence(timeout: 2)
        }
        XCTAssertTrue(found, "Custom shows its instruction field")
        attachScreenshot("cleanup-custom", app: app)

        let removeFillers = app.buttons["picker.cleanupStyle.removeFillers"]
        for _ in 0..<5 where !removeFillers.isHittable { app.swipeDown() }
        removeFillers.tap()
        XCTAssertTrue(field.waitForNonExistence(timeout: 3), "Instruction field hides for other styles")

        let tryButton = app.buttons["button.cleanupTry"]
        scrollToElementIfNeeded(tryButton, in: app)
        XCTAssertTrue(tryButton.waitForExistence(timeout: 3), "Try It button")
        tryButton.tap()
        let result = app.staticTexts["cleanup.tryResult"]
        XCTAssertTrue(result.waitForExistence(timeout: 10), "Try It shows a result")
        XCTAssertFalse(result.label.lowercased().contains(" uh "), "fillers removed: \(result.label)")
        attachScreenshot("cleanup-tryit", app: app)
        app.terminate()
    }

    private func attachScreenshot(_ name: String, app: XCUIApplication) {
        let attachment = XCTAttachment(screenshot: app.screenshot())
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }

    func testLiveKeyboardSpacebarAutocorrectsInTestField() {
        // The space bar's position comes from the keyboard itself (LiveKeyboard), so this runs on every iPhone and
        // both iPhone Duo postures (unfolded and split: the left half's space bar).
        let keyboard = LiveKeyboard.launch(self, prefill: "I think whst")
        keyboard.tapKey("space", wait: 0.6)
        XCTAssertEqual(keyboard.value, "I think what ", "Tapping live Spacebar must autocorrect 'whst' -> 'what '")
    }

    func testLiveKeyboardBackspaceDeletesWithoutTypingM() {
        let keyboard = LiveKeyboard.launch(self, prefill: "Hello")
        keyboard.tapKey("delete", wait: 0.2)
        keyboard.tapKey("delete", wait: 0.4)
        XCTAssertEqual(keyboard.value, "Hel", "Tapping live Backspace twice must delete two characters without inserting 'm'")
    }

    // MARK: - Space-bar trackpad, vertical

    /// Opens the Try It field (multi-line) with `firstLine`, then types each of `lines` on a new line with the live
    /// keyboard (a newline in `--prefill-text` doesn't reach the field), leaving the cursor at the end.
    private func launchTryIt(firstLine: String, lines: [String]) throws -> (XCUIApplication, XCUIElement) {
        let app = XCUIApplication()
        app.launchArguments = ["--focus-test-field", "--prefill-text", firstLine]
        app.launch()
        XCTAssertTrue(app.navigationBars[Self.appTitle].waitForExistence(timeout: 5))
        let field = app.textViews["liveTestField"].exists ? app.textViews["liveTestField"] : app.textFields["liveTestField"]
        XCTAssertTrue(field.waitForExistence(timeout: 4))
        requireAereKeyboard(in: app)
        Thread.sleep(forTimeInterval: 1.0)
        let keys = try liveKeyPoints(app)
        let origin = app.coordinate(withNormalizedOffset: .zero)
        for line in lines {
            origin.withOffset(CGVector(dx: keys.returnKey.x, dy: keys.returnKey.y)).tap()
            Thread.sleep(forTimeInterval: 0.3)
            for ch in line {
                if ch == " " {
                    app.coordinate(withNormalizedOffset: CGVector(dx: 0.48, dy: 0.905)).tap()
                    Thread.sleep(forTimeInterval: 0.15)
                    continue
                }
                guard let p = keys.letters[ch] else { continue }
                origin.withOffset(CGVector(dx: p.x, dy: p.y)).tap()
                Thread.sleep(forTimeInterval: 0.15)
            }
        }
        Thread.sleep(forTimeInterval: 0.5)
        return (app, field)
    }

    /// Letter and Return key centres of the live keyboard (app points), measured on the iPhone 17 Pro and the closed
    /// iPhone Duo (KeyboardLayoutMetrics; see testLiveKeyboardFixesSeveralTyposInARow).
    private func liveKeyPoints(_ app: XCUIApplication) throws -> (letters: [Character: CGPoint], returnKey: CGPoint) {
        let size = app.frame.size
        let rows: [(letters: String, firstX: CGFloat, y: CGFloat)]
        let pitch: CGFloat
        let returnKey: CGPoint
        if abs(size.width - 402) < 1, abs(size.height - 874) < 1 {
            rows = [("qwertyuiop", 23.2, 615.2), ("asdfghjkl", 42.4, 668.6), ("zxcvbnm", 82.6, 722.4)]
            pitch = 39.47
            returnKey = CGPoint(x: 349.6, y: 776.5)
        } else if abs(size.width - 466) < 1, abs(size.height - 678) < 1 {
            rows = [("qwertyuiop", 37.25, 448.5), ("asdfghjkl", 59.0, 504.5), ("zxcvbnm", 102.5, 560.5)]
            pitch = 43.5
            returnKey = CGPoint(x: 405, y: 616.5)
        } else {
            throw XCTSkip("Key coordinates are calibrated for the iPhone 17 Pro and the closed iPhone Duo; got \(size)")
        }
        var letters: [Character: CGPoint] = [:]
        for row in rows {
            for (i, ch) in row.letters.enumerated() {
                letters[ch] = CGPoint(x: row.firstX + pitch * CGFloat(i), y: row.y)
            }
        }
        return (letters, returnKey)
    }

    /// Holds the space bar until it turns into the trackpad, slides `dy` points (negative: up), and lifts.
    private func trackpadDrag(_ app: XCUIApplication, dy: CGFloat) {
        let space = app.coordinate(withNormalizedOffset: CGVector(dx: 0.48, dy: 0.905))
        space.press(forDuration: 0.8, thenDragTo: space.withOffset(CGVector(dx: 0, dy: dy)),
                    withVelocity: .slow, thenHoldForDuration: 0.3)
        Thread.sleep(forTimeInterval: 0.5)
    }

    /// The live Backspace key (one 56 pt row above the space bar, far right): shows where the cursor is.
    private func tapBackspace(_ app: XCUIApplication) {
        let row3 = (app.frame.height * 0.905 - 56.0) / max(1.0, app.frame.height)
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.93, dy: row3)).tap()
        Thread.sleep(forTimeInterval: 0.4)
    }

    /// Hold space and slide up / down: the cursor moves between lines, keeping its column through a short line.
    /// Backspace after each drag shows where it landed.
    func testLiveTrackpadMovesTheCursorBetweenLines() throws {
        let (app, field) = try launchTryIt(firstLine: "alpha 12345", lines: ["hi", "yesterday"])
        func value() -> String { (field.value as? String) ?? "" }
        XCTAssertEqual(value(), "alpha 12345\nHi\nYesterday", "the three lines were typed")
        attachScreenshot("trackpad-start", app: app)

        // Up two lines from column 9: through "Hi" (clamped) to column 9 of the first line, after "alpha 123".
        trackpadDrag(app, dy: -46)
        tapBackspace(app)
        attachScreenshot("trackpad-up-two-lines", app: app)
        XCTAssertEqual(value(), "alpha 1245\nHi\nYesterday", "two lines up, same column")

        // Down one line from column 8: "Hi" is shorter, so its end.
        trackpadDrag(app, dy: 30)
        tapBackspace(app)
        attachScreenshot("trackpad-down-one-line", app: app)
        XCTAssertEqual(value(), "alpha 1245\nH\nYesterday", "one line down, clamped to the short line")
        app.terminate()
    }

    /// Column 4 of "Abcd" goes to after the fourth emoji above it: columns count an emoji as one character, and the
    /// offset sent is in the UTF-16 units UIKit counts (an offset of -9 characters would land after the sixth emoji).
    func testLiveTrackpadVerticalCountsEmojiAsOneCharacter() throws {
        let (app, field) = try launchTryIt(firstLine: "😀😁😂🤣😃😄😅😆", lines: ["abcd"])
        XCTAssertEqual((field.value as? String) ?? "", "😀😁😂🤣😃😄😅😆\nAbcd", "the two lines were typed")
        trackpadDrag(app, dy: -28)
        tapBackspace(app)
        attachScreenshot("trackpad-emoji-line", app: app)
        XCTAssertEqual((field.value as? String) ?? "", "😀😁😂😃😄😅😆\nAbcd", "the fourth emoji is deleted")
        app.terminate()
    }

    /// Tooling, not a check: screenshots of the cursor moving between lines, with the Try It field scrolled above the
    /// keyboard. Saves PNGs to `TEST_RUNNER_TRACKPAD_SHOTS=<directory>`.
    func testZZTrackpadVerticalScreenshotsHelper() throws {
        guard let dir = ProcessInfo.processInfo.environment["TRACKPAD_SHOTS"] else {
            throw XCTSkip("Screenshot helper only runs with TEST_RUNNER_TRACKPAD_SHOTS set")
        }
        let (app, _) = try launchTryIt(firstLine: "Dear Sam, thanks for", lines: ["the notes", "see you on friday"])
        // Scroll the page so the field sits above the keyboard (a short drag on the cards above it).
        let top = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
        top.press(forDuration: 0.05, thenDragTo: top.withOffset(CGVector(dx: 0, dy: -260)))
        Thread.sleep(forTimeInterval: 1.0)
        func shot(_ name: String) {
            // Two shots half a second apart: the caret blinks.
            for suffix in ["a", "b"] {
                try? XCUIScreen.main.screenshot().pngRepresentation
                    .write(to: URL(fileURLWithPath: "\(dir)/\(name)-\(suffix).png"))
                Thread.sleep(forTimeInterval: 0.5)
            }
        }
        shot("0-start")
        trackpadDrag(app, dy: -24)
        shot("1-up-one-line")
        trackpadDrag(app, dy: -24)
        shot("2-up-two-lines")
        trackpadDrag(app, dy: 26)
        shot("3-down-one-line")
    }

    /// iOS silently drops keyboard-extension touches that land on fully transparent pixels. Before the fix the
    /// grid was `.clear`, so taps in the gaps between keycaps never reached the extension (on-device traces:
    /// ~10–15% of fast keystrokes had no touch event at all). Simulator A/B with the same 5 taps:
    /// clear surfaces -> only the key-center control typed ("T"); 1% fill -> all gap taps typed ("Ttfgv").
    /// This test taps ONLY inside gaps and requires every tap to produce exactly one character.
    /// The gap points come from the keys' own hit frames (a frame's right and bottom edges lie in the gap in every layout), so this runs on every
    /// configuration; unfolded it also taps gaps on the right half.
    func testLiveKeyboardTapsInGapsBetweenKeysAreNeverDropped() throws {
        let keyboard = LiveKeyboard.launch(self, prefill: "Go")
        guard let frames = keyboard.frames(), let t = frames.key("t"), let f = frames.key("f"), let g = frames.key("g"),
              let c = frames.key("c"), let r = frames.key("r"), let i = frames.key("i"), let j = frames.key("j"),
              let n = frames.key("n") else { return XCTFail("key frames") }
        let gapPoints = [
            CGPoint(x: t.midX, y: t.maxY), // between row 1 and row 2 (under T)
            CGPoint(x: f.maxX, y: f.midY), // between F and G
            CGPoint(x: g.midX, y: g.maxY), // between row 2 and row 3 (under G)
            CGPoint(x: c.maxX, y: c.midY), // between C and V
            CGPoint(x: r.maxX, y: r.midY), // between R and T
            CGPoint(x: i.maxX, y: i.midY), // between I and O (right half when split)
            CGPoint(x: j.midX, y: j.maxY), // between row 2 and row 3 (under J)
            CGPoint(x: n.maxX, y: n.midY), // between N and M
        ]
        for point in gapPoints { keyboard.tap(point) }
        Thread.sleep(forTimeInterval: 0.5)
        let value = keyboard.value
        XCTAssertTrue(value.hasPrefix("Go"), "Prefilled text must remain, got '\(value)'")
        XCTAssertEqual(value.count, 2 + gapPoints.count,
                       "Every tap in a gap between keys must type exactly one character, got '\(value)'")
    }

    /// "The keyboard was just blank" after closing and reopening it: every re-show must draw a working keyboard.
    /// Every configuration: type "t" on the live keyboard, dismiss it (scroll), refocus the field, type again, several
    /// rounds; a blank (or keyless) keyboard types nothing. Each re-shown keyboard is a new extension controller, so
    /// this also runs the old one's teardown (see `KeyboardViewController.tearDownKeyboardContent`).
    func testLiveKeyboardRedrawsAfterDismissAndReshow() throws {
        continueAfterFailure = true // a platter (geometry) failure mustn't hide the later rounds
        let keyboard = LiveKeyboard.launch(self, prefill: "Go")
        XCTAssertTrue(keyboard.value.hasPrefix("Go"), "got '\(keyboard.value)'")
        keyboard.assertFullyDrawn("fresh")
        for round in 1...4 {
            // Wherever the refocus put the cursor, one tap on "t" adds exactly one "t" (or "T" at a sentence start).
            let before = keyboard.value
            keyboard.tapKey("t", wait: 0.5)
            let after = keyboard.value
            XCTAssertEqual(after.count, before.count + 1, "Round \(round): the keyboard must be drawn and type, got '\(after)'")
            XCTAssertEqual(after.lowercased().filter { $0 == "t" }.count, before.lowercased().filter { $0 == "t" }.count + 1,
                           "Round \(round): the tap must type \"t\", got '\(after)'")
            // Delete it again: refocusing a field whose last word is misspelled ("Gottt") can select that word (iOS
            // offers spelling fixes), and the next round's key would then replace it.
            keyboard.tapKey("delete", wait: 0.5)
            XCTAssertEqual(keyboard.value, before, "Round \(round): delete removes the \"t\"")
            // Close the keyboard (the page dismisses it on scroll), then open it again from the field: every re-show
            // is fully drawn under a native-height platter (no extra strip above the bar, no short bar).
            keyboard.dismiss()
            keyboard.reshow()
            keyboard.assertFullyDrawn("re-shown \(round)", screenshot: "reshown-\(round)")
        }
    }

    /// Several typos in a row, typed key by key on the live keyboard: every one is fixed, as Apple's keyboard does
    /// (docs/research/multi-word-autocorrect.md). Opt-in (`TEST_RUNNER_MULTIWORD_LIVE=1`): it fails on the known gap
    /// below. `TEST_RUNNER_MULTIWORD_LIVE_TEXT` types other
    /// text (the assertion then fails and shows what came out). Known gap, same before and after the multi-word work:
    /// on the live keyboard two-letter transpositions go the other way ("ot" → "it", "si" → "so") while the unit
    /// harness gives "to" / "is", so the default sentence avoids them.
    func testLiveKeyboardFixesSeveralTyposInARow() throws {
        guard ProcessInfo.processInfo.environment["MULTIWORD_LIVE"] != nil else {
            throw XCTSkip("Opt-in: set TEST_RUNNER_MULTIWORD_LIVE=1")
        }
        let keyboard = LiveKeyboard.launch(self, prefill: "so")
        keyboard.tapKey("space", wait: 0.3)
        XCTAssertEqual(keyboard.value, "so ", "the space bar types a space")
        let gap = Double(ProcessInfo.processInfo.environment["MULTIWORD_LIVE_GAP"] ?? "") ?? 0.12
        keyboard.type(ProcessInfo.processInfo.environment["MULTIWORD_LIVE_TEXT"] ?? "i wnet to teh sotre yesterdya ", wait: gap)
        Thread.sleep(forTimeInterval: 0.6)
        keyboard.screenshot("several-typos")
        XCTAssertEqual(keyboard.value, "so I went to the store yesterday ")
    }

    /// Tooling, not a check: folds or unfolds an iPhone Duo simulator and leaves the keyboard up so
    /// screenshots can be taken. Skipped unless run with `TEST_RUNNER_DUO_POSTURE=open|closed`, e.g.
    /// `TEST_RUNNER_DUO_POSTURE=open xcodebuild test ... -only-testing:AereKeyboardUITests/KeyboardEndToEndTests/testZZDuoPostureHelper`.
    func testZZDuoPostureHelper() throws {
        guard let posture = ProcessInfo.processInfo.environment["DUO_POSTURE"] else {
            throw XCTSkip("Posture helper only runs with TEST_RUNNER_DUO_POSTURE set")
        }
        guard let hinge = XCUIDevice.shared.hinge else {
            throw XCTSkip("Device has no hinge")
        }
        hinge.angle = posture == "open" ? .pi : 0
        Thread.sleep(forTimeInterval: 2.0)

        let app = XCUIApplication()
        var args = ["--focus-test-field"]
        if let prefill = ProcessInfo.processInfo.environment["DUO_PREFILL"] {
            args += ["--prefill-text", prefill]
        }
        app.launchArguments = args
        app.launch()
        XCTAssertTrue(app.navigationBars[Self.appTitle].waitForExistence(timeout: 5))
        Thread.sleep(forTimeInterval: 2.0)
        // Optional screen-point tap (e.g. TEST_RUNNER_DUO_TAP=100,429 for the unfolded "•••" button).
        if ProcessInfo.processInfo.environment["DUO_TAP"] == "more" {
            let more = app.buttons["keyboard.more"]
            if more.waitForExistence(timeout: 3) {
                more.tap()
                Thread.sleep(forTimeInterval: 1.0)
            }
        } else if let tap = ProcessInfo.processInfo.environment["DUO_TAP"] {
            let xy = tap.split(separator: ",").compactMap { Double($0) }
            if xy.count >= 2 {
                let point = app.coordinate(withNormalizedOffset: .zero).withOffset(CGVector(dx: xy[0], dy: xy[1]))
                if xy.count == 3 {
                    point.press(forDuration: xy[2])
                } else {
                    point.tap()
                }
                Thread.sleep(forTimeInterval: 1.0)
            }
        }
        // Optional: save a screenshot before the runner terminates the app (TEST_RUNNER_DUO_SHOT=/path.png).
        if let shot = ProcessInfo.processInfo.environment["DUO_SHOT"] {
            try? XCUIScreen.main.screenshot().pngRepresentation.write(to: URL(fileURLWithPath: shot))
        }
    }

    /// Emoji keyboard end to end: emoji key -> tap an emoji (inserted into the host field, emoji keyboard stays up)
    /// -> ABC back to letters -> emoji search typed on the letter grid. Keys, emoji cells, the search field and ABC are
    /// found in the keyboard's accessibility tree (LiveKeyboard), so this runs on every configuration.
    func testLiveEmojiKeyboardInsertSearchAndReturnToLetters() throws {
        continueAfterFailure = true // a platter (geometry) failure mustn't hide the later rounds
        let keyboard = LiveKeyboard.launch(self, prefill: "Hi")
        func value() -> String { keyboard.value }
        func tap(_ element: XCUIElement, _ name: String, wait: TimeInterval = 0.6) {
            XCTAssertTrue(element.waitForExistence(timeout: 3), "\(name) must exist")
            keyboard.tap(CGPoint(x: element.frame.midX, y: element.frame.midY), wait: wait)
        }
        let grid = keyboard.element("emoji.grid")
        let firstEmoji = grid.descendants(matching: .key).firstMatch
        let abc = keyboard.element("emoji.abc")

        // 1. Emoji key opens the emoji keyboard; tapping an emoji inserts it and keeps the emoji keyboard.
        keyboard.tapKey("emoji", wait: 0.9)
        XCTAssertTrue(keyboard.element("emoji.keyboard").waitForExistence(timeout: 3), "the emoji keyboard opens")
        if let frames = KeyboardFrames.read(keyboard.app), let panel = frames.elements["emoji.keyboard"] {
            XCTAssertEqual(panel.width, frames.view.width, accuracy: 2, "the emoji panel spans the keyboard view")
        }
        keyboard.screenshot("emoji-browse")
        tap(firstEmoji, "first emoji")
        let afterFirst = value()
        XCTAssertTrue(afterFirst.hasPrefix("Hi"), "Prefilled text must remain, got '\(afterFirst)'")
        XCTAssertEqual(afterFirst.count, 3, "Exactly one emoji (one grapheme) must be inserted, got '\(afterFirst)'")
        XCTAssertTrue(afterFirst.last.map(isEmoji) ?? false, "Inserted character must be an emoji, got '\(afterFirst)'")
        tap(firstEmoji, "first emoji")
        XCTAssertEqual(value().count, 4, "Still on the emoji keyboard: a second tap inserts a second emoji, got '\(value())'")

        // 2. ABC returns to the letters keyboard: the space bar types a space again.
        tap(abc, "ABC", wait: 0.7)
        XCTAssertTrue(keyboard.waitForKeys(), "ABC brings the letters back")
        keyboard.tapKey("space", wait: 0.6)
        XCTAssertTrue(value().hasSuffix(" "), "Back on letters, space must type a space, got '\(value())'")
        let beforeSearch = value()

        // 3. Search: open emoji keyboard, tap "Search Emoji", type "cat" on the letter grid, insert first result.
        keyboard.tapKey("emoji", wait: 0.9)
        tap(keyboard.element("emoji.searchField"), "Search Emoji", wait: 0.9)
        XCTAssertTrue(keyboard.key("c").waitForExistence(timeout: 3), "search shows the letter grid")
        keyboard.type("cat", wait: 0.35)
        Thread.sleep(forTimeInterval: 0.5)
        keyboard.screenshot("emoji-search-cat")
        XCTAssertEqual(value(), beforeSearch, "Search typing must go to the search field, not the host, got '\(value())'")
        tap(keyboard.element("emoji.searchResults").descendants(matching: .key).firstMatch, "first search result", wait: 0.7)
        let afterSearch = value()
        XCTAssertTrue(afterSearch.hasPrefix(beforeSearch), "got '\(afterSearch)'")
        let insertedFromSearch = String(afterSearch.dropFirst(beforeSearch.count))
        XCTAssertEqual(insertedFromSearch, "🐈", "Searching 'cat' must offer 🐈 first, got '\(insertedFromSearch)'")

        // Leave search (return key) and go back to letters so later tests start on the letter keyboard.
        keyboard.tapKey("return", wait: 0.7)
        if abc.waitForExistence(timeout: 2) { tap(abc, "ABC", wait: 0.7) }
        XCTAssertTrue(keyboard.waitForKeys(), "back on letters")
        keyboard.assertFullyDrawn("after the emoji keyboard", screenshot: "after-emoji")
    }

    /// Device report (2026-11-26, Messages): type, emoji search, pick an emoji, send. Send cleared the field but the
    /// keyboard stayed in search, so every key went on into the search field. Try It's Clear Text button clears
    /// the host's field the same way while the keyboard stays up: search must end and letters type into the host.
    func testLiveEmojiSearchEndsWhenTheHostClearsTheField() throws {
        continueAfterFailure = true
        let keyboard = LiveKeyboard.launch(self, prefill: "texting texting")
        // An empty field reports its placeholder as its value.
        func value() -> String { keyboard.value == "Type something…" ? "" : keyboard.value }
        func tap(_ element: XCUIElement, _ name: String, wait: TimeInterval = 0.6) {
            XCTAssertTrue(element.waitForExistence(timeout: 3), "\(name) must exist")
            keyboard.tap(CGPoint(x: element.frame.midX, y: element.frame.midY), wait: wait)
        }
        let before = value()

        keyboard.tapKey("emoji", wait: 0.9)
        tap(keyboard.element("emoji.searchField"), "Search Emoji", wait: 0.9)
        XCTAssertTrue(keyboard.key("f").waitForExistence(timeout: 3), "search shows the letter grid")
        keyboard.type("fire", wait: 0.35)
        tap(keyboard.element("emoji.searchResults").descendants(matching: .key).firstMatch, "first search result", wait: 1.2)
        XCTAssertEqual(value(), before + "🔥", "the pick goes into the host, got '\(value())'")
        XCTAssertTrue(keyboard.element("emoji.searchField").exists, "picking an emoji keeps search open")
        keyboard.screenshot("search-after-pick")

        // "Send": the host clears its field, the keyboard stays up.
        let clear = keyboard.app.buttons["Clear Text"]
        XCTAssertTrue(clear.waitForExistence(timeout: 3), "Try It's Clear Text button")
        clear.tap()
        Thread.sleep(forTimeInterval: 1.0)
        XCTAssertEqual(value(), "", "the host's field was cleared")
        XCTAssertFalse(keyboard.element("emoji.searchField").exists, "search ended with the host's change")
        XCTAssertTrue(keyboard.waitForKeys(), "back on the letters keyboard")
        keyboard.screenshot("after-host-clear")

        keyboard.type("hi", wait: 0.35)
        Thread.sleep(forTimeInterval: 0.6)
        XCTAssertEqual(value().lowercased(), "hi", "letters type into the host again, got '\(value())'")
        keyboard.assertFullyDrawn("after search ended", screenshot: "after-search-ended")
    }

    /// The frozen emoji grid (device report): after flicks the grid stopped taking taps. Flicks now glide on (momentum
    /// after the finger lifts), a touch during the glide only stops it, and every later tap inserts an emoji.
    /// Positions are fractions of the grid's own frame, so this runs on every configuration.
    func testLiveEmojiGridGlidesAndKeepsTakingTapsAfterFlicks() throws {
        let keyboard = LiveKeyboard.launch(self, prefill: "Hi")
        keyboard.tapKey("emoji", wait: 0.9)
        let gridElement = keyboard.element("emoji.grid")
        XCTAssertTrue(gridElement.waitForExistence(timeout: 3), "the emoji grid")
        let grid = gridElement.frame
        func point(_ fx: CGFloat, _ fy: CGFloat) -> XCUICoordinate {
            keyboard.coordinate(CGPoint(x: grid.minX + grid.width * fx, y: grid.minY + grid.height * fy))
        }
        func tap(_ fx: CGFloat, _ fy: CGFloat, wait: TimeInterval = 0.5) {
            point(fx, fy).tap()
            Thread.sleep(forTimeInterval: wait)
        }
        func flick(leftward: Bool = true) {
            let (from, to): (CGFloat, CGFloat) = leftward ? (0.85, 0.15) : (0.15, 0.85)
            point(from, 0.4).press(forDuration: 0.05, thenDragTo: point(to, 0.4), withVelocity: 2500, thenHoldForDuration: 0)
        }
        func count() -> Int { keyboard.value.count }
        func gridShot() -> Data {
            // Only the emoji rows (the field's blinking caret would make whole-screen shots differ anyway).
            let image = ScreenPixels().image
            let scale = image.scale
            let rows = CGRect(x: grid.minX * scale, y: grid.minY * scale, width: grid.width * scale, height: grid.height * scale)
            return image.cgImage?.cropping(to: rows).map { UIImage(cgImage: $0).pngData() ?? Data() } ?? Data()
        }
        let start = count()

        // 1. Momentum: the strip keeps moving after the finger lifts.
        flick()
        Thread.sleep(forTimeInterval: 0.1)
        let justAfterLift = gridShot()
        Thread.sleep(forTimeInterval: 0.6)
        XCTAssertNotEqual(justAfterLift, gridShot(), "The grid must keep gliding after the finger lifts")

        // 2. A touch during the glide only catches it; the next tap inserts.
        tap(0.3, 0.4, wait: 0.3)
        XCTAssertEqual(count(), start, "A touch that catches a glide inserts nothing (as on iOS)")
        tap(0.3, 0.4)
        XCTAssertEqual(count(), start + 1, "The tap after catching a glide inserts an emoji")

        // 3. Repeated flicks both ways, then taps once the glide has finished: every tap inserts.
        for leftward in [true, true, false, true] {
            flick(leftward: leftward)
            Thread.sleep(forTimeInterval: 0.15)
        }
        Thread.sleep(forTimeInterval: 3.2)
        tap(0.08, 0.12)
        tap(0.2, 0.4)
        tap(0.33, 0.65)
        XCTAssertEqual(count(), start + 4, "Taps must keep inserting after flicks, got '\(keyboard.value)'")

        let abc = keyboard.element("emoji.abc") // ABC: later tests start on the letters keyboard
        if abc.exists { keyboard.tap(CGPoint(x: abc.frame.midX, y: abc.frame.midY), wait: 0.7) }
    }

    private func isEmoji(_ ch: Character) -> Bool {
        ch.unicodeScalars.contains { $0.properties.isEmojiPresentation || ($0.properties.isEmoji && $0.value > 0x238C) }
    }

    // MARK: - Helpers

    /// The live tests tap measured coordinates, so they only mean something when OUR keyboard is the one on screen.
    /// If the simulator doesn't have Aere enabled (Settings › General › Keyboard › Keyboards), Apple's keyboard
    /// comes up instead and the taps land on its keys. Fail with that, not with a confusing value mismatch.
    /// Tooling, not a check: runs a scripted sequence of screen-point gestures against the live keyboard and saves
    /// screenshots. Skipped unless `TEST_RUNNER_KB_SCRIPT` is set. Steps are separated by `;`:
    /// `tap:x,y` · `press:x,y,seconds` · `fling:x1,y1,x2,y2[,pointsPerSecond]` · `drag:x1,y1,x2,y2` (slow, no flick)
    /// · `sleep:seconds` · `shot:name` (written to `TEST_RUNNER_KB_SHOT_DIR`). `TEST_RUNNER_KB_POSTURE=open|closed`
    /// folds an iPhone Duo first.
    func testZZKeyboardScriptHelper() throws {
        let env = ProcessInfo.processInfo.environment
        guard let script = env["KB_SCRIPT"] else {
            throw XCTSkip("Script helper only runs with TEST_RUNNER_KB_SCRIPT set")
        }
        if let posture = env["KB_POSTURE"], !posture.isEmpty, let hinge = XCUIDevice.shared.hinge {
            hinge.angle = posture == "open" ? .pi : 0
            Thread.sleep(forTimeInterval: 2.0)
        }
        let app: XCUIApplication
        if let host = env["KB_HOST"], !host.isEmpty {
            // Another host app (e.g. com.apple.MobileSMS): the script itself focuses a field with `tap:` steps.
            app = XCUIApplication(bundleIdentifier: host)
            app.launch()
            Thread.sleep(forTimeInterval: 2.0)
        } else {
            app = XCUIApplication()
            app.launchArguments = ["--focus-test-field", "--skip-onboarding", "--prefill-text", env["KB_PREFILL"] ?? "Hi"]
            app.launch()
            XCTAssertTrue(app.navigationBars[Self.appTitle].waitForExistence(timeout: 5))
            requireAereKeyboard(in: app)
            Thread.sleep(forTimeInterval: 1.0)
        }
        let dir = URL(fileURLWithPath: env["KB_SHOT_DIR"] ?? NSTemporaryDirectory(), isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let origin = app.coordinate(withNormalizedOffset: .zero)
        func point(_ x: Double, _ y: Double) -> XCUICoordinate { origin.withOffset(CGVector(dx: x, dy: y)) }
        for step in script.split(separator: ";") {
            let parts = step.split(separator: ":", maxSplits: 1).map(String.init)
            let args = parts.count > 1 ? parts[1].split(separator: ",").compactMap { Double($0) } : []
            switch parts[0] {
            case "tap": point(args[0], args[1]).tap()
            case "press": point(args[0], args[1]).press(forDuration: args[2])
            case "fling":
                point(args[0], args[1]).press(forDuration: 0.05, thenDragTo: point(args[2], args[3]),
                                              withVelocity: XCUIGestureVelocity(rawValue: args.count > 4 ? args[4] : 1500),
                                              thenHoldForDuration: 0)
            case "drag":
                point(args[0], args[1]).press(forDuration: 0.05, thenDragTo: point(args[2], args[3]),
                                              withVelocity: .slow, thenHoldForDuration: 0.3)
            case "sleep": Thread.sleep(forTimeInterval: args.first ?? 0.5)
            case "shot":
                try? XCUIScreen.main.screenshot().pngRepresentation.write(to: dir.appendingPathComponent("\(parts[1]).png"))
            default: XCTFail("unknown step \(step)")
            }
        }
        if let file = env["KB_VALUE_FILE"], (env["KB_HOST"] ?? "").isEmpty {
            let field = app.textViews["liveTestField"].exists ? app.textViews["liveTestField"] : app.textFields["liveTestField"]
            try? "\((field.value as? String) ?? "") frame=\(app.frame)".write(toFile: file, atomically: true, encoding: .utf8)
        }
    }

    /// Home shows `tryIt.keyboardActive` once the extension has reported in while the field is focused.
    private func requireAereKeyboard(in app: XCUIApplication, file: StaticString = #filePath, line: UInt = #line) {
        let active = app.descendants(matching: .any)["tryIt.keyboardActive"]
        XCTAssertTrue(active.waitForExistence(timeout: 5),
                      "The Aere keyboard is not the active keyboard on this simulator. Enable it as the first keyboard " +
                      "(Settings › General › Keyboard › Keyboards, or `xcrun simctl spawn <udid> defaults write -g " +
                      "AppleKeyboards -array com.sanskarthapa.aere.keyboard \"en_US@hw=Automatic;sw=QWERTY\"`).",
                      file: file, line: line)
    }

    /// Opens a Home row (`nav.*`): pushes when folded, selects the detail page when unfolded.
    private func openPage(_ identifier: String, in app: XCUIApplication) {
        let row = app.buttons[identifier]
        scrollToElementIfNeeded(row, in: app)
        XCTAssertTrue(row.waitForExistence(timeout: 4), "\(identifier) must exist on Home")
        row.tap()
    }

    // MARK: - Layout › Bottom Row

    private func bottomRowKey(_ kind: String, in app: XCUIApplication) -> XCUIElement {
        app.descendants(matching: .any)["bottomRow.key.\(kind)"]
    }

    private func value(_ element: XCUIElement) -> String { (element.value as? String) ?? "" }

    /// Starts the Bottom Row page from the default row (Reset), scrolled back to the top.
    private func openBottomRowEditorAtDefault(_ app: XCUIApplication) {
        XCTAssertTrue(app.navigationBars[Self.appTitle].waitForExistence(timeout: 5))
        openPage("nav.layout", in: app)
        let link = app.buttons["nav.bottomRow"]
        scrollToElementIfNeeded(link, in: app)
        XCTAssertTrue(link.waitForExistence(timeout: 4), "Layout links to Bottom Row")
        link.tap()
        XCTAssertTrue(bottomRowKey("space", in: app).waitForExistence(timeout: 4), "the preview shows the space bar")
        let reset = app.buttons["bottomRow.reset"]
        scrollToElementIfNeeded(reset, in: app)
        if reset.exists, reset.isEnabled { reset.tap() }
        app.swipeDown()
        app.swipeDown()
        // iPhone Duo: edit on the cover-screen keyboard, where the sizes apply.
        let closed = app.buttons["bottomRow.posture.closed"]
        if closed.exists { closed.tap() }
    }

    /// iPhone Duo: the preview switches between the cover keyboard (sizes apply) and the unfolded one, full or split
    /// (the same order, Apple's widths for it, two clusters around the space bar).
    func testBottomRowEditorPreviewShowsBothDuoPostures() throws {
        let app = XCUIApplication()
        app.launchArguments = ["--skip-onboarding"]
        app.launch()
        openBottomRowEditorAtDefault(app)
        let unfolded = app.buttons["bottomRow.posture.unfolded"]
        guard unfolded.exists else { throw XCTSkip("Only iPhone Duo previews two keyboards") }
        let closedButton = app.buttons["bottomRow.posture.closed"]
        XCTAssertTrue(closedButton.isSelected)
        let preview = app.descendants(matching: .any)["bottomRow.preview"]
        let closedHeight = preview.frame.height
        let closedReturn = bottomRowKey("return", in: app).frame
        attachScreenshot("bottom-row-duo-closed", app: app)

        unfolded.tap()
        XCTAssertTrue(unfolded.isSelected)
        XCTAssertLessThan(preview.frame.height, closedHeight, "the unfolded keyboard is wider, so scaled down")
        let page = bottomRowKey("123", in: app).frame, ret = bottomRowKey("return", in: app).frame
        let space = bottomRowKey("space", in: app).frame
        XCTAssertLessThan(page.maxX, space.minX)
        XCTAssertLessThan(space.maxX, ret.minX, "the space bar (split: its left half), then the right cluster")
        XCTAssertNotEqual(ret.width, closedReturn.width)
        // Taps still select (to move keys); sizes are edited closed.
        bottomRowKey("return", in: app).tap()
        XCTAssertTrue(app.buttons["bottomRow.moveLeft"].waitForExistence(timeout: 3))
        attachScreenshot("bottom-row-duo-unfolded", app: app)
        closedButton.tap()
        XCTAssertEqual(preview.frame.height, closedHeight, accuracy: 1)
    }

    /// Add a comma, widen it with the VoiceOver adjustable action, move it with the selected-key buttons, pick
    /// XL keys: all of it survives a relaunch (App Group), and Reset brings the default back.
    func testBottomRowEditorEditsPersistAcrossRelaunch() {
        let app = XCUIApplication()
        app.launchArguments = ["--skip-onboarding"]
        app.launch()
        openBottomRowEditorAtDefault(app)
        XCTAssertFalse(bottomRowKey("comma", in: app).exists, "no comma by default")
        attachScreenshot("bottom-row-default", app: app)

        let addComma = app.buttons["bottomRow.add.comma"]
        scrollToElementIfNeeded(addComma, in: app)
        XCTAssertTrue(addComma.waitForExistence(timeout: 3))
        addComma.tap()
        app.swipeDown()
        let comma = bottomRowKey("comma", in: app)
        XCTAssertTrue(comma.waitForExistence(timeout: 3))
        XCTAssertTrue(value(comma).hasPrefix("1 key wide"), "a new key is one unit wide, got \(value(comma))")
        let space = bottomRowKey("space", in: app)
        let ret = bottomRowKey("return", in: app)
        let spaceBefore = value(space), returnBefore = value(ret)

        // Adding a key selects it, which shows its controls (the same actions VoiceOver offers on the key).
        let wider = app.buttons["bottomRow.wider"]
        XCTAssertTrue(wider.waitForExistence(timeout: 3), "the new key is selected and shows its controls")
        wider.tap()
        XCTAssertTrue(value(comma).hasPrefix("1.5 keys wide"), "Wider widens it, got \(value(comma))")
        XCTAssertTrue(value(space) != spaceBefore || value(ret) != returnBefore,
                      "the space bar (or, at its minimum, the widest key) gives the width")

        let positionBefore = comma.frame.minX
        let moveLeft = app.buttons["bottomRow.moveLeft"]
        XCTAssertTrue(moveLeft.exists)
        moveLeft.tap()
        XCTAssertLessThan(comma.frame.minX, positionBefore, "Move Left moves the comma left")

        let xl = app.buttons["bottomRow.height.XL"]
        scrollToElementIfNeeded(xl, in: app)
        XCTAssertTrue(xl.waitForExistence(timeout: 3))
        xl.tap()
        XCTAssertTrue(xl.isSelected)
        app.swipeDown()
        let saved = value(comma)
        attachScreenshot("bottom-row-edited", app: app)

        app.terminate()
        app.launch()
        XCTAssertTrue(app.navigationBars[Self.appTitle].waitForExistence(timeout: 5))
        openPage("nav.layout", in: app)
        let link = app.buttons["nav.bottomRow"]
        scrollToElementIfNeeded(link, in: app)
        XCTAssertTrue(link.label.contains("Custom keys"), "Layout summarises the custom row, got \(link.label)")
        link.tap()
        let persisted = bottomRowKey("comma", in: app)
        XCTAssertTrue(persisted.waitForExistence(timeout: 4), "the comma survives a relaunch")
        XCTAssertEqual(value(persisted), saved, "width and position survive a relaunch")
        let persistedXL = app.buttons["bottomRow.height.XL"]
        scrollToElementIfNeeded(persistedXL, in: app)
        XCTAssertTrue(persistedXL.isSelected, "the key height survives a relaunch")

        let reset = app.buttons["bottomRow.reset"]
        scrollToElementIfNeeded(reset, in: app)
        reset.tap()
        app.swipeDown()
        app.swipeDown()
        XCTAssertFalse(bottomRowKey("comma", in: app).waitForExistence(timeout: 2), "Reset removes the comma")
    }

    /// Touch and hold a key, then slide it: the row reorders (snapping to positions) and saves on lift.
    func testBottomRowEditorDragToReorder() {
        let app = XCUIApplication()
        app.launchArguments = ["--skip-onboarding"]
        app.launch()
        openBottomRowEditorAtDefault(app)
        // Whatever happens, leave the default row for the live tests that follow (their taps assume it).
        addTeardownBlock {
            let reset = app.buttons["bottomRow.reset"]
            if !reset.exists { app.swipeUp(); app.swipeUp() }
            if reset.exists, reset.isEnabled { reset.tap() }
        }
        let page = bottomRowKey("123", in: app)
        let ret = bottomRowKey("return", in: app)
        XCTAssertTrue(page.waitForExistence(timeout: 3))
        XCTAssertTrue(value(page).hasSuffix("1 of \(value(page).split(separator: " ").last ?? "")"), "123 starts first: \(value(page))")
        let start = page.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
        let end = ret.coordinate(withNormalizedOffset: CGVector(dx: 0.85, dy: 0.5)) // past return's centre
        // Only when nothing moved at all: on a heavily loaded Mac the app can see the synthesized finger move before
        // its 0.25s long-press timer fires, so the press is (correctly) not a reorder. A drag that does start always
        // lands where the finger lifts, so a wrong position is never retried away.
        for _ in 0..<3 where value(bottomRowKey("123", in: app)).hasSuffix(" 1 of \(value(page).split(separator: " ").last ?? "")") {
            start.press(forDuration: 0.8, thenDragTo: end, withVelocity: .slow, thenHoldForDuration: 0.3)
            Thread.sleep(forTimeInterval: 0.6)
        }
        let moved = value(bottomRowKey("123", in: app))
        let position = Int(moved.split(separator: " ").dropLast(2).last ?? "") ?? 1
        // Where it lands is where the synthesized finger lifted. On a loaded Mac XCTest's slow drag can lift short
        // of its target (seen in the app's own logs: the touch ends ~120pt early), so check that the key moved
        // right and that the move was saved, not that it reached the last slot.
        XCTAssertGreaterThan(position, 1, "123 moved right: \(moved)")
        attachScreenshot("bottom-row-dragged", app: app)
        // Saved, not just shown: relaunch and come back.
        app.terminate()
        app.launch()
        XCTAssertTrue(app.navigationBars[Self.appTitle].waitForExistence(timeout: 10))
        openPage("nav.layout", in: app)
        let link = app.buttons["nav.bottomRow"]
        scrollToElementIfNeeded(link, in: app)
        link.tap()
        XCTAssertTrue(bottomRowKey("123", in: app).waitForExistence(timeout: 4))
        XCTAssertEqual(value(bottomRowKey("123", in: app)), moved, "the dragged order was saved")
        let reset = app.buttons["bottomRow.reset"]
        scrollToElementIfNeeded(reset, in: app)
        reset.tap()
    }

    /// A styled toggle row surfaces as a switch or, depending on the OS, as a button.
    private func toggle(_ identifier: String, in app: XCUIApplication) -> XCUIElement {
        let asSwitch = app.switches[identifier]
        if asSwitch.waitForExistence(timeout: 2) { return asSwitch }
        return app.buttons[identifier]
    }

    private func choose(_ option: String, from menu: XCUIElement, in app: XCUIApplication) {
        menu.tap()
        let item = app.buttons[option].firstMatch
        XCTAssertTrue(item.waitForExistence(timeout: 3), "Menu must offer \(option)")
        item.tap()
        Thread.sleep(forTimeInterval: 0.8)
    }

    private func scrolledTo(_ element: XCUIElement, in app: XCUIApplication) -> Bool {
        scrollToElementIfNeeded(element, in: app)
        return element.exists
    }

    private func tapSwitch(_ toggle: XCUIElement) {
        // In SwiftUI Form, tapping the right side hits the actual UISwitch knob cleanly.
        toggle.coordinate(withNormalizedOffset: CGVector(dx: 0.92, dy: 0.5)).tap()
    }

    private func scrollToElementIfNeeded(_ element: XCUIElement, in app: XCUIApplication) {
        let list = app.collectionViews.firstMatch.exists ? app.collectionViews.firstMatch : app.tables.firstMatch
        var attempts = 0
        while (!element.exists || !element.isHittable) && attempts < 5 {
            // Unfolded iPhone Duo: Home is a sidebar next to the selected page, two scroll views side by side. A swipe
            // in the middle of the app only scrolls the page, so scroll each pane in turn until the element shows.
            let panes = list.exists ? [] : app.scrollViews.allElementsBoundByIndex.filter { $0.frame.width > 100 }
            if list.exists {
                list.swipeUp()
            } else if panes.count > 1 {
                for pane in panes where !(element.exists && element.isHittable) { pane.swipeUp() }
            } else {
                app.swipeUp()
            }
            attempts += 1
        }
    }
}

// MARK: - Parakeet onboarding walkthrough (real download, opt-in)

extension KeyboardEndToEndTests {
    /// Walks the onboarding speech model step through a real 464 MB Parakeet download and saves a screenshot of each
    /// state: Wi-Fi, cellular and low-space variants, "Use Apple for Now", the download running through the other
    /// steps, the app going to the background and being killed, the download finishing, Try It, Home and Settings.
    /// Opt-in, because it downloads: pass `TEST_RUNNER_AERE_SCREENSHOT_DIR=<folder>` to xcodebuild, on a simulator
    /// where the model isn't downloaded yet (a fresh install).
    func testParakeetOnboardingWalkthrough() throws {
        guard let folder = ProcessInfo.processInfo.environment["AERE_SCREENSHOT_DIR"] else {
            throw XCTSkip("set TEST_RUNNER_AERE_SCREENSHOT_DIR to walk through the Parakeet download")
        }
        let directory = URL(fileURLWithPath: folder, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let app = XCUIApplication()
        func snap(_ name: String) {
            let shot = XCUIScreen.main.screenshot()
            try? shot.pngRepresentation.write(to: directory.appendingPathComponent("\(name).png"))
            attachScreenshot(name, app: app)
        }
        func element(_ id: String) -> XCUIElement { app.descendants(matching: .any)[id] }

        // 1. First run: welcome, then the speech model step second.
        app.launchArguments = ["--reset-onboarding"]
        app.launch()
        XCTAssertTrue(element("onboarding.welcome").waitForExistence(timeout: 5))
        snap("01-welcome")
        app.buttons["onboarding.continue"].tap()
        XCTAssertTrue(element("onboarding.speechModel").waitForExistence(timeout: 5), "the speech model step comes second")
        sleep(1)
        snap("02-speech-model-wifi")
        app.terminate()

        // 2. The same step on cellular, and short of space.
        for (flag, name) in [("--simulate-cellular", "03-speech-model-cellular"),
                             ("--simulate-low-space", "04-speech-model-low-space")] {
            app.launchArguments = ["--onboarding-step", "5", flag]
            app.launch()
            XCTAssertTrue(element("onboarding.speechModel").waitForExistence(timeout: 5), name)
            sleep(1)
            snap(name)
            app.terminate()
        }

        // 3. "Use Apple for Now" goes on to the next step; Home then offers the download.
        app.launchArguments = ["--onboarding-step", "5"]
        app.launch()
        XCTAssertTrue(app.buttons["onboarding.useApple"].waitForExistence(timeout: 5))
        app.buttons["onboarding.useApple"].tap()
        XCTAssertTrue(element("onboarding.addKeyboard").waitForExistence(timeout: 5))
        app.terminate()
        app.launchArguments = ["--skip-onboarding"]
        app.launch()
        XCTAssertTrue(element("parakeet.status").waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["parakeet.download"].exists, "Home offers the download again")
        sleep(1)
        snap("05-home-using-apple-for-now")
        app.terminate()

        // 4. Download: it starts and onboarding carries on.
        app.launchArguments = ["--onboarding-step", "5"]
        app.launch()
        XCTAssertTrue(app.buttons["onboarding.continue"].waitForExistence(timeout: 5))
        app.buttons["onboarding.continue"].tap()
        XCTAssertTrue(element("onboarding.addKeyboard").waitForExistence(timeout: 5), "onboarding goes on")
        sleep(8)
        snap("06-add-keyboard-while-downloading")
        app.buttons["onboarding.back"].tap()
        XCTAssertTrue(element("onboarding.speechModel.progress").waitForExistence(timeout: 5), "progress on the step")
        sleep(2)
        snap("07-speech-model-downloading")

        // 5. The app goes to the background for 30 s; the download keeps going.
        XCUIDevice.shared.press(.home)
        sleep(30)
        app.activate()
        XCTAssertTrue(element("onboarding.speechModel").waitForExistence(timeout: 5))
        sleep(2)
        snap("08-back-from-background")

        // 6. The app is killed; the next launch picks up from the pieces already kept.
        app.terminate()
        sleep(3)
        app.launchArguments = ["--skip-onboarding"]
        app.launch()
        XCTAssertTrue(element("parakeet.status").waitForExistence(timeout: 5))
        sleep(4)
        snap("09-home-downloading-after-relaunch")
        app.terminate()

        // 7. Back on the step until the model is in (unless it already is: the step is then left out).
        app.launchArguments = ["--onboarding-step", "5"]
        app.launch()
        if element("onboarding.speechModel").waitForExistence(timeout: 5) {
            sleep(2)
            snap("10-speech-model-resumed")
            XCTAssertTrue(element("onboarding.speechModel.done").waitForExistence(timeout: 1200), "the download finishes")
            sleep(2)
            snap("11-speech-model-downloaded")
        }
        app.terminate()

        // 8. Try It, Home and Settings once it's in.
        captureParakeetStatusScreens(app: app, snap: snap)
    }

    /// Try It, Home and Settings › Dictation with the model downloaded. Opt-in like the walkthrough, which ends with it.
    func testParakeetStatusScreens() throws {
        guard let folder = ProcessInfo.processInfo.environment["AERE_SCREENSHOT_DIR"] else {
            throw XCTSkip("set TEST_RUNNER_AERE_SCREENSHOT_DIR to capture the Parakeet status screens")
        }
        let directory = URL(fileURLWithPath: folder, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let app = XCUIApplication()
        captureParakeetStatusScreens(app: app) { name in
            try? XCUIScreen.main.screenshot().pngRepresentation.write(to: directory.appendingPathComponent("\(name).png"))
            self.attachScreenshot(name, app: app)
        }
    }

    private func captureParakeetStatusScreens(app: XCUIApplication, snap: (String) -> Void) {
        func element(_ id: String) -> XCUIElement { app.descendants(matching: .any)[id] }
        app.launchArguments = ["--onboarding-step", "4"]
        app.launch()
        XCTAssertTrue(element("onboarding.tryIt").waitForExistence(timeout: 5))
        sleep(1)
        snap("12-try-it")
        app.terminate()
        app.launchArguments = ["--skip-onboarding"]
        app.launch()
        XCTAssertTrue(element("parakeet.status").waitForExistence(timeout: 5))
        sleep(1)
        snap("13-home-downloaded")
        app.terminate()
        app.launchArguments = ["--skip-onboarding", "--open-page", "dictation"]
        app.launch()
        XCTAssertTrue(element("parakeet.status").waitForExistence(timeout: 5))
        sleep(1)
        snap("14-settings-dictation")
        app.terminate()
    }
}

// MARK: - Parakeet in the simulator (opt-in tooling and checks)

extension KeyboardEndToEndTests {
    /// Device report: mid-dictation the capture stopped sending audio; the bar froze in "recording" with the mic on
    /// and the text was never inserted. Opt-in, `TEST_RUNNER_AERE_CAPTURE_STALL=1`, on a simulator with Full Access
    /// (`testZZEnableAereFullAccessHelper`) whose App Group has `diagnostics.injectAudioClip` (a WAV in the App Group)
    /// and `diagnostics.injectStallAfter` (seconds, shorter than the clip) set from the host. The injected audio stops
    /// arriving partway, as a stalled capture's does: within `CaptureWatch.giveUpAfter` the dictation must finish, the
    /// bar must come back with the "Mic stopped" notice, and ✓ must not be needed.
    func testLiveDictationWhoseCaptureStallsFinishesByItself() throws {
        guard ProcessInfo.processInfo.environment["AERE_CAPTURE_STALL"] != nil else {
            throw XCTSkip("set TEST_RUNNER_AERE_CAPTURE_STALL=1 (with the injected clip keys) to run the live stall check")
        }
        let app = XCUIApplication()
        app.launchArguments = ["--focus-test-field", "--skip-onboarding"]
        app.launch()
        let field = app.textViews["liveTestField"].exists ? app.textViews["liveTestField"] : app.textFields["liveTestField"]
        XCTAssertTrue(field.waitForExistence(timeout: 5))
        // The system's one-time "slide to type" sheet covers the keyboard on a fresh simulator.
        let intro = app.buttons["Continue"]
        if intro.waitForExistence(timeout: 2) { intro.tap() }
        requireAereKeyboard(in: app)
        Thread.sleep(forTimeInterval: 1.5)
        attachScreenshot("keyboard", app: app)

        let mic = app.descendants(matching: .any)["keyboard.dictation"]
        if mic.waitForExistence(timeout: 2) {
            mic.tap()
        } else {
            // The bar's trailing mic: the keyboard's top strip, at the right edge.
            let barY = (ProcessInfo.processInfo.environment["AERE_MIC_Y"]).flatMap(Double.init) ?? 0.655
            app.coordinate(withNormalizedOffset: CGVector(dx: 0.93, dy: barY)).tap()
        }
        Thread.sleep(forTimeInterval: 2)
        attachScreenshot("recording", app: app)
        // The simulator has no Apple speech model, so what was heard may be nothing: then the bar says the microphone
        // stopped instead of inserting. Either way it must leave "recording" by itself.
        let stopped = app.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS[c] %@", "stopped")).firstMatch
        let deadline = Date().addingTimeInterval(25)
        func inserted() -> Bool {
            // A dictated sentence, not a stray key tap.
            let value = (field.value as? String) ?? ""
            return value != "Type something..." && value.split(separator: " ").count >= 3
        }
        while Date() < deadline, !inserted(), !stopped.exists {
            Thread.sleep(forTimeInterval: 0.5)
        }
        Thread.sleep(forTimeInterval: 1)
        attachScreenshot("finished", app: app)
        XCTAssertTrue(inserted() || stopped.exists, "the stalled dictation finished by itself (inserted, or 'microphone stopped')")
        app.terminate()
    }

    /// Tooling, not a check: turns on Full Access for the Aere keyboard in the simulator's Settings, so the keyboard
    /// can read the App Group and load Parakeet. Opt-in: `TEST_RUNNER_AERE_ENABLE_FULL_ACCESS=1`.
    func testZZEnableAereFullAccessHelper() throws {
        guard ProcessInfo.processInfo.environment["AERE_ENABLE_FULL_ACCESS"] != nil else {
            throw XCTSkip("set TEST_RUNNER_AERE_ENABLE_FULL_ACCESS=1 to turn on Full Access in the simulator")
        }
        let settings = XCUIApplication(bundleIdentifier: "com.apple.Preferences")
        settings.terminate()
        settings.launch()
        func open(_ label: String) {
            let cell = settings.cells.containing(NSPredicate(format: "label BEGINSWITH %@", label)).firstMatch
            let button = settings.buttons.containing(NSPredicate(format: "label BEGINSWITH %@", label)).firstMatch
            let target = cell.waitForExistence(timeout: 3) ? cell : button
            for _ in 0..<6 where !target.isHittable { settings.swipeUp() }
            XCTAssertTrue(target.waitForExistence(timeout: 3), "\(label) in Settings")
            target.tap()
        }
        open("General")
        open("Keyboard")
        open("Keyboards")
        if !settings.cells.containing(NSPredicate(format: "label BEGINSWITH %@", "Aere")).firstMatch.waitForExistence(timeout: 2) {
            // Not added yet (or added by `defaults write` that Settings hasn't read): add it here.
            // The test run has just (re)installed the app, and iOS lists its keyboard only once it has registered
            // the extension again: reopen the list until Aere is in it. The list is a sheet: never swipe down on it
            // (that dismisses it); tapping the cell scrolls it into view.
            let aere = settings.cells.containing(NSPredicate(format: "label CONTAINS %@", "Aere")).firstMatch
            for attempt in 0..<5 where !aere.exists {
                if attempt > 0 {
                    settings.buttons["Cancel"].firstMatch.tap()
                    sleep(5)
                }
                open("Add New Keyboard")
                _ = aere.waitForExistence(timeout: 3)
            }
            XCTAssertTrue(aere.exists, "Aere in Add New Keyboard")
            aere.tap()
            sleep(2)
        }
        open("Aere")
        let toggle = settings.switches["Allow Full Access"]
        XCTAssertTrue(toggle.waitForExistence(timeout: 5), "Allow Full Access")
        if (toggle.value as? String) != "1" {
            toggle.switches.firstMatch.exists ? toggle.switches.firstMatch.tap() : toggle.tap()
            let allow = settings.alerts.buttons["Allow"]
            if allow.waitForExistence(timeout: 3) { allow.tap() }
        }
        sleep(1)
        XCTAssertEqual(toggle.value as? String, "1", "Full Access is on")
        attachScreenshot("full-access", app: settings)
        settings.terminate()
    }

    /// Makes Aere the active keyboard (scripts/prepare-sim.sh): adding a keyboard in Settings doesn't switch to it, and
    /// `defaults write -g AppleKeyboards` isn't read back reliably. Taps Apple's "Next keyboard" key in the Try It
    /// field until the app sees Aere (`tryIt.keyboardActive`). Opt-in: `TEST_RUNNER_AERE_SELECT_KEYBOARD=1`.
    func testZZSelectAereKeyboardHelper() throws {
        guard ProcessInfo.processInfo.environment["AERE_SELECT_KEYBOARD"] != nil else {
            throw XCTSkip("set TEST_RUNNER_AERE_SELECT_KEYBOARD=1 to make Aere the active keyboard in the simulator")
        }
        let app = XCUIApplication()
        app.launchArguments = ["--focus-test-field"]
        app.launch()
        XCTAssertTrue(app.navigationBars[Self.appTitle].waitForExistence(timeout: 10))
        let springboard = XCUIApplication(bundleIdentifier: "com.apple.springboard")
        let active = app.descendants(matching: .any)["tryIt.keyboardActive"]
        for _ in 0..<8 where !active.waitForExistence(timeout: 2) {
            // Apple's keyboard first shows a one-time slide-to-type card.
            for target in [app, springboard] where target.buttons["Continue"].exists { target.buttons["Continue"].tap() }
            if let next = [app.buttons["Next keyboard"], springboard.buttons["Next keyboard"]].first(where: { $0.exists }) {
                next.tap()
            } else {
                // Face ID iPhones draw the globe in the chin, which isn't always an accessibility element.
                app.coordinate(withNormalizedOffset: CGVector(dx: 0, dy: 1)).withOffset(CGVector(dx: 43, dy: -37)).tap()
            }
            sleep(1)
        }
        XCTAssertTrue(active.exists, "Aere is the active keyboard")
        attachScreenshot("aere-active", app: app)
    }

    /// The person swipes Aere away in the app switcher halfway through the Parakeet download (iOS cancels a force-quit
    /// app's background transfers, unlike `simctl terminate`), opens it again later, and the download finishes from
    /// the pieces already kept. Opt-in, because it downloads: `TEST_RUNNER_AERE_PARAKEET_FORCE_QUIT=1` on a fresh
    /// install, with the App Group's `diagnostics.parakeetModelBaseURL` pointing at a throttled local copy of the
    /// model (or unset, for Hugging Face). `TEST_RUNNER_AERE_RELAUNCH_DELAY=<seconds>` waits that long before
    /// reopening. What iOS did with the transfers is checked from the outside (the server's log); this checks what the
    /// person sees: the download picks up and ends checked.
    func testParakeetDownloadResumesAfterForceQuitInAppSwitcher() throws {
        let environment = ProcessInfo.processInfo.environment
        guard environment["AERE_PARAKEET_FORCE_QUIT"] != nil else {
            throw XCTSkip("set TEST_RUNNER_AERE_PARAKEET_FORCE_QUIT=1 to force-quit a Parakeet download")
        }
        let app = XCUIApplication()
        func element(_ id: String) -> XCUIElement { app.descendants(matching: .any)[id] }
        app.launchArguments = ["--onboarding-step", "5"]
        app.launch()
        XCTAssertTrue(app.buttons["onboarding.continue"].waitForExistence(timeout: 5))
        app.buttons["onboarding.continue"].tap() // Download
        XCTAssertTrue(element("onboarding.addKeyboard").waitForExistence(timeout: 5))
        app.buttons["onboarding.back"].tap()
        let progress = element("onboarding.speechModel.progress")
        XCTAssertTrue(progress.waitForExistence(timeout: 10), "the download runs")
        sleep(UInt32(environment["AERE_FORCE_QUIT_AFTER"].flatMap(UInt32.init) ?? 20))
        attachScreenshot("before-force-quit", app: app)

        forceQuitFromAppSwitcher(app)
        XCTAssertTrue(app.wait(for: .notRunning, timeout: 10), "swiped away in the app switcher")
        // `TEST_RUNNER_AERE_STOP_AFTER_FORCE_QUIT=1`: leave it there (to reboot the simulator, wait, and reopen by hand).
        if environment["AERE_STOP_AFTER_FORCE_QUIT"] != nil { return }

        sleep(UInt32(environment["AERE_RELAUNCH_DELAY"].flatMap(UInt32.init) ?? 5))
        app.launchArguments = ["--onboarding-step", "5"]
        app.launch()
        let done = element("onboarding.speechModel.done")
        if element("onboarding.speechModel").waitForExistence(timeout: 5) {
            attachScreenshot("after-relaunch", app: app)
            XCTAssertTrue(done.waitForExistence(timeout: 900), "the download finishes after the relaunch")
        }
        attachScreenshot("finished", app: app)
        app.terminate()
    }

    /// A Wi-Fi-only download when the iPhone moves to cellular: Home says "Waiting for Wi-Fi" with "Use Cellular", and
    /// "Use Cellular" carries on. Opt-in, because it downloads: `TEST_RUNNER_AERE_PARAKEET_NETWORK=1`, on a fresh
    /// install whose App Group has the Wi-Fi consent and (to make the move) gets `diagnostics.simulatedNetwork =
    /// cellular` from the host while this waits (the simulator's network can't be made expensive; see
    /// docs/research/parakeet-in-keyboard.md).
    func testParakeetWaitsForWiFiOnCellularAndUseCellularCarriesOn() throws {
        guard ProcessInfo.processInfo.environment["AERE_PARAKEET_NETWORK"] != nil else {
            throw XCTSkip("set TEST_RUNNER_AERE_PARAKEET_NETWORK=1 to walk the download through a network change")
        }
        let app = XCUIApplication()
        app.launchArguments = ["--skip-onboarding"]
        app.launch()
        let status = app.descendants(matching: .any)["parakeet.status"]
        XCTAssertTrue(status.waitForExistence(timeout: 10))
        func text(_ label: String) -> XCUIElement {
            status.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS %@", label)).firstMatch
        }
        XCTAssertTrue(text("Waiting for Wi-Fi").waitForExistence(timeout: 180), "the host moves the network to cellular")
        attachScreenshot("waiting-for-wifi", app: app)
        let useCellular = app.buttons["parakeet.downloadNow"]
        XCTAssertTrue(useCellular.exists, "Use Cellular")
        useCellular.tap()
        XCTAssertTrue(text("%").waitForExistence(timeout: 10), "downloading again, on cellular")
        XCTAssertFalse(text("Waiting for Wi-Fi").exists)
        attachScreenshot("on-cellular", app: app)
        XCTAssertTrue(text("Downloaded").waitForExistence(timeout: 900) || text("Ready").exists, "the download finishes")
        app.terminate()
    }

    /// Opens the app switcher with the home-indicator gesture and flicks the frontmost card (the app) away.
    func forceQuitFromAppSwitcher(_ app: XCUIApplication) {
        let springboard = XCUIApplication(bundleIdentifier: "com.apple.springboard")
        let bottom = springboard.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.998))
        let middle = springboard.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.6))
        bottom.press(forDuration: 0.05, thenDragTo: middle, withVelocity: .slow, thenHoldForDuration: 1.5)
        sleep(2)
        attachScreenshot("app-switcher", app: springboard)
        let card = springboard.descendants(matching: .any).matching(NSPredicate(format: "label == %@", "Aere")).firstMatch
        let start = card.exists && card.frame.height > 200
            ? card.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
            : springboard.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
        let top = springboard.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.02))
        start.press(forDuration: 0.05, thenDragTo: top, withVelocity: .fast, thenHoldForDuration: 0)
        sleep(2)
        attachScreenshot("after-swipe", app: springboard)
    }
}
