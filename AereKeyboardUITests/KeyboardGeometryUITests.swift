import XCTest

// MARK: - Apple's keyboard, measured, and Aere's against it

/// Turns the device until the app's window (the display) is in landscape or portrait. Returns whether it got there.
/// The unfolded iPhone Duo's inner display is landscape when the device is held in portrait, so this goes by the
/// window, not by `XCUIDevice.orientation`.
@discardableResult
func turnDisplay(_ app: XCUIApplication, landscape: Bool) -> Bool {
    func isLandscape() -> Bool {
        let frame = app.windows.firstMatch.frame
        return frame.width > frame.height
    }
    let device = XCUIDevice.shared
    for orientation in [UIDeviceOrientation.portrait, .landscapeLeft, .landscapeRight] {
        if isLandscape() == landscape { return true }
        device.orientation = orientation
        Thread.sleep(forTimeInterval: 2)
    }
    return isLandscape() == landscape
}

/// Measuring helpers. Opt-in (they switch the simulator's keyboard): `TEST_RUNNER_AERE_GEOMETRY_PROBE=1`, with
/// `TEST_RUNNER_AERE_GEOMETRY_ORIENTATION=landscape|portrait` and `TEST_RUNNER_AERE_KEYBOARD_SHOTS=<folder>` for the
/// output (a screenshot and a JSON of every key frame).
final class AppleKeyboardGeometryProbe: XCTestCase {
    private var environment: [String: String] { ProcessInfo.processInfo.environment }

    override func setUpWithError() throws {
        guard environment["AERE_GEOMETRY_PROBE"] != nil else {
            throw XCTSkip("set TEST_RUNNER_AERE_GEOMETRY_PROBE=1 to measure the keyboards")
        }
        DuoPosture.applyRequested()
        let device = XCUIDevice.shared, start = device.orientation
        addTeardownBlock { device.orientation = start; Thread.sleep(forTimeInterval: 1.5) }
    }

    private var outputFolder: URL {
        let dir = environment["AERE_KEYBOARD_SHOTS"] ?? NSTemporaryDirectory()
        try? FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
        return URL(fileURLWithPath: dir)
    }

    private func launch() -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = ["--focus-test-field", "--skip-onboarding", "--prefill-text", "Go"]
        app.launch()
        let start = app.windows.firstMatch.frame.size
        if let orientation = environment["AERE_GEOMETRY_ORIENTATION"] {
            XCTAssertTrue(turnDisplay(app, landscape: orientation == "landscape"), "the display turns to \(orientation)")
        }
        if app.windows.firstMatch.frame.size != start {
            // Launch again in this orientation, so the app focuses the field where its layout puts it (a regular
            // iPhone's landscape Home has the field in another column).
            app.terminate()
            app.launch()
            Thread.sleep(forTimeInterval: 1.5)
        }
        // Aere is the active keyboard when a test starts: a rotation that closed it is put right by focusing again.
        LiveKeyboard(app: app, test: self).reshowIfClosedByTheApp("rotated for the probe")
        Thread.sleep(forTimeInterval: 1.0)
        return app
    }

    private var caseName: String {
        let device = environment["SIMULATOR_DEVICE_NAME"] ?? "device"
        let posture = KeyboardTestConfiguration.current.rawValue
        let orientation = environment["AERE_GEOMETRY_ORIENTATION"] ?? "default"
        return "\(device)-\(posture)-\(orientation)".replacingOccurrences(of: " ", with: "")
    }

    private func save(_ app: XCUIApplication, prefix: String, rows: [[String: Any]], extra: [String: Any]) {
        let shot = XCUIScreen.main.screenshot()
        let pixels = ScreenPixels(shot)
        let window = app.windows.firstMatch.frame
        var json = extra
        json["window"] = ["w": window.width, "h": window.height]
        json["elements"] = rows
        let file = "\(prefix)-\(caseName)"
        try? pixels.image.pngData()?.write(to: outputFolder.appendingPathComponent("\(file).png"))
        if let data = try? JSONSerialization.data(withJSONObject: json, options: [.prettyPrinted, .sortedKeys]) {
            try? data.write(to: outputFolder.appendingPathComponent("\(file).json"))
            add(XCTAttachment(data: data, uniformTypeIdentifier: "public.json"))
        }
        let attachment = XCTAttachment(image: pixels.image)
        attachment.name = file
        attachment.lifetime = .keepAlways
        add(attachment)
    }

    private static func row(_ id: String, _ label: String, _ type: String, _ f: CGRect) -> [String: Any] {
        ["id": id, "label": label, "type": type, "x": f.minX, "y": f.minY, "w": f.width, "h": f.height]
    }

    /// Switches to Apple's keyboard (Aere's globe, else the system's Next keyboard) and records its keys.
    func testMeasureAppleKeyboard() throws {
        let app = launch()
        let springboard = XCUIApplication(bundleIdentifier: "com.apple.springboard")
        let aereQ = app.descendants(matching: .any)["keyboard.key.q"]
        for _ in 0..<6 where aereQ.exists || !app.keyboards.keys["q"].exists {
            for target in [app, springboard] where target.buttons["Continue"].exists { target.buttons["Continue"].tap() }
            let globe = app.descendants(matching: .any)["keyboard.key.globe"]
            if aereQ.exists, globe.exists {
                globe.tap()
            } else if let next = [app.buttons["Next keyboard"], springboard.buttons["Next keyboard"]].first(where: { $0.exists }) {
                next.tap()
            } else {
                app.coordinate(withNormalizedOffset: CGVector(dx: 0, dy: 1)).withOffset(CGVector(dx: 43, dy: -37)).tap()
            }
            Thread.sleep(forTimeInterval: 1.5)
        }
        XCTAssertTrue(app.keyboards.keys["q"].waitForExistence(timeout: 4), "Apple's keyboard must be up")
        Thread.sleep(forTimeInterval: 1)
        var rows: [[String: Any]] = []
        let keyboard = app.keyboards.firstMatch
        for element in keyboard.descendants(matching: .any).allElementsBoundByIndex where element.exists {
            let frame = element.frame
            guard frame.width > 0 else { continue }
            rows.append(Self.row(element.identifier, element.label, "\(element.elementType.rawValue)", frame))
        }
        // The globe and dictation keys can be drawn by the system outside the keyboard element.
        for target in [app, springboard] {
            for label in ["Next keyboard", "Dictate", "Emoji"] {
                for button in target.buttons.matching(identifier: label).allElementsBoundByIndex where button.exists {
                    rows.append(Self.row("system", label, "button", button.frame))
                }
            }
        }
        let kf = keyboard.frame
        save(app, prefix: "apple", rows: rows, extra: ["keyboard": ["x": kf.minX, "y": kf.minY, "w": kf.width, "h": kf.height]])
        // Back to Aere, so the rest of the suite finds it active.
        for _ in 0..<6 where !aereQ.exists {
            for target in [app, springboard] where target.buttons["Continue"].exists { target.buttons["Continue"].tap() }
            if let next = [app.buttons["Next keyboard"], springboard.buttons["Next keyboard"]].first(where: { $0.exists }) {
                next.tap()
            } else {
                app.coordinate(withNormalizedOffset: CGVector(dx: 0, dy: 1)).withOffset(CGVector(dx: 43, dy: -37)).tap()
            }
            Thread.sleep(forTimeInterval: 1.5)
        }
    }

    /// Records Aere's keys (hit frames, from the keyboard's own accessibility elements) in the same field.
    /// `TEST_RUNNER_AERE_GEOMETRY_LAYOUT=full|split` first picks that layout in the ••• menu (unfolded iPhone Duo).
    func testMeasureAereKeyboard() throws {
        let app = launch()
        let keyboard = LiveKeyboard(app: app, test: self)
        keyboard.requireAere()
        if let layout = environment["AERE_GEOMETRY_LAYOUT"] {
            chooseLayout(layout, keyboard: keyboard)
        }
        guard let frames = keyboard.frames() else { return }
        let rows = frames.elements.map { Self.row($0.key, "", "aere", $0.value) }
        let v = frames.view
        save(app, prefix: "aere", rows: rows, extra: ["view": ["x": v.minX, "y": v.minY, "w": v.width, "h": v.height]])
    }

    /// ••• -> Split or Full (the chips only exist on the unfolded iPhone Duo).
    private func chooseLayout(_ chip: String, keyboard: LiveKeyboard) {
        func barElement(_ identifier: String) -> CGRect? {
            let deadline = Date().addingTimeInterval(3)
            repeat {
                if let frame = KeyboardFrames.read(keyboard.app)?.elements[identifier] { return frame }
                Thread.sleep(forTimeInterval: 0.3)
            } while Date() < deadline
            return nil
        }
        guard let more = barElement("keyboard.more") else { return XCTFail("the ••• button") }
        keyboard.tap(CGPoint(x: more.midX, y: more.midY), wait: 0.8)
        guard let button = barElement("keyboard.more.\(chip)") else { return XCTFail("the \(chip) chip") }
        keyboard.tap(CGPoint(x: button.midX, y: button.midY), wait: 1.0)
        _ = keyboard.waitForKeys()
    }
}

// MARK: - Aere's live keys against Apple's

/// Apple's key faces on one display, in screen points, measured from the iOS 27.3 simulators' screenshots
/// (white key faces, docs/research/apple-keyboard-geometry.md).
struct AppleKeyFaces {
    let qMinX: CGFloat, keyWidth: CGFloat, pMaxX: CGFloat, aMinX: CGFloat, zMinX: CGFloat, spaceMaxX: CGFloat
    /// Tops of the four letter / bottom rows, and the key height.
    let rowTops: [CGFloat], keyHeight: CGFloat
    /// False where the system puts Aere's view lower or higher than Apple's keyboard (portrait iPhones: the
    /// extension ends above the chin Apple's bottom row reaches into), so only the row pitch is compared.
    var absoluteRows = true

    /// The measured display sizes (points, in the display's current orientation).
    static func forScreen(_ size: CGSize) -> AppleKeyFaces? {
        switch (size.width.rounded(), size.height.rounded()) {
        case (669, 951): // iPhone Duo unfolded, portrait, Split Keyboard off
            return AppleKeyFaces(qMinX: 18, keyWidth: 55.2, pMaxX: 651, aMinX: 50, zMinX: 114.33, spaceMaxX: 501,
                                 rowTops: [653, 712.67, 772.67, 832.33], keyHeight: 45.67)
        case (951, 669): // iPhone Duo unfolded, landscape, Split Keyboard off
            return AppleKeyFaces(qMinX: 84.67, keyWidth: 69.1, pMaxX: 865.67, aMinX: 124.33, zMinX: 203.33,
                                 spaceMaxX: 681, rowTops: [455, 506.67, 558.67, 610.33], keyHeight: 38.67)
        case (874, 402): // iPhone 17 / 17 Pro, landscape
            return AppleKeyFaces(qMinX: 79, keyWidth: 66.17, pMaxX: 795, aMinX: 115, zMinX: 187.33, spaceMaxX: 650.67,
                                 rowTops: [228, 268, 308, 348], keyHeight: 32)
        case (956, 440): // iPhone 17 Pro Max, landscape
            return AppleKeyFaces(qMinX: 121, keyWidth: 66, pMaxX: 835, aMinX: 157, zMinX: 229, spaceMaxX: 691,
                                 rowTops: [266, 306, 346, 386], keyHeight: 32)
        case (402, 874): // iPhone 17 / 17 Pro, portrait
            return AppleKeyFaces(qMinX: 6.67, keyWidth: 33.5, pMaxX: 395.67, aMinX: 26.33, zMinX: 65.67,
                                 spaceMaxX: 296.67, rowTops: [598, 652, 706, 760], keyHeight: 43, absoluteRows: false)
        default:
            return nil
        }
    }
}

/// Aere's keys, drawn, against Apple's keyboard on the same display: every face within 0.5pt. Runs on every
/// configuration: a regular iPhone in portrait and landscape, the unfolded iPhone Duo's full-size keyboard in both
/// orientations (the split layout is the user's own choice and is left as it is); the closed Duo has nothing to do.
final class AereMatchesAppleKeyboardTests: XCTestCase {
    override func setUpWithError() throws {
        continueAfterFailure = true
        DuoPosture.applyRequested()
    }

    /// A key's face on screen: its hit frame scanned inwards from each side to the first white pixel (how Apple's
    /// faces were measured).
    static func face(of hit: CGRect, pixels: ScreenPixels) -> CGRect? {
        func white(_ x: CGFloat, _ y: CGFloat) -> Bool {
            let (r, g, b) = pixels.rgb(x, y)
            return r >= 250 && g >= 250 && b >= 250
        }
        let step = 1 / pixels.scale
        // Pixel centres, so a pixel is read once.
        func scan(from start: CGFloat, to end: CGFloat, _ isFace: (CGFloat) -> Bool) -> CGFloat? {
            var v = (start / step).rounded(.down) * step + step / 2
            let forward = end > start
            while forward ? v < end : v > end {
                if isFace(v) { return v - step / 2 }
                v += forward ? step : -step
            }
            return nil
        }
        let y = hit.midY
        guard let minX = scan(from: hit.minX, to: hit.maxX, { white($0, y) }),
              let lastX = scan(from: hit.maxX, to: hit.minX, { white($0, y) }) else { return nil }
        let x = (minX + lastX) / 2 // the middle of the face, clear of the (continuous) rounded corners
        guard let minY = scan(from: hit.minY, to: hit.maxY, { white(x, $0) }),
              let lastY = scan(from: hit.maxY, to: hit.minY, { white(x, $0) }) else { return nil }
        return CGRect(x: minX, y: minY, width: lastX + step - minX, height: lastY + step - minY)
    }

    /// Compares the keys on screen now with Apple's.
    private func assertMatchesApple(_ keyboard: LiveKeyboard, _ context: String) {
        let screen = keyboard.app.windows.firstMatch.frame.size
        guard let apple = AppleKeyFaces.forScreen(screen) else {
            return add(XCTAttachment(string: "\(context): no Apple measurements for a \(screen) display"))
        }
        guard keyboard.waitForKeys(), let frames = keyboard.frames() else { return XCTFail("\(context): keys") }
        let pixels = ScreenPixels()
        keyboard.attach(pixels.image, name: "matches-apple-\(context)")
        func face(_ name: String) -> CGRect? {
            guard let hit = frames.key(name), let face = Self.face(of: hit, pixels: pixels) else {
                XCTFail("\(context): no face for \(name)")
                return nil
            }
            return face
        }
        let tolerance: CGFloat = 0.5
        func check(_ value: CGFloat?, _ expected: CGFloat, _ what: String) {
            guard let value else { return }
            XCTAssertEqual(value, expected, accuracy: tolerance, "\(context): \(what) (Apple \(expected))")
        }
        guard let q = face("q"), let p = face("p"), let a = face("a"), let z = face("z"),
              let space = face("space") else { return }
        add(XCTAttachment(string: "\(context): q \(q) p \(p) a \(a) z \(z) space \(space)"))
        check(q.minX, apple.qMinX, "Q left edge (side margin)")
        check(q.width, apple.keyWidth, "key width")
        check(p.maxX, apple.pMaxX, "P right edge")
        check(a.minX, apple.aMinX, "A left edge")
        check(z.minX, apple.zMinX, "Z left edge")
        check(space.maxX, apple.spaceMaxX, "space bar right edge")
        for (key, row) in [(q, 0), (a, 1), (z, 2), (space, 3)] {
            check(key.height, apple.keyHeight, "row \(row + 1) key height")
            if apple.absoluteRows {
                check(key.minY, apple.rowTops[row], "row \(row + 1) top")
            } else {
                check(key.minY - q.minY, apple.rowTops[row] - apple.rowTops[0], "row \(row + 1) offset from row 1")
            }
        }
    }

    /// ••• -> Split or Full on the unfolded Duo.
    private func chooseLayout(_ chip: String, keyboard: LiveKeyboard) {
        func barElement(_ identifier: String) -> CGRect? {
            let deadline = Date().addingTimeInterval(3)
            repeat {
                if let frame = KeyboardFrames.read(keyboard.app)?.elements[identifier] { return frame }
                Thread.sleep(forTimeInterval: 0.3)
            } while Date() < deadline
            return nil
        }
        guard let more = barElement("keyboard.more") else { return XCTFail("the ••• button") }
        keyboard.tap(CGPoint(x: more.midX, y: more.midY), wait: 0.8)
        guard let button = barElement("keyboard.more.\(chip)") else { return XCTFail("the \(chip) chip") }
        keyboard.tap(CGPoint(x: button.midX, y: button.midY), wait: 1.0)
        _ = keyboard.waitForKeys()
    }

    func testKeysMatchApplesKeyboard() throws {
        if KeyboardTestConfiguration.current == .duoClosed {
            throw XCTSkip("The closed iPhone Duo is checked by the platter tests (docs/native-keyboard-measurements.md)")
        }
        let keyboard = LiveKeyboard.launch(self)
        let device = XCUIDevice.shared
        let start = device.orientation
        addTeardownBlock { device.orientation = start; Thread.sleep(forTimeInterval: 1.5) }
        switch keyboard.configuration {
        case .duoClosed:
            return
        case .iPhone:
            assertMatchesApple(keyboard, "portrait")
            guard turnDisplay(keyboard.app, landscape: true) else { throw XCTSkip("The display didn't turn") }
            // Launch again in landscape: the app's landscape Home puts the Try It field in another column.
            keyboard.app.terminate()
            keyboard.app.launch()
            Thread.sleep(forTimeInterval: 2) // the keyboard's accessibility tree can lag a relaunch
            keyboard.screenshot("landscape-relaunched")
            keyboard.reshowIfClosedByTheApp("landscape relaunch")
            guard let frames = keyboard.frames() else { return }
            XCTAssertNil(frames.key("g.2"), "landscape iPhone: one keyboard, never the Duo's split")
            XCTAssertNil(frames.key("space.2"), "landscape iPhone: one space bar")
            assertMatchesApple(keyboard, "landscape")
        case .duoUnfolded:
            for landscape in [true, false] {
                let name = landscape ? "landscape" : "portrait"
                guard turnDisplay(keyboard.app, landscape: landscape) else { continue }
                keyboard.reshowIfClosedByTheApp("turned to \(name)")
                let wasSplit = keyboard.isSplit() == true
                chooseLayout("full", keyboard: keyboard)
                if let frames = keyboard.frames() { XCTAssertNil(frames.key("g.2"), "\(name): full-size keyboard") }
                assertMatchesApple(keyboard, "unfolded-\(name)-full")
                chooseLayout("split", keyboard: keyboard)
                if let frames = keyboard.frames() { XCTAssertNotNil(frames.key("g.2"), "\(name): split again") }
                if !wasSplit { chooseLayout("full", keyboard: keyboard) } // back to what it was
            }
        }
    }
}
