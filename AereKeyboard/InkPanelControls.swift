import SwiftUI
import UIKit

// Aere's own controls in the keyboard, drawn by hand like the dictation bar's (InkBarControls.swift) and the app's
// Learn Aere screens: the ••• menu and its panels, the bar's chips and notices, the mic and ••• glyphs, and the
// UIKit editing-panel keys and one-handed rail. Same pen (`InkPen.roughRect`), same colours (`InkBarColors`: ink is
// the keys' label colour, faces the key face colour, so everything reads on the grey platter in light and dark).
//
// Cost: every rough outline is built once per size and seed (`InkPathCache`), the checker shadow is one tiled 2×2
// image (`InkCheckerPaint`), and nothing animates: a press shows at once (a pushed face and an ink wash), so there
// is no frame-clock work to stall in the extension.
//
// All of it is the `.drawn` chrome (Shared/KeyboardLook.swift): in the clean and glass looks the same views and layers draw
// their smooth counterparts (SmoothControls.swift) instead, in the same frames.

// MARK: - Path cache

/// The pen's rough rounded rects, built once per (size, radius, seed, pen) and reused: SwiftUI asks a `Shape` for its
/// path on every render, and the editing panel's keys re-layout often. Paths are built at the origin and moved.
enum InkPathCache {
    struct Key: Hashable {
        let width: Int, height: Int, radius: Int, wobble: Int, overshoot: Int, lap: Int
        let seed: Int
        let outline: Bool
    }

    /// Plenty for every control on screen at once (the menu, a panel, the bar); past it the cache starts over. A count, not
    /// bytes: the entries are short vector paths, not images.
    static let limit = 512

    nonisolated(unsafe) private static var paths: [Key: CGPath] = [:]
    private static let lock = NSLock()

    static var count: Int {
        lock.lock(); defer { lock.unlock() }
        return paths.count
    }

    static func removeAll() {
        lock.lock(); defer { lock.unlock() }
        paths.removeAll()
        shadows.removeAll()
        icons.removeAll()
    }

    nonisolated(unsafe) private static var icons: [String: CGPath] = [:]

    /// A hand-drawn icon (`InkIcon`), built once per name and size.
    static func icon(_ name: String, size: CGFloat, build: () -> CGPath) -> CGPath {
        let k = "\(name)@\(q(size))"
        lock.lock()
        if let path = icons[k] { lock.unlock(); return path }
        lock.unlock()
        let path = build()
        lock.lock()
        if icons.count >= limit { icons.removeAll(keepingCapacity: true) }
        icons[k] = path
        lock.unlock()
        return path
    }

    static var iconCount: Int {
        lock.lock(); defer { lock.unlock() }
        return icons.count
    }

    /// Eighths of a point: sizes that differ by less draw the same outline.
    private static func q(_ v: CGFloat) -> Int { Int((v * 8).rounded()) }

    static func key(size: CGSize, radius: CGFloat, seed: Int, wobble: CGFloat, outline: Bool,
                    overshoot: CGFloat, lapScale: CGFloat) -> Key {
        Key(width: q(size.width), height: q(size.height), radius: q(radius), wobble: q(wobble),
            overshoot: q(overshoot), lap: q(lapScale), seed: seed, outline: outline)
    }

    /// `InkPen.roughRect` for a rect at the origin.
    static func roughRect(size: CGSize, radius: CGFloat, seed: Int, wobble: CGFloat = 0.7, outline: Bool,
                          overshoot: CGFloat = 1.5, lapScale: CGFloat = 1) -> CGPath {
        let k = key(size: size, radius: radius, seed: seed, wobble: wobble, outline: outline,
                    overshoot: overshoot, lapScale: lapScale)
        lock.lock()
        if let path = paths[k] { lock.unlock(); return path }
        lock.unlock()
        let path = InkPen.roughRect(CGRect(origin: .zero, size: size), radius: radius, seed: seed, wobble: wobble,
                                    outline: outline, overshoot: overshoot, lapScale: lapScale)
        lock.lock()
        if paths.count >= limit { paths.removeAll(keepingCapacity: true) }
        paths[k] = path
        lock.unlock()
        return path
    }

    nonisolated(unsafe) private static var shadows: [Key: CGPath] = [:]

    /// The hatched shadow's visible part: the face's fill moved down-right by `offset`, minus the face itself (faces
    /// are translucent on the platter, in dark mode and for grey keys, so a whole shadow would show through them).
    static func shadowCrescent(size: CGSize, radius: CGFloat, seed: Int, offset: CGFloat, wobble: CGFloat = 0.55) -> CGPath {
        let k = key(size: size, radius: radius, seed: seed, wobble: wobble, outline: false, overshoot: offset, lapScale: -1)
        lock.lock()
        if let path = shadows[k] { lock.unlock(); return path }
        lock.unlock()
        let face = roughRect(size: size, radius: radius, seed: seed, wobble: wobble, outline: false)
        var move = CGAffineTransform(translationX: offset, y: offset)
        let moved = face.copy(using: &move) ?? face
        let crescent = moved.subtracting(face)
        lock.lock()
        if shadows.count >= limit { shadows.removeAll(keepingCapacity: true) }
        shadows[k] = crescent
        lock.unlock()
        return crescent
    }

    /// The same, placed in `rect`.
    static func roughRect(in rect: CGRect, radius: CGFloat, seed: Int, wobble: CGFloat = 0.7, outline: Bool,
                          overshoot: CGFloat = 1.5, lapScale: CGFloat = 1) -> CGPath {
        let path = roughRect(size: rect.size, radius: radius, seed: seed, wobble: wobble, outline: outline,
                             overshoot: overshoot, lapScale: lapScale)
        guard rect.origin != .zero else { return path }
        var move = CGAffineTransform(translationX: rect.minX, y: rect.minY)
        return path.copy(using: &move) ?? path
    }
}

// MARK: - Checker shadow

/// The hatched shadow as a tiled 2×2-cell image (one cell = 1 pt), the app's `ScribbleTexture.checker`: one small
/// image per colour and scale instead of a path with a rect per cell.
enum InkCheckerPaint {
    nonisolated(unsafe) private static var images: [String: UIImage] = [:]
    private static let lock = NSLock()

    static func image(dark: Bool, alpha: CGFloat, scale: CGFloat) -> UIImage {
        let key = "\(dark)-\(Int(alpha * 100))-\(scale)"
        lock.lock()
        if let image = images[key] { lock.unlock(); return image }
        lock.unlock()
        let format = UIGraphicsImageRendererFormat()
        format.scale = max(1, scale)
        format.opaque = false
        let image = UIGraphicsImageRenderer(size: CGSize(width: 2, height: 2), format: format).image { ctx in
            (dark ? UIColor.white : UIColor.black).withAlphaComponent(alpha).setFill()
            ctx.fill(CGRect(x: 0, y: 0, width: 1, height: 1))
            ctx.fill(CGRect(x: 1, y: 1, width: 1, height: 1))
        }
        lock.lock()
        images[key] = image
        lock.unlock()
        return image
    }

    /// How dark the hatching is: lighter than the app's on paper, since the platter is already grey.
    static func alpha(dark: Bool) -> CGFloat { dark ? 0.42 : 0.5 }

    static func paint(dark: Bool, scale: CGFloat) -> ImagePaint {
        ImagePaint(image: Image(uiImage: image(dark: dark, alpha: alpha(dark: dark), scale: scale)), scale: 1)
    }
}

// MARK: - Shapes

/// `InkRoughShape` through the path cache (the shape every hand-drawn face and outline uses).
struct InkCachedRoughShape: Shape {
    var seed: Int
    /// nil: a capsule / circle.
    var cornerRadius: CGFloat?
    var wobble: CGFloat = 0.55
    var outline: Bool
    /// The closing stroke's drift and run past its start: small controls use a light hand.
    var overshoot: CGFloat = 1.1
    var lapScale: CGFloat = 0.7

    func path(in rect: CGRect) -> Path {
        let r = cornerRadius ?? min(rect.width, rect.height) / 2
        return Path(InkPathCache.roughRect(in: rect, radius: r, seed: seed, wobble: wobble, outline: outline,
                                           overshoot: overshoot, lapScale: lapScale))
    }
}

/// The bar's mic: a thin hand-drawn capsule in its holder, on a short stem and foot. Drawn with a light pen and no
/// ring, so it is quieter than the suggestion words beside it.
struct InkMicGlyph: Shape {
    var seed: Int = 71

    func path(in rect: CGRect) -> Path {
        let w = rect.width, h = rect.height
        let j = { (salt: Int) in CGFloat(InkNoise.hash(salt, seed)) * w * 0.025 }
        var p = Path()
        // The capsule: one pen loop that overshoots a little where it closes.
        let body = CGRect(x: rect.minX + w * 0.27, y: rect.minY, width: w * 0.46, height: h * 0.6)
        p.addPath(Path(InkPathCache.roughRect(in: body, radius: body.width / 2, seed: seed, wobble: 0.28, outline: true,
                                              overshoot: 0.5, lapScale: 0.45)))
        // The holder: a U under the capsule's lower half.
        let left = CGPoint(x: rect.minX + w * 0.04 + j(1), y: rect.minY + h * 0.4 + j(2))
        let bottom = CGPoint(x: rect.midX + j(3), y: rect.minY + h * 0.81)
        let right = CGPoint(x: rect.maxX - w * 0.04 + j(4), y: rect.minY + h * 0.38 + j(5))
        p.move(to: left)
        p.addQuadCurve(to: bottom, control: CGPoint(x: rect.minX + w * 0.05 + j(6), y: rect.minY + h * 0.8))
        p.addQuadCurve(to: right, control: CGPoint(x: rect.maxX - w * 0.03 + j(7), y: rect.minY + h * 0.81))
        // Stem and foot.
        inkStroke(&p, from: bottom, to: CGPoint(x: rect.midX + j(8), y: rect.maxY), seed: seed &+ 3, bow: 0.15, wobble: 0.12)
        inkStroke(&p, from: CGPoint(x: rect.minX + w * 0.26, y: rect.maxY + j(9) * 0.5),
                  to: CGPoint(x: rect.maxX - w * 0.24, y: rect.maxY), seed: seed &+ 5, bow: 0.2, wobble: 0.15)
        return p
    }
}

/// "•••" as three small ink blots, a little uneven.
struct InkDots: Shape {
    var seed: Int = 83
    var dot: CGFloat = 3.6

    func path(in rect: CGRect) -> Path {
        var p = Path()
        let gap = (rect.width - 3 * dot) / 2
        for i in 0..<3 {
            let jy = CGFloat(InkNoise.hash(i, seed)) * 0.5
            let size = dot * (1 + CGFloat(InkNoise.hash(i + 7, seed)) * 0.08)
            let r = CGRect(x: rect.minX + CGFloat(i) * (dot + gap), y: rect.midY - size / 2 + jy, width: size, height: size)
            p.addPath(Path(InkPathCache.roughRect(in: r, radius: size / 2, seed: seed &+ i, wobble: 0.18, outline: false)))
        }
        return p
    }
}

/// A short hand-drawn line under a word (the action in a notice: "Undo", "Restore").
struct InkUnderline: Shape {
    var seed: Int = 5
    func path(in rect: CGRect) -> Path {
        var p = Path()
        inkStroke(&p, from: CGPoint(x: rect.minX, y: rect.midY + 0.4), to: CGPoint(x: rect.maxX, y: rect.midY - 0.3),
                  seed: seed, bow: 0.6, wobble: 0.35)
        return p
    }
}

/// A scribbled-through line across words about to be deleted: there and back, slightly off each time.
struct InkStrike: Shape {
    var seed: Int = 13
    func path(in rect: CGRect) -> Path {
        var p = Path()
        inkStroke(&p, from: CGPoint(x: rect.minX - 1, y: rect.midY + 0.8), to: CGPoint(x: rect.maxX + 1, y: rect.midY - 0.6),
                  seed: seed, bow: 0.8, wobble: 0.5)
        inkStroke(&p, from: CGPoint(x: rect.maxX + 0.5, y: rect.midY + 1.6), to: CGPoint(x: rect.minX + 1, y: rect.midY + 0.2),
                  seed: seed &+ 1, bow: -0.7, wobble: 0.5)
        return p
    }
}

// MARK: - Faces

/// How an Aere control's face is drawn.
enum InkFaceKind: Equatable {
    /// A key-like card: key face, ink outline (the ••• tiles, clip rows, panel buttons).
    case card
    /// Turned on / chosen: the card scribbled in red, red outline (Split, 1–0 Row on, the chosen writing tool).
    case selected
    /// The one main action: an ink face with the label in the platter's colour ("Use this", "Insert").
    case prominent
    /// Quiet: a faint outline on the platter, no face (pager arrows, pin, delete).
    case quiet
    /// The bar's chips and notices: a light face and a faint outline, no louder than the words beside them.
    case chip
}

/// The colours of a face, worked out once from `InkBarColors` (kept apart so tests can read them).
struct InkFaceStyle {
    let face: Color
    let outline: Color
    let label: Color
    /// The ink wash scribbled over a pressed face (the red scribble on a selected one).
    let wash: Color
    let lineWidth: CGFloat
    let hatched: Bool

    init(_ kind: InkFaceKind, colors: InkBarColors, dark: Bool, highContrast: Bool = false) {
        switch kind {
        case .card:
            face = colors.card
            outline = highContrast ? colors.ink : colors.ink.opacity(dark ? 0.7 : 0.75)
            label = colors.ink
            wash = colors.ink.opacity(dark ? 0.2 : 0.13)
            lineWidth = 1.25
            hatched = false
        case .selected:
            face = colors.card
            outline = colors.accent
            label = colors.ink
            wash = colors.accent.opacity(dark ? 0.38 : 0.26)
            lineWidth = 1.6
            hatched = true
        case .prominent:
            face = colors.ink
            outline = colors.ink
            label = colors.onInk
            wash = colors.accent
            lineWidth = 1.4
            hatched = false
        case .quiet:
            face = Color.clear
            outline = highContrast ? colors.ink : colors.faint
            label = colors.ink
            wash = colors.ink.opacity(dark ? 0.2 : 0.13)
            lineWidth = 1.1
            hatched = false
        case .chip:
            face = dark ? Color.white.opacity(0.1) : Color.black.opacity(0.05)
            outline = highContrast ? colors.ink : colors.faint
            label = colors.ink
            wash = colors.ink.opacity(dark ? 0.2 : 0.13)
            lineWidth = 1
            hatched = false
        }
    }
}

/// A hand-drawn face behind a control: fill, the red scribble when selected, the ink wash when pressed, the outline.
/// Fills exactly the frame it's given (so hit areas and layout don't change).
struct InkFace: View {
    var kind: InkFaceKind
    var seed: Int
    /// nil: a capsule.
    var cornerRadius: CGFloat? = 10
    var isPressed = false

    @Environment(\.keyboardLook) private var look
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.legibilityWeight) private var legibilityWeight
    @Environment(\.colorSchemeContrast) private var contrast

    var body: some View {
        if look.isDrawn {
            drawnBody
        } else {
            SmoothFace(kind: kind, cornerRadius: cornerRadius, isPressed: isPressed, isInBar: kind == .chip)
        }
    }

    private var drawnBody: some View {
        let dark = colorScheme == .dark
        let style = InkFaceStyle(kind, colors: InkBarColors(dark: dark), dark: dark, highContrast: contrast == .increased)
        let pen = InkPenWidth(boldText: legibilityWeight == .bold, highContrast: contrast == .increased)
        let fill = InkCachedRoughShape(seed: seed, cornerRadius: cornerRadius, outline: false)
        return ZStack {
            fill.fill(style.face)
            if style.hatched || isPressed {
                InkZigzag(spacing: 6, seed: seed, slant: 0.3)
                    .stroke(style.wash, style: StrokeStyle(lineWidth: 3, lineCap: .round, lineJoin: .round))
                    .clipShape(fill)
            }
            InkCachedRoughShape(seed: seed, cornerRadius: cornerRadius, outline: true)
                .stroke(style.outline, style: StrokeStyle(lineWidth: pen(style.lineWidth), lineCap: .round, lineJoin: .round))
        }
        .accessibilityHidden(true)
    }
}

/// The hatched shadow behind a face, cast down-right (Increase Contrast: solid). The smooth looks have none.
struct InkShadow: View {
    var seed: Int
    var cornerRadius: CGFloat? = 10
    var offset: CGFloat = 2

    @Environment(\.keyboardLook) private var look
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.displayScale) private var displayScale
    @Environment(\.colorSchemeContrast) private var contrast

    var body: some View {
        let dark = colorScheme == .dark
        let shape = InkShadowShape(seed: seed, cornerRadius: cornerRadius, offset: offset)
        Group {
            if !look.isDrawn {
                Color.clear
            } else if contrast == .increased {
                shape.fill(InkBarColors(dark: dark).ink)
            } else {
                shape.fill(InkCheckerPaint.paint(dark: dark, scale: displayScale))
            }
        }
        .accessibilityHidden(true)
    }
}

/// `InkPathCache.shadowCrescent` as a shape: the part of the cast shadow the face doesn't cover.
struct InkShadowShape: Shape {
    var seed: Int
    var cornerRadius: CGFloat?
    var offset: CGFloat

    func path(in rect: CGRect) -> Path {
        let r = cornerRadius ?? min(rect.width, rect.height) / 2
        let crescent = InkPathCache.shadowCrescent(size: rect.size, radius: r, seed: seed, offset: offset)
        return Path(crescent).offsetBy(dx: rect.minX, dy: rect.minY)
    }
}

/// A SwiftUI button drawn by hand: the label on an `InkFace`, pushed onto its hatched shadow while pressed. The
/// label sets its own frame; the face fills it and the shadow is drawn outside layout.
struct InkButtonStyle: ButtonStyle {
    var kind: InkFaceKind = .card
    var seed: Int
    var cornerRadius: CGFloat? = 10
    var shadow = false

    func makeBody(configuration: Configuration) -> some View {
        InkButtonBody(configuration: configuration, kind: kind, seed: seed, cornerRadius: cornerRadius, shadow: shadow)
    }
}

private struct InkButtonBody: View {
    let configuration: ButtonStyleConfiguration
    let kind: InkFaceKind
    let seed: Int
    let cornerRadius: CGFloat?
    let shadow: Bool

    @Environment(\.keyboardLook) private var look
    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        let dark = colorScheme == .dark
        let label = look.isDrawn ? InkFaceStyle(kind, colors: InkBarColors(dark: dark), dark: dark).label
            : Color(uiColor: SmoothFaceStyle(kind, look: look, dark: dark).label)
        let pressed = configuration.isPressed && isEnabled
        let push: CGFloat = pressed && shadow && look.isDrawn ? 1.5 : 0
        configuration.label
            .foregroundStyle(label)
            .background { InkFace(kind: kind, seed: seed, cornerRadius: cornerRadius, isPressed: pressed) }
            .offset(x: push, y: push)
            // Pressed, the face sits on its shadow (which would show through a translucent face).
            .background { if shadow && !pressed { InkShadow(seed: seed, cornerRadius: cornerRadius) } }
            .opacity(isEnabled ? 1 : 0.4)
            .contentShape(Rectangle())
    }
}

/// The face of a bar chip or notice (the subtle hand-drawn capsule), drawn behind it in its frame.
struct InkChipFace: View {
    var seed: Int
    var cornerRadius: CGFloat?

    var body: some View {
        InkFace(kind: .chip, seed: seed, cornerRadius: cornerRadius)
            .padding(0.5)
    }
}

/// A panel's ✕: the dictation tray's hand-drawn close button, in the label's frame.
struct InkCloseButtonStyle: ButtonStyle {
    let colors: InkBarColors
    var size: CGFloat = 28

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .overlay { InkRoundButton(kind: .close, isPressed: configuration.isPressed, size: size, colors: colors) }
            .contentShape(Rectangle())
    }
}

/// A scanned line's tick box: a rough ring; on, an ink face with a hand-drawn tick.
struct InkTickBox: View {
    let isOn: Bool
    var seed: Int
    let colors: InkBarColors
    var size: CGFloat = 17

    @Environment(\.keyboardLook) private var look

    var body: some View {
        if look.isDrawn { drawnBody } else { SmoothTickBox(isOn: isOn, size: size) }
    }

    private var drawnBody: some View {
        ZStack {
            if isOn {
                InkCachedRoughShape(seed: seed, cornerRadius: nil, outline: false).fill(colors.ink)
                InkCheckmark(seed: seed)
                    .stroke(colors.onInk, style: StrokeStyle(lineWidth: 1.6, lineCap: .round, lineJoin: .round))
                    .frame(width: size * 0.44, height: size * 0.36)
            }
            InkCachedRoughShape(seed: seed, cornerRadius: nil, outline: true)
                .stroke(isOn ? colors.ink : colors.secondary, style: StrokeStyle(lineWidth: 1.2, lineCap: .round, lineJoin: .round))
        }
        .frame(width: size, height: size)
        .accessibilityHidden(true)
    }
}

extension View {
    /// A hand-drawn line under the view (a notice's action: "Undo", "Restore"), drawn outside layout.
    func inkUnderlined(_ color: Color, seed: Int = 5) -> some View {
        overlay(alignment: .bottom) {
            KeyboardStroke(drawn: InkUnderline(seed: seed), clean: SmoothLines.middle, lineWidth: 1.2)
                .foregroundStyle(color.opacity(0.8))
                .frame(height: 3)
                .offset(y: 3)
                .accessibilityHidden(true)
        }
    }
}

// MARK: - Icons

/// Aere's own icons, drawn with the pen instead of SF Symbols: the ••• tiles, the panels' buttons, the bar's chips and
/// the editing keys. Keyed by the SF Symbol name each control already names (so the menu entries keep their data);
/// `InkIcon.has(_:)` says whether a name has a drawing, and `InkIconView` falls back to the symbol when it doesn't.
/// Paths are built once per name and size (`InkPathCache.icon`). Stroke them with the label colour.
enum InkIcon {
    /// Every name with a hand drawing (aliases included).
    static let names: Set<String> = [
        "textformat.123", "doc.on.clipboard", "clipboard", "wand.and.stars", "text.viewfinder", "character.cursor.ibeam",
        "keyboard.onehanded.left", "keyboard.onehanded.right", "eyeglasses", "rectangle.split.2x1", "rectangle",
        "clock.arrow.circlepath", "pin", "pin.fill", "trash", "photo", "text.insert", "text.badge.plus",
        "arrow.uturn.backward", "link", "phone", "envelope", "mappin.and.ellipse", "key.fill", "checkmark",
        "checkmark.circle", "arrow.down.right.and.arrow.up.left", "face.smiling", "briefcase", "sparkles",
        "arrow.up.left.and.arrow.down.right", "chevron.left", "chevron.right", "chevron.up", "chevron.down",
        "chevron.left.2", "chevron.right.2", "arrow.left.to.line", "arrow.right.to.line", "delete.left",
    ]

    static func has(_ name: String) -> Bool { names.contains(name) }

    /// A stable seed for a name or label (FNV-1a; `hashValue` changes per launch).
    static func seed(_ text: String) -> Int {
        var h: UInt64 = 0xCBF2_9CE4_8422_2325
        for b in text.utf8 { h = (h ^ UInt64(b)) &* 0x100_0000_01B3 }
        return Int(truncatingIfNeeded: h & 0x7FFF_FFFF)
    }

    /// The ink cross (`InkCross`, 9 pt) of the held dictation's ✕, as a template image.
    static func crossImage() -> UIImage {
        let key = "cross"
        imageLock.lock()
        if let image = images[key] { imageLock.unlock(); return image }
        imageLock.unlock()
        let format = UIGraphicsImageRendererFormat()
        format.scale = 3
        format.opaque = false
        let side: CGFloat = 9, pad: CGFloat = 1.6
        let image = UIGraphicsImageRenderer(size: CGSize(width: side + 2 * pad, height: side + 2 * pad), format: format).image { ctx in
            let cg = ctx.cgContext
            cg.addPath(InkCross(seed: 47).path(in: CGRect(x: pad, y: pad, width: side, height: side)).cgPath)
            cg.setLineWidth(1.6)
            cg.setLineCap(.round)
            cg.setLineJoin(.round)
            cg.setStrokeColor(UIColor.black.cgColor)
            cg.strokePath()
        }.withRenderingMode(.alwaysTemplate)
        imageLock.lock()
        images[key] = image
        imageLock.unlock()
        return image
    }

    nonisolated(unsafe) private static var images: [String: UIImage] = [:]
    private static let imageLock = NSLock()

    static var imageCount: Int { imageLock.lock(); defer { imageLock.unlock() }; return images.count }

    static func removeImages() {
        imageLock.lock(); defer { imageLock.unlock() }
        images.removeAll()
    }

    /// A UIKit control's icon: the drawing (`templateImage`), or the SF Symbol in the clean and glass looks.
    static func image(_ name: String, size: CGFloat, lineWidth: CGFloat, look: KeyboardLook) -> UIImage? {
        if look.isDrawn, let drawing = templateImage(name, size: size, lineWidth: lineWidth) { return drawing }
        return UIImage(systemName: name, withConfiguration: UIImage.SymbolConfiguration(pointSize: size - 1, weight: .regular))
    }

    /// The bar's mic (`InkMicGlyph`, 12 × 18.5 pt) as a template image: an `Image` keeps the bar's "keyboard.dictation"
    /// element exactly as it was with the SF Symbol (UI tests read its frame), and draws no path per render.
    static func micImage(lineWidth: CGFloat) -> UIImage {
        let key = "mic/\(lineWidth)"
        imageLock.lock()
        if let image = images[key] { imageLock.unlock(); return image }
        imageLock.unlock()
        let format = UIGraphicsImageRendererFormat()
        format.scale = 3
        format.opaque = false
        let glyph = CGSize(width: 12, height: 18.5)
        let pad = lineWidth
        let image = UIGraphicsImageRenderer(size: CGSize(width: glyph.width + 2 * pad, height: glyph.height + 2 * pad),
                                            format: format).image { ctx in
            let cg = ctx.cgContext
            cg.addPath(InkMicGlyph().path(in: CGRect(origin: CGPoint(x: pad, y: pad), size: glyph)).cgPath)
            cg.setLineWidth(lineWidth)
            cg.setLineCap(.round)
            cg.setLineJoin(.round)
            cg.setStrokeColor(UIColor.black.cgColor)
            cg.strokePath()
        }.withRenderingMode(.alwaysTemplate)
        imageLock.lock()
        images[key] = image
        imageLock.unlock()
        return image
    }

    /// The ••• button's three ink blots (`InkDots`, 17 × 5 pt) as a filled template image, for the same reason as the
    /// mic: the "keyboard.more" element stays as it was with the SF Symbol (tests find it inside other apps' panes).
    static func dotsImage() -> UIImage {
        let key = "dots"
        imageLock.lock()
        if let image = images[key] { imageLock.unlock(); return image }
        imageLock.unlock()
        let format = UIGraphicsImageRendererFormat()
        format.scale = 3
        format.opaque = false
        let size = CGSize(width: 17, height: 5)
        let image = UIGraphicsImageRenderer(size: CGSize(width: size.width + 2, height: size.height + 2), format: format).image { ctx in
            let cg = ctx.cgContext
            cg.addPath(InkDots().path(in: CGRect(origin: CGPoint(x: 1, y: 1), size: size)).cgPath)
            cg.setFillColor(UIColor.black.cgColor)
            cg.fillPath()
        }.withRenderingMode(.alwaysTemplate)
        imageLock.lock()
        images[key] = image
        imageLock.unlock()
        return image
    }

    /// The icon as a template image for UIKit (tinted by the view's `tintColor`), drawn once per name, size and pen.
    static func templateImage(_ name: String, size: CGFloat, lineWidth: CGFloat) -> UIImage? {
        let key = "\(name)@\(size)/\(lineWidth)"
        imageLock.lock()
        if let image = images[key] { imageLock.unlock(); return image }
        imageLock.unlock()
        guard let path = path(name, size: size) else { return nil }
        let format = UIGraphicsImageRendererFormat()
        format.scale = 3
        format.opaque = false
        let pad = lineWidth
        let image = UIGraphicsImageRenderer(size: CGSize(width: size + 2 * pad, height: size + 2 * pad), format: format).image { ctx in
            let cg = ctx.cgContext
            cg.translateBy(x: pad, y: pad)
            cg.addPath(path)
            cg.setLineWidth(lineWidth)
            cg.setLineCap(.round)
            cg.setLineJoin(.round)
            cg.setStrokeColor(UIColor.black.cgColor)
            cg.strokePath()
        }.withRenderingMode(.alwaysTemplate)
        imageLock.lock()
        images[key] = image
        imageLock.unlock()
        return image
    }

    /// The drawing for `name` in a square of `size` points at the origin (nil: no drawing).
    static func path(_ name: String, size: CGFloat) -> CGPath? {
        guard has(name), size > 2 else { return nil }
        return InkPathCache.icon(name, size: size) {
            var pen = InkIconPen(size: size, seed: seed(name))
            draw(name, &pen)
            return pen.path.cgPath
        }
    }

    // swiftlint:disable:next cyclomatic_complexity function_body_length
    private static func draw(_ name: String, _ d: inout InkIconPen) {
        switch name {
        case "textformat.123":
            // 1 2 3, written by hand.
            d.lines([(0.05, 0.36), (0.17, 0.24), (0.17, 0.78)])
            d.move(0.33, 0.36); d.quad(to: (0.56, 0.38), ctrl: (0.44, 0.14)); d.quad(to: (0.32, 0.77), ctrl: (0.54, 0.56))
            d.addLine(0.6, 0.77)
            d.move(0.68, 0.3); d.quad(to: (0.79, 0.49), ctrl: (0.96, 0.24)); d.quad(to: (0.67, 0.74), ctrl: (0.98, 0.74))
            d.lines([(0.75, 0.49), (0.79, 0.49)])
        case "doc.on.clipboard", "clipboard":
            d.rect(0.2, 0.16, 0.6, 0.76, 0.1)
            d.rect(0.36, 0.08, 0.28, 0.15, 0.06)
            d.lines([(0.33, 0.45), (0.67, 0.45)]); d.lines([(0.33, 0.6), (0.67, 0.6)]); d.lines([(0.33, 0.75), (0.54, 0.75)])
        case "wand.and.stars":
            // A pen writing a line.
            d.lines([(0.3, 0.58), (0.72, 0.16)]); d.lines([(0.4, 0.68), (0.82, 0.26)]); d.lines([(0.72, 0.16), (0.82, 0.26)])
            d.lines([(0.3, 0.58), (0.22, 0.76), (0.4, 0.68)])
            d.move(0.06, 0.9); d.quad(to: (0.4, 0.88), ctrl: (0.2, 0.78)); d.quad(to: (0.94, 0.88), ctrl: (0.66, 0.98))
        case "text.viewfinder":
            d.lines([(0.08, 0.32), (0.08, 0.1), (0.3, 0.1)]); d.lines([(0.7, 0.1), (0.92, 0.1), (0.92, 0.32)])
            d.lines([(0.92, 0.68), (0.92, 0.9), (0.7, 0.9)]); d.lines([(0.3, 0.9), (0.08, 0.9), (0.08, 0.68)])
            d.lines([(0.28, 0.38), (0.72, 0.38)]); d.lines([(0.28, 0.52), (0.72, 0.52)]); d.lines([(0.28, 0.66), (0.56, 0.66)])
        case "character.cursor.ibeam":
            d.lines([(0.08, 0.86), (0.33, 0.14), (0.58, 0.86)]); d.lines([(0.18, 0.6), (0.48, 0.6)])
            d.lines([(0.8, 0.1), (0.8, 0.9)]); d.lines([(0.7, 0.1), (0.9, 0.1)]); d.lines([(0.7, 0.9), (0.9, 0.9)])
        case "keyboard.onehanded.left", "keyboard.onehanded.right":
            let right = name.hasSuffix("right")
            d.rect(0.06, 0.2, 0.88, 0.62, 0.12)
            // The keys (dots and a space bar) pushed to one side.
            let x0 = right ? 0.46 : 0.18
            for row in 0..<2 {
                for col in 0..<4 { d.dot(x0 + Double(col) * 0.12, 0.36 + Double(row) * 0.14) }
            }
            d.lines([(x0 + 0.06, 0.66), (x0 + 0.3, 0.66)])
        case "eyeglasses":
            d.circle(0.27, 0.56, 0.17); d.circle(0.73, 0.56, 0.17)
            d.move(0.43, 0.52); d.quad(to: (0.57, 0.52), ctrl: (0.5, 0.43))
            d.lines([(0.11, 0.52), (0.04, 0.36)]); d.lines([(0.89, 0.52), (0.96, 0.36)])
        case "rectangle.split.2x1":
            d.rect(0.04, 0.24, 0.42, 0.52, 0.1); d.rect(0.54, 0.24, 0.42, 0.52, 0.1)
        case "rectangle":
            d.rect(0.04, 0.24, 0.92, 0.52, 0.1)
            d.lines([(0.2, 0.42), (0.8, 0.42)]); d.lines([(0.28, 0.58), (0.72, 0.58)])
        case "clock.arrow.circlepath":
            d.arc(cx: 0.5, cy: 0.52, r: 0.37, from: -50, sweep: -290)
            let head = d.unitPoint(onCircle: (0.5, 0.52), r: 0.37, degrees: -50)
            d.lines([(head.0 - 0.15, head.1 - 0.04), head, (head.0 - 0.02, head.1 + 0.15)])
            d.lines([(0.5, 0.52), (0.5, 0.32)]); d.lines([(0.5, 0.52), (0.64, 0.6)])
        case "pin", "pin.fill":
            d.circle(0.5, 0.28, 0.18)
            d.lines([(0.3, 0.5), (0.7, 0.5)]); d.lines([(0.5, 0.5), (0.5, 0.94)])
        case "trash":
            d.lines([(0.14, 0.24), (0.86, 0.24)]); d.lines([(0.38, 0.24), (0.4, 0.1), (0.6, 0.1), (0.62, 0.24)])
            d.lines([(0.24, 0.3), (0.3, 0.9), (0.7, 0.9), (0.76, 0.3)])
            d.lines([(0.43, 0.42), (0.44, 0.78)]); d.lines([(0.57, 0.42), (0.56, 0.78)])
        case "photo":
            d.rect(0.06, 0.16, 0.88, 0.68, 0.1)
            d.lines([(0.12, 0.76), (0.36, 0.48), (0.54, 0.68), (0.68, 0.55), (0.88, 0.76)])
            d.circle(0.7, 0.36, 0.07)
        case "text.insert", "text.badge.plus":
            d.lines([(0.1, 0.22), (0.9, 0.22)]); d.lines([(0.46, 0.5), (0.9, 0.5)]); d.lines([(0.1, 0.78), (0.9, 0.78)])
            d.lines([(0.06, 0.5), (0.34, 0.5)]); d.lines([(0.24, 0.39), (0.35, 0.5), (0.24, 0.61)])
        case "arrow.uturn.backward":
            d.move(0.84, 0.86); d.addLine(0.84, 0.6); d.quad(to: (0.56, 0.3), ctrl: (0.84, 0.3)); d.addLine(0.16, 0.3)
            d.lines([(0.32, 0.14), (0.15, 0.3), (0.32, 0.46)])
        case "link":
            d.rotated(-45) { d in
                d.rect(0.02, 0.36, 0.56, 0.28, 0.14); d.rect(0.42, 0.36, 0.56, 0.28, 0.14)
            }
        case "phone":
            d.move(0.22, 0.12); d.addLine(0.38, 0.1); d.addLine(0.46, 0.3); d.addLine(0.36, 0.4)
            d.quad(to: (0.6, 0.64), ctrl: (0.44, 0.56)); d.addLine(0.7, 0.54); d.addLine(0.9, 0.62); d.addLine(0.88, 0.8)
            d.quad(to: (0.22, 0.12), ctrl: (0.04, 0.96))
        case "envelope":
            d.rect(0.06, 0.2, 0.88, 0.6, 0.08)
            d.lines([(0.1, 0.26), (0.5, 0.56), (0.9, 0.26)])
        case "mappin.and.ellipse":
            d.circle(0.5, 0.3, 0.18)
            d.lines([(0.36, 0.42), (0.5, 0.74), (0.64, 0.42)])
            d.rect(0.22, 0.78, 0.56, 0.16, 0.08)
        case "key.fill":
            d.circle(0.27, 0.5, 0.18)
            d.lines([(0.45, 0.5), (0.92, 0.5)]); d.lines([(0.78, 0.5), (0.78, 0.66)]); d.lines([(0.9, 0.5), (0.9, 0.63)])
        case "checkmark":
            d.lines([(0.1, 0.52), (0.38, 0.82), (0.92, 0.16)])
        case "checkmark.circle":
            d.circle(0.5, 0.5, 0.42)
            d.lines([(0.3, 0.52), (0.45, 0.67), (0.72, 0.36)])
        case "arrow.down.right.and.arrow.up.left":
            d.lines([(0.1, 0.1), (0.42, 0.42)]); d.lines([(0.42, 0.2), (0.42, 0.42), (0.2, 0.42)])
            d.lines([(0.9, 0.9), (0.58, 0.58)]); d.lines([(0.58, 0.8), (0.58, 0.58), (0.8, 0.58)])
        case "arrow.up.left.and.arrow.down.right":
            d.lines([(0.42, 0.42), (0.1, 0.1)]); d.lines([(0.1, 0.32), (0.1, 0.1), (0.32, 0.1)])
            d.lines([(0.58, 0.58), (0.9, 0.9)]); d.lines([(0.9, 0.68), (0.9, 0.9), (0.68, 0.9)])
        case "face.smiling":
            d.circle(0.5, 0.5, 0.42)
            d.dot(0.36, 0.4); d.dot(0.64, 0.4)
            d.move(0.32, 0.6); d.quad(to: (0.68, 0.6), ctrl: (0.5, 0.8))
        case "briefcase":
            d.rect(0.08, 0.3, 0.84, 0.56, 0.1)
            d.lines([(0.36, 0.3), (0.37, 0.14), (0.63, 0.14), (0.64, 0.3)]); d.lines([(0.08, 0.54), (0.92, 0.54)])
        case "sparkles":
            d.sparkle(0.4, 0.58, 0.38); d.sparkle(0.82, 0.18, 0.15)
        case "chevron.left": d.lines([(0.64, 0.14), (0.32, 0.5), (0.64, 0.86)])
        case "chevron.right": d.lines([(0.36, 0.14), (0.68, 0.5), (0.36, 0.86)])
        case "chevron.up": d.lines([(0.14, 0.66), (0.5, 0.32), (0.86, 0.66)])
        case "chevron.down": d.lines([(0.14, 0.34), (0.5, 0.68), (0.86, 0.34)])
        case "chevron.left.2":
            d.lines([(0.5, 0.16), (0.2, 0.5), (0.5, 0.84)]); d.lines([(0.82, 0.16), (0.52, 0.5), (0.82, 0.84)])
        case "chevron.right.2":
            d.lines([(0.18, 0.16), (0.48, 0.5), (0.18, 0.84)]); d.lines([(0.5, 0.16), (0.8, 0.5), (0.5, 0.84)])
        case "arrow.left.to.line":
            d.lines([(0.1, 0.14), (0.1, 0.86)]); d.lines([(0.92, 0.5), (0.22, 0.5)]); d.lines([(0.46, 0.24), (0.2, 0.5), (0.46, 0.76)])
        case "arrow.right.to.line":
            d.lines([(0.9, 0.14), (0.9, 0.86)]); d.lines([(0.08, 0.5), (0.78, 0.5)]); d.lines([(0.54, 0.24), (0.8, 0.5), (0.54, 0.76)])
        case "delete.left":
            d.lines([(0.3, 0.2), (0.94, 0.2), (0.94, 0.8), (0.3, 0.8), (0.04, 0.5), (0.3, 0.2)])
            d.lines([(0.48, 0.36), (0.76, 0.64)]); d.lines([(0.76, 0.36), (0.48, 0.64)])
        default:
            break
        }
    }
}

/// Builds an icon in a unit square scaled to `size`, with the pen's wobble (lines bow a little, loops overshoot).
struct InkIconPen {
    let size: CGFloat
    let seed: Int
    var path = Path()
    private var strokes = 0

    init(size: CGFloat, seed: Int) {
        self.size = size
        self.seed = seed
    }

    func point(_ x: Double, _ y: Double) -> CGPoint { CGPoint(x: CGFloat(x) * size, y: CGFloat(y) * size) }

    func unitPoint(onCircle c: (Double, Double), r: Double, degrees: Double) -> (Double, Double) {
        let a = degrees * .pi / 180
        return (c.0 + r * cos(a), c.1 + r * sin(a))
    }

    private var scale: CGFloat { size / 22 }

    /// A wobbly polyline through `points`.
    mutating func lines(_ points: [(Double, Double)]) {
        for i in 1..<points.count {
            strokes += 1
            inkStroke(&path, from: point(points[i - 1].0, points[i - 1].1), to: point(points[i].0, points[i].1),
                      seed: seed &+ strokes, bow: 0.25 * scale, wobble: 0.22 * scale)
        }
    }

    mutating func move(_ x: Double, _ y: Double) { path.move(to: point(x, y)) }
    mutating func addLine(_ x: Double, _ y: Double) { path.addLine(to: point(x, y)) }
    mutating func quad(to p: (Double, Double), ctrl c: (Double, Double)) {
        path.addQuadCurve(to: point(p.0, p.1), control: point(c.0, c.1))
    }

    /// A rough rounded rect (one pen loop that overshoots a little).
    mutating func rect(_ x: Double, _ y: Double, _ w: Double, _ h: Double, _ radius: Double) {
        strokes += 1
        let r = CGRect(origin: point(x, y), size: CGSize(width: CGFloat(w) * size, height: CGFloat(h) * size))
        path.addPath(Path(InkPen.roughRect(r, radius: CGFloat(radius) * size, seed: seed &+ strokes, wobble: 0.3 * scale,
                                           outline: true, overshoot: 0.5 * scale, lapScale: 0.4)))
    }

    mutating func circle(_ cx: Double, _ cy: Double, _ r: Double) {
        rect(cx - r, cy - r, 2 * r, 2 * r, r)
    }

    /// A small filled blot.
    mutating func dot(_ x: Double, _ y: Double) {
        let d = max(1.2, 1.6 * scale)
        let c = point(x, y)
        path.addEllipse(in: CGRect(x: c.x - d / 2, y: c.y - d / 2, width: d, height: d))
    }

    /// An arc of a circle (degrees, clockwise positive in screen space), drawn as short wobbly segments.
    mutating func arc(cx: Double, cy: Double, r: Double, from start: Double, sweep: Double) {
        let n = max(6, Int(abs(sweep) / 20))
        var pts: [(Double, Double)] = []
        for i in 0...n {
            let wobble = InkNoise.wobble(Double(i) * 0.7, seed: seed) * 0.015
            pts.append(unitPoint(onCircle: (cx, cy), r: r + wobble, degrees: start + sweep * Double(i) / Double(n)))
        }
        path.move(to: point(pts[0].0, pts[0].1))
        for p in pts.dropFirst() { path.addLine(to: point(p.0, p.1)) }
    }

    /// A small four-point sparkle centred at (x, y) (Emojify's icon; Fix has its own mark, `AereFixMark`).
    mutating func sparkle(_ x: Double, _ y: Double, _ r: Double) {
        // Four tips, each side bowed in towards the centre.
        let c = point(x, y), rad = CGFloat(r) * size
        let tips = [CGPoint(x: c.x, y: c.y - rad * 1.06), CGPoint(x: c.x + rad * 0.9, y: c.y),
                    CGPoint(x: c.x, y: c.y + rad), CGPoint(x: c.x - rad * 0.9, y: c.y)]
        path.move(to: tips[0])
        for i in 0..<4 {
            let a = tips[i], b = tips[(i + 1) % 4]
            let mid = CGPoint(x: (a.x + b.x) / 2, y: (a.y + b.y) / 2)
            path.addQuadCurve(to: b, control: CGPoint(x: c.x + (mid.x - c.x) * 0.18, y: c.y + (mid.y - c.y) * 0.18))
        }
    }

    /// Draws `body` turned by `degrees` about the centre.
    mutating func rotated(_ degrees: Double, _ body: (inout InkIconPen) -> Void) {
        var inner = InkIconPen(size: size, seed: seed &+ 31)
        body(&inner)
        let c = size / 2
        let t = CGAffineTransform(translationX: c, y: c).rotated(by: CGFloat(degrees * .pi / 180)).translatedBy(x: -c, y: -c)
        path.addPath(inner.path, transform: t)
    }
}

/// An icon as a `Shape` (centred in its frame).
struct InkIconShape: Shape {
    let name: String

    func path(in rect: CGRect) -> Path {
        let side = min(rect.width, rect.height)
        guard let cg = InkIcon.path(name, size: side) else { return Path() }
        return Path(cg).offsetBy(dx: rect.midX - side / 2, dy: rect.midY - side / 2)
    }
}

/// A control's icon: the hand drawing when there is one, else the SF Symbol (same size), in the current foreground.
struct InkIconView: View {
    let systemName: String
    var size: CGFloat = 20
    var lineWidth: CGFloat = 1.5

    @Environment(\.keyboardLook) private var look
    @Environment(\.legibilityWeight) private var legibilityWeight
    @Environment(\.colorSchemeContrast) private var contrast

    var body: some View {
        if !look.isDrawn {
            Image(systemName: systemName)
                .font(.system(size: size * 0.82, weight: .medium))
                .frame(width: size, height: size)
                .accessibilityHidden(InkIcon.has(systemName)) // as the drawing it stands in for
        } else if InkIcon.has(systemName) {
            let pen = InkPenWidth(boldText: legibilityWeight == .bold, highContrast: contrast == .increased)
            InkIconShape(name: systemName)
                .stroke(style: StrokeStyle(lineWidth: pen(lineWidth), lineCap: .round, lineJoin: .round))
                .frame(width: size, height: size)
                .accessibilityHidden(true)
        } else {
            Image(systemName: systemName)
                .font(.system(size: size * 0.82, weight: .regular))
                .frame(width: size, height: size)
        }
    }
}

// MARK: - UIKit

/// The hand-drawn face for a UIKit control (the editing panel's keys, the one-handed rail): hatched shadow, face,
/// red scribble or ink wash, outline, as layers whose paths are rebuilt only when the size changes.
final class InkFaceLayers {
    let shadow = CALayer()
    private let shadowMask = CAShapeLayer()
    let push = CALayer()
    let face = CAShapeLayer()
    let wash = CAShapeLayer()
    private let washMask = CAShapeLayer()
    let outline = CAShapeLayer()

    private var applyLast: (() -> Void)?

    let seed: Int
    var cornerRadius: CGFloat?
    var shadowOffset: CGFloat = 1.5
    var drawsShadow = true
    private(set) var builtSize: CGSize = .zero
    /// How many times the paths were built (tests check that a re-layout at the same size reuses them).
    private(set) var buildCount = 0
    /// Set by `apply`: in the clean and glass looks `smooth` draws the face and no ink path is ever built.
    private(set) var look = KeyboardLook.iPhone
    private(set) var smooth: SmoothFaceLayer?
    private var bounds: CGRect = .zero

    /// How far a pressed control's label moves with its face.
    var pressOffset: CGFloat { look.isDrawn ? shadowOffset : 0 }

    func setEnabled(_ enabled: Bool) {
        push.opacity = enabled ? 1 : 0.5
        shadow.opacity = enabled ? 1 : 0.4
        smooth?.opacity = enabled ? 1 : 0.5
    }

    init(seed: Int, cornerRadius: CGFloat?) {
        self.seed = seed
        self.cornerRadius = cornerRadius
        shadow.mask = shadowMask
        wash.mask = washMask
        wash.fillColor = nil
        wash.lineWidth = 3
        wash.lineCap = .round
        wash.lineJoin = .round
        outline.fillColor = nil
        outline.lineCap = .round
        outline.lineJoin = .round
        push.addSublayer(face)
        push.addSublayer(wash)
        push.addSublayer(outline)
    }

    /// Adds the layers at the bottom of `layer`.
    func install(in layer: CALayer) {
        layer.insertSublayer(push, at: 0)
        layer.insertSublayer(shadow, at: 0)
    }

    func layout(in bounds: CGRect) {
        self.bounds = bounds
        // Before its first layout a view is empty, and an empty rect inset is the null rect: no frame for a layer.
        guard bounds.width > 1.5, bounds.height > 1.5 else { return }
        if let smooth {
            smooth.layout(in: bounds.insetBy(dx: 0.75, dy: 0.75), cornerRadius: cornerRadius)
            applyLast?()
            return
        }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }
        let rect = bounds.insetBy(dx: 0.75, dy: 0.75)
        shadow.frame = rect
        push.frame = rect
        for l in [face, wash, outline] as [CALayer] { l.frame = push.bounds }
        washMask.frame = push.bounds
        shadowMask.frame = shadow.bounds
        guard rect.size != builtSize, rect.width > 2, rect.height > 2 else { return }
        builtSize = rect.size
        buildCount += 1
        let r = cornerRadius ?? min(rect.width, rect.height) / 2
        let fill = InkPathCache.roughRect(size: rect.size, radius: r, seed: seed, wobble: 0.55, outline: false)
        face.path = fill
        washMask.path = fill
        shadowMask.path = InkPathCache.shadowCrescent(size: rect.size, radius: r, seed: seed, offset: shadowOffset)
        outline.path = InkPathCache.roughRect(size: rect.size, radius: r, seed: seed, wobble: 0.55, outline: true,
                                              overshoot: 1.1, lapScale: 0.7)
        wash.path = InkZigzag(spacing: 6, seed: seed, slant: 0.3).path(in: CGRect(origin: .zero, size: rect.size)).cgPath
    }

    /// Colours for `kind` (pressed: the ink wash and the face pushed onto its shadow).
    func apply(_ kind: InkFaceKind, pressed: Bool, dark: Bool, highContrast: Bool, faceColor: UIColor? = nil,
               scale: CGFloat, look: KeyboardLook = .iPhone) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }
        let wasDrawn = self.look.isDrawn
        self.look = look
        guard look.isDrawn else {
            let layer = smooth ?? {
                let l = SmoothFaceLayer()
                push.superlayer?.insertSublayer(l, below: shadow)
                push.isHidden = true
                shadow.isHidden = true
                smooth = l
                l.layout(in: bounds.insetBy(dx: 0.75, dy: 0.75), cornerRadius: cornerRadius) // nothing while empty
                return l
            }()
            let style = SmoothFaceStyle(kind, look: look, dark: dark, pressed: pressed, highContrast: highContrast, face: faceColor)
            layer.show(style, dark: dark, highContrast: highContrast, scale: scale)
            // Glass depends on the size, which may come later (or change).
            applyLast = style.glass == nil ? nil : { [weak layer] in
                layer?.show(style, dark: dark, highContrast: highContrast, scale: scale)
            }
            return
        }
        if !wasDrawn {
            smooth?.removeFromSuperlayer()
            smooth = nil
            applyLast = nil
            push.isHidden = false
            layout(in: bounds)
        }
        let colors = InkBarColors(dark: dark)
        let style = InkFaceStyle(kind, colors: colors, dark: dark, highContrast: highContrast)
        face.fillColor = (faceColor ?? UIColor(style.face)).cgColor
        outline.strokeColor = UIColor(style.outline).cgColor
        outline.lineWidth = style.lineWidth + (highContrast ? 0.6 : 0)
        wash.strokeColor = UIColor(style.wash).cgColor
        wash.isHidden = !(style.hatched || pressed)
        shadow.isHidden = !drawsShadow || pressed
        if drawsShadow {
            shadow.backgroundColor = highContrast
                ? NativeKeyboardPalette.label(dark: dark).cgColor
                : UIColor(patternImage: InkCheckerPaint.image(dark: dark, alpha: InkCheckerPaint.alpha(dark: dark),
                                                              scale: scale)).cgColor
        }
        let p = pressed && drawsShadow ? shadowOffset : 0
        push.setAffineTransform(CGAffineTransform(translationX: p, y: p))
    }
}
