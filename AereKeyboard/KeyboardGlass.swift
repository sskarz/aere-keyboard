import os
import SwiftUI
import UIKit

// The Liquid Glass look's glass, drawn once per tone and radius as a small stretchable (nine-part) image: a translucent
// face, a bright upper rim, a faint lower inner edge and a soft shadow. Every key of a radius shares one image, so
// a whole keyboard costs one or two textures and no backing store per key. Nothing here blurs, animates or samples what
// is behind it: the system's own platter under the keyboard is already real glass (and glass on glass looks muddy).
//
// The images are made when something in the glass look is first drawn, never for the other looks, and are given back at
// a memory warning and when the keyboard goes away (`KeyboardLookCaches`).

/// What a glass face says.
enum GlassTone: Int, CaseIterable {
    /// Keys, chips, cards, round buttons.
    case clear
    case pressed
    /// Turned on: the clear face with a blue edge and tint.
    case selected
    /// The main action (the action return key, ✓, "Insert").
    case action
    case actionPressed
}

/// Everything a glass image depends on.
struct GlassSpec: Hashable {
    let tone: GlassTone
    let dark: Bool
    /// Half points.
    private let radiusSteps: Int
    /// Continuous corners, like the keys'; false: a capsule's or circle's arcs.
    let continuous: Bool
    let scale: Int
    /// Reduce Transparency: a solid face.
    let solid: Bool
    let highContrast: Bool

    var radius: CGFloat { CGFloat(radiusSteps) / 2 }

    init(tone: GlassTone, dark: Bool, radius: CGFloat, continuous: Bool = true, scale: CGFloat,
         solid: Bool, highContrast: Bool) {
        self.tone = tone
        self.dark = dark
        radiusSteps = max(2, Int((radius * 2).rounded(.down)))
        self.continuous = continuous
        self.scale = max(1, Int(scale.rounded()))
        self.solid = solid
        self.highContrast = highContrast
    }

    /// Room around the face for its shadow.
    static let margin: CGFloat = 3

    /// The part of each edge that doesn't stretch, without the margin. A continuous corner reaches 1.53 radii.
    var corner: CGFloat { continuous ? (radius * 1.53).rounded(.up) : radius }
    var cap: CGFloat { corner + Self.margin }
    var side: CGFloat { 2 * cap + 1 }
    var bytes: Int { let pixels = Int((side * CGFloat(scale)).rounded(.up)); return pixels * pixels * 4 }
    /// The stretchable middle in unit coordinates (`CALayer.contentsCenter`).
    var center: CGRect { CGRect(x: cap / side, y: cap / side, width: 1 / side, height: 1 / side) }
}

enum KeyboardGlass {
    /// The system's own glass for the bar's chips and the panels' buttons and tiles (`systemGlassGroup`, iOS 26 and
    /// later); false draws them like the keys, which are always drawn. Off until the extension's memory has been measured
    /// with it (docs/research/keyboard-looks.md).
    static var usesSystemGlass: Bool {
        #if DEBUG
        if let forced = systemGlassOverride { return forced }
        #endif
        return false
    }
    #if DEBUG
    /// For the comparison (`debug.systemGlass` in the App Group, read once per process).
    nonisolated(unsafe) static var systemGlassOverride: Bool? =
        AppGroupConfig.defaults.object(forKey: "debug.systemGlass") as? Bool
    #endif

    /// Room for the system's glass, in the controls or behind a swipe: the memory guard's `low` (16 MB), about 5 for the glass
    /// and 11 for opening the emoji keyboard after it, measured in the simulator.
    static let freeBytesForSystemGlass = 32 * 1_048_576

    /// `os_proc_available_memory()` is 0 where iOS sets no limit (the simulator): that counts as enough.
    static func hasRoomForSystemGlass(freeBytes: Int = Int(os_proc_available_memory())) -> Bool {
        freeBytes <= 0 || freeBytes >= freeBytesForSystemGlass
    }

    // MARK: Colours

    /// The face's white over whatever is behind it. `KeyColorPalette.glass.face` is this over the system's platter.
    static func faceAlpha(_ tone: GlassTone, dark: Bool) -> CGFloat {
        switch tone {
        case .clear, .selected: return dark ? 0.15 : 0.52
        case .pressed: return dark ? 0.21 : 0.86
        case .action, .actionPressed: return 1
        }
    }

    static func faceColor(_ spec: GlassSpec) -> UIColor {
        let colors = KeyColorPalette.glass.colors(dark: spec.dark)
        switch spec.tone {
        case .action: return colors.actionFillColor.withAlphaComponent(spec.solid ? 1 : 0.94)
        case .actionPressed: return UIColor.black.keyboardBlend(0.2, over: colors.actionFillColor)
        case .clear, .selected:
            return spec.solid ? colors.faceColor : UIColor(white: 1, alpha: faceAlpha(spec.tone, dark: spec.dark))
        case .pressed:
            return spec.solid ? colors.pressedColor : UIColor(white: 1, alpha: faceAlpha(.pressed, dark: spec.dark))
        }
    }

    /// The rim alone, for the emoji panel's pills, which already have a translucent face. Nothing in the other looks.
    static func edge(_ layer: CALayer, traits: UITraitCollection) {
        let isGlass = traits.keyboardLook.chrome == .glass
        guard isGlass || layer.borderWidth != 0 else { return }
        layer.borderWidth = isGlass ? 0.75 : 0
        layer.borderColor = isGlass ? UIColor(white: 1, alpha: traits.userInterfaceStyle == .dark ? 0.3 : 0.9).cgColor : nil
    }

    // MARK: Cache

    /// About a dozen images; a keyboard at rest shows one to three.
    static let byteLimit = 640 * 1024
    nonisolated(unsafe) private static var images: [GlassSpec: UIImage] = [:]
    nonisolated(unsafe) private static var usedBytes = 0
    private static let lock = NSLock()

    static var cachedBytes: Int { lock.lock(); defer { lock.unlock() }; return usedBytes }
    static var cachedCount: Int { lock.lock(); defer { lock.unlock() }; return images.count }

    static func removeAll() {
        lock.lock(); defer { lock.unlock() }
        images.removeAll()
        usedBytes = 0
    }

    static func image(_ spec: GlassSpec) -> UIImage {
        lock.lock()
        if let image = images[spec] { lock.unlock(); return image }
        lock.unlock()
        let image = draw(spec)
        lock.lock()
        if images[spec] == nil {
            if usedBytes + spec.bytes > byteLimit { images.removeAll(); usedBytes = 0 }
            images[spec] = image
            usedBytes += spec.bytes
        }
        lock.unlock()
        return image
    }

    private static func draw(_ spec: GlassSpec) -> UIImage {
        let format = UIGraphicsImageRendererFormat()
        format.scale = CGFloat(spec.scale)
        format.opaque = false
        format.preferredRange = .standard // four bytes a pixel, not eight
        let size = CGSize(width: spec.side, height: spec.side)
        let face = CGRect(origin: .zero, size: size).insetBy(dx: GlassSpec.margin, dy: GlassSpec.margin)
        func outline(inset: CGFloat) -> CGPath {
            let rect = face.insetBy(dx: inset, dy: inset), r = max(0.5, spec.radius - inset)
            return spec.continuous ? UIBezierPath(roundedRect: rect, cornerRadius: r).cgPath
                : CGPath(roundedRect: rect, cornerWidth: min(r, rect.width / 2), cornerHeight: min(r, rect.height / 2), transform: nil)
        }
        let dark = spec.dark
        return UIGraphicsImageRenderer(size: size, format: format).image { context in
            let cg = context.cgContext
            let shape = outline(inset: 0)
            // The shadow, only outside the face (it would show through it).
            cg.saveGState()
            cg.addRect(CGRect(origin: .zero, size: size))
            cg.addPath(shape)
            cg.clip(using: .evenOdd)
            cg.setShadow(offset: CGSize(width: 0, height: 0.75), blur: 2,
                         color: UIColor.black.withAlphaComponent(dark ? 0.45 : 0.24).cgColor)
            cg.setFillColor(UIColor.black.cgColor)
            cg.addPath(shape)
            cg.fillPath()
            cg.restoreGState()

            cg.saveGState()
            cg.addPath(shape)
            cg.clip()
            cg.setFillColor(faceColor(spec).cgColor)
            cg.fill(face)
            if spec.tone == .selected {
                cg.setFillColor(KeyColorPalette.glass.colors(dark: dark).selectedFillColor.withAlphaComponent(0.2).cgColor)
                cg.fill(face)
            }
            if !spec.solid {
                // Light falls on the top; the bottom edge is a little darker inside. Flat in the middle, which stretches.
                let blue = spec.tone == .action || spec.tone == .actionPressed
                shade(cg, from: face.minY, to: face.minY + spec.corner, x: face.midX, .white, dark ? 0.1 : (blue ? 0.16 : 0.3))
                shade(cg, from: face.maxY, to: face.maxY - spec.corner * 0.6, x: face.midX, .black, dark ? 0.1 : 0.05)
            }
            cg.restoreGState()

            if spec.highContrast {
                stroke(cg, outline(inset: 0.5), width: 1, NativeKeyboardPalette.label(dark: dark).withAlphaComponent(0.75))
            } else if spec.tone == .selected {
                stroke(cg, outline(inset: 0.75), width: 1.5, KeyColorPalette.glass.colors(dark: dark).selectedFillColor)
            } else {
                // The rim: bright along the top, fading down the sides, a glint along the bottom.
                let width: CGFloat = 0.75
                cg.saveGState()
                cg.addPath(outline(inset: width / 2).copy(strokingWithWidth: width, lineCap: .butt, lineJoin: .round, miterLimit: 10))
                cg.clip()
                let top: CGFloat = dark ? 0.55 : 1, middle: CGFloat = dark ? 0.12 : 0.45, bottom: CGFloat = dark ? 0.26 : 0.8
                let colors = [top, middle, middle, bottom].map { UIColor(white: 1, alpha: $0).cgColor }
                let reach = spec.corner / face.height
                if let gradient = CGGradient(colorsSpace: CGColorSpace(name: CGColorSpace.sRGB), colors: colors as CFArray,
                                             locations: [0, reach, 1 - reach, 1]) {
                    cg.drawLinearGradient(gradient, start: CGPoint(x: face.midX, y: face.minY),
                                          end: CGPoint(x: face.midX, y: face.maxY), options: [])
                }
                cg.restoreGState()
            }
        }
    }

    private static func shade(_ cg: CGContext, from: CGFloat, to: CGFloat, x: CGFloat, _ color: UIColor, _ alpha: CGFloat) {
        let colors = [color.withAlphaComponent(alpha).cgColor, color.withAlphaComponent(0).cgColor]
        guard let gradient = CGGradient(colorsSpace: CGColorSpace(name: CGColorSpace.sRGB), colors: colors as CFArray,
                                        locations: [0, 1]) else { return }
        cg.drawLinearGradient(gradient, start: CGPoint(x: x, y: from), end: CGPoint(x: x, y: to), options: [])
    }

    private static func stroke(_ cg: CGContext, _ path: CGPath, width: CGFloat, _ color: UIColor) {
        cg.addPath(path)
        cg.setLineWidth(width)
        cg.setStrokeColor(color.cgColor)
        cg.strokePath()
    }
}

/// One glass face in UIKit: a layer that stretches the shared image over `bounds` (the shadow reaches a little outside).
final class GlassLayer: CALayer {
    private var spec: GlassSpec?

    override init() { super.init() }
    override init(layer: Any) { super.init(layer: layer) }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func action(forKey event: String) -> CAAction? { nil } // a press shows at once

    func show(_ new: GlassSpec) {
        guard new != spec else { return }
        spec = new
        contents = KeyboardGlass.image(new).cgImage
        contentsScale = CGFloat(new.scale)
        contentsCenter = new.center
    }

    func layout(over bounds: CGRect) {
        frame = bounds.insetBy(dx: -GlassSpec.margin, dy: -GlassSpec.margin)
    }
}

/// The same in SwiftUI, filling the frame it is given.
struct GlassFace: View {
    let tone: GlassTone
    /// nil: a capsule or circle.
    let cornerRadius: CGFloat?

    @Environment(\.isInSystemGlassGroup) private var isInSystemGlassGroup
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.displayScale) private var displayScale
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    var body: some View {
        if #available(iOS 26.0, *), isInSystemGlassGroup {
            systemFace
        } else {
            GeometryReader { geo in
                // Half a point less than a full capsule leaves the stretchable middle its point.
                let half = min(geo.size.width, geo.size.height) / 2 - 0.5
                let spec = GlassSpec(tone: tone, dark: colorScheme == .dark, radius: min(cornerRadius ?? half, half),
                                     continuous: cornerRadius != nil && (cornerRadius ?? 0) * 1.53 < half, scale: displayScale,
                                     solid: reduceTransparency, highContrast: contrast == .increased)
                Image(uiImage: KeyboardGlass.image(spec))
                    .resizable(capInsets: EdgeInsets(top: spec.cap, leading: spec.cap, bottom: spec.cap, trailing: spec.cap),
                               resizingMode: .stretch)
                    .padding(-GlassSpec.margin)
            }
        }
    }
}

@available(iOS 26.0, *)
private extension GlassFace {
    /// The system's glass, saying the same as the drawn face: turned on has a blue edge, the main action is blue.
    var systemFace: some View {
        let colors = KeyColorPalette.glass.colors(dark: colorScheme == .dark)
        let blue = colors.actionFillColor
        let tint: UIColor?
        switch tone {
        case .clear: tint = nil
        case .pressed: tint = UIColor(white: 1, alpha: colorScheme == .dark ? 0.21 : 0.6)
        case .selected: tint = colors.selectedFillColor.withAlphaComponent(0.2)
        case .action: tint = blue
        case .actionPressed: tint = UIColor.black.keyboardBlend(0.2, over: blue)
        }
        let shape = SmoothShape(cornerRadius: cornerRadius)
        let glass = tint.map { Glass.regular.tint(Color(uiColor: $0)) } ?? .regular
        return Color.clear
            .glassEffect(glass, in: shape)
            .overlay {
                if contrast == .increased {
                    shape.stroke(Color(uiColor: NativeKeyboardPalette.label(dark: colorScheme == .dark)).opacity(0.75), lineWidth: 1).padding(0.5)
                } else if tone == .selected {
                    shape.stroke(Color(uiColor: colors.selectedFillColor), lineWidth: 1.5).padding(0.75)
                }
            }
    }
}

extension EnvironmentValues {
    /// The faces in here are the system's glass (`systemGlassGroup`).
    @Entry var isInSystemGlassGroup = false
}

extension View {
    /// Around controls that are seen together: in Liquid Glass their faces may be the system's glass, all in one container,
    /// where `KeyboardGlass.usesSystemGlass` says so. Otherwise it changes nothing.
    func systemGlassGroup() -> some View { modifier(SystemGlassGroup()) }
}

private struct SystemGlassGroup: ViewModifier {
    @Environment(\.keyboardLook) private var look
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    /// Settled when the controls first show, so that they don't change under the finger.
    @State private var hasRoom = KeyboardGlass.hasRoomForSystemGlass()

    @ViewBuilder func body(content: Content) -> some View {
        if #available(iOS 26.0, *), KeyboardGlass.usesSystemGlass, look.chrome == .glass, hasRoom, !reduceTransparency {
            // No spacing: neighbours don't run into each other.
            GlassEffectContainer(spacing: 0) { content }
                .environment(\.isInSystemGlassGroup, true)
        } else {
            content
        }
    }
}

/// A smooth rounded rectangle; nil radius: a capsule or circle.
struct SmoothShape: Shape {
    var cornerRadius: CGFloat?

    func path(in rect: CGRect) -> Path {
        guard let cornerRadius else { return Path(roundedRect: rect, cornerRadius: min(rect.width, rect.height) / 2) }
        return Path(roundedRect: rect, cornerRadius: min(cornerRadius, min(rect.width, rect.height) / 2), style: .continuous)
    }
}

extension UIColor {
    /// This colour at `amount` over an opaque one.
    func keyboardBlend(_ amount: CGFloat, over base: UIColor) -> UIColor {
        var a = (r: CGFloat(0), g: CGFloat(0), b: CGFloat(0), a: CGFloat(0)), b = a
        getRed(&a.r, green: &a.g, blue: &a.b, alpha: &a.a)
        base.getRed(&b.r, green: &b.g, blue: &b.b, alpha: &b.a)
        return UIColor(red: a.r * amount + b.r * (1 - amount), green: a.g * amount + b.g * (1 - amount),
                       blue: a.b * amount + b.b * (1 - amount), alpha: b.a)
    }
}

// MARK: - Caches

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
