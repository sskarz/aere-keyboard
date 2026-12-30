import SwiftUI
import UIKit

// MARK: - Layout page: Key Flicks

/// "Key Flicks" on the Layout page. The keyboard re-reads it each time it appears.
struct KeyFlicksSettingsSection: View {
    @State private var flicks = AppGroupConfig.keyFlickPreference
    private let isFoldable = DeviceModel.isFoldable

    var body: some View {
        StyledSection(title: "Key Flicks",
                      footer: "Each letter shows a small number or symbol above it. Pull the key down to type it, as on iPad. A pull that carries on to the key below is still a swipe.") {
            if isFoldable {
                StyledToggleRow(title: "When Unfolded",
                                subtitle: "On the big screen, where the keys are iPad-sized.",
                                isOn: $flicks.unfolded, identifier: "toggle.keyFlicksUnfolded")
                StyledToggleRow(title: "When Closed",
                                subtitle: "On the cover screen. The hints make the smaller keys busier.",
                                isOn: $flicks.phone, identifier: "toggle.keyFlicksPhone")
            } else {
                StyledToggleRow(title: "Key Flicks",
                                subtitle: "Shows 1–0 over Q–P and symbols over the other letters.",
                                isOn: $flicks.phone, identifier: "toggle.keyFlicksPhone")
            }
        }
        .onChange(of: flicks) { _, new in AppGroupConfig.keyFlickPreference = new }
    }
}

// MARK: - Appearance page: Keyboard Look and Swipe Trail

/// "Keyboard Look" (a live preview of the dictation bar and the keys, and the looks) and "Swipe Trail" (each trail over a
/// few keys of that look). The keyboard re-reads both each time it appears.
struct KeyboardLookSettingsSection: View {
    @Bindable var settings: KeyboardSettings
    @State private var slideToType = AppGroupConfig.slideToTypeEnabled
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        StyledSection(title: "Keyboard Look") {
            KeyboardLookPreview(theme: settings.keyboardLook, effect: settings.dictationVisualStyle, dark: colorScheme == .dark)
                .padding(12)
            KeyColorSwatches(selection: $settings.keyboardLook)
                .padding(.horizontal, 12)
                .padding(.vertical, 12)
        }
        .onAppear { slideToType = AppGroupConfig.slideToTypeEnabled }

        if slideToType {
            StyledSection(title: "Swipe Trail") {
                SwipeTrailPicker(selection: $settings.swipeTrailStyle, theme: settings.keyboardLook, dark: colorScheme == .dark)
                    .padding(12)
            }
        }
    }
}

/// The dictation bar over the keyboard's own keycaps at the keyboard's own frames (`PreviewGeometry`), in the chosen look,
/// scaled to the card. The keys are `KeycapPreview`'s, the bar's controls are the keyboard's own.
struct KeyboardLookPreview: View {
    let theme: KeyColorTheme
    let effect: DictationVisualStyle
    let dark: Bool
    @State private var cardWidth: CGFloat = 360

    var body: some View {
        let width = DeviceModel.closedKeyboardWidth(fallback: cardWidth)
        let geometry = PreviewGeometry(keyboardWidth: width,
                                       layout: AppGroupConfig.bottomRowLayout ?? .defaults(hasGlobe: AppGroupConfig.lastNeedsInputModeSwitchKey ?? true),
                                       split: false)
        let scale = min(1, cardWidth / max(geometry.width, 200))
        let keys = geometry.letterKeys.map { KeycapPreview.Key(id: $0.id, kind: $0.kind, frame: $0.frame) }
            + geometry.bottom.map {
                KeycapPreview.Key(id: "b.\($0.key.rawValue)", kind: $0.key.nativeKind, frame: $0.visualFrame)
            }
        let barHeight = geometry.metrics.suggestionBarHeight
        let height = barHeight + geometry.height
        VStack(spacing: 0) {
            PreviewDictationBar(effect: effect, isDark: dark)
                .padding(.horizontal, max(6, geometry.metrics.sideMargin))
                .frame(width: geometry.width, height: barHeight)
                .environment(\.keyboardLook, KeyboardLook(theme).dictationBar(effect: effect))
                .environment(\.colorScheme, dark ? .dark : .light)
            KeycapPreview(keys: keys, dark: dark, cornerRadius: geometry.metrics.keyCornerRadius, keyColors: theme.palette)
                .frame(width: geometry.width, height: geometry.height)
        }
        .background(Color(uiColor: KeycapPreviewView.platter(dark: dark)))
        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        .scaleEffect(scale, anchor: .topLeading)
        .frame(width: geometry.width * scale, height: height * scale, alignment: .topLeading)
        .frame(minWidth: 0, maxWidth: .infinity, alignment: .center)
        .background(alignment: .top) {
            Color.clear
                .frame(maxWidth: .infinity)
                .frame(height: 1)
                .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { new in
                    if abs(new - cardWidth) > 0.5 { cardWidth = new }
                }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Preview of the keyboard in \(theme.title)")
        .accessibilityIdentifier("keyColors.preview")
    }
}

/// The keyboard's dictation bar, standing still: ✕, the style chip, the effect, the language chip, ✓.
private struct PreviewDictationBar: View {
    let effect: DictationVisualStyle
    let isDark: Bool
    @Environment(\.keyboardLook) private var look

    var body: some View {
        let colors = InkBarColors(dark: isDark, look: look)
        HStack(spacing: 8) {
            InkRoundButton(kind: .cancel, colors: colors)
            chip("As Said", symbol: "wand.and.stars", width: 92, seed: "style", colors: colors)
            level(colors).frame(maxWidth: .infinity)
            chip("As is", symbol: "globe", width: 58, seed: "language", colors: colors)
            InkRoundButton(kind: .confirm, colors: colors)
        }
    }

    private func chip(_ title: String, symbol: String, width: CGFloat, seed: String, colors: InkBarColors) -> some View {
        HStack(spacing: 4) {
            Image(systemName: symbol).font(.system(size: 11, weight: .semibold))
            Text(title).font(.system(size: 13, weight: .medium)).lineLimit(1).minimumScaleFactor(0.7)
        }
        .foregroundStyle(colors.secondary)
        .padding(.horizontal, 6)
        .frame(width: width, height: 28)
        .background(InkChipBackground(active: false, seed: InkIcon.seed(seed), colors: colors))
    }

    private static let levels: [CGFloat] = [0.2, 0.35, 0.6, 0.9, 0.7, 0.45, 0.8, 1, 0.65, 0.4, 0.55, 0.3, 0.2]

    @ViewBuilder private func level(_ colors: InkBarColors) -> some View {
        switch effect {
        case .scribble:
            InkZigzag(spacing: 7, seed: 3, slant: 0.4)
                .stroke(colors.ink, style: StrokeStyle(lineWidth: 1.6, lineCap: .round, lineJoin: .round))
                .frame(height: 16)
                .padding(.horizontal, 14)
                .clipped()
        case .bars, .dither:
            HStack(spacing: 2.5) {
                ForEach(Self.levels.indices, id: \.self) { i in
                    Capsule().fill(colors.ink).frame(width: 2.5, height: 4 + Self.levels[i] * 18)
                }
            }
        case .glow:
            Capsule()
                .fill(LinearGradient(colors: [.clear, .blue, .purple, .pink, .clear], startPoint: .leading, endPoint: .trailing))
                .frame(height: 5)
                .padding(.horizontal, 6)
        }
    }
}

/// One key per look, its name under it; the chosen one circled in red. Also on the Keyboard Look lesson's card.
struct KeyColorSwatches: View {
    @Binding var selection: KeyColorTheme
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        let dark = colorScheme == .dark
        PickerGrid(items: KeyColorTheme.allCases, columns: 4) { theme in
            PickerTile(title: theme.title, seed: ScribbleKit.seed(for: theme.rawValue), isOn: theme == selection,
                       identifier: "keyColors.\(theme.rawValue)") { selection = theme } picture: {
                swatch(theme, dark: dark).frame(width: 52, height: 40)
            }
        }
    }

    /// A key face in the look's colours ("Aa"), on what lies behind the keys where that matters.
    @ViewBuilder private func swatch(_ theme: KeyColorTheme, dark: Bool) -> some View {
        let seed = ScribbleKit.seed(for: "swatch." + theme.rawValue)
        if let palette = theme.palette, palette.finish == .ink {
            let c = palette.colors(dark: dark)
            ZStack {
                ScribbleRoughRect(seed: seed, cornerRadius: 8, wobble: 0.5, outline: false)
                    .fill(Color(uiColor: c.shadowColor).opacity(0.45))
                    .offset(x: 2, y: 2)
                ScribbleRoughRect(seed: seed, cornerRadius: 8, wobble: 0.5, outline: false)
                    .fill(Color(uiColor: c.faceColor))
                ScribbleRoughRect(seed: seed, cornerRadius: 8, wobble: 0.5, outline: true)
                    .stroke(Color(uiColor: c.outlineColor), style: StrokeStyle(lineWidth: 1.3, lineCap: .round))
                Text("Aa").font(.system(size: 17)).foregroundStyle(Color(uiColor: c.labelColor))
            }
        } else {
            let label = theme.palette?.colors(dark: dark).labelColor ?? NativeKeyboardPalette.label(dark: dark)
            ZStack {
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(Color(uiColor: KeycapPreviewView.platter(dark: dark)))
                    .padding(-3)
                if theme == .glass {
                    GlassFace(tone: .clear, cornerRadius: 7).padding(2)
                } else {
                    RoundedRectangle(cornerRadius: 7, style: .continuous)
                        .fill(Color(uiColor: NativeKeyboardPalette.keyFill(dark: dark)))
                }
                Text("Aa").font(.system(size: 17)).foregroundStyle(Color(uiColor: label))
            }
        }
    }
}

/// Every trail over a few keys of the chosen look.
struct SwipeTrailPicker: View {
    @Binding var selection: SwipeTrailStyle
    let theme: KeyColorTheme
    let dark: Bool

    var body: some View {
        PickerGrid(items: SwipeTrailStyle.allCases, columns: 3) { style in
            PickerTile(title: style.title, seed: ScribbleKit.seed(for: "trail." + style.rawValue), isOn: style == selection,
                       identifier: "swipeTrail.\(style.rawValue)") { selection = style } picture: {
                SwipeTrailPreview(style: style, theme: theme, dark: dark)
                    .frame(width: SwipeTrailPreview.size.width, height: SwipeTrailPreview.size.height)
            }
        }
    }
}

/// Two short rows of keys with a finished swipe across them, drawn by the keyboard's own keycaps and trail.
struct SwipeTrailPreview: View {
    let style: SwipeTrailStyle
    let theme: KeyColorTheme
    let dark: Bool

    static let size = CGSize(width: 88, height: 62)

    static let keys: [KeycapPreview.Key] = {
        let side: CGFloat = 24, gap: CGFloat = 5
        func key(_ letter: String, _ x: CGFloat, _ y: CGFloat) -> KeycapPreview.Key {
            KeycapPreview.Key(id: letter, kind: .character(raw: letter, isTopRowLetter: false),
                              frame: CGRect(x: x, y: y, width: side, height: side + 1))
        }
        return ["w", "e", "r"].enumerated().map { key($1, 3 + CGFloat($0) * (side + gap), 4) }
            + ["s", "d"].enumerated().map { key($1, 17 + CGFloat($0) * (side + gap), 33) }
    }()

    /// From w down to s, over to d and up to r.
    static let points: [CGPoint] = (0...40).map { i in
        let t: CGFloat = CGFloat(i) / 40
        let dip: CGFloat = sin(CGFloat.pi * t)
        let bend: CGFloat = 1 - 0.18 * cos(4 * CGFloat.pi * t)
        let y: CGFloat = 18 + 27 * dip * bend
        return CGPoint(x: 15 + 58 * t, y: y)
    }

    var body: some View {
        KeysWithSwipeTrail(style: style, theme: theme, dark: dark)
            .accessibilityHidden(true)
    }
}

private struct KeysWithSwipeTrail: UIViewRepresentable {
    let style: SwipeTrailStyle
    let theme: KeyColorTheme
    let dark: Bool

    @MainActor final class Coordinator { var trail: (any SwipeTrailing)? }

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeUIView(context: Context) -> KeycapPreviewView {
        let view = KeycapPreviewView()
        context.coordinator.trail = style.makeTrail(scale: 0.62)
        context.coordinator.trail?.attach(to: view)
        context.coordinator.trail?.lies(over: { [weak view] in view?.keyViews ?? [] }, dark: dark)
        return view
    }

    func updateUIView(_ view: KeycapPreviewView, context: Context) {
        let trail = context.coordinator.trail
        trail?.putKeysBack()
        view.update(keys: SwipeTrailPreview.keys, dark: dark, cornerRadius: 6, keyColors: theme.palette, letterSize: 14)
        trail?.showStill(SwipeTrailPreview.points, theme: theme, dark: dark)
    }
}

/// The tiles in equal columns. Not a lazy grid: a row that a short screen (the closed iPhone Duo) only shows after scrolling was
/// drawn there but never listed for accessibility.
private struct PickerGrid<Item: Identifiable, Tile: View>: View {
    let items: [Item]
    let columns: Int
    @ViewBuilder let tile: (Item) -> Tile

    var body: some View {
        Grid(horizontalSpacing: 6, verticalSpacing: 12) {
            ForEach(Array(stride(from: 0, to: items.count, by: columns)), id: \.self) { start in
                GridRow {
                    ForEach(items[start..<min(start + columns, items.count)]) { tile($0) }
                }
            }
        }
    }
}

/// A picture with its name under it; the chosen one circled in red.
private struct PickerTile<Picture: View>: View {
    let title: String
    let seed: Int
    let isOn: Bool
    let identifier: String
    let action: () -> Void
    @ViewBuilder let picture: Picture

    var body: some View {
        Button(action: action) {
            VStack(spacing: 6) {
                picture
                Text(title)
                    .font(ScribbleKit.bodyFont(.subheadline, weight: isOn ? .bold : .regular))
                    .foregroundStyle(isOn ? ScribbleKit.accent : ScribbleKit.ink)
                    .lineLimit(1)
                    .minimumScaleFactor(0.65)
            }
            .padding(.vertical, 6)
            .frame(maxWidth: .infinity, minHeight: 72)
            .background {
                ScribbleRoughRect(seed: seed, cornerRadius: 10, wobble: 0.6, outline: true)
                    .stroke(isOn ? ScribbleKit.accent : Color.clear, style: StrokeStyle(lineWidth: 2.2, lineCap: .round))
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(title)
        .accessibilityAddTraits(isOn ? [.isSelected] : [])
        .accessibilityIdentifier(identifier)
    }
}
