import SwiftUI
import UIKit

// Components every screen is built from (`StyledPage`, `StyledSection`, `StyledToggleRow`, `IconTile`,
// `HeroHeader`, `.primaryCTAStyle(seed:)`, …). They draw the app's one look, Scribble: warm paper with a dot grid,
// marker ink that is a little imperfect (deterministic, so it never shimmers), hard checkerboard shadows, one
// cursor red, and ink that draws itself on. The drawing itself lives in the kit in Aere/Scribble/
// (see the mapping at the top of ScribbleKit.swift); screens use these components so they never reach into it.
//
// Fonts: the root sets `.fontDesign(.rounded)`. On the iOS 27 SDK that environment value overrides explicit
// text-style and custom fonts, so serif-italic titles/headers use the kit's `.scribbleTitleFont()` /
// `.scribbleHeadingFont()` modifiers, which pin the design locally.
//
// Motion: every animation runs through `ScribbleTimeline` (≤ 30 fps, paused off screen / in the background,
// static composed frame under Reduce Motion). Nothing here is translucent, so Reduce Transparency needs nothing
// extra.

// MARK: - Colours

extension ShapeStyle where Self == Color {
    /// Primary text.
    static var ink: Color { ScribbleKit.ink }
    /// Secondary text (≥ 4.5:1 on paper).
    static var inkSecondary: Color { ScribbleKit.inkSecondary }
    /// Accent: links, checkmarks, destructive actions.
    static var brandAccent: Color { ScribbleKit.accent }
    /// Warning text (≥ 4.5:1 on paper).
    static var warningText: Color { ScribbleKit.warningText }
}

/// Inset of free-form content (status card, Try It field) inside a card.
let styledCardPadding: CGFloat = 16

// MARK: - Root styling

extension View {
    /// Applied once at the root (and on full-screen covers): font design and tint.
    func appStyle() -> some View {
        fontDesign(ScribbleKit.fontDesign)
            .tint(ScribbleKit.accent)
    }
}

enum NavigationBarStyling {
    /// Opaque paper bar with a faint ink line and serif-italic titles; large titles sit on the page's own paper.
    /// Takes effect for bars created afterwards, so call it before the first view appears.
    @MainActor
    static func apply() {
        let bar = UINavigationBar.appearance()
        let ink = ScribbleKit.Swatch.ink.uiColor
        let title = ScribbleKit.uiTitleFont(size: 18, weight: .semibold, textStyle: .headline)
        let large = ScribbleKit.uiTitleFont(size: 34, weight: .bold, textStyle: .largeTitle)
        let body = ScribbleKit.uiBodyFont(size: 17, weight: .medium)

        func style(_ appearance: UINavigationBarAppearance) {
            appearance.titleTextAttributes = [.font: title, .foregroundColor: ink]
            appearance.largeTitleTextAttributes = [.font: large, .foregroundColor: ink]
            appearance.backButtonAppearance.normal.titleTextAttributes = [.font: body, .foregroundColor: ink]
            appearance.buttonAppearance.normal.titleTextAttributes = [.font: body, .foregroundColor: ink]
        }

        let standard = UINavigationBarAppearance()
        standard.configureWithOpaqueBackground()
        standard.backgroundColor = ScribbleKit.Swatch.paper.uiColor
        standard.shadowColor = ScribbleKit.Swatch.inkFaint.uiColor
        style(standard)

        let edge = UINavigationBarAppearance()
        edge.configureWithTransparentBackground()
        style(edge)

        bar.standardAppearance = standard
        bar.compactAppearance = standard
        bar.scrollEdgeAppearance = edge
        bar.compactScrollEdgeAppearance = edge
        bar.tintColor = ink
    }
}

extension EnvironmentValues {
    /// Set by onboarding, which draws the paper once behind every step, so each step's page skips its own.
    @Entry var sharedPageBackground = false
}

// MARK: - Page

/// A scrolling settings page: sections stacked on dot-grid paper, with room for the checker shadows.
struct StyledPage<Content: View>: View {
    var title: String?
    var largeTitle = false
    var maxWidth: CGFloat = 680
    @ViewBuilder var content: Content
    @Environment(\.sharedPageBackground) private var sharedBackground

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 26) {
                content
            }
            .padding(.horizontal, 16)
            .padding(.top, 12)
            .padding(.bottom, 36)
            .frame(maxWidth: maxWidth)
            .frame(maxWidth: .infinity)
        }
        .background {
            if !sharedBackground { ScribblePaperBackground() }
        }
        .scrollDismissesKeyboard(.interactively)
        .modifier(OptionalNavigationTitle(title: title, large: largeTitle))
    }
}

private struct OptionalNavigationTitle: ViewModifier {
    var title: String?
    var large: Bool

    func body(content: Content) -> some View {
        if let title {
            content
                .navigationTitle(title)
                .navigationBarTitleDisplayMode(large ? .large : .inline)
        } else {
            content
        }
    }
}

// MARK: - Sections and rows

/// Semantic tone of a section: warnings get warning-orange headers, developer sections a quieter grey.
enum SectionTone {
    case normal
    case warning
    case developer
}

/// A group of rows: serif-italic header with a marker stroke, a rough ink card with hand-drawn dividers between
/// rows, and the footer below.
struct StyledSection<Content: View>: View {
    var title: String?
    var footer: String?
    var tone: SectionTone = .normal
    /// What the card is drawn from when it has no title, or a footer that changes.
    var seed: String?
    @ViewBuilder var content: Content

    private var headerColor: Color {
        switch tone {
        case .normal: ScribbleKit.ink
        case .warning: ScribbleKit.warningText
        case .developer: ScribbleKit.inkSecondary
        }
    }

    private var markColor: Color {
        switch tone {
        case .normal: ScribbleKit.accent
        case .warning: ScribbleKit.warningText
        case .developer: ScribbleKit.inkFaint
        }
    }

    var body: some View {
        let seed = ScribbleKit.seed(for: self.seed ?? title ?? footer ?? "section")
        VStack(alignment: .leading, spacing: 12) {
            if let title {
                ScribbleSectionHeader(title, color: headerColor, markColor: markColor)
                    .padding(.leading, 4)
            }
            VStack(alignment: .leading, spacing: 0) {
                Group(subviews: content) { subviews in
                    ForEach(Array(subviews.enumerated()), id: \.element.id) { index, subview in
                        if index > 0 {
                            ScribbleRowDivider(seed: seed &+ index).padding(.horizontal, 14)
                        }
                        subview
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading) // every card as wide as the page
            .scribbleCard(seed: seed)
            if let footer {
                Text(footer)
                    .font(.footnote)
                    .foregroundStyle(ScribbleKit.inkSecondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, 6)
            }
        }
    }
}

/// Row insets inside a section.
private struct RowPadding: ViewModifier {
    func body(content: Content) -> some View {
        content
            .padding(.horizontal, 16)
            .padding(.vertical, 12)
            .frame(maxWidth: .infinity, minHeight: 48, alignment: .leading)
    }
}

extension View {
    func rowPadding() -> some View { modifier(RowPadding()) }
    /// Pressed look of tappable rows (`Button` / `NavigationLink`): an ink wash scribble.
    func styledRowButton() -> some View { buttonStyle(ScribbleRowButtonStyle()) }
}

/// The selected page in the split view sidebar: a faint red wash and the cursor at the leading edge.
private struct RowSelectionBackground: View {
    var isSelected: Bool

    var body: some View {
        if isSelected {
            ZStack(alignment: .leading) {
                ScribbleZigzag(spacing: 8, seed: 5, slant: 0.25)
                    .stroke(ScribbleKit.accent.opacity(0.14), style: StrokeStyle(lineWidth: 5, lineCap: .round, lineJoin: .round))
                    .clipped()
                RoundedRectangle(cornerRadius: 1)
                    .fill(ScribbleKit.accent)
                    .frame(width: 3)
                    .padding(.vertical, 10)
                    .padding(.leading, 4)
            }
            .accessibilityHidden(true)
        }
    }
}

// MARK: - Icons

/// Row icon: an ink symbol inside a hand-drawn loop (the microphone in the cursor red). Scales with Dynamic Type;
/// hidden from VoiceOver.
struct IconTile: View {
    var systemName: String

    var body: some View {
        ScribbleIconTile(systemName: systemName, accent: systemName.hasPrefix("mic"))
            .accessibilityHidden(true)
    }
}

/// Icon + title (+ subtitle) + chevron: the navigation row.
struct NavRowLabel: View {
    var title: String
    var systemImage: String
    var subtitle: String?
    var showsChevron = true
    var isSelected = false

    var body: some View {
        HStack(spacing: 12) {
            IconTile(systemName: systemImage)
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.body).foregroundStyle(.ink)
                if let subtitle {
                    Text(subtitle).font(.footnote).foregroundStyle(.inkSecondary)
                }
            }
            Spacer(minLength: 8)
            if showsChevron {
                RowChevron()
            }
        }
        .rowPadding()
        .background { RowSelectionBackground(isSelected: isSelected) }
        .contentShape(Rectangle())
    }
}

/// Trailing chevron for custom link rows.
struct RowChevron: View {
    var body: some View { ScribbleChevron() }
}

// MARK: - Toggles

/// Toggle row with an optional subtitle; the whole row is the control (UI tests look up `app.switches[id]`,
/// then `app.buttons[id]`).
struct StyledToggleRow: View {
    var title: String
    var subtitle: String?
    @Binding var isOn: Bool
    var identifier: String

    var body: some View {
        Toggle(isOn: $isOn) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.body).foregroundStyle(.ink)
                if let subtitle {
                    Text(subtitle).font(.footnote).foregroundStyle(.inkSecondary)
                }
            }
        }
        .toggleStyle(ScribbleToggleStyle(seed: title))
        .rowPadding()
        .accessibilityIdentifier(identifier)
    }
}

// MARK: - Buttons

extension View {
    /// The main call to action (onboarding Continue, status card action): ink face, scribbled red on press. `seed`: its
    /// text, or an id where the text changes.
    func primaryCTAStyle(seed: String, fullWidth: Bool = true) -> some View {
        buttonStyle(ScribblePrimaryButtonStyle(seed: seed, fullWidth: fullWidth))
    }

    /// Secondary action (Copy, Clean Up…).
    func secondaryButtonStyle(seed: String, compact: Bool = false) -> some View {
        buttonStyle(ScribbleSecondaryButtonStyle(seed: seed, compact: compact))
    }

    /// Text-only action such as "Not Now"; the underline draws on press.
    func textButtonStyle(secondary: Bool = false) -> some View {
        buttonStyle(ScribbleTextButtonStyle(secondary: secondary))
    }

    /// A rough ink outline on paper around a multi-line text input inside a row.
    func styledInputField(seed: String) -> some View {
        modifier(InputFieldModifier(seed: ScribbleKit.seed(for: seed)))
    }
}

private struct InputFieldModifier: ViewModifier {
    let seed: Int

    func body(content: Content) -> some View {
        content
            .padding(8)
            .background {
                ZStack {
                    ScribbleRoughRect(seed: seed, cornerRadius: 9, wobble: 0.6, outline: false, anchored: true).fill(ScribbleKit.paper)
                    ScribbleRoughRect(seed: seed, cornerRadius: 9, wobble: 0.6, outline: true, anchored: true)
                        .stroke(ScribbleKit.ink, style: StrokeStyle(lineWidth: 1.3, lineCap: .round))
                }
                .accessibilityHidden(true)
            }
    }
}

// MARK: - Tags

/// "Allowed" / "Off" / "Not asked" tag, always paired with a symbol (never colour alone).
struct StatusTag: View {
    typealias Tone = ScribbleTag.Tone
    var text: String
    var tone: Tone
    /// The row's name, where rows can carry the same tag.
    var seed: String?

    var body: some View {
        ScribbleTag(text, tone: tone, symbol: symbol, seed: seed)
            .accessibilityElement(children: .combine)
    }

    private var symbol: String {
        switch tone {
        case .ok: return "checkmark"
        case .warning: return "exclamationmark"
        case .neutral: return "minus"
        }
    }
}

extension PermissionState {
    var tagText: String {
        switch self {
        case .granted: return "Allowed"
        case .denied: return "Off"
        case .notDetermined: return "Not asked"
        }
    }

    var tagTone: StatusTag.Tone { self == .granted ? .ok : (self == .denied ? .warning : .neutral) }
}

// MARK: - Choice menu

/// "Title ···· Value ⌄" row that opens a menu of options. One accessibility element with `identifier`.
struct StyledChoiceRow<Option: Hashable & Identifiable>: View {
    var title: String
    var options: [Option]
    var optionTitle: (Option) -> String
    @Binding var selection: Option
    var identifier: String

    var body: some View {
        Menu {
            Picker(title, selection: $selection) {
                ForEach(options) { option in
                    Text(optionTitle(option)).tag(option)
                }
            }
        } label: {
            HStack(spacing: 12) {
                Text(title).font(.body).foregroundStyle(.ink)
                Spacer(minLength: 8)
                value(optionTitle(selection))
            }
            .rowPadding()
            .contentShape(Rectangle())
        }
        .accessibilityLabel(title)
        .accessibilityValue(optionTitle(selection))
        .accessibilityIdentifier(identifier)
    }

    /// The current value in a rough ink chip.
    private func value(_ text: String) -> some View {
        HStack(spacing: 6) {
            Text(text).font(ScribbleKit.bodyFont(.subheadline, weight: .semibold))
            Image(systemName: "chevron.up.chevron.down").font(.caption2.weight(.bold))
        }
        .foregroundStyle(ScribbleKit.ink)
        .padding(.horizontal, 10)
        .padding(.vertical, 5)
        .background {
            ScribbleRoughRect(seed: ScribbleKit.seed(for: title), cornerRadius: 9, wobble: 0.6, outline: true)
                .stroke(ScribbleKit.ink, style: StrokeStyle(lineWidth: 1.4, lineCap: .round))
        }
    }
}

// MARK: - Step number

/// Numbered checklist bullet (onboarding): serif-italic number in a hand-drawn loop; done = an ink blob with
/// paper text.
struct StepNumber: View {
    var number: Int
    var done: Bool
    @ScaledMetric(relativeTo: .body) private var size: CGFloat = 30

    var body: some View {
        Text("\(number)")
            .scribbleTitleFont(.subheadline, weight: .semibold)
            .foregroundStyle(done ? ScribbleKit.paper : ScribbleKit.ink)
            .frame(width: size, height: size)
            .background {
                if done {
                    ScribbleBlob(seed: number).fill(ScribbleKit.ink)
                } else {
                    ScribbleLoop(seed: number, extraTurn: 0.1)
                        .stroke(ScribbleKit.ink, style: StrokeStyle(lineWidth: 1.4, lineCap: .round))
                }
            }
    }
}

// MARK: - Progress

/// Download progress: a rough ink outline that fills with scribbled hatching from the left.
struct StyledProgressBar: View {
    var value: Double
    /// What is loading: its box is drawn from it.
    var seed: String
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @ScaledMetric(relativeTo: .body) private var height: CGFloat = 12

    var body: some View {
        let value = min(max(value, 0), 1), seed = ScribbleKit.seed(for: self.seed)
        GeometryReader { proxy in
            ZStack(alignment: .leading) {
                ScribbleRoughRect(seed: seed, cornerRadius: 5, wobble: 0.5, outline: false).fill(ScribbleKit.card)
                ScribbleZigzag(spacing: 4, seed: 5, slant: 0.5)
                    .stroke(ScribbleKit.ink, style: StrokeStyle(lineWidth: 1.6, lineCap: .round, lineJoin: .round))
                    .frame(width: proxy.size.width * value)
                    .clipShape(Rectangle())
                ScribbleRoughRect(seed: seed, cornerRadius: 5, wobble: 0.5, outline: true)
                    .stroke(ScribbleKit.ink, style: StrokeStyle(lineWidth: 1.4, lineCap: .round))
            }
        }
        .frame(height: height)
        .animation(reduceMotion ? nil : .smooth(duration: 0.4), value: value)
        .accessibilityElement()
        .accessibilityLabel("Download progress")
        .accessibilityValue("\(Int(value * 100)) percent")
    }
}

// MARK: - Activity

/// Small "working" indicator (Cleaning Up…, downloads): Scribble's untangling coil.
struct StyledActivityIndicator: View {
    var body: some View {
        ScribbleUntangleView(mode: .working, showsShadow: false).frame(width: 30, height: 22)
    }
}

// MARK: - Hero

/// Which onboarding story the hero illustrates.
enum HeroIllustration: Hashable {
    /// Speaking turns into clean text: the app's story (onboarding welcome, About).
    case welcome
    case addKeyboard
    case fullAccess
    case dictation
    case tryIt(active: Bool)
    /// The speech model step: the loop draws itself round as the download goes (nil = not started).
    case download(progress: Double?, done: Bool)
}

/// Centred art + serif-italic title with a marker swoosh + secondary body (onboarding, About). The art is the
/// step's ink illustration, or `symbol` in a hand-drawn loop when there is no `illustration`.
struct HeroHeader: View {
    var title: String
    var subtitle: String?
    var symbol: String
    var artHeight: CGFloat = 170
    var illustration: HeroIllustration?

    var body: some View {
        VStack(spacing: 14) {
            art
            ScribblePageTitle(title, alignment: .center)
                .fixedSize(horizontal: false, vertical: true)
            if let subtitle {
                Text(subtitle)
                    .font(.body)
                    .foregroundStyle(ScribbleKit.inkSecondary)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .frame(maxWidth: .infinity)
        .padding(.top, 4)
    }

    @ViewBuilder private var art: some View {
        switch illustration {
        case .welcome: ScribbleOnboardingArt(step: .welcome, height: artHeight)
        case .addKeyboard: ScribbleOnboardingArt(step: .addKeyboard, height: artHeight)
        case .fullAccess: ScribbleOnboardingArt(step: .fullAccess, height: artHeight)
        case .dictation: ScribbleOnboardingArt(step: .dictation, height: artHeight)
        case .tryIt: ScribbleOnboardingArt(step: .tryIt, height: artHeight)
        case .download(let progress, let done): HeroDownloadArt(progress: progress, done: done, height: artHeight)
        case nil: HeroSymbolArt(symbol: symbol, height: artHeight)
        }
    }
}

/// The speech model step's art: a waveform in a hand-drawn blob. Before the download a faint loop circles it; while
/// it downloads the ink loop draws itself round with the progress; once it's in, a red tick.
private struct HeroDownloadArt: View {
    var progress: Double?
    var done: Bool
    var height: CGFloat
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let side = min(height * 0.8, 140)
        let drawn = done ? 1 : (progress ?? 0)
        ZStack {
            ScribbleCheckerShadow(shape: ScribbleBlob(seed: 12), offset: 6)
            ScribbleBlob(seed: 12).fill(ScribbleKit.card)
            ScribbleLoop(seed: 12, extraTurn: 0.14)
                .stroke(ScribbleKit.inkFaint, style: StrokeStyle(lineWidth: 2, lineCap: .round, dash: [4, 6]))
            ScribbleLoop(seed: 12, extraTurn: 0.14)
                .trim(from: 0, to: drawn)
                .stroke(ScribbleKit.ink, style: StrokeStyle(lineWidth: 3, lineCap: .round))
            Image(systemName: "waveform")
                .font(.system(size: side * 0.36, weight: .semibold))
                .foregroundStyle(ScribbleKit.ink)
            if done {
                ScribbleCheckShape(seed: 4)
                    .stroke(ScribbleKit.accent, style: StrokeStyle(lineWidth: 3.2, lineCap: .round, lineJoin: .round))
                    .frame(width: side * 0.3, height: side * 0.24)
                    .offset(x: side * 0.38, y: -side * 0.36)
            } else if progress == nil {
                Image(systemName: "arrow.down")
                    .font(.system(size: side * 0.16, weight: .bold))
                    .foregroundStyle(ScribbleKit.accent)
                    .offset(x: side * 0.4, y: -side * 0.36)
            }
        }
        .frame(width: side, height: side)
        .frame(maxWidth: .infinity)
        .frame(height: height)
        .animation(reduceMotion ? nil : .smooth(duration: 0.5), value: drawn)
        .accessibilityHidden(true)
    }
}

/// Fallback hero art: the SF Symbol inside a big hand-drawn loop that draws itself on, with a checker shadow.
private struct HeroSymbolArt: View {
    var symbol: String
    var height: CGFloat
    @State private var drawn = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let side = min(height * 0.8, 140)
        ZStack {
            ScribbleCheckerShadow(shape: ScribbleBlob(seed: 8), offset: 6)
            ScribbleBlob(seed: 8).fill(ScribbleKit.card)
            ScribbleLoop(seed: 8, extraTurn: 0.14)
                .trim(from: 0, to: drawn ? 1 : 0)
                .stroke(ScribbleKit.ink, style: StrokeStyle(lineWidth: 3, lineCap: .round))
            Image(systemName: symbol)
                .font(.system(size: side * 0.4, weight: .semibold))
                .foregroundStyle(ScribbleKit.ink)
        }
        .frame(width: side, height: side)
        .frame(maxWidth: .infinity)
        .frame(height: height)
        .accessibilityHidden(true)
        .onAppear {
            if reduceMotion { drawn = true } else { withAnimation(.easeOut(duration: 0.7)) { drawn = true } }
        }
    }
}
