import XCTest

/// Appearance › Keyboard Look and Swipe Trail, and Layout › Key Flicks, on the live keyboard. Like the other live tests they read key positions from the
/// keyboard itself, so they run on a regular iPhone and the iPhone Duo in both postures (`TEST_RUNNER_DUO_POSTURE`).
/// Each test puts the settings back to their defaults (the iPhone look; flicks off).
final class KeyLookUITests: XCTestCase {
    override func setUpWithError() throws {
        continueAfterFailure = true
        DuoPosture.applyRequested()
    }

    // MARK: Key colours

    /// Choosing Red in Appearance › Keyboard Look recolours the keys (sampled on screen, light or dark), and iPhone puts the
    /// iPhone keys back.
    func testKeyColorsRecolourTheKeysAndTurnBackOff() throws {
        chooseKeyColors("red", screenshot: "key-colors-settings-red")
        var keyboard = LiveKeyboard.launch(self, prefill: "Go")
        Thread.sleep(forTimeInterval: 0.6)
        keyboard.screenshot("key-colors-red")
        let red = try XCTUnwrap(keyFace(keyboard, "w"), "the w key's face")
        let redFaces = [(0xC2, 0x26, 0x26), (0x9A, 0x20, 0x20)]
        XCTAssertLessThan(redFaces.map { ScreenPixels.distance(red, $0) }.min() ?? 999, 60,
                          "the keys must be red: \(red)")
        XCTAssertGreaterThan(red.0 - max(red.1, red.2), 80, "red, not grey: \(red)")

        chooseKeyColors("standard", screenshot: nil)
        keyboard = LiveKeyboard.launch(self, prefill: "Go")
        Thread.sleep(forTimeInterval: 0.6)
        keyboard.screenshot("key-colors-iphone")
        let plain = try XCTUnwrap(keyFace(keyboard, "w"))
        let iPhoneFaces = [(253, 253, 253), (70, 70, 70)]
        let toIPhone = iPhoneFaces.map { ScreenPixels.distance(plain, $0) }.min() ?? 999
        XCTAssertLessThan(toIPhone, 40, "the iPhone keys' face: \(plain)")
        XCTAssertLessThan(toIPhone, redFaces.map { ScreenPixels.distance(plain, $0) }.min() ?? 0,
                          "the iPhone keys are back, not red: \(plain)")
    }

    // MARK: Looks

    /// Each smooth look on the live keyboard: the key's face, the bar with suggestions, the dictation bar, a swipe.
    func testBlackAndGlassLooksOnTheLiveKeyboard() throws {
        defer { chooseKeyColors("standard", screenshot: nil) }
        for (theme, faces) in [("black", [(0x1C, 0x1C, 0x1E)]), ("glass", [(0xF1, 0xF1, 0xF4), (0x43, 0x43, 0x44)])] {
            chooseKeyColors(theme, screenshot: "look-settings-\(theme)")
            let keyboard = LiveKeyboard.launch(self, prefill: "Go")
            Thread.sleep(forTimeInterval: 0.6)
            keyboard.screenshot("look-\(theme)")
            let face = try XCTUnwrap(keyFace(keyboard, "w"), "the w key's face")
            XCTAssertLessThan(faces.map { ScreenPixels.distance(face, $0) }.min() ?? 999, 40, "\(theme): \(face)")
            if theme == "black" {
                let q = try XCTUnwrap(keyboard.frames()?.key("q")), a = try XCTUnwrap(keyboard.frames()?.key("a"))
                // Left of a and below q: nothing but the background in a full keyboard.
                if KeyboardTestConfiguration.current != .duoUnfolded {
                    let behind = try XCTUnwrap(ScreenPixels().rgb(q.minX + 6, a.midY))
                    XCTAssertLessThan(max(behind.0, behind.1, behind.2), 6, "pure black behind the keys: \(behind)")
                }
            }
            keyboard.tapKey("e", wait: 0.4)
            XCTAssertTrue(waitFor(keyboard, value: "Goe", timeout: 2), "typing works: \(keyboard.value)")
            keyboard.screenshot("look-\(theme)-typed")
            let mic = keyboard.element("keyboard.dictation")
            if mic.exists {
                mic.tap()
                Thread.sleep(forTimeInterval: 1.5)
                keyboard.screenshot("look-\(theme)-dictating")
            }
            keyboard.app.terminate()
        }
    }

    /// Every trail can be picked, stays picked, and swiping still types with it.
    func testEverySwipeTrailCanBePickedAndSwipedWith() throws {
        for style in ["glass", "line", "fine", "none", "ink"] {
            let app = open(page: "appearance")
            let tile = app.buttons["swipeTrail.\(style)"]
            scrollTo(tile, in: app)
            XCTAssertTrue(tile.waitForExistence(timeout: 4), "Appearance › Swipe Trail › \(style)")
            tile.tap()
            Thread.sleep(forTimeInterval: 0.4)
            XCTAssertTrue(tile.isSelected, "\(style) must show as chosen")
            app.terminate()
            let keyboard = LiveKeyboard.launch(self, prefill: "")
            guard let from = keyboard.frames()?.key("t"), let to = keyboard.frames()?.key("o") else { return XCTFail("keys") }
            keyboard.coordinate(CGPoint(x: from.midX, y: from.midY))
                .press(forDuration: 0.02, thenDragTo: keyboard.coordinate(CGPoint(x: to.midX, y: to.midY)), withVelocity: 500,
                       thenHoldForDuration: 0)
            Thread.sleep(forTimeInterval: 0.8)
            XCTAssertGreaterThan(keyboard.value.trimmingCharacters(in: .whitespaces).count, 1, "\(style): a swiped word, not a letter")
            keyboard.app.terminate()
        }
    }

    /// Sounds & Haptics › the strength slider moves and keeps its value.
    func testHapticStrengthSliderKeepsItsValue() throws {
        func slider(_ app: XCUIApplication) -> XCUIElement {
            let slider = app.sliders["slider.haptics"]
            scrollTo(slider, in: app)
            XCTAssertTrue(slider.waitForExistence(timeout: 4), "Sounds & Haptics › the slider")
            return slider
        }
        var app = open(page: "sounds")
        let before = slider(app).value as? String
        slider(app).adjust(toNormalizedSliderPosition: 0.9)
        Thread.sleep(forTimeInterval: 0.4)
        let set = slider(app).value as? String
        XCTAssertNotEqual(set, before)
        app.terminate()
        app = open(page: "sounds")
        XCTAssertEqual(slider(app).value as? String, set, "kept after a relaunch")
        slider(app).adjust(toNormalizedSliderPosition: 0.5)
        app.terminate()
    }

    // MARK: Key flicks

    /// Pulling e down types 3 where key flicks are on; with the setting off the same pull types e. They are off by
    /// default everywhere: the test turns them on first.
    func testPullingAKeyDownTypesItsFlick() throws {
        let unfolded = KeyboardTestConfiguration.current == .duoUnfolded
        let toggleID = unfolded ? "toggle.keyFlicksUnfolded" : "toggle.keyFlicksPhone"
        setSwitch(toggleID, on: true)
        var keyboard = LiveKeyboard.launch(self, prefill: "x")
        keyboard.screenshot("key-flicks-on")
        pull(keyboard, "e")
        XCTAssertTrue(waitFor(keyboard, value: "x3", timeout: 2), "a pull on e must type 3: \(keyboard.value)")
        keyboard.tapKey("e", wait: 0.4)
        XCTAssertTrue(waitFor(keyboard, value: "x3e", timeout: 2), "a tap still types e: \(keyboard.value)")
        pull(keyboard, "a")
        XCTAssertTrue(waitFor(keyboard, value: "x3e@", timeout: 2), "a pull on a must type @: \(keyboard.value)")

        setSwitch(toggleID, on: false)
        keyboard = LiveKeyboard.launch(self, prefill: "x")
        keyboard.screenshot("key-flicks-off")
        pull(keyboard, "e")
        XCTAssertTrue(waitFor(keyboard, value: "xe", timeout: 2), "flicks off: the pull types e: \(keyboard.value)")

        // The defaults back: off everywhere.
        setSwitch("toggle.keyFlicksPhone", on: false)
        if XCUIDevice.shared.hinge != nil { setSwitch("toggle.keyFlicksUnfolded", on: false) }
    }

    // MARK: Helpers

    /// The colour of a key's face, below its letter (screen pixels).
    private func keyFace(_ keyboard: LiveKeyboard, _ name: String) -> (Int, Int, Int)? {
        guard let hit = keyboard.frames()?.key(name) else { return nil }
        let pixels = ScreenPixels()
        // The hit frame is the face and its share of the gaps (unfolded nearly all of the gap below and to the right);
        // this point is inside the face in every layout, under the glyph.
        return pixels.rgb(hit.midX - hit.width * 0.25, hit.midY + hit.height * 0.24)
    }

    /// A short press on the key, then a steady pull 26 pt down (past half of the flick's travel), then lift.
    private func pull(_ keyboard: LiveKeyboard, _ name: String) {
        guard let hit = keyboard.frames()?.key(name) else { return XCTFail("key \(name)") }
        let start = keyboard.coordinate(CGPoint(x: hit.midX, y: hit.midY))
        let end = keyboard.coordinate(CGPoint(x: hit.midX, y: hit.midY + 26))
        start.press(forDuration: 0.05, thenDragTo: end, withVelocity: 160, thenHoldForDuration: 0.05)
        Thread.sleep(forTimeInterval: 0.4)
    }

    private func open(page: String) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = ["--skip-onboarding", "--open-page", page]
        app.launch()
        return app
    }

    private func chooseKeyColors(_ theme: String, screenshot: String?) {
        let app = open(page: "appearance")
        let swatch = app.buttons["keyColors.\(theme)"]
        scrollTo(swatch, in: app)
        XCTAssertTrue(swatch.waitForExistence(timeout: 4), "Appearance › Keyboard Look › \(theme)")
        swatch.tap()
        Thread.sleep(forTimeInterval: 0.5)
        XCTAssertTrue(swatch.isSelected, "\(theme) must show as chosen")
        if let screenshot {
            let preview = app.descendants(matching: .any)["keyColors.preview"]
            XCTAssertTrue(preview.exists, "the live preview must be there")
            let attachment = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
            attachment.name = "\(KeyboardTestConfiguration.current.rawValue)-\(screenshot)"
            attachment.lifetime = .keepAlways
            add(attachment)
            if let dir = ProcessInfo.processInfo.environment["AERE_KEYBOARD_SHOTS"] {
                try? FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
                try? XCUIScreen.main.screenshot().pngRepresentation
                    .write(to: URL(fileURLWithPath: dir).appendingPathComponent("\(attachment.name ?? screenshot).png"))
            }
        }
        app.terminate()
    }

    private func setSwitch(_ identifier: String, on: Bool) {
        let app = open(page: "layout")
        // The section is at the end of the page (a lazy stack): find it by identifier whatever its element type.
        let toggle = app.descendants(matching: .any)[identifier]
        scrollTo(toggle, in: app)
        XCTAssertTrue(toggle.waitForExistence(timeout: 4), "\(identifier) must be on the Layout page")
        if ((toggle.value as? String) == "1") != on {
            toggle.coordinate(withNormalizedOffset: CGVector(dx: 0.92, dy: 0.5)).tap()
            Thread.sleep(forTimeInterval: 0.4)
        }
        XCTAssertEqual((toggle.value as? String) == "1", on, "\(identifier) must be \(on ? "on" : "off")")
        app.terminate()
    }

    /// Scrolls the Layout page until `element` is on screen. Unfolded, Home is a sidebar beside the page, so the drag
    /// runs down the page's side of the window (a swipe in the middle can land on the sidebar or a control).
    private func scrollTo(_ element: XCUIElement, in app: XCUIApplication) {
        var attempts = 0
        // Window points (like `LiveKeyboard.coordinate`): normalized app offsets follow the display's raw orientation.
        let window = app.windows.firstMatch
        let frame = window.frame
        let x = frame.width * (frame.width > 700 ? 0.62 : 0.5)
        let origin = window.coordinate(withNormalizedOffset: .zero)
        while (!element.exists || !element.isHittable) && attempts < 14 {
            let start = origin.withOffset(CGVector(dx: x, dy: frame.height * 0.8))
            let end = origin.withOffset(CGVector(dx: x, dy: frame.height * 0.3))
            start.press(forDuration: 0.05, thenDragTo: end, withVelocity: .fast, thenHoldForDuration: 0.05)
            Thread.sleep(forTimeInterval: 0.3)
            attempts += 1
        }
    }

    private func waitFor(_ keyboard: LiveKeyboard, value: String, timeout: TimeInterval) -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if keyboard.value == value { return true }
            Thread.sleep(forTimeInterval: 0.2)
        }
        return keyboard.value == value
    }
}
