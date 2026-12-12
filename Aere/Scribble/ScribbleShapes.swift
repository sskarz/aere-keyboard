import SwiftUI

// Hand-drawn geometry. Every generator is a pure function of (rect, seed): the same inputs always give the
// same wobble, so nothing shimmers on re-render. To "boil" a drawing, change the seed a few times a second.
// Paths are built in pen order, so `.trim(from: 0, to: p)` draws them on the way a hand would.

enum ScribblePen {
    // MARK: Smoothing

    /// A Catmull-Rom curve through `points` (as one new subpath).
    static func addCurve(_ path: inout Path, through points: [CGPoint]) {
        guard let first = points.first else { return }
        path.move(to: first)
        guard points.count > 2 else {
            if points.count == 2 { path.addLine(to: points[1]) }
            return
        }
        for i in 0..<(points.count - 1) {
            let p0 = points[max(i - 1, 0)], p1 = points[i], p2 = points[i + 1], p3 = points[min(i + 2, points.count - 1)]
            let c1 = CGPoint(x: p1.x + (p2.x - p0.x) / 6, y: p1.y + (p2.y - p0.y) / 6)
            let c2 = CGPoint(x: p2.x - (p3.x - p1.x) / 6, y: p2.y - (p3.y - p1.y) / 6)
            path.addCurve(to: p2, control1: c1, control2: c2)
        }
    }

    static func curve(through points: [CGPoint]) -> Path {
        var path = Path()
        addCurve(&path, through: points)
        return path
    }

    static func jitter(_ seed: Int, _ salt: Int) -> CGFloat { CGFloat(ScribbleNoise.hash(salt, seed)) }

    // MARK: Lines

    /// Points along a hand-drawn line: endpoints nudged, a gentle bow, a low-frequency wobble.
    static func linePoints(from a: CGPoint, to b: CGPoint, seed: Int, wobble: CGFloat = ScribbleKit.wobble,
                           wavelength: CGFloat = 46, overshoot: CGFloat = 0, bow: CGFloat = 0, step: CGFloat = 8) -> [CGPoint] {
        let dx = b.x - a.x, dy = b.y - a.y
        let length = max(hypot(dx, dy), 0.001)
        let ux = dx / length, uy = dy / length
        let nx = -uy, ny = ux
        let startPad = overshoot * (0.4 + 0.6 * abs(jitter(seed, 1)))
        let endPad = overshoot * (0.4 + 0.6 * abs(jitter(seed, 2)))
        let total = length + startPad + endPad
        let n = max(2, Int(total / step))
        let bend = bow * (0.6 + 0.4 * jitter(seed, 3))
        var points: [CGPoint] = []
        points.reserveCapacity(n + 1)
        for i in 0...n {
            let t = CGFloat(i) / CGFloat(n)
            let along = -startPad + total * t
            let off = CGFloat(ScribbleNoise.wobble(Double(along / wavelength), seed: seed)) * wobble + bend * sin(.pi * t)
            points.append(CGPoint(x: a.x + ux * along + nx * off, y: a.y + uy * along + ny * off))
        }
        return points
    }

    // MARK: Rounded rectangles

    /// Point and outward normal at arc length `s` around a rounded rect, starting at the top-left of the top edge.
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

    static func perimeter(_ rect: CGRect, radius: CGFloat) -> CGFloat {
        let r = max(0, min(radius, rect.width / 2, rect.height / 2))
        return 2 * (rect.width - 2 * r) + 2 * (rect.height - 2 * r) + 2 * .pi * r
    }

    /// One confident pen loop around a rounded rect. `outline` keeps going past the start (`overlap`) and drifts
    /// outward, the way a hand never quite lands on its start; the fill version closes exactly.
    static func roughRoundedRect(_ rect: CGRect, radius: CGFloat, seed: Int, wobble: CGFloat = ScribbleKit.wobble,
                                 outline: Bool, overlap: CGFloat? = nil) -> Path {
        guard rect.width > 1, rect.height > 1 else { return Path() }
        let p = perimeter(rect, radius: radius)
        let lap = outline ? (overlap ?? min(34, p * 0.07)) : 0
        let start = -min(radius, 10) * (0.3 + 0.4 * abs(jitter(seed, 9)))
        let total = p + lap
        let n = max(12, Int(total / 5))
        var points: [CGPoint] = []
        points.reserveCapacity(n + 1)
        // Where the pen passes its start it runs ~3pt outside (a visible second line, not a blob), then lifts
        // further away at the very end.
        let ramp = min(p * 0.25, 120)
        let apart = max(3.0, wobble * 3)
        for i in 0...n {
            if !outline && i == n { break }
            let s = start + total * CGFloat(i) / CGFloat(n)
            let (pt, normal) = perimeterPoint(rect, radius: radius, at: s)
            var off = CGFloat(ScribbleNoise.wobble(Double((s - start) / 42), seed: seed)) * wobble
            if outline {
                let u = max(0, (s - start - (p - ramp)) / ramp)
                off += apart * min(u, 1) * min(u, 1) * (3 - 2 * min(u, 1)) + apart * 0.8 * max(0, u - 1) * ramp / max(lap, 1)
            }
            points.append(CGPoint(x: pt.x + normal.dx * off, y: pt.y + normal.dy * off))
        }
        var path = Path()
        if outline {
            addCurve(&path, through: points)
        } else {
            addCurve(&path, through: points + [points[0]])
            path.closeSubpath()
        }
        return path
    }

    // MARK: Loops (circled things)

    /// A hand-drawn ellipse that overshoots its start by `extraTurn` of a turn and drifts outward.
    static func loop(in rect: CGRect, seed: Int, extraTurn: Double = 0.16, tilt: Double = -4, drift: Double = 0.07,
                     wobble: Double = 0.035) -> Path {
        let cx = rect.midX, cy = rect.midY, rx = rect.width / 2, ry = rect.height / 2
        let a0 = -Double.pi * 0.62 + Double(jitter(seed, 5)) * 0.25
        let total = 2 * Double.pi * (1 + extraTurn)
        let n = 72
        let tiltR = (tilt + Double(jitter(seed, 6)) * 2) * .pi / 180
        var points: [CGPoint] = []
        for i in 0...n {
            let f = Double(i) / Double(n)
            let a = a0 + total * f
            let k = 1 + ScribbleNoise.wobble(a * 1.1, seed: seed) * wobble + (f - 0.5) * drift
            let x = rx * k * cos(a), y = ry * k * sin(a)
            points.append(CGPoint(x: cx + x * cos(tiltR) - y * sin(tiltR), y: cy + x * sin(tiltR) + y * cos(tiltR)))
        }
        return curve(through: points)
    }

    // MARK: Marks

    /// Hand-drawn tick: a short down-stroke then a long, slightly bowed up-stroke that overshoots the box.
    static func checkmark(in rect: CGRect, seed: Int) -> Path {
        let j = { (salt: Int) in jitter(seed, salt) * rect.width * 0.03 }
        let p0 = CGPoint(x: rect.minX + rect.width * 0.08 + j(1), y: rect.minY + rect.height * 0.52 + j(2))
        let p1 = CGPoint(x: rect.minX + rect.width * 0.38 + j(3), y: rect.minY + rect.height * 0.86 + j(4))
        let p2 = CGPoint(x: rect.minX + rect.width * 1.0 + j(5), y: rect.minY + rect.height * 0.02 + j(6))
        var path = Path()
        path.move(to: p0)
        path.addQuadCurve(to: p1, control: CGPoint(x: rect.minX + rect.width * 0.22, y: rect.minY + rect.height * 0.74))
        path.addQuadCurve(to: p2, control: CGPoint(x: rect.minX + rect.width * 0.56, y: rect.minY + rect.height * 0.36))
        return path
    }

    /// Two strokes crossing out a box.
    static func cross(in rect: CGRect, seed: Int) -> Path {
        var path = Path()
        addCurve(&path, through: linePoints(from: CGPoint(x: rect.minX, y: rect.minY + rect.height * 0.05),
                                            to: CGPoint(x: rect.maxX, y: rect.maxY), seed: seed, wobble: 0.8, bow: 1.5))
        addCurve(&path, through: linePoints(from: CGPoint(x: rect.maxX - rect.width * 0.04, y: rect.minY),
                                            to: CGPoint(x: rect.minX + rect.width * 0.06, y: rect.maxY - rect.height * 0.04),
                                            seed: seed &+ 1, wobble: 0.8, bow: -1.5))
        return path
    }

    /// Marker underline: a slightly rising swoosh; `returnStroke` adds the quick flick back.
    static func underline(in rect: CGRect, seed: Int, returnStroke: Bool = false) -> Path {
        let a = CGPoint(x: rect.minX, y: rect.minY + rect.height * 0.7)
        let b = CGPoint(x: rect.maxX, y: rect.minY + rect.height * 0.3)
        var path = Path()
        var pts = linePoints(from: a, to: b, seed: seed, wobble: 0.6, wavelength: 60, bow: rect.height * 0.25)
        if returnStroke {
            let back = linePoints(from: b, to: CGPoint(x: rect.minX + rect.width * 0.18, y: rect.maxY), seed: seed &+ 3,
                                  wobble: 0.5, wavelength: 60, bow: -rect.height * 0.2)
            pts += back.dropFirst()
        }
        addCurve(&path, through: pts)
        return path
    }

    /// Back-and-forth hatching that fills a rect, like colouring in with a marker. Pen order: left → right.
    static func zigzag(in rect: CGRect, spacing: CGFloat, seed: Int, slant: CGFloat = 0.35) -> Path {
        var path = Path()
        let lean = rect.height * slant
        var x = rect.minX - lean - spacing
        var top = true
        var i = 0
        path.move(to: CGPoint(x: x + lean, y: rect.minY - 1))
        while x < rect.maxX + spacing {
            x += spacing / 2
            i += 1
            let j = jitter(seed, i) * spacing * 0.18
            let y = top ? rect.maxY + 1 + abs(j) * 0.5 : rect.minY - 1 - abs(j) * 0.5
            path.addLine(to: CGPoint(x: x + (top ? 0 : lean) + j, y: y))
            top.toggle()
        }
        return path
    }

    /// Curved arrow: shaft from `a` to `b`, then the two head strokes.
    static func arrow(from a: CGPoint, to b: CGPoint, bend: CGFloat, head: CGFloat = 9, seed: Int) -> Path {
        var path = Path()
        let shaft = linePoints(from: a, to: b, seed: seed, wobble: 0.7, wavelength: 50, bow: bend)
        addCurve(&path, through: shaft)
        let tail = shaft[max(0, shaft.count - 3)]
        let angle = atan2(b.y - tail.y, b.x - tail.x)
        for (i, side) in [CGFloat(1), -1].enumerated() {
            let a2 = angle + .pi - side * 0.5 + jitter(seed, 20 + i) * 0.08
            let end = CGPoint(x: b.x + cos(a2) * head, y: b.y + sin(a2) * head)
            path.move(to: b)
            path.addQuadCurve(to: end, control: CGPoint(x: (b.x + end.x) / 2 + jitter(seed, 30 + i) * 1.2,
                                                         y: (b.y + end.y) / 2 + jitter(seed, 40 + i) * 1.2))
        }
        return path
    }

    /// Cursive-looking squiggle standing in for a word or line of handwriting ("ellee"), between x0 and x1.
    static func cursive(from x0: CGFloat, to x1: CGFloat, midY: CGFloat, height: CGFloat, seed: Int) -> [CGPoint] {
        let adv = height * 0.2
        let tEnd = Double((x1 - x0) / adv)
        guard tEnd > 0.5 else { return [CGPoint(x: x0, y: midY), CGPoint(x: x1, y: midY)] }
        var points: [CGPoint] = []
        var t = 0.0
        while t <= tEnd {
            let d = Double(height) / 2 * (0.55 + 0.45 * abs(ScribbleNoise.value(t * 0.45, seed: seed)))
            let ramp = min(1, t / 1.2, (tEnd - t) / 1.2)
            let x = Double(x0) + Double(adv) * t - d * ramp * sin(t) * 0.7
            let y = Double(midY) - d * ramp * cos(t) + d * ramp * 0.25
            points.append(CGPoint(x: x, y: y))
            t += 0.22
        }
        return points
    }
}

// MARK: - Shapes

/// Hand-drawn rounded rectangle. `outline: true` for the ink border (overlapping pen loop, trims on in pen
/// order); `outline: false` for the matching fill or shadow.
struct ScribbleRoughRect: Shape {
    var seed: Int = 1
    var cornerRadius: CGFloat = ScribbleKit.cornerRadius
    var wobble: CGFloat = ScribbleKit.wobble
    var outline: Bool = true

    func path(in rect: CGRect) -> Path {
        ScribblePen.roughRoundedRect(rect, radius: cornerRadius, seed: seed, wobble: wobble, outline: outline)
    }
}

/// Hand-drawn ellipse/loop — the "circled" mark. Overshoots its start a little.
struct ScribbleLoop: Shape {
    var seed: Int = 1
    var extraTurn: Double = 0.16
    var tilt: Double = -4

    func path(in rect: CGRect) -> Path { ScribblePen.loop(in: rect, seed: seed, extraTurn: extraTurn, tilt: tilt) }
}

/// A closed, slightly wobbly ellipse (knobs, dots).
struct ScribbleBlob: Shape {
    var seed: Int = 1

    func path(in rect: CGRect) -> Path {
        var points: [CGPoint] = []
        let n = 28
        for i in 0..<n {
            let a = Double(i) / Double(n) * 2 * .pi
            let k = 1 + ScribbleNoise.value(a * 1.3, seed: seed) * 0.05
            points.append(CGPoint(x: rect.midX + rect.width / 2 * k * cos(a), y: rect.midY + rect.height / 2 * k * sin(a)))
        }
        var path = ScribblePen.curve(through: points + [points[0], points[1]])
        path.closeSubpath()
        return path
    }
}

/// Hand-drawn tick, sized to its frame (the long stroke overshoots the top-right corner).
struct ScribbleCheckShape: Shape {
    var seed: Int = 1
    func path(in rect: CGRect) -> Path { ScribblePen.checkmark(in: rect, seed: seed) }
}

/// Hand-drawn cross-out.
struct ScribbleCrossShape: Shape {
    var seed: Int = 1
    func path(in rect: CGRect) -> Path { ScribblePen.cross(in: rect, seed: seed) }
}

/// Marker underline swoosh.
struct ScribbleUnderlineShape: Shape {
    var seed: Int = 1
    var returnStroke = false
    func path(in rect: CGRect) -> Path { ScribblePen.underline(in: rect, seed: seed, returnStroke: returnStroke) }
}

/// Zig-zag hatching across the frame (scribbled-in fills).
struct ScribbleZigzag: Shape {
    var spacing: CGFloat = 7
    var seed: Int = 1
    var slant: CGFloat = 0.35
    func path(in rect: CGRect) -> Path { ScribblePen.zigzag(in: rect, spacing: spacing, seed: seed, slant: slant) }
}

/// A gently wobbly horizontal line through the middle of the frame.
struct ScribbleWobblyLine: Shape {
    var seed: Int = 1
    var wobble: CGFloat = 0.7
    func path(in rect: CGRect) -> Path {
        ScribblePen.curve(through: ScribblePen.linePoints(from: CGPoint(x: rect.minX, y: rect.midY),
                                                          to: CGPoint(x: rect.maxX, y: rect.midY),
                                                          seed: seed, wobble: wobble, wavelength: 70, step: 12))
    }
}

/// Arrow from a unit-space start to end inside the frame.
struct ScribbleArrowShape: Shape {
    var from: UnitPoint = .leading
    var to: UnitPoint = .trailing
    var bend: CGFloat = 12
    var head: CGFloat = 9
    var seed: Int = 1

    func path(in rect: CGRect) -> Path {
        ScribblePen.arrow(from: CGPoint(x: rect.minX + from.x * rect.width, y: rect.minY + from.y * rect.height),
                          to: CGPoint(x: rect.minX + to.x * rect.width, y: rect.minY + to.y * rect.height),
                          bend: bend, head: head, seed: seed)
    }
}

/// Handwriting stand-in: cursive loops across the frame.
struct ScribbleCursiveShape: Shape {
    var seed: Int = 1
    func path(in rect: CGRect) -> Path {
        ScribblePen.curve(through: ScribblePen.cursive(from: rect.minX, to: rect.maxX, midY: rect.midY,
                                                       height: rect.height, seed: seed))
    }
}

/// Small chevron drawn as two quick strokes.
struct ScribbleChevronShape: Shape {
    var seed: Int = 1
    func path(in rect: CGRect) -> Path {
        let j = { (s: Int) in ScribblePen.jitter(seed, s) * 0.6 }
        var path = Path()
        path.move(to: CGPoint(x: rect.minX + j(1), y: rect.minY + j(2)))
        path.addQuadCurve(to: CGPoint(x: rect.maxX + j(3), y: rect.midY + j(4)),
                          control: CGPoint(x: rect.midX + 1, y: rect.minY + rect.height * 0.3))
        path.addQuadCurve(to: CGPoint(x: rect.minX + j(5), y: rect.maxY + j(6)),
                          control: CGPoint(x: rect.midX + 1, y: rect.maxY - rect.height * 0.3))
        return path
    }
}
