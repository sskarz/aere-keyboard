import SwiftUI
import UIKit

// MARK: - Layout page: Key Colors and Key Flicks

/// "Key Colors" (a live preview of the keys and the palette) and "Key Flicks" on the Layout page. The keyboard re-reads
/// both each time it appears; the Bottom Row editor's preview follows the colours too.
struct KeyLookSettingsSection: View {
    @State private var theme = AppGroupConfig.keyColorTheme
    @State private var flicks = AppGroupConfig.keyFlickPreference
    @Environment(\.colorScheme) private var colorScheme
    private let isFoldable = DeviceModel.isFoldable

    var body: some View {
        StyledSection(title: "Key Colors",
                      footer: "Colours the keys and draws them by hand, like Aere's own buttons. The keyboard's background stays the iPhone's. Applies the next time the keyboard appears.") {
            KeyColorsPreview(theme: theme, dark: colorScheme == .dark)
                .padding(12)
            KeyColorSwatches(selection: $theme)
                .padding(.horizontal, 12)
                .padding(.vertical, 12)
        }
        .onChange(of: theme) { _, new in AppGroupConfig.keyColorTheme = new }

        StyledSection(title: "Key Flicks",
                      footer: "Each letter shows a small number or symbol above it. Pull the key down to type it, as on iPad. A pull that carries on to the key below is still a swipe.") {
            if isFoldable {
                StyledToggleRow(title: "When Unfolded",
                                subtitle: "On the big screen, where the keys are iPad-sized. On to start with.",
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

/// The keyboard's own keycaps at the keyboard's own frames (`PreviewGeometry`), in the chosen colours, scaled to the
/// card. Drawn by `KeycapPreview`, the Bottom Row editor's preview.
private struct KeyColorsPreview: View {
    let theme: KeyColorTheme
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
        KeycapPreview(keys: keys, dark: dark, cornerRadius: geometry.metrics.keyCornerRadius, keyColors: theme.palette)
            .frame(width: geometry.width, height: geometry.height)
            .scaleEffect(scale, anchor: .topLeading)
            .frame(width: geometry.width * scale, height: geometry.height * scale, alignment: .topLeading)
            .frame(minWidth: 0, maxWidth: .infinity, alignment: .center)
            .background(alignment: .top) {
                Color.clear
                    .frame(maxWidth: .infinity)
                    .frame(height: 1)
                    .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { new in
                        if abs(new - cardWidth) > 0.5 { cardWidth = new }
                    }
            }
            .accessibilityElement()
            .accessibilityLabel("Preview of the keys in \(theme.title)")
            .accessibilityIdentifier("keyColors.preview")
    }
}

/// One small hand-drawn key per colour, its name under it; the chosen one circled in red. Also on the Key Colors
/// lesson's card.
struct KeyColorSwatches: View {
    @Binding var selection: KeyColorTheme
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        let dark = colorScheme == .dark
        LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 8), count: 3), spacing: 12) {
            ForEach(KeyColorTheme.allCases) { theme in
                let isOn = theme == selection
                Button { selection = theme } label: {
                    VStack(spacing: 6) {
                        swatch(theme, dark: dark)
                            .frame(width: 52, height: 40)
                        Text(theme.title)
                            .font(ScribbleKit.bodyFont(.subheadline, weight: isOn ? .bold : .regular))
                            .foregroundStyle(isOn ? ScribbleKit.accent : ScribbleKit.ink)
                    }
                    .frame(maxWidth: .infinity, minHeight: 72)
                    .background {
                        ScribbleRoughRect(seed: ScribbleKit.seed(for: theme.rawValue), cornerRadius: 10, wobble: 0.6, outline: true)
                            .stroke(isOn ? ScribbleKit.accent : Color.clear,
                                    style: StrokeStyle(lineWidth: 2.2, lineCap: .round))
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(theme.title)
                .accessibilityAddTraits(isOn ? [.isSelected] : [])
                .accessibilityIdentifier("keyColors.\(theme.rawValue)")
            }
        }
    }

    /// A key face in the theme's colours ("Aa"); the iPhone look as a plain key on the platter.
    @ViewBuilder private func swatch(_ theme: KeyColorTheme, dark: Bool) -> some View {
        let seed = ScribbleKit.seed(for: "swatch." + theme.rawValue)
        if let c = theme.palette?.colors(dark: dark) {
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
            ZStack {
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(Color(uiColor: KeycapPreviewView.platter(dark: dark)))
                    .padding(-3)
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .fill(Color(uiColor: NativeKeyboardPalette.keyFill(dark: dark)))
                Text("Aa").font(.system(size: 17)).foregroundStyle(Color(uiColor: NativeKeyboardPalette.label(dark: dark)))
            }
        }
    }
}
