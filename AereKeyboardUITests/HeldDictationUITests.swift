import XCTest

/// Dictation reliability end to end (docs/research/dictation-reliability.md), in Aere's Try It field with the
/// keyboard's synthetic speech (`--synthetic-transcript`; Apple's speech doesn't run in the simulator). A "~" in
/// the script makes the stopped keyboard unable to finish the text, as one iOS froze: its recording is held and
/// transcribed when the keyboard comes back (it then "hears" the script). Needs Full Access (scripts/prepare-sim.sh).
///
/// Words already in the field stay there when the keyboard goes ("Show Words in the Text Box"), so these tests turn
/// that setting off for their run and back on after.
final class HeldDictationUITests: XCTestCase {
    override func setUpWithError() throws {
        continueAfterFailure = false
        DuoPosture.applyRequested()
        setLiveWords(false)
    }

    override func tearDownWithError() throws {
        setLiveWords(true)
    }

    // MARK: Helpers

    /// Settings › Dictation › "Show Words in the Text Box".
    private func setLiveWords(_ on: Bool) {
        let app = XCUIApplication()
        app.launchArguments = ["--skip-onboarding", "--open-page", "dictation", "--no-model-download"]
        app.launch()
        let toggle = app.descendants(matching: .any)["toggle.voiceLiveText"]
        guard toggle.waitForExistence(timeout: 6) else {
            XCTFail("the Dictation page's live words toggle")
            return
        }
        for _ in 0..<6 where !toggle.isHittable { app.swipeUp() }
        // A toggle reads "1" / "0" (or "On" / "Off").
        func isOn() -> Bool { ["1", "On"].contains((toggle.value as? String) ?? "") }
        if isOn() != on {
            toggle.tap()
            Thread.sleep(forTimeInterval: 0.5)
        }
        XCTAssertEqual(isOn(), on, "live words \(on ? "on" : "off")")
        app.terminate()
    }

    /// Aere's Try It field with the keyboard up and synthetic speech.
    private func launchField(prefill: String, script: String) -> (XCUIApplication, LiveKeyboard, XCUIElement) {
        // `LiveKeyboard.launch` with more patience: on a busy Mac the keyboard can take longer than its 6 s to come up.
        let app = XCUIApplication()
        app.launchArguments = ["--focus-test-field", "--skip-onboarding", "--prefill-text", prefill,
                               "--synthetic-transcript", script, "--no-model-download"]
        app.launch()
        let keyboard = LiveKeyboard(app: app, test: self)
        XCTAssertTrue(keyboard.field.waitForExistence(timeout: 12), "the Try It field")
        XCTAssertTrue(keyboard.element("tryIt.keyboardActive").waitForExistence(timeout: 20),
                      "the Aere keyboard is the active keyboard (scripts/prepare-sim.sh)")
        XCTAssertTrue(keyboard.waitForKeys(timeout: 20), "the Aere keyboard's keys come up")
        return (app, keyboard, keyboard.field)
    }

    private func value(_ field: XCUIElement) -> String { (field.value as? String) ?? "" }

    /// A screenshot kept with the result (not `LiveKeyboard.attach`, which reads the Duo's hinge: the iOS 27.2 Duo
    /// runtime can't).
    private func shot(_ name: String) {
        let attachment = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }

    private func waitFor(_ timeout: TimeInterval = 8, _ check: () -> Bool) -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if check() { return true }
            Thread.sleep(forTimeInterval: 0.2)
        }
        return check()
    }

    private func tapMic(_ keyboard: LiveKeyboard) throws {
        guard let frames = keyboard.frames(), let mic = frames.elements["keyboard.dictation"] else {
            throw XCTSkip("Dictation needs Full Access (scripts/prepare-sim.sh)")
        }
        keyboard.tap(CGPoint(x: mic.midX, y: mic.midY), wait: 0.3)
        XCTAssertTrue(keyboard.element("keyboard.dictation.styleChip").waitForExistence(timeout: 3), "recording")
    }

    /// ✕ on the recording bar: before the style chip.
    private func tapCancel(_ keyboard: LiveKeyboard) {
        guard let frames = keyboard.frames(), let style = frames.elements["keyboard.dictation.styleChip"] else {
            XCTFail("the recording bar")
            return
        }
        // ✕ is the bar's first control (34 pt from the side margin, `KeyboardView.recordingButtonWidth`).
        keyboard.tap(CGPoint(x: frames.view.minX + 24, y: style.midY), wait: 0.4)
    }

    /// The keyboard is dismissed mid-dictation (a drag down the Home page, `LiveKeyboard.dismiss`), then opened again
    /// from the field. (Leaving the app with the home button doesn't stop a keyboard in the simulator: it gets no
    /// callback and goes on recording until iOS freezes it 10–25 s later; the freeze watch and its unit tests cover
    /// that, docs/research/dictation-reliability.md.)
    private func dismissAndReshow(_ keyboard: LiveKeyboard) {
        keyboard.dismiss()
        Thread.sleep(forTimeInterval: 1)
        keyboard.reshow()
        shot("back")
    }

    private func chipFrame(_ keyboard: LiveKeyboard, _ id: String = "keyboard.dictation.pasteDictation") -> CGRect? {
        keyboard.frames()?.elements[id]
    }

    // MARK: Tests

    /// The keyboard is stopped mid-dictation: the Paste chip offers what was said, and Paste puts it in.
    func testPasteChipOffersADictationTheKeyboardWasStoppedIn() throws {
        let (_, keyboard, field) = launchField(prefill: "List:", script: "pick up the dry cleaning")
        try tapMic(keyboard)
        Thread.sleep(forTimeInterval: 2.8) // the five words arrive
        dismissAndReshow(keyboard)
        let chip = keyboard.element("keyboard.dictation.pasteDictation")
        XCTAssertTrue(chip.waitForExistence(timeout: 6), "the Paste chip")
        XCTAssertTrue(waitFor(6) { chip.label.contains("Paste:") }, "ready to paste: \(chip.label)")
        XCTAssertTrue(chip.label.hasPrefix("Dictation stopped"), chip.label)
        XCTAssertEqual(value(field), "List:", "nothing went in by itself")
        shot("paste-chip")
        guard let frame = chipFrame(keyboard) else { return XCTFail("chip frame") }
        keyboard.tap(CGPoint(x: frame.midX, y: frame.midY), wait: 0.6)
        XCTAssertTrue(waitFor { value(field).lowercased().contains("pick up the dry cleaning") }, "pasted: \(value(field))")
        XCTAssertTrue(value(field).hasPrefix("List: "), value(field))
        XCTAssertFalse(chip.exists, "pasted once, then gone")
        Thread.sleep(forTimeInterval: 1)
    }

    /// A keyboard frozen before it could finish leaves only its recording: the next keyboard transcribes it
    /// ("Transcribing…"), then offers it.
    func testARecordingOnlyIsTranscribedWhenTheKeyboardComesBack() throws {
        let (_, keyboard, field) = launchField(prefill: "Todo:", script: "~ water the plants")
        try tapMic(keyboard)
        Thread.sleep(forTimeInterval: 2.2)
        dismissAndReshow(keyboard)
        let chip = keyboard.element("keyboard.dictation.pasteDictation")
        XCTAssertTrue(chip.waitForExistence(timeout: 6), "the chip")
        XCTAssertTrue(waitFor(8) { chip.label.contains("Paste:") }, "transcribed, then offered: \(chip.label)")
        XCTAssertTrue(chip.label.lowercased().contains("water the plants"), chip.label)
        shot("transcribed-chip")
        guard let frame = chipFrame(keyboard) else { return XCTFail("chip frame") }
        keyboard.tap(CGPoint(x: frame.midX, y: frame.midY), wait: 0.6)
        XCTAssertTrue(waitFor { value(field).lowercased().contains("water the plants") }, "pasted: \(value(field))")
        Thread.sleep(forTimeInterval: 1)
    }

    /// ✕ on the chip forgets the dictation: it doesn't come back.
    func testDismissingTheChipForgetsTheDictation() throws {
        let (_, keyboard, field) = launchField(prefill: "Draft:", script: "never mind this")
        try tapMic(keyboard)
        Thread.sleep(forTimeInterval: 2.2)
        dismissAndReshow(keyboard)
        let chip = keyboard.element("keyboard.dictation.pasteDictation")
        XCTAssertTrue(chip.waitForExistence(timeout: 6), "the chip")
        guard let dismiss = chipFrame(keyboard, "keyboard.dictation.dismissHeld") else { return XCTFail("✕ frame") }
        keyboard.tap(CGPoint(x: dismiss.midX, y: dismiss.midY), wait: 0.6)
        XCTAssertTrue(waitFor(3) { !chip.exists }, "gone")
        XCTAssertEqual(value(field), "Draft:")
        dismissAndReshow(keyboard)
        Thread.sleep(forTimeInterval: 1)
        XCTAssertFalse(chip.exists, "forgotten, not just hidden")
        XCTAssertEqual(value(field), "Draft:")
    }

    /// Owner, 2026-11-29: the chip stayed in the way of the suggestions. It's offered when the keyboard comes back;
    /// typing moves it off the bar for good, and the ••• menu's Paste Dictation still puts it in.
    func testTypingMovesTheChipToTheMenu() throws {
        let (_, keyboard, field) = launchField(prefill: "Note:", script: "buy more coffee")
        try tapMic(keyboard)
        Thread.sleep(forTimeInterval: 2.6)
        dismissAndReshow(keyboard)
        let chip = keyboard.element("keyboard.dictation.pasteDictation")
        XCTAssertTrue(chip.waitForExistence(timeout: 6), "the chip, when the keyboard comes back")
        XCTAssertTrue(waitFor(6) { chip.label.contains("Paste:") }, "ready to paste: \(chip.label)")
        keyboard.type("x", wait: 0.6)
        XCTAssertTrue(waitFor(3) { !chip.exists }, "typing moved it off the bar")
        shot("typed")
        dismissAndReshow(keyboard)
        Thread.sleep(forTimeInterval: 1.5)
        XCTAssertFalse(chip.exists, "and it doesn't come back")

        func tapFrame(_ id: String) -> Bool {
            guard waitFor(4, { self.chipFrame(keyboard, id) != nil }), let frame = chipFrame(keyboard, id) else { return false }
            keyboard.tap(CGPoint(x: frame.midX, y: frame.midY), wait: 0.8)
            return true
        }
        XCTAssertTrue(tapFrame("keyboard.more"), "the ••• button")
        shot("menu")
        XCTAssertTrue(tapFrame("keyboard.more.held.pasteDictation"), "the menu's Paste Dictation")
        XCTAssertTrue(waitFor { value(field).lowercased().contains("buy more coffee") }, "pasted: \(value(field))")
        XCTAssertTrue(value(field).hasPrefix("Note:"), value(field))
        Thread.sleep(forTimeInterval: 1)
    }

    /// ✕ on a dictation over 10 s is one tap as always, but "Discarded 0:1x · Undo" puts it back; a short one has no
    /// Undo.
    func testCancellingALongDictationCanBeUndone() throws {
        let script = "one two three | four five six | seven eight nine | ten eleven twelve | thirteen fourteen fifteen / short one"
        let (_, keyboard, field) = launchField(prefill: "Count:", script: script)
        try tapMic(keyboard)
        Thread.sleep(forTimeInterval: 11.5)
        shot("before-cancel")
        tapCancel(keyboard)
        shot("after-cancel")
        let notice = keyboard.element("keyboard.notice")
        XCTAssertTrue(notice.waitForExistence(timeout: 3), "the Undo notice")
        XCTAssertTrue(notice.label.contains("Discarded 0:1"), notice.label)
        XCTAssertTrue(notice.label.contains("Undo"), notice.label)
        XCTAssertEqual(value(field), "Count:", "cancelled: nothing went in")
        shot("discarded-undo")
        guard let frame = keyboard.frames()?.elements["keyboard.notice"] else { return XCTFail("notice frame") }
        keyboard.tap(CGPoint(x: frame.midX, y: frame.midY), wait: 0.6)
        XCTAssertTrue(waitFor { value(field).lowercased().contains("thirteen fourteen") }, "Undo put it back: \(value(field))")
        let restored = value(field)
        Thread.sleep(forTimeInterval: 1.5)

        // A short dictation cancels at once, as before: no Undo.
        try tapMic(keyboard)
        Thread.sleep(forTimeInterval: 1.5)
        tapCancel(keyboard)
        XCTAssertTrue(keyboard.key("q").waitForExistence(timeout: 3))
        Thread.sleep(forTimeInterval: 0.8)
        XCTAssertFalse(notice.exists, "no Undo for a short dictation")
        XCTAssertEqual(value(field), restored)
    }
}
