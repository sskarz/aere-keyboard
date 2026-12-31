import XCTest

/// The keyboard comes up at the same height every time: across dismiss + re-show, across leaving the app and coming
/// back, across rotations, on every iPhone and in both iPhone Duo postures (run the suite per posture with
/// `TEST_RUNNER_DUO_POSTURE`).
///
/// What a person sees is the visible keyboard: from the system platter's top edge down to the extension view's
/// bottom (the bottom row's hit frames reach the view's bottom). That, the key grid's height and the platter top ->
/// first row gap are checked per orientation.
final class KeyboardHeightConsistencyTests: XCTestCase {
    override func setUpWithError() throws {
        continueAfterFailure = true
        // These tests re-show the keyboard many times (and turn the device): more than the 2 minutes verify.sh gives
        // a test. A test killed mid-way skips its teardown and leaves the device turned for every test after it.
        executionTimeAllowance = 420
        DuoPosture.applyRequested()
    }

    /// One reading of the keyboard on screen.
    private struct Reading: CustomStringConvertible {
        let context: String
        /// Platter top -> view bottom (nil when the platter's edge couldn't be measured).
        let visibleHeight: CGFloat?
        /// Grid top (row 1's hit frames) -> view bottom.
        let gridHeight: CGFloat
        /// Suggestion bar height (extension view top -> row 1's hit frames).
        let barHeight: CGFloat
        let platterToFirstRow: CGFloat?
        let width: CGFloat
        /// Whether the visible height is compared (see `testHeightIsTheSameAcrossAppSwitchesAndRotations`).
        var checksVisible = true
        /// Whether the suggestion bar height is compared (regular iPhones never compensate the bar, so it must stay fixed).
        var checksBar = false
        /// On regular iPhone simulators after a globe switch, the host adds a 17pt platter strip above Aere's view:
        /// still require a measurable edge, constrain the first departure from `first` to 0pt or +17pt, and keep
        /// every later post-globe reading and re-show locked to that baseline.
        var allowsSimulatorPostGlobeStrip = false
        /// Where the numbers come from: the view's frame, the platter's top and the edges it was chosen from.
        var geometry = ""
        var description: String {
            func f(_ v: CGFloat?) -> String { v.map { String(format: "%.2f", $0) } ?? "nil" }
            let mode = !checksVisible ? " (grid only)" : (allowsSimulatorPostGlobeStrip ? " (0/+17pt strip, grid+bar)" : "")
            return "\(context): width \(f(width)) visible \(f(visibleHeight)) grid \(f(gridHeight)) bar \(f(barHeight)) " +
                "platter->row1 \(f(platterToFirstRow))\(mode) | \(geometry)"
        }
    }

    private func read(_ keyboard: LiveKeyboard, _ context: String, screenshot: Bool = false) -> Reading? {
        guard keyboard.waitForKeys(timeout: 12) else { return nil }
        // The frames settle before the keyboard has faded in (back in the app): measure the pixels once it has.
        Thread.sleep(forTimeInterval: 1.0)
        guard let frames = keyboard.frames(), let gridTop = frames.gridTop else { return nil }
        let keys = frames.keyNames.compactMap { frames.key($0) }
        let bottom = keys.map(\.maxY).max() ?? 0
        let width = (keys.map(\.maxX).max() ?? 0) - (keys.map(\.minX).min() ?? 0)
        let geometry = KeyboardGeometry.measure(frames)
        if screenshot || geometry.platterTop == nil { keyboard.attach(geometry.pixels.image, name: "\(geometry.platterTop == nil ? "no-platter" : "reading")-\(context)") }
        return Reading(context: "\(orientationLabel(keyboard.app)) \(context)", visibleHeight: geometry.platterTop.map { bottom - $0 },
                       gridHeight: bottom - gridTop, barHeight: gridTop - frames.view.minY,
                       platterToFirstRow: geometry.platterToFirstRow, width: width, geometry: geometry.description)
    }

    /// All readings of one orientation agree (the visible height to a point: the platter's top edge is a soft
    /// gradient).
    private func assertSame(_ readings: [Reading], _ label: String, file: StaticString = #filePath, line: UInt = #line) {
        let summary = readings.map(\.description).joined(separator: "\n")
        add(XCTAttachment(string: "\(label) [\(KeyboardTestConfiguration.current)]\n\(summary)"))
        print("HEIGHTS \(label) [\(KeyboardTestConfiguration.current)]\n\(summary)\nEND HEIGHTS")
        guard let first = readings.first else { return XCTFail("\(label): no readings", file: file, line: line) }
        var postGlobeBaseline: CGFloat?
        for reading in readings.dropFirst() {
            XCTAssertEqual(reading.gridHeight, first.gridHeight, accuracy: 0.5,
                           "\(label): key grid height changed (\(reading.context))\n\(summary)", file: file, line: line)
            if reading.checksBar {
                XCTAssertEqual(reading.barHeight, first.barHeight, accuracy: 0.5,
                               "\(label): suggestion bar height changed (\(reading.context))\n\(summary)", file: file, line: line)
            }
            guard reading.checksVisible else { continue }
            guard let visible = reading.visibleHeight, let firstVisible = first.visibleHeight else {
                XCTFail("\(label): could not measure the platter (\(reading.context))\n\(summary)", file: file, line: line)
                continue
            }
            if reading.allowsSimulatorPostGlobeStrip {
                if let baseline = postGlobeBaseline {
                    XCTAssertEqual(visible, baseline, accuracy: 1.0,
                                   "\(label): visible keyboard height changed after the globe (\(reading.context))\n\(summary)",
                                   file: file, line: line)
                } else {
                    postGlobeBaseline = visible
                    let delta = visible - firstVisible
                    XCTAssertTrue(abs(delta) <= 1.0 || abs(delta - 17.0) <= 1.0,
                                  "\(label): post-globe visible height departed from initial by \(String(format: "%.2f", delta))pt " +
                                  "(expected 0pt or the documented 17pt simulator strip) (\(reading.context))\n\(summary)",
                                  file: file, line: line)
                }
            } else {
                XCTAssertEqual(visible, firstVisible, accuracy: 1.0,
                               "\(label): visible keyboard height changed (\(reading.context))\n\(summary)",
                               file: file, line: line)
            }
        }
    }

    private func orientationLabel(_ app: XCUIApplication) -> String {
        let frame = app.windows.firstMatch.frame
        return frame.width > frame.height ? "landscape" : "portrait"
    }

    /// Aere's Try It field: dismiss (drag the page down) and re-show (tap the field) ten times.
    func testHeightIsTheSameAfterDismissAndReshow() throws {
        let keyboard = LiveKeyboard.launch(self, prefill: "Go")
        var readings: [Reading] = []
        if let first = read(keyboard, "first") { readings.append(first) }
        for round in 1...10 {
            keyboard.dismiss()
            keyboard.reshow()
            if let reading = read(keyboard, "reshow \(round)") { readings.append(reading) }
        }
        XCTAssertEqual(readings.count, 11, "every appearance was read")
        assertSame(readings, "dismiss + reshow")
    }

    /// Dismiss + re-show in portrait AND landscape: the unfolded Duo opens in landscape, so the test above never
    /// re-showed it in portrait, where the host lays the view out at its own default height first (E2E run on
    /// 76e5347: the bar grew 5pt after the first re-show there).
    func testHeightIsTheSameAfterDismissAndReshowInBothOrientations() throws {
        let keyboard = LiveKeyboard.launch(self, prefill: "Go")
        addTeardownBlock { XCUIDevice.shared.orientation = .portrait }
        for orientation in [UIDeviceOrientation.portrait, .landscapeLeft] {
            // A keyboard read while it is still turning measures mid-animation (closed Duo: 174pt for 213). The
            // rotation itself is `testHeightIsTheSameAcrossAppSwitchesAndRotations`'s; here only the re-shows count.
            let readFirst = XCUIDevice.shared.orientation == orientation
            XCUIDevice.shared.orientation = orientation
            Thread.sleep(forTimeInterval: 1.5)
            if !keyboard.waitForKeys(timeout: 3) {
                // The turn changed Home's layout and closed the keyboard (a regular iPhone's landscape Home puts the
                // field in another column, out of view): focus the field again (`reshow` scrolls to it). That
                // appearance can still be settling too (unfolded Duo: 204pt for 247), so it isn't read either.
                keyboard.reshowIfClosedByTheApp("turned to \(orientation.rawValue)")
            }
            var readings: [Reading] = []
            if readFirst, let first = read(keyboard, "first") { readings.append(first) }
            for round in 1...4 {
                keyboard.dismiss()
                keyboard.reshow()
                if let reading = read(keyboard, "reshow \(round)") { readings.append(reading) }
            }
            XCTAssertEqual(readings.count, readFirst ? 5 : 4, "every appearance was read")
            assertSame(readings, "dismiss + reshow, orientation \(orientation.rawValue)")
        }
    }

    /// A Notes-like full-screen text view (like Messages): rotate back and forth three times with the keyboard up,
    /// then leave the app and come back ten times in landscape and in portrait (the keyboard is presented again each
    /// time).
    ///
    /// Regular iPhone simulator: once the app has come back from the background, the host draws the keyboard washed
    /// out under a platter 17pt taller than the keyboard, for the rest of the app's session (the keys still type;
    /// the extension gets an ordinary appearance in a new text session and can't tell). Seen on 34f3c75 as well; the
    /// unfolded and closed Duo don't do it. There only the key grid is compared after the app came back.
    func testHeightIsTheSameAcrossAppSwitchesAndRotations() throws {
        let device = XCUIDevice.shared
        let startOrientation = device.orientation
        addTeardownBlock { device.orientation = startOrientation; Thread.sleep(forTimeInterval: 1.5) }
        device.orientation = .portrait
        Thread.sleep(forTimeInterval: 1.5)
        let app = XCUIApplication()
        app.launchArguments = ["--notes-test", "--prefill-text", "Go", "--no-model-download", "--skip-onboarding"]
        app.launch()
        let keyboard = LiveKeyboard(app: app, test: self)
        XCTAssertTrue(app.textViews["notesTestField"].waitForExistence(timeout: 6), "the Notes-like page")
        XCTAssertTrue(keyboard.waitForKeys(timeout: 15), "the Aere keyboard is up (scripts/prepare-sim.sh)")

        var byOrientation: [String: [Reading]] = [:]
        var resumed = false
        func record(_ context: String) {
            if var reading = read(keyboard, context) {
                reading.checksVisible = !(resumed && KeyboardTestConfiguration.current == .iPhone)
                byOrientation[String(reading.context.prefix { $0 != " " }), default: []].append(reading)
            } else {
                keyboard.screenshot("no-keyboard-\(context.replacingOccurrences(of: " ", with: "-"))")
                XCTFail("\(context): the keyboard must be up")
            }
        }
        func cycles(_ label: String) {
            record("\(label) first")
            for round in 1...10 {
                device.press(.home)
                Thread.sleep(forTimeInterval: 1)
                app.activate()
                resumed = true
                record("\(label) back in the app \(round)")
            }
        }
        func turn(_ orientation: UIDeviceOrientation) {
            device.orientation = orientation
            Thread.sleep(forTimeInterval: 2)
        }

        record("first")
        for round in 1...3 {
            turn(.landscapeLeft)
            record("rotation \(round)")
            turn(.portrait)
            record("rotation \(round)")
        }
        turn(.landscapeLeft)
        cycles("landscape")
        turn(.portrait)
        cycles("portrait")

        for (label, readings) in byOrientation.sorted(by: { $0.key < $1.key }) {
            XCTAssertGreaterThanOrEqual(readings.count, 14, "\(label): every appearance was read")
            assertSame(readings, label)
        }
    }

    /// Globe to Apple's keyboard and back to Aere (another keyboard's height in between), five times.
    ///
    /// Regular iPhone simulator: after a globe round trip to Apple's keyboard and back, the host draws 17pt more
    /// platter above Aere's view (visible height 252 -> 269, see `docs/TODO.md` and `KeyboardLayoutData.swift`) for
    /// the rest of the session; a fresh launch returns to 252. Aere intentionally leaves regular iPhones uncompensated
    /// (`platterShortfall == 0`, because compensating squeezed the bar on a real iPhone 17 Pro). So on `.iPhone`,
    /// post-globe readings still require a measurable platter, allow only 0pt or the documented +17pt departure on the
    /// first post-globe reading, lock every subsequent post-globe reading and re-show to that baseline, and verify
    /// Aere's own key grid and suggestion bar heights across all 9 readings; `first` vs `app launched again` and all
    /// Duo readings still verify the full visible height directly.
    func testHeightIsTheSameAfterTheGlobeAndBack() throws {
        let keyboard = LiveKeyboard.launch(self, prefill: "Go")
        let app = keyboard.app
        let springboard = XCUIApplication(bundleIdentifier: "com.apple.springboard")
        let isPhone = KeyboardTestConfiguration.current == .iPhone
        var readings: [Reading] = []
        func record(_ source: LiveKeyboard, _ context: String, afterGlobe: Bool) {
            guard var reading = read(source, context, screenshot: true) else { return }
            reading.checksVisible = true
            reading.allowsSimulatorPostGlobeStrip = afterGlobe && isPhone
            reading.checksBar = isPhone
            readings.append(reading)
        }
        record(keyboard, "first", afterGlobe: false)
        for round in 1...5 {
            if keyboard.key("globe").exists {
                keyboard.tapKey("globe", wait: 1.0)
            } else {
                // Face ID iPhones draw the globe in the chin below the keyboard.
                app.coordinate(withNormalizedOffset: CGVector(dx: 0, dy: 1)).withOffset(CGVector(dx: 43, dy: -37)).tap()
                Thread.sleep(forTimeInterval: 1)
            }
            guard keyboard.key("q").waitForNonExistence(timeout: 3) else {
                XCTFail("round \(round): the globe must switch away from Aere")
                continue
            }
            for _ in 0..<4 where !keyboard.key("q").exists {
                for target in [app, springboard] where target.buttons["Continue"].exists { target.buttons["Continue"].tap() }
                if let next = [app.buttons["Next keyboard"], springboard.buttons["Next keyboard"]].first(where: { $0.exists }) {
                    next.tap()
                } else {
                    app.coordinate(withNormalizedOffset: CGVector(dx: 0, dy: 1)).withOffset(CGVector(dx: 43, dy: -37)).tap()
                }
                _ = keyboard.key("q").waitForExistence(timeout: 2)
            }
            record(keyboard, "globe and back \(round)", afterGlobe: true)
        }
        for round in 1...2 {
            keyboard.dismiss()
            keyboard.reshow()
            record(keyboard, "re-shown after the globe \(round)", afterGlobe: true)
        }
        // The app launched again (a new host session, which starts without the strip change): the same height.
        let relaunched = LiveKeyboard.launch(self, prefill: "Go")
        record(relaunched, "app launched again", afterGlobe: false)
        XCTAssertEqual(readings.count, 9, "every appearance was read")
        assertSame(readings, "globe and back")
    }

    /// iPhone Duo: fold and unfold with the keyboard up, and dismiss + re-show after each: one height per posture.
    func testHeightIsTheSameAfterFoldingAndUnfolding() throws {
        guard let hinge = XCUIDevice.shared.hinge else { throw XCTSkip("Only the iPhone Duo folds") }
        let start = hinge.angle
        addTeardownBlock { hinge.angle = start; Thread.sleep(forTimeInterval: 2) }
        let keyboard = LiveKeyboard.launch(self, prefill: "Go")
        var byPosture: [String: [Reading]] = [:]
        func record(_ context: String) {
            let posture = KeyboardTestConfiguration.current.rawValue
            if let reading = read(keyboard, "\(posture) \(context)", screenshot: true) { byPosture[posture, default: []].append(reading) }
        }
        record("first")
        for round in 1...3 {
            for angle in [start > .pi / 2 ? 0 : CGFloat.pi, start] {
                hinge.angle = angle
                Thread.sleep(forTimeInterval: 2.5)
                keyboard.reshowIfClosedByTheApp("hinge round \(round)")
                record("after the hinge \(round)")
                keyboard.dismiss()
                keyboard.reshow()
                record("re-shown \(round)")
            }
        }
        for (posture, readings) in byPosture.sorted(by: { $0.key < $1.key }) { assertSame(readings, posture) }
    }
}
