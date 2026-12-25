import UIKit
import XCTest

/// Swipe (glide) typing replay benchmark, the swipe twin of `TypingReplayTests`: every word of 2+ letters of
/// the replay corpus's sentences is swiped as a synthetic thumb would draw it across the REAL key geometry of
/// the letters grid, decoded by `SwipeDecoder` with the sentence's previous words as context (as
/// `KeyboardViewModel.handleSwipe` passes them), and scored against the intended word.
///
/// Finger model (documented assumption; no recorded swipes are vendored — Hex's real-swipe replay reads
/// public datasets you download yourself, see docs/research/swipe-typing.md). In key pitches across and row
/// pitches down:
/// - the stroke aims at each distinct letter's key centre (a double letter is one key: fingers don't wiggle),
///   missing it by Gaussian noise (`sigmaX`/`sigmaY`), with wider noise on the first and last key (touch-down
///   and lift are the least precise), plus a per-swipe systematic offset (thumbs run low, like taps);
/// - corners are cut: each interior key is passed on a quadratic curve that leaves the incoming segment
///   `cut` of the way before the key and rejoins the outgoing one as far after it;
/// - the finger sometimes lands a little before the first key (lead-in) and often runs past the last one
///   (overshoot) along the final direction;
/// - speed varies: each key-to-key stretch takes a Fitts-like time (`overhead` + distance / speed, jittered),
///   with a blend of a minimum-jerk profile (slows into every key) and constant speed, after a short still
///   touch-down;
/// - the touch is sampled at 60 or 120 Hz with timing jitter and a little sensor noise.
/// Seeds are fixed, so runs are repeatable. The corpus split is the tap replay's: the first 60 sentences
/// tune, the rest are held out for reporting and the gate.
///
/// Metrics: top-1 (the inserted word is right), top-3 (the word is the insert or one of the two suggestion-bar
/// alternatives), top-1 by word length, decode time p50/p95, and how many swipes the live tap-vs-swipe rule
/// would have recognised. A separate test counts fast taps the rule would misread as swipes.
@MainActor
final class SwipeReplayTests: XCTestCase {
    struct Finger {
        var sigmaX = 0.20
        var sigmaY = 0.18
        var endpointSigma = 0.28
        var biasY = 0.08
        var biasSigma = 0.07
        var cutRange = 0.10...0.45
        /// The farthest (pitches) a corner is cut along each segment: fingers aim at keys, not at a share of
        /// a long segment.
        var maxCut = 0.8
        var overshootProbability = 0.35
        var overshootRange = 0.15...0.55
        var leadInProbability = 0.2
        var leadInRange = 0.05...0.25
        /// Key pitches per second.
        var speedRange = 5.0...11.0
        var overhead = 0.03
        var minJerkRange = 0.3...0.8
        var noise = 0.015

        static let typical = Finger()
        static var sloppy: Finger {
            var f = Finger()
            f.sigmaX = 0.30; f.sigmaY = 0.27; f.endpointSigma = 0.40; f.biasSigma = 0.12
            f.cutRange = 0.2...0.5; f.maxCut = 1.1; f.overshootProbability = 0.5; f.speedRange = 7.0...14.0
            return f
        }
    }

    /// The keyboards the swipes are drawn on. `duoClosed` is the one every number before 2026-12-24 was measured on (at 220 pt
    /// of height; the decoder counts in keys and rows, so the height makes no difference to it).
    typealias Layout = KeyboardTestLayout

    struct Result: CustomStringConvertible {
        var swipes = 0
        var top1 = 0
        var top3 = 0
        var recognised = 0
        /// Swipes from one half of a split keyboard to the other.
        var crossed = 0
        var decodeMs: [Double] = []
        /// Length bucket -> (swipes, top-1 right).
        var byLength: [Int: (n: Int, right: Int)] = [:]
        var misses: [String] = []

        var top1Rate: Double { Double(top1) / Double(max(1, swipes)) }
        var top3Rate: Double { Double(top3) / Double(max(1, swipes)) }
        func percentile(_ p: Double) -> Double {
            let s = decodeMs.sorted()
            return s.isEmpty ? 0 : s[min(s.count - 1, Int(Double(s.count) * p))]
        }
        static func bucket(_ letters: Int) -> Int { min(letters, 8) }
        mutating func add(_ other: Result) {
            swipes += other.swipes; top1 += other.top1; top3 += other.top3; recognised += other.recognised; crossed += other.crossed
            decodeMs += other.decodeMs
            for (k, v) in other.byLength {
                let cur = byLength[k] ?? (0, 0)
                byLength[k] = (cur.n + v.n, cur.right + v.right)
            }
            misses += other.misses
        }
        var description: String {
            let lengths = byLength.keys.sorted().map { k -> String in
                let v = byLength[k]!
                return String(format: "%@%d=%.1f%%(%d)", k == 8 ? ">=" : "", k, 100 * Double(v.right) / Double(max(1, v.n)), v.n)
            }.joined(separator: " ")
            return String(format: "swipes=%d top1=%.2f%% top3=%.2f%% recognised=%.1f%% decodeP50=%.2fms p95=%.2fms | ",
                          swipes, top1Rate * 100, top3Rate * 100, 100 * Double(recognised) / Double(max(1, swipes)),
                          percentile(0.5), percentile(0.95)) + lengths
        }
    }

    override func setUp() async throws {
        try await super.setUp()
        AppGroupConfig.showNumberRow = false
    }

    // MARK: Benchmarks

    func testSwipeReplayDevSet() throws {
        var result = Result()
        for seed: UInt64 in [11, 12, 13] { result.add(try replay(TypingReplayCorpus.dev, seed: seed)) }
        print("SWIPE-REPLAY set=dev finger=typical \(result)")
        if ProcessInfo.processInfo.environment["SWIPE_VERBOSE"] != nil {
            for m in result.misses { print("SWIPE-MISS \(m)") }
        }
    }

    /// Held-out test set: reported, and gated so decoder changes can't silently regress.
    func testSwipeReplayTestSet() throws {
        var result = Result()
        for seed: UInt64 in [23, 24, 25] { result.add(try replay(TypingReplayCorpus.test, seed: seed)) }
        print("SWIPE-REPLAY set=test finger=typical \(result)")
        XCTAssertGreaterThanOrEqual(result.top1Rate, Self.testTop1Budget, "swipe top-1 regressed: \(result)")
        XCTAssertGreaterThanOrEqual(result.top3Rate, Self.testTop3Budget, "swipe top-3 regressed: \(result)")
        XCTAssertGreaterThanOrEqual(Double(result.recognised) / Double(max(1, result.swipes)), 0.97,
                                    "the tap-vs-swipe rule must recognise nearly every swipe: \(result)")
        // Debug (-Onone) simulator timing; loose so a busy CI host doesn't flake, tight enough to catch a blow-up.
        XCTAssertLessThan(result.percentile(0.95), Self.decodeP95BudgetMs, "swipe decode p95 regressed: \(result)")
    }

    /// A looser, faster finger on the held-out set: reported, and gated loosely.
    func testSwipeReplaySloppyFinger() throws {
        var result = Result()
        for seed: UInt64 in [23, 24, 25] { result.add(try replay(TypingReplayCorpus.test, seed: seed, finger: .sloppy)) }
        print("SWIPE-REPLAY set=test finger=sloppy \(result)")
        XCTAssertGreaterThanOrEqual(result.top1Rate, Self.sloppyTop1Budget, "sloppy-finger top-1 regressed: \(result)")
    }

    /// The same sentences on every layout people swipe on (`KeyboardTestLayout`): iPhones, the closed Duo, and the unfolded Duo,
    /// full and split, in both orientations. With each touch's time, as the live grid sends them. Every layout is held to the
    /// closed Duo's budgets, so none can fall behind unseen.
    func testSwipeReplayOnEveryLayout() throws {
        for layout in Layout.all {
            var typical = Result(), sloppy = Result()
            typical.add(try replay(TypingReplayCorpus.test, seed: 23, passTimes: true, layout: layout))
            assertNetworkLoaded(layout.name) // the budgets hold on geometry alone too
            sloppy.add(try replay(TypingReplayCorpus.test, seed: 23, finger: .sloppy, passTimes: true, layout: layout))
            print("SWIPE-REPLAY set=test layout=\(layout.name) finger=typical network=\(SwipeNetwork.shared.loadState) \(typical)")
            print("SWIPE-REPLAY set=test layout=\(layout.name) finger=sloppy network=\(SwipeNetwork.shared.loadState) \(sloppy)")
            XCTAssertGreaterThanOrEqual(typical.top1Rate, Self.testTop1Budget, "\(layout.name): \(typical)")
            XCTAssertGreaterThanOrEqual(typical.top3Rate, Self.testTop3Budget, "\(layout.name): \(typical)")
            XCTAssertGreaterThanOrEqual(sloppy.top1Rate, Self.sloppyTop1Budget, "\(layout.name): \(sloppy)")
            XCTAssertGreaterThanOrEqual(Double(typical.recognised) / Double(max(1, typical.swipes)), 0.97, "\(layout.name): \(typical)")
        }
    }

    /// Why a split keyboard scores as it does: three seeds each, with and without touch times, and every miss with whether its
    /// swipe crossed the gap. `SWIPE_VERBOSE=1`; reported only.
    func testSplitSwipesInDetail() throws {
        guard ProcessInfo.processInfo.environment["SWIPE_VERBOSE"] != nil else { throw XCTSkip("set SWIPE_VERBOSE") }
        for layout in [Layout.duoOpenPortraitFull, .duoOpenPortraitSplit, .duoOpenLandscapeFull, .duoOpenLandscapeSplit] {
            for times in [true, false] {
                var result = Result()
                for seed: UInt64 in [23, 24, 25] {
                    result.add(try replay(TypingReplayCorpus.test, seed: seed, passTimes: times, layout: layout))
                }
                let crossed = result.misses.filter { $0.hasSuffix(Self.crossed) }.count
                print("SWIPE-SPLIT layout=\(layout) times=\(times) crossed=\(result.crossed) missed-of-those=\(crossed) \(result)")
                for miss in result.misses { print("SWIPE-MISS layout=\(layout) times=\(times) \(miss)") }
            }
        }
    }

    /// The other typing languages on their own layouts, regular iPhone and unfolded Duo, by their own decoder. Reported, not yet
    /// gated: there was no number for them before. The finger swipes the plain letters, ones with a key of their own (ö, ñ)
    /// included, which is how the decoder reads them; a French clitic (j', l') is typed, not swiped.
    func testSwipeReplayInOtherLanguages() throws {
        for language in [KeyboardLanguage.french, .german, .spanish, .portuguese] {
            let decoder = try XCTUnwrap(TypingLanguageResources.load(language)?.swipeDecoder, "\(language)")
            for layout in [Layout.phone, .duoOpenPortraitFull] {
                var result = Result()
                for seed: UInt64 in [23, 24, 25] {
                    result.add(try replay(LanguageTypingSets.sentences(language), seed: seed, decoder: decoder, passTimes: true,
                                          layout: layout, language: language))
                }
                print("SWIPE-REPLAY language=\(language.rawValue) layout=\(layout.name) finger=typical \(result)")
                XCTAssertGreaterThan(result.swipes, 100, "\(language): hardly anything was swiped")
            }
        }
    }

    /// Head-to-head with Hex: writes this suite's synthetic swipes (held-out set, typical finger, seeds 23-25) as the
    /// unit-grid recording Hex's `TypingReplayTests` reads (`HEX_SWIPE_REPLAY`, schema in that file's header), and
    /// scores Aere on the very same gestures, so both keyboards read one recording. Single-letter words are left
    /// out of both (they are taps, not swipes) so the context words each decoder sees are the same.
    /// `SWIPE_EXPORT=/path/recording.json`; opt-in. Prints `SWIPE-COMMON ...`.
    func testExportCommonSwipeRecording() throws {
        guard let path = ProcessInfo.processInfo.environment["SWIPE_EXPORT"] else { throw XCTSkip("set SWIPE_EXPORT=<path>") }
        let decoder = try XCTUnwrap(SwipeDecoder.shared)
        let grid = makeGrid()
        let centers = grid.letterKeyCenters
        let width = grid.letterKeyWidth
        let q = centers["q"]!, pKey = centers["p"]!, z = centers["z"]!
        let pitch = (x: Double(width), y: Double(centers["a"]!.y - q.y))
        func unitX(_ x: CGFloat) -> Double { 0.05 + 0.9 * Double((x - q.x) / (pKey.x - q.x)) }
        func unitY(_ y: CGFloat) -> Double { 1.0 / 6 + Double((y - q.y) / (z.y - q.y)) * (2.0 / 3) }
        _ = decoder.decode(path: [centers["t"]!, centers["h"]!, centers["e"]!], keyCenters: centers, keyWidth: width)
        var sentencesJSON: [[String: Any]] = []
        var result = Result()
        for seed: UInt64 in [23, 24, 25] {
            var rng = SeededRandom(seed: seed)
            for (index, sentence) in TypingReplayCorpus.test.enumerated() {
                var typed = ""
                var words: [String] = [], gestures: [[String: Any]] = []
                for word in sentence.split(separator: " ").map(String.init) {
                    let letters = word.lowercased().filter { $0 >= "a" && $0 <= "z" }
                    guard letters.count >= 2 else { continue }
                    let stroke = Self.synthesize(Self.route(letters, positions: grid.letterKeyPositions), pitch: pitch,
                                                 finger: .typical, rng: &rng)
                    let t0 = stroke.times[0]
                    words.append(letters)
                    gestures.append(["x": stroke.points.map { unitX($0.x) }, "y": stroke.points.map { unitY($0.y) },
                                     "t": stroke.times.map { ($0 - t0) * 1000 }])
                    let context = KeyboardViewModel.swipeContext(before: typed)
                    let t = DispatchTime.now().uptimeNanoseconds
                    let candidates = decoder.decode(path: stroke.points, times: stroke.times, keyCenters: centers, keyWidth: width,
                                                    prev2: context.prev2, prev1: context.prev1,
                                                    atSentenceStart: context.atSentenceStart, limit: 3)
                    result.decodeMs.append(Double(DispatchTime.now().uptimeNanoseconds - t) / 1_000_000)
                    let readings = candidates.map { $0.word.lowercased().filter { $0 >= "a" && $0 <= "z" } }
                    result.swipes += 1
                    if readings.first == letters { result.top1 += 1 }
                    if readings.prefix(3).contains(letters) { result.top3 += 1 }
                    typed += (typed.isEmpty ? "" : " ") + letters
                }
                sentencesJSON.append(["source": "aere-synthetic", "session": "seed\(seed)-\(index)", "words": words, "gestures": gestures])
            }
        }
        let data = try JSONSerialization.data(withJSONObject: ["sentences": sentencesJSON])
        try data.write(to: URL(fileURLWithPath: path))
        print("SWIPE-COMMON aere swipes=\(result.swipes) top1=\(result.top1) (\(String(format: "%.2f", result.top1Rate * 100))%) top3=\(result.top3) (\(String(format: "%.2f", result.top3Rate * 100))%) decode_p50_ms=\(String(format: "%.3f", result.percentile(0.5))) p95_ms=\(String(format: "%.3f", result.percentile(0.95)))")
    }

    /// Real-human swipes: scores Aere on a prepared slice of the MIT futo-org/swipe.futo.org dataset
    /// (`FUTO_SWIPE_PATH=<json>`): the one Hex's `SwipeHumanEvalTests` reads, made by Hex's `ios/scripts/eval-futo-swipes.py
    /// fetch`, or one from `tools/train_swipe/make_replay.py`,
    /// with the same unit-grid mapping (x 0...1 over ten columns, y 0...1 over three rows, from q's centre). The previous word
    /// is the context, and the one before it where the file has it (Hex's doesn't). Two results: every swipe, and those whose
    /// word our dictionary has. Opt-in. Scored on every one-piece
    /// layout: people drew these swipes on one, so there is no telling how they would cross a split.
    func testFutoRealHumanSwipes() throws {
        guard let path = ProcessInfo.processInfo.environment["FUTO_SWIPE_PATH"] else { throw XCTSkip("set FUTO_SWIPE_PATH") }
        struct Swipe: Decodable { var word: String; var previous: String?; var previous2: String?; var startsSentence: Bool; var x: [Double]; var y: [Double]; var t: [Double] }
        struct File: Decodable { var swipes: [Swipe] }
        let corpus = try JSONDecoder().decode(File.self, from: Data(contentsOf: URL(fileURLWithPath: path)))
        let decoder = try XCTUnwrap(SwipeDecoder.shared)
        func letters(_ w: String) -> String { String(w.lowercased().filter { $0 >= "a" && $0 <= "z" }) }
        for layout in Layout.all where !layout.isSplit {
            let grid = makeGrid(layout)
            let centers = grid.letterKeyCenters, width = grid.letterKeyWidth
            let q = centers["q"]!, pKey = centers["p"]!, z = centers["z"]!
            let colPitch = (pKey.x - q.x) / 9, rowPitch = (z.y - q.y) / 2
            _ = decoder.decode(path: [centers["t"]!, centers["h"]!, centers["e"]!], keyCenters: centers, keyWidth: width)
            assertNetworkLoaded(layout.name)
            var result = Result()
            var empty = 0, known = 0, knownRight = 0, knownInThree = 0
            for item in corpus.swipes {
                let n = min(item.x.count, item.y.count, item.t.count)
                guard n >= 3 else { continue }
                let points = (0..<n).map { CGPoint(x: q.x + (CGFloat(item.x[$0]) * 10 - 0.5) * colPitch, y: q.y + (CGFloat(item.y[$0]) * 3 - 0.5) * rowPitch) }
                let times = (0..<n).map { item.t[$0] / 1000.0 }
                let t0 = DispatchTime.now().uptimeNanoseconds
                let candidates = decoder.decode(path: points, times: times, keyCenters: centers, keyWidth: width,
                                                prev2: item.previous2, prev1: item.previous, atSentenceStart: item.startsSentence, limit: 3)
                result.decodeMs.append(Double(DispatchTime.now().uptimeNanoseconds - t0) / 1_000_000)
                let target = letters(item.word)
                let readings = candidates.map { letters($0.word) }
                if candidates.isEmpty { empty += 1 }
                result.swipes += 1
                if readings.first == target { result.top1 += 1 }
                if readings.prefix(3).contains(target) { result.top3 += 1 }
                if decoder.model.contains(target) || decoder.model.contains(item.word.lowercased()) {
                    known += 1
                    if readings.first == target { knownRight += 1 }
                    if readings.prefix(3).contains(target) { knownInThree += 1 }
                }
            }
            print("AERE-FUTO-SUMMARY layout=\(layout.name) in-dictionary=\(known) top1=\(knownRight) (\(String(format: "%.2f", 100 * Double(knownRight) / Double(max(1, known))))%) top3=\(knownInThree) (\(String(format: "%.2f", 100 * Double(knownInThree) / Double(max(1, known))))%)")
            print("AERE-FUTO-SUMMARY layout=\(layout.name) network=\(SwipeNetwork.shared.loadState) total=\(result.swipes) top1=\(result.top1) (\(String(format: "%.2f", result.top1Rate * 100))%) top3=\(result.top3) (\(String(format: "%.2f", result.top3Rate * 100))%) empty=\(empty) p50_ms=\(String(format: "%.3f", result.percentile(0.5))) p95_ms=\(String(format: "%.3f", result.percentile(0.95)))")
        }
    }

    /// Fast taps with the small slide a real fingertip makes while down: how many would the live rule
    /// (`SwipeDecoder.isSwipe`, fed touchesMoved-style samples) misread as swipes?
    func testFastTapsAreNotReadAsSwipes() throws {
        let grid = makeGrid()
        let centers = grid.letterKeyCenters
        let width = grid.letterKeyWidth
        let pitchY = centers["a"]!.y - centers["q"]!.y
        var rng = SeededRandom(seed: 77)
        let letters = Array("abcdefghijklmnopqrstuvwxyz")
        var taps = 0, misread = 0
        for _ in 0..<3000 {
            let start = centers[letters[Int(rng.uniform() * 26) % 26]]!
            let duration = 0.04 + rng.uniform() * 0.12
            // Usual drift is a few points; 3% of taps slip hard (a rushed thumb).
            let slip = rng.uniform() < 0.03 ? 0.45 : 0.12
            let end = CGPoint(x: start.x + CGFloat(rng.gaussian() * slip) * width,
                              y: start.y + CGFloat(rng.gaussian() * slip) * pitchY)
            let sinceLastTap = 0.08 + rng.uniform() * 0.35
            taps += 1
            var t = 1.0 / 60
            while t <= duration {
                let f = CGFloat(t / duration)
                let p = CGPoint(x: start.x + (end.x - start.x) * f, y: start.y + (end.y - start.y) * f)
                if SwipeDecoder.isSwipe(displacement: hypot(p.x - start.x, p.y - start.y), elapsed: t,
                                        keyWidth: width, sinceLastTap: sinceLastTap) {
                    misread += 1
                    break
                }
                t += 1.0 / 60
            }
        }
        print(String(format: "SWIPE-DETECT fast taps misread as swipes: %d/%d (%.2f%%)", misread, taps,
                     100 * Double(misread) / Double(taps)))
        XCTAssertLessThan(Double(misread) / Double(taps), 0.01)
    }

    /// Budgets for the held-out set (measured numbers minus a little slack; see docs/research/swipe-typing.md).
    /// Measured 2026-11-21 (3 seeds, 2,436 swipes): typical finger top-1 95.07%, top-3 99.18% (the decoder
    /// before the Hex-style rewrite: 87.48%, 92.00%); sloppy finger top-1 85.30%, top-3 93.97% (was 66.67%,
    /// 71.35%); decode p95 5.6 ms in the Debug simulator build (was 12.7 ms).
    static let testTop1Budget = 0.94
    static let testTop3Budget = 0.985
    static let sloppyTop1Budget = 0.84
    static let decodeP95BudgetMs = 40.0

    // MARK: Harness

    private static let crossed = " [across the gap]"

    /// After a first decode. Unless the run turned the network off itself (`SWIPE_NETWORK=0`, for geometry's numbers).
    private func assertNetworkLoaded(_ context: String, file: StaticString = #filePath, line: UInt = #line) {
        guard ProcessInfo.processInfo.environment["SWIPE_NETWORK"] != "0" else { return }
        XCTAssertEqual(SwipeNetwork.shared.loadState, .loaded, "\(context): read by geometry alone", file: file, line: line)
    }

    private func makeGrid(_ layout: Layout = .duoClosed, language: KeyboardLanguage = .english) -> NativeKeyboardGridView {
        layout.makeGrid { grid in
            grid.showNumberRow = false
            if language != .english { grid.letterLayout = .forLanguage(language) }
        }
    }

    func replay(_ sentences: [String], seed: UInt64, finger: Finger = .typical,
                decoder customDecoder: SwipeDecoder? = nil, passTimes: Bool = false,
                layout: Layout = .duoClosed, language: KeyboardLanguage = .english) throws -> Result {
        let decoder = try customDecoder ?? XCTUnwrap(SwipeDecoder.shared, "bundled language model must load")
        let grid = makeGrid(layout, language: language)
        let centers = grid.letterKeyCenters
        let positions = grid.letterKeyPositions
        var width = grid.letterKeyWidth
        var pitch = (x: Double(width), y: Double(centers["a"]!.y - centers["q"]!.y))
        if language != .english { // q, w and a are elsewhere on AZERTY
            let pitches = try XCTUnwrap(SwipePlane.pitches(of: centers))
            width = pitches.width
            pitch = (Double(pitches.width), Double(pitches.height))
        }
        func plain(_ word: String) -> String { FoldedText.fold(word: word).lowercased().filter { $0 >= "a" && $0 <= "z" } }
        var rng = SeededRandom(seed: seed)
        var result = Result()
        // Warm the mapped model pages so the first decode isn't an outlier.
        _ = decoder.decode(path: [centers["t"]!, centers["h"]!, centers["e"]!], keyCenters: centers, keyWidth: width)

        for sentence in sentences {
            let words = sentence.split(separator: " ").map(String.init)
            var typed = ""
            for word in words {
                defer { typed += (typed.isEmpty ? "" : " ") + word }
                let clitic = language == .french ? word.lastIndex { $0 == "'" || $0 == "\u{2019}" } : nil
                let swiped = clitic.map { String(word[word.index(after: $0)...]) } ?? word
                let letters = plain(swiped)
                guard letters.count >= 2 else { continue } // one-letter words are tapped
                let route = Self.route(letters, positions: positions)
                let stroke = Self.synthesize(route, pitch: pitch, finger: finger, rng: &rng)
                let halves = Set(route.map { $0.x > layout.width / 2 })
                let crosses = layout.isSplit && halves.count == 2
                if crosses { result.crossed += 1 }
                if Self.recognisedAsSwipe(stroke, keyWidth: width) { result.recognised += 1 } else {
                    result.misses.append("NOT-RECOGNISED \(word) dur=\(String(format: "%.3f", stroke.times.last! - stroke.times.first!))")
                }
                let before = clitic.map { typed + (typed.isEmpty ? "" : " ") + word[...$0] } ?? typed
                let context = KeyboardViewModel.swipeContext(before: before)
                let t0 = DispatchTime.now().uptimeNanoseconds
                // As `KeyboardViewModel.handleSwipe`: a split keyboard's swipe is flattened first.
                let swipe = SwipePlane.flatten(path: stroke.points, times: passTimes ? stroke.times : nil, positions: positions)
                let candidates = decoder.decode(path: swipe.path, times: swipe.times,
                                                keyCenters: swipe.centers, keyWidth: width,
                                                prev2: context.prev2, prev1: context.prev1,
                                                atSentenceStart: context.atSentenceStart, limit: 3)
                result.decodeMs.append(Double(DispatchTime.now().uptimeNanoseconds - t0) / 1_000_000)
                let readings = candidates.map { plain($0.word) }
                let right = readings.first == letters
                result.swipes += 1
                if right { result.top1 += 1 } else {
                    result.misses.append("\(word) -> \(candidates.map(\.word)) after '\(context.prev1 ?? "<s>")'" + (crosses ? Self.crossed : ""))
                }
                if readings.prefix(3).contains(letters) { result.top3 += 1 }
                let b = Result.bucket(letters.count)
                let cur = result.byLength[b] ?? (0, 0)
                result.byLength[b] = (cur.n + 1, cur.right + (right ? 1 : 0))
            }
        }
        return result
    }

    struct Stroke {
        var points: [CGPoint]
        var times: [TimeInterval]
    }

    /// The live rule as `touchesMoved` applies it (displacement from touch-down, elapsed time), and the
    /// `touchesEnded` minimum duration for a swipe.
    static func recognisedAsSwipe(_ stroke: Stroke, keyWidth: CGFloat) -> Bool {
        guard let first = stroke.points.first, let t0 = stroke.times.first, let tEnd = stroke.times.last,
              tEnd - t0 >= 0.1 else { return false }
        for (p, t) in zip(stroke.points, stroke.times).dropFirst() {
            if SwipeDecoder.isSwipe(displacement: hypot(p.x - first.x, p.y - first.y), elapsed: t - t0, keyWidth: keyWidth) {
                return true
            }
        }
        return false
    }

    /// The keys a finger aims at for `letters`. A letter drawn in both halves of a split keyboard is the copy nearer
    /// the key before it (the first letter: nearer the key after it).
    static func route(_ letters: String, positions: [Character: [CGPoint]]) -> [CGPoint] {
        let keys = letters.compactMap { positions[$0] }.filter { !$0.isEmpty }
        func nearest(_ copies: [CGPoint], to p: CGPoint) -> CGPoint {
            copies.min { hypot($0.x - p.x, $0.y - p.y) < hypot($1.x - p.x, $1.y - p.y) }!
        }
        guard let first = keys.first else { return [] }
        // After the first letter, the first one drawn once tells which half the finger starts in.
        let anchor = keys.dropFirst().first { $0.count == 1 }?[0] ?? first[0]
        var route = [nearest(first, to: anchor)]
        for copies in keys.dropFirst() { route.append(nearest(copies, to: route[route.count - 1])) }
        return route
    }

    /// One synthetic thumb swipe over the key centres `route` (see the type comment), in view points with touch
    /// timestamps.
    static func synthesize(_ route: [CGPoint], pitch: (x: Double, y: Double),
                           finger: Finger, rng: inout SeededRandom) -> Stroke {
        typealias P = (x: Double, y: Double)
        func uniform(_ r: ClosedRange<Double>) -> Double { r.lowerBound + rng.uniform() * (r.upperBound - r.lowerBound) }
        // Key centres in pitches.
        var keys: [P] = []
        for c in route {
            let p = (Double(c.x) / pitch.x, Double(c.y) / pitch.y)
            if let last = keys.last, last == p { continue }
            keys.append(p)
        }
        let biasX = rng.gaussian() * finger.biasSigma
        let biasY = finger.biasY + rng.gaussian() * finger.biasSigma
        var aims: [P] = keys.enumerated().map { i, k in
            let s = (i == 0 || i == keys.count - 1) ? finger.endpointSigma : 0
            let sx = s > 0 ? s : finger.sigmaX, sy = s > 0 ? s : finger.sigmaY
            return (k.x + biasX + rng.gaussian() * sx, k.y + biasY + rng.gaussian() * sy)
        }
        if aims.count == 1 { aims.append((aims[0].x + 0.3, aims[0].y)) }
        func unit(_ a: P, _ b: P) -> P {
            let dx = b.x - a.x, dy = b.y - a.y, l = max(1e-9, (dx * dx + dy * dy).squareRoot())
            return (dx / l, dy / l)
        }
        func dist(_ a: P, _ b: P) -> Double { ((a.x - b.x) * (a.x - b.x) + (a.y - b.y) * (a.y - b.y)).squareRoot() }
        // Lead-in before the first key, overshoot past the last.
        var knots = aims
        if rng.uniform() < finger.leadInProbability {
            let u = unit(aims[0], aims[1]), d = uniform(finger.leadInRange)
            knots.insert((aims[0].x - u.x * d, aims[0].y - u.y * d), at: 0)
        }
        if rng.uniform() < finger.overshootProbability {
            let n = aims.count, u = unit(aims[n - 2], aims[n - 1]), d = uniform(finger.overshootRange)
            knots.append((aims[n - 1].x + u.x * d, aims[n - 1].y + u.y * d))
        }
        // Dense polyline with cut corners; `marks` are the arc positions where the finger passes each knot.
        var dense: [P] = [knots[0]]
        var marks: [Int] = [0]
        for i in 1..<knots.count {
            let a = knots[i - 1], b = knots[i]
            if i == knots.count - 1 {
                let from = dense[dense.count - 1]
                for s in 1...6 { let t = Double(s) / 6; dense.append((from.x + (b.x - from.x) * t, from.y + (b.y - from.y) * t)) }
                marks.append(dense.count - 1)
                break
            }
            let c = knots[i + 1]
            let cut = min(finger.maxCut, uniform(finger.cutRange) * min(dist(a, b), dist(b, c)))
            let uIn = unit(a, b), uOut = unit(b, c)
            let entry = (b.x - uIn.x * cut, b.y - uIn.y * cut), exit = (b.x + uOut.x * cut, b.y + uOut.y * cut)
            let from = dense[dense.count - 1]
            for s in 1...6 { let t = Double(s) / 6; dense.append((from.x + (entry.0 - from.x) * t, from.y + (entry.1 - from.y) * t)) }
            for s in 1...8 {
                let t = Double(s) / 8, m = 1 - t
                dense.append((m * m * entry.0 + 2 * m * t * b.x + t * t * exit.0, m * m * entry.1 + 2 * m * t * b.y + t * t * exit.1))
                if s == 4 { marks.append(dense.count - 1) }
            }
        }
        var arc = [0.0]
        for i in 1..<dense.count { arc.append(arc[i - 1] + dist(dense[i - 1], dense[i])) }
        // Timing: still touch-down, then each stretch between marks.
        let speed = uniform(finger.speedRange)
        let alpha = uniform(finger.minJerkRange)
        var knotTimes = [uniform(0.02...0.06)]
        for k in 1..<marks.count {
            let d = arc[marks[k]] - arc[marks[k - 1]]
            knotTimes.append(knotTimes[k - 1] + (finger.overhead + d / speed) * exp(rng.gaussian() * 0.2))
        }
        func arcAt(_ t: Double) -> Double {
            if t <= knotTimes[0] { return 0 }
            var k = 1
            while k < knotTimes.count - 1 && t > knotTimes[k] { k += 1 }
            let tau = min(1, max(0, (t - knotTimes[k - 1]) / (knotTimes[k] - knotTimes[k - 1])))
            let jerk = tau * tau * tau * (10 - 15 * tau + 6 * tau * tau)
            let f = alpha * jerk + (1 - alpha) * tau
            return arc[marks[k - 1]] + (arc[marks[k]] - arc[marks[k - 1]]) * f
        }
        func pointAt(_ s: Double) -> P {
            var i = 1
            while i < arc.count - 1 && arc[i] < s { i += 1 }
            let span = arc[i] - arc[i - 1]
            let t = span > 1e-9 ? min(1, max(0, (s - arc[i - 1]) / span)) : 0
            return (dense[i - 1].x + (dense[i].x - dense[i - 1].x) * t, dense[i - 1].y + (dense[i].y - dense[i - 1].y) * t)
        }
        let dt = rng.uniform() < 0.5 ? 1.0 / 60 : 1.0 / 120
        let total = knotTimes[knotTimes.count - 1]
        var points: [CGPoint] = [], times: [TimeInterval] = []
        var t = 0.0
        let t0 = 100.0
        while t < total {
            let p = pointAt(arcAt(t))
            points.append(CGPoint(x: (p.x + rng.gaussian() * finger.noise) * pitch.x, y: (p.y + rng.gaussian() * finger.noise) * pitch.y))
            times.append(t0 + t)
            t += dt * (0.85 + 0.3 * rng.uniform())
        }
        let last = pointAt(arc[arc.count - 1])
        points.append(CGPoint(x: last.x * pitch.x, y: last.y * pitch.y))
        times.append(t0 + total)
        return Stroke(points: points, times: times)
    }
}
extension SwipeReplayTests {
    /// Parameter sweep on the DEV set only (run on demand: SWIPE_TUNE=1).
    func testTuneSwipeDecoder() throws {
        guard ProcessInfo.processInfo.environment["SWIPE_TUNE"] != nil else { throw XCTSkip("set SWIPE_TUNE=1") }
        let model = try XCTUnwrap(LanguageModel.shared)
        func dev(_ p: SwipeDecoder.Parameters, times: Bool = false) throws -> String {
            var r = Result(), sloppy = Result()
            let decoder = SwipeDecoder(model: model, parameters: p)
            for seed: UInt64 in [11, 12, 13] {
                r.add(try replay(TypingReplayCorpus.dev, seed: seed, decoder: decoder, passTimes: times))
                sloppy.add(try replay(TypingReplayCorpus.dev, seed: seed, finger: .sloppy, decoder: decoder, passTimes: times))
            }
            return String(format: "typical top1=%.2f%% top3=%.2f%% | sloppy top1=%.2f%% top3=%.2f%% | p50=%.2f p95=%.2fms",
                          r.top1Rate * 100, r.top3Rate * 100, sloppy.top1Rate * 100, sloppy.top3Rate * 100,
                          r.percentile(0.5), r.percentile(0.95))
        }
        let base = SwipeDecoder.Parameters()
        print("TUNE base -> \(try dev(base))")
        // What touch timestamps (pause evidence) would add; the grid does not pass them yet.
        print("TUNE base+times -> \(try dev(base, times: true))")
        let variants: [(String, (inout SwipeDecoder.Parameters) -> Void)] = TuneVariants.list
        for (name, change) in variants {
            var p = base
            change(&p)
            print("TUNE \(name) -> \(try dev(p))")
        }
    }
}

enum TuneVariants {
    /// Edit to try changes; each runs on the dev sentences with both fingers. The defaults were chosen this way
    /// (see docs/research/swipe-typing.md for the sweeps).
    static let list: [(String, (inout SwipeDecoder.Parameters) -> Void)] = [
        ("evidenceOff", { $0.evidenceEnabled = false }),
        ("lm1.0", { $0.lmWeight = 1.0 }),
        ("loc30", { $0.locationWeight = 30 }),
        ("prefilter200", { $0.prefilter = 200 }),
    ]
}
