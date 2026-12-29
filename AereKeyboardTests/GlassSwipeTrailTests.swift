import UIKit
import XCTest

/// The Glass Drop and Glass Ribbon trails (AereKeyboard/GlassSwipeTrail.swift).
@MainActor
final class GlassSwipeTrailTests: XCTestCase {
    private typealias Path = GlassTrailPath

    /// A finger crossing the keys in bends, about 400 points a second, 120 touches a second.
    private func finger(_ t: TimeInterval) -> CGPoint {
        let x: Double = 30 + 367 * t
        let wide: Double = 45 * sin(t * 9), narrow: Double = 12 * sin(t * 21)
        return CGPoint(x: x, y: 70 + wide + narrow)
    }

    private func path(_ shape: Path.Shape, until end: TimeInterval, scale: CGFloat = 1, isStill: Bool = false) -> Path {
        var path = Path(shape, scale: scale, isStill: isStill)
        for i in 0...Int((end * 120).rounded()) { path.add(finger(Double(i) / 120), at: Double(i) / 120) }
        return path
    }

    /// How far `p` is from the capsule's middle line.
    private func distance(_ p: CGPoint, _ c: Path.Capsule) -> CGFloat {
        let half = (c.length - c.width) / 2, dx = p.x - c.center.x, dy = p.y - c.center.y
        let ux: CGFloat = cos(c.angle), uy: CGFloat = sin(c.angle)
        let along: CGFloat = max(-half, min(half, dx * ux + dy * uy))
        return hypot(dx - along * ux, dy - along * uy)
    }

    // MARK: Drop

    func testTheDropIsAHeadAtTheFingerWithATaperingTail() throws {
        let shown = path(.drop, until: 0.8).capsules(at: 0.8)
        XCTAssertEqual(shown.count, 8)
        let head = try XCTUnwrap(shown[0])
        XCTAssertEqual(head.center, finger(0.8))
        XCTAssertEqual(head.length, 42)
        XCTAssertEqual(head.width, 42)
        let tail = shown.dropFirst().compactMap { $0 }
        XCTAssertGreaterThan(tail.count, 3)
        for (a, b) in zip(tail, tail.dropFirst()) { XCTAssertGreaterThan(a.width, b.width) }
        for piece in tail { XCTAssertLessThan(hypot(piece.center.x - head.center.x, piece.center.y - head.center.y), 112) }
    }

    func testARestingFingersTailFlowsBackIntoTheHead() {
        let drop = path(.drop, until: 0.8)
        var last = CGFloat.infinity
        for wait in stride(from: 0.0, through: 0.24, by: 0.02) {
            let shown = drop.capsules(at: 0.8 + wait).compactMap { $0 }
            let reach = shown.map { hypot($0.center.x - shown[0].center.x, $0.center.y - shown[0].center.y) }.max() ?? 0
            XCTAssertLessThanOrEqual(reach, last + 0.01, "after \(wait) s")
            last = reach
        }
        XCTAssertEqual(drop.capsules(at: 1.04).compactMap { $0 }.count, 1, "the head alone")
        XCTAssertFalse(drop.isSettled(at: 0.9, began: 0))
        XCTAssertTrue(drop.isSettled(at: 1.04, began: 0))
    }

    func testReduceMotionIsTheHeadAlone() {
        let drop = path(.drop, until: 0.8, isStill: true)
        XCTAssertEqual(drop.capsules(at: 0.8).compactMap { $0 }.count, 1)
        XCTAssertEqual(drop.presence(at: 0.8, began: 0.8, lifted: nil), 1)
        XCTAssertEqual(drop.presence(at: 0.8, began: 0, lifted: 0.8), 0)
    }

    // MARK: Ribbon

    func testTheRibbonCoversTheLastHalfSecondOfThePath() {
        let now = 0.85
        let shown = path(.ribbon, until: now).capsules(at: now)
        XCTAssertEqual(shown.count, 18)
        let pieces = shown.compactMap { $0 }
        for t in stride(from: now - 0.4, through: now, by: 0.01) {
            let nearest = pieces.map { distance(finger(t), $0) }.min() ?? .infinity
            XCTAssertLessThan(nearest, 5, "on the path \(now - t) s ago")
        }
        XCTAssertGreaterThan(pieces.map { distance(finger(0.1), $0) }.min() ?? 0, 30, "what is older is gone")
        XCTAssertEqual(pieces.map(\.width).max() ?? 0, 16, accuracy: 0.001)
        XCTAssertLessThan(pieces.map(\.width).min() ?? 16, 12, "thin where it starts")
    }

    /// Round a sharp corner each piece turns a little from the one before it, and the ribbon still starts and ends on the path.
    func testTheRibbonTurnsCornersRoundly() throws {
        let corner = [CGPoint(x: 40, y: 20), CGPoint(x: 140, y: 20), CGPoint(x: 140, y: 120)]
        var path = Path(.ribbon)
        for i in 0...48 {
            let t = CGFloat(i) / 24, leg = min(1, Int(t)), f = t - CGFloat(leg)
            path.add(CGPoint(x: corner[leg].x + (corner[leg + 1].x - corner[leg].x) * f,
                             y: corner[leg].y + (corner[leg + 1].y - corner[leg].y) * f), at: Double(i) / 120)
        }
        let pieces = path.capsules(at: 0.4).compactMap { $0 }
        XCTAssertLessThan(pieces.map { distance(corner[0], $0) }.min() ?? 9, 0.01)
        XCTAssertLessThan(pieces.map { distance(corner[2], $0) }.min() ?? 9, 0.01)
        let fromCorner = try XCTUnwrap(pieces.map { distance(corner[1], $0) }.min())
        XCTAssertGreaterThan(fromCorner, 1.5, "round it, not to its point")
        XCTAssertLessThan(fromCorner, 8, "but near it")
        let turns = zip(pieces, pieces.dropFirst()).map { abs($1.angle - $0.angle) }
        XCTAssertLessThan(turns.max() ?? 9, .pi / 2 - 0.2, "in more than one step")
        XCTAssertLessThan(pieces[0].width, 9, "thin where it starts")
    }

    /// Between its ends the ribbon lies still while the finger moves on, each piece in the same view.
    func testTheRibbonDoesntCrawl() {
        let a = path(.ribbon, until: 0.8).capsules(at: 0.8), b = path(.ribbon, until: 0.8 + 1.0 / 60).capsules(at: 0.8 + 1.0 / 60)
        let same = zip(a, b).filter { a, b in
            guard let a, let b else { return false }
            return hypot(a.center.x - b.center.x, a.center.y - b.center.y) < 0.001 && abs(a.length - a.width - b.length + b.width) < 0.001
        }
        XCTAssertGreaterThanOrEqual(same.count, 5)
    }

    func testHoweverFastTheSwipeThereAreNoMorePieces() {
        for shape in [Path.Shape.drop, .ribbon] {
            var path = Path(shape)
            for i in 0..<4000 {
                let x: Double = 400 + 380 * sin(Double(i) / 9), y: Double = 100 + 90 * cos(Double(i) / 7)
                path.add(CGPoint(x: x, y: y), at: Double(i) / 240)
                if i % 50 == 0 {
                    let shown = path.capsules(at: Double(i) / 240)
                    XCTAssertEqual(shown.count, path.count)
                    for piece in shown.compactMap({ $0 }) {
                        XCTAssertTrue(piece.center.x.isFinite && piece.center.y.isFinite && piece.angle.isFinite)
                        XCTAssertLessThan(piece.length, 60)
                    }
                }
            }
            XCTAssertLessThan(path.sampleCount, 200, "what the trail forgot is dropped")
        }
    }

    func testAPressThatHasntMovedAndNothingAtAll() {
        for shape in [Path.Shape.drop, .ribbon] {
            var path = Path(shape)
            XCTAssertTrue(path.capsules(at: 1).allSatisfy { $0 == nil })
            path.add(CGPoint(x: 5, y: 5), at: 1)
            XCTAssertEqual(path.capsules(at: 1).compactMap { $0 }.count, 1)
            XCTAssertEqual(path.capsules(at: 9).compactMap { $0 }.count, 1)
        }
    }

    func testItComesAndGoes() {
        let path = path(.drop, until: 0.5)
        XCTAssertEqual(path.presence(at: 0, began: 0, lifted: nil), 0.5, accuracy: 0.001)
        XCTAssertEqual(path.presence(at: 0.2, began: 0, lifted: nil), 1, accuracy: 0.001)
        XCTAssertEqual(path.presence(at: 0.63, began: 0, lifted: 0.5), 0.5, accuracy: 0.001)
        XCTAssertEqual(path.presence(at: 0.76, began: 0, lifted: 0.5), 0, accuracy: 0.001)
        XCTAssertTrue(path.capsules(at: 0.76, presence: 0).allSatisfy { $0 == nil })
    }

    // MARK: Which trail

    func testWhichTrailIsUsedWhen() {
        func drawing(_ style: SwipeTrailStyle, glass: Bool = true, solid: Bool = false, free: Int = 0) -> SwipeTrailStyle.Drawing {
            style.drawing(systemHasGlass: glass, reduceTransparency: solid, freeBytes: free)
        }
        XCTAssertEqual(drawing(.glassDrop), .glass(.drop))
        XCTAssertEqual(drawing(.glassRibbon, free: 40 * 1_048_576), .glass(.ribbon))
        for style in [SwipeTrailStyle.glassDrop, .glassRibbon] {
            XCTAssertEqual(drawing(style, glass: false), .drawn(style))
            XCTAssertEqual(drawing(style, solid: true), .drawn(.fine))
            XCTAssertEqual(drawing(style, free: 4 * 1_048_576), .drawn(.fine))
            XCTAssertEqual(style.drawing(systemHasGlass: true, reduceTransparency: false, freeBytes: 0, backedOff: true), .drawn(.fine))
        }
        for style in [SwipeTrailStyle.ink, .line, .fine] {
            XCTAssertEqual(drawing(style, solid: true, free: 1), .drawn(style))
        }
        XCTAssertEqual(drawing(.off), .nothing)
    }

    // MARK: The views

    @available(iOS 26.0, *)
    private func makeView(_ shape: Path.Shape) -> (host: UIView, trail: GlassSwipeTrailView) {
        let host = UIView(frame: CGRect(x: 0, y: 0, width: 402, height: 220))
        let trail = GlassSwipeTrailView(GlassTrailPath(shape))
        trail.attach(to: host)
        return (host, trail)
    }

    private func swipe(until end: TimeInterval) -> (points: [CGPoint], times: [TimeInterval]) {
        let times = (0...Int((end * 120).rounded())).map { Double($0) / 120 }
        return (times.map(finger), times)
    }

    func testTheGlassIsPooledTakesNoTouchAndEndsByItself() throws {
        guard #available(iOS 26.0, *) else { throw XCTSkip("needs the system's glass") }
        for shape in [Path.Shape.drop, .ribbon] {
            let (host, trail) = makeView(shape)
            var clock = 0.8
            trail.now = { clock }
            XCTAssertTrue(trail.subviews.contains { ($0 as? UIVisualEffectView)?.effect is UIGlassContainerEffect })
            XCTAssertTrue(trail.isHidden, "nothing before the first swipe")
            let first = swipe(until: 0.8)
            trail.show(first.points, times: first.times, theme: .glass, dark: true)
            let pieces = trail.pieces
            XCTAssertFalse(trail.isHidden)
            XCTAssertTrue(trail.clock.isRunning)
            XCTAssertNil(trail.hitTest(finger(0.8), with: nil))
            XCTAssertEqual(host.hitTest(finger(0.8), with: nil), host)
            XCTAssertTrue(pieces.allSatisfy { $0.alpha == 1 }, "never see-through")
            for piece in pieces {
                var hue: CGFloat = 0, saturation: CGFloat = 1, brightness: CGFloat = 0, alpha: CGFloat = 1
                (piece.effect as? UIGlassEffect)?.tintColor?.getHue(&hue, saturation: &saturation, brightness: &brightness, alpha: &alpha)
                XCTAssertEqual(saturation, 0, "clear glass has no colour")
                XCTAssertLessThanOrEqual(alpha, 0.101, "a trace of grey at most")
            }
            trail.fade(animated: true)
            clock += 1
            trail.show(first.points, times: first.times.map { $0 + 1 }, theme: .glass, dark: true)
            XCTAssertEqual(trail.pieces, pieces, "the same views for the next swipe")
            XCTAssertNil(trail.lifted)
            trail.fade(animated: false)
            XCTAssertTrue(trail.isHidden)
            XCTAssertFalse(trail.clock.isRunning)
            trail.detach()
            XCTAssertNil(trail.superview)
        }
    }

    /// The extension's display links can stop on a real iPhone: the timer finishes the trail.
    func testTheTrailEndsWithoutADisplayLink() throws {
        guard #available(iOS 26.0, *) else { throw XCTSkip("needs the system's glass") }
        SwipeTrailClock.linksStallForTesting = true
        defer { SwipeTrailClock.linksStallForTesting = false }
        let (_, trail) = makeView(.drop)
        let start = CACurrentMediaTime(), points = (0..<20).map { CGPoint(x: 20 + $0 * 8, y: 80) }
        trail.show(points, times: points.indices.map { start - 0.2 + Double($0) * 0.01 }, theme: .glass, dark: false)
        XCTAssertFalse(trail.isHidden)
        trail.fade(animated: true)
        let deadline = Date().addingTimeInterval(3)
        while !(trail.isHidden && !trail.clock.isRunning), Date() < deadline {
            RunLoop.main.run(until: Date().addingTimeInterval(0.02))
        }
        XCTAssertTrue(trail.isHidden)
        XCTAssertFalse(trail.clock.isRunning)
    }

    /// The shadow lies round the glass: one outline, however many capsules overlap, and no hole where two do.
    func testTheOutlineIsOneShapeRoundEveryCapsule() {
        for shape in [Path.Shape.drop, .ribbon] {
            var path = Path(shape)
            let some = swipe(until: 0.45)
            for (point, time) in zip(some.points, some.times) { path.add(point, at: time) }
            let capsules = path.capsules(at: 0.45)
            let outline = Path.outline(capsules)
            for capsule in capsules.compactMap({ $0 }) {
                XCTAssertTrue(outline.contains(capsule.center, using: .evenOdd), "\(shape)")
            }
            XCTAssertFalse(outline.contains(CGPoint(x: -40, y: -40), using: .evenOdd))
        }
        XCTAssertTrue(Path.outline([]).isEmpty)
    }

    // MARK: On the key grid

    func testTheGridMakesAGlassTrailBeforeTheFirstSwipeAndNoneAfterAMemoryWarning() throws {
        guard #available(iOS 26.0, *) else { throw XCTSkip("needs the system's glass") }
        let grid = KeyboardTestLayout.phone.makeGrid()
        grid.swipeTypingEnabled = true
        for style in SwipeTrailStyle.allCases where style.glassShape == nil {
            grid.keysConfig.swipeTrail = style
            grid.prepareSwipeTrail()
            XCTAssertNil(grid.swipeTrail, "\(style): made by the first swipe")
        }
        grid.keysConfig.swipeTrail = .glassRibbon
        grid.swipeTypingEnabled = false
        grid.prepareSwipeTrail()
        XCTAssertNil(grid.swipeTrail, "nothing without Slide to Type")
        grid.swipeTypingEnabled = true
        grid.prepareSwipeTrail()
        let glass = try XCTUnwrap(grid.swipeTrail as? GlassSwipeTrailView)
        XCTAssertTrue(glass.isHidden)
        XCTAssertFalse(glass.clock.isRunning)

        let some = swipe(until: 0.3), start = CACurrentMediaTime() - 0.3, times = some.times.map { $0 + start }
        grid.updateSwipeTrail(some.points, times: times)
        XCTAssertTrue(grid.swipeTrail === glass, "the one made before")
        grid.releaseSwipeTrail(backOff: true)
        XCTAssertNil(glass.superview)
        XCTAssertFalse(glass.clock.isRunning)
        grid.prepareSwipeTrail()
        XCTAssertNil(grid.swipeTrail)
        grid.updateSwipeTrail(some.points, times: times)
        XCTAssertEqual((grid.swipeTrail as? SwipeTrail)?.trailStyle, .fine, "the rest of the swipe")
        grid.swipeTrailMayBeGlassAgain()
        XCTAssertNil(grid.swipeTrail)
        grid.prepareSwipeTrail()
        XCTAssertTrue(grid.swipeTrail is GlassSwipeTrailView, "the keyboard appeared again")
        grid.releaseSwipeTrail()
    }

    /// Every letter, icon and hint is back on its key, and nothing else is on the trail but its glass.
    @available(iOS 26.0, *)
    private func assertAllBack(_ grid: NativeKeyboardGridView, _ trail: GlassSwipeTrailView, _ when: String) {
        XCTAssertTrue(trail.liftedKeys.isEmpty, when)
        XCTAssertEqual(trail.subviews.count, 1, when)
        for case let key as KeycapView in grid.subviews { XCTAssertGreaterThanOrEqual(key.subviews.count, 3, "\(key.kind) \(when)") }
    }

    /// The letters under the glass lie on it while it is over them: the key's own, whole, in their place, and back afterwards.
    func testTheLettersUnderTheGlassLieOnItAndGoBack() throws {
        guard #available(iOS 26.0, *) else { throw XCTSkip("needs the system's glass") }
        for layout in [KeyboardTestLayout.phone, .duoOpenLandscapeSplit] {
            for style in [SwipeTrailStyle.glassDrop, .glassRibbon] {
                let grid = layout.makeGrid()
                grid.keysConfig.swipeTrail = style
                grid.prepareSwipeTrail()
                let trail = try XCTUnwrap(grid.swipeTrail as? GlassSwipeTrailView)
                var clock = 0.0
                trail.now = { clock }
                assertAllBack(grid, trail, "before the first swipe")

                // From q to the third key of the row, and on.
                let row = grid.subviews.compactMap { $0 as? KeycapView }.filter { $0.kind.letter != nil }.prefix(5).map { $0 }
                let from = row[0].center, to = row[4].center
                let points = (0...40).map { CGPoint(x: from.x + (to.x - from.x) * CGFloat($0) / 40, y: from.y) }
                let times = points.indices.map { Double($0) * 0.008 }
                var most = 0
                for i in 2...points.count {
                    clock = times[i - 1]
                    grid.updateSwipeTrail(Array(points[..<i]), times: Array(times[..<i]))
                    most = max(most, trail.liftedKeys.count)
                    for (key, holder) in trail.liftedKeys {
                        XCTAssertEqual(holder.frame, key.frame)
                        XCTAssertGreaterThanOrEqual(holder.subviews.count, 3, "the label, the icon and the hint")
                        XCTAssertTrue(key.subviews.isEmpty, "once, not twice")
                    }
                }
                XCTAssertTrue(trail.liftedKeys.contains { $0.key === row[4] }, "the key under the finger")
                XCTAssertGreaterThan(most, 1)
                XCTAssertLessThan(most, 9, "only the keys under it")

                // Shift while the letter is up reaches it.
                let label = trail.liftedKeys.first { $0.key === row[4] }?.holder.subviews.compactMap { $0 as? UILabel }.first
                let before = label?.text
                grid.shiftState = grid.shiftState == .lowercase ? .shifted : .lowercase
                XCTAssertNotEqual(label?.text, before)

                // While the glass goes, and it is hidden a little before the end.
                trail.fade(animated: true)
                while trail.lifted != nil {
                    clock += 0.002
                    RunLoop.main.run(until: Date().addingTimeInterval(0.012))
                    if trail.isHidden { assertAllBack(grid, trail, "\(style) \(clock)") }
                    let seen = trail.pieces.filter { !$0.isHidden }.map(\.bounds.height).min() ?? 3
                    XCTAssertGreaterThanOrEqual(seen, 3, "a line through the letters, \(style)")
                }
                assertAllBack(grid, trail, "after the swipe")

                // New keys in the middle of a swipe, and the trail let go of in one.
                clock = 0.32
                grid.updateSwipeTrail(points, times: times)
                XCTAssertFalse(trail.liftedKeys.isEmpty)
                trail.putKeysBack()
                assertAllBack(grid, trail, "before new keys")
                grid.updateSwipeTrail(points, times: times)
                grid.releaseSwipeTrail()
                assertAllBack(grid, trail, "after the trail went")
            }
        }
    }

    func testWhatTheGlassCovers() {
        let capsule = Path.Capsule(center: CGPoint(x: 50, y: 50), length: 40, width: 20, angle: .pi / 2)
        func covers(_ x: CGFloat, _ y: CGFloat, reach: CGFloat = 0) -> Bool {
            Path.covers(CGPoint(x: x, y: y), reach: reach, [nil, capsule])
        }
        XCTAssertTrue(covers(50, 69))
        XCTAssertFalse(covers(50, 71))
        XCTAssertTrue(covers(59, 50))
        XCTAssertFalse(covers(62, 50))
        XCTAssertTrue(covers(62, 50, reach: 5))
        XCTAssertFalse(Path.covers(.zero, reach: 100, []))
    }

    /// What a first swipe waits for: making the views and showing them, against showing views made before.
    func testPerfGlassTrailFirstShow() throws {
        guard #available(iOS 26.0, *) else { throw XCTSkip("needs the system's glass") }
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        window.isHidden = false
        defer { window.isHidden = true }
        let some = swipe(until: 0.3)
        func time(_ body: () -> Void) -> Double {
            let start = DispatchTime.now().uptimeNanoseconds
            body()
            return Double(DispatchTime.now().uptimeNanoseconds - start) / 1_000_000
        }
        for shape in [Path.Shape.drop, .ribbon] {
            var made: [Double] = [], shown: [Double] = []
            for _ in 0..<20 {
                var trail: GlassSwipeTrailView?
                made.append(time {
                    let new = GlassSwipeTrailView(GlassTrailPath(shape))
                    new.now = { 0.3 }
                    new.attach(to: window)
                    trail = new
                })
                RunLoop.main.run(until: Date().addingTimeInterval(0.02))
                shown.append(time {
                    trail?.show(some.points, times: some.times, theme: .glass, dark: false)
                    CATransaction.flush()
                })
                trail?.detach()
            }
            KeyLookRenderTests.report("trail.make(\(shape))", made)
            KeyLookRenderTests.report("trail.firstShow(\(shape))", shown)
            let both = zip(made, shown).map { $0 + $1 }.sorted()
            KeyLookRenderTests.report("trail.makeAndShow(\(shape))", both)
            XCTAssertLessThan(both[both.count / 2], 16, "\(shape): within a frame even when the first swipe has to make it")
        }
    }

    /// One finger move with all its views, on the touch path.
    func testPerfGlassTrailMove() throws {
        guard #available(iOS 26.0, *) else { throw XCTSkip("needs the system's glass") }
        for shape in [Path.Shape.drop, .ribbon] {
            let (_, trail) = makeView(shape)
            var clock = 0.0
            trail.now = { clock }
            let all = swipe(until: 1)
            let samples: [Double] = (2..<all.points.count).map { i in
                clock = all.times[i - 1]
                let points = Array(all.points[..<i]), times = Array(all.times[..<i])
                let start = DispatchTime.now().uptimeNanoseconds
                trail.show(points, times: times, theme: .glass, dark: false)
                return Double(DispatchTime.now().uptimeNanoseconds - start) / 1_000_000
            }
            KeyLookRenderTests.report("trail.move(\(shape))", samples)
            XCTAssertLessThan(samples.sorted()[samples.count / 2], 1.5, "\(shape): well under a frame")
            trail.detach()

            // The same over real keys, whose letters come up onto the glass and go back.
            let grid = KeyboardTestLayout.phone.makeGrid()
            grid.keysConfig.swipeTrail = shape == .drop ? .glassDrop : .glassRibbon
            grid.prepareSwipeTrail()
            let live = try XCTUnwrap(grid.swipeTrail as? GlassSwipeTrailView)
            live.now = { clock }
            let overKeys: [Double] = (2..<all.points.count).map { i in
                clock = all.times[i - 1]
                let points = Array(all.points[..<i]), times = Array(all.times[..<i])
                let start = DispatchTime.now().uptimeNanoseconds
                grid.updateSwipeTrail(points, times: times)
                return Double(DispatchTime.now().uptimeNanoseconds - start) / 1_000_000
            }
            KeyLookRenderTests.report("trail.moveOverKeys(\(shape))", overKeys)
            XCTAssertLessThan(overKeys.sorted()[overKeys.count / 2], 1.5, "\(shape): well under a frame")
            grid.releaseSwipeTrail()
        }
    }
}
