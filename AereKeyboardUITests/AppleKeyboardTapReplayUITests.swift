import XCTest

/// Replays a tap recording (the unit-grid schema of tools/hex-head-to-head, e.g. tools/typing-bench/vertanen_to_taps.py)
/// through APPLE's keyboard in the Aere app's Try It field, on a simulator where Aere is not enabled, and writes what
/// Apple's keyboard typed for each sentence in the shared scorer's schema. Opt-in:
///   TEST_RUNNER_APPLE_TAP_REPLAY=<taps.json> TEST_RUNNER_APPLE_TAP_OUT=<typed.json> [TEST_RUNNER_APPLE_TAP_LIMIT=N]
///   [TEST_RUNNER_APPLE_TAP_STRIDE=k] (every k-th sentence, to subsample evenly)
/// The unit grid maps like AereKeyboardTests/TypingReplayTests.testReplaysAHexTapRecording: x 0.05...0.95 from q's centre to
/// p's centre, y 1/6...5/6 from q's centre to z's centre, y > 1 the space bar (x 0.25...0.75 across it). Key positions come from
/// Apple's own keyboard (accessibility frames), so the same finger lands on the same relative spot on every keyboard.
final class AppleKeyboardTapReplayUITests: XCTestCase {
    func testReplayThroughAppleKeyboard() throws {
        let env = ProcessInfo.processInfo.environment
        guard let path = env["APPLE_TAP_REPLAY"], let out = env["APPLE_TAP_OUT"] else { throw XCTSkip("set APPLE_TAP_REPLAY and APPLE_TAP_OUT") }
        continueAfterFailure = false
        let file = try JSONSerialization.jsonObject(with: Data(contentsOf: URL(fileURLWithPath: path))) as! [String: Any]
        var recorded = file["sentences"] as! [[String: Any]]
        if let stride = env["APPLE_TAP_STRIDE"].flatMap(Int.init), stride > 1 {
            recorded = recorded.enumerated().filter { $0.offset % stride == 0 }.map(\.element)
        }
        if let limit = env["APPLE_TAP_LIMIT"].flatMap(Int.init) { recorded = Array(recorded.prefix(limit)) }

        var app = XCUIApplication()
        var field: XCUIElement! = nil
        var frames: (q: CGRect, p: CGRect, z: CGRect, space: CGRect)!
        func launch() throws {
            app = XCUIApplication()
            app.launchArguments = ["--focus-test-field", "--skip-onboarding"]
            app.launch()
            field = app.textViews["liveTestField"].exists ? app.textViews["liveTestField"] : app.textFields["liveTestField"]
            XCTAssertTrue(field.waitForExistence(timeout: 8))
            let keyboard = app.keyboards.firstMatch
            XCTAssertTrue(keyboard.waitForExistence(timeout: 8), "Apple's keyboard didn't appear")
            Thread.sleep(forTimeInterval: 1.0)
            func key(_ name: String) -> CGRect {
                app.keyboards.keys.matching(NSPredicate(format: "label ==[c] %@", name)).firstMatch.frame
            }
            frames = (key("q"), key("p"), key("z"), key("space"))
            XCTAssertTrue(frames.q.width > 0 && frames.space.width > 0, "key frames not found")
        }
        try launch()
        let origin = { app.coordinate(withNormalizedOffset: .zero) }
        var typedOut: [[String: Any]] = []
        for (index, sentence) in recorded.enumerated() {
            if index > 0 && index % 40 == 0 { try launch() }       // fresh field: bounded text, no cross-sentence drift
            let before = (field.value as? String) ?? ""
            for tap in sentence["taps"] as! [[String: Any]] {
                let ux = (tap["x"] as! [Double])[0], uy = (tap["y"] as! [Double])[0]
                let point: CGPoint
                if uy > 1 {
                    point = CGPoint(x: frames.space.minX + CGFloat((ux - 0.25) / 0.5) * frames.space.width, y: frames.space.midY)
                } else {
                    point = CGPoint(x: frames.q.midX + CGFloat((ux - 0.05) / 0.9) * (frames.p.midX - frames.q.midX),
                                    y: frames.q.midY + CGFloat((uy - 1.0 / 6) / (2.0 / 3)) * (frames.z.midY - frames.q.midY))
                }
                origin().withOffset(CGVector(dx: point.x, dy: point.y)).tap()
            }
            Thread.sleep(forTimeInterval: 0.4)
            let after = (field.value as? String) ?? ""
            // Words after the ones already there: robust to the host or Apple rewriting the tail of earlier text.
            let beforeCount = before.split(separator: " ").count
            let typedText = after.split(separator: " ").dropFirst(beforeCount).joined(separator: " ")
            let words = (sentence["words"] as! [String]).map { $0.lowercased() }
            typedOut.append(["raw": after, "intended": words, "typed": typedText.lowercased().split(separator: " ").map(String.init)])
            if index % 20 == 0 { print("APPLE-TAP progress \(index + 1)/\(recorded.count): \(typedText)") }
            try JSONSerialization.data(withJSONObject: ["sentences": typedOut]).write(to: URL(fileURLWithPath: out))
        }
    }
}
