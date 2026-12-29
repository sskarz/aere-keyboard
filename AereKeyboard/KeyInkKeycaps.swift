import UIKit

// Coloured keys in Aere's hand-drawn style (`KeyColorTheme`): each key face is a rough ink-edged card
// (`InkPen.roughRect`, the pen of the dictation bar and the app's cards), the grid draws one hatched checker shadow
// under all the keys, and the key callout gets the same rough edge. Only the keys: the background stays the
// system's platter.
//
// Cost: no animation and nothing rebuilt per keystroke. A key's paths are built once per (size, radius, seed) for the
// life of the process (bounded cache); the shadow is rebuilt once per layout (page switch, fold) from those cached
// paths and rasterized; a press only swaps a fill colour and shifts the key onto its shadow; a callout's rough path
// is cached per geometry, so after the first press of a key it is a dictionary lookup.

// MARK: - Paths

enum KeyInkPaths {
    struct Paths {
        let fill: CGPath
        let outline: CGPath
        /// The face moved down-right by `KeyInkStyle.shadowOffset`, minus the face (faces are opaque, but the
        /// press shifts the key onto it, so the visible shadow is exactly what the face leaves uncovered).
        let shadow: CGPath
    }

    private struct Key: Hashable {
        let width: Int, height: Int, radius: Int, seed: Int
    }

    /// A few dozen key sizes per layout; folds, rotations and the number row add more. Never grows past this.
    /// A count, not bytes: the entries are short vector paths, not images.
    static let limit = 600
    nonisolated(unsafe) private static var store: [Key: Paths] = [:]
    nonisolated(unsafe) private static var callouts: [String: CGPath] = [:]
    nonisolated(unsafe) private(set) static var buildCount = 0

    static var count: Int { store.count }
    static var calloutCount: Int { callouts.count }

    static func removeAll() {
        store.removeAll()
        callouts.removeAll()
        buildCount = 0
    }

    /// A key's identity as a seed, the same on every launch (Swift's `hashValue` isn't): letters keep their own
    /// wobble whatever page or posture they are drawn on.
    static func seed(for kind: NativeKeyKind) -> Int {
        let name: String
        switch kind {
        case .character(let raw, _): name = "c" + raw.lowercased()
        case .shift: name = "shift"
        case .delete: name = "delete"
        case .pageToggle: name = "page"
        case .symbolToggle: name = "symbol"
        case .globe: name = "globe"
        case .mic: name = "mic"
        case .emoji: name = "emoji"
        case .space(let right): name = right ? "space.r" : "space"
        case .returnKey: name = "return"
        }
        var h: UInt64 = 1469598103934665603
        for b in name.utf8 { h = (h ^ UInt64(b)) &* 1099511628211 }
        return Int(truncatingIfNeeded: h & 0x7FFF_FFFF)
    }

    /// Paths for a key of `size` (sizes snapped to the half point, so sub-pixel layout differences share them).
    static func paths(size: CGSize, radius: CGFloat, seed: Int) -> Paths {
        let k = Key(width: Int((size.width * 2).rounded()), height: Int((size.height * 2).rounded()),
                    radius: Int((radius * 2).rounded()), seed: seed)
        if let hit = store[k] { return hit }
        buildCount += 1
        // The pen's closing stroke lands up to 0.4 pt outside; keep the whole outline inside the key's frame.
        let inset = KeyInkStyle.lineWidth / 2 + 0.4
        let rect = CGRect(origin: .zero, size: size).insetBy(dx: inset, dy: inset)
        let fill = InkPen.roughRect(rect, radius: radius, seed: seed, wobble: KeyInkStyle.wobble, outline: false)
        let outline = InkPen.roughRect(rect, radius: radius, seed: seed, wobble: KeyInkStyle.wobble, outline: true,
                                       overshoot: 0.4, lapScale: 0.6)
        var move = CGAffineTransform(translationX: KeyInkStyle.shadowOffset, y: KeyInkStyle.shadowOffset)
        let moved = fill.copy(using: &move) ?? fill
        let paths = Paths(fill: fill, outline: outline, shadow: moved.subtracting(fill))
        if store.count >= limit { store.removeAll(keepingCapacity: true) }
        store[k] = paths
        return paths
    }

    /// `path` (the smooth callout) redrawn by hand: walked at a few points' spacing and pushed in and out along its
    /// normal by the pen's noise. Cached per `key` (the callout's geometry, rounded), so a key's callout is built once.
    static func roughCallout(key: String, seed: Int, build: () -> CGPath) -> CGPath {
        if let hit = callouts[key] { return hit }
        let rough = roughen(build(), seed: seed, wobble: 0.6, step: 5)
        if callouts.count >= 256 { callouts.removeAll(keepingCapacity: true) }
        callouts[key] = rough
        return rough
    }

    /// A closed path flattened into points `step` apart and wobbled along its normals (deterministic per seed).
    static func roughen(_ path: CGPath, seed: Int, wobble: CGFloat, step: CGFloat) -> CGPath {
        var points: [CGPoint] = []
        var current = CGPoint.zero
        var subpathStart = CGPoint.zero
        func line(to p: CGPoint) {
            let d = hypot(p.x - current.x, p.y - current.y)
            let n = max(1, Int(d / step))
            for i in 1...n {
                let t = CGFloat(i) / CGFloat(n)
                points.append(CGPoint(x: current.x + (p.x - current.x) * t, y: current.y + (p.y - current.y) * t))
            }
            current = p
        }
        path.applyWithBlock { element in
            let e = element.pointee
            switch e.type {
            case .moveToPoint:
                current = e.points[0]; subpathStart = current; points.append(current)
            case .addLineToPoint:
                line(to: e.points[0])
            case .addQuadCurveToPoint:
                let c = e.points[0], p = e.points[1], s = current
                for i in 1...8 {
                    let t = CGFloat(i) / 8, u = 1 - t
                    line(to: CGPoint(x: u * u * s.x + 2 * u * t * c.x + t * t * p.x,
                                     y: u * u * s.y + 2 * u * t * c.y + t * t * p.y))
                }
            case .addCurveToPoint:
                let c1 = e.points[0], c2 = e.points[1], p = e.points[2], s = current
                for i in 1...10 {
                    let t = CGFloat(i) / 10, u = 1 - t
                    let a = u * u * u, b = 3 * u * u * t, c = 3 * u * t * t, d = t * t * t
                    line(to: CGPoint(x: a * s.x + b * c1.x + c * c2.x + d * p.x,
                                     y: a * s.y + b * c1.y + c * c2.y + d * p.y))
                }
            case .closeSubpath:
                line(to: subpathStart)
            @unknown default:
                break
            }
        }
        guard points.count > 3 else { return path }
        let out = CGMutablePath()
        let n = points.count
        var travelled: CGFloat = 0
        for i in 0..<n {
            let prev = points[(i - 1 + n) % n], next = points[(i + 1) % n], p = points[i]
            var tx = next.x - prev.x, ty = next.y - prev.y
            let len = max(hypot(tx, ty), 0.001)
            tx /= len; ty /= len
            if i > 0 { travelled += hypot(p.x - points[i - 1].x, p.y - points[i - 1].y) }
            let off = CGFloat(InkNoise.wobble(Double(travelled / 38), seed: seed)) * wobble
            let q = CGPoint(x: p.x + ty * off, y: p.y - tx * off)
            if i == 0 { out.move(to: q) } else { out.addLine(to: q) }
        }
        out.closeSubpath()
        return out
    }
}

/// The pen for keys: a light hand, so 40 keys don't read as noise.
enum KeyInkStyle {
    static let lineWidth: CGFloat = 1.2
    static let wobble: CGFloat = 0.5
    /// Hard offset of the hatched shadow (the app's cards use 4 pt; keys are smaller and closer together).
    static let shadowOffset: CGFloat = 1.5
    /// The edge's strength: a little quieter than the letters (chalk on dark keys reads heavier than ink on light).
    static func outlineAlpha(dark: Bool) -> CGFloat {
        UIAccessibility.isDarkerSystemColorsEnabled ? 1 : (dark ? 0.72 : 0.9)
    }
    /// Hatched shadow strength.
    static func shadowAlpha(dark: Bool) -> CGFloat { dark ? 0.42 : 0.5 }

    /// Bold Text and Increase Contrast thicken the pen.
    static func penWidth() -> CGFloat {
        lineWidth + (UIAccessibility.isBoldTextEnabled ? 0.4 : 0) + (UIAccessibility.isDarkerSystemColorsEnabled ? 0.5 : 0)
    }
}

/// No implicit animations on the ink layers: a press must land in the same frame.
private let inertActions: [String: CAAction] = [
    "path": NSNull(), "fillColor": NSNull(), "strokeColor": NSNull(), "hidden": NSNull(), "frame": NSNull(),
    "bounds": NSNull(), "position": NSNull(), "lineWidth": NSNull(), "opacity": NSNull(), "contents": NSNull(),
    "backgroundColor": NSNull(), "sublayerTransform": NSNull(), "transform": NSNull(), "mask": NSNull(),
    "onOrderIn": NSNull(), "onOrderOut": NSNull(),
]

// MARK: - A key's face

/// The face of one coloured key: a rough fill and a rough ink edge, two shape layers under the key's labels.
final class KeyInkLayers {
    let fill = CAShapeLayer()
    let outline = CAShapeLayer()
    let seed: Int
    let cornerRadius: CGFloat
    private(set) var builtSize: CGSize = .zero

    init(seed: Int, cornerRadius: CGFloat) {
        self.seed = seed
        self.cornerRadius = cornerRadius
        fill.actions = inertActions
        outline.actions = inertActions
        outline.fillColor = nil
        outline.lineCap = .round
        outline.lineJoin = .round
    }

    func install(in layer: CALayer) {
        layer.insertSublayer(fill, at: 0)
        layer.insertSublayer(outline, above: fill)
    }

    func layout(in bounds: CGRect) {
        guard bounds.width > 2, bounds.height > 2, bounds.size != builtSize else { return }
        builtSize = bounds.size
        let paths = KeyInkPaths.paths(size: bounds.size, radius: cornerRadius, seed: seed)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        fill.frame = CGRect(origin: .zero, size: bounds.size)
        outline.frame = fill.frame
        fill.path = paths.fill
        outline.path = paths.outline
        CATransaction.commit()
    }

    func apply(face: UIColor, outline color: UIColor, hidden: Bool) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        fill.isHidden = hidden
        outline.isHidden = hidden
        fill.fillColor = face.cgColor
        outline.strokeColor = color.cgColor
        outline.lineWidth = KeyInkStyle.penWidth()
        CATransaction.commit()
    }
}

// MARK: - The grid's shadow

/// One hatched checker shadow under all the keys: a checker tile colour masked by every key's shadow crescent. Built
/// once per layout from the cached key paths, and rasterized (it never changes between layouts). Increase Contrast:
/// solid ink instead of the hatching.
final class KeyInkShadowLayer: CALayer {
    private let maskLayer = CAShapeLayer()
    /// The union of the key crescents (tests).
    private(set) var hatchPath: CGPath?

    override init() {
        super.init()
        actions = inertActions
        maskLayer.actions = inertActions
        mask = maskLayer
        shouldRasterize = true
    }

    override init(layer: Any) { super.init(layer: layer) }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    struct KeyShape {
        var frame: CGRect
        var seed: Int
        var radius: CGFloat
    }

    func update(bounds newBounds: CGRect, keys: [KeyShape], color: UIColor, dark: Bool, scale: CGFloat) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }
        frame = newBounds
        maskLayer.frame = CGRect(origin: .zero, size: newBounds.size)
        let union = CGMutablePath()
        for key in keys where key.frame.width > 2 && key.frame.height > 2 {
            let paths = KeyInkPaths.paths(size: key.frame.size, radius: key.radius, seed: key.seed)
            union.addPath(paths.shadow, transform: CGAffineTransform(translationX: key.frame.minX, y: key.frame.minY))
        }
        hatchPath = union
        maskLayer.path = union
        rasterizationScale = scale
        setColor(color, dark: dark, scale: scale)
    }

    func setColor(_ color: UIColor, dark: Bool, scale: CGFloat) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        if UIAccessibility.isDarkerSystemColorsEnabled {
            backgroundColor = color.cgColor
        } else {
            backgroundColor = UIColor(patternImage: Self.checker(color: color, alpha: KeyInkStyle.shadowAlpha(dark: dark),
                                                                 scale: scale)).cgColor
        }
        CATransaction.commit()
    }

    nonisolated(unsafe) private static var tiles: [String: UIImage] = [:]

    /// The 2×2-cell checker tile (one cell = 1 pt), the app's `ScribbleTexture.checker`.
    static func checker(color: UIColor, alpha: CGFloat, scale: CGFloat) -> UIImage {
        var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
        color.getRed(&r, green: &g, blue: &b, alpha: &a)
        let key = String(format: "%.3f-%.3f-%.3f-%.2f-%.1f", r, g, b, alpha, scale)
        if let tile = tiles[key] { return tile }
        let format = UIGraphicsImageRendererFormat()
        format.scale = max(1, scale)
        format.opaque = false
        let tile = UIGraphicsImageRenderer(size: CGSize(width: 2, height: 2), format: format).image { ctx in
            color.withAlphaComponent(alpha).setFill()
            ctx.fill(CGRect(x: 0, y: 0, width: 1, height: 1))
            ctx.fill(CGRect(x: 1, y: 1, width: 1, height: 1))
        }
        if tiles.count > 32 { tiles.removeAll() }
        tiles[key] = tile
        return tile
    }
}
