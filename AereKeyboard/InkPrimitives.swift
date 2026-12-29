import CoreGraphics
import Foundation

// Pure ink primitives shared by the Scribble dictation effect (ScribbleInkGeometry.swift) and the dictation bar's
// hand-drawn controls (InkBarControls.swift): seeded noise and the rough rounded-rect pen loop. No UIKit and no
// keyboard types.

// MARK: - Noise

/// Seeded hash + smooth value noise (the app's `ScribbleNoise`). Same inputs → same wobble.
enum InkNoise {
    /// Uniform in -1...1.
    static func hash(_ n: Int, _ seed: Int) -> Double {
        var x = UInt64(bitPattern: Int64(n)) &* 0x9E37_79B9_7F4A_7C15
        x ^= UInt64(bitPattern: Int64(seed)) &* 0xBF58_476D_1CE4_E5B9
        x ^= x >> 30; x = x &* 0xBF58_476D_1CE4_E5B9
        x ^= x >> 27; x = x &* 0x94D0_49BB_1331_11EB
        x ^= x >> 31
        return Double(x >> 11) / Double(UInt64(1) << 53) * 2 - 1
    }

    /// Smooth 1-D value noise in about -1...1.
    static func value(_ x: Double, seed: Int) -> Double {
        let fl = x.rounded(.down)
        let i = Int(fl)
        let f = x - fl
        let u = f * f * (3 - 2 * f)
        return hash(i, seed) * (1 - u) + hash(i + 1, seed) * u
    }

    /// Two octaves: a slow bend plus a little hand tremor.
    static func wobble(_ x: Double, seed: Int) -> Double {
        value(x, seed: seed) * 0.78 + value(x * 2.7 + 17.3, seed: seed &+ 101) * 0.22
    }
}

// MARK: - Pen

/// What makes one hand-drawn box differ from the next, all of it from the seed: the same seed is the same box on every
/// redraw and every launch. (From Aere Browser's `ScribblePen`: when every box starts at the same corner and ends in the
/// same tail, they read as one stamp.)
struct InkBoxVariant: Equatable {
    struct SecondPass: Equatable {
        var side: Int
        var from: CGFloat
        var length: CGFloat
    }

    /// Where the pen touches down, 0...1 of the way round from the top-left.
    var start: CGFloat
    /// Anticlockwise.
    var reversed: Bool
    /// How far past its start the pen runs, of the perimeter (0.04...0.12).
    var lap: CGFloat
    /// -1...1: the closing tail lands inside (< 0) or outside (> 0) the first line, and how far.
    var tail: CGFloat
    /// Radius multipliers (0.82...1.18): top-left, top-right, bottom-right, bottom-left.
    var corner: [CGFloat]
    /// Each side's bow in units of the wobble, mostly inward (-1...0.3): top, right, bottom, left.
    var bow: [CGFloat]
    /// A second pass along one side, on about a third of the boxes big enough to carry it.
    var secondPass: SecondPass?

    init(seed: Int) {
        func unit(_ salt: Int) -> CGFloat { (CGFloat(InkNoise.hash(40 + salt, seed)) + 1) / 2 }
        start = unit(0)
        reversed = unit(1) < 0.3
        lap = 0.04 + 0.08 * unit(2)
        tail = CGFloat(InkNoise.hash(43, seed))
        corner = (0..<4).map { (i: Int) -> CGFloat in 0.82 + 0.36 * unit(4 + i) }
        bow = (0..<4).map { (i: Int) -> CGFloat in -1 + 1.3 * unit(10 + i) }
        if unit(20) < 0.35 {
            let from: CGFloat = 0.12 + 0.3 * unit(22), length: CGFloat = 0.3 + 0.2 * unit(23)
            secondPass = SecondPass(side: min(3, Int(unit(21) * 4)), from: from, length: length)
        }
    }
}

/// The hand-drawn rounded rect, for the keyboard and the app (`ScribblePen.roughRoundedRect`): deterministic per seed.
enum InkPen {
    /// How far the pen may leave its rect. Outward it is bounded by what the views around it clip.
    static let furthestIn: CGFloat = 1.1, furthestOut: CGFloat = 0.8

    /// One pen loop around a rounded rect as a path of short lines. The outline runs past its start and lands a little beside
    /// it; the fill closes exactly, on the same line. `overshoot` (how far beside, 0...1; 1 and more is the full hand) and
    /// `lapScale` (how far past) default to the dictation note's pen; small shapes such as keys use a lighter hand.
    static func roughRect(_ rect: CGRect, radius: CGFloat, seed: Int, wobble: CGFloat = 0.7, outline: Bool,
                          overshoot: CGFloat = 1.5, lapScale: CGFloat = 1) -> CGPath {
        let path = CGMutablePath()
        guard rect.width > 2, rect.height > 2 else { return path }
        for stroke in boxStrokes(rect, radius: radius, seed: seed, wobble: wobble, outline: outline, overshoot: overshoot,
                                 lapScale: lapScale) {
            path.addLines(between: stroke)
        }
        if !outline { path.closeSubpath() }
        return path
    }

    /// The box as the points the pen passes: the loop, then the second pass if this seed has one. For a fill, the loop alone,
    /// without its first point again at the end.
    ///
    /// `anchored`: for a box that is drawn while it changes size (a card that grows). The pen starts at one of the corners and
    /// everything is measured from the nearest corner instead of as a share of the perimeter, so only the straight middles grow.
    static func boxStrokes(_ rect: CGRect, radius: CGFloat, seed: Int, wobble: CGFloat, outline: Bool,
                           overshoot: CGFloat = 1, lapScale: CGFloat = 1, longestLap: CGFloat = 24, overlap: CGFloat? = nil,
                           anchored: Bool = false) -> [[CGPoint]] {
        let v = InkBoxVariant(seed: seed)
        let shortSide = min(rect.width, rect.height)
        let most = shortSide / 2, base = max(0, min(radius, most))
        // A circle or capsule stays round.
        let radii = (0..<4).map { base >= most * 0.9 ? base : min(most, base * v.corner[$0]) }
        let outlinePath = BoxOutline(rect, radii: radii)
        let p = outlinePath.length
        guard p > 1 else { return [] }
        // Small boxes wobble less than big cards.
        let scale = max(0.6, min(1.4, shortSide / 40))
        let amp = wobble * scale
        let hand = max(0, min(1, overshoot))
        let direction: CGFloat = v.reversed ? -1 : 1
        let start = anchored ? outlinePath.start(ofSide: min(3, Int(v.start * 4))) : v.start * p
        let ownLap = anchored ? 16 + 150 * (v.lap - 0.04) : min(longestLap, p * v.lap)
        let lap = outline ? min(max(min(3, p * 0.04), overlap ?? ownLap * lapScale), p * 0.3) : 0
        let total = p + lap
        let n = max(12, Int((total / 5).rounded(anchored ? .up : .down)))

        func cornerNoise(_ distance: CGFloat, _ corner: Int) -> CGFloat {
            CGFloat(InkNoise.wobble(Double(distance / 42) + Double(corner) * 7.3, seed: seed))
        }
        func noise(_ travelled: CGFloat, _ at: BoxOutline.Point) -> CGFloat {
            guard anchored else { return CGFloat(InkNoise.wobble(Double(travelled / 42), seed: seed)) }
            let length = outlinePath.pieces[at.piece].length
            if at.side >= 0 {
                let w = at.t * at.t * (3 - 2 * at.t)
                return cornerNoise(at.along, at.side) * (1 - w) + cornerNoise(length - at.along, (at.side + 1) % 4) * w
            }
            return cornerNoise(-min(at.along, length - at.along), (at.piece / 2 + 1) % 4)
        }
        // The first line stays 0.3 pt or less outside; only the tail goes further.
        func offset(_ noise: CGFloat, side: Int, t: CGFloat) -> CGFloat {
            var off = amp * (noise * 0.85 - 0.3)
            if side >= 0 { off += amp * 0.55 * v.bow[side] * sin(.pi * t) }
            return max(-furthestIn, min(0.3, off))
        }
        let out = max(0.3, min(furthestOut, overshoot))
        let beside = (0.5 + 0.4 * abs(v.tail)) * hand
        let atStart: CGFloat = offset(noise(0, outlinePath.point(at: start)), side: -1, t: 0)
        let landsAt: CGFloat = v.tail >= 0 ? atStart + beside : atStart - beside
        let landing: CGFloat = max(-1, min(out - 0.1, landsAt))

        var loop: [CGPoint] = []
        loop.reserveCapacity(n + 1)
        for i in 0...n {
            if !outline && i == n { break }
            let u = anchored ? min(total, 5 * CGFloat(i)) : total * CGFloat(i) / CGFloat(n)
            let at = outlinePath.point(at: start + direction * u)
            var off = offset(noise(u, at), side: u <= p ? at.side : -1, t: at.t)
            if outline, u > p - lap * 0.5 {
                // From just before its start on, the pen drifts to its landing beside the first line.
                let w = min(1, (u - (p - lap * 0.5)) / max(lap * 1.5, 1))
                off += (landing - off) * w * w * (3 - 2 * w)
                off += (v.tail >= 0 ? 0.3 : -0.2) * hand * max(0, (u - p) / max(lap, 1))
                off = max(-furthestIn, min(out, off))
            }
            loop.append(at.moved(by: off))
        }
        guard outline, let second = v.secondPass, shortSide >= 24 else { return [loop] }
        let straight = outlinePath.pieces[second.side * 2].length
        guard straight >= 36 else { return [loop] }
        let from = anchored ? 12 + 40 * second.from : straight * second.from
        let to = min(straight - 4, from + (anchored ? 36 + 40 * second.length : straight * second.length))
        let before = outlinePath.start(ofSide: second.side)
        let pass: [CGPoint] = stride(from: from, through: to, by: 6).map { d in
            let wave = CGFloat(InkNoise.wobble(Double(d / 30), seed: seed &+ 7))
            return outlinePath.point(at: before + d).moved(by: -(0.9 + 0.35 * wave) * min(1, scale))
        }
        return pass.count > 1 ? [loop, pass] : [loop]
    }
}

/// A rounded rect with a radius per corner, measured along its edge from the top edge's left end, clockwise.
private struct BoxOutline {
    enum Piece {
        case line(from: CGPoint, to: CGPoint, normal: CGVector)
        case arc(center: CGPoint, radius: CGFloat, start: CGFloat)

        var length: CGFloat {
            switch self {
            case .line(let from, let to, _): return hypot(to.x - from.x, to.y - from.y)
            case .arc(_, let radius, _): return .pi / 2 * radius
            }
        }
    }

    struct Point {
        var position: CGPoint
        var normal: CGVector
        /// 0 top, 1 right, 2 bottom, 3 left; -1 in a corner.
        var side: Int
        /// 0...1 along that side.
        var t: CGFloat
        var piece: Int
        /// Along that piece.
        var along: CGFloat

        func moved(by offset: CGFloat) -> CGPoint {
            CGPoint(x: position.x + normal.dx * offset, y: position.y + normal.dy * offset)
        }
    }

    /// Top edge, top-right corner, right edge, and so on: side n is piece 2n.
    let pieces: [Piece]
    let length: CGFloat

    init(_ rect: CGRect, radii: [CGFloat]) {
        let tl = radii[0], tr = radii[1], br = radii[2], bl = radii[3]
        pieces = [
            .line(from: CGPoint(x: rect.minX + tl, y: rect.minY), to: CGPoint(x: rect.maxX - tr, y: rect.minY), normal: CGVector(dx: 0, dy: -1)),
            .arc(center: CGPoint(x: rect.maxX - tr, y: rect.minY + tr), radius: tr, start: -.pi / 2),
            .line(from: CGPoint(x: rect.maxX, y: rect.minY + tr), to: CGPoint(x: rect.maxX, y: rect.maxY - br), normal: CGVector(dx: 1, dy: 0)),
            .arc(center: CGPoint(x: rect.maxX - br, y: rect.maxY - br), radius: br, start: 0),
            .line(from: CGPoint(x: rect.maxX - br, y: rect.maxY), to: CGPoint(x: rect.minX + bl, y: rect.maxY), normal: CGVector(dx: 0, dy: 1)),
            .arc(center: CGPoint(x: rect.minX + bl, y: rect.maxY - bl), radius: bl, start: .pi / 2),
            .line(from: CGPoint(x: rect.minX, y: rect.maxY - bl), to: CGPoint(x: rect.minX, y: rect.minY + tl), normal: CGVector(dx: -1, dy: 0)),
            .arc(center: CGPoint(x: rect.minX + tl, y: rect.minY + tl), radius: tl, start: .pi),
        ]
        length = pieces.reduce(0) { $0 + $1.length }
    }

    func start(ofSide side: Int) -> CGFloat { pieces[..<(side * 2)].reduce(0) { $0 + $1.length } }

    func point(at distance: CGFloat) -> Point {
        var s = distance.truncatingRemainder(dividingBy: max(length, 0.001))
        if s < 0 { s += length }
        for (index, piece) in pieces.enumerated() {
            let length = piece.length
            // The last piece takes what rounding leaves over.
            if s <= length || index == pieces.count - 1 {
                switch piece {
                case .line(let from, let to, let normal):
                    let t = length > 0 ? min(1, s / length) : 0
                    return Point(position: CGPoint(x: from.x + (to.x - from.x) * t, y: from.y + (to.y - from.y) * t),
                                 normal: normal, side: index / 2, t: t, piece: index, along: s)
                case .arc(let center, let radius, let start):
                    let a = start + (radius > 0 ? min(.pi / 2, s / radius) : 0)
                    return Point(position: CGPoint(x: center.x + radius * cos(a), y: center.y + radius * sin(a)),
                                 normal: CGVector(dx: cos(a), dy: sin(a)), side: -1, t: 0, piece: index, along: s)
                }
            }
            s -= length
        }
        preconditionFailure("a box has eight pieces")
    }
}
