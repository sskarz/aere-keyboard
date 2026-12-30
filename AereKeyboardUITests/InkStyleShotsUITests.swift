import XCTest

/// Walks the keyboard's own controls (the bar with the mic, the ••• menu and its panels, the editing panel, the
/// one-handed rail, the bar's chips and notices) and checks that each one opens. With
/// `TEST_RUNNER_AERE_KEYBOARD_SHOTS=<folder>` it saves a screenshot of each (for reviewing the hand-drawn look).
/// Positions come from the keyboard itself, so it runs on the iPhone and the Duo, closed and unfolded. For dark
/// shots set the simulator dark first (`xcrun simctl ui <udid> appearance dark`; `XCUIDevice.appearance` doesn't
/// reach the keyboard) and name them with `TEST_RUNNER_INK_APPEARANCE=dark`.
final class InkStyleShotsUITests: XCTestCase {
    override func setUpWithError() throws {
        continueAfterFailure = true
        DuoPosture.applyRequested()
    }

    func testKeyboardControls() throws {
        walk(ProcessInfo.processInfo.environment["INK_APPEARANCE"] ?? "light")
    }

    /// The app's "Fix it" lesson: Show Me plays the demo, whose chip carries the keyboard's hand-drawn Fix mark.
    func testFixItLessonDemo() throws {
        let app = XCUIApplication()
        app.launchArguments = ["--skip-onboarding", "--open-lesson", "fixIt"]
        app.launch()
        let showMe = app.buttons["Show Me"]
        XCTAssertTrue(showMe.waitForExistence(timeout: 8), "the Fix it lesson opens with Show Me")
        guard showMe.exists else { return }
        showMe.tap()
        for (i, wait) in [0.9, 0.5, 0.6].enumerated() {
            Thread.sleep(forTimeInterval: wait)
            let image = XCUIScreen.main.screenshot().image
            let attachment = XCTAttachment(image: image)
            attachment.name = "\(KeyboardTestConfiguration.current.rawValue)-lesson-fixit-demo-\(i)"
            attachment.lifetime = .keepAlways
            add(attachment)
            if let dir = ProcessInfo.processInfo.environment["AERE_KEYBOARD_SHOTS"], let png = image.pngData() {
                try? FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
                try? png.write(to: URL(fileURLWithPath: dir).appendingPathComponent("\(attachment.name ?? "lesson").png"))
            }
        }
        app.terminate()
    }

    /// Every swipe trail while the finger is still down: along a row, and through a word with sharp turns. The trail is picked
    /// in Appearance; `TEST_RUNNER_INK_TRAILS=glass,glassRibbon` takes only those.
    @MainActor
    func testSwipeTrailsInMidSwipe() throws {
        let tag = ProcessInfo.processInfo.environment["INK_APPEARANCE"] ?? "light"
        let asked = ProcessInfo.processInfo.environment["INK_TRAILS"]?.split(separator: ",").map(String.init)
        for trail in asked ?? ["glass", "glassRibbon", "line", "fine", "ink"] {
            let app = XCUIApplication()
            app.launchArguments = ["--skip-onboarding", "--open-page", "appearance"]
            app.launch()
            let tile = app.buttons["swipeTrail.\(trail)"]
            let page = app.scrollViews.allElementsBoundByIndex.last ?? app.scrollViews.firstMatch
            for _ in 0..<10 where !(tile.exists && tile.isHittable) { page.swipeUp(velocity: .slow) }
            guard tile.exists else { XCTFail("Appearance has no trail \(trail)"); continue }
            tile.tap()
            Thread.sleep(forTimeInterval: 0.5)
            XCTAssertTrue(tile.isSelected, trail)
            app.terminate()

            let keyboard = LiveKeyboard.launch(self, prefill: "")
            Thread.sleep(forTimeInterval: 1) // the glass trail is made a moment after the keyboard is up
            guard let fingers = SyntheticFingers(), let frames = keyboard.frames() else { throw XCTSkip("no event synthesizer") }
            let center = { (key: String) in frames.key(key).map { CGPoint(x: $0.midX, y: $0.midY) } }
            guard let e = center("e"), let i = center("i"), let b = center("b") else { return XCTFail("keys") }
            fingers.calibrate([e, i, b]) { keyboard.tap($0, wait: 0.2) }
            for (name, word, duration) in [("row", "ep", 1.6), ("word", "something", 4.5)] {
                let gesture = fingers.start([.path(word.compactMap { center(String($0)) }, start: 0, duration: duration)])
                for shot in 0..<3 {
                    Thread.sleep(forTimeInterval: duration / 6)
                    keyboard.screenshot("trail-\(trail)-\(tag)-\(name)-\(shot)")
                }
                wait(for: [gesture], timeout: duration + 10)
                Thread.sleep(forTimeInterval: 0.6)
            }
            keyboard.screenshot("trail-\(trail)-\(tag)-after")
            keyboard.app.terminate()
        }
    }

    /// The picked trail over a straight line, a sharp corner, a zigzag, a loop and a way back, as fast as a finger swipes:
    /// to be filmed (`simctl io recordVideo`).
    @MainActor
    func testSwipeTrailShapes() throws {
        let keyboard = LiveKeyboard.launch(self, prefill: "")
        Thread.sleep(forTimeInterval: 1)
        guard let fingers = SyntheticFingers(), let frames = keyboard.frames() else { throw XCTSkip("no event synthesizer") }
        let center = { (key: String) in frames.key(key).map { CGPoint(x: $0.midX, y: $0.midY) } }
        guard let e = center("e"), let i = center("i"), let b = center("b"), let g = center("g") else { return XCTFail("keys") }
        fingers.calibrate([e, i, b]) { keyboard.tap($0, wait: 0.2) }
        let radius = (b.y - e.y) / 2
        let loop = (0...16).map { step -> CGPoint in
            let angle = CGFloat(step) / 16 * 2 * .pi
            return CGPoint(x: g.x + radius * 1.2 * sin(angle), y: g.y - radius * cos(angle))
        }
        let shapes = ["adgjl", "hugs", "wxrvyn", "pop"].map { $0.compactMap { center(String($0)) } } + [loop]
        for points in shapes {
            let length = zip(points, points.dropFirst()).reduce(0) { $0 + hypot($1.1.x - $1.0.x, $1.1.y - $1.0.y) }
            let gesture = fingers.start([.path(points, start: 0, duration: max(0.4, Double(length) / 480))])
            wait(for: [gesture], timeout: 12)
            Thread.sleep(forTimeInterval: 0.7)
        }
    }

    private func walk(_ tag: String) {
        let keyboard = LiveKeyboard.launch(self, prefill: "See you ")
        keyboard.reshowIfClosedByTheApp("launch")
        Thread.sleep(forTimeInterval: 0.8)
        keyboard.screenshot("ink-\(tag)-bar")

        // The ••• menu and its panels.
        guard tap(keyboard, "keyboard.more") else { return }
        XCTAssertNotNil(element(keyboard, "keyboard.more.numberRow"), "the menu opens")
        keyboard.screenshot("ink-\(tag)-menu")
        if tap(keyboard, "keyboard.more.writingTools", timeout: 1) {
            XCTAssertNotNil(element(keyboard, "keyboard.panel.close"), "Writing Tools opens")
            keyboard.screenshot("ink-\(tag)-writing-tools")
            tap(keyboard, "keyboard.panel.close")
            XCTAssertTrue(keyboard.waitForKeys(), "✕ brings the keys back")
        } else {
            tap(keyboard, "keyboard.more")
        }

        // The editing panel; its Copy makes a clip for the clipboard panel.
        if let shift = screenOffset(keyboard), tap(keyboard, "keyboard.more"), tap(keyboard, "keyboard.more.keys.editing") {
            if let selectAll = panelElement(keyboard, "keyboard.editing.selectAll", shift: shift) {
                keyboard.screenshot("ink-\(tag)-editing-panel")
                keyboard.tap(CGPoint(x: selectAll.midX, y: selectAll.midY), wait: 0.5)
                if let copy = panelElement(keyboard, "keyboard.editing.copy", shift: shift) {
                    keyboard.tap(CGPoint(x: copy.midX, y: copy.midY), wait: 0.6)
                }
                keyboard.screenshot("ink-\(tag)-editing-selected")
                if let right = panelElement(keyboard, "keyboard.editing.lineEnd", shift: shift) {
                    keyboard.tap(CGPoint(x: right.midX, y: right.midY), wait: 0.4)
                }
                if let close = panelElement(keyboard, "keyboard.editing.close", shift: shift) {
                    keyboard.tap(CGPoint(x: close.midX, y: close.midY), wait: 0.6)
                }
            } else {
                XCTFail("the editing panel opens")
            }
            XCTAssertTrue(keyboard.waitForKeys(), "ABC brings the keys back")
        }
        if tap(keyboard, "keyboard.more"), tap(keyboard, "keyboard.more.clipboard", timeout: 1) {
            XCTAssertNotNil(element(keyboard, "keyboard.panel.close"), "the clipboard opens")
            Thread.sleep(forTimeInterval: 0.3)
            keyboard.screenshot("ink-\(tag)-clipboard")
            tap(keyboard, "keyboard.panel.close")
            XCTAssertTrue(keyboard.waitForKeys())
        }

        // Incognito: the tile shows on, and the bar's notice.
        if tap(keyboard, "keyboard.more"), tap(keyboard, "keyboard.more.keys.incognito") {
            Thread.sleep(forTimeInterval: 0.4)
            keyboard.screenshot("ink-\(tag)-notice")
            if tap(keyboard, "keyboard.more") {
                keyboard.screenshot("ink-\(tag)-menu-tile-on")
                tap(keyboard, "keyboard.more.keys.incognito") // off again: the switch outlives the test
            }
            XCTAssertTrue(keyboard.waitForKeys())
        }

        // One-handed (not unfolded: Split brings the keys to the thumbs there).
        if keyboard.configuration != .duoUnfolded, tap(keyboard, "keyboard.more"), tap(keyboard, "keyboard.more.keys.oneHanded") {
            XCTAssertNotNil(element(keyboard, "keyboard.oneHanded.swap"), "the one-handed rail")
            keyboard.screenshot("ink-\(tag)-one-handed")
            tap(keyboard, "keyboard.oneHanded.full")
        }

        // :shortcode emoji chip.
        keyboard.tapKey("pageToggle", wait: 0.4)
        keyboard.tapKey(":", wait: 0.4)
        if !keyboard.key("q").waitForExistence(timeout: 0.5) { keyboard.tapKey("pageToggle", wait: 0.4) }
        keyboard.type("pizza")
        Thread.sleep(forTimeInterval: 0.8)
        keyboard.screenshot("ink-\(tag)-emoji-chip")

        // Slide from delete: the Restore notice.
        if let frames = keyboard.frames(), let delete = frames.key("delete"), let w = frames.key("w") {
            let start = keyboard.coordinate(CGPoint(x: delete.midX, y: delete.midY))
            let end = keyboard.coordinate(CGPoint(x: delete.midX - 2.1 * w.width, y: delete.midY))
            start.press(forDuration: 0.05, thenDragTo: end, withVelocity: 300, thenHoldForDuration: 0.4)
            XCTAssertNotNil(element(keyboard, "keyboard.deleteSwipe.restore"), "the bar offers Restore")
            keyboard.screenshot("ink-\(tag)-restore")
        }
        keyboard.app.terminate()
    }

    // MARK: Helpers

    private func element(_ keyboard: LiveKeyboard, _ identifier: String, timeout: TimeInterval = 3) -> CGRect? {
        let deadline = Date().addingTimeInterval(timeout)
        repeat {
            if let frame = KeyboardFrames.read(keyboard.app)?.elements[identifier] { return frame }
            Thread.sleep(forTimeInterval: 0.25)
        } while Date() < deadline
        return nil
    }

    @discardableResult
    private func tap(_ keyboard: LiveKeyboard, _ identifier: String, timeout: TimeInterval = 3) -> Bool {
        guard let frame = element(keyboard, identifier, timeout: timeout) else { return false }
        keyboard.tap(CGPoint(x: frame.midX, y: frame.midY), wait: 0.7)
        return true
    }

    /// Screen minus extension coordinates, from the q key (the editing panel hides the keys `KeyboardFrames` needs).
    private func screenOffset(_ keyboard: LiveKeyboard) -> CGVector? {
        guard let local = localFrames(keyboard.app)["keyboard.key.q"] else { return nil }
        let q = keyboard.key("q")
        guard q.exists else { return nil }
        return CGVector(dx: q.frame.minX - local.minX, dy: q.frame.minY - local.minY)
    }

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
}
