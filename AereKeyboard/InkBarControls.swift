import SwiftUI

// The dictation bar's controls drawn by hand, around the Scribble dictation animation: ✕, the cleanup-style and
// language chips, ✓ and the style / language tray. Rough circles and capsules from the dictation note's pen
// (`InkPen.roughRect`), a hand-drawn ✕ / ✓ / ›, a hatched checker shadow under ✓. They sit straight on the system
// keyboard platter (an extension can't paint outside its own rectangle, so there is no paper behind them): ink is
// the keys' label colour, chip faces are the keys' face colour, so they read on the grey platter in light and dark.
// Every control fills exactly the frame the iPhone look gave it (`SuggestionTapLayer` hit-tests the bar by
// position), so nothing here changes the bar's geometry: shadows and the press offset are drawn outside layout.
//
// This is the `.drawn` chrome (Shared/KeyboardLook.swift). In the clean and glass looks the same views draw their smooth
// counterparts (SmoothControls.swift) in the same frames.

/// A bar control under a finger (✕ / ✓ are drawn pressed: the tap layer, not SwiftUI, receives the touch).
enum BarControl: Equatable {
    case cancel
    case confirm
}

/// Colours of the hand-drawn bar controls on the system platter.
struct InkBarColors {
    /// Outlines, glyphs, the ✓ face (the keys' label colour).
    let ink: Color
    let secondary: Color
    /// Inactive chip outlines.
    let faint: Color
    /// The red scribble on a pressed ✓ (the dictation cursor's red).
    let accent: Color
    /// Active chip face (the keys' face colour).
    let card: Color
    /// The tick on the ✓ face.
    let onInk: Color
    /// Red words (Delete, an error) in the smooth looks; nil in the hand-drawn ones, which keep the reds they had.
    let danger: Color?

    /// `danger` in light and dark: 4.5:1 or more on the platter, the faces and the red error note.
    static let dangerHex: (light: UInt32, dark: UInt32) = (0xA81018, 0xFF9A94)
    /// How much of the label colour the smooth looks' quiet text has: 4.5:1 on the platter and every face.
    static let smoothSecondaryAlpha: (light: CGFloat, dark: CGFloat) = (0.62, 0.72)

    /// The blue of the suggestion that undoes an autocorrection, on the bare platter. On a light one the smooth looks' is
    /// darker (5.2:1); the hand-drawn looks keep the system blue.
    static func revert(dark: Bool, look: KeyboardLook) -> Color {
        if dark { return Color(red: 0.42, green: 0.72, blue: 1.0) }
        return look.isDrawn ? .blue : Color(uiColor: KeyColorSet.color(0x0A58C0))
    }

    init(dark: Bool, look: KeyboardLook = .iPhone) {
        ink = dark ? .white : .black
        if look.isDrawn {
            secondary = dark ? Color.white.opacity(0.62) : Color.black.opacity(0.5)
            danger = nil
        } else {
            secondary = dark ? Color.white.opacity(Self.smoothSecondaryAlpha.dark) : Color.black.opacity(Self.smoothSecondaryAlpha.light)
            danger = Color(uiColor: KeyColorSet.color(dark ? Self.dangerHex.dark : Self.dangerHex.light))
        }
        faint = dark ? Color.white.opacity(0.36) : Color.black.opacity(0.3)
        if look.isDrawn {
            accent = dark ? Color(red: 1, green: 0.42, blue: 0.42) : Color(red: 0.79, green: 0.16, blue: 0.16)
            card = Color(uiColor: NativeKeyboardPalette.keyFill(dark: dark))
        } else {
            // A blue that reads as a glyph on the faces.
            accent = dark ? Color(red: 0.42, green: 0.7, blue: 1) : Color(uiColor: KeyColorSet.color(KeyColorPalette.actionBlue))
            card = Color(uiColor: SmoothFaceStyle(.card, look: look, dark: dark).fill)
        }
        onInk = dark ? .black : .white
    }
}

/// Pen widths: Bold Text and Increase Contrast thicken every line.
struct InkPenWidth {
    let boldText: Bool
    let highContrast: Bool

    func callAsFunction(_ base: CGFloat) -> CGFloat {
        base + (boldText ? 0.45 : 0) + (highContrast ? 0.6 : 0)
    }
}

// MARK: - Shapes

/// The keys' rough rounded rect; nil radius = a capsule / circle. Built once per size (`InkPathCache`).
struct InkRoughShape: Shape {
    var seed: Int
    var cornerRadius: CGFloat?
    var wobble: CGFloat = 0.55
    var outline: Bool

    func path(in rect: CGRect) -> Path {
        let r = cornerRadius ?? min(rect.width, rect.height) / 2
        return Path(InkPathCache.roughRect(in: rect, radius: r, seed: seed, wobble: wobble, outline: outline))
    }
}

/// Wobbly marker line from a to b (a slight bow), as a few points joined by quads.
func inkStroke(_ path: inout Path, from a: CGPoint, to b: CGPoint, seed: Int, bow: CGFloat, wobble: CGFloat = 0.45) {
    let n = 6
    let dx = b.x - a.x, dy = b.y - a.y
    let len = max(0.001, hypot(dx, dy))
    let nx = -dy / len, ny = dx / len
    var points: [CGPoint] = []
    for i in 0...n {
        let t = CGFloat(i) / CGFloat(n)
        let off = sin(.pi * t) * bow + CGFloat(InkNoise.wobble(Double(t) * 2.2, seed: seed)) * wobble
        points.append(CGPoint(x: a.x + dx * t + nx * off, y: a.y + dy * t + ny * off))
    }
    path.move(to: points[0])
    for i in 1..<points.count {
        let mid = CGPoint(x: (points[i - 1].x + points[i].x) / 2, y: (points[i - 1].y + points[i].y) / 2)
        path.addQuadCurve(to: mid, control: points[i - 1])
    }
    path.addLine(to: points[points.count - 1])
}

/// Two strokes crossing out a box (the app's `ScribblePen.cross`).
struct InkCross: Shape {
    var seed: Int
    func path(in rect: CGRect) -> Path {
        var p = Path()
        inkStroke(&p, from: CGPoint(x: rect.minX, y: rect.minY + rect.height * 0.05),
                  to: CGPoint(x: rect.maxX, y: rect.maxY), seed: seed, bow: 0.9)
        inkStroke(&p, from: CGPoint(x: rect.maxX - rect.width * 0.04, y: rect.minY),
                  to: CGPoint(x: rect.minX + rect.width * 0.06, y: rect.maxY - rect.height * 0.04), seed: seed &+ 1, bow: -0.9)
        return p
    }
}

/// Hand-drawn tick: a short down-stroke, then a long bowed up-stroke that overshoots (the app's `checkmark`).
struct InkCheckmark: Shape {
    var seed: Int
    func path(in rect: CGRect) -> Path {
        let j = { (salt: Int) in CGFloat(InkNoise.hash(salt, seed)) * rect.width * 0.03 }
        let p0 = CGPoint(x: rect.minX + rect.width * 0.08 + j(1), y: rect.minY + rect.height * 0.52 + j(2))
        let p1 = CGPoint(x: rect.minX + rect.width * 0.38 + j(3), y: rect.minY + rect.height * 0.86 + j(4))
        let p2 = CGPoint(x: rect.minX + rect.width * 1.0 + j(5), y: rect.minY + rect.height * 0.02 + j(6))
        var path = Path()
        path.move(to: p0)
        path.addQuadCurve(to: p1, control: CGPoint(x: rect.minX + rect.width * 0.22, y: rect.minY + rect.height * 0.74))
        path.addQuadCurve(to: p2, control: CGPoint(x: rect.minX + rect.width * 0.56, y: rect.minY + rect.height * 0.36))
        return path
    }
}

/// A hand-drawn "›".
struct InkChevron: Shape {
    var seed: Int
    func path(in rect: CGRect) -> Path {
        var p = Path()
        let tip = CGPoint(x: rect.maxX, y: rect.midY)
        inkStroke(&p, from: CGPoint(x: rect.minX + rect.width * 0.1, y: rect.minY), to: tip, seed: seed, bow: 0.4, wobble: 0.3)
        inkStroke(&p, from: tip, to: CGPoint(x: rect.minX, y: rect.maxY), seed: seed &+ 1, bow: 0.4, wobble: 0.3)
        return p
    }
}

/// Back-and-forth hatching that fills a rect (colouring in with a marker), left → right.
struct InkZigzag: Shape {
    var spacing: CGFloat = 6
    var seed: Int
    var slant: CGFloat = 0.3
    func path(in rect: CGRect) -> Path {
        var path = Path()
        let lean = rect.height * slant
        var x = rect.minX - lean - spacing
        var top = true
        var i = 0
        path.move(to: CGPoint(x: x + lean, y: rect.minY - 1))
        while x < rect.maxX + spacing {
            x += spacing / 2
            i += 1
            let j = CGFloat(InkNoise.hash(i, seed)) * spacing * 0.18
            let y = top ? rect.maxY + 1 + abs(j) * 0.5 : rect.minY - 1 - abs(j) * 0.5
            path.addLine(to: CGPoint(x: x + (top ? 0 : lean) + j, y: y))
            top.toggle()
        }
        return path
    }
}

/// 1pt checkerboard cells filling a rect (the hatched shadow, clipped by the shape that casts it).
struct InkChecker: Shape {
    var cell: CGFloat = 1
    func path(in rect: CGRect) -> Path {
        var p = Path()
        var row = 0
        var y = rect.minY
        while y < rect.maxY {
            var x = rect.minX + (row.isMultiple(of: 2) ? 0 : cell)
            while x < rect.maxX {
                p.addRect(CGRect(x: x, y: y, width: cell, height: cell))
                x += cell * 2
            }
            y += cell
            row += 1
        }
        return p
    }
}

// MARK: - Controls

/// ✕ / ✓ / tray close / tray next, in exactly the frame of the iPhone look's circle buttons.
struct InkRoundButton: View {
    enum Kind: Equatable {
        case cancel
        case confirm
        case close
        case next
    }

    let kind: Kind
    var isPressed = false
    var isEnabled = true
    var size: CGFloat = 34
    let colors: InkBarColors

    @Environment(\.keyboardLook) private var look
    @Environment(\.legibilityWeight) private var legibilityWeight
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var seed: Int {
        switch kind {
        case .cancel: return 31
        case .confirm: return 47
        case .close: return 53
        case .next: return 59
        }
    }

    var body: some View {
        if look.isDrawn {
            drawnBody
        } else {
            SmoothRoundButton(kind: kind, isPressed: isPressed, isEnabled: isEnabled, size: size)
        }
    }

    private var drawnBody: some View {
        let pen = InkPenWidth(boldText: legibilityWeight == .bold, highContrast: contrast == .increased)
        let ring = CGRect(x: 0, y: 0, width: size, height: size).insetBy(dx: 1.5, dy: 1.5)
        let fill = InkRoughShape(seed: seed, cornerRadius: nil, outline: false)
        let outline = InkRoughShape(seed: seed, cornerRadius: nil, outline: true)
        let push: CGFloat = isPressed ? 1.5 : 0
        return ZStack {
            if kind == .confirm {
                // Hatched (Increase Contrast: solid) shadow, cast down-right.
                Group {
                    if contrast == .increased {
                        fill.fill(colors.ink)
                    } else {
                        InkChecker().fill(colors.ink.opacity(0.8)).clipShape(fill)
                    }
                }
                .frame(width: ring.width, height: ring.height)
                .offset(x: 2, y: 2)

                ZStack {
                    fill.fill(colors.ink)
                    InkZigzag(spacing: 6, seed: seed, slant: 0.3)
                        .trim(from: 0, to: isPressed ? 1 : 0)
                        .stroke(colors.accent, style: StrokeStyle(lineWidth: 3, lineCap: .round, lineJoin: .round))
                        .clipShape(fill)
                    outline.stroke(colors.ink, style: StrokeStyle(lineWidth: pen(1.6), lineCap: .round, lineJoin: .round))
                    InkCheckmark(seed: seed)
                        .stroke(colors.onInk, style: StrokeStyle(lineWidth: pen(2.2), lineCap: .round, lineJoin: .round))
                        .frame(width: size * 0.36, height: size * 0.3)
                        .offset(x: -0.5, y: 0.5)
                }
                .frame(width: ring.width, height: ring.height)
                .offset(x: push, y: push)
            } else {
                ZStack {
                    fill.fill(isPressed ? colors.ink.opacity(0.12) : Color.clear)
                    outline.stroke(isEnabled ? colors.ink : Color.clear,
                                   style: StrokeStyle(lineWidth: pen(kind == .cancel ? 1.5 : 1.3), lineCap: .round, lineJoin: .round))
                    glyph(pen: pen)
                }
                .frame(width: ring.width, height: ring.height)
                .offset(x: push, y: push)
            }
        }
        .frame(width: size, height: size)
        .animation(reduceMotion ? nil : .easeOut(duration: isPressed ? 0.12 : 0.25), value: isPressed)
        // One element (labelled where it is used); the ink strokes and hatching inside are decoration.
        .accessibilityElement(children: .ignore)
    }

    @ViewBuilder
    private func glyph(pen: InkPenWidth) -> some View {
        switch kind {
        case .cancel, .close:
            InkCross(seed: seed)
                .stroke(colors.ink, style: StrokeStyle(lineWidth: pen(kind == .cancel ? 1.9 : 1.7), lineCap: .round, lineJoin: .round))
                .frame(width: size * 0.3, height: size * 0.3)
        case .next:
            InkChevron(seed: seed)
                .stroke(isEnabled ? colors.ink : Color.clear,
                        style: StrokeStyle(lineWidth: pen(1.7), lineCap: .round, lineJoin: .round))
                .frame(width: size * 0.16, height: size * 0.3)
                .offset(x: 1)
        case .confirm:
            EmptyView()
        }
    }
}

/// A rough capsule behind a chip: inactive = faint outline, active = card face with an ink outline.
struct InkChipBackground: View {
    let active: Bool
    let seed: Int
    let colors: InkBarColors
    var cornerRadius: CGFloat?

    @Environment(\.keyboardLook) private var look
    @Environment(\.legibilityWeight) private var legibilityWeight
    @Environment(\.colorSchemeContrast) private var contrast

    var body: some View {
        if look.isDrawn {
            drawnBody
        } else {
            SmoothFace(kind: active ? .selected : .chip, cornerRadius: cornerRadius, isInBar: true)
                .padding(0.75)
        }
    }

    private var drawnBody: some View {
        let pen = InkPenWidth(boldText: legibilityWeight == .bold, highContrast: contrast == .increased)
        return ZStack {
            if active {
                InkRoughShape(seed: seed, cornerRadius: cornerRadius, outline: false).fill(colors.card)
            }
            InkRoughShape(seed: seed, cornerRadius: cornerRadius, outline: true)
                .stroke(active || contrast == .increased ? colors.ink : colors.faint,
                        style: StrokeStyle(lineWidth: pen(active ? 1.5 : 1.25), lineCap: .round, lineJoin: .round))
        }
        .padding(0.75)
        .accessibilityHidden(true) // decoration behind the chip's label
    }
}
