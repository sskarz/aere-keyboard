import SwiftUI
import UIKit
import XCTest

/// The `.scribble` dictation effect: style registration and default, phase / outro mapping, level smoothing,
/// the pen model (determinism, voice → loop size, the ink never crossing the cursor), untangle and words
/// geometry, the bar layout, the view's lifecycle (frames only while a session or outro is on screen, Reduce
/// Motion), a per-frame cost benchmark, and PNG snapshots of every phase in light and dark (plus Reduce Motion
/// and a filmstrip of the untangle). Set `TEST_RUNNER_SCRIBBLE_SNAPSHOT_DIR=/some/dir` on `xcodebuild test` to
/// choose where the PNGs go (default: the test process's temporary directory; they are also attached).
@MainActor
final class ScribbleDictationTests: XCTestCase {
    private static let styleKey = "keyboard.dictationVisualStyle"
    private var savedStyle: Any?

    override func setUp() async throws {
        try await super.setUp()
        savedStyle = AppGroupConfig.defaults.object(forKey: Self.styleKey)
    }

    override func tearDown() async throws {
        if let savedStyle {
            AppGroupConfig.defaults.set(savedStyle, forKey: Self.styleKey)
        } else {
            AppGroupConfig.defaults.removeObject(forKey: Self.styleKey)
        }
        try await super.tearDown()
    }

    // MARK: - Style

    func testScribbleIsTheDefaultAndListedFirst() {
        XCTAssertEqual(DictationVisualStyle.scribble.title, "Scribble")
        XCTAssertEqual(DictationVisualStyle.scribble.rawValue, "scribble")
        XCTAssertEqual(DictationVisualStyle.allCases.first, .scribble, "the app's identity leads the picker")
        AppGroupConfig.defaults.removeObject(forKey: Self.styleKey)
        XCTAssertEqual(AppGroupConfig.dictationVisualStyle, .scribble)
        AppGroupConfig.defaults.set("glow", forKey: Self.styleKey)
        XCTAssertEqual(AppGroupConfig.dictationVisualStyle, .glow, "an explicit choice is kept")
    }

    // MARK: - Phases

    func testPhaseMapping() {
        func phase(_ s: KeyboardDictationState, tray: Bool = false, label: String = "Cleaning up…") -> ScribbleInkPhase {
            ScribbleInkPhase.resolve(state: s, trayOpen: tray, postProcessLabel: label)
        }
        XCTAssertEqual(phase(.idle), .off)
        XCTAssertEqual(phase(.error("x")), .off)
        XCTAssertEqual(phase(.recording), .recording)
        XCTAssertEqual(phase(.recording, tray: true), .paused)
        XCTAssertEqual(phase(.transcribing), .transcribing)
        XCTAssertEqual(phase(.cleaningUp), .processing(translating: false))
        XCTAssertEqual(phase(.cleaningUp, label: "Translating…"), .processing(translating: true))
        XCTAssertTrue(ScribbleInkPhase.recording.isSession)
        XCTAssertFalse(ScribbleInkPhase.paused.isSession)
    }

    func testOutroChoice() {
        XCTAssertEqual(ScribbleInkOutro.choose(from: .recording, cancelled: true), .scratched)
        XCTAssertEqual(ScribbleInkOutro.choose(from: .processing(translating: false), cancelled: true), .scratched)
        XCTAssertEqual(ScribbleInkOutro.choose(from: .processing(translating: true), cancelled: false), .inserted)
        XCTAssertEqual(ScribbleInkOutro.choose(from: .transcribing, cancelled: false), .inserted)
        XCTAssertEqual(ScribbleInkOutro.choose(from: .recording, cancelled: false), .vanish, "e.g. an error")
    }

    func testCancelBumpsTheSerialBeforeGoingIdle() {
        let vm = KeyboardViewModel()
        vm.startSyntheticDictation(style: .scribble)
        let before = vm.dictationCancelSerial
        vm.cancelDictation()
        XCTAssertEqual(vm.state, .idle)
        XCTAssertEqual(vm.dictationCancelSerial, before + 1)
    }

    func testSyntheticPhasesRunTranscribingThenCleanupThenIdle() {
        let vm = KeyboardViewModel()
        vm.startSyntheticDictation(style: .scribble, phases: true)
        vm.confirmDictation()
        XCTAssertEqual(vm.state, .transcribing)
        RunLoop.main.run(until: Date().addingTimeInterval(1.4))
        XCTAssertEqual(vm.state, .cleaningUp)
        vm.cancelDictation()
        XCTAssertEqual(vm.state, .idle, "✕ during the fake cleanup stops it")
        XCTAssertFalse(vm.stopSyntheticDictation())
    }

    // MARK: - Level

    func testLevelAttacksFastAndReleasesSlowly() {
        var level = ScribbleInkLevel()
        let loud = Array(repeating: CGFloat(0.95), count: 28)
        let quiet = Array(repeating: CGFloat(0.12), count: 28)
        level.update(levels: loud)
        let afterAttack = level.target
        XCTAssertGreaterThan(afterAttack, 0.5, "one loud sample already opens the loops")
        for _ in 0..<5 { level.update(levels: loud) }
        let peak = level.target
        level.update(levels: quiet)
        XCTAssertGreaterThan(level.target, peak * 0.75, "release is gentle")
        for _ in 0..<60 { level.update(levels: quiet) }
        XCTAssertLessThan(level.target, 0.01)
        // Per-frame follow converges and never overshoots.
        var f = ScribbleInkLevel()
        f.update(levels: loud)
        var last: CGFloat = 0
        for _ in 0..<30 {
            f.follow(dt: 1.0 / 30)
            XCTAssertGreaterThanOrEqual(f.displayed, last)
            XCTAssertLessThanOrEqual(f.displayed, f.target + 0.0001)
            last = f.displayed
        }
        XCTAssertEqual(f.displayed, f.target, accuracy: 0.01)
    }

    // MARK: - Pen model and geometry

    private func stroke(_ straighten: Double = 0) -> ScribbleInkStroke {
        var s = ScribbleInkStroke(cursorX: 280, midY: 24, leftLimit: 150, maxRadius: 13)
        s.straighten = straighten
        return s
    }

    private func pen(level: CGFloat, seconds: Double, fps: Double = 30, seed: Int = 7) -> ScribblePenModel {
        var pen = ScribblePenModel(seed: seed)
        for _ in 0..<Int(seconds * fps) { pen.advance(by: 1 / fps, level: level) }
        return pen
    }

    private func line(_ pen: ScribblePenModel, _ stroke: ScribbleInkStroke) -> [CGPoint] {
        var points: [CGPoint] = []
        ScribbleInkGeometry.line(pen, stroke: stroke, into: &points)
        return points
    }

    func testPenIsDeterministicAndFrameRateIndependent() {
        let a = line(pen(level: 0.6, seconds: 3, fps: 30), stroke())
        let b = line(pen(level: 0.6, seconds: 3, fps: 30), stroke())
        XCTAssertEqual(a, b, "same inputs, same ink (no shimmer)")
        let c = line(pen(level: 0.6, seconds: 3, fps: 60), stroke())
        XCTAssertEqual(a.count, c.count)
        for (p, q) in zip(a, c) {
            XCTAssertEqual(p.x, q.x, accuracy: 0.001)
            XCTAssertEqual(p.y, q.y, accuracy: 0.001)
        }
        XCTAssertNotEqual(a, line(pen(level: 0.6, seconds: 3, seed: 8), stroke()), "the seed changes the hand")
    }

    func testVoiceDrivesLoopSize() {
        func extent(_ level: CGFloat) -> CGFloat {
            let pts = line(pen(level: level, seconds: 3), stroke())
            return (pts.map(\.y).max() ?? 0) - (pts.map(\.y).min() ?? 0)
        }
        let silent = extent(0), mid = extent(0.45), loud = extent(1)
        XCTAssertLessThan(silent, 3, "a resting pen is (almost) a straight line")
        XCTAssertGreaterThan(mid, silent * 3)
        XCTAssertGreaterThan(loud, mid)
        XCTAssertLessThanOrEqual(loud, 2 * 13 + 3, "loops stay inside the note")
        // Loud speech really loops: x goes backwards somewhere.
        let pts = line(pen(level: 1, seconds: 3), stroke())
        XCTAssertTrue(zip(pts, pts.dropFirst()).contains { $1.x < $0.x - 0.5 })
    }

    func testInkNeverCrossesTheCursor() {
        for level in [CGFloat(0), 0.5, 1] {
            for u in [0.0, 0.5, 1.0] {
                let s = stroke(u)
                for p in line(pen(level: level, seconds: 4), s) {
                    XCTAssertLessThanOrEqual(p.x, s.cursorX - s.gap + 1.2)
                }
            }
        }
    }

    func testUntangleStraightensNearestTheCursorFirst() {
        XCTAssertGreaterThan(ScribbleInkGeometry.pulled(straighten: 0.4, at: 1), ScribbleInkGeometry.pulled(straighten: 0.4, at: 0))
        XCTAssertEqual(ScribbleInkGeometry.pulled(straighten: 0, at: 1), 0)
        XCTAssertEqual(ScribbleInkGeometry.pulled(straighten: 1, at: 0), 1)
        let straight = line(pen(level: 1, seconds: 3), stroke(1))
        let ys = straight.map(\.y)
        XCTAssertLessThan((ys.max() ?? 0) - (ys.min() ?? 0), 1.6, "fully untangled: one clean line")
        XCTAssertEqual(straight.last?.x ?? 0, stroke(1).cursorX - stroke(1).gap, accuracy: 1.5, "ending at the cursor")
    }

    func testWordsSplitTheLineAndTheLastWordEndsAtTheCursor() {
        let pts = line(pen(level: 0.3, seconds: 3), stroke(1))
        func subpaths(_ path: CGPath) -> Int {
            var n = 0
            path.applyWithBlock { if $0.pointee.type == .moveToPoint { n += 1 } }
            return n
        }
        let cursor = stroke(1).cursorX - stroke(1).gap
        let joined = ScribbleInkGeometry.words(from: pts, cursorX: cursor, opening: 0, gap: 7, seed: 3)
        XCTAssertEqual(subpaths(joined), 1, "opening 0 is still one line")
        let split = ScribbleInkGeometry.words(from: pts, cursorX: cursor, opening: 1, gap: 7, seed: 3)
        XCTAssertGreaterThan(subpaths(split), 2)
        XCTAssertEqual(split.boundingBox.maxX, joined.boundingBox.maxX, accuracy: 0.5, "the last word stays at the cursor")
        XCTAssertLessThan(split.boundingBox.minX, joined.boundingBox.minX, "gaps push earlier words left")
        let pulled = ScribbleInkGeometry.words(from: pts, cursorX: cursor, opening: 1, gap: 7, seed: 3, pullIn: 1)
        XCTAssertGreaterThan(pulled.boundingBox.minX, cursor - 1, "inserted: everything pulled into the cursor")
    }

    func testRoughRectIsDeterministicAndHugsTheRect() {
        let rect = CGRect(x: 10, y: 5, width: 140, height: 36)
        let a = ScribbleInkGeometry.roughRect(rect, radius: 8, seed: 11, outline: true)
        let b = ScribbleInkGeometry.roughRect(rect, radius: 8, seed: 11, outline: true)
        XCTAssertEqual(a, b)
        XCTAssertTrue(a.boundingBox.insetBy(dx: -0.1, dy: -0.1).contains(rect.insetBy(dx: 1, dy: 1)))
        XCTAssertTrue(rect.insetBy(dx: -4, dy: -4).contains(a.boundingBox), "a wobble, not a blob")
    }

    // MARK: - The ink reaches the end of the note at every width

    /// Bar widths: small iPhone, iPhone portrait, folded iPhone Duo in landscape, unfolded iPhone Duo, iPad
    /// landscape.
    private static let barWidths: [CGFloat] = [320, 402, 678, 951, 1376]
    /// Every width with split keys and with full ones (only the wide keyboards differ).
    private static let bars = [true, false].flatMap { split in barWidths.map { (split: split, width: $0) } }

    /// The stroke `ScribbleDictationView.renderFrame` draws for a note (same cursor, left limit and loop size).
    private func viewStroke(note: CGRect, caption: Bool, straighten: Double) -> ScribbleInkStroke {
        var s = ScribbleInkStroke(cursorX: note.maxX - 8, midY: note.midY, leftLimit: note.minX + 3,
                                  maxRadius: caption ? 4.5 : max(3, note.height / 2 - 6))
        s.straighten = straighten
        s.gap = 4 - 1.5 * CGFloat(straighten)
        return s
    }

    /// The unfolded Duo's bug: the pen kept 10 s of history (340 pt), so on a note wider than that the ink stopped
    /// short of its left edge. Sized from the bar, the history covers the note in every phase, at every width.
    func testInkSpansTheWholeNoteAtEveryWidth() {
        for (split, width) in Self.bars {
            useSplitKeyboard(split)
            let vm = KeyboardViewModel()
            vm.updateLayoutWidth(width)
            let m = vm.layoutMetrics
            let bar = CGSize(width: width, height: m.suggestionBarHeight)
            if width == 951 { XCTAssertEqual(m.isSplit, split, "unfolded iPhone Duo") }
            // What the view reserves for a bar this wide.
            let reach = ScribbleInkGeometry.loopReach(maxRadius: bar.height / 2)
            var pen = ScribblePenModel(seed: 5)
            pen.reserveCapacity(ScribblePenModel.capacity(toCover: width + reach))
            for _ in 0..<(40 * 30) { pen.advance(by: 1.0 / 30, level: 0.5) } // 40 s of speech
            let cases: [(ScribbleInkPhase, Bool, Double)] = [(.recording, true, 0), (.recording, false, 0), (.transcribing, false, 1)]
            for (phase, caption, straighten) in cases {
                let label = "w=\(width) \(phase) caption=\(caption)"
                let note = ScribbleInkLayout.noteRect(for: phase, barSize: bar, sideMargin: m.sideMargin, caption: caption)
                let s = viewStroke(note: note, caption: caption, straighten: straighten)
                XCTAssertLessThanOrEqual(ScribbleInkGeometry.historyNeeded(for: s), pen.capacity, label)
                let pts = line(pen, s)
                let xs = pts.map(\.x)
                XCTAssertLessThanOrEqual(xs.min() ?? .infinity, s.leftLimit, "\(label): the ink reaches the note's left edge")
                XCTAssertLessThanOrEqual(xs.max() ?? 0, s.cursorX - s.gap + 1.2, "\(label): and never crosses the cursor")
                XCTAssertGreaterThan(pts.last?.x ?? 0, s.cursorX - s.gap - 2 * s.maxRadius - 2, "\(label): the newest ink is at the pen")
            }
        }
    }

    /// The default 10 s history is what the unfolded Duo's note outgrew: wider notes need more, and the view's
    /// reservation for the bar covers what every phase's note needs.
    func testPenHistoryIsSizedFromTheWidth() {
        let narrow = ScribbleInkStroke(cursorX: 280, midY: 24, leftLimit: 150, maxRadius: 13)
        XCTAssertLessThanOrEqual(ScribbleInkGeometry.historyNeeded(for: narrow), ScribblePenModel.defaultCapacity)
        let unfolded = ScribbleInkStroke(cursorX: 750, midY: 24, leftLimit: 229, maxRadius: 4.5)
        XCTAssertGreaterThan(ScribbleInkGeometry.historyNeeded(for: unfolded), ScribblePenModel.defaultCapacity,
                             "a 530 pt note needs more than 10 s of ink")
        var last = 0
        for span in stride(from: CGFloat(100), through: 1500, by: 100) {
            let c = ScribblePenModel.capacity(toCover: span)
            XCTAssertGreaterThan(c, last)
            XCTAssertGreaterThanOrEqual(Double(c - 2) / ScribblePenModel.sampleRate * Double(ScribbleInkStroke.defaultSpeed), Double(span) - 0.01)
            last = c
        }
    }

    /// Growing the history mid-session (a rotation or an unfold widens the bar) keeps every sample, in order, and
    /// the pen carries on from there; a narrower bar never shrinks it.
    func testGrowingThePenHistoryKeepsTheInk() {
        var pen = ScribblePenModel(seed: 3, capacity: 100)
        for _ in 0..<90 { pen.advance(by: 1.0 / 30, level: 0.7) } // 180 samples into a 100-sample ring
        XCTAssertEqual(pen.sampleCount, 100)
        let before = (0..<pen.sampleCount).map { pen.sample($0) }
        pen.reserveCapacity(1000)
        XCTAssertEqual(pen.capacity, 1000)
        XCTAssertEqual((0..<pen.sampleCount).map { pen.sample($0) }, before, "nothing lost or reordered")
        for _ in 0..<300 { pen.advance(by: 1.0 / 30, level: 0.7) }
        XCTAssertEqual(pen.sampleCount, 700)
        XCTAssertEqual(pen.sample(0), before[0], "the old ink is still the oldest")
        XCTAssertEqual(pen.sample(699).index, pen.count - 1)
        for i in 1..<pen.sampleCount { XCTAssertEqual(pen.sample(i).index, pen.sample(i - 1).index + 1) }
        pen.reserveCapacity(200)
        XCTAssertEqual(pen.capacity, 1000, "never shrinks")
        // The same ink as a pen that had the room from the start (from where both still have it).
        var big = ScribblePenModel(seed: 3, capacity: 1000)
        for _ in 0..<390 { big.advance(by: 1.0 / 30, level: 0.7) }
        let offset = big.sampleCount - pen.sampleCount
        for i in 0..<pen.sampleCount { XCTAssertEqual(pen.sample(i), big.sample(i + offset)) }
    }

    /// The live caption reaches the end of the note too: it is trailing-aligned under the cursor, the write-on
    /// reveal always finishes on the last character, and the laid-out tail of a long transcript is long enough to
    /// fill the caption line at every width (it truncates at the head, so it must never run out first).
    func testCaptionRevealAndTailFillTheNoteAtEveryWidth() throws {
        let font = try XCTUnwrap(UIFont(name: ScribbleLiveCaption.fontName, size: 10))
        let words = "so I think we should also put it there and see if you can have this work or have like a sub work on this and then also I want another sub agent to look at it"
        let transcript = Array(repeating: words, count: 6).joined(separator: " ")
        for (split, width) in Self.bars {
            useSplitKeyboard(split)
            let vm = KeyboardViewModel()
            vm.updateLayoutWidth(width)
            let m = vm.layoutMetrics
            let note = ScribbleInkLayout.noteRect(for: .recording, barSize: CGSize(width: width, height: m.suggestionBarHeight),
                                                  sideMargin: m.sideMargin, caption: true)
            let available = note.width - 16 // `.padding(.horizontal, 8)` in KeyboardView
            let (tail, _) = LiveCaptionReveal.displayTail(of: transcript, maxCharacters: ScribbleLiveCaption.maxCharacters(forWidth: available))
            let tailWidth = (String(tail) as NSString).size(withAttributes: [.font: font]).width
            XCTAssertGreaterThan(tailWidth, available, "w=\(width): the caption's tail fills its line")
        }
        var reveal = LiveCaptionReveal()
        reveal.retarget(count: transcript.count, at: 0)
        let done = LiveCaptionReveal.catchUp + 0.001
        XCTAssertTrue(reveal.isComplete(at: done))
        XCTAssertEqual(reveal.visibleCount(at: done), transcript.count)
        XCTAssertEqual(reveal.opacity(ofCharacter: transcript.count - 1, at: done), 1, "the last character is fully written")
    }

    // MARK: - Layout

    func testNoteSitsBetweenTheChipsThenWidensBetweenCancelAndLabel() {
        let vm = KeyboardViewModel()
        vm.updateLayoutWidth(402)
        let m = vm.layoutMetrics
        let size = CGSize(width: 402, height: m.suggestionBarHeight)
        let chips = KeyboardView.recordingChipRanges(width: 402, metrics: m)
        let rec = ScribbleInkLayout.noteRect(for: .recording, barSize: size, sideMargin: m.sideMargin)
        XCTAssertGreaterThan(rec.minX, chips.style.upperBound)
        XCTAssertLessThan(rec.maxX, chips.language.lowerBound)
        XCTAssertTrue(CGRect(origin: .zero, size: size).contains(rec))
        XCTAssertGreaterThan(rec.width, 100)
        let progress = ScribbleInkLayout.noteRect(for: .transcribing, barSize: size, sideMargin: m.sideMargin)
        XCTAssertGreaterThan(progress.width, rec.width * 1.5)
        XCTAssertLessThan(progress.maxX, 402 - max(6, m.sideMargin) - ScribbleInkLayout.progressLabelWidth)
        XCTAssertEqual(progress.maxX, rec.maxX, accuracy: 14, "the cursor barely moves when the chips go away")
    }

    // MARK: - Live caption (words written onto the note)

    func testNewWordsStartWritingOnTheNextFrame() {
        var reveal = LiveCaptionReveal()
        reveal.retarget(count: 30, at: 10)
        XCTAssertEqual(reveal.visibleCount(at: 10), 0, "nothing is drawn before the first frame")
        XCTAssertGreaterThan(reveal.opacity(ofCharacter: 0, at: 10 + 1.0 / 60), 0, "the first letter starts on the next frame")
        XCTAssertGreaterThan(reveal.visibleCount(at: 10 + 1.0 / 60), 0)
        XCTAssertFalse(reveal.isComplete(at: 10.05))
    }

    func testABurstIsFullyWrittenWithinTheCatchUpTime() {
        for burst in [1, 4, 12, 40, 160] {
            var reveal = LiveCaptionReveal()
            reveal.retarget(count: burst, at: 0)
            XCTAssertTrue(reveal.isComplete(at: LiveCaptionReveal.catchUp + 0.001), "\(burst) chars")
            for i in 0..<burst { XCTAssertEqual(reveal.opacity(ofCharacter: i, at: LiveCaptionReveal.catchUp + 0.001), 1) }
        }
        // A one-word burst isn't written faster than a pen would (the minimum rate), but still within the catch-up.
        var word = LiveCaptionReveal()
        word.retarget(count: 5, at: 0)
        XCTAssertFalse(word.isComplete(at: 0.05))
    }

    func testWritingNeverFallsBehindTheRecognizer() {
        // Updates faster than the catch-up time: the text is still complete `catchUp` after the last one.
        var reveal = LiveCaptionReveal()
        var t = 0.0
        var count = 0
        for _ in 0..<20 {
            count += 9
            reveal.retarget(count: count, at: t)
            t += 0.05
        }
        let last = t - 0.05
        XCTAssertTrue(reveal.isComplete(at: last + LiveCaptionReveal.catchUp + 0.001))
    }

    func testWrittenCharactersNeverDimAgain() {
        var reveal = LiveCaptionReveal()
        var t = 0.0
        var counts = [0, 1, 6, 6, 14, 22, 21, 30, 48, 47, 60]
        var previous = [Double](repeating: 0, count: 64)
        var lastCount = 0
        var updateEvery = 3
        for frame in 0..<200 {
            if frame % updateEvery == 0, !counts.isEmpty {
                let c = counts.removeFirst()
                reveal.retarget(count: c, at: t)
                // A shorter revision drops its tail; everything still in the text keeps its opacity.
                for i in c..<previous.count { previous[i] = 0 }
                lastCount = c
                updateEvery = 2 + frame % 7
            }
            for i in 0..<lastCount {
                let o = reveal.opacity(ofCharacter: i, at: t)
                XCTAssertGreaterThanOrEqual(o, previous[i] - 1e-9, "char \(i) dimmed at frame \(frame)")
                previous[i] = o
            }
            XCTAssertLessThanOrEqual(reveal.visibleCount(at: t), lastCount)
            t += 1.0 / 60
        }
        XCTAssertTrue(reveal.isComplete(at: t))
    }

    func testARevisionSwapsWrittenTextInPlace() {
        var reveal = LiveCaptionReveal()
        reveal.retarget(count: 20, at: 0)
        XCTAssertTrue(reveal.isComplete(at: 1))
        // The recognizer corrects "at" → "a tree": the written part stays, only the new tail writes on.
        reveal.retarget(count: 24, at: 1)
        for i in 0..<20 { XCTAssertEqual(reveal.opacity(ofCharacter: i, at: 1), 1) }
        XCTAssertEqual(reveal.opacity(ofCharacter: 20, at: 1), 0, "new text starts from nothing, it doesn't pop in")
        // …and shrinking never shows more than the text has.
        reveal.retarget(count: 8, at: 1.01)
        XCTAssertEqual(reveal.visibleCount(at: 1.01), 8)
        XCTAssertEqual(reveal.opacity(ofCharacter: 8, at: 2), 0)
    }

    func testCaptionSegmentsAndSchedule() {
        let text = "Remind me to call mum at five"
        var reveal = LiveCaptionReveal()
        func shown(_ r: LiveCaptionReveal, at t: Double) -> (String, [Double]) {
            let s = ScribbleLiveCaption.segments(text, reveal: r, at: t)
            return (s.written + String(s.fading.map(\.0)), s.fading.map(\.1))
        }
        reveal.retarget(count: text.count, at: 100)
        XCTAssertEqual(shown(reveal, at: 100).0, "")
        let (mid, edge) = shown(reveal, at: 100.05)
        XCTAssertTrue(text.hasPrefix(mid) && !mid.isEmpty && mid.count < text.count, "written from the left: \(mid)")
        XCTAssertFalse(edge.isEmpty, "a soft leading edge")
        XCTAssertEqual(edge, edge.sorted(by: >), "fading towards the pen")
        XCTAssertEqual(shown(reveal, at: 101).0, text)
        XCTAssertTrue(shown(reveal, at: 101).1.isEmpty)
        XCTAssertEqual(shown(.written(count: text.count), at: 0).0, text, "Reduce Motion: all at once")

        // Frames run from the update until just after the text is written, then stop.
        let schedule = ScribbleLiveCaption.schedule(for: reveal, reduceMotion: false)
        let dates = Array(schedule.entries(from: Date(timeIntervalSinceReferenceDate: 100), mode: .normal))
        XCTAssertFalse(dates.isEmpty)
        let last = dates.last!.timeIntervalSinceReferenceDate
        XCTAssertTrue(reveal.isComplete(at: last))
        XCTAssertLessThanOrEqual(last - 100, LiveCaptionReveal.catchUp + 0.01)
        XCTAssertTrue(Array(ScribbleLiveCaption.schedule(for: reveal, reduceMotion: true).entries(
            from: Date(timeIntervalSinceReferenceDate: 100), mode: .normal)).isEmpty)
    }

    func testLongTranscriptsLayOutOnlyTheirEnd() {
        let short = "Remind me to call mum"
        XCTAssertEqual(LiveCaptionReveal.displayTail(of: short).offset, 0)
        let long = String(repeating: "lorem ipsum dolor ", count: 40) + "the end"
        let (tail, offset) = LiveCaptionReveal.displayTail(of: long)
        XCTAssertLessThanOrEqual(tail.count, 160)
        XCTAssertGreaterThan(tail.count, 80)
        XCTAssertEqual(offset + tail.count, long.count)
        XCTAssertTrue(tail.hasSuffix("the end"))
        XCTAssertFalse(tail.hasPrefix(" "), "cut at a word boundary")
        XCTAssertEqual(String(long.dropFirst(offset)), String(tail))
    }

    /// The partial transcript reaches the note on the next frame: the engine's callback sets `partialText`
    /// synchronously, the bar switches the note to caption mode, and the first letters are drawn within a frame or
    /// two (not after a glide or a fixed delay).
    func testPartialTextReachesTheNoteWithinAFrame() throws {
        let h = try ScribbleBarHarness(dark: false)
        defer { h.tearDown() }
        h.viewModel.state = .recording
        h.feedVoice(until: 0.6)
        XCTAssertEqual(h.ink?.hasCaption, false)
        XCTAssertLessThan(h.captionInkPixels(), 5, "no caption yet")
        let started = CACurrentMediaTime()
        h.viewModel.partialText = "Remind me to call"
        h.layoutNow()
        let updateMs = (CACurrentMediaTime() - started) * 1000
        XCTAssertEqual(h.ink?.hasCaption, true, "the note is in caption mode right after the update")
        h.settle(0.08)
        let early = h.captionInkPixels()
        h.settle(0.3)
        let written = h.captionInkPixels()
        XCTAssertGreaterThan(written, 40, "the caption is written on the note")
        // Later partials (the steady state): main-thread cost of one update through SwiftUI to layout.
        var samples: [Double] = []
        for word in ["mum", "at", "five", "tomorrow", "morning", "please", "and", "text", "Sam", "too"] {
            let t0 = CACurrentMediaTime()
            h.viewModel.partialText += " " + word
            h.layoutNow()
            samples.append((CACurrentMediaTime() - t0) * 1000)
            h.settle(0.05)
        }
        samples.sort()
        print(String(format: "PERF scribblePartialToBar first=%.2fms next median=%.2fms max=%.2fms inkAt80ms=%d inkAt380ms=%d",
                     updateMs, samples[samples.count / 2], samples.last!, early, written))
        XCTAssertLessThan(updateMs, 40, "the first caption (mounts the caption view)")
        XCTAssertLessThan(samples[samples.count / 2], 8)
    }

    // MARK: - View lifecycle

    func testFramesRunOnlyWhileASessionOrItsOutroIsOnScreen() throws {
        let (window, view) = try makeView()
        defer { window.isHidden = true }
        XCTAssertFalse(view.isAnimating, "idle: no display link")
        XCTAssertFalse(view.isShowingNote)
        apply(view, .recording)
        XCTAssertTrue(view.isAnimating)
        XCTAssertTrue(view.isShowingNote)
        apply(view, .paused)
        XCTAssertFalse(view.isAnimating, "tray open: paused")
        apply(view, .recording)
        XCTAssertTrue(view.isAnimating)
        apply(view, .transcribing)
        apply(view, .off)
        XCTAssertEqual(view.stage, .outro(.inserted))
        XCTAssertTrue(view.isAnimating, "the outro still animates")
        for _ in 0..<20 { view.step(by: 1.0 / 30) }
        XCTAssertEqual(view.stage, .hidden)
        XCTAssertFalse(view.isAnimating)
        XCTAssertFalse(view.isShowingNote)
        // Off-window: never animates.
        view.removeFromSuperview()
        apply(view, .recording)
        XCTAssertFalse(view.isAnimating)
    }

    func testCancelScribblesOut() throws {
        let (window, view) = try makeView()
        defer { window.isHidden = true }
        apply(view, .recording)
        feed(view, level: 0.8, frames: 30)
        apply(view, .off, cancelSerial: 1)
        XCTAssertEqual(view.stage, .outro(.scratched))
    }

    func testRecordingAdvancesThePenAndUntangleFreezesIt() throws {
        let (window, view) = try makeView()
        defer { window.isHidden = true }
        apply(view, .recording)
        feed(view, level: 0.8, frames: 45)
        XCTAssertGreaterThan(view.pen.sampleCount, 80)
        XCTAssertGreaterThan(view.level.displayed, 0.5)
        apply(view, .transcribing)
        let frozen = view.pen.sampleCount
        for _ in 0..<45 { view.step(by: 1.0 / 30) }
        XCTAssertEqual(view.pen.sampleCount, frozen, "no new ink after ✓")
        XCTAssertEqual(view.finishClock ?? 0, 1.5, accuracy: 0.01)
        let box = try XCTUnwrap(view.lastInkPath).boundingBox
        XCTAssertLessThan(box.height, 5, "untangled into a line")
        XCTAssertEqual(view.cursorFrame.minX, box.maxX, accuracy: 6, "ending at the cursor")
        XCTAssertGreaterThan(view.noteFrame.width, 200, "the note widened")
    }

    /// The view on the unfolded Duo's bar: after a long dictation the ink runs from the cursor to the note's left
    /// edge while recording and, once ✓ widens the note, the untangled line does too.
    func testInkReachesTheLeftEdgeOfTheUnfoldedNote() throws {
        let (window, view) = try makeView(width: 951)
        defer { window.isHidden = true }
        view.drivesItself = false
        apply(view, .recording)
        feed(view, level: 0.6, frames: 25 * 30)
        let box = try XCTUnwrap(view.lastInkPath).boundingBox
        XCTAssertGreaterThan(view.noteFrame.width, 600)
        XCTAssertLessThanOrEqual(box.minX, view.noteFrame.minX + 3, "recording: the ink reaches the note's left edge")
        XCTAssertEqual(box.maxX, view.cursorFrame.minX, accuracy: 6)
        apply(view, .transcribing)
        for _ in 0..<45 { view.step(by: 1.0 / 30) }
        let straight = try XCTUnwrap(view.lastInkPath).boundingBox
        XCTAssertLessThanOrEqual(straight.minX, view.noteFrame.minX + 3, "untangled: the line still reaches the left edge")
    }

    /// The bar widens mid-dictation (rotation, or folded → unfolded): the ink written before already spans the
    /// wider note, because the history was sized for the widest bar this screen can show, not the bar of the moment.
    func testInkSpansTheNoteAfterTheBarWidensMidDictation() throws {
        let (window, view) = try makeView(width: 402)
        defer { window.isHidden = true }
        view.drivesItself = false
        apply(view, .recording)
        feed(view, level: 0.6, frames: 25 * 30)
        XCTAssertGreaterThanOrEqual(view.pen.capacity, ScribblePenModel.capacity(toCover: view.widestBarWidth))
        // Wider than this screen's long side would be, as long as the old history covers the new note.
        let wide = min(951, view.widestBarWidth)
        window.frame.size.width = wide
        view.frame.size.width = wide
        view.layoutIfNeeded()
        feed(view, level: 0.6, frames: 30) // the note glides to its new width (~0.5 s)
        let box = try XCTUnwrap(view.lastInkPath).boundingBox
        XCTAssertGreaterThan(view.noteFrame.width, 300)
        XCTAssertLessThanOrEqual(box.minX, view.noteFrame.minX + 3, "the wider note is inked edge to edge at once")
    }

    func testReduceMotionKeepsTheScribbleStill() throws {
        let (window, view) = try makeView()
        defer { window.isHidden = true }
        view.drivesItself = false
        apply(view, .recording, reduceMotion: true)
        feed(view, level: 0.8, frames: 150, reduceMotion: true)
        XCTAssertEqual(view.pen.sampleCount, 0, "no scrolling pen under Reduce Motion")
        let a = try XCTUnwrap(view.lastInkPath).boundingBox
        XCTAssertGreaterThan(a.height, 8, "the loops still follow the voice")
        for _ in 0..<12 { view.step(by: 1.0 / 30) }
        let b = try XCTUnwrap(view.lastInkPath).boundingBox
        XCTAssertEqual(a.minX, b.minX, accuracy: 0.2, "no boil / scroll: at a steady level the ink holds still")
        XCTAssertEqual(a.height, b.height, accuracy: 0.2)
        apply(view, .transcribing, reduceMotion: true)
        view.step(by: 1.0 / 30)
        XCTAssertLessThan(try XCTUnwrap(view.lastInkPath).boundingBox.height, 2, "untangled at once")
    }

    // MARK: - The ink always leaves (regression: frozen note over the suggestions after a dictation went in)

    /// The outro is time-bounded: it ends even when the display link stops delivering frames mid-session (on a
    /// real iPhone Duo, unfolded, the note stayed frozen over the suggestions after the text was inserted).
    func testOutroEndsEvenIfTheDisplayLinkStopsFiring() throws {
        for kind in ["inserted", "scratched", "vanish"] {
            let (window, view) = try makeView(width: 951, dark: true)
            defer { window.isHidden = true }
            apply(view, .recording)
            spin(0.3)
            XCTAssertGreaterThan(view.clock, 0.1, "the display link drives the session")
            if kind == "inserted" { apply(view, .transcribing); spin(0.1) }
            view.stallDisplayLinkForTesting()
            if kind == "inserted" { apply(view, .processing(translating: false)) }
            apply(view, .off, cancelSerial: kind == "scratched" ? 1 : 0)
            spin(ScribbleInkOutro.duration + 0.4)
            XCTAssertEqual(view.stage, .hidden, "\(kind): the outro must end without frames")
            XCTAssertFalse(view.isShowingNote, kind)
            XCTAssertFalse(view.isAnimating, "\(kind): display link stopped")
        }
    }

    /// Before the first sound (`WaitingForSound`): a line across the note, no frames. Then the pen goes on from it.
    func testInkStandsStillWhileItWaitsForSound() throws {
        let (window, view) = try makeView()
        defer { window.isHidden = true }
        func apply(waiting: Bool, caption: Bool = false) {
            view.apply(phase: .recording, levels: Array(repeating: 0.14, count: 28), hasCaption: caption, isWaiting: waiting,
                       sideMargin: 6.5, cancelSerial: 0, reduceMotion: false)
        }
        apply(waiting: true)
        XCTAssertTrue(view.isShowingNote)
        XCTAssertFalse(view.isAnimating)
        XCTAssertEqual(view.inkOpacity, Float(WaitingForSound.opacity))
        let line = try XCTUnwrap(view.lastInkPath).boundingBox
        XCTAssertGreaterThan(line.width, view.noteFrame.width * 0.8, "already written across the note")
        let clock = view.clock
        spin(0.2)
        XCTAssertEqual(view.clock, clock)
        let middle = view.cursorFrame.midY
        apply(waiting: true, caption: true) // "Release to insert" under a held mic
        XCTAssertNotEqual(view.cursorFrame.midY, middle, "the line makes room for the caption without frames")

        apply(waiting: false)
        XCTAssertTrue(view.isAnimating)
        XCTAssertEqual(view.inkOpacity, 1)
        XCTAssertTrue(view.isInkEasing, "softly")
        spin(0.3)
        XCTAssertGreaterThan(view.clock, clock)
        XCTAssertFalse(view.isInkEasing)
    }

    /// ✕ or ✓ while it waits: the ink goes as pale as it was. The next dictation starts at full strength again.
    func testInkStaysPaleWhenWaitingEndsWithoutSound() throws {
        let (window, view) = try makeView()
        defer { window.isHidden = true }
        view.drivesItself = false
        func apply(_ phase: ScribbleInkPhase, waiting: Bool = false, cancelSerial: Int = 0) {
            view.apply(phase: phase, levels: Array(repeating: 0.14, count: 28), hasCaption: false, isWaiting: waiting,
                       sideMargin: 6.5, cancelSerial: cancelSerial, reduceMotion: false)
        }
        let pale = Float(WaitingForSound.opacity)
        apply(.recording, waiting: true)
        apply(.off, cancelSerial: 1)
        XCTAssertEqual(view.stage, .outro(.scratched))
        view.step(by: 0.1)
        XCTAssertEqual(view.inkOpacity, pale)
        XCTAssertFalse(view.isInkEasing)

        apply(.recording, waiting: true, cancelSerial: 1)
        apply(.transcribing, cancelSerial: 1)
        for _ in 0..<5 { view.step(by: 0.1) }
        XCTAssertEqual(view.inkOpacity, pale)
        XCTAssertFalse(view.isInkEasing)

        apply(.off, cancelSerial: 1)
        apply(.recording, cancelSerial: 1)
        XCTAssertEqual(view.inkOpacity, 1)
        XCTAssertFalse(view.isInkEasing, "nothing to make up for")
    }

    func testInkIsAtFullStrengthAtOnceWithReduceMotion() throws {
        let (window, view) = try makeView()
        defer { window.isHidden = true }
        for waiting in [true, false] {
            view.apply(phase: .recording, levels: Array(repeating: 0.14, count: 28), hasCaption: false, isWaiting: waiting,
                       sideMargin: 6.5, cancelSerial: 0, reduceMotion: true)
        }
        XCTAssertEqual(view.inkOpacity, 1)
        XCTAssertFalse(view.isInkEasing)
    }

    /// A display link that stops firing mid-recording is replaced, so the ink keeps moving (and can finish).
    func testStalledDisplayLinkIsReplacedWhileRecording() throws {
        let (window, view) = try makeView(width: 951, dark: true)
        defer { window.isHidden = true }
        apply(view, .recording)
        spin(0.2)
        view.stallDisplayLinkForTesting()
        let frozen = view.clock
        for i in 0..<30 { // level samples keep arriving from the engine (~24 Hz)
            view.apply(phase: .recording, levels: Array(repeating: 0.5 + CGFloat(i % 2) * 0.01, count: 28), hasCaption: false,
                       sideMargin: 6.5, cancelSerial: 0, reduceMotion: false)
            spin(1.0 / 24)
        }
        XCTAssertGreaterThan(view.clock, frozen + 0.4, "frames resume")
        apply(view, .off)
        spin(ScribbleInkOutro.duration + 0.4)
        XCTAssertEqual(view.stage, .hidden)
    }

    /// A long dictation through the real SwiftUI bar, with level samples and a caption growing a word every third of a
    /// second, in real time: the ink must advance every second (it must not stop at the note's edge or once the pen
    /// history wraps). Opt-in because it runs in real time: `TEST_RUNNER_AERE_LONG_DICTATION_SECONDS=60`, optional
    /// `TEST_RUNNER_AERE_LONG_DICTATION_WIDTH` (402 iPhone, 466 closed Duo, 951 unfolded) and `..._DIR` for a bar
    /// snapshot every 5 s. Passed for 45–60 s at 402, 466 and 951 pt in the simulator.
    func testLongDictationKeepsTheInkMoving() throws {
        let env = ProcessInfo.processInfo.environment
        guard let seconds = env["AERE_LONG_DICTATION_SECONDS"].flatMap(Double.init) else {
            throw XCTSkip("set TEST_RUNNER_AERE_LONG_DICTATION_SECONDS to run a real-time long dictation")
        }
        let width = env["AERE_LONG_DICTATION_WIDTH"].flatMap(Double.init) ?? 402
        let h = try ScribbleBarHarness(dark: false, width: CGFloat(width))
        defer { h.tearDown() }
        let words = "so I was thinking we could run the whole thing again if possible as part of the benchmark and then".split(separator: " ")
        h.viewModel.state = .recording
        var t: TimeInterval = 0
        var lastClock = 0.0
        var nextReport = 1.0
        var wordIndex = 0
        var caption = ""
        let dir = env["AERE_LONG_DICTATION_DIR"]
        while t < seconds {
            t += 1.0 / 24.0
            h.viewModel.pushSyntheticSample(KeyboardViewModel.syntheticLevel(at: t))
            if Int(t * 24) % 8 == 0 {
                caption += (caption.isEmpty ? "" : " ") + words[wordIndex % words.count]
                wordIndex += 1
                h.viewModel.partialText = caption
            }
            RunLoop.main.run(until: Date().addingTimeInterval(1.0 / 24.0))
            if t >= nextReport {
                nextReport += 1
                let ink = try XCTUnwrap(h.ink)
                print(String(format: "LONG t=%.0f clock=%.2f (+%.2f) animating=%d caption=%d",
                             t, ink.clock, ink.clock - lastClock, ink.isAnimating ? 1 : 0, caption.count))
                XCTAssertGreaterThan(ink.clock - lastClock, 0.5, "the ink advanced during second \(Int(t))")
                XCTAssertEqual(ink.stage, .live)
                lastClock = ink.clock
                if let dir, Int(t) % 5 == 0 {
                    try? h.barSnapshot().pngData()?.write(to: URL(fileURLWithPath: dir + "/bar-\(Int(width))-\(Int(t)).png"))
                }
            }
        }
    }

    /// Device report (iPhone Duo, closed and unfolded): the ink froze in every dictation while audio and captions kept
    /// flowing. A stalled link used to be replaced by another display link, which on the device stalled again, forever.
    /// Now the second stall moves frame driving to a timer, which fires whatever display links do.
    func testInkKeepsMovingWhenEveryNewDisplayLinkStalls() throws {
        ScribbleDictationView.linksUnreliable = false
        ScribbleDictationView.newLinksStallForTesting = true
        defer {
            ScribbleDictationView.newLinksStallForTesting = false
            ScribbleDictationView.linksUnreliable = false
        }
        let (window, view) = try makeView(width: 402, dark: false)
        defer { window.isHidden = true }
        apply(view, .recording)
        for _ in 0..<60 { // level samples keep arriving from the engine (~24 Hz), as on the device
            view.apply(phase: .recording, levels: Array(repeating: 0.6, count: 28), hasCaption: true,
                       sideMargin: 6.5, cancelSerial: 0, reduceMotion: false)
            spin(1.0 / 24)
        }
        let clock = view.clock
        XCTAssertGreaterThan(clock, 1.0, "frames come from the timer after the second stalled link")
        spin(0.5)
        XCTAssertGreaterThan(view.clock, clock + 0.3, "and keep coming")
        XCTAssertTrue(view.isAnimating)
        apply(view, .off)
        spin(ScribbleInkOutro.duration + 0.4)
        XCTAssertEqual(view.stage, .hidden)
        XCTAssertFalse(view.isAnimating, "the timer stops with the session")
    }

    /// A link whose timestamps stand still (or jump back) still advances the ink by wall-clock time.
    func testFrameDeltaFallsBackToWallClockWhenLinkTimestampsDontMove() {
        XCTAssertEqual(ScribbleDictationView.frameDelta(linkDT: 1.0 / 30, wallDT: 0.05, duration: 1.0 / 60), 1.0 / 30)
        XCTAssertEqual(ScribbleDictationView.frameDelta(linkDT: 0, wallDT: 0.034, duration: 1.0 / 60), 0.034)
        XCTAssertEqual(ScribbleDictationView.frameDelta(linkDT: -12, wallDT: 0.033, duration: 1.0 / 60), 0.033)
        XCTAssertEqual(ScribbleDictationView.frameDelta(linkDT: 40, wallDT: 0.033, duration: 1.0 / 60), 0.033)
        XCTAssertEqual(ScribbleDictationView.frameDelta(linkDT: nil, wallDT: nil, duration: 1.0 / 60), 1.0 / 60)
        XCTAssertEqual(ScribbleDictationView.frameDelta(linkDT: nil, wallDT: nil, duration: 0), 1.0 / 30)
    }

    /// Device report: mid-dictation the capture stopped sending audio and the ink froze. A stalled link is replaced
    /// even when no update arrives from SwiftUI (no level samples, no caption).
    func testStalledDisplayLinkIsReplacedWithoutAnyUpdates() throws {
        let (window, view) = try makeView(width: 402, dark: false)
        defer { window.isHidden = true }
        apply(view, .recording)
        spin(0.2)
        view.stallDisplayLinkForTesting()
        let frozen = view.clock
        spin(1.2)
        XCTAssertGreaterThan(view.clock, frozen + 0.4, "frames resume without any apply()")
        apply(view, .off)
        spin(ScribbleInkOutro.duration + 0.4)
        XCTAssertEqual(view.stage, .hidden)
        XCTAssertFalse(view.isAnimating)
    }

    /// Ending while the note cannot be seen (off-window, hidden): nothing is left to play later.
    func testEndingWhileNotVisibleHidesAtOnce() throws {
        let (window, view) = try makeView(width: 951, dark: true)
        defer { window.isHidden = true }
        apply(view, .recording)
        spin(0.2)
        view.isHidden = true
        apply(view, .off)
        XCTAssertEqual(view.stage, .hidden, "no outro for a view that is not shown")
        view.isHidden = false
        spin(0.05)
        XCTAssertFalse(view.isShowingNote)
        // Leaving the window mid-recording ends the session; the next update starts a fresh one.
        apply(view, .recording)
        spin(0.1)
        let parent = try XCTUnwrap(view.superview)
        view.removeFromSuperview()
        XCTAssertEqual(view.stage, .hidden)
        parent.addSubview(view)
        spin(0.05)
        XCTAssertFalse(view.isShowingNote, "no stale note on reappearance")
        apply(view, .recording)
        XCTAssertEqual(view.stage, .live, "recording still going: a fresh session")
        XCTAssertTrue(view.isAnimating)
        apply(view, .off)
        spin(ScribbleInkOutro.duration + 0.4)
        XCTAssertFalse(view.isShowingNote)
    }

    /// The real SwiftUI bar on the unfolded (split) iPhone Duo width in dark mode, driven through every way a
    /// dictation ends: afterwards the note is gone and no frames run, so it never covers the suggestions.
    func testInkIsGoneAfterEveryEndPathOnTheUnfoldedBar() throws {
        useSplitKeyboard(true)
        let h = try ScribbleBarHarness(dark: true, width: 951)
        defer { h.tearDown() }
        XCTAssertTrue(h.viewModel.layoutMetrics.isSplit, "unfolded iPhone Duo: split layout")
        let vm = h.viewModel
        let ink = try XCTUnwrap(h.ink)
        func assertGone(_ path: String, file: StaticString = #filePath, line: UInt = #line) {
            XCTAssertEqual(vm.state, .idle, path, file: file, line: line)
            XCTAssertEqual(ink.stage, .hidden, "\(path): ink stage", file: file, line: line)
            XCTAssertFalse(ink.isShowingNote, "\(path): note still drawn over the suggestions", file: file, line: line)
            XCTAssertFalse(ink.isAnimating, "\(path): frames still running", file: file, line: line)
        }
        let settleOutro = ScribbleInkOutro.duration + 0.45
        func cleanup(_ label: String = "Cleaning up…") { vm.setPostProcessLabelForTesting(label); vm.state = .cleaningUp }

        h.record(1.0); vm.state = .transcribing; h.settle(0.5); cleanup(); h.settle(0.5); vm.state = .idle
        h.settle(settleOutro); assertGone("inserted after cleanup")

        // Remove Fillers on a clean transcript: cleanup finishes in the same turn it starts.
        h.record(1.0); vm.state = .transcribing; h.settle(0.3); cleanup(); vm.state = .idle
        h.settle(settleOutro); assertGone("inserted, cleanup fast path")

        h.record(1.0); vm.state = .transcribing; h.settle(0.3); vm.state = .idle
        h.settle(settleOutro); assertGone("inserted without cleanup")

        h.record(1.0); vm.state = .transcribing; h.settle(0.3); cleanup("Translating…"); h.settle(0.6); vm.state = .idle
        h.settle(settleOutro); assertGone("translated")

        h.record(1.0); vm.state = .idle
        h.settle(settleOutro); assertGone("recording straight to idle")

        h.record(1.0); vm.cancelDictation()
        h.settle(settleOutro); assertGone("cancel while recording")

        h.record(1.0); vm.state = .transcribing; h.settle(0.3); cleanup(); h.settle(0.3); vm.cancelDictation()
        h.settle(settleOutro); assertGone("cancel during cleanup")

        h.record(1.0); vm.state = .error("Microphone unavailable"); h.settle(settleOutro); vm.state = .idle
        h.settle(0.2); assertGone("error")

        h.record(0.6); vm.toggleDictationTray(.style); h.settle(0.2); vm.cancelDictation()
        h.settle(settleOutro); assertGone("cancel with the style tray open")

        // The display link stops firing after ✓ (the device bug): the text goes in, the note must still leave.
        h.record(1.0); vm.state = .transcribing; ink.stallDisplayLinkForTesting(); h.settle(0.3); cleanup(); vm.state = .idle
        h.settle(settleOutro); assertGone("inserted with a stalled display link")

        h.record(1.0); ink.stallDisplayLinkForTesting(); h.settle(0.3); vm.cancelDictation()
        h.settle(settleOutro); assertGone("cancel with a stalled display link")

        // Keyboard dismissed mid-recording (viewWillDisappear cancels it), then shown again: no stale note.
        h.record(1.0); h.detachBar(); vm.interruptDictationForDisappearance(); h.settle(0.3); h.reattachBar(); h.settle(0.05)
        XCTAssertFalse(ink.isShowingNote, "dismissed mid-recording: no old note on reappearance")
        h.settle(settleOutro); assertGone("dismissed mid-recording")

        // Keyboard dismissed mid-outro, then shown again.
        h.record(1.0); vm.state = .transcribing; h.settle(0.3); vm.state = .idle; h.settle(0.1)
        h.detachBar(); h.settle(0.2); h.reattachBar(); h.settle(0.05)
        XCTAssertFalse(ink.isShowingNote, "dismissed mid-outro: no old note on reappearance")
        assertGone("dismissed mid-outro")

        // Idle stays idle: re-rendering the bar (layout, appearance) never brings the note back.
        vm.updateLayoutWidth(950); h.settle(0.1); vm.updateLayoutWidth(951); h.settle(0.2)
        assertGone("idle re-render")
    }

    private func spin(_ seconds: TimeInterval) {
        RunLoop.main.run(until: Date().addingTimeInterval(seconds))
    }

    // MARK: - Cost

    /// Main-thread cost of one frame (pen step + polyline + layer updates) at loud speech from an iPhone's bar to the
    /// unfolded iPhone Duo's (the widest), and after the untangle. Compositing happens in the render server (not measured here).
    func testFrameCostStaysSmall() throws {
        for width in [CGFloat(402), 700, 951] {
            let (window, view) = try makeView(width: width)
            defer { window.isHidden = true }
            view.drivesItself = false
            apply(view, .recording)
            feed(view, level: 0.9, frames: 900) // 30 s: ink across the whole note, however wide
            var samples: [Double] = []
            for i in 0..<240 {
                view.update(levels: Array(repeating: 0.85 + CGFloat(i % 5) * 0.03, count: 28))
                let start = DispatchTime.now().uptimeNanoseconds
                view.step(by: 1.0 / 30)
                samples.append(Double(DispatchTime.now().uptimeNanoseconds - start) / 1_000_000)
            }
            apply(view, .processing(translating: true))
            var finishing: [Double] = []
            for _ in 0..<90 {
                let start = DispatchTime.now().uptimeNanoseconds
                view.step(by: 1.0 / 30)
                finishing.append(Double(DispatchTime.now().uptimeNanoseconds - start) / 1_000_000)
            }
            samples.sort(); finishing.sort()
            let median = samples[samples.count / 2], p95 = samples[Int(Double(samples.count) * 0.95)]
            print(String(format: "PERF scribble.frame.recording w=%.0f median=%.3fms p95=%.3fms max=%.3fms n=%d",
                         width, median, p95, samples.last ?? 0, samples.count))
            print(String(format: "PERF scribble.frame.processing w=%.0f median=%.3fms p95=%.3fms n=%d",
                         width, finishing[finishing.count / 2], finishing[Int(Double(finishing.count) * 0.95)], finishing.count))
            XCTAssertLessThan(median, 2.0, "a frame must cost well under 1/30 s")
        }
    }

    // MARK: - Snapshots

    /// The whole keyboard with the real bar (✕, chips, ✓) in each phase, light and dark, driven like a session.
    func testRenderScribblePhaseSnapshots() throws {
        let dir = snapshotDirectory()
        for dark in [false, true] {
            let h = try ScribbleBarHarness(dark: dark)
            let tag = dark ? "dark" : "light"
            h.viewModel.state = .recording
            h.feedVoice(until: 2.2)
            try save(h.barSnapshot(), name: "scribble_recording_\(tag)", in: dir)
            try save(h.snapshot(), name: "keyboard_scribble_recording_\(tag)", in: dir)
            h.feedConstant(0.13, samples: 30)
            try save(h.barSnapshot(), name: "scribble_quiet_\(tag)", in: dir)
            h.feedConstant(0.95, samples: 40)
            try save(h.barSnapshot(), name: "scribble_loud_\(tag)", in: dir)
            // A burst of words being written on (mid-way), then the whole line.
            h.viewModel.partialText = "Remind me"
            h.feedVoice(until: 3.0)
            h.viewModel.partialText = "Remind me to call mum at five"
            h.settle(0.07)
            try save(h.barSnapshot(), name: "scribble_caption_writing_\(tag)", in: dir)
            h.feedVoice(until: 4.2)
            try save(h.barSnapshot(), name: "scribble_caption_\(tag)", in: dir)
            h.viewModel.partialText = ""
            h.feedVoice(until: 5.4)
            h.viewModel.state = .transcribing
            h.settle(0.32)
            try save(h.barSnapshot(), name: "scribble_untangling_\(tag)", in: dir)
            h.settle(1.1)
            try save(h.barSnapshot(), name: "scribble_transcribing_\(tag)", in: dir)
            h.viewModel.setPostProcessLabelForTesting("Cleaning up…")
            h.viewModel.state = .cleaningUp
            h.settle(0.9)
            try save(h.barSnapshot(), name: "scribble_cleanup_\(tag)", in: dir)
            h.viewModel.state = .idle
            h.settle(0.16)
            try save(h.barSnapshot(), name: "scribble_inserted_outro_\(tag)", in: dir)
            h.settle(0.6)
            try save(h.barSnapshot(), name: "scribble_after_insert_idle_\(tag)", in: dir)
            // Cancel: scribble-out.
            h.viewModel.state = .recording
            h.feedVoice(until: 7.5)
            h.viewModel.cancelDictation()
            h.settle(0.2)
            try save(h.barSnapshot(), name: "scribble_cancel_outro_\(tag)", in: dir)
            h.tearDown()
        }
    }

    /// Deterministic filmstrips (standalone view, stepped by hand): recording → untangle → words → cleanup →
    /// inserted, and Reduce Motion, light and dark.
    func testRenderScribbleFilmstrips() throws {
        let dir = snapshotDirectory()
        for dark in [false, true] {
            for rm in [false, true] {
                let (window, view) = try makeView(width: 402, dark: dark)
                defer { window.isHidden = true }
                view.drivesItself = false
                var frames: [UIImage] = []
                apply(view, .recording, reduceMotion: rm)
                var t = 0.0
                func run(_ seconds: Double) {
                    for _ in 0..<Int(seconds * 30) {
                        t += 1.0 / 30
                        if view.phase == .recording {
                            view.update(levels: Array(repeating: KeyboardViewModel.syntheticLevel(at: t), count: 28))
                        }
                        view.step(by: 1.0 / 30)
                    }
                }
                run(0.12); frames.append(render(window))
                run(2.1); frames.append(render(window))
                run(1.0); frames.append(render(window))
                apply(view, .transcribing, reduceMotion: rm)
                run(0.25); frames.append(render(window))
                run(0.35); frames.append(render(window))
                run(0.6); frames.append(render(window))
                apply(view, .processing(translating: false), reduceMotion: rm)
                run(0.5); frames.append(render(window))
                run(0.5); frames.append(render(window))
                apply(view, .off, reduceMotion: rm)
                run(0.12); frames.append(render(window))
                run(0.15); frames.append(render(window))
                try save(sheet(frames), name: "scribble_filmstrip_\(dark ? "dark" : "light")\(rm ? "_reduce_motion" : "")", in: dir)
            }
        }
    }

    // MARK: - Helpers

    private func makeView(width: CGFloat = 402, dark: Bool = false) throws -> (UIWindow, ScribbleDictationView) {
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        window.frame = CGRect(x: 0, y: 80, width: width, height: 48)
        window.overrideUserInterfaceStyle = dark ? .dark : .light
        window.windowLevel = .alert + 1
        let root = UIViewController()
        root.view.backgroundColor = dark ? UIColor(white: 0.17, alpha: 1) : UIColor(red: 0.82, green: 0.835, blue: 0.86, alpha: 1)
        window.rootViewController = root
        window.isHidden = false
        let view = ScribbleDictationView(frame: CGRect(x: 0, y: 0, width: width, height: 48))
        root.view.addSubview(view)
        view.layoutIfNeeded()
        return (window, view)
    }

    private func apply(_ view: ScribbleDictationView, _ phase: ScribbleInkPhase, cancelSerial: Int = 0,
                       reduceMotion: Bool = false) {
        view.apply(phase: phase, levels: Array(repeating: 0.12, count: 28), hasCaption: false, sideMargin: 6.5,
                   cancelSerial: cancelSerial, reduceMotion: reduceMotion)
    }

    private func feed(_ view: ScribbleDictationView, level: CGFloat, frames: Int, reduceMotion: Bool = false) {
        for i in 0..<frames {
            view.update(levels: Array(repeating: level + (i.isMultiple(of: 2) ? 0.001 : 0), count: 28))
            view.step(by: 1.0 / 30)
        }
    }

    private func render(_ window: UIWindow) -> UIImage {
        let view = window.rootViewController!.view!
        let format = UIGraphicsImageRendererFormat()
        format.scale = 3
        return UIGraphicsImageRenderer(bounds: view.bounds, format: format).image { _ in
            _ = view.drawHierarchy(in: view.bounds, afterScreenUpdates: true)
        }
    }

    private func sheet(_ frames: [UIImage]) -> UIImage {
        let tile = frames.first?.size ?? CGSize(width: 402, height: 48)
        let format = UIGraphicsImageRendererFormat()
        format.scale = 3
        return UIGraphicsImageRenderer(size: CGSize(width: tile.width, height: tile.height * CGFloat(frames.count)),
                                       format: format).image { _ in
            for (i, f) in frames.enumerated() { f.draw(at: CGPoint(x: 0, y: CGFloat(i) * tile.height)) }
        }
    }

    private func snapshotDirectory() -> URL {
        let path = ProcessInfo.processInfo.environment["SCRIBBLE_SNAPSHOT_DIR"]
        let url = path.map { URL(fileURLWithPath: $0, isDirectory: true) }
            ?? FileManager.default.temporaryDirectory.appendingPathComponent("ScribbleSnapshots", isDirectory: true)
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    private func save(_ image: UIImage, name: String, in dir: URL) throws {
        let data = try XCTUnwrap(image.pngData())
        try data.write(to: dir.appendingPathComponent(name + ".png"))
        let attachment = XCTAttachment(image: image)
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }
}

/// The real SwiftUI bar (over the UIKit key grid) in a window, as `KeyboardViewController` builds it, with the
/// Scribble style, fed in real time so SwiftUI and the display link run as on a device.
@MainActor
private final class ScribbleBarHarness {
    let window: UIWindow
    let viewModel = KeyboardViewModel()
    private let hosting: UIHostingController<KeyboardView>
    private let barHeight: CGFloat
    private var fedUntil: TimeInterval = 0

    init(dark: Bool, width: CGFloat = 402) throws {
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        viewModel.updateLayoutWidth(width)
        let metrics = viewModel.layoutMetrics
        let size = CGSize(width: width, height: metrics.totalHeight)
        barHeight = metrics.suggestionBarHeight
        window = UIWindow(windowScene: scene)
        window.frame = CGRect(origin: CGPoint(x: 0, y: 80), size: size)
        window.overrideUserInterfaceStyle = dark ? .dark : .light
        window.windowLevel = .alert + 1
        let root = UIViewController()
        root.view.backgroundColor = dark ? UIColor(white: 0.17, alpha: 1) : UIColor(red: 0.82, green: 0.835, blue: 0.86, alpha: 1)
        window.rootViewController = root
        window.isHidden = false
        hosting = UIHostingController(rootView: KeyboardView(viewModel: viewModel))
        hosting.safeAreaRegions = []
        hosting.view.backgroundColor = KeyboardTouchSurface.color
        hosting.view.frame = CGRect(x: 0, y: 0, width: width, height: barHeight)
        root.addChild(hosting)
        root.view.addSubview(hosting.view)
        hosting.didMove(toParent: root)
        let grid = NativeKeyboardGridView(frame: CGRect(x: 0, y: barHeight, width: width, height: size.height - barHeight))
        grid.page = .letters
        grid.micKeyState = viewModel.micKeyState
        root.view.addSubview(grid)
        grid.layoutIfNeeded()
        viewModel.dictationVisualStyle = .scribble
        settle(0.1)
    }

    /// Synthetic engine samples at 24 Hz in real time up to `t`.
    func feedVoice(until t: TimeInterval) {
        while fedUntil < t {
            fedUntil += 1.0 / 24.0
            viewModel.pushSyntheticSample(KeyboardViewModel.syntheticLevel(at: fedUntil))
            RunLoop.main.run(until: Date().addingTimeInterval(1.0 / 24.0))
        }
    }

    func feedConstant(_ level: CGFloat, samples: Int) {
        for i in 0..<samples {
            viewModel.pushSyntheticSample(level + (i.isMultiple(of: 2) ? 0.001 : 0))
            RunLoop.main.run(until: Date().addingTimeInterval(1.0 / 24.0))
        }
    }

    func settle(_ seconds: TimeInterval) {
        RunLoop.main.run(until: Date().addingTimeInterval(seconds))
    }

    /// The bar's Scribble ink view (mounted while the style is chosen).
    var ink: ScribbleDictationView? { Self.find(in: hosting.view) }

    private static func find(in view: UIView) -> ScribbleDictationView? {
        if let ink = view as? ScribbleDictationView { return ink }
        for sub in view.subviews { if let ink = find(in: sub) { return ink } }
        return nil
    }

    /// Starts a recording and feeds synthetic voice for `seconds` in real time.
    func record(_ seconds: TimeInterval) {
        viewModel.state = .recording
        var t: TimeInterval = 0
        while t < seconds {
            t += 1.0 / 24.0
            viewModel.pushSyntheticSample(KeyboardViewModel.syntheticLevel(at: t))
            RunLoop.main.run(until: Date().addingTimeInterval(1.0 / 24.0))
        }
    }

    /// The keyboard going away / coming back (the bar leaves and rejoins the window).
    func detachBar() { hosting.view.removeFromSuperview() }
    func reattachBar() { window.rootViewController!.view!.insertSubview(hosting.view, at: 0) }

    func snapshot() -> UIImage { render(rect: window.rootViewController!.view!.bounds) }

    func barSnapshot() -> UIImage { render(rect: CGRect(x: 0, y: 0, width: window.bounds.width, height: barHeight + 10)) }

    private func render(rect: CGRect) -> UIImage {
        let view = window.rootViewController!.view!
        let format = UIGraphicsImageRendererFormat()
        format.scale = 3
        return UIGraphicsImageRenderer(bounds: rect, format: format).image { _ in
            _ = view.drawHierarchy(in: view.bounds, afterScreenUpdates: true)
        }
    }

    func tearDown() {
        viewModel.state = .idle
        window.isHidden = true
    }

    /// Runs SwiftUI's pending update and layout now (what the next frame does).
    func layoutNow() {
        hosting.view.setNeedsLayout()
        hosting.view.layoutIfNeeded()
    }

    /// Dark (text) pixels in the caption's strip: under the note's line, between its left edge and the cursor. The
    /// note's own ink is hidden for the measurement (before the caption it scribbles right through the strip).
    func captionInkPixels() -> Int {
        guard let ink, ink.noteFrame.width > 20 else { return 0 }
        let note = ink.noteFrame
        let mid = barHeight / 2
        let strip = CGRect(x: note.minX + 6, y: mid + 2, width: note.width - 12, height: 10)
        ink.isHidden = true
        let image = render(rect: strip)
        ink.isHidden = false
        guard let cg = image.cgImage else { return 0 }
        let w = cg.width, h = cg.height
        var pixels = [UInt8](repeating: 0, count: w * h * 4)
        guard let ctx = CGContext(data: &pixels, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                                  space: CGColorSpaceCreateDeviceRGB(),
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return 0 }
        ctx.draw(cg, in: CGRect(x: 0, y: 0, width: w, height: h))
        var dark = 0
        for i in stride(from: 0, to: pixels.count, by: 4) {
            let luma = 0.299 * Double(pixels[i]) + 0.587 * Double(pixels[i + 1]) + 0.114 * Double(pixels[i + 2])
            if luma < 110 { dark += 1 }
        }
        return dark
    }
}
