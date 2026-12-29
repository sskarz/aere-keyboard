import SwiftUI
import UIKit

// The clean and glass counterparts of Aere's hand-drawn controls (`KeyboardChrome`): smooth capsules, circles and
// rounded cards, SF Symbols, no wobble, hatching or offset shadow. The hand-drawn primitives (InkBarControls.swift,
// InkPanelControls.swift) switch to these by the keyboard's look, in exactly the same frames, so call sites don't
// choose. Nothing here animates.

// MARK: - Faces

/// How a smooth control's face is drawn: worked out once per kind and look, for SwiftUI and UIKit alike.
struct SmoothFaceStyle {
    let fill: UIColor
    /// Laid over the fill (the blue tint of something turned on).
    let tint: UIColor?
    let outline: UIColor?
    let lineWidth: CGFloat
    let label: UIColor
    /// Set in the glass look: the face is this glass, not `fill`.
    let glass: GlassTone?

    init(_ kind: InkFaceKind, look: KeyboardLook, dark: Bool, pressed: Bool = false, highContrast: Bool = false,
         face: UIColor? = nil) {
        // The look's own key colours when its keys are smooth too; around the drawn looks, the iPhone keys'.
        let palette = look.theme.palette.flatMap { $0.finish == .ink ? nil : $0 }?.colors(dark: dark)
        let ink = NativeKeyboardPalette.label(dark: dark)
        let blue = KeyColorSet.color(KeyColorPalette.actionBlue)
        let card = palette?.faceColor ?? face ?? NativeKeyboardPalette.keyFill(dark: dark)
        let down = palette?.pressedColor ?? NativeKeyboardPalette.pressedFill(dark: dark)
        let isGlass = look.chrome == .glass
        switch kind {
        case .card:
            fill = pressed ? down : card
            tint = nil
            outline = highContrast ? ink.withAlphaComponent(0.75) : nil
            lineWidth = 1
            label = ink
            glass = isGlass ? (pressed ? .pressed : .clear) : nil
        case .chip:
            fill = pressed ? down : (palette?.faceColor ?? ink.withAlphaComponent(dark ? 0.12 : 0.07))
            tint = nil
            outline = highContrast ? ink.withAlphaComponent(0.75) : nil
            lineWidth = 1
            label = ink
            glass = isGlass ? (pressed ? .pressed : .clear) : nil
        case .selected:
            fill = pressed ? down : card
            tint = blue.withAlphaComponent(0.2)
            outline = blue
            lineWidth = 1.5
            label = ink
            glass = isGlass ? (pressed ? .pressed : .selected) : nil
        case .prominent:
            fill = pressed ? UIColor.black.keyboardBlend(0.2, over: blue) : blue
            tint = nil
            outline = highContrast ? ink : nil
            lineWidth = 1
            label = .white
            glass = isGlass ? (pressed ? .actionPressed : .action) : nil
        case .quiet:
            fill = pressed ? ink.withAlphaComponent(0.14) : .clear
            tint = nil
            outline = highContrast ? ink.withAlphaComponent(0.75) : nil
            lineWidth = 1
            label = ink
            glass = nil
        }
    }
}

/// `InkFace` in the clean and glass looks.
struct SmoothFace: View {
    let kind: InkFaceKind
    let cornerRadius: CGFloat?
    var isPressed = false
    var isInBar = false

    @Environment(\.keyboardLook) private var look
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.colorSchemeContrast) private var contrast

    var body: some View {
        let style = SmoothFaceStyle(kind, look: look, dark: colorScheme == .dark, pressed: isPressed,
                                    highContrast: contrast == .increased)
        let shape = SmoothShape(cornerRadius: cornerRadius)
        Group {
            if let glass = style.glass {
                GlassFace(tone: glass, cornerRadius: cornerRadius, isInBar: isInBar)
            } else {
                shape.fill(Color(uiColor: style.fill))
                    .overlay { if let tint = style.tint { shape.fill(Color(uiColor: tint)) } }
                    .overlay {
                        if let outline = style.outline {
                            shape.path(insetBy: style.lineWidth / 2)
                                .stroke(Color(uiColor: outline), lineWidth: style.lineWidth)
                        }
                    }
            }
        }
        .accessibilityHidden(true)
    }
}

private extension SmoothShape {
    /// The outline drawn wholly inside the shape.
    func path(insetBy inset: CGFloat) -> some Shape {
        InsetSmoothShape(cornerRadius: cornerRadius.map { max(0, $0 - inset) }, inset: inset)
    }
}

private struct InsetSmoothShape: Shape {
    let cornerRadius: CGFloat?
    let inset: CGFloat
    func path(in rect: CGRect) -> Path { SmoothShape(cornerRadius: cornerRadius).path(in: rect.insetBy(dx: inset, dy: inset)) }
}

/// The same face behind a UIKit control.
final class SmoothFaceLayer: CALayer {
    private(set) var glass: GlassLayer?
    private let tintLayer = CALayer()
    private var radius: CGFloat?

    override init() {
        super.init()
        cornerCurve = .continuous
        tintLayer.cornerCurve = .continuous
        addSublayer(tintLayer)
    }
    override init(layer: Any) { super.init(layer: layer) }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func action(forKey event: String) -> CAAction? { nil }

    func layout(in rect: CGRect, cornerRadius: CGFloat?) {
        guard !rect.isNull, !rect.isEmpty else { return }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        frame = rect
        radius = cornerRadius
        let r = cornerRadius ?? min(rect.width, rect.height) / 2
        self.cornerRadius = r
        tintLayer.frame = bounds
        tintLayer.cornerRadius = r
        glass?.layout(over: bounds)
        CATransaction.commit()
    }

    func show(_ style: SmoothFaceStyle, dark: Bool, highContrast: Bool, scale: CGFloat) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }
        guard let tone = style.glass else {
            glass?.removeFromSuperlayer()
            glass = nil
            backgroundColor = style.fill.cgColor
            tintLayer.backgroundColor = style.tint?.cgColor
            borderColor = style.outline?.cgColor
            borderWidth = style.outline == nil ? 0 : style.lineWidth
            return
        }
        backgroundColor = nil
        tintLayer.backgroundColor = nil
        borderWidth = 0
        let layer = glass ?? {
            let l = GlassLayer()
            insertSublayer(l, at: 0)
            glass = l
            return l
        }()
        let half = min(bounds.width, bounds.height) / 2 - 0.5
        guard half > 1 else { return }
        let r = min(radius ?? half, half)
        layer.show(GlassSpec(tone: tone, dark: dark, radius: r, continuous: radius != nil && r * 1.53 < half, scale: scale,
                             solid: MainActor.assumeIsolated { UIAccessibility.isReduceTransparencyEnabled }, highContrast: highContrast))
        layer.layout(over: bounds)
    }
}

// MARK: - Controls

/// `InkRoundButton` in the clean and glass looks: ✕ and tray buttons on a chip face, ✓ on the action colour.
struct SmoothRoundButton: View {
    let kind: InkRoundButton.Kind
    let isPressed: Bool
    let isEnabled: Bool
    let size: CGFloat

    @Environment(\.colorScheme) private var colorScheme

    private var symbol: String {
        switch kind {
        case .cancel, .close: return "xmark"
        case .confirm: return "checkmark"
        case .next: return "chevron.right"
        }
    }

    var body: some View {
        let label = kind == .confirm ? UIColor.white : NativeKeyboardPalette.label(dark: colorScheme == .dark)
        ZStack {
            if isEnabled {
                SmoothFace(kind: kind == .confirm ? .prominent : .chip, cornerRadius: nil, isPressed: isPressed, isInBar: true)
                    .padding(1)
                Image(systemName: symbol)
                    .font(.system(size: (size * 0.42).rounded(), weight: .semibold))
                    .foregroundStyle(Color(uiColor: label))
            }
        }
        .frame(width: size, height: size)
        .accessibilityElement(children: .ignore)
    }
}

/// `InkTickBox` in the clean and glass looks.
struct SmoothTickBox: View {
    let isOn: Bool
    let size: CGFloat

    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        ZStack {
            if isOn {
                Circle().fill(Color(uiColor: KeyColorSet.color(KeyColorPalette.actionBlue)))
                Image(systemName: "checkmark").font(.system(size: size * 0.55, weight: .bold)).foregroundStyle(.white)
            } else {
                Circle().inset(by: 0.6)
                    .stroke(NativeKeyboardPalette.label(dark: colorScheme == .dark).swiftUI.opacity(0.6), lineWidth: 1.2)
            }
        }
        .frame(width: size, height: size)
        .accessibilityHidden(true)
    }
}

private extension UIColor {
    var swiftUI: Color { Color(uiColor: self) }
}

// MARK: - Glyphs that call sites draw themselves

/// The bar's fixed glyphs, drawn by hand or as an SF Symbol by the look. Always an `Image`: a `Shape` as a control's only
/// label makes XCUITest report the control in the extension's coordinates.
struct KeyboardBarGlyph: View {
    enum Kind { case mic, more, dismiss }
    let kind: Kind

    @Environment(\.keyboardLook) private var look

    var body: some View {
        if look.isDrawn {
            Image(uiImage: drawing).renderingMode(.template)
        } else {
            switch kind {
            case .mic: Image(systemName: "mic").font(.system(size: 18, weight: .regular))
            case .more: Image(systemName: "ellipsis").font(.system(size: 18, weight: .semibold))
            case .dismiss: Image(systemName: "xmark").font(.system(size: 11, weight: .semibold))
            }
        }
    }

    private var drawing: UIImage {
        switch kind {
        case .mic: return InkIcon.micImage(lineWidth: 1.25)
        case .more: return InkIcon.dotsImage()
        case .dismiss: return InkIcon.crossImage()
        }
    }
}

/// A shape drawn with the pen, or its clean stand-in, stroked in the current foreground.
struct KeyboardStroke<Drawn: Shape, Clean: Shape>: View {
    let drawn: Drawn
    let clean: Clean
    let lineWidth: CGFloat

    @Environment(\.keyboardLook) private var look

    var body: some View {
        let style = StrokeStyle(lineWidth: lineWidth, lineCap: .round, lineJoin: .round)
        if look.isDrawn { drawn.stroke(style: style) } else { clean.stroke(style: style) }
    }
}

/// Straight lines through points of the unit square: ✕ and › without the pen's bow.
struct SmoothLines: Shape {
    let lines: [[CGPoint]]

    static let cross = SmoothLines(lines: [[CGPoint(x: 0, y: 0), CGPoint(x: 1, y: 1)], [CGPoint(x: 1, y: 0), CGPoint(x: 0, y: 1)]])
    static let chevron = SmoothLines(lines: [[CGPoint(x: 0, y: 0), CGPoint(x: 1, y: 0.5), CGPoint(x: 0, y: 1)]])
    /// Through the middle, edge to edge.
    static let middle = SmoothLines(lines: [[CGPoint(x: 0, y: 0.5), CGPoint(x: 1, y: 0.5)]])

    func path(in rect: CGRect) -> Path {
        var path = Path()
        for line in lines {
            path.addLines(line.map { CGPoint(x: rect.minX + $0.x * rect.width, y: rect.minY + $0.y * rect.height) })
        }
        return path
    }
}
