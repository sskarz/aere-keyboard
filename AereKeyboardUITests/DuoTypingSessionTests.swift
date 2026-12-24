import XCTest

/// Types on the live keyboard the way two thumbs do (small drags, quick taps) in every unfolded iPhone Duo layout,
/// before and after everything that rebuilds or re-presents the keyboard, and reports what each tap produced. The cases
/// `portrait` and `landscape` are the one keyboard of an iPhone or of the closed Duo.
///
/// Opt-in: it takes minutes and changes the ••• menu's Split / Full choice.
///
///     TEST_RUNNER_AERE_TYPING_SESSION=1 TEST_RUNNER_DUO_POSTURE=open \
///     TEST_RUNNER_AERE_SESSION_CASES="landscape-split portrait-full" \
///     TEST_RUNNER_AERE_SESSION_STEPS="fresh fold rotate" \
///     TEST_RUNNER_AERE_SESSION_OUT=<folder> xcodebuild test-without-building … \
///       -only-testing:AereKeyboardUITests/DuoTypingSessionTests
///
/// Turn autocorrect off in the App Group first, so the field shows exactly what the keys typed. With the touch trace on
/// (`diagnostics.touchTelemetryEnabled`), `log stream` shows the key each tap hit and why any swipe began.
@MainActor
final class DuoTypingSessionTests: XCTestCase {
    private var environment: [String: String] { ProcessInfo.processInfo.environment }
    private var keyboard: LiveKeyboard!
    private var fingers: SyntheticFingers!
    private var caseName = ""
    private var random = SeededRandom(seed: 20261223)
    private var lines: [String] = []

    override func setUp() async throws {
        try await super.setUp()
        continueAfterFailure = true
        guard environment["AERE_TYPING_SESSION"] != nil else {
            throw XCTSkip("set TEST_RUNNER_AERE_TYPING_SESSION=1 to run the live typing session")
        }
        DuoPosture.applyRequested()
    }

    private func list(_ name: String, _ fallback: String) -> [String] {
        (environment[name] ?? fallback).split(whereSeparator: { $0 == " " || $0 == "," }).map(String.init)
    }

    func testTypingInEveryUnfoldedLayout() throws {
        guard let synth = SyntheticFingers() else { throw XCTSkip("no event synthesizer in this Xcode") }
        fingers = synth
        let steps = list("AERE_SESSION_STEPS", "fresh fold foldHidden rotate globe appSwitch emoji menu dismissMidSwipe")
        for name in list("AERE_SESSION_CASES", "landscape-split landscape-full portrait-full portrait-split") {
            caseName = name
            launch()
            keyboard.requireAere()
            if let hinge = XCUIDevice.shared.hinge, abs(hinge.angle - ownAngle) > 0.1 {
                hinge.angle = ownAngle
                Thread.sleep(forTimeInterval: 2.5)
            }
            XCTAssertTrue(turnDisplay(keyboard.app, landscape: name.hasPrefix("landscape")), "\(name): the display turns")
            keyboard.reshowIfClosedByTheApp("\(name) start")
            if isUnfoldedCase { choose(name.hasSuffix("split") ? "split" : "full") }
            guard calibrate() else { XCTFail("\(name): no finger reached the keys"); continue }
            for step in steps {
                perform(step)
                check(step)
            }
        }
        report("done")
    }

    /// Which gesture shapes keep their timing on the way to the keyboard (read `held=` in the touch trace).
    func testWhichGesturesKeepTheirTiming() throws {
        guard let synth = SyntheticFingers() else { throw XCTSkip("no event synthesizer in this Xcode") }
        fingers = synth
        caseName = "timing"
        launch()
        guard calibrate(), let frames = keyboard.frames() else { return XCTFail("no finger reached the keys") }
        func tap(_ key: String, _ start: TimeInterval, moves: Int) -> SyntheticFingers.Finger {
            let k = frames.key(key) ?? .zero, c = CGPoint(x: k.midX, y: k.midY)
            var finger = SyntheticFingers.Finger.tap(c, start: start, hold: 0.13)
            for i in 0..<moves { finger.samples.append((CGPoint(x: c.x + 6 * CGFloat(i + 1) / CGFloat(moves), y: c.y), start + 0.12 * Double(i + 1) / Double(moves))) }
            return finger
        }
        let word = "themanyvoices".map(String.init)
        for (name, gesture) in [
            ("one tap, one move", [tap("t", 0, moves: 1)]),
            ("one tap, nine moves", [tap("t", 0, moves: 9)]),
            ("two overlapping, still", [tap("t", 0, moves: 0), tap("h", 0.1, moves: 0)]),
            ("two overlapping, one move", [tap("t", 0, moves: 1), tap("h", 0.1, moves: 1)]),
            ("four in turn, still", (0..<4).map { tap(word[$0], Double($0) * 0.2, moves: 0) }),
            ("thirteen overlapping, still", word.indices.map { tap(word[$0], Double($0) * 0.1, moves: 0) }),
            ("thirteen overlapping, one move", word.indices.map { tap(word[$0], Double($0) * 0.1, moves: 1) }),
        ] {
            let before = keyboard.value, began = Date()
            fingers.play(gesture)
            let took = Date().timeIntervalSince(began)
            Thread.sleep(forTimeInterval: 0.6)
            report(String(format: "%@: took %.2f s, typed %@", name, took, String(keyboard.value.dropFirst(before.count))))
        }
    }

    /// The same taps, drags and swipes on Apple's keyboard in the same field, for comparison: what a small slide types,
    /// whether pulling a key down types a symbol, whether swipe typing works, and what a held letter looks like. Records
    /// only; nothing here can fail Aere. `com.apple.keyboard.preferences` decides whether Apple's keyboard is split.
    func testAppleKeyboardWithTheSameFingers() throws {
        guard let synth = SyntheticFingers() else { throw XCTSkip("no event synthesizer in this Xcode") }
        fingers = synth
        for name in list("AERE_SESSION_CASES", "landscape portrait") {
            caseName = "apple-\(name)"
            launch()
            XCTAssertTrue(turnDisplay(keyboard.app, landscape: name.hasPrefix("landscape")), "\(name): the display turns")
            keyboard.reshowIfClosedByTheApp("\(caseName) start")
            let app = keyboard.app
            for _ in 0..<4 where keyboard.key("q").exists {
                guard let globe = keyboard.frames()?.key("globe") else { break }
                keyboard.tap(CGPoint(x: globe.midX, y: globe.midY), wait: 1.5)
            }
            guard app.keyboards.keys["q"].waitForExistence(timeout: 4) else { report("Apple's keyboard did not come up; Aere's q \(keyboard.key("q").exists), globe \(String(describing: keyboard.frames()?.key("globe")))"); continue }
            // The split keyboard has g and v twice; the merged one lists them twice in the same place.
            var keys: [String: [CGRect]] = [:]
            for letter in KeyboardFrames.letters {
                for key in app.keyboards.keys.matching(identifier: letter).allElementsBoundByIndex {
                    let frame = key.frame
                    if !(keys[letter] ?? []).contains(frame) { keys[letter, default: []].append(frame) }
                }
            }
            let split = (keys["g"]?.count ?? 0) > 1
            report("Apple's keyboard \(app.keyboards.firstMatch.frame.integral) split \(split) q \(keys["q"]?.first ?? .null) "
                   + "m \(keys["m"]?.first ?? .null) g \(keys["g"] ?? [])")
            keyboard.screenshot(caseName)
            func centre(_ letter: String) -> CGPoint { keys[letter]?.first.map { CGPoint(x: $0.midX, y: $0.midY) } ?? .zero }
            guard calibrate(on: centre("h"), centre("q"), centre("m")) else { continue }
            for letter in ["m", "t", "p"] { holdForPicture(centre(letter), "\(caseName)-\(letter)-held") }
            for key in ["space", "shift", "delete", "Return"] {
                let element = app.keyboards.descendants(matching: .any)[key].firstMatch
                if element.exists { holdForPicture(CGPoint(x: element.frame.midX, y: element.frame.midY), "\(caseName)-\(key)-held") }
            }

            func play(_ label: String, _ wanted: String, _ paths: [SyntheticFingers.Finger]) {
                let before = keyboard.value
                fingers.play(paths)
                Thread.sleep(forTimeInterval: 0.8)
                let after = keyboard.value
                report("\(label): wanted \(wanted) typed \(after.hasPrefix(before) ? String(after.dropFirst(before.count)) : "?\(after)")")
            }
            let letters = KeyboardFrames.letters
            for (label, range) in [("drift 3-12", 3.0...12), ("drift 12-20", 12...20)] {
                play(label, letters.joined(), letters.enumerated().map {
                    .tap(centre($1), start: Double($0) * 0.2, hold: 0.09, drift: drift(range))
                })
            }
            play("m drift 3-20", String(repeating: "m", count: 16), (0..<16).map {
                .tap(centre("m"), start: Double($0) * 0.25, hold: 0.09, drift: drift(3...20))
            })
            let sentence = "themanyvoicesgavemeamomentofgiving".map(String.init)
            play("fast", sentence.joined(), sentence.enumerated().map {
                .tap(centre($1), start: Double($0) * 0.1, hold: 0.09, drift: drift(2...10))
            })
            for pull in [20.0, 30, 45] {
                play("pulled down \(Int(pull)) pt", "m k", [
                    .tap(centre("m"), start: 0, hold: 0.15, drift: CGVector(dx: 0, dy: pull)),
                    .tap(centre("k"), start: 0.6, hold: 0.15, drift: CGVector(dx: 0, dy: pull)),
                ])
            }
            for word in ["hello", "people", "keyboard", "were", "pool"] { // the last two stay on one half of a split keyboard
                play("swiped", word, [.path(word.map { centre(String($0)) }, start: 0, duration: 0.16 * Double(word.count))])
            }
            sweep(from: centre("g"), "g", to: centre("v"), "v")
            // Not below m: that is Apple's microphone key.
            sweep(from: centre("b"), "b", to: CGPoint(x: centre("b").x, y: 2 * centre("b").y - centre("h").y), "the row below")
            sweep(from: centre("d"), "d", to: centre("f"), "f")
            keyboard.screenshot("\(caseName)-after")
            returnFromAppleKeyboard()
        }
        report("done")
    }

    /// Opens the app's test field with Aere up. iOS can fall back to Apple's keyboard when it ended the extension's
    /// last process slowly, which would otherwise spend the whole session on the wrong keyboard.
    private func launch() {
        let app = XCUIApplication()
        app.launchArguments = ["--focus-test-field", "--skip-onboarding", "--prefill-text", "Go"]
        app.launch()
        keyboard = LiveKeyboard(app: app, test: self)
        XCTAssertTrue(keyboard.field.waitForExistence(timeout: 6), "Live Test Field must appear")
        if !keyboard.key("q").waitForExistence(timeout: 5) {
            report("Apple's keyboard came up instead of Aere: switching with the globe")
            returnFromAppleKeyboard()
        }
    }

    /// Taps on the line between two keys, a sixteenth of the way further each time, and what each typed: where one key's
    /// area ends and the next begins. Run on both keyboards, so the borders can be compared in screen points.
    private func sweep(from start: CGPoint, _ first: String, to end: CGPoint, _ second: String) {
        var typed: [String] = []
        for step in 0...16 {
            let f = CGFloat(step) / 16
            let point = CGPoint(x: start.x + (end.x - start.x) * f, y: start.y + (end.y - start.y) * f)
            let before = keyboard.value
            fingers.play([.tap(point, start: 0, hold: 0.06)])
            Thread.sleep(forTimeInterval: 0.25)
            let after = keyboard.value
            let text = after.hasPrefix(before) ? String(after.dropFirst(before.count)) : "?"
            typed.append(String(format: "%.0f,%.0f:", point.x, point.y) + (text.isEmpty ? "-" : text.replacingOccurrences(of: " ", with: "_")))
        }
        report("sweep \(first) to \(second): \(typed.joined(separator: " "))")
    }

    /// A picture while a finger rests on `point` (the letter's pop-up).
    private func holdForPicture(_ point: CGPoint, _ name: String) {
        let held = fingers.start([.tap(point, start: 0, hold: 1.6)])
        Thread.sleep(forTimeInterval: 0.35)
        keyboard.screenshot(name)
        _ = XCTWaiter.wait(for: [held], timeout: 10)
        Thread.sleep(forTimeInterval: 0.4)
    }

    // MARK: - Pictures to look at

    /// The keyboard at rest, with keys held, its other pages and the suggestions, for a person (or agent) to look at.
    /// Run it once per appearance (`simctl ui <udid> appearance dark`).
    private func takePictures() {
        // Read once: the other pages have no Q to find the keyboard by.
        guard let frames = keyboard.frames() else { return XCTFail("\(caseName): no keyboard to look at") }
        func shot(_ name: String) { keyboard.screenshot("\(caseName)-look-\(name)") }
        func centre(_ key: String) -> CGPoint? { frames.key(key).map { CGPoint(x: $0.midX, y: $0.midY) } }
        func hold(_ key: String, _ seconds: TimeInterval, as name: String) {
            guard let point = centre(key) else { return report("look: no \(key) key") }
            let held = fingers.start([.tap(point, start: 0, hold: seconds + 0.9)])
            Thread.sleep(forTimeInterval: seconds)
            shot(name)
            _ = XCTWaiter.wait(for: [held], timeout: 10)
            Thread.sleep(forTimeInterval: 0.5)
        }
        shot("rest")
        // The top row's previews reach over the bar; t and p are at a split half's edge and the keyboard's.
        for key in ["t", "p", "m", "space", "shift", "delete", "return", "pageToggle"] { hold(key, 0.2, as: "held-\(key)") }
        if !keyboard.key("q").exists, let letters = centre("pageToggle") { keyboard.tap(letters, wait: 0.8) }
        for key in ["e", "o"] { hold(key, 1, as: "accents-\(key)") }
        // Enough before "hel" that a held delete doesn't empty the field.
        for letter in "themanyvoicesgavemeamoment".map(String.init) + ["space", "h", "e", "l"] { if let point = centre(letter) { keyboard.tap(point) } }
        Thread.sleep(forTimeInterval: 0.6)
        shot("suggestions")
        let before = keyboard.value.count
        if let delete = centre("delete") { fingers.play([.tap(delete, start: 0, hold: 1)]) }
        Thread.sleep(forTimeInterval: 0.5)
        report("look: delete held 1 s took \(before - keyboard.value.count) characters away")
        if let numbers = centre("pageToggle") {
            keyboard.tap(numbers, wait: 0.8)
            shot("numbers")
            keyboard.tap(numbers, wait: 0.8)
        }
        if !keyboard.key("q").exists { XCTFail("\(caseName): 123 twice comes back to the letters") }
    }

    /// Autocorrect must be on: a misspelled word before a space, a return and a period, and what delete makes of it.
    private func reportCorrections() {
        guard let frames = keyboard.frames() else { return XCTFail("\(caseName): no keyboard to correct with") }
        func type(_ keys: [String]) {
            for key in keys {
                guard let frame = frames.key(key) else { return report("corrections: no \(key) key") }
                keyboard.tap(CGPoint(x: frame.midX, y: frame.midY), wait: 0.35)
            }
            Thread.sleep(forTimeInterval: 0.5)
        }
        type(["space"])
        // Two words: delete after the first correction undoes it, and Aere doesn't correct that word again.
        for (name, end, word) in [("a space", "space", "worlf"), ("return", "return", "freinds")] {
            let before = keyboard.value
            type(["t", "h", "e", "space"] + word.map(String.init))
            Thread.sleep(forTimeInterval: 3)
            let waited = keyboard.value
            type([end])
            let ended = keyboard.value
            keyboard.screenshot("\(caseName)-look-corrected-\(end)")
            type(["delete"])
            report("corrections: after 3 s \(waited.dropFirst(before.count).debugDescription), \(name) "
                + "\(ended.dropFirst(before.count).debugDescription), then delete \(keyboard.value.dropFirst(before.count).debugDescription)")
            type(["space"])
        }
    }

    // MARK: - Steps

    private var isUnfoldedCase: Bool { caseName.hasSuffix("split") || caseName.hasSuffix("full") }
    /// The hinge where the case's keyboard is, and the other way.
    private var ownAngle: CGFloat { isUnfoldedCase ? .pi : 0 }
    private var otherAngle: CGFloat { isUnfoldedCase ? 0 : .pi }

    /// Quick taps on `key` that are down while the hinge moves, a little later each time, there and back. The report says
    /// what each typed; the touch trace says which of them the keyboard moved under.
    private func tapDuringFolds(_ key: String) {
        guard let hinge = XCUIDevice.shared.hinge else { return report("\(key): no hinge") }
        for delay in [0.0, 0.15, 0.3, 0.45, 0.6, 0.75] {
            guard let hit = keyboard.frames()?.key(key) else { return report("no \(key) key") }
            let before = keyboard.value
            let tap = fingers.start([.tap(CGPoint(x: hit.midX, y: hit.midY), start: delay, hold: 0.35)])
            hinge.angle = otherAngle
            _ = XCTWaiter.wait(for: [tap], timeout: 10)
            Thread.sleep(forTimeInterval: 1.5)
            hinge.angle = ownAngle
            Thread.sleep(forTimeInterval: 2)
            keyboard.reshowIfClosedByTheApp("\(caseName) \(key) during a fold")
            report("\(key) down \(delay) s into a fold typed \(Self.inserted(in: before, giving: keyboard.value).debugDescription)")
        }
    }

    /// `key` stays down while the Duo folds and unfolds, or turns and turns back. What it typed, and that the letters still
    /// work after it; the touch trace says whether iOS cancelled the touch and whether a word swipe began.
    private func hold(_ key: String, whileTurning: Bool) {
        guard let hit = keyboard.frames()?.key(key) else { return report("hold: no \(key) key") }
        let before = keyboard.value
        let down = fingers.start([.tap(CGPoint(x: hit.midX, y: hit.midY), start: 0, hold: 3.5)])
        Thread.sleep(forTimeInterval: 0.3)
        if whileTurning {
            // The inner display lies sideways when the device is upright.
            XCUIDevice.shared.orientation = caseName.hasPrefix("landscape") == isUnfoldedCase ? .landscapeLeft : .portrait
        } else {
            XCUIDevice.shared.hinge?.angle = otherAngle
        }
        _ = XCTWaiter.wait(for: [down], timeout: 12)
        Thread.sleep(forTimeInterval: 1)
        let after = keyboard.value, window = keyboard.app.windows.firstMatch.frame.size
        keyboard.screenshot("\(caseName)-hold-\(key)-\(whileTurning ? "turned" : "folded")")
        if whileTurning {
            turnDisplay(keyboard.app, landscape: caseName.hasPrefix("landscape"))
        } else {
            XCUIDevice.shared.hinge?.angle = ownAngle
            Thread.sleep(forTimeInterval: 2.5)
        }
        keyboard.reshowIfClosedByTheApp("\(caseName) hold \(key)")
        report("\(key) held through a \(whileTurning ? "turn" : "fold"): text \(before.count) -> \(after.count) characters, "
            + "added \(Self.inserted(in: before, giving: after).suffix(12).debugDescription), window then \(window)")
        // Delete may have emptied the text before the cursor; the runs after this expect lowercase letters.
        if key == "delete", let m = keyboard.frames()?.key("m") { keyboard.tap(CGPoint(x: m.midX, y: m.midY)) }
    }

    /// Holds the space bar, drags, and types a letter where the cursor went; then the same to the right.
    private func dragOnSpace() {
        guard let frames = keyboard.frames(), let space = frames.key("space"), let k = frames.key("k") else { return }
        let start = CGPoint(x: space.midX, y: space.midY)
        func drag(_ dx: CGFloat) {
            var finger = SyntheticFingers.Finger.tap(start, start: 0, hold: 0.7)
            for step in 1...12 {
                finger.samples.append((CGPoint(x: start.x + dx * CGFloat(step) / 12, y: start.y), 0.7 + 0.05 * Double(step)))
            }
            finger.liftTime = 1.5
            fingers.play([finger])
            Thread.sleep(forTimeInterval: 0.4)
        }
        fingers.play([.tap(CGPoint(x: k.midX, y: k.midY), start: 0, hold: 0.07), .tap(CGPoint(x: k.midX, y: k.midY), start: 0.3, hold: 0.07)])
        Thread.sleep(forTimeInterval: 0.4)
        let before = keyboard.value
        func typeAtCursor() -> Int? {
            let old = keyboard.value
            guard let h = frames.key("h") else { return nil }
            fingers.play([.tap(CGPoint(x: h.midX, y: h.midY), start: 0, hold: 0.07)])
            Thread.sleep(forTimeInterval: 0.4)
            let new = keyboard.value
            XCTAssertEqual(new.count, old.count + 1, "\(caseName): the space bar's trackpad types nothing itself")
            return zip(new.reversed(), old.reversed()).prefix { $0 == $1 }.count
        }
        drag(0)
        let still = typeAtCursor()
        drag(-60)
        let left = typeAtCursor()
        drag(60)
        let right = typeAtCursor()
        report("space bar trackpad: characters after the cursor: held still \(still ?? -1), 60 pt left \(left ?? -1), "
            + "back 60 pt \(right ?? -1); text \(before.count) -> \(keyboard.value.count)")
        XCTAssertEqual(still, 0, "\(caseName): holding still moves nothing")
        XCTAssertGreaterThan(left ?? 0, 0, "\(caseName): the cursor goes left")
        XCTAssertLessThan(right ?? 99, left ?? 0, "\(caseName): and right again")
        drag(200) // to the end, for the steps after this one
    }

    private func perform(_ step: String) {
        let hinge = XCUIDevice.shared.hinge, app = keyboard.app
        switch step {
        case "spaceDuringFold": tapDuringFolds("space")
        case "periodDuringFold": tapDuringFolds(".")
        case "mDuringFold": tapDuringFolds("m")
        case "trackpad": dragOnSpace()
        case "holdInFold": for key in ["m", "space", "delete"] { hold(key, whileTurning: false) }
        case "holdInTurn": for key in ["m", "space", "delete"] { hold(key, whileTurning: true) }
        case "looks": takePictures()
        case "corrections": reportCorrections()
        case "fresh": break
        case "fold":
            hinge?.angle = otherAngle
            Thread.sleep(forTimeInterval: 2.5)
            hinge?.angle = ownAngle
            Thread.sleep(forTimeInterval: 2.5)
        case "foldFingerDown":
            // A thumb rests on m while the Duo folds and unfolds.
            if let m = keyboard.frames()?.key("m") {
                let down = fingers.start([.tap(CGPoint(x: m.midX, y: m.midY), start: 0, hold: 4)])
                Thread.sleep(forTimeInterval: 0.6)
                hinge?.angle = otherAngle
                Thread.sleep(forTimeInterval: 1.5)
                hinge?.angle = ownAngle
                _ = XCTWaiter.wait(for: [down], timeout: 12)
                Thread.sleep(forTimeInterval: 2)
            }
        case "foldHidden":
            keyboard.dismiss()
            hinge?.angle = otherAngle
            Thread.sleep(forTimeInterval: 2.5)
            hinge?.angle = ownAngle
            Thread.sleep(forTimeInterval: 2.5)
        case "rotate":
            let landscape = caseName.hasPrefix("landscape")
            turnDisplay(app, landscape: !landscape)
            keyboard.reshowIfClosedByTheApp("\(caseName) turned away")
            turnDisplay(app, landscape: landscape)
        case "globe":
            if let globe = keyboard.frames()?.key("globe") {
                keyboard.tap(CGPoint(x: globe.midX, y: globe.midY), wait: 1.5)
                report("globe: host \(app.state == .runningForeground ? "running" : "NOT running, state \(app.state.rawValue)")")
                keyboard.screenshot("\(caseName)-apple-after-globe")
                returnFromAppleKeyboard()
            }
        case "appSwitch":
            XCUIDevice.shared.press(.home)
            Thread.sleep(forTimeInterval: 1.5)
            app.activate()
            Thread.sleep(forTimeInterval: 1.5)
        case "emoji":
            if let emoji = keyboard.frames()?.key("emoji") {
                keyboard.tap(CGPoint(x: emoji.midX, y: emoji.midY), wait: 1.2)
                if let abc = KeyboardFrames.read(app)?.elements["emoji.abc"] {
                    keyboard.tap(CGPoint(x: abc.midX, y: abc.midY), wait: 1)
                }
            } else {
                report("emoji: no emoji key")
            }
        case "menu":
            guard isUnfoldedCase else { break }
            let split = caseName.hasSuffix("split")
            choose(split ? "full" : "split")
            choose(split ? "split" : "full")
        case "dismissMidSwipe", "foldMidSwipe":
            // The app goes away, or the Duo folds, while a finger is still drawing a word.
            if let frames = keyboard.frames(), let h = frames.key("h"), let e = frames.key("e"), let l = frames.key("l"),
               let o = frames.key("o") {
                let path = [h, e, l, o, l, e, l, o].map { CGPoint(x: $0.midX, y: $0.midY) }
                let swipe = fingers.start([.path(path, start: 0, duration: 3)])
                Thread.sleep(forTimeInterval: 0.8)
                // Not the Home button: XCUITest refuses it while a gesture plays.
                let settings = XCUIApplication(bundleIdentifier: "com.apple.Preferences")
                if step == "foldMidSwipe" { hinge?.angle = otherAngle } else { settings.activate() }
                _ = XCTWaiter.wait(for: [swipe], timeout: 10)
                Thread.sleep(forTimeInterval: 1)
                if step == "foldMidSwipe" { hinge?.angle = ownAngle } else { app.activate() }
                Thread.sleep(forTimeInterval: 2)
                if keyboard.key("q").exists { keyboard.screenshot("\(caseName)-\(step)-back") }
            }
        default:
            XCTFail("unknown step \(step)")
        }
        keyboard.reshowIfClosedByTheApp("\(caseName) \(step)")
    }

    private func returnFromAppleKeyboard() {
        let springboard = XCUIApplication(bundleIdentifier: "com.apple.springboard")
        for _ in 0..<5 where !keyboard.key("q").exists {
            for target in [keyboard.app, springboard] where target.buttons["Continue"].exists { target.buttons["Continue"].tap() }
            if let next = [keyboard.app.buttons["Next keyboard"], springboard.buttons["Next keyboard"]].first(where: { $0.exists }) {
                next.tap()
            }
            _ = keyboard.key("q").waitForExistence(timeout: 2)
        }
    }

    /// ••• › Split or Full. Read through `KeyboardFrames`: a resolved SwiftUI element's frame can come back in the
    /// extension's own coordinates.
    private func choose(_ chip: String) {
        func element(_ identifier: String) -> CGRect? {
            let deadline = Date().addingTimeInterval(3)
            repeat {
                if let frame = KeyboardFrames.read(keyboard.app)?.elements[identifier] { return frame }
                Thread.sleep(forTimeInterval: 0.3)
            } while Date() < deadline
            return nil
        }
        guard let more = element("keyboard.more") else { return XCTFail("\(caseName): the ••• button") }
        keyboard.tap(CGPoint(x: more.midX, y: more.midY), wait: 0.8)
        guard let button = element("keyboard.more.\(chip)") else { return XCTFail("\(caseName): the \(chip) chip") }
        keyboard.tap(CGPoint(x: button.midX, y: button.midY), wait: 1)
        _ = keyboard.waitForKeys()
    }

    /// Finds the orientation the synthesizer's points must be given in: the one where a tap on h types h.
    private func calibrate() -> Bool {
        guard let h = keyboard.frames()?.key("h") else { return false }
        guard let q = keyboard.frames()?.key("q"), let m = keyboard.frames()?.key("m") else { return false }
        return calibrate(on: CGPoint(x: h.midX, y: h.midY), CGPoint(x: q.midX, y: q.midY), CGPoint(x: m.midX, y: m.midY))
    }

    private func calibrate(on h: CGPoint, _ q: CGPoint, _ m: CGPoint) -> Bool {
        let live = keyboard!
        fingers.oneAtATime = nil
        var before = keyboard.value
        fingers.calibrate([h, q, m]) { live.tap($0, wait: 0.4) }
        report("ordinary taps on h q m typed \(keyboard.value.dropFirst(before.count)); it had \(fingers.summary)")
        if environment["AERE_ONE_FINGER"] == nil {
            before = keyboard.value
            fingers.play([.tap(h, start: 0, hold: 0.06)])
            Thread.sleep(forTimeInterval: 0.4)
            let typed = keyboard.value.dropFirst(before.count)
            report("our tap typed \(typed.isEmpty ? "nothing" : String(typed))" + (fingers.lastError.map { ", error \($0)" } ?? ""))
            if typed == "h" { return true }
        }
        // Ordinary touches do arrive: one finger at a time, with its slide, but never two overlapping.
        fingers.oneAtATime = { finger in
            guard let first = finger.samples.first, let last = finger.samples.last, finger.samples.count < 40 else { return }
            if last.point == first.point { return live.coordinate(first.point).tap() }
            live.coordinate(first.point).press(forDuration: 0.02, thenDragTo: live.coordinate(last.point),
                                               withVelocity: XCUIGestureVelocity(rawValue: 250), thenHoldForDuration: 0)
        }
        before = keyboard.value
        keyboard.tap(h, wait: 0.4)
        let works = keyboard.value == before + "h"
        report("one finger at a time: \(works ? "works" : "does not type either")")
        return works
    }

    // MARK: - Checks

    /// `key` as in `keyboard.key.<key>`; "g.2" is the right-hand copy of g on the split keyboard.
    private struct Tap { let key: String; let drift: CGVector; let hold: TimeInterval }

    private func check(_ step: String) {
        guard let frames = keyboard.frames() else { return report("\(step): no keyboard") }
        let split = frames.key("g.2") != nil
        XCTAssertEqual(split, caseName.hasSuffix("split"), "\(caseName) \(step): the layout chosen")
        report("\(step): view \(frames.view.integral) q \(frames.key("q")?.integral ?? .null) m \(frames.key("m")?.integral ?? .null)")
        attachIfAsked("\(caseName)-\(step)")
        if step == "fresh", environment["AERE_KEYBOARD_SHOTS"] != nil, let m = frames.key("m") {
            holdForPicture(CGPoint(x: m.midX, y: m.midY), "\(caseName)-m-held")
        }

        // AERE_SESSION_RUNS picks some of them, for a shorter run.
        let runs = Set(list("AERE_SESSION_RUNS", "sweep still drift m fast"))
        if step == "fresh", runs.contains("sweep"), let g = frames.key("g"), let v = frames.key("v"), let b = frames.key("b"), let h = frames.key("h"),
           let d = frames.key("d"), let f = frames.key("f") {
            sweep(from: CGPoint(x: g.midX, y: g.midY), "g", to: CGPoint(x: v.midX, y: v.midY), "v")
            sweep(from: CGPoint(x: b.midX, y: b.midY), "b", to: CGPoint(x: b.midX, y: 2 * b.midY - h.midY), "the row below")
            sweep(from: CGPoint(x: d.midX, y: d.midY), "d", to: CGPoint(x: f.midX, y: f.midY), "f")
        }

        let copies = split ? ["g.2", "v.2"] : []
        let letters = KeyboardFrames.letters + copies
        if runs.contains("still") {
            run("\(step) still", letters.map { Tap(key: $0, drift: .zero, hold: 0.07) }, every: 0.22, frames)
        }
        if runs.contains("drift") {
            run("\(step) drift 3-12", letters.shuffled(using: &random).map { Tap(key: $0, drift: drift(3...12), hold: 0.08) },
                every: 0.2, frames)
            run("\(step) drift 12-20", letters.shuffled(using: &random).map { Tap(key: $0, drift: drift(12...20), hold: 0.09) },
                every: 0.2, frames)
        }
        if runs.contains("m") {
            run("\(step) m drift", (0..<16).map { _ in Tap(key: "m", drift: drift(3...20), hold: 0.09) }, every: 0.25, frames)
        }
        // Each tap lands the moment the one before it lifts (see `SyntheticFingers` for why they don't overlap).
        let sentence = "themanyvoicesgavemeamomentofgiving"
        guard fingers.oneAtATime == nil, runs.contains("fast") else { return attachIfAsked("\(caseName)-\(step)-after") }
        run("\(step) fast", sentence.map { Tap(key: String($0), drift: drift(2...10), hold: 0.09) }, every: 0.1, frames)
        attachIfAsked("\(caseName)-\(step)-after")
    }

    private func drift(_ range: ClosedRange<Double>) -> CGVector {
        let length = Double.random(in: range, using: &random), angle = Double.random(in: 0..<(2 * .pi), using: &random)
        return CGVector(dx: length * cos(angle), dy: length * sin(angle))
    }

    /// Plays the taps as one gesture and compares the text they typed with the keys they were aimed at.
    private func run(_ label: String, _ taps: [Tap], every gap: TimeInterval, _ frames: KeyboardFrames) {
        let before = keyboard.value
        var wanted = "", played: [SyntheticFingers.Finger] = [], aimed: [String] = []
        for (index, tap) in taps.enumerated() {
            guard let hit = frames.key(tap.key) else { XCTFail("\(caseName) \(label): no key \(tap.key)"); continue }
            wanted += tap.key.prefix(1)
            aimed.append(String(format: "%@(%.0f,%.0f)", tap.key, tap.drift.dx, tap.drift.dy))
            played.append(.tap(CGPoint(x: hit.midX, y: hit.midY), start: Double(index) * gap, hold: tap.hold, drift: tap.drift))
        }
        fingers.play(played)
        Thread.sleep(forTimeInterval: 0.6)
        let after = keyboard.value
        let typed = Self.inserted(in: before, giving: after)
        let ok = typed == wanted
        report("\(ok ? "OK  " : "FAIL") \(label): wanted \(wanted) typed \(typed)" + (ok ? "" : " taps \(aimed.joined(separator: " "))"))
        XCTAssertEqual(typed, wanted, "\(caseName) \(label)")
        if !ok { keyboard.screenshot("\(caseName)-\(label.replacingOccurrences(of: " ", with: "-"))-FAIL") }
    }

    /// What was typed, wherever the cursor was: re-focusing the field can leave it in the middle of the text.
    private static func inserted(in before: String, giving after: String) -> String {
        let added = after.count - before.count
        guard added >= 0 else { return "?\(after)" }
        let start = zip(before, after).prefix { $0 == $1 }.count
        // "ab|mm" + "m": the shared start can run past the cursor, so step back until the rest fits.
        for cut in stride(from: start, through: 0, by: -1) where after.dropFirst(cut + added) == before.dropFirst(cut) {
            return String(after.dropFirst(cut).prefix(added))
        }
        return "?\(after)"
    }

    private func attachIfAsked(_ name: String) {
        if environment["AERE_KEYBOARD_SHOTS"] != nil { keyboard.screenshot(name) }
    }

    private func report(_ line: String) {
        lines.append("[\(caseName)] \(line)")
        NSLog("SESSION [%@] %@", caseName, line)
        guard let folder = environment["AERE_SESSION_OUT"] else { return }
        try? FileManager.default.createDirectory(atPath: folder, withIntermediateDirectories: true)
        try? lines.joined(separator: "\n").write(toFile: "\(folder)/session.txt", atomically: true, encoding: .utf8)
    }
}

/// The same drifts on every run.
struct SeededRandom: RandomNumberGenerator {
    private var state: UInt64
    init(seed: UInt64) { state = seed }
    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }
}
