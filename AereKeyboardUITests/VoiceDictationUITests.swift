import XCTest

/// Voice features end to end in a Notes-like page (the app's DEBUG `--notes-test`), with the keyboard's synthetic
/// speech (`--synthetic-transcript` puts a script in the App Group; Apple's speech models don't run in the simulator).
/// Needs Full Access (scripts/prepare-sim.sh). Words arrive every 0.32 s; "|" is a pause, "/" ends one dictation's
/// script.
final class VoiceDictationUITests: XCTestCase {
    override func setUpWithError() throws {
        continueAfterFailure = false
        DuoPosture.applyRequested()
    }

    private func launchNotes(prefill: String, script: String) -> (LiveKeyboard, XCUIElement) {
        let app = XCUIApplication()
        app.launchArguments = ["--notes-test", "--prefill-text", prefill, "--synthetic-transcript", script,
                               "--no-model-download", "--skip-onboarding"]
        app.launch()
        let keyboard = LiveKeyboard(app: app, test: self)
        let field = app.textViews["notesTestField"]
        XCTAssertTrue(field.waitForExistence(timeout: 6), "the Notes-like page")
        XCTAssertTrue(keyboard.waitForKeys(timeout: 8), "the Aere keyboard is up (scripts/prepare-sim.sh)")
        return (keyboard, field)
    }

    /// Taps the bar's mic, or ✓ in the same place while recording (the bar's trailing control).
    private func tapMicOrConfirm(_ keyboard: LiveKeyboard) {
        guard let frames = keyboard.frames() else { return }
        if let mic = frames.elements["keyboard.dictation"] {
            keyboard.tap(CGPoint(x: mic.midX, y: mic.midY), wait: 0.3)
        } else {
            let barY = frames.view.minY + (frames.barHeight ?? 44) / 2
            keyboard.tap(CGPoint(x: frames.view.maxX - 30, y: barY), wait: 0.3)
        }
    }

    private func value(_ field: XCUIElement) -> String { (field.value as? String) ?? "" }

    private func waitFor(_ field: XCUIElement, timeout: TimeInterval = 8, _ check: (String) -> Bool) -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if check(value(field)) { return true }
            Thread.sleep(forTimeInterval: 0.2)
        }
        return check(value(field))
    }

    /// A1 + A2 + A11: words appear in the field while "speaking", the final text replaces them (with "five thirty"
    /// as 5:30), and "delete that" said on its own takes the dictation out again, with Undo in the bar.
    func testLiveWordsInTheFieldThenDeleteThat() throws {
        let (keyboard, field) = launchNotes(prefill: "Plan:", script: "dinner with Sam at five thirty / delete that")
        guard keyboard.element("keyboard.dictation").waitForExistence(timeout: 3) else {
            throw XCTSkip("Dictation needs Full Access (scripts/prepare-sim.sh)")
        }
        tapMicOrConfirm(keyboard)
        XCTAssertTrue(waitFor(field) { $0.lowercased().contains("dinner with") }, "words show while speaking: \(value(field))")
        XCTAssertTrue(waitFor(field) { $0.contains("5:30") }, "the live words are formatted: \(value(field))")
        keyboard.attach(XCUIScreen.main.screenshot().image, name: "live-words")
        Thread.sleep(forTimeInterval: 0.6)
        tapMicOrConfirm(keyboard) // ✓
        XCTAssertTrue(keyboard.key("q").waitForExistence(timeout: 12))
        XCTAssertTrue(waitFor(field, timeout: 12) { $0.hasPrefix("Plan: ") && $0.hasSuffix("5:30.") }, "final text: \(value(field))")
        let final = value(field)
        Thread.sleep(forTimeInterval: 1)

        // The next dictation hears "delete that", then a pause: it takes the last dictation out, with Undo.
        tapMicOrConfirm(keyboard)
        XCTAssertTrue(waitFor(field, timeout: 10) { $0 == "Plan:" }, "delete that: \(value(field))")
        let notice = keyboard.element("keyboard.notice")
        XCTAssertTrue(notice.waitForExistence(timeout: 3), "the bar says what happened")
        keyboard.attach(XCUIScreen.main.screenshot().image, name: "delete-that")
        Thread.sleep(forTimeInterval: 1)
        if let frames = keyboard.frames(), let chip = frames.elements["keyboard.notice"] {
            keyboard.tap(CGPoint(x: chip.midX, y: chip.midY), wait: 0.5)
        }
        XCTAssertTrue(waitFor(field) { $0 == final }, "Undo puts it back: \(value(field))")
        Thread.sleep(forTimeInterval: 1.5)
    }

    /// Typing during a dictation keeps the words (reported on 1.0.1: the first key erased them). They stay, the typing goes
    /// in after them, the dictation goes on, and every word is there once at the end.
    func testTypingWhileDictatingKeepsTheWords() throws {
        let (keyboard, field) = launchNotes(prefill: "Plan:", script: "meet me at the office | tomorrow after lunch")
        guard keyboard.element("keyboard.dictation").waitForExistence(timeout: 3) else {
            throw XCTSkip("Dictation needs Full Access (scripts/prepare-sim.sh)")
        }
        tapMicOrConfirm(keyboard)
        XCTAssertTrue(waitFor(field) { $0.lowercased().contains("the office") }, "words show while speaking: \(value(field))")
        let q = try XCTUnwrap(keyboard.frames()?.key("q"), "the keys stay up while recording")
        // The caption has a period or not, by how soon in the pause the key comes.
        func words() -> String { value(field).lowercased().replacingOccurrences(of: "the office.", with: "the office") }
        keyboard.tap(CGPoint(x: q.midX, y: q.midY), wait: 0.1)
        XCTAssertTrue(waitFor(field, timeout: 3) { _ in words().hasPrefix("plan: meet me at the officeq") },
                      "the words stay and the letter goes in after them: \(value(field))")
        XCTAssertTrue(keyboard.element("keyboard.dictation.styleChip").exists, "still recording")
        keyboard.attach(XCUIScreen.main.screenshot().image, name: "typed-while-dictating")
        XCTAssertTrue(waitFor(field, timeout: 12) { $0.lowercased().contains("after lunch") }, "it goes on: \(value(field))")
        tapMicOrConfirm(keyboard) // ✓
        Thread.sleep(forTimeInterval: 3)
        let text = words()
        XCTAssertTrue(text.hasPrefix("plan: meet me at the officeq"), text)
        for words in ["the officeq", "after lunch"] {
            XCTAssertEqual(text.components(separatedBy: words).count, 2, "“\(words)” once: \(text)")
        }
        keyboard.attach(XCUIScreen.main.screenshot().image, name: "typed-while-dictating-final")
    }

    /// Open mic: double-tap the mic. "delete that" at a pause drops what was just said and listening goes on; "stop"
    /// ends it. No ✓ needed.
    func testOpenMicDeleteThatThenStop() throws {
        let (keyboard, field) = launchNotes(prefill: "Note:",
                                            script: "running ten minutes late | delete that | running five minutes late | stop")
        guard let frames = keyboard.frames(), let mic = frames.elements["keyboard.dictation"] else {
            throw XCTSkip("Dictation needs Full Access (scripts/prepare-sim.sh)")
        }
        keyboard.coordinate(CGPoint(x: mic.midX, y: mic.midY)).doubleTap()
        Thread.sleep(forTimeInterval: 0.3)
        XCTAssertTrue(keyboard.element("keyboard.dictation.styleChip").waitForExistence(timeout: 3), "recording")
        XCTAssertTrue(waitFor(field) { $0.contains("10 minutes") }, "words in the field: \(value(field))")
        keyboard.attach(XCUIScreen.main.screenshot().image, name: "open-mic-first")
        XCTAssertTrue(waitFor(field, timeout: 10) { $0.contains("5 minutes") }, "still listening after delete that: \(value(field))")
        XCTAssertTrue(keyboard.key("q").waitForExistence(timeout: 2))
        XCTAssertTrue(waitFor(field, timeout: 10) { $0 == "Note: Running 5 minutes late." },
                      "\"delete that\" dropped the first sentence; \"stop\" ended it: \(value(field))")
        let recording = keyboard.element("keyboard.dictation.styleChip")
        let deadline = Date().addingTimeInterval(8)
        while recording.exists && Date() < deadline { Thread.sleep(forTimeInterval: 0.3) }
        XCTAssertFalse(recording.exists, "\"stop\" ended open mic")
        XCTAssertEqual(value(field), "Note: Running 5 minutes late.")
        keyboard.attach(XCUIScreen.main.screenshot().image, name: "open-mic-stopped")
        Thread.sleep(forTimeInterval: 1.5)
    }

    /// Edit by voice: right after a dictation, "change Saturday to Sunday" edits it, with Undo in the bar.
    func testEditByVoiceChangesTheLastDictation() throws {
        let (keyboard, field) = launchNotes(prefill: "Reply:", script: "see you on Saturday at the cafe / change Saturday to Sunday")
        guard keyboard.element("keyboard.dictation").waitForExistence(timeout: 3) else {
            throw XCTSkip("Dictation needs Full Access (scripts/prepare-sim.sh)")
        }
        tapMicOrConfirm(keyboard)
        XCTAssertTrue(waitFor(field) { $0.lowercased().contains("at the cafe") }, "words: \(value(field))")
        Thread.sleep(forTimeInterval: 0.5)
        tapMicOrConfirm(keyboard)
        XCTAssertTrue(waitFor(field, timeout: 12) { $0.hasSuffix("cafe.") }, "first dictation: \(value(field))")
        XCTAssertTrue(keyboard.key("q").waitForExistence(timeout: 5))
        Thread.sleep(forTimeInterval: 1)
        tapMicOrConfirm(keyboard)
        Thread.sleep(forTimeInterval: 2.2)
        XCTAssertFalse(value(field).lowercased().contains("change"), "an instruction is never typed: \(value(field))")
        tapMicOrConfirm(keyboard)
        XCTAssertTrue(waitFor(field, timeout: 12) { $0.contains("Sunday") && !$0.contains("Saturday") }, "edited: \(value(field))")
        XCTAssertTrue(keyboard.element("keyboard.notice").waitForExistence(timeout: 3), "Edited · Undo")
        keyboard.attach(XCUIScreen.main.screenshot().image, name: "edited")
        Thread.sleep(forTimeInterval: 1.5)
    }

    /// Open mic, found capturing App Store screenshots on the unfolded Duo: "change Saturday to Sunday", a pause, then
    /// "stop" edits the last dictation exactly. It gave "Saunday": the instruction was marked in the field once "Stop"
    /// followed it, and taking those words out lost the edit's first delete.
    func testOpenMicEditByVoiceThenStop() throws {
        let (keyboard, field) = launchNotes(prefill: "Reply:",
                                            script: "see you on Saturday at the park / change Saturday to Sunday | stop")
        guard keyboard.element("keyboard.dictation").waitForExistence(timeout: 3) else {
            throw XCTSkip("Dictation needs Full Access (scripts/prepare-sim.sh)")
        }
        tapMicOrConfirm(keyboard)
        XCTAssertTrue(waitFor(field) { $0.lowercased().contains("at the park") }, "words: \(value(field))")
        Thread.sleep(forTimeInterval: 0.5)
        tapMicOrConfirm(keyboard) // ✓
        XCTAssertTrue(waitFor(field, timeout: 12) { $0.hasSuffix("park.") }, "first dictation: \(value(field))")
        let first = value(field)
        XCTAssertTrue(first.contains("Saturday"), first)
        XCTAssertTrue(keyboard.key("q").waitForExistence(timeout: 5))
        Thread.sleep(forTimeInterval: 1)

        guard let frames = keyboard.frames(), let mic = frames.elements["keyboard.dictation"] else {
            return XCTFail("no mic in the bar")
        }
        keyboard.coordinate(CGPoint(x: mic.midX, y: mic.midY)).doubleTap()
        Thread.sleep(forTimeInterval: 0.3)
        let recording = keyboard.element("keyboard.dictation.styleChip")
        XCTAssertTrue(recording.waitForExistence(timeout: 3), "recording")
        var sawInstruction = false
        let deadline = Date().addingTimeInterval(15)
        while recording.exists && Date() < deadline {
            if value(field).lowercased().contains("change") { sawInstruction = true }
            Thread.sleep(forTimeInterval: 0.2)
        }
        XCTAssertFalse(recording.exists, "\"stop\" ended open mic")
        let expected = first.replacingOccurrences(of: "Saturday", with: "Sunday")
        XCTAssertTrue(waitFor(field, timeout: 8) { $0 == expected }, "edited to \(expected.debugDescription): \(value(field))")
        XCTAssertFalse(sawInstruction, "an instruction is never shown in the field")
        keyboard.attach(XCUIScreen.main.screenshot().image, name: "open-mic-edited")
        Thread.sleep(forTimeInterval: 1.5)
    }
}
