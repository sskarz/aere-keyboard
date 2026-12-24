import XCTest

/// Replays people's recorded swipes, whole sentences word by word, through a live keyboard: Apple's or Aere's, on whatever
/// device the test runs on. The same finger lands on the same relative spot of each, and the text each made is written out
/// for tools/train_swipe/score_replay.py. Opt-in:
///
///   TEST_RUNNER_SWIPE_COMPARE_IN=<sentences.json>    (tools/train_swipe/make_replay.py sentences; stays outside the repo)
///   TEST_RUNNER_SWIPE_COMPARE_OUT=<typed.json>
///   TEST_RUNNER_SWIPE_COMPARE_KEYBOARD=apple|aere    (apple: a simulator where Aere is not enabled)
///   [TEST_RUNNER_SWIPE_COMPARE_LIMIT=N] [TEST_RUNNER_SWIPE_COMPARE_SKIP=N] [TEST_RUNNER_DUO_POSTURE=open|closed]
///
/// Run it with `-test-timeouts-enabled NO`. An output file that already holds sentences is continued, so a run can be cut
/// into parts.
///
/// XCUITest's own gestures only draw straight lines at an even speed, so the touch goes through the event classes underneath
/// them (`RecordedTouch`). They are private to XCTest, and only this test target uses them.
final class SwipeComparisonUITests: XCTestCase {
    private struct Swipe: Decodable {
        var word: String
        var x: [Double]
        var y: [Double]
        var t: [Double]
    }
    private struct Sentence: Decodable {
        var id: Int
        var words: [Swipe]
    }
    private struct File: Decodable { var sentences: [Sentence] }

    private struct Typed: Codable {
        var id: Int
        var intended: [String]
        /// 1 for a swipe, 0 for a one-letter word, which is tapped.
        var swiped: [Int]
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

    override func setUpWithError() throws {
        continueAfterFailure = false
        DuoPosture.applyRequested()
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
        let configuration = KeyboardTestConfiguration.current.rawValue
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
            if !clear(app) { (app, board) = try launch(keyboard) }
            output.sentences.append(try type(sentence, on: board, in: app))
            try JSONEncoder().encode(output).write(to: outURL)
            if index % 10 == 0 { print("SWIPE-COMPARE \(keyboard) \(configuration) \(index + 1)/\(sentences.count): \(output.sentences.last!.final)") }
        }
        print("SWIPE-COMPARE \(keyboard) \(configuration) done: \(output.sentences.count) sentences in \(out)")
    }

    // MARK: One sentence

    private func type(_ sentence: Sentence, on board: Board, in app: XCUIApplication) throws -> Typed {
        var typed = Typed(id: sentence.id, intended: sentence.words.map(\.word), swiped: [], after: [], final: "")
        var before = ""
        for swipe in sentence.words {
            let letters = swipe.word.lowercased().filter { $0 >= "a" && $0 <= "z" }
            if Set(letters).count > 1 {
                let count = min(swipe.x.count, swipe.y.count, swipe.t.count)
                let points = (0..<count).map { board.point(swipe.x[$0], swipe.y[$0]) }
                try RecordedTouch.play(points: points, times: swipe.t.prefix(count).map { $0 / 1000 })
                typed.swiped.append(1)
            } else {
                // Two spaces in a row would type a full stop.
                var taps = before.isEmpty || before.last!.isWhitespace ? [] : [board.space]
                taps += letters.compactMap { board.letters[$0] } + [board.space]
                for tap in taps { try RecordedTouch.play(points: [tap, tap], times: [0, 0.06]) }
                typed.swiped.append(0)
            }
            before = settledText(app, changedFrom: before)
            typed.after.append(before)
        }
        // A keyboard may still take back an earlier word once the last one is in.
        Thread.sleep(forTimeInterval: 0.3)
        typed.final = text(app)
        return typed
    }

    /// The field's text once the swiped word is in it (at most a second: a swipe may also type nothing).
    private func settledText(_ app: XCUIApplication, changedFrom before: String) -> String {
        let deadline = Date().addingTimeInterval(1)
        var now = text(app)
        while now == before, Date() < deadline {
            Thread.sleep(forTimeInterval: 0.05)
            now = text(app)
        }
        return now
    }

    // MARK: The field and the keys

    private func field(_ app: XCUIApplication) -> XCUIElement {
        app.textViews["liveTestField"].exists ? app.textViews["liveTestField"] : app.textFields["liveTestField"]
    }

    private func text(_ app: XCUIApplication) -> String {
        let field = field(app)
        let value = (field.value as? String) ?? ""
        return value == field.placeholderValue ? "" : value
    }

    /// Empties the field, so that every sentence starts like the first. False if that needs a new launch.
    private func clear(_ app: XCUIApplication) -> Bool {
        if text(app).isEmpty { return true }
        let button = app.buttons["Clear Text"]
        guard button.exists, button.isHittable else { return false }
        button.tap()
        let deadline = Date().addingTimeInterval(1)
        while !text(app).isEmpty, Date() < deadline { Thread.sleep(forTimeInterval: 0.05) }
        return text(app).isEmpty
    }

    private func launch(_ keyboard: String) throws -> (XCUIApplication, Board) {
        let app: XCUIApplication
        var letters: [Character: CGPoint] = [:]
        let space: CGPoint
        if keyboard == "aere" {
            let live = LiveKeyboard.launch(self, prefill: "")
            app = live.app
            let frames = try XCTUnwrap(live.frames())
            try XCTSkipIf(frames.key("g.2") != nil, "nobody recorded swipes on a split keyboard: turn the split off")
            for letter in KeyboardFrames.letters { letters[Character(letter)] = frames.key(letter).map { CGPoint(x: $0.midX, y: $0.midY) } }
            space = try XCTUnwrap(frames.key("space").map { CGPoint(x: $0.midX, y: $0.midY) })
        } else {
            app = XCUIApplication()
            app.launchArguments = ["--focus-test-field", "--skip-onboarding"]
            app.launch()
            XCTAssertTrue(field(app).waitForExistence(timeout: 8), "the test field must appear")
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
        let board = Board(q: letters["q"]!, p: letters["p"]!, z: letters["z"]!, space: space, letters: letters)
        let pitch = (board.p.x - board.q.x) / 9
        try XCTSkipIf(abs(letters["y"]!.x - letters["t"]!.x - pitch) > 0.2 * pitch, "a split keyboard: the recordings don't fit it")
        return (app, board)
    }
}

/// A touch that follows recorded points at their recorded times.
private enum RecordedTouch {
    private typealias InitTouch = @convention(c) (AnyObject, Selector, CGPoint, TimeInterval) -> Unmanaged<NSObject>?
    private typealias Move = @convention(c) (AnyObject, Selector, CGPoint, TimeInterval) -> Void
    private typealias Lift = @convention(c) (AnyObject, Selector, TimeInterval) -> Void
    private typealias InitRecord = @convention(c) (AnyObject, Selector, NSString, Int) -> Unmanaged<NSObject>?
    private typealias Add = @convention(c) (AnyObject, Selector, AnyObject) -> Void
    private typealias Synthesize = @convention(c) (AnyObject, Selector, AutoreleasingUnsafeMutablePointer<NSError?>) -> Bool

    struct Unavailable: Error, CustomStringConvertible {
        var description: String
    }

    private static func method<T>(_ object: AnyObject, _ name: String, as type: T.Type) throws -> (T, Selector) {
        let selector = NSSelectorFromString(name)
        guard object.responds(to: selector), let implementation = object.method(for: selector) else {
            throw Unavailable(description: "this Xcode's XCTest has no \(name)")
        }
        return (unsafeBitCast(implementation, to: type), selector)
    }

    private static func allocate(_ name: String) throws -> AnyObject {
        guard let type = NSClassFromString(name) as? NSObject.Type,
              let object = (type as AnyObject).perform(NSSelectorFromString("alloc"))?.takeUnretainedValue() else {
            throw Unavailable(description: "this Xcode's XCTest has no \(name)")
        }
        return object
    }

    /// Blocks until the finger has lifted.
    static func play(points: [CGPoint], times: [TimeInterval]) throws {
        guard points.count >= 2, points.count == times.count else { return }
        // An init takes over what alloc returned and hands back an owned object.
        let blankPath = try allocate("XCPointerEventPath")
        let (initTouch, initTouchName) = try method(blankPath, "initForTouchAtPoint:offset:", as: InitTouch.self)
        guard let path = initTouch(blankPath, initTouchName, points[0], 0)?.takeRetainedValue() else {
            throw Unavailable(description: "no touch path")
        }
        let (move, moveName) = try method(path, "moveToPoint:atOffset:", as: Move.self)
        var now: TimeInterval = 0
        for i in 1..<points.count {
            now = max(now + 0.001, times[i] - times[0])
            move(path, moveName, points[i], now)
        }
        let (lift, liftName) = try method(path, "liftUpAtOffset:", as: Lift.self)
        lift(path, liftName, now + 0.008)

        let blankRecord = try allocate("XCSynthesizedEventRecord")
        let (initRecord, initRecordName) = try method(blankRecord, "initWithName:interfaceOrientation:", as: InitRecord.self)
        guard let record = initRecord(blankRecord, initRecordName, "Recorded swipe", UIInterfaceOrientation.portrait.rawValue)?.takeRetainedValue() else {
            throw Unavailable(description: "no event record")
        }
        let (add, addName) = try method(record, "addPointerEventPath:", as: Add.self)
        add(record, addName, path)
        let (synthesize, synthesizeName) = try method(record, "synthesizeWithError:", as: Synthesize.self)
        var error: NSError?
        guard synthesize(record, synthesizeName, &error) else {
            throw error ?? NSError(domain: "RecordedTouch", code: 1, userInfo: [NSLocalizedDescriptionKey: "the touch wasn't sent"])
        }
    }
}
