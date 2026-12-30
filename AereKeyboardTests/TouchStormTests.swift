import UIKit
import XCTest

/// A finger at a point of the window. Unlike the older fake touches, `location(in:)` converts for the view that asks, so
/// a grid that moves or resizes under a resting finger sees what it sees on a device.
private final class ScreenTouch: UITouch {
    var point: CGPoint
    var time: TimeInterval
    var currentPhase: UITouch.Phase = .began

    init(at point: CGPoint, time: TimeInterval) {
        self.point = point
        self.time = time
        super.init()
    }

    override var timestamp: TimeInterval { time }
    override var phase: UITouch.Phase { currentPhase }
    override var majorRadius: CGFloat { 20 }
    override func location(in view: UIView?) -> CGPoint { view?.convert(point, from: nil) ?? point }
}

/// A key grid in a window, and what it typed (space " ", return "\n", delete "⌫").
@MainActor
private final class GridBench {
    let window: UIWindow
    let grid: NativeKeyboardGridView
    private(set) var typed: [String] = []
    private(set) var swipes = 0

    /// Steps of the space bar's trackpad.
    private(set) var columns: [Int] = [], lines: [Int] = []
    private(set) var deletePressEnds = 0

    init(_ layout: KeyboardTestLayout, flicks: Bool = false) throws {
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        window = UIWindow(windowScene: scene)
        window.frame = CGRect(x: 0, y: 0, width: 1000, height: 1000)
        // Key flicks have their own tests: off unless asked for, so a small downward slide on a letter is a tap here.
        grid = layout.makeGrid { $0.keysConfig.keyFlicks = KeyFlickPreference(unfolded: flicks, phone: flicks) }
        grid.frame.origin = CGPoint(x: 90, y: 400)
        window.addSubview(grid)
        grid.layoutIfNeeded()
        grid.onCharacterCommit = { [unowned self] text, _ in typed.append(text) }
        grid.onSpaceTap = { [unowned self] in typed.append(" ") }
        grid.onReturnTap = { [unowned self] in typed.append("\n") }
        grid.onDeletePressBegan = { [unowned self] in typed.append("⌫") } // delete acts on touch-down
        grid.onDeletePressEnded = { [unowned self] in deletePressEnds += 1 }
        grid.onTrackpadMove = { [unowned self] in columns.append($0) }
        grid.onTrackpadMoveVertical = { [unowned self] in lines.append($0) }
        grid.onSwipeCompleted = { [unowned self] _, _, _ in swipes += 1 }
    }

    /// Gives the grid another layout, as a fold, an unfold or a rotation does.
    func change(to layout: KeyboardTestLayout) {
        layout.apply(to: grid)
        grid.layoutIfNeeded()
    }

    /// The centres of `letter`'s keys (two on the split layouts for g, v and space; see `letterFrames`) in the window,
    /// for a grid laid out as `layout` and sitting where this one is. Not read from this grid: it may still have its old keys.
    func centres(of letter: Character, in layout: KeyboardTestLayout) -> [CGPoint] {
        layout.letterFrames(letter).map {
            CGPoint(x: grid.frame.minX + $0.midX, y: grid.frame.minY + $0.midY)
        }
    }

    func down(at point: CGPoint, time: TimeInterval) -> ScreenTouch {
        let touch = ScreenTouch(at: point, time: time)
        grid.touchesBegan([touch], with: nil)
        return touch
    }

    func move(_ touch: ScreenTouch, by drift: CGVector = .zero, time: TimeInterval) {
        touch.point.x += drift.dx
        touch.point.y += drift.dy
        touch.time = time
        touch.currentPhase = .moved
        grid.touchesMoved([touch], with: nil)
    }

    func up(_ touch: ScreenTouch, time: TimeInterval) {
        touch.time = time
        touch.currentPhase = .ended
        grid.touchesEnded([touch], with: nil)
    }

    /// The swipe's trail is drawn, in the look these grids have (its fade sets the trail's own opacity to 0 at once).
    var showsSwipeLine: Bool {
        (grid.layer.sublayers ?? []).contains {
            guard let trail = $0 as? SwipeTrail else { return false }
            return trail.opacity > 0 && (trail.sublayers ?? []).contains { ($0 as? CAShapeLayer)?.path != nil }
        }
    }

    /// The keys are the ones a new grid of `layout` has.
    func hasKeys(of layout: KeyboardTestLayout) -> Bool {
        let fresh = layout.makeGrid()
        return grid.renderedKeyFrames.map(\.kind) == fresh.renderedKeyFrames.map(\.kind)
            && grid.renderedKeyFrames.map(\.visualFrame) == fresh.renderedKeyFrames.map(\.visualFrame)
    }
}

private extension NativeKeyKind {
    /// What a tap on the key adds to `GridBench.typed`.
    var typed: Character? {
        switch self {
        case .space: " "
        case .returnKey: "\n"
        case .delete: "⌫"
        case .character(let raw, _) where raw == ".": "."
        default: letter
        }
    }
}

@MainActor
private extension KeyboardTestLayout {
    static var frameCache: [String: [Character: [CGRect]]] = [:]

    /// The keys that type `letter`: also " ", ".", "\n" and "⌫". None for a key the layout doesn't have.
    func letterFrames(_ letter: Character) -> [CGRect] {
        if let known = Self.frameCache[name] { return known[letter] ?? [] }
        var frames: [Character: [CGRect]] = [:]
        for key in makeGrid().renderedKeyFrames {
            if let typed = key.kind.typed { frames[typed, default: []].append(key.visualFrame) }
        }
        Self.frameCache[name] = frames
        return frames[letter] ?? []
    }
}

@MainActor
private final class DeleteSwipeSpy: KeysGridActions {
    private(set) var words = 0, ended: [Bool] = []
    func deleteSwipeShouldBegin() -> Bool { true }
    func deleteSwipeMoved(words: Int) { self.words = words }
    func deleteSwipeEnded(commit: Bool) { ended.append(commit) }
    func performEditingAction(_ action: EditingAction) {}
    func oneHandedSwapSide() {}
    func oneHandedFullWidth() {}
}

/// Taps must stay taps and land on the key under the finger in every layout, whatever the keyboard does meanwhile.
@MainActor
final class TouchStormTests: XCTestCase {
    // MARK: - A grid that moves or changes under a finger

    func testGridMovingUnderARestingFingerTypesTheLetter() throws {
        for layout in KeyboardTestLayout.all {
            for shift in [CGVector(dx: -85, dy: 0), CGVector(dx: 0, dy: -120), CGVector(dx: 85, dy: 60)] {
                let bench = try GridBench(layout)
                let start = CACurrentMediaTime()
                let finger = bench.down(at: bench.centres(of: "m", in: layout)[0], time: start)
                bench.grid.frame.origin.x += shift.dx
                bench.grid.frame.origin.y += shift.dy
                bench.move(finger, by: CGVector(dx: 1, dy: 1), time: start + 0.03)
                XCTAssertFalse(bench.showsSwipeLine, "\(layout) moved by \(shift): a resting finger is not a swipe")
                bench.up(finger, time: start + 0.12)
                XCTAssertEqual(bench.swipes, 0, "\(layout) moved by \(shift)")
                XCTAssertEqual(bench.typed, ["m"], "\(layout) moved by \(shift)")
            }
        }
    }

    /// Every kind of key, both halves' copies, also where the new layout has no such key (the right half's space bar on a
    /// one-piece keyboard, "." on a split one).
    func testFoldingUnderARestingFingerTypesTheKey() throws {
        try forEachChange { from, to in
            for key: Character in ["m", "g", " ", ".", "\n", "⌫"] {
                for copy in from.letterFrames(key).indices {
                    let bench = try GridBench(from), context = "\(from) -> \(to), key \(key.debugDescription) \(copy)"
                    let start = CACurrentMediaTime()
                    let finger = bench.down(at: bench.centres(of: key, in: from)[copy], time: start)
                    bench.change(to: to)
                    bench.move(finger, by: CGVector(dx: 1, dy: 1), time: start + 0.03)
                    XCTAssertEqual(bench.deletePressEnds, 0, "\(context): still held")
                    bench.up(finger, time: start + 0.12)
                    XCTAssertEqual(bench.swipes, 0, context)
                    XCTAssertEqual(bench.typed, [String(key)], context)
                    XCTAssertEqual(bench.deletePressEnds, key == "⌫" ? 1 : 0, "\(context): delete stops repeating")
                    XCTAssertTrue(bench.hasKeys(of: to), "\(context): the keys follow once the finger is up")
                }
            }
        }
        // The test above says nothing about "." unless some layouts have the key and others don't.
        XCTAssertTrue(KeyboardTestLayout.duoUnfolded.contains { !$0.letterFrames(".").isEmpty })
        XCTAssertTrue(KeyboardTestLayout.duoUnfolded.contains { $0.letterFrames(".").isEmpty })
    }

    /// The same for taps at the very edges of a key's touch area, which can lie far from its face (a split space bar's half,
    /// a and l at the ends of their row): what a tap types doesn't depend on the keyboard changing under it.
    func testFoldingUnderATapAtTheEdgeOfAKeyChangesNothing() throws {
        var taps = 0
        try forEachChange { from, to in
            let still = try GridBench(from), folded = try GridBench(from)
            for key in from.makeGrid().renderedHitFrames where [" ", ".", "\n", "⌫", "a", "l"].contains(key.kind.typed) {
                let hit = key.hitFrame.intersection(still.grid.bounds).insetBy(dx: 1, dy: 1)
                for point in [CGPoint(x: hit.minX, y: hit.midY), CGPoint(x: hit.maxX, y: hit.midY),
                              CGPoint(x: hit.midX, y: hit.minY), CGPoint(x: hit.midX, y: hit.maxY)] {
                    let place = CGPoint(x: still.grid.frame.minX + point.x, y: still.grid.frame.minY + point.y)
                    let start = CACurrentMediaTime(), typedBefore = still.typed.count
                    still.up(still.down(at: place, time: start), time: start + 0.12)
                    let finger = folded.down(at: place, time: start)
                    folded.change(to: to)
                    folded.move(finger, by: CGVector(dx: 1, dy: 0), time: start + 0.03)
                    folded.up(finger, time: start + 0.12)
                    folded.change(to: from)
                    XCTAssertEqual(still.typed.count, typedBefore + 1, "\(from), \(key.kind) at \(point)")
                    guard folded.typed == still.typed else {
                        return XCTFail("\(from) -> \(to), \(key.kind) at \(point): \(folded.typed.suffix(1)), not \(still.typed.suffix(1))")
                    }
                    taps += 1
                }
            }
        }
        XCTAssertGreaterThan(taps, 200)
    }

    /// Shift or 123 is held while the keyboard changes: other keys lie under the finger now, which hasn't gone anywhere.
    /// A slide after that still types the key it ends on.
    func testAHeldShiftOr123DoesNotSlideWhenTheKeyboardChanges() throws {
        try forEachChange { from, to in
            for key in from.makeGrid().renderedKeyFrames where key.kind == .shift || key.kind == .pageToggle {
                let bench = try GridBench(from), context = "\(from) -> \(to), \(key.kind)"
                let place = CGPoint(x: bench.grid.frame.minX + key.visualFrame.midX, y: bench.grid.frame.minY + key.visualFrame.midY)
                let start = CACurrentMediaTime()
                let finger = bench.down(at: place, time: start)
                bench.change(to: to)
                for step in 1...3 { bench.move(finger, by: CGVector(dx: 1, dy: -1), time: start + 0.05 * Double(step)) }
                bench.up(finger, time: start + 0.2)
                XCTAssertEqual(bench.typed, [], context)
                XCTAssertEqual(bench.deletePressEnds, 0, context)

                let slid = try GridBench(from)
                let slider = slid.down(at: place, time: start)
                slid.change(to: to)
                slid.move(slider, by: CGVector(dx: 1, dy: 0), time: start + 0.05)
                let goal = slid.centres(of: "k", in: to)[0]
                for _ in 1...5 {
                    slid.move(slider, by: CGVector(dx: (goal.x - slider.point.x) / 2, dy: (goal.y - slider.point.y) / 2), time: start + 0.1)
                }
                slid.move(slider, by: CGVector(dx: goal.x - slider.point.x, dy: goal.y - slider.point.y), time: start + 0.2)
                slid.up(slider, time: start + 0.25)
                XCTAssertEqual(slid.typed, ["k"], "\(context), then a slide")
            }
        }
    }

    /// A delete swipe whose finger UIKit dropped without a word takes its preview down.
    func testALostDeleteSwipeTakesItsPreviewDown() throws {
        let layout = KeyboardTestLayout.duoOpenLandscapeFull
        let bench = try GridBench(layout), spy = DeleteSwipeSpy()
        bench.grid.keysActions = spy
        let start = CACurrentMediaTime()
        let finger = bench.down(at: bench.centres(of: "⌫", in: layout)[0], time: start)
        for step in 1...4 { bench.move(finger, by: CGVector(dx: -30, dy: 0), time: start + 0.03 * Double(step)) }
        XCTAssertGreaterThan(spy.words, 0)
        finger.currentPhase = .cancelled
        bench.up(bench.down(at: bench.centres(of: "k", in: layout)[0], time: start + 0.4), time: start + 0.5)
        XCTAssertEqual(spy.ended, [false], "nothing deleted, and the preview is gone")
        XCTAssertEqual(bench.typed.last, "k")
    }

    /// A finger dragged well away still cancels its tap when the new layout doesn't have its key.
    func testDraggingAwayCancelsATapWhoseKeyIsGone() throws {
        let from = KeyboardTestLayout.duoOpenLandscapeFull, to = KeyboardTestLayout.duoOpenLandscapeSplit
        let bench = try GridBench(from)
        let start = CACurrentMediaTime()
        let finger = bench.down(at: try XCTUnwrap(bench.centres(of: ".", in: from).first), time: start)
        bench.change(to: to)
        bench.move(finger, by: CGVector(dx: 0, dy: -70), time: start + 0.1)
        bench.up(finger, time: start + 0.15)
        XCTAssertEqual(bench.typed, [])
    }

    /// "." loses its key in one change and gets it back, elsewhere, in the next.
    func testATapWhoseKeyComesBackIsTyped() throws {
        let path = [KeyboardTestLayout.duoOpenLandscapeFull, .duoOpenLandscapeSplit, .duoOpenPortraitFull]
        let bench = try GridBench(path[0])
        let start = CACurrentMediaTime()
        let finger = bench.down(at: try XCTUnwrap(bench.centres(of: ".", in: path[0]).first), time: start)
        bench.change(to: path[1])
        bench.change(to: path[2])
        bench.up(finger, time: start + 0.15)
        XCTAssertEqual(bench.typed, ["."])
    }

    /// The page changed while a finger was on a letter (the rebuild waits for it), then the keyboard folded.
    func testALetterWhosePageIsGoneIsStillTyped() throws {
        try forEachChange { from, to in
            let bench = try GridBench(from)
            let start = CACurrentMediaTime()
            let finger = bench.down(at: bench.centres(of: "k", in: from)[0], time: start)
            bench.grid.page = .numbers
            bench.change(to: to)
            bench.up(finger, time: start + 0.12)
            XCTAssertEqual(bench.typed, ["k"], "\(from) -> \(to)")
        }
    }

    /// A tap near its key's edge is still nearest to that key when the key is another size after the fold, and teaches
    /// nothing about where this user's taps land.
    func testATapKeepsItsPlaceOnAKeyThatChangedSize() throws {
        try forEachChange { from, to in
            for side in [-0.45, 0.45] {
                let bench = try GridBench(from), context = "\(from) -> \(to), \(side) of the key"
                var likeliest: Character?
                bench.grid.onLetterTapGeometry = { likeliest = $0.max { $0.value < $1.value }?.key }
                let key = from.letterFrames("k")[0], centre = bench.centres(of: "k", in: from)[0]
                let start = CACurrentMediaTime()
                let finger = bench.down(at: CGPoint(x: centre.x + side * key.width, y: centre.y), time: start)
                bench.change(to: to)
                bench.up(finger, time: start + 0.1)
                XCTAssertEqual(bench.typed, ["k"], context)
                XCTAssertEqual(likeliest, "k", context)
                bench.grid.labelPendingTaps(word: "k", stood: true)
                bench.grid.labelPendingTaps(word: "", stood: false)
                XCTAssertTrue(bench.grid.touchModel.stats.isEmpty, "\(context): nothing learned")
            }
        }
    }

    /// With key flicks on, a held letter doesn't become its symbol because the keyboard changed under it.
    func testAHeldLetterDoesNotFlickWhenTheKeyboardChanges() throws {
        for from in KeyboardTestLayout.duoUnfolded {
            for to in KeyboardTestLayout.duoUnfolded where to.name != from.name {
                for key: Character in ["q", "z", "p", "m"] {
                    let bench = try GridBench(from, flicks: true)
                    let start = CACurrentMediaTime()
                    let finger = bench.down(at: bench.centres(of: key, in: from)[0], time: start)
                    bench.change(to: to)
                    bench.move(finger, by: CGVector(dx: 0, dy: 3), time: start + 0.05)
                    bench.up(finger, time: start + 0.1)
                    XCTAssertEqual(bench.typed, [String(key)], "\(from) -> \(to)")
                }
            }
        }
    }

    /// The keyboard slides under a held space bar before the trackpad begins: the cursor then moves with the finger only,
    /// as on a keyboard that stayed.
    func testTrackpadStartsAtTheFingerOnAKeyboardThatMoved() throws {
        var pairs: [(name: String, still: GridBench, moved: GridBench, fingers: [ScreenTouch])] = []
        let start = CACurrentMediaTime()
        for layout in KeyboardTestLayout.all {
            let still = try GridBench(layout), moved = try GridBench(layout)
            let fingers = [still, moved].map { $0.down(at: $0.centres(of: " ", in: layout)[0], time: start) }
            moved.grid.frame.origin.x -= 85
            moved.grid.frame.origin.y += 120
            pairs.append((layout.name, still, moved, fingers))
        }
        RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.7)) // the trackpad begins after 0.46 s
        for (name, still, moved, fingers) in pairs {
            for (bench, finger) in zip([still, moved], fingers) {
                bench.move(finger, time: start + 0.8)
                XCTAssertEqual(bench.columns + bench.lines, [], "\(name): a finger at rest moves nothing")
                for step in 1...6 { bench.move(finger, by: CGVector(dx: 8, dy: 0), time: start + 0.8 + 0.02 * Double(step)) }
                bench.up(finger, time: start + 1)
            }
            XCTAssertGreaterThan(still.columns.reduce(0, +), 0, "\(name): the drag moves the cursor")
            XCTAssertEqual(moved.columns, still.columns, name)
            XCTAssertEqual(moved.lines, still.lines, name)
            XCTAssertEqual(moved.typed, [], "\(name): no space")
        }
    }

    /// The other thumb is still down when the first key of the new layout is tapped.
    func testTapOnTheNewLayoutWhileAnotherFingerIsStillDown() throws {
        try forEachChange { from, to in
            let bench = try GridBench(from)
            let start = CACurrentMediaTime()
            let first = bench.down(at: bench.centres(of: "a", in: from)[0], time: start)
            bench.change(to: to)
            let second = bench.down(at: bench.centres(of: "p", in: to)[0], time: start + 0.1)
            bench.up(first, time: start + 0.14)
            bench.up(second, time: start + 0.2)
            XCTAssertEqual(bench.typed, ["a", "p"], "\(from) -> \(to)")
            XCTAssertTrue(bench.hasKeys(of: to), "\(from) -> \(to)")
        }
    }

    /// A touch UIKit cancelled without telling the grid must not leave it with the old layout's keys.
    func testAFingerLostDuringAFoldLeavesTheNewKeys() throws {
        try forEachChange { from, to in
            let bench = try GridBench(from)
            let start = CACurrentMediaTime()
            let lost = bench.down(at: bench.centres(of: "a", in: from)[0], time: start)
            bench.change(to: to)
            lost.currentPhase = .cancelled
            let next = bench.down(at: bench.centres(of: "p", in: to)[0], time: start + 0.5)
            bench.up(next, time: start + 0.58)
            XCTAssertEqual(bench.typed.last, "p", "\(from) -> \(to)")
            XCTAssertTrue(bench.hasKeys(of: to), "\(from) -> \(to)")
        }
    }

    // MARK: - Swipes

    /// Right after another tap, a finger must travel further before it counts as a swipe. With two thumbs the earlier
    /// tap is often committed after this finger landed.
    func testFastTypingGuardHoldsWhenTheThumbsOverlap() throws {
        for layout in KeyboardTestLayout.all {
            let bench = try GridBench(layout)
            let pitch = bench.grid.letterKeyWidth
            let now = CACurrentMediaTime()
            let first = bench.down(at: bench.centres(of: "t", in: layout)[0], time: now - 0.05)
            let second = bench.down(at: bench.centres(of: "o", in: layout)[0], time: now - 0.02)
            bench.up(first, time: now)
            bench.move(second, by: CGVector(dx: -1.4 * pitch, dy: 0), time: now + 0.06)
            bench.up(second, time: now + 0.12)
            XCTAssertEqual(bench.swipes, 0, layout.name)
        }
    }

    /// The guards above must not cost real swipes.
    func testADrawnWordIsStillASwipe() throws {
        for layout in KeyboardTestLayout.all {
            let bench = try GridBench(layout)
            let points = "hello".compactMap { bench.centres(of: $0, in: layout).first }
            let start = CACurrentMediaTime() + 1
            let finger = bench.down(at: points[0], time: start)
            for (index, point) in points.enumerated().dropFirst() {
                for step in 1...6 {
                    let f = CGFloat(step) / 6, from = points[index - 1]
                    let target = CGPoint(x: from.x + (point.x - from.x) * f, y: from.y + (point.y - from.y) * f)
                    bench.move(finger, by: CGVector(dx: target.x - finger.point.x, dy: target.y - finger.point.y),
                               time: start + 0.15 * (Double(index - 1) + Double(f)))
                }
            }
            XCTAssertTrue(bench.showsSwipeLine, "\(layout): the line follows the finger")
            bench.up(finger, time: start + 0.65)
            XCTAssertEqual(bench.swipes, 1, layout.name)
            XCTAssertEqual(bench.typed, [], layout.name)
            XCTAssertFalse(bench.showsSwipeLine, "\(layout): the line goes with the finger")
        }
    }

    func testNoSwipeLineStaysAfterTheKeyboardDropsItsTouches() throws {
        for layout in KeyboardTestLayout.all {
            let bench = try GridBench(layout)
            let start = CACurrentMediaTime() + 1
            let finger = bench.down(at: bench.centres(of: "m", in: layout)[0], time: start)
            bench.move(finger, by: CGVector(dx: -3 * bench.grid.letterKeyWidth, dy: 0), time: start + 0.2)
            XCTAssertTrue(bench.showsSwipeLine, "\(layout): the swipe began")
            bench.grid.cancelAllTouches() // the keyboard is dismissed, or the emoji panel opens
            XCTAssertFalse(bench.showsSwipeLine, layout.name)
        }
    }

    // MARK: - Learned touch offsets

    /// Unfolded, learning moves letters only: a tap in the middle of space, delete, shift, return... stays that key. (On
    /// the narrower keyboards the learned offset also moves taps there, which types better; see `learnedHitPoint`.)
    func testLearnedOffsetsNeverMoveATapOffAnotherKey() throws {
        for layout in KeyboardTestLayout.all where layout.name.hasPrefix("duo-open") {
            for offset in [CGVector(dx: 0.35, dy: 0), CGVector(dx: -0.35, dy: 0), CGVector(dx: 0, dy: 0.35), CGVector(dx: 0, dy: -0.35)] {
                let bench = try GridBench(layout)
                learn(offset, on: bench.grid)
                for key in bench.grid.renderedKeyFrames where key.kind.letter == nil {
                    for fx in [0.25, 0.5, 0.75] {
                        let point = CGPoint(x: key.visualFrame.minX + key.visualFrame.width * fx, y: key.visualFrame.midY)
                        XCTAssertEqual(bench.grid.resolvedKeyKind(at: point), key.kind,
                                       "\(layout) learned \(offset), \(Int(fx * 100))% across \(key.kind)")
                    }
                }
            }
        }
    }

    /// Unfolded, someone who always lands a third of a key to the right gets what someone who lands on the keys gets, also
    /// where the next-letter odds decide between two keys. The odds for g are weak on purpose: with strong ones g wins
    /// whether the offset is counted once or twice. (The other keyboards count it twice there, as they always have.)
    func testALearnedOffsetCountsOnce() throws {
        for layout in KeyboardTestLayout.duoUnfolded {
            let plain = try GridBench(layout).grid, learned = try GridBench(layout).grid
            learn(CGVector(dx: 0.3, dy: 0), on: learned)
            for grid in [plain, learned] {
                grid.activeWordPrefix = "testin"
                grid.letterPriorProvider = { _ in ["g": 0.10, "e": 0.90] }
                grid.wordEndProbabilityProvider = { _ in 0 }
            }
            let f = layout.letterFrames("f")[0], g = layout.letterFrames("g")[0]
            // 21 taps and more make the offset count n / (n + 20) of what was measured.
            let moved = 0.3 * 80 / (80.0 + 20) * (f.width + learned.metrics.keyGap)
            for step in 0...20 {
                let point = CGPoint(x: f.midX + (g.midX - f.midX) * CGFloat(step) / 20, y: f.midY)
                XCTAssertEqual(learned.resolvedKeyKind(at: CGPoint(x: point.x + moved, y: point.y)),
                               plain.resolvedKeyKind(at: point), "\(layout), \(step * 5)% of the way from f to g")
            }
        }
    }

    /// The split layouts draw g and v on both halves. Taps on either copy are learned, each against its own key.
    func testTapsOnTheRightHandCopiesAreLearned() throws {
        for layout in [KeyboardTestLayout.duoOpenLandscapeSplit, .duoOpenPortraitSplit] {
            for letter: Character in ["g", "v"] {
                let copies = layout.letterFrames(letter)
                XCTAssertEqual(copies.count, 2, "\(layout) \(letter)")
                for (index, key) in copies.enumerated() {
                    let grid = try GridBench(layout).grid
                    let pitch = key.width + grid.metrics.keyGap
                    learnTaps(on: letter, at: CGPoint(x: key.midX + 0.25 * pitch, y: key.midY), grid: grid)
                    let stat = grid.touchModel.stats.first { $0.key.hasSuffix("|\(letter)") }?.value
                    XCTAssertEqual(stat?.dx ?? 0, 0.25, accuracy: 0.01, "\(layout), copy \(index) of \(letter)")
                }
            }
        }
    }

    /// Thumbs reach differently on the wide and the tall unfolded keyboard: neither learns from the other.
    func testUnfoldedOrientationsLearnApart() throws {
        for (landscape, portrait) in [(KeyboardTestLayout.duoOpenLandscapeSplit, KeyboardTestLayout.duoOpenPortraitSplit),
                                      (.duoOpenLandscapeFull, .duoOpenPortraitFull)] {
            let bench = try GridBench(landscape)
            learnTaps(on: "k", dx: 0.3, layout: landscape, grid: bench.grid)
            bench.change(to: portrait)
            learnTaps(on: "k", dx: -0.3, layout: portrait, grid: bench.grid)
            let learned = bench.grid.touchModel.stats.filter { $0.key.hasSuffix("|k") }.map(\.value.dx).sorted()
            XCTAssertEqual(learned.count, 2, "\(landscape) and \(portrait)")
            XCTAssertEqual(learned.first ?? 0, -0.3, accuracy: 0.01, portrait.name)
            XCTAssertEqual(learned.last ?? 0, 0.3, accuracy: 0.01, landscape.name)
        }
    }

    /// A word is learned one word later. If the keyboard turned in between, it still belongs to the way it was typed.
    func testTheLastWordBeforeATurnIsLearnedWhereItWasTyped() throws {
        for (from, to) in [(KeyboardTestLayout.duoOpenLandscapeFull, KeyboardTestLayout.duoOpenPortraitFull),
                           (.duoOpenPortraitFull, .duoOpenLandscapeFull), (.duoOpenLandscapeSplit, .duoOpenLandscapeFull)] {
            let expected = try GridBench(from)
            learnTaps(on: "k", dx: 0.3, layout: from, grid: expected.grid)
            let bench = try GridBench(from)
            let key = from.letterFrames("k")[0]
            for _ in 0..<20 { bench.grid.noteLetterTap("k", at: CGPoint(x: key.midX + 10, y: key.midY)) }
            bench.grid.labelPendingTaps(word: String(repeating: "k", count: 20), stood: true)
            bench.change(to: to)
            bench.grid.labelPendingTaps(word: "", stood: false)
            XCTAssertEqual(Set(bench.grid.touchModel.stats.keys), Set(expected.grid.touchModel.stats.keys), "\(from) -> \(to)")
            XCTAssertFalse(expected.grid.touchModel.stats.isEmpty)
        }
    }

    /// Offsets learned while both unfolded orientations shared one entry are dropped; the others are kept.
    func testOldSharedUnfoldedOffsetsAreDropped() throws {
        let suite = "touch-storm-tests"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let stat = TouchModelStore.Stat(n: 50, dx: 0.2, dy: 0)
        let old = ["wideMerged|k": stat, "wideSplit-split|k": stat, "foldClosed|k": stat, "wideMerged-portrait|k": stat]
        defaults.set(try JSONEncoder().encode(old), forKey: "touch.model.v1")
        XCTAssertEqual(Set(TouchModelStore(defaults: defaults).stats.keys), ["foldClosed|k", "wideMerged-portrait|k"])
    }

    // MARK: - Key pitch and late rebuilds

    /// The swipe distance unit is one key in every language: on AZERTY q and w are in different rows.
    func testKeyPitchIsOneKeyInEveryLanguage() {
        for layout in KeyboardTestLayout.all {
            for language in [KeyboardLanguage.english, .german, .french, .spanish, .portuguese] {
                for side in [OneHandedSide.off, .left] where side == .off || layout.widthClass == .largePhone {
                    let grid = layout.makeGrid {
                        $0.letterLayout = .forLanguage(language)
                        $0.keysConfig.oneHandedSide = side
                    }
                    let widths = grid.renderedKeyFrames.filter { $0.kind.letter != nil }.map(\.visualFrame.width).sorted()
                    let pitch = widths[widths.count / 2] + grid.metrics.keyGap
                    XCTAssertEqual(grid.letterKeyWidth, pitch, accuracy: pitch * 0.12, "\(layout) \(language) \(side)")
                }
            }
        }
    }

    /// A page change that waited for a finger UIKit then lost still happens before the next tap is read.
    func testAPageChangeThatWaitedForALostFingerStillHappens() throws {
        for layout in KeyboardTestLayout.all {
            let bench = try GridBench(layout)
            let start = CACurrentMediaTime()
            let lost = bench.down(at: bench.centres(of: "a", in: layout)[0], time: start)
            bench.grid.page = .numbers
            lost.currentPhase = .cancelled
            let next = bench.down(at: bench.centres(of: "q", in: layout)[0], time: start + 0.5)
            bench.up(next, time: start + 0.58)
            XCTAssertEqual(bench.typed.last, "1", layout.name)
        }
    }

    // MARK: - The storm

    /// Two thumbs, thousands of taps on letters, space, ".", return and delete, with small slides, overlaps and
    /// rests, while touches get lost or cancelled and the keyboard rebuilds, moves, folds and disappears. The same storm every run.
    func testTapStorm() throws {
        for (index, layout) in KeyboardTestLayout.all.enumerated() {
            let folds = index % 2 == 0
            let result = try storm(on: layout, taps: 1500, folds: folds, seed: UInt64(index + 1))
            XCTAssertEqual(result.swipes, 0, "\(layout): taps that became swipes")
            XCTAssertEqual(result.staleLines, 0, "\(layout): times a swipe line was left on the keys")
            XCTAssertNil(result.firstWrongTap, "\(layout)")
            XCTAssertTrue(result.endsWithItsOwnKeys, "\(layout): the grid ends with the keys of its size")
        }
    }

    private struct StormResult {
        var swipes = 0, staleLines = 0
        var firstWrongTap: String?
        var endsWithItsOwnKeys = false
    }

    private struct Live {
        var touch: ScreenTouch?
        let index: Int
        let drift: CGVector
        let middle: TimeInterval, end: TimeInterval
        var movedOnce = false
    }

    private func storm(on first: KeyboardTestLayout, taps: Int, folds: Bool, seed: UInt64) throws -> StormResult {
        var random = StormRandom(state: seed)
        func pick(_ range: ClosedRange<Double>) -> Double { Double.random(in: range, using: &random) }
        let bench = try GridBench(first)
        var layout = first, result = StormResult()
        // What each tap should type, and whether losing it is fine (its touch was lost, or the keyboard went away).
        var wanted: [(letter: String, mayBeLost: Bool, note: String)] = []
        var live: [Live] = []
        var clock = CACurrentMediaTime() + 1
        var log: [String] = [] // what happened, to explain a wrong tap
        let letters = Array("qwertyuiopasdfghjklzxcvbnmmmm   ..\n⌫")

        func advance(to time: TimeInterval) {
            while true {
                let next = live.indices.min { due(live[$0]) < due(live[$1]) }
                guard let next, due(live[next]) <= time else { return }
                guard let touch = live[next].touch else { live.remove(at: next); continue }
                if !live[next].movedOnce {
                    live[next].movedOnce = true
                    bench.move(touch, by: live[next].drift, time: live[next].middle)
                } else {
                    bench.up(touch, time: live[next].end)
                    live.remove(at: next)
                    if live.isEmpty, bench.showsSwipeLine { result.staleLines += 1 }
                }
            }
        }
        func due(_ item: Live) -> TimeInterval { item.movedOnce ? item.end : item.middle }

        for index in 0..<taps {
            let rests = index % 40 == 39 // a finger that rests a while, on its own
            clock += pick(0.06...0.22)
            if rests { clock += 0.3 }
            advance(to: clock)
            // Two thumbs; and return types on lift only, so the next tap waits for it to keep the order known.
            if live.count >= 2 || live.contains(where: { wanted[$0.index].letter == "\n" }) {
                clock = live.map(\.end).max()!
                advance(to: clock)
            }
            var letter = letters.randomElement(using: &random)!
            if layout.letterFrames(letter).isEmpty { letter = "m" } // no "." on the split keyboard
            let centre = bench.centres(of: letter, in: layout).randomElement(using: &random)!
            let point = CGPoint(x: centre.x + pick(-4...4), y: centre.y + pick(-4...4))
            let hold = rests ? 0.9 : pick(0.04...0.15), slide = pick(0...20), angle = pick(0...(2 * .pi))
            wanted.append((String(letter), false, "tap \(index) on \(letter.debugDescription) in \(layout)"))
            autoreleasepool {
                live.append(Live(touch: bench.down(at: point, time: clock), index: index,
                                 drift: CGVector(dx: slide * cos(angle), dy: slide * sin(angle)),
                                 middle: clock + hold * 0.6, end: clock + hold))
            }
            let event = Int.random(in: 0..<40, using: &random)
            log.append("\(index)\(letter) typed=\(bench.typed.count) down=\(live.count) slide=\(Int(slide)) event=\(event)")
            switch event {
            case 0: // UIKit lets go of a touch and never says so
                autoreleasepool { let last = live.removeLast(); wanted[last.index].mayBeLost = true }
            case 1: // ...or cancels it, saying so or not
                let last = live.removeLast()
                wanted[last.index].mayBeLost = true
                last.touch?.currentPhase = .cancelled
                if Bool.random(using: &random), let touch = last.touch { bench.grid.touchesCancelled([touch], with: nil) }
            case 2:
                bench.grid.rebuildKeys()
            case 3: // the platter slides
                bench.grid.frame.origin = CGPoint(x: pick(0...170), y: pick(250...550))
                for item in live { if let touch = item.touch { bench.move(touch, time: clock + 0.01) } }
            case 4 where folds:
                layout = KeyboardTestLayout.all.randomElement(using: &random)!
                bench.change(to: layout)
                for item in live { if let touch = item.touch { bench.move(touch, time: clock + 0.01) } }
            case 5: // the keyboard goes away and comes back
                for item in live { wanted[item.index].mayBeLost = true }
                bench.grid.cancelAllTouches()
                if live.isEmpty == false, bench.showsSwipeLine { result.staleLines += 1 }
            default: break
            }
        }
        advance(to: .infinity)
        bench.grid.setNeedsLayout()
        bench.grid.layoutIfNeeded()
        if bench.showsSwipeLine { result.staleLines += 1 }
        result.swipes = bench.swipes
        result.endsWithItsOwnKeys = bench.hasKeys(of: layout)

        // Every place the typed text could be read up to, given that some taps may be missing.
        var places: Set<Int> = [0]
        for tap in wanted {
            var next = Set(places.filter { $0 < bench.typed.count && bench.typed[$0] == tap.letter }.map { $0 + 1 })
            if tap.mayBeLost { next.formUnion(places) }
            if next.isEmpty {
                let at = places.max() ?? 0
                let number = wanted.firstIndex { $0.note == tap.note } ?? 0
                result.firstWrongTap = "\(tap.note) typed \(at < bench.typed.count ? bench.typed[at] : "nothing"); around it "
                    + log[max(0, number - 3)..<min(log.count, number + 4)].joined(separator: ", ")
                    + "; typed \(bench.typed[max(0, at - 4)..<min(bench.typed.count, at + 5)].joined())"
                return result
            }
            places = next
        }
        if !places.contains(bench.typed.count) { result.firstWrongTap = "keys typed that no tap was aimed at" }
        return result
    }

    // MARK: - Helpers

    /// Every change of layout a Duo makes: folding, unfolding, turning, and the ••• menu's Split / Full.
    private func forEachChange(_ body: (KeyboardTestLayout, KeyboardTestLayout) throws -> Void) rethrows {
        let duo = [KeyboardTestLayout.duoClosed, .duoClosedLandscape] + KeyboardTestLayout.duoUnfolded
        for from in duo { for to in duo where to.name != from.name { try body(from, to) } }
    }

    /// Teaches the grid that every letter tap lands `offset` (in key pitches) from the key's centre.
    private func learn(_ offset: CGVector, on grid: NativeKeyboardGridView) {
        for key in grid.renderedKeyFrames {
            guard let letter = key.kind.letter else { continue }
            let point = CGPoint(x: key.visualFrame.midX + offset.dx * (key.visualFrame.width + grid.metrics.keyGap),
                                y: key.visualFrame.midY + offset.dy * (key.visualFrame.height + grid.metrics.rowGap))
            learnTaps(on: letter, at: point, grid: grid)
        }
    }

    private func learnTaps(on letter: Character, dx: Double, layout: KeyboardTestLayout, grid: NativeKeyboardGridView) {
        let key = layout.letterFrames(letter)[0]
        learnTaps(on: letter, at: CGPoint(x: key.midX + dx * (key.width + grid.metrics.keyGap), y: key.midY), grid: grid)
    }

    /// 80 taps on `letter` in words that stood.
    private func learnTaps(on letter: Character, at point: CGPoint, grid: NativeKeyboardGridView) {
        for _ in 0..<4 {
            for _ in 0..<20 { grid.noteLetterTap(letter, at: point) }
            grid.labelPendingTaps(word: String(repeating: letter, count: 20), stood: true)
        }
        grid.labelPendingTaps(word: "", stood: false) // the next word: the one before it is learned now
    }
}

private struct StormRandom: RandomNumberGenerator {
    var state: UInt64
    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }
}
