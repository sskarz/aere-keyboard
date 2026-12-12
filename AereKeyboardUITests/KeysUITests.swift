import XCTest

/// Live keyboard checks for delete-swipe, the editing panel, one-handed mode and :emoji shortcodes (KeysFeatures.swift).
/// Like the other live tests they read key positions from the keyboard itself, so they run on a regular iPhone and the
/// iPhone Duo in both postures (`TEST_RUNNER_DUO_POSTURE`).
final class KeysUITests: XCTestCase {
    override func setUpWithError() throws {
        continueAfterFailure = true
        DuoPosture.applyRequested()
    }

    /// Touch delete, slide left two key widths, lift: two words go, the bar offers Restore, and Restore puts them back.
    func testSlideFromDeleteDeletesWordsAndRestores() throws {
        let keyboard = LiveKeyboard.launch(self, prefill: "one two three")
        // "w": an inner key, whose hit frame is one key pitch wide (edge keys reach the view's edge).
        guard let frames = keyboard.frames(), let delete = frames.key("delete"), let w = frames.key("w") else {
            return XCTFail("delete key not found")
        }
        let pitch = w.width
        let start = keyboard.coordinate(CGPoint(x: delete.midX, y: delete.midY))
        let end = keyboard.coordinate(CGPoint(x: delete.midX - 2.1 * pitch, y: delete.midY))
        // A short press (well before hold-to-repeat's 0.36 s) and a steady slide.
        start.press(forDuration: 0.05, thenDragTo: end, withVelocity: 300, thenHoldForDuration: 0.4)
        // Option-Delete words: the space before "two" stays, ready for the next word.
        XCTAssertTrue(waitFor(keyboard, value: "one ", timeout: 3), "two words must go on lift: \(keyboard.value)")
        let restore = element(keyboard, "keyboard.deleteSwipe.restore")
        XCTAssertNotNil(restore, "the bar must offer Restore")
        keyboard.screenshot("delete-swipe-restore")
        if let restore { keyboard.tap(CGPoint(x: restore.midX, y: restore.midY), wait: 0.6) }
        XCTAssertTrue(waitFor(keyboard, value: "one two three", timeout: 3), "Restore must put the words back: \(keyboard.value)")
    }

    /// A plain delete tap still deletes one character, and a hold still repeats (the slide doesn't take over).
    func testDeleteTapAndHoldStillWork() throws {
        let keyboard = LiveKeyboard.launch(self, prefill: "one two three")
        keyboard.tapKey("delete", wait: 0.5)
        XCTAssertEqual(keyboard.value, "one two thre")
        guard let delete = keyboard.frames()?.key("delete") else { return XCTFail("delete key not found") }
        keyboard.coordinate(CGPoint(x: delete.midX, y: delete.midY)).press(forDuration: 1.2)
        Thread.sleep(forTimeInterval: 0.5)
        // (An empty field reads as its placeholder.)
        XCTAssertFalse(keyboard.value.hasPrefix("one two"), "holding delete must repeat: \(keyboard.value)")
    }

    /// ••• › Edit opens the editing panel; Word ← moves the cursor; ABC goes back to the letters, which type there.
    func testEditingPanelMovesTheCursor() throws {
        let keyboard = LiveKeyboard.launch(self, prefill: "one two")
        // The panel replaces the keys (and their elements), so measure the keyboard's offset on screen first.
        guard let shift = screenOffset(keyboard) else { return XCTFail("keyboard offset") }
        guard openMenuEntry(keyboard, "keys.editing") else { return }
        guard let wordLeft = panelElement(keyboard, "keyboard.editing.wordLeft", shift: shift) else {
            keyboard.screenshot("no-editing-panel")
            return XCTFail("the editing panel must open")
        }
        keyboard.screenshot("editing-panel")
        keyboard.tap(CGPoint(x: wordLeft.midX, y: wordLeft.midY), wait: 0.4)
        guard let close = panelElement(keyboard, "keyboard.editing.close", shift: shift) else { return XCTFail("ABC") }
        keyboard.tap(CGPoint(x: close.midX, y: close.midY), wait: 0.5)
        XCTAssertTrue(keyboard.waitForKeys(), "the letters must come back")
        keyboard.type("x")
        XCTAssertTrue(waitFor(keyboard, value: "one xtwo", timeout: 2), "x must land before the last word: \(keyboard.value)")
    }

    /// ••• › One-Handed narrows the keys towards the right; the arrow moves them left; the other button restores full
    /// width. Unfolded there is no One-Handed entry (the split keyboard already brings the keys to the thumbs).
    func testOneHandedNarrowsAndRestores() throws {
        let keyboard = LiveKeyboard.launch(self, prefill: "Go")
        guard KeyboardTestConfiguration.current != .duoUnfolded else {
            guard let more = element(keyboard, "keyboard.more") else { return XCTFail("•••") }
            keyboard.tap(CGPoint(x: more.midX, y: more.midY), wait: 0.8)
            XCTAssertNotNil(element(keyboard, "keyboard.more.keys.editing"), "the menu is open")
            XCTAssertNil(KeyboardFrames.read(keyboard.app)?.elements["keyboard.more.keys.oneHanded"])
            keyboard.screenshot("more-menu-unfolded")
            keyboard.tap(CGPoint(x: more.midX, y: more.midY), wait: 0.5)
            return
        }
        guard let full = keyboard.frames()?.key("w") else { return XCTFail("w not found") }
        guard openMenuEntry(keyboard, "keys.oneHanded") else { return }
        guard let swap = element(keyboard, "keyboard.oneHanded.swap") else {
            return XCTFail("the one-handed rail must appear")
        }
        let right = try XCTUnwrap(keyboard.frames()?.key("w"))
        XCTAssertGreaterThan(right.minX, full.minX + 20, "keys move right")
        XCTAssertLessThan(right.width, full.width, "keys narrow")
        keyboard.screenshot("one-handed-right")
        keyboard.tap(CGPoint(x: swap.midX, y: swap.midY), wait: 0.6)
        let left = try XCTUnwrap(keyboard.frames()?.key("w"))
        XCTAssertLessThan(left.minX, right.minX - 20, "the arrow moves the keys left")
        keyboard.screenshot("one-handed-left")
        keyboard.type("hi")
        XCTAssertTrue(waitFor(keyboard, value: "Gohi", timeout: 2), "the narrow keys type: \(keyboard.value)")
        guard let fullButton = element(keyboard, "keyboard.oneHanded.full") else { return XCTFail("full-width button") }
        keyboard.tap(CGPoint(x: fullButton.midX, y: fullButton.midY), wait: 0.6)
        let back = try XCTUnwrap(keyboard.frames()?.key("w"))
        XCTAssertEqual(back.width, full.width, accuracy: 1, "full width again")
    }

    /// Typing ":pizza" offers 🍕 in the bar; tapping it replaces the shortcode.
    func testEmojiShortcodeReplacesTheToken() throws {
        let keyboard = LiveKeyboard.launch(self, prefill: "lunch ")
        keyboard.tapKey("pageToggle", wait: 0.4)
        keyboard.tapKey(":", wait: 0.4)
        if !keyboard.key("q").waitForExistence(timeout: 0.5) { keyboard.tapKey("pageToggle", wait: 0.4) }
        keyboard.type("pizza")
        var chipFrame: CGRect?
        let deadline = Date().addingTimeInterval(4)
        while Date() < deadline, chipFrame == nil {
            if let slot = (0..<3).map({ keyboard.element("keyboard.suggestion.\($0)") }).first(where: { $0.exists && $0.label == "🍕" }) {
                chipFrame = KeyboardFrames.read(keyboard.app)?.elements[slot.identifier]
            }
            if chipFrame == nil { Thread.sleep(forTimeInterval: 0.25) }
        }
        keyboard.screenshot("emoji-shortcode")
        guard let frame = chipFrame else { return XCTFail("🍕 must be offered for :pizza (\(keyboard.value))") }
        keyboard.tap(CGPoint(x: frame.midX, y: frame.midY), wait: 0.6)
        XCTAssertTrue(waitFor(keyboard, value: "lunch 🍕 ", timeout: 2), "the shortcode must become 🍕: \(keyboard.value)")
    }

    /// ••• › Incognito turns on (the entry shows as on, the space bar says "incognito"), and off again.
    func testIncognitoToggle() throws {
        let keyboard = LiveKeyboard.launch(self, prefill: "Go")
        guard openMenuEntry(keyboard, "keys.incognito") else { return }
        Thread.sleep(forTimeInterval: 0.5)
        keyboard.screenshot("incognito-on")
        guard let more = element(keyboard, "keyboard.more") else { return XCTFail("•••") }
        keyboard.tap(CGPoint(x: more.midX, y: more.midY), wait: 0.6)
        XCTAssertTrue(keyboard.element("keyboard.more.keys.incognito").isSelected, "Incognito must show as on")
        guard let entry = element(keyboard, "keyboard.more.keys.incognito") else { return XCTFail("Incognito entry") }
        keyboard.tap(CGPoint(x: entry.midX, y: entry.midY), wait: 0.6) // off again: the switch outlives the test
        keyboard.tap(CGPoint(x: more.midX, y: more.midY), wait: 0.6)
        XCTAssertFalse(keyboard.element("keyboard.more.keys.incognito").isSelected, "Incognito must be off again")
        keyboard.tap(CGPoint(x: more.midX, y: more.midY), wait: 0.4)
    }

    // MARK: Helpers

    private func openMenuEntry(_ keyboard: LiveKeyboard, _ id: String, file: StaticString = #filePath, line: UInt = #line) -> Bool {
        guard let more = element(keyboard, "keyboard.more") else {
            XCTFail("••• must be in the bar", file: file, line: line)
            return false
        }
        keyboard.tap(CGPoint(x: more.midX, y: more.midY), wait: 0.5)
        guard let entry = element(keyboard, "keyboard.more.\(id)") else {
            keyboard.screenshot("menu-without-\(id)")
            XCTFail("••• menu must offer \(id)", file: file, line: line)
            return false
        }
        keyboard.tap(CGPoint(x: entry.midX, y: entry.midY), wait: 0.6)
        return true
    }

    /// Where a keyboard element is on screen, read through `KeyboardFrames` (an element's own frame can come back in
    /// the extension's coordinates, which on the iPhone Duo's inset keyboard is beside it).
    private func element(_ keyboard: LiveKeyboard, _ identifier: String, timeout: TimeInterval = 3) -> CGRect? {
        let deadline = Date().addingTimeInterval(timeout)
        repeat {
            if let frame = KeyboardFrames.read(keyboard.app)?.elements[identifier] { return frame }
            Thread.sleep(forTimeInterval: 0.25)
        } while Date() < deadline
        return nil
    }

    /// Screen minus extension coordinates, from the q key (as `KeyboardFrames` does).
    private func screenOffset(_ keyboard: LiveKeyboard) -> CGVector? {
        guard let local = localFrames(keyboard.app)["keyboard.key.q"] else { return nil }
        let q = keyboard.key("q")
        guard q.exists else { return nil }
        return CGVector(dx: q.frame.minX - local.minX, dy: q.frame.minY - local.minY)
    }

    /// An editing-panel element on screen (the keys, `KeyboardFrames`' anchor, are hidden while the panel shows).
    private func panelElement(_ keyboard: LiveKeyboard, _ identifier: String, shift: CGVector) -> CGRect? {
        let deadline = Date().addingTimeInterval(3)
        repeat {
            if let local = localFrames(keyboard.app)[identifier] { return local.offsetBy(dx: shift.dx, dy: shift.dy) }
            Thread.sleep(forTimeInterval: 0.25)
        } while Date() < deadline
        return nil
    }

    private func localFrames(_ app: XCUIApplication) -> [String: CGRect] {
        guard let root = try? app.snapshot() else { return [:] }
        var elements: [String: CGRect] = [:]
        func walk(_ node: XCUIElementSnapshot) {
            if node.identifier.hasPrefix("keyboard.") { elements[node.identifier] = node.frame }
            node.children.forEach(walk)
        }
        walk(root)
        return elements
    }

    private func waitFor(_ keyboard: LiveKeyboard, value: String, timeout: TimeInterval) -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if keyboard.value == value { return true }
            Thread.sleep(forTimeInterval: 0.15)
        }
        return keyboard.value == value
    }
}
