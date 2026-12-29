import UIKit

// The Black look's background. The extension can only paint its own rectangle: iOS draws the platter around it, and the
// strip with the globe and dictation keys below it, in the system's own grey. So the black must end on purpose:
// `KeyboardBackdropEdge` says how, one value to tune against screenshots.

/// Where and how the black ends.
struct KeyboardBackdropEdge: Equatable {
    /// Follows the platter's own rounded top corners.
    var topRadius: CGFloat
    var bottomRadius: CGFloat
    /// Room left around the black (a panel lying on the platter).
    var inset = UIEdgeInsets.zero
    /// The last points above the bottom edge, over which the black gives way to the platter.
    var bottomFade: CGFloat

    /// Black runs down into the platter.
    static let fade = KeyboardBackdropEdge(topRadius: 26, bottomRadius: 0, bottomFade: 22)
    /// A black panel with round corners all round. No more than the keys' own side margin, so no key touches its edge.
    static let panel = KeyboardBackdropEdge(topRadius: 22, bottomRadius: 16, inset: UIEdgeInsets(top: 0, left: 2, bottom: 0, right: 2),
                                            bottomFade: 0)

    /// Which edge the Black look has. The fade runs behind the bottom row, whose gaps take on the platter's grey there; the
    /// panel stays black between all keys and shows its rounded shape instead.
    enum Choice: String { case fade, panel, byPlatter }

    /// The one place to change it. `byPlatter`: the fade on a dark platter, the panel on a light one.
    static let choice = Choice.byPlatter

    /// The one in use, by the platter it lies on.
    static func inUse(platterIsDark: Bool, choice: Choice? = nil, platterIsRounded: Bool = systemPlatterIsRounded) -> KeyboardBackdropEdge {
        var choice = choice ?? Self.choice
        #if DEBUG
        // Comparing them in the Simulator: `debug.backdropEdge` = "fade" / "panel" in the App Group.
        if let forced = AppGroupConfig.defaults.string(forKey: "debug.backdropEdge").flatMap(Choice.init(rawValue:)) { choice = forced }
        #endif
        if choice == .byPlatter { choice = platterIsDark ? .fade : .panel }
        var edge = choice == .fade ? KeyboardBackdropEdge.fade : .panel
        if !platterIsRounded { edge.topRadius = 0 }
        return edge
    }

    /// Up to iOS 18 the keyboard's top corners are square.
    static var systemPlatterIsRounded: Bool {
        if #available(iOS 26.0, *) { return true }
        return false
    }
}

/// One black layer behind everything in the keyboard, a gradient only where it fades. Only the Black look has one.
final class KeyboardBackdropView: UIView {
    override class var layerClass: AnyClass { CAGradientLayer.self }
    private var gradient: CAGradientLayer { layer as! CAGradientLayer } // swiftlint:disable:this force_cast

    var edge: KeyboardBackdropEdge { didSet { if edge != oldValue { superview?.setNeedsLayout() } } }

    init(edge: KeyboardBackdropEdge) {
        self.edge = edge
        super.init(frame: .zero)
        isUserInteractionEnabled = false
        isAccessibilityElement = false
        accessibilityElementsHidden = true
        layer.masksToBounds = true
        layer.cornerCurve = .continuous
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    /// Covers `bounds` as `edge` says.
    func layout(in bounds: CGRect) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }
        frame = bounds.inset(by: edge.inset)
        // One radius per layer; which corners take it depends on the edge. Different radii top and bottom: a mask.
        if edge.bottomRadius == 0 || edge.bottomRadius == edge.topRadius {
            layer.mask = nil
            layer.cornerRadius = edge.topRadius
            layer.maskedCorners = edge.bottomRadius == 0 ? [.layerMinXMinYCorner, .layerMaxXMinYCorner]
                : [.layerMinXMinYCorner, .layerMaxXMinYCorner, .layerMinXMaxYCorner, .layerMaxXMaxYCorner]
        } else {
            layer.cornerRadius = 0
            let mask = (layer.mask as? CAShapeLayer) ?? CAShapeLayer()
            mask.frame = layer.bounds
            mask.path = Self.outline(in: layer.bounds, top: edge.topRadius, bottom: edge.bottomRadius)
            layer.mask = mask
        }
        let solid = UIColor.black.cgColor
        if edge.bottomFade > 0, layer.bounds.height > edge.bottomFade {
            backgroundColor = nil
            let start = 1 - edge.bottomFade / layer.bounds.height
            // Eased, so neither end of the fade shows as a line.
            let steps: [(CGFloat, CGFloat)] = [(0, 1), (0.25, 0.9), (0.5, 0.55), (0.75, 0.18), (1, 0)]
            gradient.colors = [solid] + steps.map { UIColor.black.withAlphaComponent($0.1).cgColor }
            gradient.locations = [0] + steps.map { NSNumber(value: Double(start + $0.0 * (1 - start))) }
        } else {
            gradient.colors = nil
            backgroundColor = .black
        }
    }

    private static func outline(in rect: CGRect, top: CGFloat, bottom: CGFloat) -> CGPath {
        let path = CGMutablePath()
        path.move(to: CGPoint(x: rect.minX, y: rect.midY))
        path.addArc(tangent1End: CGPoint(x: rect.minX, y: rect.minY), tangent2End: CGPoint(x: rect.midX, y: rect.minY), radius: top)
        path.addArc(tangent1End: CGPoint(x: rect.maxX, y: rect.minY), tangent2End: CGPoint(x: rect.maxX, y: rect.midY), radius: top)
        path.addArc(tangent1End: CGPoint(x: rect.maxX, y: rect.maxY), tangent2End: CGPoint(x: rect.midX, y: rect.maxY), radius: bottom)
        path.addArc(tangent1End: CGPoint(x: rect.minX, y: rect.maxY), tangent2End: CGPoint(x: rect.minX, y: rect.midY), radius: bottom)
        path.closeSubpath()
        return path
    }
}

/// What the looks and the hand-drawn controls keep between draws. Whatever is on screen keeps what it shows.
@MainActor
enum KeyboardLookCaches {
    /// The keyboard went away: the glass images go, a handful that are quickly made again. The pen's paths and icons stay,
    /// so that the next appearance doesn't draw them all again.
    static func keyboardHid() {
        KeyboardGlass.removeAll()
    }

    /// Memory is short: everything goes.
    static func removeAll() {
        KeyboardGlass.removeAll()
        InkPathCache.removeAll()
        InkIcon.removeImages()
        KeyInkPaths.removeAll()
    }
}
