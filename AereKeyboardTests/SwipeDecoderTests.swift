import UIKit
import XCTest

@MainActor
final class SwipeDecoderTests: XCTestCase {
    private static let words = [
        "hello", "the", "keyboard", "quick", "about", "would", "people", "good", "there", "because",
        "thanks", "world", "going", "really", "what", "time", "you", "have", "this", "with", "love", "will",
    ]

    override func setUp() async throws {
        try await super.setUp()
        AppGroupConfig.autocorrectEnabled = true
        AppGroupConfig.autoCapitalizationEnabled = true
        AppGroupConfig.showNumberRow = false
    }

    private func makeGrid() -> NativeKeyboardGridView {
        let grid = NativeKeyboardGridView(frame: CGRect(x: 0, y: 0, width: 452, height: 220))
        grid.showNumberRow = false
        grid.page = .letters
        grid.layoutIfNeeded()
        return grid
    }

    /// Straight-line path through the key centres of `word` (8 samples per segment), optionally jittered.
    private func syntheticPath(_ word: String, centers: [Character: CGPoint], jitter: CGFloat = 0) -> [CGPoint] {
        var anchors: [CGPoint] = []
        for ch in word {
            guard let p = centers[ch] else { continue }
            if anchors.last != p { anchors.append(p) }
        }
        guard let lastAnchor = anchors.last else { return [] }
        var path: [CGPoint] = []
        var seed: UInt64 = word.unicodeScalars.reduce(UInt64(7)) { $0 &* 31 &+ UInt64($1.value) }
        func noise() -> CGFloat {
            seed = seed &* 6364136223846793005 &+ 1442695040888963407
            return (CGFloat(Double(seed >> 33) / Double(1 << 31)) - 0.5) * 2 * jitter
        }
        for i in 0..<max(anchors.count - 1, 0) {
            for s in 0..<8 {
                let t = CGFloat(s) / 8
                path.append(CGPoint(x: anchors[i].x + (anchors[i + 1].x - anchors[i].x) * t + noise(),
                                    y: anchors[i].y + (anchors[i + 1].y - anchors[i].y) * t + noise()))
            }
        }
        path.append(lastAnchor)
        if path.count < 2 { path.append(lastAnchor) }
        return path
    }

    func testGridExposesLetterCentresAndPitch() throws {
        let grid = makeGrid()
        let centers = grid.letterKeyCenters
        XCTAssertEqual(centers.count, 26)
        XCTAssertGreaterThan(grid.letterKeyWidth, 30)
        XCTAssertLessThan(grid.letterKeyWidth, 50)
    }

    func testDecodesCommonWordsFromSyntheticPathsOnRealGrid() throws {
        let decoder = try XCTUnwrap(SwipeDecoder.shared, "bundled language model must load")
        let grid = makeGrid()
        let centers = grid.letterKeyCenters
        let width = grid.letterKeyWidth

        var exact = 0, jittered = 0
        var misses: [String] = []
        for word in Self.words {
            let clean = decoder.decode(path: syntheticPath(word, centers: centers), keyCenters: centers, keyWidth: width)
            if clean.first?.word.lowercased() == word { exact += 1 } else { misses.append("\(word)->\(clean.map(\.word))") }
            let noisy = decoder.decode(path: syntheticPath(word, centers: centers, jitter: width * 0.25),
                                       keyCenters: centers, keyWidth: width)
            if noisy.first?.word.lowercased() == word { jittered += 1 }
        }
        print("SWIPE accuracy clean=\(exact)/\(Self.words.count) jittered=\(jittered)/\(Self.words.count) misses=\(misses)")
        XCTAssertEqual(exact, Self.words.count, "misses: \(misses)")
        XCTAssertGreaterThanOrEqual(jittered, Self.words.count * 8 / 10)
    }

    // MARK: Split keyboard (SwipePlane)

    private func layoutGrid(width: CGFloat, split: Bool, language: KeyboardLanguage = .english) -> NativeKeyboardGridView {
        let height = KeyboardLayoutMetrics.resolve(width: width, showNumberRow: false, splitEnabled: split).gridHeight
        let grid = NativeKeyboardGridView(frame: CGRect(x: 0, y: 0, width: width, height: height))
        grid.showNumberRow = false
        grid.splitKeyboardEnabled = split
        grid.letterLayout = .forLanguage(language)
        grid.page = .letters
        grid.layoutIfNeeded()
        return grid
    }

    private static let languages: [KeyboardLanguage] = [.english, .spanish, .french, .german, .portuguese]

    /// A keyboard in one piece reads exactly as before: the same path, times and centres, bit for bit.
    func testOnePieceKeyboardsAreLeftAlone() {
        for language in Self.languages {
            for width: CGFloat in [402, 440, 452, 528, 655, 801] {
                let grid = layoutGrid(width: width, split: false, language: language)
                let positions = grid.letterKeyPositions
                XCTAssertNil(SwipePlane(positions: positions), "\(language) \(width)")
                XCTAssertTrue(positions.values.allSatisfy { $0.count == 1 })
                let path = [CGPoint(x: 10.1, y: 20.7), CGPoint(x: width / 2, y: 77.3), CGPoint(x: width - 3.3, y: 130)]
                let swipe = SwipePlane.flatten(path: path, times: [1, 1.1, 1.3], positions: positions)
                XCTAssertEqual(swipe.path, path)
                XCTAssertEqual(swipe.times, [1, 1.1, 1.3])
                XCTAssertEqual(swipe.centers, grid.letterKeyCenters)
            }
        }
    }

    /// English's split keyboard becomes plain QWERTY: both copies of G and V on one spot, every row evenly spaced.
    func testSplitEnglishBecomesPlainQwerty() throws {
        for width: CGFloat in [655, 801] {
            let grid = layoutGrid(width: width, split: true)
            let positions = grid.letterKeyPositions, pitch = grid.letterKeyWidth
            XCTAssertEqual(positions["g"]?.count, 2)
            XCTAssertEqual(positions["v"]?.count, 2)
            let plane = try XCTUnwrap(SwipePlane(positions: positions))
            for letter in "gv" {
                let copies = try XCTUnwrap(positions[letter]).map { plane.flatten($0) }
                XCTAssertEqual(copies[0].x, copies[1].x, accuracy: 0.01)
            }
            let centers = SwipePlane.flatten(path: [], times: nil, positions: positions).centers
            for row in ["qwertyuiop", "asdfghjkl", "zxcvbnm"] {
                for (a, b) in zip(row, row.dropFirst()) {
                    XCTAssertEqual(centers[b]!.x - centers[a]!.x, pitch, accuracy: 0.01, "\(a)\(b) at \(width)")
                }
            }
        }
    }

    func testSplitLanguageLayoutsKeepTheirKeysApartAndInOrder() throws {
        for language in Self.languages {
            for width: CGFloat in [655, 801] {
                let grid = layoutGrid(width: width, split: true, language: language)
                XCTAssertNotNil(SwipePlane(positions: grid.letterKeyPositions), "\(language)")
                let centers = SwipePlane.flatten(path: [], times: nil, positions: grid.letterKeyPositions).centers
                for row in TypingLanguageLayout.forLanguage(language).letterRows {
                    let keys = row.compactMap(\.first).filter(\.isLetter)
                    let pitch = centers[keys[1]]!.x - centers[keys[0]]!.x
                    for (a, b) in zip(keys, keys.dropFirst()) {
                        let step = centers[b]!.x - centers[a]!.x
                        XCTAssertGreaterThan(step, 0.99 * pitch, "\(language) \(a)\(b)")
                        XCTAssertLessThan(step, 2.6 * pitch, "\(language) \(a)\(b): the gap is gone")
                    }
                }
            }
        }
    }

    /// A straight stroke across the gap stays straight, at the speed the finger had.
    func testStrokeAcrossTheGapStaysStraight() throws {
        let grid = layoutGrid(width: 801, split: true)
        let positions = grid.letterKeyPositions
        let r = try XCTUnwrap(positions["r"]?.first), n = try XCTUnwrap(positions["n"]?.first)
        let path = (0...24).map { i -> CGPoint in
            let t = CGFloat(i) / 24
            return CGPoint(x: r.x + (n.x - r.x) * t, y: r.y + (n.y - r.y) * t)
        }
        let swipe = SwipePlane.flatten(path: path, times: path.indices.map { Double($0) * 0.01 }, positions: positions)
        let from = swipe.path[0], to = swipe.path[24]
        XCTAssertEqual(to.x, try XCTUnwrap(swipe.centers["n"]).x, accuracy: 0.01)
        for p in swipe.path {
            let along = (p.x - from.x) / (to.x - from.x)
            XCTAssertEqual(p.y, from.y + (to.y - from.y) * along, accuracy: 0.5)
        }
        let times = try XCTUnwrap(swipe.times)
        XCTAssertTrue(zip(times, times.dropFirst()).allSatisfy { $0 <= $1 })
        XCTAssertLessThan(times[24], 0.24, "the gap's share of the time is gone")
    }

    /// Clean swipes on the split keyboard, over either copy of G and V, read as on any other.
    func testDecodesWordsOnTheSplitKeyboardWithEitherCopy() throws {
        let decoder = try XCTUnwrap(SwipeDecoder.shared)
        for width: CGFloat in [655, 801] {
            let grid = layoutGrid(width: width, split: true)
            let positions = grid.letterKeyPositions
            for copy in [0, 1] {
                let drawn = positions.mapValues { $0.count > copy ? $0[copy] : $0[0] }
                var misses: [String] = []
                let words = Self.words + ["great", "very", "give", "over", "night", "right", "every", "never"]
                for word in words {
                    let swipe = SwipePlane.flatten(path: syntheticPath(word, centers: drawn), times: nil, positions: positions)
                    let read = decoder.decode(path: swipe.path, keyCenters: swipe.centers, keyWidth: grid.letterKeyWidth)
                    if read.first?.word.lowercased() != word { misses.append("\(word)->\(read.map(\.word))") }
                }
                // One word may go to a neighbour with the same shape ("over"/"offer").
                XCTAssertLessThanOrEqual(misses.count, 1, "\(width) copy \(copy): \(misses)")
            }
        }
    }

    /// AZERTY has q, w and a in other rows, so the decoder measures its keys itself: whatever `letterKeyWidth` says there (one
    /// key, or q to w as it did, one and a half), words and scores are the same.
    func testFrenchReadsTheSameWhateverTheKeyWidthSays() throws {
        let decoder = try XCTUnwrap(TypingLanguageResources.load(.french)?.swipeDecoder)
        for layout in KeyboardTestLayout.all {
            let grid = layout.makeGrid { $0.letterLayout = .forLanguage(.french) }
            let positions = grid.letterKeyPositions
            let drawn = positions.compactMapValues(\.first)
            let key = try XCTUnwrap(SwipePlane.pitches(of: drawn)).width
            for word in ["bonjour", "maison", "avec", "quand", "wagon"] {
                let path = syntheticPath(word, centers: drawn)
                let swipe = SwipePlane.flatten(path: path, times: path.indices.map { Double($0) * 0.012 }, positions: positions)
                let read = [key, 1.5 * key, grid.letterKeyWidth].map {
                    decoder.decode(path: swipe.path, times: swipe.times, keyCenters: swipe.centers, keyWidth: $0, limit: 5)
                }
                XCTAssertFalse(read[0].isEmpty, "\(layout) \(word)")
                XCTAssertEqual(read[1], read[0], "\(layout) \(word)")
                XCTAssertEqual(read[2], read[0], "\(layout) \(word)")
            }
        }
    }

    func testRepeatedLettersCollapseAndContextBreaksTies() throws {
        let decoder = try XCTUnwrap(SwipeDecoder.shared)
        let grid = makeGrid()
        let centers = grid.letterKeyCenters
        // "good" and "god" share the collapsed ideal path g-o-d; both must be offered.
        let results = decoder.decode(path: syntheticPath("good", centers: centers), keyCenters: centers,
                                     keyWidth: grid.letterKeyWidth, limit: 5)
        let words = results.map { $0.word.lowercased() }
        XCTAssertTrue(words.contains("good"))
        XCTAssertTrue(words.contains("god"))
    }

    func testDecodeLatency() throws {
        let decoder = try XCTUnwrap(SwipeDecoder.shared)
        let grid = makeGrid()
        let centers = grid.letterKeyCenters
        let width = grid.letterKeyWidth
        let paths = Self.words.map { syntheticPath($0, centers: centers) }
        _ = decoder.decode(path: paths[0], keyCenters: centers, keyWidth: width) // warm the mapped pages
        var worst: Double = 0
        let start = CACurrentMediaTime()
        for path in paths {
            let t0 = CACurrentMediaTime()
            _ = decoder.decode(path: path, keyCenters: centers, keyWidth: width, prev1: "the")
            worst = max(worst, CACurrentMediaTime() - t0)
        }
        let mean = (CACurrentMediaTime() - start) / Double(paths.count)
        print(String(format: "SWIPE latency mean=%.2fms worst=%.2fms (Debug build)", mean * 1000, worst * 1000))
        // Release builds measure ~0.1-1.5 ms; the unoptimised test build gets headroom.
        XCTAssertLessThan(mean, 0.010)
        XCTAssertLessThan(worst, 0.050)
    }

    func testTapVersusSwipeClassification() {
        let kw: CGFloat = 45
        // Inside the key, or a slide onto the adjacent key's centre: tap.
        XCTAssertFalse(SwipeDecoder.isSwipe(displacement: 10, elapsed: 0.05, keyWidth: kw))
        XCTAssertFalse(SwipeDecoder.isSwipe(displacement: kw, elapsed: 0.08, keyWidth: kw))
        // Beyond one key quickly: swipe.
        XCTAssertTrue(SwipeDecoder.isSwipe(displacement: kw * 1.3, elapsed: 0.12, keyWidth: kw))
        // Too slow (< 0.10 pt/ms) or after the 500 ms detect window: tap / slide-retarget.
        XCTAssertFalse(SwipeDecoder.isSwipe(displacement: kw * 1.3, elapsed: 0.7, keyWidth: kw))
        XCTAssertFalse(SwipeDecoder.isSwipe(displacement: 46, elapsed: 0.49, keyWidth: kw))
        // ...but a slow drag across more than two keys is a deliberate, slow swipe, not a slide-retarget.
        XCTAssertTrue(SwipeDecoder.isSwipe(displacement: kw * 2.2, elapsed: 0.8, keyWidth: kw))
        XCTAssertFalse(SwipeDecoder.isSwipe(displacement: kw * 1.9, elapsed: 0.8, keyWidth: kw))
        // Right after a tap the threshold rises toward 3 keys (fast-typing protection), decaying over 450 ms.
        XCTAssertFalse(SwipeDecoder.isSwipe(displacement: kw * 1.5, elapsed: 0.1, keyWidth: kw, sinceLastTap: 0.05))
        XCTAssertTrue(SwipeDecoder.isSwipe(displacement: kw * 3.2, elapsed: 0.1, keyWidth: kw, sinceLastTap: 0.05))
        XCTAssertTrue(SwipeDecoder.isSwipe(displacement: kw * 1.5, elapsed: 0.1, keyWidth: kw, sinceLastTap: 0.6))
    }

    func testGridSwipeSuppressesKeyCommitAndReportsPath() throws {
        let grid = makeGrid()
        let centers = grid.letterKeyCenters
        var typed = ""
        var swipes: [[CGPoint]] = []
        grid.onCharacterCommit = { text, _ in typed.append(text) }
        grid.onSwipeCompleted = { path, keyCenters, width in
            XCTAssertEqual(keyCenters.count, 26)
            XCTAssertGreaterThan(width, 0)
            swipes.append(path)
        }

        let path = syntheticPath("hello", centers: centers)
        let touch = SwipeTestTouch(point: path[0], timestamp: 10.0)
        grid.touchesBegan([touch], with: nil)
        for (i, p) in path.enumerated().dropFirst() {
            touch.fakePhase = .moved
            touch.fakePoint = p
            touch.fakeTimestamp = 10.0 + Double(i) * 0.012
            grid.touchesMoved([touch], with: nil)
        }
        touch.fakePhase = .ended
        grid.touchesEnded([touch], with: nil)

        XCTAssertEqual(typed, "", "a swipe must not commit the touch-down letter")
        XCTAssertEqual(swipes.count, 1)
        XCTAssertGreaterThan(swipes.first?.count ?? 0, 10)

        // A plain tap afterwards still types.
        let tap = SwipeTestTouch(point: try XCTUnwrap(centers["a"]), timestamp: 20.0)
        grid.touchesBegan([tap], with: nil)
        tap.fakePhase = .ended
        tap.fakeTimestamp = 20.06
        grid.touchesEnded([tap], with: nil)
        XCTAssertEqual(typed, "a")
        XCTAssertEqual(swipes.count, 1)
    }

    func testSwipeCommitSpacingAlternativesAndDeleteByWord() {
        var buffer = ""
        let vm = KeyboardViewModel()
        vm.insertTextHandler = { buffer.append($0) }
        vm.deleteBackwardHandler = { if !buffer.isEmpty { buffer.removeLast() } }
        vm.documentContextBeforeInputProvider = { buffer }
        vm.documentContextAfterInputProvider = { "" }
        vm.hasTextProvider = { !buffer.isEmpty }
        vm.refreshState(hasFullAccess: true, needsInputModeSwitchKey: false, traits: FieldTraits(autocapitalizationType: .none))

        vm.commitSwipe(words: ["hello", "hell", "help"])
        XCTAssertEqual(buffer, "hello", "swiped word is inserted without a trailing space")
        XCTAssertEqual(vm.suggestions.map(\.text), ["hell", "help"], "next two alternatives fill the bar")

        vm.commitSwipe(words: ["world", "word"])
        XCTAssertEqual(buffer, "hello world", "the next swipe adds the separating space")

        vm.beginDeletePress()
        vm.endDeletePress()
        XCTAssertEqual(buffer, "hello ", "one backspace after a swipe deletes the whole swiped word")

        vm.commitSwipe(words: ["there", "three", "these"])
        XCTAssertEqual(buffer, "hello there")
        vm.applySuggestion(vm.suggestions[0])
        XCTAssertEqual(buffer, "hello three ", "tapping an alternative replaces the swiped word")
    }

    /// The whole way from the finger to the text, as the keyboard passes a swipe on: flattened split, languages, network.
    private func typeSwipes(_ words: [String], positions: [Character: [CGPoint]], copy: Int, keyWidth: CGFloat) async -> String {
        let vm = KeyboardViewModel()
        var buffer = ""
        vm.insertTextHandler = { buffer.append($0) }
        vm.deleteBackwardHandler = { if !buffer.isEmpty { buffer.removeLast() } }
        vm.documentContextBeforeInputProvider = { buffer }
        vm.documentContextAfterInputProvider = { "" }
        vm.hasTextProvider = { !buffer.isEmpty }
        vm.refreshState(hasFullAccess: true, needsInputModeSwitchKey: false, traits: FieldTraits(autocapitalizationType: .none))
        let drawn = positions.mapValues { $0.count > copy ? $0[copy] : $0[0] }
        for word in words {
            let path = syntheticPath(word, centers: drawn), before = buffer
            vm.handleSwipe(path: path, times: path.indices.map { Double($0) * 0.012 }, keyPositions: positions, keyWidth: keyWidth)
            for _ in 0..<500 where buffer == before { try? await Task.sleep(nanoseconds: 10_000_000) }
        }
        return buffer
    }

    func testSwipesOnTheSplitKeyboardTypeTheirWordsWithEitherGAndV() async throws {
        SwipeNetwork.shared.prewarm()
        XCTAssertEqual(SwipeNetwork.shared.loadState, .loaded)
        for layout in [KeyboardTestLayout.duoOpenLandscapeSplit, .duoOpenPortraitSplit] {
            let grid = layout.makeGrid()
            let positions = grid.letterKeyPositions
            XCTAssertEqual(positions["g"]?.count, 2, layout.name)
            for copy in [0, 1] {
                let typed = await typeSwipes(["very", "good", "night"], positions: positions, copy: copy, keyWidth: grid.letterKeyWidth)
                XCTAssertEqual(typed, "very good night", "\(layout) copy \(copy)")
            }
        }
    }

    func testSwipesInEnglishAndPortugueseTypeBothLanguages() async throws {
        let before = AppGroupConfig.keyboardLanguages
        defer { AppGroupConfig.keyboardLanguages = before }
        AppGroupConfig.keyboardLanguages = KeyboardLanguageSettings(enabled: [.english, .portuguese], bilingualTyping: true)
        SwipeNetwork.shared.prewarm()
        let grid = KeyboardTestLayout.phone.makeGrid()
        for words in [["people", "would", "think"], ["obrigado", "pela", "ajuda"]] {
            let typed = await typeSwipes(words, positions: grid.letterKeyPositions, copy: 0, keyWidth: grid.letterKeyWidth)
            XCTAssertEqual(typed, words.joined(separator: " "))
        }
    }

    /// A keyboard closed while it showed a dictation error left the models thinking someone was dictating, for good.
    func testAnAppearingKeyboardEndsAnotherOnesDictation() {
        defer { NeuralPredictor.shared.isDictating = false }
        var closed: KeyboardViewModel? = KeyboardViewModel()
        closed?.state = .error("No microphone")
        XCTAssertTrue(NeuralPredictor.shared.isDictating)
        closed = nil
        let vm = KeyboardViewModel()
        XCTAssertTrue(NeuralPredictor.shared.isDictating, "a new view model alone says nothing")
        vm.shareDictationState()
        XCTAssertFalse(NeuralPredictor.shared.isDictating)
        SwipeNetwork.shared.prewarm()
        XCTAssertEqual(SwipeNetwork.shared.loadState, .loaded)
        vm.state = .recording
        vm.shareDictationState()
        XCTAssertTrue(NeuralPredictor.shared.isDictating, "one that is dictating keeps it")
        vm.state = .idle
    }

    func testSwipeCommitAppliesShiftAndCapsLock() {
        var buffer = ""
        let vm = KeyboardViewModel()
        vm.insertTextHandler = { buffer.append($0) }
        vm.deleteBackwardHandler = { if !buffer.isEmpty { buffer.removeLast() } }
        vm.documentContextBeforeInputProvider = { buffer }
        vm.documentContextAfterInputProvider = { "" }
        vm.hasTextProvider = { !buffer.isEmpty }
        vm.refreshState(hasFullAccess: true, needsInputModeSwitchKey: false, traits: FieldTraits(autocapitalizationType: .none))

        vm.handleShiftTap()
        XCTAssertEqual(vm.shiftState, .shifted)
        vm.commitSwipe(words: ["hello", "hell"])
        XCTAssertEqual(buffer, "Hello")
        XCTAssertEqual(vm.shiftState, .lowercase, "one-shot shift releases after the swiped word")
        XCTAssertEqual(vm.suggestions.map(\.text), ["Hell"])

        vm.commitSwipe(words: ["world"])
        XCTAssertEqual(buffer, "Hello world")
    }

    func testSwipeContextExtraction() {
        let a = KeyboardViewModel.swipeContext(before: "")
        XCTAssertNil(a.prev1)
        XCTAssertTrue(a.atSentenceStart)
        let b = KeyboardViewModel.swipeContext(before: "I want to ")
        XCTAssertEqual(b.prev1, "to")
        XCTAssertEqual(b.prev2, "want")
        XCTAssertFalse(b.atSentenceStart)
        let c = KeyboardViewModel.swipeContext(before: "Done. ")
        XCTAssertNil(c.prev1)
        XCTAssertTrue(c.atSentenceStart)
    }

    private final class SwipeTestTouch: UITouch {
        var fakePoint: CGPoint
        var fakeTimestamp: TimeInterval
        var fakePhase: UITouch.Phase = .began

        init(point: CGPoint, timestamp: TimeInterval) {
            self.fakePoint = point
            self.fakeTimestamp = timestamp
            super.init()
        }

        override var timestamp: TimeInterval { fakeTimestamp }
        override var phase: UITouch.Phase { fakePhase }
        override var majorRadius: CGFloat { 20 }
        override func location(in view: UIView?) -> CGPoint { fakePoint }
    }
}
