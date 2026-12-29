import SwiftUI

// Scribble building blocks for screens: cards, sections, rows, headers, titles, buttons, toggle, checkbox,
// tags, selection circles, underlines and the onboarding progress line. All drawing is hand-drawn geometry
// from ScribbleShapes.swift; all motion respects Reduce Motion.

// MARK: - Checker shadow

/// The icon's hard checkerboard offset shadow, for any shape.
struct ScribbleCheckerShadow<S: Shape>: View {
    var shape: S
    var offset: CGFloat = ScribbleKit.shadowOffset
    var swatch: ScribbleKit.Swatch = .ink
    @Environment(\.colorScheme) private var scheme
    @Environment(\.displayScale) private var displayScale

    var body: some View {
        shape.fill(ScribbleTexture.checkerPaint(scheme, scale: displayScale, swatch: swatch))
            .offset(x: offset, y: offset)
            .accessibilityHidden(true)
    }
}

// MARK: - Card

/// Card fill + hand-drawn ink border + checker shadow. `drawProgress` < 1 draws the border on. Cards grow with what is on
/// them, so their boxes are anchored.
struct ScribbleCardBackground: View {
    var seed: Int
    var cornerRadius: CGFloat = ScribbleKit.cornerRadius
    var fill: Color = ScribbleKit.card
    var border: Color = ScribbleKit.ink
    var lineWidth: CGFloat = ScribbleKit.line
    var shadow = true
    var drawProgress: CGFloat = 1

    var body: some View {
        ZStack {
            if shadow {
                ScribbleCheckerShadow(shape: ScribbleRoughRect(seed: seed, cornerRadius: cornerRadius, outline: false, anchored: true))
            }
            ScribbleRoughRect(seed: seed, cornerRadius: cornerRadius, outline: false, anchored: true).fill(fill)
            ScribbleRoughRect(seed: seed, cornerRadius: cornerRadius, outline: true, anchored: true)
                .trim(from: 0, to: drawProgress)
                .stroke(border, style: StrokeStyle(lineWidth: lineWidth, lineCap: .round, lineJoin: .round))
        }
        .accessibilityHidden(true)
    }
}

struct ScribbleCard<Content: View>: View {
    var seed: Int
    var padding: CGFloat = 0
    @ViewBuilder var content: Content

    var body: some View {
        content
            .padding(padding)
            .scribbleCard(seed: seed)
    }
}

extension View {
    /// Puts the view on a hand-drawn card (fill, ink border, checker shadow).
    func scribbleCard(seed: Int, cornerRadius: CGFloat = ScribbleKit.cornerRadius, shadow: Bool = true) -> some View {
        background(ScribbleCardBackground(seed: seed, cornerRadius: cornerRadius, shadow: shadow))
            .padding(.trailing, shadow ? ScribbleKit.shadowOffset : 0)
            .padding(.bottom, shadow ? ScribbleKit.shadowOffset : 0)
    }

    /// Standard row padding and minimum tap height.
    func scribbleRow() -> some View {
        padding(.horizontal, 16)
            .padding(.vertical, 12)
            .frame(maxWidth: .infinity, minHeight: 48, alignment: .leading)
    }

    /// Circles the view with a red marker loop that draws on when `isOn` becomes true.
    func scribbleCircled(_ isOn: Bool, color: Color = ScribbleKit.accent, seed: Int = 1,
                         inset: CGSize = CGSize(width: 10, height: 7)) -> some View {
        modifier(ScribbleCircledModifier(isOn: isOn, color: color, seed: seed, inset: inset))
    }

    /// Marker underline that draws on when `isOn` becomes true (or on appear).
    func scribbleUnderline(_ isOn: Bool = true, color: Color = ScribbleKit.accent, seed: Int = 1,
                           lineWidth: CGFloat = 2.4) -> some View {
        modifier(ScribbleUnderlineModifier(isOn: isOn, color: color, seed: seed, lineWidth: lineWidth))
    }

    /// Highlighter scribbled behind the view.
    func scribbleHighlight(_ color: Color = ScribbleKit.accent, seed: Int = 1) -> some View {
        background {
            ScribbleZigzag(spacing: 6, seed: seed, slant: 0.4)
                .stroke(color.opacity(0.22), style: StrokeStyle(lineWidth: 5, lineCap: .round, lineJoin: .round))
                .padding(.horizontal, -3)
                .padding(.vertical, 1)
                .clipShape(ScribbleRoughRect(seed: seed, cornerRadius: 4, wobble: 1.2, outline: false).inset(by: -2))
                .accessibilityHidden(true)
        }
    }
}

private extension ScribbleRoughRect {
    func inset(by amount: CGFloat) -> some Shape { InsetRough(base: self, amount: amount) }
}

private struct InsetRough: Shape {
    var base: ScribbleRoughRect
    var amount: CGFloat
    func path(in rect: CGRect) -> Path { base.path(in: rect.insetBy(dx: amount, dy: amount)) }
}

struct ScribbleCircledModifier: ViewModifier {
    var isOn: Bool
    var color: Color
    var seed: Int
    var inset: CGSize
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func body(content: Content) -> some View {
        content.overlay {
            ScribbleLoop(seed: seed)
                .trim(from: 0, to: isOn ? 1 : 0)
                .stroke(color, style: StrokeStyle(lineWidth: 2.2, lineCap: .round, lineJoin: .round))
                .padding(.horizontal, -inset.width)
                .padding(.vertical, -inset.height)
                .opacity(isOn ? 1 : 0)
                .animation(reduceMotion ? nil : (isOn ? .easeOut(duration: 0.5) : .easeIn(duration: 0.15)), value: isOn)
                .allowsHitTesting(false)
                .accessibilityHidden(true)
        }
    }
}

struct ScribbleUnderlineModifier: ViewModifier {
    var isOn: Bool
    var color: Color
    var seed: Int
    var lineWidth: CGFloat
    @State private var appeared = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func body(content: Content) -> some View {
        content.overlay(alignment: .bottom) {
            ScribbleUnderlineShape(seed: seed)
                .trim(from: 0, to: isOn && appeared ? 1 : 0)
                .stroke(color, style: StrokeStyle(lineWidth: lineWidth, lineCap: .round))
                .frame(height: 6)
                .padding(.horizontal, -2)
                .offset(y: 5)
                .animation(reduceMotion ? nil : .easeOut(duration: 0.45), value: isOn && appeared)
                .allowsHitTesting(false)
                .accessibilityHidden(true)
        }
        .onAppear { appeared = true }
    }
}

// MARK: - Sections, headers, rows

/// Serif-italic header with a short red marker stroke under it that draws on when it appears.
struct ScribbleSectionHeader: View {
    var title: String
    var color: Color = ScribbleKit.ink
    var markColor: Color = ScribbleKit.accent
    @State private var drawn = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    init(_ title: String, color: Color = ScribbleKit.ink, markColor: Color = ScribbleKit.accent) {
        self.title = title
        self.color = color
        self.markColor = markColor
    }

    var body: some View {
        Text(title)
            .scribbleHeadingFont()
            .foregroundStyle(color)
            .padding(.bottom, 6)
            .background(alignment: .bottomLeading) {
                ScribbleUnderlineShape(seed: ScribbleKit.seed(for: title))
                    .trim(from: 0, to: drawn ? 1 : 0)
                    .stroke(markColor, style: StrokeStyle(lineWidth: 2.4, lineCap: .round))
                    .frame(width: 34, height: 5)
                    .accessibilityHidden(true)
            }
            .accessibilityAddTraits(.isHeader)
            .onAppear {
                if reduceMotion { drawn = true } else { withAnimation(.easeOut(duration: 0.45).delay(0.1)) { drawn = true } }
            }
    }
}

/// Header + card with hand-drawn dividers between rows + optional footer.
struct ScribbleCardSection<Content: View>: View {
    var title: String?
    var footer: String?
    var seed: Int?
    @ViewBuilder var content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            if let title { ScribbleSectionHeader(title).padding(.leading, 4) }
            VStack(spacing: 0) {
                Group(subviews: content) { subviews in
                    ForEach(Array(subviews.enumerated()), id: \.element.id) { index, subview in
                        subview
                        if index < subviews.count - 1 {
                            ScribbleRowDivider(seed: index + (seed ?? 0)).padding(.horizontal, 14)
                        }
                    }
                }
            }
            .scribbleCard(seed: seed ?? ScribbleKit.seed(for: title ?? footer ?? "section"))
            if let footer {
                Text(footer)
                    .font(ScribbleKit.bodyFont(.footnote))
                    .foregroundStyle(ScribbleKit.inkSecondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, 6)
            }
        }
    }
}

/// Thin wobbly divider between rows.
struct ScribbleRowDivider: View {
    var seed: Int = 1
    var body: some View {
        ScribbleWobblyLine(seed: seed, wobble: 0.6)
            .stroke(ScribbleKit.inkFaint, style: StrokeStyle(lineWidth: ScribbleKit.hairline, lineCap: .round))
            .frame(height: 3)
            .accessibilityHidden(true)
    }
}

/// Decorative divider: a small loop pulled straight (the icon in one line).
struct ScribbleDivider: View {
    var seed: Int = 1
    var color: Color = ScribbleKit.ink
    var body: some View {
        ScribbleLoopDividerShape(seed: seed)
            .stroke(color, style: StrokeStyle(lineWidth: 1.8, lineCap: .round, lineJoin: .round))
            .frame(height: 16)
            .accessibilityHidden(true)
    }
}

struct ScribbleLoopDividerShape: Shape {
    var seed: Int = 1
    func path(in rect: CGRect) -> Path {
        let h = rect.height
        var points: [CGPoint] = []
        let tEnd = 3 * Double.pi
        var t = 0.0
        let adv = Double(h) * 0.16
        while t <= tEnd {
            let k = 1 - t / tEnd
            let d = Double(h) * 0.46 * pow(k, 0.6)
            points.append(CGPoint(x: Double(rect.minX) + 4 + adv * t - d * sin(t) * 0.5, y: Double(rect.midY) - d * cos(t)))
            t += 0.12
        }
        let start = points.last ?? CGPoint(x: rect.minX, y: rect.midY)
        points += ScribblePen.linePoints(from: start, to: CGPoint(x: rect.maxX - 2, y: rect.midY), seed: seed,
                                         wobble: 0.5, wavelength: 80, step: 14).dropFirst()
        return ScribblePen.curve(through: points)
    }
}

/// Large serif-italic title with a red marker swoosh that draws on under it.
struct ScribblePageTitle: View {
    var text: String
    var alignment: TextAlignment = .leading
    var underline = true
    @State private var drawn = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    init(_ text: String, alignment: TextAlignment = .leading, underline: Bool = true) {
        self.text = text
        self.alignment = alignment
        self.underline = underline
    }

    var body: some View {
        Text(text)
            .scribbleTitleFont()
            .foregroundStyle(ScribbleKit.ink)
            .multilineTextAlignment(alignment)
            .padding(.bottom, underline ? 10 : 0)
            .background {
                if underline {
                    GeometryReader { geo in
                        ScribbleUnderlineShape(seed: ScribbleKit.seed(for: text), returnStroke: true)
                            .trim(from: 0, to: drawn ? 1 : 0)
                            .stroke(ScribbleKit.accent, style: StrokeStyle(lineWidth: 3, lineCap: .round, lineJoin: .round))
                            .frame(width: min(geo.size.width * 0.5, 150), height: 9)
                            .frame(maxWidth: .infinity, maxHeight: .infinity,
                                   alignment: alignment == .center ? .bottom : (alignment == .trailing ? .bottomTrailing : .bottomLeading))
                    }
                    .accessibilityHidden(true)
                }
            }
            .accessibilityAddTraits(.isHeader)
            .onAppear {
                if reduceMotion { drawn = true } else { withAnimation(.easeOut(duration: 0.6).delay(0.25)) { drawn = true } }
            }
    }
}

/// SF Symbol inside a hand-drawn loop.
struct ScribbleIconTile: View {
    var systemName: String
    var accent = false
    @ScaledMetric(relativeTo: .body) private var size: CGFloat = 34

    var body: some View {
        glyph
            .foregroundStyle(accent ? ScribbleKit.accent : ScribbleKit.ink)
            .frame(width: size, height: size)
            .background {
                ScribbleLoop(seed: ScribbleKit.seed(for: systemName), extraTurn: 0.12)
                    .stroke(ScribbleKit.ink, style: StrokeStyle(lineWidth: 1.5, lineCap: .round))
            }
            .accessibilityHidden(true)
    }
}

extension ScribbleIconTile {
    /// The SF Symbol, or Aere's own hand-drawn Fix mark for `AereFixMark.symbolName`.
    @ViewBuilder fileprivate var glyph: some View {
        if systemName == AereFixMark.symbolName {
            AereFixMark()
                .stroke(style: StrokeStyle(lineWidth: 1.6, lineCap: .round, lineJoin: .round))
                .frame(width: size * 0.46, height: size * 0.46)
        } else {
            Image(systemName: systemName)
                .font(.system(size: size * 0.44, weight: .semibold))
        }
    }
}

struct ScribbleChevron: View {
    @ScaledMetric(relativeTo: .body) private var height: CGFloat = 12
    var body: some View {
        ScribbleChevronShape()
            .stroke(ScribbleKit.inkSecondary, style: StrokeStyle(lineWidth: 2, lineCap: .round, lineJoin: .round))
            .frame(width: height * 0.5, height: height)
            .accessibilityHidden(true)
    }
}

/// Small rough-outlined tag. `.ok` gets a hand-drawn tick.
struct ScribbleTag: View {
    enum Tone { case ok, neutral, warning }
    var text: String
    var tone: Tone = .neutral
    /// Shown for non-ok tones (ok gets a hand-drawn tick), so state is never colour alone.
    var symbol: String?
    /// What the box is drawn from: the row's name where several rows can carry the same tag.
    var seed: String

    init(_ text: String, tone: Tone = .neutral, symbol: String? = nil, seed: String? = nil) {
        self.text = text
        self.tone = tone
        self.symbol = symbol
        self.seed = seed ?? text
    }

    private var color: Color {
        switch tone {
        case .ok: ScribbleKit.ink
        case .neutral: ScribbleKit.inkSecondary
        case .warning: ScribbleKit.warningText
        }
    }

    var body: some View {
        HStack(spacing: 5) {
            if tone == .ok {
                ScribbleCheckShape(seed: 4)
                    .stroke(ScribbleKit.accent, style: StrokeStyle(lineWidth: 2, lineCap: .round, lineJoin: .round))
                    .frame(width: 10, height: 10)
            } else if let symbol {
                Image(systemName: symbol).font(.caption2.weight(.bold))
            }
            Text(text).font(ScribbleKit.bodyFont(.caption, weight: .semibold))
                .lineLimit(1)
        }
        .fixedSize()
        .foregroundStyle(color)
        .padding(.horizontal, 10)
        .padding(.vertical, 4)
        .background {
            ScribbleRoughRect(seed: ScribbleKit.seed(for: seed), cornerRadius: 11, wobble: 0.6, outline: true)
                .stroke(color, style: StrokeStyle(lineWidth: 1.3, lineCap: .round))
        }
    }
}

// MARK: - Buttons

/// Main call to action: ink face with a checker shadow; on press it sinks into the shadow and gets scribbled
/// in red.
struct ScribblePrimaryButtonStyle: ButtonStyle {
    /// The button's text, or an id where the text changes: its box is drawn from it.
    var seed: String
    var fullWidth = true
    func makeBody(configuration: Configuration) -> some View {
        ScribbleButtonFace(label: configuration.label, seed: seed, isPressed: configuration.isPressed, primary: true, fullWidth: fullWidth)
    }
}

/// Secondary: card face, ink border; scribbled in with a light ink wash on press.
struct ScribbleSecondaryButtonStyle: ButtonStyle {
    /// As in `ScribblePrimaryButtonStyle`.
    var seed: String
    var fullWidth = false
    /// Smaller, for buttons inside rows.
    var compact = false
    func makeBody(configuration: Configuration) -> some View {
        ScribbleButtonFace(label: configuration.label, seed: seed, isPressed: configuration.isPressed, primary: false,
                           fullWidth: fullWidth, compact: compact)
    }
}

/// The CTA face (also usable directly to show a pressed state).
struct ScribbleButtonFace<Label: View>: View {
    let label: Label
    let seed: String
    let isPressed: Bool
    let primary: Bool
    let fullWidth: Bool
    var compact = false
    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @ScaledMetric(relativeTo: .body) private var minHeight: CGFloat = 52
    @ScaledMetric(relativeTo: .subheadline) private var compactHeight: CGFloat = 36

    init(label: Label, seed: String, isPressed: Bool, primary: Bool, fullWidth: Bool, compact: Bool = false) {
        self.label = label
        self.seed = seed
        self.isPressed = isPressed
        self.primary = primary
        self.fullWidth = fullWidth
        self.compact = compact
    }

    var body: some View {
        let seed = ScribbleKit.seed(for: self.seed)
        let push: CGFloat = isPressed ? (compact ? 2 : 3) : 0
        let radius: CGFloat = compact ? 10 : 14
        let shape = ScribbleRoughRect(seed: seed, cornerRadius: radius, wobble: compact ? 0.7 : 1, outline: false)
        label
            .font(ScribbleKit.bodyFont(compact ? .subheadline : .body, weight: .semibold))
            .foregroundStyle(primary ? ScribbleKit.paper : ScribbleKit.ink)
            .multilineTextAlignment(.center)
            .padding(.horizontal, compact ? 12 : 22)
            .padding(.vertical, compact ? 6 : 12)
            .frame(maxWidth: fullWidth ? .infinity : nil, minHeight: compact ? compactHeight : minHeight)
            .background {
                ZStack {
                    shape.fill(primary ? ScribbleKit.ink : ScribbleKit.card)
                    ScribbleZigzag(spacing: 7, seed: seed, slant: 0.3)
                        .trim(from: 0, to: isPressed ? 1 : 0)
                        .stroke(primary ? ScribbleKit.accent : ScribbleKit.ink.opacity(0.13),
                                style: StrokeStyle(lineWidth: 3.4, lineCap: .round, lineJoin: .round))
                        .clipShape(shape)
                    ScribbleRoughRect(seed: seed, cornerRadius: radius, wobble: compact ? 0.7 : 1, outline: true)
                        .stroke(ScribbleKit.ink, style: StrokeStyle(lineWidth: compact ? 1.6 : 2, lineCap: .round, lineJoin: .round))
                }
            }
            .offset(x: push, y: push)
            .background { ScribbleCheckerShadow(shape: shape, offset: compact ? 3 : ScribbleKit.shadowOffset) }
            .padding(.trailing, compact ? 3 : ScribbleKit.shadowOffset)
            .padding(.bottom, compact ? 3 : ScribbleKit.shadowOffset)
            .opacity(isEnabled ? 1 : 0.4)
            .contentShape(Rectangle())
            .animation(reduceMotion ? nil : .easeOut(duration: isPressed ? 0.2 : 0.35), value: isPressed)
    }
}

/// Text-only button: ink label; a red underline draws on while pressed.
struct ScribbleTextButtonStyle: ButtonStyle {
    var secondary = false
    func makeBody(configuration: Configuration) -> some View {
        ScribbleTextButtonBody(label: configuration.label, isPressed: configuration.isPressed, secondary: secondary)
    }
}

private struct ScribbleTextButtonBody<Label: View>: View {
    let label: Label
    let isPressed: Bool
    let secondary: Bool
    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        label
            .font(ScribbleKit.bodyFont(.body, weight: secondary ? .medium : .semibold))
            .foregroundStyle(secondary ? ScribbleKit.inkSecondary : ScribbleKit.ink)
            .overlay(alignment: .bottom) {
                ScribbleUnderlineShape(seed: 5)
                    .trim(from: 0, to: isPressed ? 1 : 0)
                    .stroke(ScribbleKit.accent, style: StrokeStyle(lineWidth: 2.2, lineCap: .round))
                    .frame(height: 5)
                    .offset(y: 5)
                    .animation(reduceMotion ? nil : .easeOut(duration: 0.18), value: isPressed)
            }
            .padding(.vertical, 8)
            .padding(.horizontal, 4)
            .frame(minHeight: 44)
            .contentShape(Rectangle())
            .opacity(isEnabled ? (isPressed ? 0.75 : 1) : 0.4)
    }
}

/// Whole-row button: a faint ink scribble washes across the row while pressed.
struct ScribbleRowButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .contentShape(Rectangle())
            .background {
                ScribbleZigzag(spacing: 8, seed: 17, slant: 0.25)
                    .trim(from: 0, to: configuration.isPressed ? 1 : 0)
                    .stroke(ScribbleKit.ink.opacity(0.07), style: StrokeStyle(lineWidth: 5, lineCap: .round, lineJoin: .round))
                    .clipped()
                    .animation(.easeOut(duration: 0.25), value: configuration.isPressed)
            }
    }
}

// MARK: - Toggle, checkbox

/// Hand-drawn switch: on, the track gets scribbled in red and the knob slides across.
struct ScribbleToggleStyle: ToggleStyle {
    /// The setting's name: its switch is drawn from it.
    var seed: String

    func makeBody(configuration: Configuration) -> some View {
        Button {
            configuration.isOn.toggle()
        } label: {
            HStack(spacing: 12) {
                configuration.label
                    .frame(maxWidth: .infinity, alignment: .leading)
                ScribbleSwitch(isOn: configuration.isOn, seed: ScribbleKit.seed(for: seed))
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(.isToggle)
        .accessibilityValue(configuration.isOn ? "On" : "Off")
    }
}

struct ScribbleSwitch: View {
    var isOn: Bool
    var seed: Int
    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @ScaledMetric(relativeTo: .body) private var height: CGFloat = 28

    var body: some View {
        let width = height * 1.8
        let knob = height - 9
        let track = ScribbleRoughRect(seed: seed, cornerRadius: height / 2, wobble: 0.7, outline: false)
        let ink = isEnabled ? ScribbleKit.ink : ScribbleKit.inkFaint
        ZStack(alignment: isOn ? .trailing : .leading) {
            track.fill(ScribbleKit.card)
            ScribbleZigzag(spacing: 6, seed: seed, slant: 0.5)
                .trim(from: 0, to: isOn ? 1 : 0)
                .stroke(isEnabled ? ScribbleKit.accent : ScribbleKit.inkFaint,
                        style: StrokeStyle(lineWidth: 3.6, lineCap: .round, lineJoin: .round))
                .clipShape(track)
            ScribbleRoughRect(seed: seed, cornerRadius: height / 2, wobble: 0.7, outline: true)
                .stroke(ink, style: StrokeStyle(lineWidth: ScribbleKit.line, lineCap: .round))
            ScribbleBlob(seed: 7)
                .fill(isOn ? ScribbleKit.card : ink)
                .overlay(ScribbleBlob(seed: 7).stroke(ink, lineWidth: 1.6))
                .frame(width: knob, height: knob)
                .padding(.horizontal, 4.5)
        }
        .frame(width: width, height: height)
        .animation(reduceMotion ? nil : .snappy(duration: 0.3), value: isOn)
        .accessibilityHidden(true)
    }
}

/// Rough square with a tick that draws on (and overshoots the box, like a real tick).
struct ScribbleCheckbox: View {
    var isOn: Bool
    var seed: Int
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @ScaledMetric(relativeTo: .body) private var size: CGFloat = 22

    var body: some View {
        ZStack {
            ScribbleRoughRect(seed: seed, cornerRadius: 4, wobble: 0.6, outline: true)
                .stroke(ScribbleKit.ink, style: StrokeStyle(lineWidth: 1.6, lineCap: .round))
            ScribbleCheckShape(seed: seed)
                .trim(from: 0, to: isOn ? 1 : 0)
                .stroke(ScribbleKit.ink, style: StrokeStyle(lineWidth: 2.6, lineCap: .round, lineJoin: .round))
                .frame(width: size * 0.95, height: size * 0.95)
                .offset(x: size * 0.16, y: -size * 0.14)
        }
        .frame(width: size, height: size)
        .animation(reduceMotion ? nil : .easeOut(duration: 0.3), value: isOn)
        .accessibilityHidden(true)
    }
}

// MARK: - Onboarding progress

/// The onboarding progress as a thread: done = straight ink, the red cursor = this step, the rest = faint
/// loops still to untangle. Advancing pulls the straight line through the next loop.
struct ScribbleProgressLine: View {
    var count: Int
    var current: Int
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @ScaledMetric(relativeTo: .body) private var height: CGFloat = 22

    var body: some View {
        let fraction = Double(min(max(current, 0), count - 1) + 1) / Double(max(count, 1))
        ZStack {
            ScribbleThreadShape(fraction: fraction, part: .todo, count: count)
                .stroke(ScribbleKit.inkFaint, style: StrokeStyle(lineWidth: 1.6, lineCap: .round, lineJoin: .round))
            ScribbleThreadShape(fraction: fraction, part: .done, count: count)
                .stroke(ScribbleKit.ink, style: StrokeStyle(lineWidth: 2.8, lineCap: .round, lineJoin: .round))
            ScribbleThreadShape(fraction: fraction, part: .cursor, count: count)
                .fill(ScribbleKit.accent)
        }
        .frame(height: height)
        .animation(reduceMotion ? nil : .smooth(duration: 0.8), value: current)
        .accessibilityElement()
        .accessibilityLabel("Progress")
        .accessibilityValue("Step \(current + 1) of \(count)")
    }
}

struct ScribbleThreadShape: Shape {
    enum Part { case done, todo, cursor }
    var fraction: Double
    var part: Part
    var count: Int

    var animatableData: Double {
        get { fraction }
        set { fraction = newValue }
    }

    func path(in rect: CGRect) -> Path {
        let w = rect.width - 6
        let b = rect.minX + 3 + w * CGFloat(fraction)
        let mid = rect.midY
        switch part {
        case .cursor:
            let h = rect.height * 0.95
            return Path(roundedRect: CGRect(x: b - 1.6, y: mid - h / 2, width: 3.2, height: h), cornerRadius: 1)
        case .done:
            guard b - 6 > rect.minX + 3 else { return Path() }
            return ScribblePen.curve(through: ScribblePen.linePoints(
                from: CGPoint(x: rect.minX + 3, y: mid), to: CGPoint(x: b - 6, y: mid),
                seed: 2, wobble: 0.5, wavelength: 60, step: 10))
        case .todo:
            // Loops at fixed positions (one per step); the straight part eats them as `b` advances.
            let loopWidth = Double(w) / Double(max(count, 1)) / 2
            let adv = loopWidth / (2 * .pi)
            let d0 = Double(rect.height) * 0.36
            var points: [CGPoint] = []
            var t = 0.0
            let tEnd = Double(w) / adv
            let startX = Double(b) + 6
            while t <= tEnd {
                let baseX = Double(rect.minX) + 3 + adv * t
                if baseX >= startX - 2 {
                    let ramp = min(1, (baseX - startX) / 16, (Double(rect.maxX) - 3 - baseX) / 10)
                    let d = d0 * max(0, ramp)
                    let x = baseX - d * sin(t) * 1.25
                    if x >= startX - 1 {
                        points.append(CGPoint(x: x, y: Double(mid) - d * cos(t) + d * 0.2))
                    }
                }
                t += 0.14
            }
            return points.count > 1 ? ScribblePen.curve(through: points) : Path()
        }
    }
}
