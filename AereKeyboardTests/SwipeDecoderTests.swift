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
