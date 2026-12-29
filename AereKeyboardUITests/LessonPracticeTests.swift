import XCTest
#if canImport(FoundationModels)
import FoundationModels
#endif

/// The "Try it" lessons end to end with the live Aere keyboard: typing lessons (swipe, trackpad) and the dictation
/// lessons with the scripted dictation (`--lesson-scripted-dictation`: 🎤 "hears" the lesson's sentence and ✓ sends it
/// through the keyboard's real final-text path). Key positions come from the keyboard itself (`KeyboardFrames`), so
/// this runs on the iPhone and the iPhone Duo, closed and unfolded (`TEST_RUNNER_DUO_POSTURE`).
/// `TEST_RUNNER_AERE_LESSON_SHOTS=<folder>` also saves the screenshots there (demo material).
final class LessonPracticeTests: XCTestCase {
    private var app: XCUIApplication!
    /// The field's text when the last `waitForSuccess` saw the lesson work.
    private var succeededText = ""

    override func setUpWithError() throws {
        continueAfterFailure = false
        DuoPosture.applyRequested()
        app = XCUIApplication()
    }

    override func tearDown() {
        app?.terminate()
        super.tearDown()
    }

    // MARK: Helpers

    private func element(_ id: String) -> XCUIElement { app.descendants(matching: .any)[id] }

    private var field: XCUIElement {
        app.textViews["lesson.field"].exists ? app.textViews["lesson.field"] : app.textFields["lesson.field"]
    }

    private var fieldText: String {
        let value = (field.value as? String) ?? ""
        return value == "Your words land here…" ? "" : value
    }

    private func launch(_ arguments: [String]) {
        app.launchArguments = arguments
        app.launch()
    }

    /// Waits for the Aere keyboard's keys under the lesson field.
    private func requireKeyboard(file: StaticString = #filePath, line: UInt = #line) {
        // The system's one-time "slide to type" sheet covers the keyboard on a fresh simulator.
        let intro = app.buttons["Continue"]
        if intro.waitForExistence(timeout: 1.5) { intro.tap() }
        let q = app.descendants(matching: .any)["keyboard.key.q"]
        // The first launch after an install can be slow to bring the keyboard up: focus the field again.
        if !q.waitForExistence(timeout: 8), field.exists { field.tap() }
        XCTAssertTrue(q.waitForExistence(timeout: 8),
                      "The Aere keyboard must be up under the lesson field (scripts/prepare-sim.sh)", file: file, line: line)
        Thread.sleep(forTimeInterval: 0.8)
    }

    private func frames(file: StaticString = #filePath, line: UInt = #line) -> KeyboardFrames {
        guard let frames = KeyboardFrames.read(app) else {
            XCTFail("keyboard frames", file: file, line: line)
            return KeyboardFrames(view: .zero, elements: [:])
        }
        return frames
    }

    private func point(_ p: CGPoint) -> XCUICoordinate {
        app.windows.firstMatch.coordinate(withNormalizedOffset: .zero).withOffset(CGVector(dx: p.x, dy: p.y))
    }

    private func center(_ rect: CGRect) -> CGPoint { CGPoint(x: rect.midX, y: rect.midY) }

    private func words(_ text: String) -> [String] {
        text.lowercased().split { !($0.isLetter || $0.isNumber || $0 == "'") }.map(String.init)
    }

    private func tapKey(_ name: String) {
        guard let key = frames().key(name) else { return XCTFail("key \(name)") }
        point(center(key)).tap()
        Thread.sleep(forTimeInterval: 0.25)
    }

    /// The lesson worked: the celebration shows (or the next lesson already came).
    @discardableResult
    private func waitForSuccess(of id: String, next: String?, timeout: TimeInterval = 8,
                                file: StaticString = #filePath, line: UInt = #line) -> Bool {
        let success = element("lesson.success")
        let nextCard = next.map { element("lesson.card.\($0)") }
        let deadline = Date().addingTimeInterval(timeout)
        succeededText = ""
        while Date() < deadline {
            // Read first: once the next lesson comes, the field starts over.
            let text = fieldText
            if success.exists {
                succeededText = text.isEmpty ? fieldText : text
                return true
            }
            if nextCard?.exists == true { return true }
            if !text.isEmpty { succeededText = text }
            Thread.sleep(forTimeInterval: 0.15)
        }
        shot("\(id)-no-success")
        XCTFail("\(id): the lesson didn't notice it worked (field: \(fieldText.debugDescription))", file: file, line: line)
        return false
    }

    /// Text checks on what the field held when the lesson worked. The app's own check already passed; if the next
    /// lesson came (and reset the field) before the test could read it, that's noted instead of failing.
    private func checkCapturedText(_ id: String, _ checks: (String) -> Void) {
        guard !succeededText.isEmpty else {
            add(XCTAttachment(string: "\(id): the next lesson came before the field was read; the lesson's own check passed"))
            return
        }
        checks(succeededText)
    }

    private func waitForCard(_ id: String, file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertTrue(element("lesson.card.\(id)").waitForExistence(timeout: 6), "lesson card \(id)", file: file, line: line)
        Thread.sleep(forTimeInterval: 0.7) // the redraw transition
    }

    /// 🎤 … ✓ with the scripted dictation (voice's synthetic speech: a word every 0.32 s after 0.45 s). `words` is how
    /// many words this dictation hears; `confirm: false` leaves it running (a command ends it by itself).
    private func dictate(_ id: String, words: Int = 9, confirm: Bool = true) {
        guard let mic = frames().elements["keyboard.dictation"] else { return XCTFail("\(id): the bar's 🎤") }
        point(center(mic)).tap()
        Thread.sleep(forTimeInterval: 0.45 + Double(words) * 0.32 + 0.9)
        shot("\(id)-recording")
        guard confirm else { return }
        // Frames from the keyboard's own snapshot (an element's resolved frame is off on the Duo's inset keyboard).
        if let confirm = frames().elements["keyboard.dictation.confirm"] {
            point(center(confirm)).tap()
        } else {
            // ✓ sits where 🎤 was, at the bar's trailing edge.
            point(center(mic)).tap()
        }
    }

    /// Waits for the bar to be back to 🎤 (the dictation finished).
    private func waitForIdleBar(timeout: TimeInterval = 10) {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if KeyboardFrames.read(app)?.elements["keyboard.dictation"] != nil { break }
            Thread.sleep(forTimeInterval: 0.3)
        }
        Thread.sleep(forTimeInterval: 0.8)
    }

    /// Taps a keyboard element by identifier, located through `KeyboardFrames`.
    private func tapKeyboardElement(_ id: String, file: StaticString = #filePath, line: UInt = #line) {
        guard let rect = frames().elements[id] else { return XCTFail("\(id) in the keyboard", file: file, line: line) }
        point(center(rect)).tap()
    }

    private func shot(_ name: String) {
        let screenshot = XCUIScreen.main.screenshot()
        let configuration = KeyboardTestConfiguration.current.rawValue
        let attachment = XCTAttachment(screenshot: screenshot)
        attachment.name = "\(configuration)-lesson-\(name)"
        attachment.lifetime = .keepAlways
        add(attachment)
        if let dir = ProcessInfo.processInfo.environment["AERE_LESSON_SHOTS"] {
            try? FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
            try? screenshot.pngRepresentation.write(to: URL(fileURLWithPath: dir).appendingPathComponent("\(configuration)-\(name).png"))
        }
    }

    // MARK: Typing lessons

    /// Slide to type, then the space-bar trackpad up to the top line, with the live keyboard. Both lessons notice it
    /// worked from the keyboard's events (swipe.typed, trackpad.vertical) and the field's text.
    func testTypingLessonsEndToEnd() throws {
        launch(["--open-lesson", "swipe", "--reset-lessons"])
        waitForCard("swipe")
        requireKeyboard()
        shot("swipe-card")

        // A slide from t to o: any swiped word counts.
        let keys = frames()
        guard let t = keys.key("t"), let o = keys.key("o") else { return XCTFail("t and o keys") }
        point(center(t)).press(forDuration: 0.05, thenDragTo: point(center(o)), withVelocity: 300, thenHoldForDuration: 0.05)
        XCTAssertTrue(waitForSuccess(of: "swipe", next: "trackpad"))
        shot("swipe-success")
        XCTAssertFalse(succeededText.isEmpty, "the swiped word is in the field")

        waitForCard("trackpad")
        XCTAssertEqual(fieldText, "Buy milk\nCall Sam\nBook flights", "the trackpad lesson starts with three lines")
        shot("trackpad-card")
        // Hold space until it turns into a trackpad, slide up past two lines, lift, then type on the top line.
        guard let space = frames().key("space") else { return XCTFail("space") }
        let start = point(center(space))
        start.press(forDuration: 0.8, thenDragTo: start.withOffset(CGVector(dx: 0, dy: -70)),
                    withVelocity: .slow, thenHoldForDuration: 0.3)
        Thread.sleep(forTimeInterval: 0.5)
        tapKey("x")
        XCTAssertTrue(waitForSuccess(of: "trackpad", next: "liveWords"))
        shot("trackpad-success")
        let lines = succeededText.components(separatedBy: "\n")
        XCTAssertEqual(lines.count, 3, "still three lines: \(succeededText.debugDescription)")
        XCTAssertNotEqual(lines.first, "Buy milk", "typed on the top line: \(succeededText.debugDescription)")

        // Close goes back to Home (the last lesson's Done is covered by LessonSessionTests).
        app.buttons["lesson.close"].tap()
        XCTAssertTrue(app.navigationBars[KeyboardEndToEndTests.appTitle].waitForExistence(timeout: 5), "back on Home")
    }

    // MARK: Dictation lessons

    /// Change of mind, spoken symbols, Undo Cleanup and a cleanup style, each dictated with the live keyboard: the
    /// scripted transcript (as Parakeet writes it, or Apple's speech) goes through spoken symbols and the rule-based
    /// cleanup the keyboard falls back to, and each lesson notices its own result.
    func testDictationLessonsEndToEnd() throws {
        launch(["--open-lesson", "changeOfMind", "--lesson-scripted-dictation", "--reset-lessons"])
        waitForCard("changeOfMind")
        requireKeyboard()
        shot("changeOfMind-card")

        dictate("changeOfMind")
        XCTAssertTrue(waitForSuccess(of: "changeOfMind", next: "spokenSymbols"))
        shot("changeOfMind-success")
        checkCapturedText("changeOfMind") { text in
            let said = words(text)
            XCTAssertTrue(said.contains("6") || said.contains("six"), text)
            XCTAssertFalse(said.contains("5") || said.contains("five"), "only the 6 made it in: \(text)")
        }

        waitForCard("spokenSymbols")
        dictate("spokenSymbols")
        XCTAssertTrue(waitForSuccess(of: "spokenSymbols", next: "undoCleanup"))
        shot("spokenSymbols-success")
        checkCapturedText("spokenSymbols") { text in XCTAssertTrue(text.contains("?") && text.contains("😂"), text) }

        waitForCard("undoCleanup")
        dictate("undoCleanup")
        let undo = element("keyboard.dictation.undoCleanup")
        XCTAssertTrue(undo.waitForExistence(timeout: 8), "the bar offers Undo Cleanup")
        shot("undoCleanup-offered")
        XCTAssertEqual(element("lesson.success").exists, false, "not done before the undo")
        tapKeyboardElement("keyboard.dictation.undoCleanup")
        XCTAssertTrue(waitForSuccess(of: "undoCleanup", next: "cleanupStyle"))
        shot("undoCleanup-success")

        waitForCard("cleanupStyle")
        let casual = element("lesson.style.casual")
        XCTAssertTrue(casual.waitForExistence(timeout: 3))
        // Put the default style back even when a check below fails: the App Group is simulator-wide, and the dictation
        // tests after this one expect capitals and periods.
        addTeardownBlock { [self] in
            app.terminate()
            launch(["--skip-onboarding", "--open-page", "cleanup"])
            let removeFillers = app.buttons["picker.cleanupStyle.removeFillers"]
            for _ in 0..<5 where !removeFillers.isHittable { app.swipeUp() }
            XCTAssertTrue(removeFillers.exists, "the default cleanup style comes back")
            if removeFillers.exists { removeFillers.tap() }
        }
        casual.tap()
        Thread.sleep(forTimeInterval: 0.5)
        shot("cleanupStyle-card")
        dictate("cleanupStyle")
        XCTAssertTrue(waitForSuccess(of: "cleanupStyle", next: "swipe"))
        shot("cleanupStyle-success")
        checkCapturedText("cleanupStyle") { text in
            let rest = String(text.dropFirst())
            XCTAssertEqual(rest, rest.lowercased(), "Casual: lower case (the field's first letter is capitalized)")
            XCTAssertFalse(text.contains("."), "Casual: no periods")
        }
    }

    /// The first dictation lesson, the plain one.
    func testSayASentenceLesson() throws {
        launch(["--open-lesson", "dictate", "--lesson-scripted-dictation", "--reset-lessons"])
        waitForCard("dictate")
        requireKeyboard()
        dictate("dictate")
        XCTAssertTrue(waitForSuccess(of: "dictate", next: "changeOfMind"))
        shot("dictate-success")
        XCTAssertTrue(words(succeededText).contains("sam"), succeededText)
    }

    // MARK: Where the lessons live

    /// Onboarding ends with the lessons (Try It › Continue), Skip All lands on Home, and Help › Learn Aere replays one.
    func testOnboardingEndsWithLessonsAndLearnReplaysThem() throws {
        launch(["--onboarding-step", "4", "--reset-lessons"])
        XCTAssertTrue(element("onboarding.tryIt").waitForExistence(timeout: 5))
        app.buttons["onboarding.continue"].tap()
        XCTAssertTrue(element("lesson.field").waitForExistence(timeout: 5), "the lessons are the last step")
        XCTAssertTrue(element("lesson.intro").exists)
        shot("onboarding-practice")
        app.buttons["lesson.finishLater"].tap()
        XCTAssertTrue(app.navigationBars[KeyboardEndToEndTests.appTitle].waitForExistence(timeout: 5), "Skip All lands on Home")
        XCTAssertFalse(element("home.whatsNew").exists, "lessons offered in onboarding aren't offered again")
        app.terminate()

        launch(["--skip-onboarding", "--open-page", "learn"])
        let row = element("learn.lesson.swipe")
        XCTAssertTrue(row.waitForExistence(timeout: 5), "Learn lists the lessons")
        shot("learn-page")
        row.tap()
        waitForCard("swipe")
        XCTAssertFalse(element("lesson.card.trackpad").exists)
        app.buttons["lesson.close"].tap()
        XCTAssertTrue(row.waitForExistence(timeout: 5), "Close goes back to Learn")
    }

    /// After an update (lessons never seen), Home offers them under What's New; Later puts it away.
    func testWhatsNewOffersLessonsAfterAnUpdate() throws {
        launch(["--skip-onboarding", "--reset-lessons"])
        let whatsNew = element("home.whatsNew")
        for _ in 0..<4 where !whatsNew.exists { app.swipeUp() }
        XCTAssertTrue(whatsNew.waitForExistence(timeout: 5), "What's New on Home")
        shot("whats-new")
        app.buttons["whatsNew.try"].tap()
        waitForCard("dictate")
        app.buttons["lesson.close"].tap()
        XCTAssertTrue(app.navigationBars[KeyboardEndToEndTests.appTitle].waitForExistence(timeout: 5))
        XCTAssertFalse(whatsNew.waitForExistence(timeout: 1), "seen: not offered again")
    }

    /// Tooling, not a check: each lesson's Show Me illustration (pending ones too), saved to
    /// `TEST_RUNNER_AERE_LESSON_SHOTS`. Opt-in.
    func testZZShowMeScreenshotsHelper() throws {
        guard ProcessInfo.processInfo.environment["AERE_LESSON_SHOTS"] != nil else {
            throw XCTSkip("set TEST_RUNNER_AERE_LESSON_SHOTS=<folder> to save the Show Me screenshots")
        }
        let ids = ["dictate", "changeOfMind", "spokenSymbols", "undoCleanup", "cleanupStyle", "swipe", "trackpad",
                   "voiceCommands", "clipboardChip", "fixIt", "deleteSwipe"]
        for id in ids {
            launch(["--open-lesson", id, "--show-pending-lessons", "--lesson-scripted-dictation"])
            waitForCard(id)
            let showMe = app.buttons["lesson.showMe"]
            XCTAssertTrue(showMe.waitForExistence(timeout: 3), id)
            showMe.tap()
            Thread.sleep(forTimeInterval: 2.4)
            shot("showme-\(id)")
            app.terminate()
        }
    }

    /// Without Full Access the dictation lessons explain what's missing (Learn) or are left out with a note (first run).
    func testWithoutFullAccessDictationLessonsExplainOrStepAside() throws {
        launch(["--onboarding-step", "6", "--lesson-no-dictation", "--reset-lessons"])
        XCTAssertTrue(element("lesson.notice.dictation").waitForExistence(timeout: 5), "the note says why")
        // Dictation and ✨ Fix (Full Access) step aside: first run starts with the slide-to-delete lesson.
        waitForCard("deleteSwipe")
        shot("no-full-access-first-run")
        app.terminate()

        launch(["--open-lesson", "dictate", "--lesson-no-dictation"])
        waitForCard("dictate")
        XCTAssertTrue(element("lesson.unmet").exists, "the card explains Full Access")
        shot("no-full-access-learn")
        app.terminate()

        launch(["--open-lesson", "pasteLast", "--lesson-no-dictation"])
        waitForCard("pasteLast")
        XCTAssertTrue(element("lesson.unmet").exists, "Last Dictation explains Full Access")
    }

    /// First run's two voice highlights through voice's real live path: dictate a line, then "delete that" on its own
    /// (a voice command); then dictate "see you on Saturday…" and "change Saturday to Sunday" (edit by voice).
    func testVoiceCommandAndEditByVoiceLessons() throws {
        launch(["--open-lesson", "voiceCommands", "--lesson-scripted-dictation", "--reset-lessons"])
        waitForCard("voiceCommands")
        requireKeyboard()
        dictate("voiceCommands-line", words: 4)
        waitForIdleBar()
        XCTAssertTrue(fieldText.lowercased().contains("eggs"), "the line was dictated: \(fieldText)")
        dictate("voiceCommands-delete", words: 2, confirm: false)
        // "delete that" runs at the pause after it, by itself; ✓ if this simulator didn't hear the pause.
        let success = element("lesson.success"), next = element("lesson.card.editByVoice")
        let deadline = Date().addingTimeInterval(6)
        while Date() < deadline && !success.exists && !next.exists { Thread.sleep(forTimeInterval: 0.2) }
        if !success.exists && !next.exists, let confirm = frames().elements["keyboard.dictation.confirm"] {
            point(center(confirm)).tap()
        }
        XCTAssertTrue(waitForSuccess(of: "voiceCommands", next: "editByVoice"))
        shot("voiceCommands-success")

        waitForCard("editByVoice")
        waitForIdleBar()
        dictate("editByVoice-line", words: 7)
        waitForIdleBar()
        XCTAssertTrue(fieldText.contains("Saturday"), "first dictation: \(fieldText)")
        dictate("editByVoice-change", words: 4)
        XCTAssertTrue(waitForSuccess(of: "editByVoice", next: "myWords", timeout: 12))
        shot("editByVoice-success")
        XCTAssertTrue(succeededText.contains("Sunday") && !succeededText.contains("Saturday"), succeededText)
    }

    /// "Fix it" as the lesson says, with the live keyboard: type a period after "i has went to the store yesterday",
    /// ✨ Fix shows (a grammar slip with no spelling error), and a tap fixes it with Apple Intelligence. Needs Apple
    /// Intelligence on this Mac (the simulator uses the Mac's model).
    func testFixItLessonEndToEnd() throws {
        #if canImport(FoundationModels)
        guard #available(iOS 26.0, *), case .available = SystemLanguageModel.default.availability else {
            throw XCTSkip("Apple Intelligence isn't available on this Mac")
        }
        #endif
        launch(["--open-lesson", "fixIt", "--reset-lessons"])
        waitForCard("fixIt")
        requireKeyboard()
        XCTAssertEqual(fieldText, "i has went to the store yesterday")
        tapKey("pageToggle") // 123
        tapNumbersPageKey(".")
        Thread.sleep(forTimeInterval: 0.3)
        if !app.descendants(matching: .any)["keyboard.key.q"].exists { tapNumbersPageKey("pageToggle") } // ABC again
        shot("fixIt-period")
        let slot0 = app.descendants(matching: .any)["keyboard.suggestion.0"]
        let deadline = Date().addingTimeInterval(6)
        while !(slot0.exists && slot0.label == "Fix"), Date() < deadline { Thread.sleep(forTimeInterval: 0.3) }
        guard slot0.exists, slot0.label == "Fix" else {
            shot("fixIt-no-chip")
            return XCTFail("✨ Fix after the lesson's sentence (bar: \(slot0.exists ? slot0.label : "none"))")
        }
        shot("fixIt-chip")
        tapKeyboardElement("keyboard.suggestion.0")
        guard waitForSuccess(of: "fixIt", next: "scanPhoto", timeout: 14) else { return }
        // The lesson hears the keyboard's event, which can land before the field's text updates: read it again.
        let card = element("lesson.card.fixIt")
        let settle = Date().addingTimeInterval(3)
        while card.exists, fieldText.contains("has went"), Date() < settle { Thread.sleep(forTimeInterval: 0.2) }
        shot("fixIt-success")
        if card.exists {
            XCTAssertFalse(fieldText.contains("has went"), "fixed: \(fieldText)")
        } else {
            add(XCTAttachment(string: "fixIt: the next lesson came before the fixed text was read; the lesson's own check passed"))
        }
    }

    /// Taps a key on the 123 page, where `KeyboardFrames` (anchored on the q key) can't read: the snapshot's frames
    /// are in the extension's own coordinates, so they are shifted by where the 1 key really is on screen.
    private func tapNumbersPageKey(_ name: String, file: StaticString = #filePath, line: UInt = #line) {
        let one = app.descendants(matching: .any)["keyboard.key.1"]
        XCTAssertTrue(one.waitForExistence(timeout: 3), "the 123 page", file: file, line: line)
        var local: [String: CGRect] = [:]
        func walk(_ node: XCUIElementSnapshot) {
            if node.identifier.hasPrefix("keyboard.key.") { local[node.identifier] = node.frame }
            node.children.forEach(walk)
        }
        if let root = try? app.snapshot() { walk(root) }
        guard let localOne = local["keyboard.key.1"], let key = local["keyboard.key.\(name)"] else {
            return XCTFail("key \(name) on the 123 page", file: file, line: line)
        }
        let dx = one.frame.minX - localOne.minX, dy = one.frame.minY - localOne.minY
        point(center(key.offsetBy(dx: dx, dy: dy))).tap()
        Thread.sleep(forTimeInterval: 0.25)
    }

    // MARK: Hex parity (release 3)

    /// After an update from release 2, What's New offers the Hex parity lessons (all of them: none is a first-run
    /// highlight), starting with typing languages.
    func testWhatsNewAfterReleaseTwoOffersTheHexParityLessons() throws {
        launch(["--skip-onboarding", "--reset-lessons", "--lessons-seen-release", "2"])
        let whatsNew = element("home.whatsNew")
        let tryThem = app.buttons["whatsNew.try"]
        for _ in 0..<4 where !tryThem.isHittable { app.swipeUp() }
        XCTAssertTrue(whatsNew.waitForExistence(timeout: 5), "What's New on Home")
        Thread.sleep(forTimeInterval: 0.6)
        let summary = whatsNew.staticTexts.allElementsBoundByIndex.map(\.label).joined(separator: " | ")
        XCTAssertTrue(summary.contains("Type in two languages"), summary)
        XCTAssertFalse(summary.contains("Fix it by voice"), "release 2 was seen: \(summary)")
        shot("whats-new-release3")
        tryThem.tap()
        waitForCard("languages")
        shot("languages-card")
        app.buttons["lesson.close"].tap()
        XCTAssertFalse(whatsNew.waitForExistence(timeout: 1), "seen: not offered again")
    }

    /// "It reads your text": the starter text names Vercel, the scripted dictation hears "vercel", and the keyboard
    /// spells it the field's way (`FieldVocabulary`).
    func testFieldWordsLessonEndToEnd() throws {
        launch(["--open-lesson", "fieldWords", "--lesson-scripted-dictation", "--reset-lessons"])
        waitForCard("fieldWords")
        requireKeyboard()
        XCTAssertEqual(fieldText, "We deploy on Vercel.")
        shot("fieldWords-card")
        dictate("fieldWords", words: 4)
        XCTAssertTrue(waitForSuccess(of: "fieldWords", next: "emojiMeaning", timeout: 10))
        shot("fieldWords-success")
        checkCapturedText("fieldWords") { text in
            XCTAssertEqual(text.components(separatedBy: "Vercel").count - 1, 2, text)
        }
    }

    /// "Change the look": a swatch on the card sets Keyboard Look and completes the lesson. The iPhone look is put back.
    func testKeyColorsLessonPicksAColor() throws {
        launch(["--open-lesson", "keyColors", "--reset-lessons"])
        waitForCard("keyColors")
        let standard = element("keyColors.standard")
        XCTAssertTrue(standard.waitForExistence(timeout: 4), "the swatches on the card")
        standard.tap()
        Thread.sleep(forTimeInterval: 0.5)
        XCTAssertFalse(element("lesson.success").exists, "the iPhone look isn't a change")
        shot("keyColors-card")
        element("keyColors.ink").tap()
        XCTAssertTrue(waitForSuccess(of: "keyColors", next: "keyFlicks"))
        shot("keyColors-success")
        // Put the iPhone look back (the App Group is simulator-wide).
        app.terminate()
        launch(["--open-lesson", "keyColors", "--reset-lessons"])
        waitForCard("keyColors")
        let back = element("keyColors.standard")
        if back.waitForExistence(timeout: 4) { back.tap() }
        Thread.sleep(forTimeInterval: 0.5)
    }

    /// First run's slide-to-delete highlight, with the live keyboard: touch delete and slide left two keys.
    func testDeleteSwipeLessonEndToEnd() throws {
        launch(["--open-lesson", "deleteSwipe", "--reset-lessons"])
        waitForCard("deleteSwipe")
        requireKeyboard()
        XCTAssertEqual(fieldText, "This sentence has a few extra words")
        let keys = frames()
        guard let delete = keys.key("delete"), let w = keys.key("w") else { return XCTFail("delete key") }
        let start = point(center(delete))
        let end = point(CGPoint(x: delete.midX - 2.1 * w.width, y: delete.midY))
        start.press(forDuration: 0.05, thenDragTo: end, withVelocity: 300, thenHoldForDuration: 0.4)
        XCTAssertTrue(waitForSuccess(of: "deleteSwipe", next: "editingPanel"))
        shot("deleteSwipe-success")
        XCTAssertTrue("This sentence has a few extra words".hasPrefix(succeededText.trimmingCharacters(in: .whitespaces)),
                      succeededText)
        XCTAssertLessThan(words(succeededText).count, 6, "two words went: \(succeededText)")
    }
}
