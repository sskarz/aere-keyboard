import XCTest

/// Haptics through fast live typing, a dismiss and a re-show. The simulator plays no haptics (UIKit switches its
/// generators off), so this reads what the keyboard's feedback engine asked UIKit to play: the Debug-only
/// `keyboard.debug.haptics` element (`HapticStatsProbeView`). Every touch-down must reach a generator.
final class KeyboardHapticsUITests: XCTestCase {
    override func setUpWithError() throws {
        continueAfterFailure = false
        DuoPosture.applyRequested()
    }

    private func stats(_ keyboard: LiveKeyboard, file: StaticString = #filePath, line: UInt = #line) -> [String: Int] {
        let probe = keyboard.element("keyboard.debug.haptics")
        XCTAssertTrue(probe.waitForExistence(timeout: 4), "the Debug haptics probe must be in the keyboard", file: file, line: line)
        let text = (probe.value as? String) ?? ""
        var out: [String: Int] = [:]
        for pair in text.split(separator: " ") {
            let kv = pair.split(separator: "=")
            if kv.count == 2, let v = Int(kv[1]) { out[String(kv[0])] = v }
        }
        XCTAssertNotNil(out["played"], "probe value '\(text)'", file: file, line: line)
        return out
    }

    func testLiveFastTypingKeepsEveryHapticThroughDismissAndReshow() throws {
        let keyboard = LiveKeyboard.launch(self, prefill: "")
        let text = "the quick brown fox jumps over the lazy dog "
        let start = stats(keyboard)
        keyboard.type(text + text, wait: 0)
        let typed = stats(keyboard)
        let requested = (typed["requested"] ?? 0) - (start["requested"] ?? 0)
        let played = (typed["played"] ?? 0) - (start["played"] ?? 0)
        XCTAssertGreaterThanOrEqual(requested, text.count * 2, "every key's touch-down asks for a haptic")
        XCTAssertEqual(played + ((typed["burst"] ?? 0) - (start["burst"] ?? 0)), requested,
                       "every haptic reaches a generator: \(typed)")
        XCTAssertEqual(typed["noGenerator"], 0)
        XCTAssertEqual(typed["off"], start["off"], "haptics are on (the default)")

        keyboard.dismiss()
        keyboard.reshow()
        let reshown = stats(keyboard)
        XCTAssertGreaterThanOrEqual(reshown["rearms"] ?? 0, 1, "the re-shown keyboard starts from fresh generators")
        keyboard.type("fast typing again ", wait: 0)
        let after = stats(keyboard)
        XCTAssertGreaterThanOrEqual((after["requested"] ?? 0) - (reshown["requested"] ?? 0), "fast typing again ".count)
        XCTAssertEqual((after["played"] ?? 0) - (reshown["played"] ?? 0) + (after["burst"] ?? 0) - (reshown["burst"] ?? 0),
                       (after["requested"] ?? 0) - (reshown["requested"] ?? 0), "\(after)")
        XCTAssertEqual(after["noGenerator"], 0)
    }

    /// A long burst as fast as the simulator can tap (no pause between keys, letters, space, shift and delete mixed),
    /// then the same after a re-show: every touch-down asks for a haptic and every one is handed to the haptic output
    /// (Core Haptics on a device, UIKit's generators in the simulator), none falls through.
    func testLiveLongFastBurstHandsEveryKeyToTheHapticOutput() throws {
        executionTimeAllowance = 300 // ~0.4 s a tap in the simulator; verify.sh's default allowance is 120 s
        let keyboard = LiveKeyboard.launch(self, prefill: "")
        let start = stats(keyboard)
        let burst = "pack my box with five dozen liquor jugs sphinx of black quartz judge my vow "
        keyboard.type(burst + burst, wait: 0)
        keyboard.tapKey("shift", wait: 0)
        keyboard.type("a", wait: 0)
        keyboard.tapKey("delete", wait: 0)
        let typed = stats(keyboard)
        let keys = burst.count * 2 + 3
        func delta(_ name: String, _ a: [String: Int], _ b: [String: Int]) -> Int { (b[name] ?? 0) - (a[name] ?? 0) }
        XCTAssertGreaterThanOrEqual(delta("requested", start, typed), keys, "every touch-down asks for a haptic: \(typed)")
        XCTAssertEqual(delta("played", start, typed) + delta("burst", start, typed), delta("requested", start, typed),
                       "every haptic is handed to the output: \(typed)")
        XCTAssertEqual(delta("fallback", start, typed), 0)
        XCTAssertEqual(delta("noGenerator", start, typed), 0)
        if typed["chPlayed"] != nil {
            // A device: Core Haptics played them (allowing for the 0.12 s a restart may hold the first key).
            XCTAssertGreaterThanOrEqual(delta("chPlayed", start, typed) + delta("chDropped", start, typed),
                                        delta("played", start, typed), "\(typed)")
        }

        keyboard.dismiss()
        keyboard.reshow()
        let reshown = stats(keyboard)
        let again = "sphinx of black quartz "
        keyboard.type(again, wait: 0)
        let after = stats(keyboard)
        XCTAssertGreaterThanOrEqual(delta("requested", reshown, after), again.count)
        XCTAssertEqual(delta("played", reshown, after) + delta("burst", reshown, after),
                       delta("requested", reshown, after), "\(after)")
    }
}
