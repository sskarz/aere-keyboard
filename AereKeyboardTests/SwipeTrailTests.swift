import UIKit
import XCTest

/// The swipe trail's styles (AereKeyboard/SwipeTrail.swift).
@MainActor
final class SwipeTrailTests: XCTestCase {
    /// A finger's path across the keys, `count` points long.
    private func swipe(_ count: Int) -> [CGPoint] {
        (0..<count).map { i in CGPoint(x: 30 + CGFloat(i) * 1.7, y: 90 + 50 * sin(CGFloat(i) / 9)) }
    }

    /// What the keyboard drew before there were styles.
    private func before(_ points: [CGPoint]) -> CGPath {
        let recent = points.suffix(48)
        let path = UIBezierPath()
        guard let first = recent.first else { return path.cgPath }
        path.move(to: first)
        var previous = first
        for p in recent.dropFirst() {
            path.addQuadCurve(to: CGPoint(x: (previous.x + p.x) / 2, y: (previous.y + p.y) / 2), controlPoint: previous)
            previous = p
        }
        path.addLine(to: previous)
        return path.cgPath
    }

    private func shapes(_ trail: SwipeTrail) -> [CAShapeLayer] { trail.sublayers?.compactMap { $0 as? CAShapeLayer } ?? [] }

    private func elements(_ path: CGPath) -> Int { var n = 0; path.applyWithBlock { _ in n += 1 }; return n }

    func testLineIsTheTrailAsItWas() throws {
        for count in [1, 2, 5, 48, 130] {
            let points = swipe(count)
            XCTAssertEqual(SwipeTrailPath.line(points.suffix(48)), before(points), "\(count) points")
        }
        let trail = try XCTUnwrap(SwipeTrail.make(.line))
        trail.show(swipe(20), theme: .standard, dark: true)
        let layer = try XCTUnwrap(shapes(trail).first)
        XCTAssertEqual(shapes(trail).count, 1)
        XCTAssertEqual(layer.lineWidth, 6)
        XCTAssertEqual(layer.lineCap, .round)
        XCTAssertEqual(layer.strokeColor, UIColor.white.withAlphaComponent(0.55).cgColor)
        XCTAssertEqual(trail.zPosition, 50)
    }

    func testNoneIsNoLayer() {
        XCTAssertNil(SwipeTrail.make(.off))
    }

    /// The window moves along the swipe; the ink that stays in it doesn't move.
    func testThePensHandStaysWhereItWroteAsTheWindowMoves() {
        for i in 0..<400 {
            let hand = SwipeTrailPath.penWobble(at: i)
            XCTAssertEqual(hand.side, SwipeTrailPath.penWobble(at: i).side)
            XCTAssertLessThan(abs(hand.side), 1.2)
            XCTAssertTrue((0.5...1.5).contains(hand.width), "\(hand.width)")
            let next = SwipeTrailPath.penWobble(at: i + 1)
            XCTAssertLessThan(abs(next.side - hand.side), 0.6, "no step at \(i), the repeat included")
            XCTAssertLessThan(abs(next.width - hand.width), 0.2, "no step at \(i)")
        }
        // Near the finger, past the taper, one more point leaves the earlier outline where it was.
        let points = swipe(101)
        func right(_ count: Int) -> [CGPoint] {
            var left: [CGPoint] = [], right: [CGPoint] = []
            _ = SwipeTrailPath.pen(points[..<count].suffix(48), first: count - 48, left: &left, right: &right)
            return right
        }
        let a = right(100), b = right(101)
        for i in 30..<46 { // a[i] is point 52 + i, b[i - 1] the same
            XCTAssertEqual(a[i].x, b[i - 1].x, accuracy: 0.001)
            XCTAssertEqual(a[i].y, b[i - 1].y, accuracy: 0.001)
        }
    }

    func testThePenIsThinAtItsTailAndFullAtTheFinger() {
        var left: [CGPoint] = [], right: [CGPoint] = []
        _ = SwipeTrailPath.pen(swipe(40)[...], first: 0, left: &left, right: &right)
        func width(_ i: Int) -> CGFloat { hypot(left[i].x - right[i].x, left[i].y - right[i].y) }
        XCTAssertLessThan(width(0), 1.2)
        XCTAssertGreaterThan(width(39), 4)
    }

    /// However long the swipe, the same few path elements, in the same layers.
    func testOnlyTheWindowIsDrawnInTheSameLayers() throws {
        for style in SwipeTrailStyle.allCases where style != .off {
            let trail = try XCTUnwrap(SwipeTrail.make(style))
            trail.show(swipe(48), theme: .standard, dark: false)
            let layers = shapes(trail)
            let atWindow = elements(try XCTUnwrap(layers.first?.path))
            trail.show(swipe(2000), theme: .standard, dark: false)
            let later = elements(try XCTUnwrap(shapes(trail).first?.path))
            if style == .glassRibbon { // one outline: its corners depend on the turns
                XCTAssertLessThan(max(later, atWindow), 48 * 8)
            } else {
                XCTAssertEqual(later, atWindow, style.rawValue)
            }
            XCTAssertEqual(shapes(trail), layers, "\(style): layers reused")
            trail.show([], theme: .standard, dark: false)
            trail.show(swipe(1), theme: .standard, dark: false) // a press that hasn't moved: no crash
        }
    }

    func testTheFadeIsTheOnlyAnimationAndReduceMotionHasNone() throws {
        for style in SwipeTrailStyle.allCases where style != .off {
            let trail = try XCTUnwrap(SwipeTrail.make(style))
            trail.show(swipe(30), theme: .glass, dark: true)
            XCTAssertNil(trail.animationKeys())
            trail.fade(animated: true)
            XCTAssertEqual(trail.animationKeys(), ["fade"])
            XCTAssertEqual(trail.opacity, 0)
            trail.show(swipe(5), theme: .glass, dark: true)
            XCTAssertNil(trail.animationKeys(), "the next swipe starts at once")
            XCTAssertEqual(trail.opacity, 1)
            trail.fade(animated: false)
            XCTAssertNil(trail.animationKeys())
            for layer in shapes(trail) { XCTAssertNil(layer.animationKeys(), style.rawValue) }
        }
    }

    /// Ink and the drawn glass stand out from the keys and from what lies between them, on every look: the stroke itself, or
    /// its edge, rim or shadow. The glass is clear, so it needs less.
    func testInkAndDrawnGlassTrailsCanBeSeenOnEveryLook() {
        func hex(_ color: UIColor, over base: UInt32) -> UInt32 {
            var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
            color.getRed(&r, green: &g, blue: &b, alpha: &a)
            func mix(_ c: CGFloat, _ shift: UInt32) -> UInt32 {
                UInt32((c * 255 * a + CGFloat((base >> shift) & 0xFF) * (1 - a)).rounded()) << shift
            }
            return mix(r, 16) | mix(g, 8) | mix(b, 0)
        }
        for theme in KeyColorTheme.allCases {
            for dark in [false, true] {
                let face = theme.palette?.colors(dark: dark).face ?? (dark ? 0x464646 : 0xFDFDFD)
                let behind = KeyColorContrast.platter(dark: dark)
                for style in [SwipeTrailStyle.ink, .glassDrop, .glassRibbon] {
                    let c = SwipeTrailColors(style, theme: theme, dark: dark)
                    for (what, base) in [("key", face), ("gap", behind)] {
                        let seen = ([c.body, c.edge] + (style == .ink ? [] : [c.accent])).compactMap { $0 }
                        let best = seen.map { KeyColorContrast.ratio(hex($0, over: base), base) }.max() ?? 0
                        XCTAssertGreaterThanOrEqual(best, style == .ink ? 2.5 : 1.8, "\(theme.rawValue) \(dark ? "dark" : "light") \(style.rawValue) on a \(what)")
                    }
                }
            }
        }
    }

    func testAnotherTrailDoesntRebuildTheKeys() throws {
        let grid = KeyboardTestLayout.phone.makeGrid()
        let caps = grid.subviews.compactMap { $0 as? KeycapView }
        grid.keysConfig.swipeTrail = .glassDrop
        grid.layoutIfNeeded()
        XCTAssertEqual(grid.subviews.compactMap { $0 as? KeycapView }, caps)
        XCTAssertNil(grid.swipeTrail)
    }

    func testPicturesOfEveryStyleCanBeMade() {
        for style in SwipeTrailStyle.allCases { XCTAssertFalse(style.title.isEmpty) }
        XCTAssertEqual(SwipeTrailStyle.allCases.map(\.rawValue), ["ink", "glass", "glassRibbon", "line", "fine", "none"],
                       "stored values, in the order Settings shows them")
        XCTAssertEqual(SwipeTrailStyle(rawValue: "glass"), .glassDrop, "the one glass trail there was at first")
    }

    // MARK: Cost

    /// One finger move, against the trail as it was.
    func testPerfTrailMove() throws {
        let points = swipe(400)
        let windows = (0..<400).map { Array(points[..<$0]) } // cut beforehand: only the drawing is timed
        func time(_ body: (Int) -> Void) -> [Double] {
            (60..<400).map { i in
                let start = DispatchTime.now().uptimeNanoseconds
                body(i)
                return Double(DispatchTime.now().uptimeNanoseconds - start) / 1_000_000
            }
        }
        let layer = CAShapeLayer()
        KeyLookRenderTests.report("trail.move(before)", time { i in
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            layer.path = before(windows[i])
            CATransaction.commit()
        })
        for style in SwipeTrailStyle.allCases where style != .off {
            let trail = try XCTUnwrap(SwipeTrail.make(style))
            let samples = time { trail.show(windows[$0], theme: .standard, dark: false) }
            KeyLookRenderTests.report("trail.move(\(style.rawValue))", samples)
            XCTAssertLessThan(samples.sorted()[samples.count / 2], 0.5, "\(style): far under a frame")
        }
    }
}
