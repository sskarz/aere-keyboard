import XCTest

/// Swipe typing in the live keyboard, on whatever device and posture the run has: iPhone, Duo closed, Duo unfolded, and with
/// TEST_RUNNER_SWIPE_LIVE_SPLIT=1 the unfolded Duo's split keyboard. The finger goes from key to key like a person's, slower at
/// each key (`RecordedTouch`), so the trail shows on film. TEST_RUNNER_AERE_KEYBOARD_SHOTS=<folder> keeps the pictures.
final class SwipeLiveUITests: XCTestCase {
    private var split: Bool { ProcessInfo.processInfo.environment["SWIPE_LIVE_SPLIT"] != nil }

    override func setUpWithError() throws {
        continueAfterFailure = false
        DuoPosture.applyRequested()
    }

    // MARK: Words

    func testSwipedWordsAreSpacedCapitalisedAndGoWithOneBackspace() throws {
        let keyboard = try open()
        let frames = try XCTUnwrap(keyboard.frames())
        for (word, text) in [("hello", "Hello"), ("there", "Hello there"), ("friend", "Hello there friend")] {
            try swipe(word, frames)
            XCTAssertEqual(settled(keyboard), text)
        }
        // The two other readings of the last swipe are in the bar.
        keyboard.screenshot(name("three-words"))
        keyboard.tapKey("delete", wait: 0.4)
        XCTAssertEqual(settled(keyboard), "Hello there ", "one backspace takes the whole swiped word")
        keyboard.tapKey("delete", wait: 0.4)
        XCTAssertEqual(settled(keyboard), "Hello there", "the next one a character")
        keyboard.screenshot(name("after-backspace"))
    }

    /// Taps 110 ms apart that slip by a few points, right after a swipe: each types its letter, none starts a swipe.
    func testFastTapsAfterASwipeStayTaps() throws {
        let keyboard = try open()
        let frames = try XCTUnwrap(keyboard.frames())
        try swipe("hello", frames)
        XCTAssertEqual(settled(keyboard), "Hello")
        let word = "people"
        try RecordedTouch.tap(try word.map { try center(String($0), frames) }, every: 0.11, slip: 6)
        XCTAssertEqual(settled(keyboard), "Hello people")
        keyboard.screenshot(name("fast-taps"))
    }

    /// Long words from side to side, and both copies of G and V where the keyboard has them.
    func testLongWordsAndBothCopiesOfGAndV() throws {
        let keyboard = try open()
        let frames = try XCTUnwrap(keyboard.frames())
        XCTAssertEqual(frames.key("g.2") != nil, split, "only a split keyboard has two Gs")
        var text = ""
        for (word, right) in [("something", false), ("important", false), ("great", false), ("very", false), ("night", false), ("very", true), ("night", true), ("great", true)] {
            try swipe(word, frames, rightCopies: right && split)
            text += text.isEmpty ? word.capitalized : " " + word
            XCTAssertEqual(settled(keyboard), text, "\(word), \(right ? "right" : "left") G and V")
        }
        keyboard.screenshot(name("long-words"))
    }

    /// The network loads after the keyboard is up; a swipe before that is read without it.
    func testSwipeRightAfterTheKeyboardAppears() throws {
        let frames = try XCTUnwrap(try open().frames())
        let app = XCUIApplication()
        app.terminate()
        app.launchArguments = ["--focus-test-field", "--skip-onboarding", "--prefill-text", ""]
        app.launch()
        let keyboard = LiveKeyboard(app: app, test: self)
        XCTAssertTrue(keyboard.key("q").waitForExistence(timeout: 8))
        try swipe("hello", frames)
        XCTAssertEqual(settled(keyboard), "Hello")
    }

    // MARK: The setting, and private fields

    func testSlideToTypeOffTypesNoWord() throws {
        XCTAssertEqual(try setSlideToType(false), "1", "it is on by default")
        addTeardownBlock { _ = try? self.setSlideToType(true) }
        var keyboard = try open()
        try swipe("hello", try XCTUnwrap(keyboard.frames()))
        XCTAssertLessThanOrEqual(settled(keyboard).count, 1, "a slide is a tap that moved")
        keyboard.screenshot(name("setting-off"))
        XCTAssertEqual(try setSlideToType(true), "0")
        keyboard = try open()
        try swipe("hello", try XCTUnwrap(keyboard.frames()))
        XCTAssertEqual(settled(keyboard), "Hello")
    }

    /// iOS shows its own keyboard in a password field; a one-time code is the private field Aere gets to see.
    func testNoSwipeInACodeField() throws {
        let app = XCUIApplication()
        app.launchArguments = ["--web-form-test"]
        app.launch()
        let code = app.webViews.textFields["One-time code"]
        XCTAssertTrue(code.waitForExistence(timeout: 10))
        code.tap()
        let keyboard = LiveKeyboard(app: app, test: self)
        XCTAssertTrue(keyboard.waitForKeys(), "Aere's keyboard must come up")
        try RecordedTouch.aim(at: app)
        try swipe("hello", try XCTUnwrap(keyboard.frames()))
        Thread.sleep(forTimeInterval: 1)
        XCTAssertLessThanOrEqual(((code.value as? String) ?? "").count, 1)
        keyboard.screenshot(name("code-field"))
    }

    // MARK: Helpers

    private func name(_ what: String) -> String { "swipe-\(split ? "split-" : "")\(what)" }

    private func open() throws -> LiveKeyboard {
        let keyboard = LiveKeyboard.launch(self, prefill: "")
        if split { keyboard.useSplitLayout("swiping") }
        try RecordedTouch.aim(at: keyboard.app)
        return keyboard
    }

    /// Turns the setting on the Layout page and returns what it was ("1" on, "0" off).
    private func setSlideToType(_ on: Bool) throws -> String {
        let app = XCUIApplication()
        app.terminate()
        app.launchArguments = ["--skip-onboarding"]
        app.launch()
        let row = app.buttons["nav.layout"]
        for _ in 0..<6 where !(row.exists && row.isHittable) { app.swipeUp() }
        row.tap()
        let toggle = app.switches["toggle.slideToType"]
        XCTAssertTrue(toggle.waitForExistence(timeout: 5), "the Layout page")
        // Scroll the page that has the switch: unfolded, Home is beside it, and while the page slides in, Home is still there too.
        let page = app.scrollViews.containing(.switch, identifier: "toggle.slideToType").firstMatch
        for _ in 0..<8 where !(toggle.exists && toggle.isHittable) { page.swipeUp(velocity: .slow) }
        XCTAssertTrue(toggle.isHittable, "Slide to Type on the Layout page")
        let before = (toggle.value as? String) ?? ""
        LiveKeyboard(app: app, test: self).screenshot(name("setting-\(before == "1" ? "on" : "off")-page"))
        if (before == "1") != on { toggle.coordinate(withNormalizedOffset: CGVector(dx: 0.92, dy: 0.5)).tap() }
        Thread.sleep(forTimeInterval: 0.5)
        XCTAssertEqual(toggle.value as? String, on ? "1" : "0")
        app.terminate()
        return before
    }

    private func center(_ key: String, _ frames: KeyboardFrames) throws -> CGPoint {
        let frame = try XCTUnwrap(frames.key(key), "key \(key)")
        return CGPoint(x: frame.midX, y: frame.midY)
    }

    private func swipe(_ word: String, _ frames: KeyboardFrames, rightCopies: Bool = false) throws {
        let keys = try word.map { try center(rightCopies && "gv".contains($0) ? "\($0).2" : String($0), frames) }
        var points = [keys[0]], times: [TimeInterval] = [0]
        for (from, to) in zip(keys, keys.dropFirst()) where from != to {
            let start = times.last!
            let length = 0.12 + Double(hypot(to.x - from.x, to.y - from.y)) / 1500
            for step in 1...12 {
                let share = Double(step) / 12
                let eased = CGFloat(share * share * (3 - 2 * share))
                points.append(CGPoint(x: from.x + (to.x - from.x) * eased, y: from.y + (to.y - from.y) * eased))
                times.append(start + length * share)
            }
        }
        print("SWIPE-LIVE \(Date().timeIntervalSince1970) \(word)")
        try RecordedTouch.play(points: points, times: times)
    }

    /// The field once it has stayed the same for 0.4 s; empty where it shows its placeholder.
    private func settled(_ keyboard: LiveKeyboard) -> String {
        var last = keyboard.value, since = Date()
        let deadline = Date().addingTimeInterval(3)
        while Date() < deadline, Date().timeIntervalSince(since) < 0.4 {
            Thread.sleep(forTimeInterval: 0.05)
            let now = keyboard.value
            if now != last { (last, since) = (now, Date()) }
        }
        return last == keyboard.field.placeholderValue ? "" : last
    }
}
