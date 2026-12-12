import XCTest

/// Emoji by meaning in the live keyboard (EmojiMeaning.swift): typing "celebrate", a word with no emoji of its own,
/// offers the meaning table's emoji in the bar, and tapping it replaces the word. Runs on a regular iPhone and the
/// iPhone Duo in both postures (`TEST_RUNNER_DUO_POSTURE`).
final class ContextSmartsUITests: XCTestCase {
    override func setUpWithError() throws {
        continueAfterFailure = true
        DuoPosture.applyRequested()
    }

    func testTypingAWordOffersItsEmojiByMeaning() throws {
        let keyboard = LiveKeyboard.launch(self, prefill: "Lets ")
        keyboard.type("celebrate")
        let meaning: Set<String> = ["🎊", "🎉", "🥳", "🪅"]
        var chipFrame: CGRect?
        var chip = ""
        let deadline = Date().addingTimeInterval(4)
        while Date() < deadline, chipFrame == nil {
            if let slot = (0..<3).map({ keyboard.element("keyboard.suggestion.\($0)") })
                .first(where: { $0.exists && meaning.contains($0.label) }) {
                chip = slot.label
                chipFrame = KeyboardFrames.read(keyboard.app)?.elements[slot.identifier]
            }
            if chipFrame == nil { Thread.sleep(forTimeInterval: 0.25) }
        }
        keyboard.screenshot("emoji-by-meaning")
        guard let frame = chipFrame else { return XCTFail("an emoji by meaning must be offered for “celebrate” (\(keyboard.value))") }
        keyboard.tap(CGPoint(x: frame.midX, y: frame.midY), wait: 0.6)
        let deadlineValue = Date().addingTimeInterval(2)
        while Date() < deadlineValue, keyboard.value != "Lets \(chip) " { Thread.sleep(forTimeInterval: 0.15) }
        XCTAssertEqual(keyboard.value, "Lets \(chip) ", "the chip replaces the word")
    }
}
