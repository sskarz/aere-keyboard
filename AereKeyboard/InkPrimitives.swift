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

/// The hand-drawn rounded rect (the app's `roughRoundedRect`): deterministic per seed.
enum InkPen {
    /// Point and outward normal at arc length `s` around a rounded rect, from the top-left of the top edge.
    static func perimeterPoint(_ rect: CGRect, radius: CGFloat, at s: CGFloat) -> (CGPoint, CGVector) {
        let r = max(0, min(radius, rect.width / 2, rect.height / 2))
        let w = rect.width - 2 * r, h = rect.height - 2 * r, arc = CGFloat.pi / 2 * r
        let perimeter = 2 * w + 2 * h + 4 * arc
        var s = s.truncatingRemainder(dividingBy: max(perimeter, 0.001))
        if s < 0 { s += perimeter }
        func corner(_ cx: CGFloat, _ cy: CGFloat, _ start: CGFloat, _ s: CGFloat) -> (CGPoint, CGVector) {
            let a = start + (r > 0 ? s / r : 0)
            return (CGPoint(x: cx + r * cos(a), y: cy + r * sin(a)), CGVector(dx: cos(a), dy: sin(a)))
        }
        if s < w { return (CGPoint(x: rect.minX + r + s, y: rect.minY), CGVector(dx: 0, dy: -1)) }
        s -= w
        if s < arc { return corner(rect.maxX - r, rect.minY + r, -.pi / 2, s) }
        s -= arc
        if s < h { return (CGPoint(x: rect.maxX, y: rect.minY + r + s), CGVector(dx: 1, dy: 0)) }
        s -= h
        if s < arc { return corner(rect.maxX - r, rect.maxY - r, 0, s) }
        s -= arc
        if s < w { return (CGPoint(x: rect.maxX - r - s, y: rect.maxY), CGVector(dx: 0, dy: 1)) }
        s -= w
        if s < arc { return corner(rect.minX + r, rect.maxY - r, .pi / 2, s) }
        s -= arc
        if s < h { return (CGPoint(x: rect.minX, y: rect.maxY - r - s), CGVector(dx: -1, dy: 0)) }
        s -= h
        return corner(rect.minX + r, rect.minY + r, .pi, s)
    }

    /// One pen loop around a rounded rect: the outline overshoots its start and drifts outward (a hand never
    /// lands exactly on its start); the fill closes exactly. Same construction as the app's `roughRoundedRect`.
    /// `overshoot` (how far the closing stroke drifts outward) and `lapScale` (how far it runs past its start) default
    /// to the dictation note's pen; small shapes such as keys use a lighter hand.
    static func roughRect(_ rect: CGRect, radius: CGFloat, seed: Int, wobble: CGFloat = 0.7, outline: Bool,
                          overshoot: CGFloat = 1.5, lapScale: CGFloat = 1) -> CGPath {
        let path = CGMutablePath()
        guard rect.width > 2, rect.height > 2 else { return path }
        let r = max(0, min(radius, rect.width / 2, rect.height / 2))
        let p = 2 * (rect.width - 2 * r) + 2 * (rect.height - 2 * r) + 2 * .pi * r
        let lap = outline ? min(16, p * 0.045) * lapScale : 0
        let start = -min(radius, 10) * CGFloat(0.3 + 0.4 * abs(InkNoise.hash(9, seed)))
        let total = p + lap
        let n = max(12, Int(total / 5))
        let ramp = min(p * 0.25, 80)
        let apart = overshoot
        var first = CGPoint.zero
        for i in 0...n {
            if !outline && i == n { break }
            let s = start + total * CGFloat(i) / CGFloat(n)
            let (pt, normal) = perimeterPoint(rect, radius: r, at: s)
            var off = CGFloat(InkNoise.wobble(Double((s - start) / 38), seed: seed)) * wobble
            if outline {
                let u = max(0, (s - start - (p - ramp)) / ramp)
                let cu = min(u, 1)
                off += apart * cu * cu * (3 - 2 * cu) + apart * 0.8 * max(0, u - 1) * ramp / max(lap, 1)
            }
            let q = CGPoint(x: pt.x + normal.dx * off, y: pt.y + normal.dy * off)
            if i == 0 { path.move(to: q); first = q } else { path.addLine(to: q) }
        }
        if !outline {
            path.addLine(to: first)
            path.closeSubpath()
        }
        return path
    }
}
