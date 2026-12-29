import CoreGraphics
import XCTest

/// The hand-drawn box (`InkPen.boxStrokes`), the keyboard's and the app's: the same on every redraw, different from its
/// neighbours, closed, and never far from its rect.
final class InkBoxTests: XCTestCase {
    private struct Hand {
        var name: String, size: CGSize, radius: CGFloat, wobble: CGFloat, overshoot: CGFloat = 1, lapScale: CGFloat = 1, anchored = false

        func strokes(_ seed: Int, outline: Bool = true, size other: CGSize? = nil) -> [[CGPoint]] {
            InkPen.boxStrokes(CGRect(origin: .zero, size: other ?? size), radius: radius, seed: seed, wobble: wobble, outline: outline,
                              overshoot: overshoot, lapScale: lapScale, anchored: anchored)
        }
    }

    private let hands = [
        Hand(name: "key", size: CGSize(width: 31, height: 40), radius: 8.5, wobble: 0.5, overshoot: 0.4, lapScale: 0.6),
        Hand(name: "tile", size: CGSize(width: 80, height: 58), radius: 10, wobble: 0.55, overshoot: 1.1, lapScale: 0.7),
        Hand(name: "button", size: CGSize(width: 110, height: 36), radius: 10, wobble: 0.7),
        Hand(name: "circle", size: CGSize(width: 31, height: 31), radius: 15.5, wobble: 0.55),
        Hand(name: "card", size: CGSize(width: 360, height: 220), radius: 12, wobble: 0.9, anchored: true),
    ]

    private func distance(_ p: CGPoint, to line: [CGPoint]) -> CGFloat {
        var nearest = CGFloat.infinity
        for (a, b) in zip(line, line.dropFirst()) {
            let dx = b.x - a.x, dy = b.y - a.y, length: CGFloat = dx * dx + dy * dy
            let along: CGFloat = (p.x - a.x) * dx + (p.y - a.y) * dy
            let t: CGFloat = length == 0 ? 0 : max(0, min(1, along / length))
            nearest = min(nearest, hypot(p.x - a.x - t * dx, p.y - a.y - t * dy))
        }
        return nearest
    }

    func testABoxIsTheSameEveryTime() {
        for hand in hands {
            for seed in 0..<40 { XCTAssertEqual(hand.strokes(seed), hand.strokes(seed), hand.name) }
        }
        XCTAssertEqual(InkBoxVariant(seed: 7), InkBoxVariant(seed: 7))
    }

    /// The keys of a keyboard and the tiles of a panel: no two boxes start at the same place and run the same way.
    func testNeighboursDiffer() {
        let letters = "qwertyuiopasdfghjklzxcvbnm".map { KeyInkPaths.seed(for: .character(raw: String($0), isTopRowLetter: false)) }
        for seeds in [letters, Array(131..<141), ["Copy", "Paste", "Undo", "Fix"].map { InkIcon.seed($0) }] {
            let variants = seeds.map { InkBoxVariant(seed: $0) }
            for (a, b) in zip(variants, variants.dropFirst()) {
                XCTAssertNotEqual(a, b)
                XCTAssertTrue(abs(a.start - b.start) > 0.001 || a.reversed != b.reversed)
            }
        }
        let many = (0..<400).map { InkBoxVariant(seed: $0) }
        for side in 0..<4 { XCTAssertGreaterThan(many.filter { Int($0.start * 4) == side }.count, 60, "the pen starts on every side") }
        XCTAssertGreaterThan(many.filter(\.reversed).count, 60)
        XCTAssertGreaterThan(many.filter { $0.secondPass != nil }.count, 80)
        XCTAssertGreaterThan(many.filter { $0.secondPass == nil }.count, 200)
    }

    /// Ink all the way round, and none further out than the views around it leave room for.
    func testTheOutlineIsClosedAndStaysAtItsRect() {
        for hand in hands {
            let rect = CGRect(origin: .zero, size: hand.size)
            for seed in 0..<200 {
                let strokes = hand.strokes(seed)
                let out = max(0.3, min(InkPen.furthestOut, hand.overshoot)) + 0.001
                XCTAssertTrue(strokes.joined().allSatisfy(rect.insetBy(dx: -out, dy: -out).contains), "\(hand.name) \(seed): too far out")
                for i in 1..<10 {
                    let t = CGFloat(i) / 10
                    // Between the corners, whose radius differs from box to box.
                    let inset = min(hand.radius * 1.2, min(rect.width, rect.height) / 2)
                    let x = inset + (rect.width - 2 * inset) * t, y = inset + (rect.height - 2 * inset) * t
                    for p in [CGPoint(x: x, y: 0), CGPoint(x: x, y: rect.maxY), CGPoint(x: 0, y: y), CGPoint(x: rect.maxX, y: y)] {
                        XCTAssertLessThan(distance(p, to: strokes[0]), InkPen.furthestIn + 0.3, "\(hand.name) \(seed): a gap at \(p)")
                    }
                }
            }
        }
    }

    /// The fill and its shadow lie under the outline.
    func testTheFillFollowsTheOutline() {
        for hand in hands {
            for seed in 0..<60 {
                let fill = hand.strokes(seed, outline: false), outline = hand.strokes(seed)[0]
                XCTAssertEqual(fill.count, 1)
                let apart = fill[0].map { distance($0, to: outline) }.sorted()
                XCTAssertLessThan(apart[apart.count * 3 / 4], 0.4, "\(hand.name) \(seed)")
                XCTAssertLessThan(apart.last ?? 9, 2, "\(hand.name) \(seed)")
            }
        }
    }

    /// A growing card keeps the drawing of its corners.
    func testAnAnchoredBoxKeepsItsCornersWhenItGrows() {
        let card = hands[4]
        for seed in 0..<100 {
            let small = card.strokes(seed)[0]
            let taller = card.strokes(seed, size: CGSize(width: 360, height: 340))[0]
            for p in small where p.y < 14 { XCTAssertLessThan(distance(p, to: taller), 0.3, "\(seed)") }
        }
    }

    func testDegenerateRectsDrawNothing() {
        for size in [CGSize.zero, CGSize(width: 1, height: 40)] {
            XCTAssertTrue(InkPen.roughRect(CGRect(origin: .zero, size: size), radius: 8, seed: 1, outline: true).isEmpty)
        }
    }
}
