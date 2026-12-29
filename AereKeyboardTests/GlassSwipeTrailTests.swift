import UIKit
import XCTest

/// The Glass Drop and Glass Ribbon trails (AereKeyboard/GlassSwipeTrail.swift).
@MainActor
final class GlassSwipeTrailTests: XCTestCase {
    private typealias Path = GlassTrailPath

    /// A finger crossing the keys in bends, about 400 points a second, 120 touches a second.
    private func finger(_ t: TimeInterval) -> CGPoint {
        CGPoint(x: 30 + 367 * t, y: 70 + 45 * sin(t * 9) + 12 * sin(t * 21))
    }

    private func path(_ shape: Path.Shape, until end: TimeInterval, scale: CGFloat = 1, isStill: Bool = false) -> Path {
        var path = Path(shape, scale: scale, isStill: isStill)
        for i in 0...Int((end * 120).rounded()) { path.add(finger(Double(i) / 120), at: Double(i) / 120) }
        return path
    }

    /// How far `p` is from the capsule's middle line.
    private func distance(_ p: CGPoint, _ c: Path.Capsule) -> CGFloat {
        let half = (c.length - c.width) / 2, dx = p.x - c.center.x, dy = p.y - c.center.y
        let along = max(-half, min(half, dx * cos(c.angle) + dy * sin(c.angle)))
        return hypot(dx - along * cos(c.angle), dy - along * sin(c.angle))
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
        XCTAssertEqual(shown.count, 14)
        let pieces = shown.compactMap { $0 }
        for t in stride(from: now - 0.4, through: now, by: 0.01) {
            let nearest = pieces.map { distance(finger(t), $0) }.min() ?? .infinity
            XCTAssertLessThan(nearest, 5, "on the path \(now - t) s ago")
        }
        XCTAssertGreaterThan(pieces.map { distance(finger(0.1), $0) }.min() ?? 0, 30, "what is older is gone")
        XCTAssertEqual(pieces.map(\.width).max() ?? 0, 16, accuracy: 0.001)
        XCTAssertLessThan(pieces.map(\.width).min() ?? 16, 12, "thin where it starts")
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
                path.add(CGPoint(x: 400 + 380 * sin(Double(i) / 9), y: 100 + 90 * cos(Double(i) / 7)), at: Double(i) / 240)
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
            XCTAssertTrue(trail.effect is UIGlassContainerEffect)
            XCTAssertTrue(trail.isHidden, "nothing before the first swipe")
            let first = swipe(until: 0.8)
            trail.show(first.points, times: first.times, theme: .glass, dark: true)
            let pieces = trail.pieces
            XCTAssertFalse(trail.isHidden)
            XCTAssertTrue(trail.clock.isRunning)
            XCTAssertNil(trail.hitTest(finger(0.8), with: nil))
            XCTAssertEqual(host.hitTest(finger(0.8), with: nil), host)
            XCTAssertTrue(pieces.allSatisfy { ($0.effect as? UIGlassEffect)?.tintColor == nil && $0.alpha == 1 }, "clear, never see-through")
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
        let ended = expectation(for: NSPredicate { _, _ in trail.isHidden && !trail.clock.isRunning }, evaluatedWith: nil)
        wait(for: [ended], timeout: 3)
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
        }
    }
}
