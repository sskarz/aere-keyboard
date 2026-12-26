import XCTest

/// Replays people's recorded swipes, whole sentences word by word, through a live keyboard: Apple's or Aere's, on whatever
/// device the test runs on. The same finger lands on the same relative spot of each, and the text each made is written out
/// for tools/train_swipe/score_replay.py. Opt-in:
///
///   TEST_RUNNER_SWIPE_COMPARE_IN=<sentences.json>    (tools/train_swipe/make_replay.py sentences; stays outside the repo)
///   TEST_RUNNER_SWIPE_COMPARE_OUT=<typed.json>
///   TEST_RUNNER_SWIPE_COMPARE_KEYBOARD=apple|aere    (apple: a simulator where Aere is not enabled)
///   [TEST_RUNNER_SWIPE_COMPARE_LIMIT=N] [TEST_RUNNER_SWIPE_COMPARE_SKIP=N] [TEST_RUNNER_DUO_POSTURE=open|closed]
///   [TEST_RUNNER_SWIPE_COMPARE_HOLD=<file>]          (while it says "hold", no new sentence starts: the Mac is busy)
///   [TEST_RUNNER_SWIPE_COMPARE_SIDEWAYS=1]           (the display wider than high; without it, higher than wide)
///
/// Run it with `-test-timeouts-enabled NO`. An output file that already holds sentences is continued, so a run can be cut
/// into parts.
///
/// XCUITest's own gestures only draw straight lines at an even speed, so the touch goes through the event classes underneath
/// them (`RecordedTouch`). They are private to XCTest, and only this test target uses them.
///
/// Swipes arrive at the speed they were recorded: 40 of 40 on the iPhone, the closed Duo and the unfolded one (2026-12-24,
/// from "SW path" in Aere's touch trace; within 5% or 20 ms). Until that day points 17 ms apart played at half speed. Each
/// word's recorded and played time is written out.
final class SwipeComparisonUITests: XCTestCase {
    private struct Swipe: Decodable {
        var word: String
        var x: [Double]
        var y: [Double]
        var t: [Double]
    }
    private struct Sentence: Decodable {
        var id: Int
        /// Which recording session it is from: an index, for score_replay.py's intervals.
        var session: Int
        var words: [Swipe]
    }
    private struct File: Decodable { var sentences: [Sentence] }

    private struct Typed: Codable {
        var id: Int
        var session: Int
        var intended: [String]
        /// 1 for a swipe, 0 for a one-letter word, which is tapped.
        var swiped: [Int]
        /// Each word's length as recorded and as played, in seconds (0 for a tapped one).
        var recorded: [Double]? = []
        var played: [Double]? = []
        /// When its first swipe began, for finding what else ran then.
        var began: Date? = Date()
        /// The field after each word, so that a word changed later still shows as it first came.
        var after: [String]
        var final: String
    }
    private struct Output: Codable {
        var keyboard: String
        var device: String
        /// Centres of q, p and z on the screen.
        var keys: [[Double]]
        var sentences: [Typed]
    }

    /// The keys the recording is laid over, on the screen.
    private struct Board {
        var q: CGPoint, p: CGPoint, z: CGPoint, space: CGPoint
        var letters: [Character: CGPoint]

        /// The recording's plane: x 0.05...0.95 from q's centre to p's, y 1/6...5/6 from the first row to the third.
        func point(_ x: Double, _ y: Double) -> CGPoint {
            CGPoint(x: q.x + CGFloat((x - 0.05) / 0.9) * (p.x - q.x), y: q.y + CGFloat((y - 1.0 / 6) / (2.0 / 3)) * (z.y - q.y))
        }
    }

    private let sideways = ProcessInfo.processInfo.environment["SWIPE_COMPARE_SIDEWAYS"] != nil

    override func setUpWithError() throws {
        continueAfterFailure = false
        DuoPosture.applyRequested()
        addTeardownBlock { XCUIDevice.shared.orientation = .portrait }
    }

    /// Turns the device until the display is as wide or high as asked (the unfolded Duo's lies sideways when upright).
    private func turn(_ app: XCUIApplication) {
        func isRight() -> Bool {
            let frame = app.windows.firstMatch.frame
            return (frame.width > frame.height) == sideways
        }
        for orientation in [UIDeviceOrientation.portrait, .landscapeLeft, .landscapeRight, .portraitUpsideDown] where !isRight() {
            XCUIDevice.shared.orientation = orientation
            Thread.sleep(forTimeInterval: 2)
        }
        XCTAssertTrue(isRight(), "the display doesn't turn")
        // Turning may close the keyboard.
        if !app.keyboards.firstMatch.waitForExistence(timeout: 3), !app.descendants(matching: .any)["keyboard.key.q"].exists { field(app).tap() }
        Thread.sleep(forTimeInterval: 1)
    }

    func testReplaySwipedSentences() throws {
        let environment = ProcessInfo.processInfo.environment
        guard let input = environment["SWIPE_COMPARE_IN"], let out = environment["SWIPE_COMPARE_OUT"],
              let keyboard = environment["SWIPE_COMPARE_KEYBOARD"] else {
            throw XCTSkip("set SWIPE_COMPARE_IN, SWIPE_COMPARE_OUT and SWIPE_COMPARE_KEYBOARD")
        }
        XCTAssertTrue(["apple", "aere"].contains(keyboard), "SWIPE_COMPARE_KEYBOARD is apple or aere")
        var sentences = try JSONDecoder().decode(File.self, from: Data(contentsOf: URL(fileURLWithPath: input))).sentences
        if let skip = environment["SWIPE_COMPARE_SKIP"].flatMap(Int.init) { sentences = Array(sentences.dropFirst(skip)) }
        if let limit = environment["SWIPE_COMPARE_LIMIT"].flatMap(Int.init) { sentences = Array(sentences.prefix(limit)) }

        var (app, board) = try launch(keyboard)
        let configuration = KeyboardTestConfiguration.current.rawValue + (sideways ? "-sideways" : "")
        let outURL = URL(fileURLWithPath: out)
        var output = Output(keyboard: keyboard, device: configuration, keys: [board.q, board.p, board.z].map { [Double($0.x), Double($0.y)] },
                            sentences: [])
        if let data = try? Data(contentsOf: outURL), let earlier = try? JSONDecoder().decode(Output.self, from: data) {
            guard earlier.keyboard == keyboard, earlier.device == configuration else {
                return XCTFail("\(out) holds \(earlier.keyboard) on \(earlier.device)")
            }
            output.sentences = earlier.sentences
        }
        let done = Set(output.sentences.map(\.id))
        for (index, sentence) in sentences.enumerated() where !done.contains(sentence.id) {
            if let hold = environment["SWIPE_COMPARE_HOLD"] {
                while (try? String(contentsOfFile: hold, encoding: .utf8))?.hasPrefix("hold") == true { Thread.sleep(forTimeInterval: 5) }
            }
            if !clear(app) { (app, board) = try launch(keyboard) }
            output.sentences.append(try type(sentence, on: board, in: app))
            try JSONEncoder().encode(output).write(to: outURL)
            if index % 10 == 0 { print("SWIPE-COMPARE \(keyboard) \(configuration) \(index + 1)/\(sentences.count): \(output.sentences.last!.final)") }
        }
        print("SWIPE-COMPARE \(keyboard) \(configuration) done: \(output.sentences.count) sentences in \(out)")
    }

    // MARK: One sentence

    private func type(_ sentence: Sentence, on board: Board, in app: XCUIApplication) throws -> Typed {
        var typed = Typed(id: sentence.id, session: sentence.session, intended: sentence.words.map(\.word), swiped: [], after: [], final: "")
        var before = ""
        for swipe in sentence.words {
            let letters = swipe.word.lowercased().filter { $0 >= "a" && $0 <= "z" }
            // What came in late still belongs to the word before.
            let now = text(app)
            if now != before {
                before = now
                if !typed.after.isEmpty { typed.after[typed.after.count - 1] = now }
            }
            var tapped = false
            if Set(letters).count > 1 {
                let count = min(swipe.x.count, swipe.y.count, swipe.t.count)
                let points = (0..<count).map { board.point(swipe.x[$0], swipe.y[$0]) }
                typed.played?.append(try RecordedTouch.play(points: points, times: swipe.t.prefix(count).map { $0 / 1000 }))
                typed.recorded?.append((swipe.t[count - 1] - swipe.t[0]) / 1000)
                typed.swiped.append(1)
            } else {
                // Two spaces in a row would type a full stop.
                var taps = before.isEmpty || before.last!.isWhitespace ? [] : [board.space]
                taps += letters.compactMap { board.letters[$0] } + [board.space]
                for tap in taps { try RecordedTouch.play(points: [tap, tap], times: [0, 0.06]) }
                typed.swiped.append(0)
                typed.played?.append(0)
                typed.recorded?.append(0)
                tapped = true
            }
            before = settledText(app, changedFrom: before, untilSpace: tapped)
            typed.after.append(before)
        }
        // A keyboard may still take back an earlier word once the last one is in.
        Thread.sleep(forTimeInterval: 0.3)
        typed.final = text(app)
        return typed
    }

    /// The field's text once it has changed and then stayed the same for 250 ms: a keyboard may put a word in by steps, or fix
    /// it right after. A tapped word is in only with the space after it. At most two seconds: a swipe may also type nothing.
    private func settledText(_ app: XCUIApplication, changedFrom before: String, untilSpace: Bool) -> String {
        let deadline = Date().addingTimeInterval(2)
        var now = text(app), since = Date()
        while Date() < deadline {
            if now != before, !untilSpace || now.last?.isWhitespace == true, Date().timeIntervalSince(since) >= 0.25 { break }
            Thread.sleep(forTimeInterval: 0.05)
            let next = text(app)
            if next != now { (now, since) = (next, Date()) }
        }
        return now
    }

    // MARK: The field and the keys

    private func field(_ app: XCUIApplication) -> XCUIElement {
        app.textViews["liveTestField"].exists ? app.textViews["liveTestField"] : app.textFields["liveTestField"]
    }

    /// Which kind of element the field is, and what it says when empty: asked once a launch, as every question takes 30 ms.
    private var found: (field: XCUIElement, placeholder: String?)?

    private func text(_ app: XCUIApplication) -> String {
        if found == nil { found = (field(app), field(app).placeholderValue) }
        let value = (found!.field.value as? String) ?? ""
        return value == found!.placeholder ? "" : value
    }

    /// Empties the field, so that every sentence starts like the first. False if that needs a new launch.
    private func clear(_ app: XCUIApplication) -> Bool {
        if text(app).isEmpty { return true }
        let button = app.buttons["Clear Text"]
        // It may lie under the keyboard: move the page up, along its margin. It stays there for the next sentences.
        let page = app.scrollViews.containing(.any, identifier: "liveTestField").firstMatch
        for _ in 0..<2 where page.exists && page.isHittable && !(button.exists && button.isHittable) {
            page.coordinate(withNormalizedOffset: CGVector(dx: 0.04, dy: 0.45))
                .press(forDuration: 0.05, thenDragTo: page.coordinate(withNormalizedOffset: CGVector(dx: 0.04, dy: 0.25)),
                       withVelocity: .default, thenHoldForDuration: 0.1)
            Thread.sleep(forTimeInterval: 0.3)
        }
        guard button.exists, button.isHittable else { return false }
        button.tap()
        let deadline = Date().addingTimeInterval(1)
        while !text(app).isEmpty, Date() < deadline { Thread.sleep(forTimeInterval: 0.05) }
        return text(app).isEmpty
    }

    /// From the middle of a key's frame to the middle of the key as it is drawn. The frames are touch areas, which lie lower and
    /// further right than the keys, for Apple's keyboard on every layout and for ours only unfolded. People aim at what they see.
    /// Measured in screenshots (iOS 27.3, 2026-12-26).
    private static func drawnKeyOffset(_ keyboard: String) -> CGPoint {
        switch (keyboard, KeyboardTestConfiguration.current) {
        case ("apple", .duoUnfolded): return CGPoint(x: -3.0, y: -5.5)
        case ("aere", .duoUnfolded): return CGPoint(x: -3.4, y: -5.6)
        case ("apple", _): return CGPoint(x: -1.05, y: -4.5)
        default: return .zero
        }
    }

    private func launch(_ keyboard: String) throws -> (XCUIApplication, Board) {
        found = nil
        let app: XCUIApplication
        var letters: [Character: CGPoint] = [:]
        let space: CGPoint
        if keyboard == "aere" {
            let live = LiveKeyboard.launch(self, prefill: "")
            app = live.app
            turn(app)
            XCTAssertTrue(live.waitForKeys(), "Aere's keyboard must appear")
            let frames = try XCTUnwrap(live.frames())
            try XCTSkipIf(live.isSplit() == true, "nobody recorded swipes on a split keyboard: choose Full in the ••• menu")
            for letter in KeyboardFrames.letters { letters[Character(letter)] = frames.key(letter).map { CGPoint(x: $0.midX, y: $0.midY) } }
            space = try XCTUnwrap(frames.key("space").map { CGPoint(x: $0.midX, y: $0.midY) })
        } else {
            app = XCUIApplication()
            app.launchArguments = ["--focus-test-field", "--skip-onboarding"]
            app.launch()
            XCTAssertTrue(field(app).waitForExistence(timeout: 8), "the test field must appear")
            turn(app)
            XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 8), "Apple's keyboard must appear")
            XCTAssertFalse(app.descendants(matching: .any)["keyboard.key.q"].exists, "this is Aere's keyboard, not Apple's")
            Thread.sleep(forTimeInterval: 1)
            func key(_ name: String) -> CGRect? {
                let key = app.keyboards.keys.matching(NSPredicate(format: "label ==[c] %@", name)).firstMatch
                return key.exists ? key.frame : nil
            }
            for letter in KeyboardFrames.letters { letters[Character(letter)] = key(letter).map { CGPoint(x: $0.midX, y: $0.midY) } }
            space = try XCTUnwrap(key("space").map { CGPoint(x: $0.midX, y: $0.midY) }, "Apple's space bar")
        }
        XCTAssertEqual(letters.count, 26, "every letter key must be found")
        let off = Self.drawnKeyOffset(keyboard)
        letters = letters.mapValues { CGPoint(x: $0.x + off.x, y: $0.y + off.y) }
        func gap(_ a: Character, _ b: Character) -> CGFloat { letters[b]!.x - letters[a]!.x }
        // The edge keys' frames may reach to the keyboard's edge, so their middles aren't the keys': only w...o count across, and
        // rows two and three down.
        let split = gap("t", "y") > 1.2 * gap("w", "e")
        let pitch = split ? gap("w", "r") / 2 : gap("w", "o") / 7
        for (a, b) in [("w", "e"), ("e", "r"), ("u", "i"), ("i", "o")] + (split ? [] : [("t", "y")]) as [(Character, Character)] {
            XCTAssertEqual(gap(a, b), pitch, accuracy: 0.02 * pitch, "\(a) to \(b): the keys aren't where they seem")
        }
        try XCTSkipIf(split, "a split keyboard: nobody recorded swipes on one")
        let row = letters["z"]!.y - letters["a"]!.y
        let top = letters["a"]!.y - row
        let board = Board(q: CGPoint(x: letters["w"]!.x - pitch, y: top), p: CGPoint(x: letters["o"]!.x + pitch, y: top),
                          z: CGPoint(x: letters["w"]!.x + pitch / 2, y: letters["z"]!.y), space: space, letters: letters)
        print("SWIPE-COMPARE keys: pitch \(pitch), row \(row), q \(board.q) (its frame's middle \(letters["q"]!)), p \(board.p) (\(letters["p"]!))")
        try RecordedTouch.aim(at: app)
        print("SWIPE-COMPARE display \(RecordedTouch.display), orientation \(RecordedTouch.orientation.rawValue), window \(app.windows.firstMatch.frame)")
        return (app, board)
    }
}

/// A touch that follows recorded points at their recorded times. `aim(at:)` first, and again after a turn or a fold.
enum RecordedTouch {
    private typealias InitTouch = @convention(c) (AnyObject, Selector, CGPoint, TimeInterval) -> Unmanaged<NSObject>?
    private typealias Move = @convention(c) (AnyObject, Selector, CGPoint, TimeInterval) -> Void
    private typealias Lift = @convention(c) (AnyObject, Selector, TimeInterval) -> Void
    private typealias InitRecord = @convention(c) (AnyObject, Selector, NSString, Int, Int) -> Unmanaged<NSObject>?
    private typealias Add = @convention(c) (AnyObject, Selector, AnyObject) -> Void
    private typealias Synthesize = @convention(c) (AnyObject, Selector, AutoreleasingUnsafeMutablePointer<NSError?>) -> Bool

    struct Unavailable: Error, CustomStringConvertible {
        var description: String
    }

    private static func method<T>(_ object: NSObject, _ name: String, as type: T.Type) throws -> (T, Selector) {
        let selector = NSSelectorFromString(name)
        guard object.responds(to: selector), let implementation = object.method(for: selector) else {
            throw Unavailable(description: "this Xcode's XCTest has no \(name)")
        }
        return (unsafeBitCast(implementation, to: type), selector)
    }

    private static func allocate(_ name: String) throws -> NSObject {
        guard let type = NSClassFromString(name) as? NSObject.Type,
              let object = (type as AnyObject).perform(NSSelectorFromString("alloc"))?.takeUnretainedValue() as? NSObject else {
            throw Unavailable(description: "this Xcode's XCTest has no \(name)")
        }
        return object
    }

    static func aim(at app: XCUIApplication) throws {
        orientation = try orientation(of: app)
        // The unfolded Duo takes points as if its display were higher than wide, whatever the orientation says (seen on film).
        let window = app.windows.firstMatch.frame
        turnedWidth = KeyboardTestConfiguration.current == .duoUnfolded && window.width > window.height ? window.width : nil
        XCTAssertTrue(turnedWidth == nil || orientation == .landscapeLeft, "the other way round")
        display = try display(of: app)
    }

    /// The app's, which the points are measured in.
    static var orientation = UIInterfaceOrientation.portrait

    /// The window's width where points must be turned by a quarter first.
    static var turnedWidth: CGFloat?

    /// The display the app is on: the unfolded Duo has two, and a touch that names none goes to the closed one's.
    static var display = 0

    static func display(of app: XCUIApplication) throws -> Int {
        typealias Get = @convention(c) (AnyObject, Selector) -> Int
        guard let window = try app.windows.firstMatch.snapshot() as? NSObject else { throw Unavailable(description: "no snapshot") }
        let (get, name) = try method(window, "displayID", as: Get.self)
        return get(window, name)
    }

    /// Which way up the app is drawn: XCUITest knows, but doesn't say so publicly.
    static func orientation(of app: XCUIApplication) throws -> UIInterfaceOrientation {
        typealias Get = @convention(c) (AnyObject, Selector) -> Int
        let (get, name) = try method(app, "interfaceOrientation", as: Get.self)
        guard let orientation = UIInterfaceOrientation(rawValue: get(app, name)), orientation != .unknown else {
            throw Unavailable(description: "the app has no orientation")
        }
        return orientation
    }

    /// Seconds from one point to the next: just under two display frames, which iOS fills in. A step takes whole frames, rounded
    /// up, so 17 ms played at half speed; one of a single frame or less (8, 16.5 ms) loses the points in between.
    /// TEST_RUNNER_SWIPE_STEP (ms) sets another.
    static let step = (ProcessInfo.processInfo.environment["SWIPE_STEP"].flatMap(Double.init) ?? 33) / 1000

    /// The same path at the same speed, in steps of exactly `step`: 34 ms would take three frames. So the length is off by half a
    /// step at most.
    static func spaced(_ points: [CGPoint], _ times: [TimeInterval]) -> ([CGPoint], [TimeInterval]) {
        let length = times.last! - times[0]
        let steps = max(1, Int((length / step).rounded()))
        var out: [CGPoint] = [], at: [TimeInterval] = []
        var i = 0
        for index in 0...steps {
            let now = length * Double(index) / Double(steps)
            while i + 2 < times.count, times[i + 1] - times[0] < now { i += 1 }
            let from = times[i] - times[0], to = times[i + 1] - times[0]
            let share = to > from ? CGFloat(min(1, max(0, (now - from) / (to - from)))) : 1
            out.append(CGPoint(x: points[i].x + (points[i + 1].x - points[i].x) * share,
                               y: points[i].y + (points[i + 1].y - points[i].y) * share))
            at.append(Double(index) * Self.step)
        }
        return (out, at)
    }

    /// Blocks until the finger has lifted, and says how long that took: the recording's length and a fixed quarter of a second
    /// or so, if it played at its speed.
    @discardableResult
    static func play(points recorded: [CGPoint], times recordedTimes: [TimeInterval]) throws -> TimeInterval {
        guard recorded.count >= 2, recorded.count == recordedTimes.count else { return 0 }
        let (points, times) = spaced(recorded, recordedTimes)
        return try send([try path(points, times.map { $0 - times[0] })])
    }

    /// Taps `every` seconds apart, each held for 50 ms and slipping by `slip`, in one go: calls of their own come half a second
    /// apart at best, which is no fast typing.
    static func tap(_ points: [CGPoint], every: TimeInterval, slip: CGFloat) throws {
        _ = try send(points.enumerated().map { i, point in
            let start = Double(i) * every
            return try path([point, CGPoint(x: point.x + slip, y: point.y + slip / 2)], [start, start + 0.05])
        })
    }

    private static func path(_ points: [CGPoint], _ times: [TimeInterval]) throws -> NSObject {
        let points = turnedWidth.map { width in points.map { CGPoint(x: $0.y, y: width - $0.x) } } ?? points
        // An init takes over what alloc returned and hands back an owned object.
        let blankPath = try allocate("XCPointerEventPath")
        let (initTouch, initTouchName) = try method(blankPath, "initForTouchAtPoint:offset:", as: InitTouch.self)
        guard let path = initTouch(blankPath, initTouchName, points[0], times[0])?.takeRetainedValue() else {
            throw Unavailable(description: "no touch path")
        }
        let (move, moveName) = try method(path, "moveToPoint:atOffset:", as: Move.self)
        var now = times[0]
        for i in 1..<points.count {
            now = max(now + 0.001, times[i])
            move(path, moveName, points[i], now)
        }
        let (lift, liftName) = try method(path, "liftUpAtOffset:", as: Lift.self)
        lift(path, liftName, now + 0.008)
        return path
    }

    /// Blocks until every finger has lifted; how long that took.
    private static func send(_ paths: [NSObject]) throws -> TimeInterval {
        let blankRecord = try allocate("XCSynthesizedEventRecord")
        let (initRecord, initRecordName) = try method(blankRecord, "initWithName:displayID:interfaceOrientation:", as: InitRecord.self)
        guard let record = initRecord(blankRecord, initRecordName, "Recorded swipe", display, orientation.rawValue)?.takeRetainedValue() else {
            throw Unavailable(description: "no event record")
        }
        let (add, addName) = try method(record, "addPointerEventPath:", as: Add.self)
        for path in paths { add(record, addName, path) }
        let (synthesize, synthesizeName) = try method(record, "synthesizeWithError:", as: Synthesize.self)
        var error: NSError?
        let began = Date()
        guard synthesize(record, synthesizeName, &error) else {
            throw error ?? NSError(domain: "RecordedTouch", code: 1, userInfo: [NSLocalizedDescriptionKey: "the touch wasn't sent"])
        }
        return Date().timeIntervalSince(began)
    }
}
