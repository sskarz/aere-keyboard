import UIKit

// The trail behind a slide from letter to letter (`SwipeTrailStyle`), as a layer the key grid adds on the first swipe that
// shows one. The glass trails are the system's glass where it can be had (GlassSwipeTrail.swift) and drawn here where not. Drawing it is on the touch path, so each move costs one path over the last `window` points however long the
// swipe is; the layers, colours and the pen's wobble are made once. The only animation is the fade when the finger lifts.

enum SwipeTrailPath {
    /// How many of the latest points are drawn.
    static let window = 48

    /// A smooth line through the points: quads between their midpoints.
    static func line(_ points: ArraySlice<CGPoint>) -> CGPath {
        let path = CGMutablePath()
        var previous: CGPoint?
        for p in points {
            if let previous {
                path.addQuadCurve(to: CGPoint(x: (previous.x + p.x) / 2, y: (previous.y + p.y) / 2), control: previous)
            } else {
                path.move(to: p)
            }
            previous = p
        }
        if let previous { path.addLine(to: previous) }
        return path
    }

    // MARK: The pen

    /// Half the pen's width where it is widest.
    static let penHalfWidth: CGFloat = 3
    private static let wobbleSeed = 311
    /// The hand's unevenness by a point's place in the whole swipe, not in the window: a point keeps its own as the
    /// window moves on, so the ink never shimmers. (sideways, width), repeating every 64 points.
    private static let wobble: [(side: CGFloat, width: CGFloat)] = (0..<64).map { i in
        // Blended over its last quarter with what comes before the first point, so that it repeats without a step.
        func noise(_ i: Int, _ seed: Int) -> Double { InkNoise.wobble(Double(i) * 0.31, seed: seed) }
        let back = max(0, Double(i - 48) / 16)
        func looped(_ seed: Int) -> CGFloat { CGFloat(noise(i, seed) * (1 - back) + noise(i - 64, seed) * back) }
        return (looped(wobbleSeed), looped(wobbleSeed &+ 1))
    }

    /// Where the pen's stroke runs and how wide it is at the point `index` places from the start of the swipe.
    static func penWobble(at index: Int) -> (side: CGFloat, width: CGFloat) {
        let w = wobble[index & 63]
        return (w.side * 0.7, 1 + w.width * 0.22)
    }

    /// The outline of a stroke: thin at its tail, full (`halfWidth`) from `fullAt` of the way to the finger. `first` is the
    /// place of the slice's first point in the whole swipe. `isGlass`: no hand in it, and a round end at the finger. `left`
    /// and `right` are scratch space, reused between calls.
    static func pen(_ points: ArraySlice<CGPoint>, first: Int, halfWidth: CGFloat = penHalfWidth, fullAt: CGFloat = 0.55,
                    isGlass: Bool = false, left: inout [CGPoint], right: inout [CGPoint]) -> CGPath {
        left.removeAll(keepingCapacity: true)
        right.removeAll(keepingCapacity: true)
        let path = CGMutablePath()
        let start = points.startIndex, count = points.count
        guard count > 1 else { return path }
        var normal = CGVector(dx: 0, dy: -1)
        for i in 0..<count {
            let p = points[start + i]
            let a = points[start + max(0, i - 1)], b = points[start + min(count - 1, i + 1)]
            let dx = b.x - a.x, dy = b.y - a.y, length = hypot(dx, dy)
            if length > 0.01 { normal = CGVector(dx: -dy / length, dy: dx / length) }
            let rise = min(1, CGFloat(i) / (CGFloat(count - 1) * fullAt))
            let taper = 0.12 + 0.88 * rise * (2 - rise)
            let hand = isGlass ? (side: CGFloat(0), width: CGFloat(1)) : penWobble(at: first + i)
            let half = halfWidth * taper * hand.width
            let centre = CGPoint(x: p.x + normal.dx * hand.side * taper, y: p.y + normal.dy * hand.side * taper)
            left.append(CGPoint(x: centre.x + normal.dx * half, y: centre.y + normal.dy * half))
            right.append(CGPoint(x: centre.x - normal.dx * half, y: centre.y - normal.dy * half))
        }
        path.move(to: left[0])
        for i in 1..<count {
            path.addQuadCurve(to: CGPoint(x: (left[i - 1].x + left[i].x) / 2, y: (left[i - 1].y + left[i].y) / 2), control: left[i - 1])
        }
        path.addLine(to: left[count - 1])
        if isGlass {
            // Two quarter circles round the finger. (`addArc` splits a half circle into two or three curves, by its angle.)
            let c = points[points.endIndex - 1], r = halfWidth, k = halfWidth * 0.5523
            let n = normal, d = CGVector(dx: normal.dy, dy: -normal.dx) // sideways, and on in the finger's direction
            func at(_ side: CGFloat, _ on: CGFloat) -> CGPoint {
                CGPoint(x: c.x + n.dx * side + d.dx * on, y: c.y + n.dy * side + d.dy * on)
            }
            path.addCurve(to: at(0, r), control1: at(r, k), control2: at(k, r))
            path.addCurve(to: at(-r, 0), control1: at(-k, r), control2: at(-r, k))
        }
        path.addLine(to: right[count - 1])
        for i in stride(from: count - 2, through: 0, by: -1) {
            path.addQuadCurve(to: CGPoint(x: (right[i + 1].x + right[i].x) / 2, y: (right[i + 1].y + right[i].y) / 2),
                              control: right[i + 1])
        }
        path.addLine(to: right[0])
        path.closeSubpath()
        return path
    }
}

/// The colours of a trail on one look, in light or dark.
struct SwipeTrailColors: Equatable {
    let body: UIColor
    /// The pen's nib; the drawn glass's bright rim.
    let accent: UIColor
    /// A hairline round the pen's stroke in the letters' colour, where dark ink runs over dark keys on the light platter:
    /// no one colour shows on both. The drawn glass's shadow.
    var edge: UIColor?

    init(_ style: SwipeTrailStyle, theme: KeyColorTheme, dark: Bool) {
        let set = theme.palette?.colors(dark: dark)
        let look = set?.trailColor
        switch style {
        case .ink:
            // Paper keys: ink on paper, as Aere writes.
            body = ((theme == .card ? set?.labelColor : look) ?? NativeKeyboardPalette.label(dark: dark)).withAlphaComponent(0.86)
            if !dark, [.ink, .red, .blue, .green].contains(theme) { edge = set?.labelColor }
            accent = dark ? UIColor(red: 1, green: 0.42, blue: 0.42, alpha: 1) : UIColor(red: 0.79, green: 0.16, blue: 0.16, alpha: 1)
        case .glassDrop, .glassRibbon:
            // Clear in every look.
            body = UIColor(white: 1, alpha: dark ? 0.16 : 0.24)
            accent = UIColor(white: 1, alpha: dark ? 0.75 : 0.95)
            edge = UIColor(white: 0, alpha: dark ? 0.45 : 0.34)
        case .line, .fine, .off:
            body = (look ?? (dark ? .white : .systemBlue)).withAlphaComponent(style == .line ? 0.55 : 0.85)
            accent = .clear
        }
    }
}

final class SwipeTrail: CALayer {
    /// (`style` is taken: CALayer has one.)
    let trailStyle: SwipeTrailStyle

    private let stroke = CAShapeLayer()
    /// The pen's nib, or the drawn glass's shadow.
    private var extras: [CAShapeLayer] = []
    private var shown: (theme: KeyColorTheme, dark: Bool)?
    private var left: [CGPoint] = []
    private var right: [CGPoint] = []

    /// The layer for `style`; nil for none, which costs nothing.
    static func make(_ style: SwipeTrailStyle) -> SwipeTrail? { style == .off ? nil : SwipeTrail(style: style) }

    private init(style: SwipeTrailStyle) {
        trailStyle = style
        super.init()
        zPosition = 50
        addSublayer(stroke)
        stroke.fillColor = nil
        stroke.lineCap = .round
        stroke.lineJoin = .round
        switch style {
        case .line, .off: stroke.lineWidth = 6
        case .fine: stroke.lineWidth = 2
        case .ink:
            stroke.lineWidth = 0.75
            left.reserveCapacity(SwipeTrailPath.window)
            right.reserveCapacity(SwipeTrailPath.window)
            let nib = CAShapeLayer()
            nib.path = CGPath(ellipseIn: CGRect(x: -4, y: -4, width: 8, height: 8), transform: nil)
            extras = [nib]
        case .glassDrop, .glassRibbon:
            stroke.lineWidth = 1.2
            left.reserveCapacity(SwipeTrailPath.window)
            right.reserveCapacity(SwipeTrailPath.window)
            let shadow = CAShapeLayer()
            shadow.fillColor = nil
            shadow.lineJoin = .round
            shadow.lineWidth = 2.6
            shadow.position = CGPoint(x: 0, y: 0.8)
            insertSublayer(shadow, below: stroke)
            extras = [shadow]
            return
        }
        extras.forEach(addSublayer)
    }

    override init(layer: Any) {
        trailStyle = (layer as? SwipeTrail)?.trailStyle ?? .line
        super.init(layer: layer)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    /// Draws the end of the swipe so far.
    func show(_ points: [CGPoint], theme: KeyColorTheme, dark: Bool) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }
        removeAllAnimations()
        opacity = 1
        if shown?.theme != theme || shown?.dark != dark {
            shown = (theme, dark)
            let colors = SwipeTrailColors(trailStyle, theme: theme, dark: dark)
            if trailStyle == .ink {
                stroke.fillColor = colors.body.cgColor
                stroke.strokeColor = colors.edge?.cgColor
                extras.first?.fillColor = colors.accent.cgColor
            } else if trailStyle.glassShape != nil {
                stroke.fillColor = colors.body.cgColor
                stroke.strokeColor = colors.accent.cgColor
                extras.first?.strokeColor = colors.edge?.cgColor
            } else {
                stroke.strokeColor = colors.body.cgColor
            }
        }
        let recent = points.suffix(SwipeTrailPath.window)
        if trailStyle == .ink {
            stroke.path = SwipeTrailPath.pen(recent, first: points.count - recent.count, left: &left, right: &right)
            if let last = points.last { extras.first?.position = last }
        } else if let shape = trailStyle.glassShape {
            if shape == .drop {
                stroke.path = SwipeTrailPath.pen(recent.suffix(24), first: 0, halfWidth: 13, fullAt: 1, isGlass: true, left: &left, right: &right)
            } else {
                // One outline, without the rims that cross inside a sharp turn.
                stroke.path = SwipeTrailPath.line(recent).copy(strokingWithWidth: GlassTrailPath.ribbonWidth, lineCap: .round, lineJoin: .round,
                                                               miterLimit: 1).normalized()
            }
            extras.first?.path = stroke.path
        } else {
            stroke.path = SwipeTrailPath.line(recent)
        }
    }

    /// The finger lifted.
    func fade(animated: Bool) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }
        if animated {
            let fade = CABasicAnimation(keyPath: "opacity")
            fade.fromValue = opacity
            fade.toValue = 0
            fade.duration = 0.3
            add(fade, forKey: "fade")
        }
        opacity = 0
    }
}

extension SwipeTrail: SwipeTrailing {
    func attach(to view: UIView) { view.layer.addSublayer(self) }

    func show(_ points: [CGPoint], times: [TimeInterval], theme: KeyColorTheme, dark: Bool) { show(points, theme: theme, dark: dark) }

    func showStill(_ points: [CGPoint], theme: KeyColorTheme, dark: Bool) { show(points, theme: theme, dark: dark) }

    func detach() { removeFromSuperlayer() }
}
