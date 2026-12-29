import SwiftUI
import UIKit

// MARK: - Scribble: the hand-drawn, animated app style
//
// Scribble grows out of the "Untangle" app icon: a thick black marker scribble (the rambling thought) that
// pulls straight into one clean line ending at a red text cursor, on paper with a faint dot grid and a hard
// checkerboard offset shadow. In the app that becomes: warm paper, marker-ink lines that are a little
// imperfect (deterministic noise, so they never shimmer), checker shadows, one red accent used like the
// cursor, and ink that draws itself on.
//
// Files (all under Aere/Scribble/):
//   ScribbleKit.swift            tokens (colours, metrics, type), noise, textures, paper background, clock
//   ScribbleShapes.swift         ScribblePen geometry + Shapes (rough rect, loop, check, arrow, zigzag, …)
//   ScribbleComponents.swift     cards, rows, headers, titles, buttons, toggle, checkbox, tag, progress line
//   ScribbleAnimations.swift     untangle hero + working indicator, boil, page transitions
//   ScribbleOnboardingArt.swift  one illustration per onboarding step
//   ScribbleGallery.swift        ScribbleGallery + ScribbleOnboardingPreview + DEBUG launch override
//
// ── Component mapping (used by the app's components in ../StyledComponents.swift) ──
//   background ............... ScribblePaperBackground()                (paper + dot grid, ignores safe area)
//   page container ........... ScrollView + LazyVStack(spacing: 28), 16pt gutters, ScribblePaperBackground
//   card ..................... ScribbleCard(seed:) { … }  or  .scribbleCard(seed:)   (rough ink border,
//                              card fill, 4pt checker shadow). Seed = stable per card (e.g. title.hashValue
//                              is NOT stable across launches — use ScribbleKit.seed(for: title)).
//   section .................. ScribbleCardSection(title:footer:) { rows }  (header + card + row dividers)
//   section header ........... ScribbleSectionHeader(title)            (serif italic + red marker underline)
//   section footer ........... Text(…).font(ScribbleKit.bodyFont(.footnote)).foregroundStyle(ScribbleKit.inkSecondary)
//   row ...................... .scribbleRow()  (padding/min height)   ·  between rows: ScribbleRowDivider()
//   row button ............... ScribbleRowButtonStyle()               (ink wash scribble while pressed)
//   icon tile ................ ScribbleIconTile(systemName:accent:)    (symbol inside a hand-drawn loop)
//   chevron .................. ScribbleChevron()
//   page title / hero title .. ScribblePageTitle(text)  ·  font: .scribbleTitleFont(.largeTitle)
//   nav bar fonts ............ ScribbleKit.uiTitleFont(size:textStyle:) (UIKit appearance, serif italic)
//   primary CTA .............. .buttonStyle(ScribblePrimaryButtonStyle(seed:))   (ink face, scribbled red on press)
//   secondary button ......... .buttonStyle(ScribbleSecondaryButtonStyle(seed:))   (seed = its text, or an id where that changes)
//   text button .............. .buttonStyle(ScribbleTextButtonStyle(secondary:))  (underline draws on press)
//   toggle ................... .toggleStyle(ScribbleToggleStyle(seed:))   (track fills with red scribble)
//   choice / selection row ... .scribbleCircled(isSelected)  or ScribbleCheckbox(isOn:seed:)
//   status tag ............... ScribbleTag(text, tone:)                (seed: the row's name where rows share a tag)
//   onboarding progress ...... ScribbleProgressLine(count:current:)    (straight ink = done, red cursor =
//                              here, loops = still to untangle)
//   onboarding page change ... .transition(reduceMotion ? .opacity : AnyTransition(ScribbleRedrawTransition()))
//                              with withAnimation(.easeInOut(duration: 0.6)) — the new page is painted over the old
//   onboarding hero / art .... ScribbleOnboardingArt(step: .welcome / .addKeyboard / .fullAccess /
//                              .dictation / .tryIt)   (.welcome = ScribbleUntangleView(mode: .hero))
//   working / loading ........ ScribbleUntangleView(mode: .working)    (e.g. 44×28)
//   divider (decorative) ..... ScribbleDivider()   (a small loop pulled straight)
//   accent / ink colours ..... ScribbleKit.ink, .inkSecondary, .inkFaint, .accent, .paper, .card
//                              (tint: ScribbleKit.accent; warning text: ScribbleKit.warningText)
//   font design .............. root .fontDesign(ScribbleKit.fontDesign)  (= .rounded); titles/headers use
//                              .scribbleTitleFont() / .scribbleHeadingFont() (New York italic); notes use
//                              .scribbleHandFont() (Noteworthy, ships with iOS) sparingly. Always use these
//                              modifiers, not .font(ScribbleKit.titleFont()) alone: on the iOS 27 SDK an
//                              inherited .fontDesign overrides explicit text-style and custom fonts.
//
// Motion rules: everything animated goes through ScribbleTimeline (TimelineView at ≤30 fps, paused when
// scrolled off screen or the scene is inactive, final/static frame under Reduce Motion). One-shot art stops
// its timeline when done. Boil (line re-seeding) is reserved for hero moments.

enum ScribbleKit {
    // MARK: Colours

    /// A light/dark hex pair; resolves for SwiftUI, UIKit, or a specific colour scheme (Canvas textures).
    struct Swatch: Hashable {
        let light: UInt32
        let dark: UInt32

        var color: Color { Color(uiColor: uiColor) }
        var uiColor: UIColor {
            let light = light, dark = dark
            return UIColor { $0.userInterfaceStyle == .dark ? Swatch.make(dark) : Swatch.make(light) }
        }
        func resolved(_ scheme: ColorScheme) -> UIColor { Swatch.make(scheme == .dark ? dark : light) }

        static func make(_ hex: UInt32, alpha: CGFloat = 1) -> UIColor {
            UIColor(red: CGFloat((hex >> 16) & 0xFF) / 255, green: CGFloat((hex >> 8) & 0xFF) / 255,
                    blue: CGFloat(hex & 0xFF) / 255, alpha: alpha)
        }

        /// Light: warm paper. Dark: ink-dark paper (chalk on slate).
        static let paper = Swatch(light: 0xF7F5EF, dark: 0x141413)
        /// Card / raised paper.
        static let card = Swatch(light: 0xFFFDF8, dark: 0x1D1D1B)
        /// Marker ink (chalk in dark).
        static let ink = Swatch(light: 0x151515, dark: 0xF2F0E8)
        /// Secondary text. ≥ 6:1 on paper in both modes.
        static let inkSecondary = Swatch(light: 0x5B5953, dark: 0xA8A59C)
        /// Faint ink for "still tangled" threads, dividers and dot grids (decorative only, not text).
        static let inkFaint = Swatch(light: 0xBDB9AF, dark: 0x4D4B46)
        /// The cursor red. ≥ 5:1 on paper in both modes.
        static let accent = Swatch(light: 0xC92A2A, dark: 0xFF6B6B)
        /// Warning text (≥ 4.5:1).
        static let warningText = Swatch(light: 0xA35400, dark: 0xFFA94D)
        /// Dot grid on the page.
        static let dots = Swatch(light: 0xD9D5CB, dark: 0x2E2D2A)
    }

    static let paper = Swatch.paper.color
    static let card = Swatch.card.color
    static let ink = Swatch.ink.color
    static let inkSecondary = Swatch.inkSecondary.color
    static let inkFaint = Swatch.inkFaint.color
    static let accent = Swatch.accent.color
    static let warningText = Swatch.warningText.color

    // MARK: Metrics

    /// Card and control outlines.
    static let line: CGFloat = 1.75
    /// Row dividers, faint threads.
    static let hairline: CGFloat = 1.1
    /// Marker strokes (underlines, circles, checks).
    static let marker: CGFloat = 2.6
    /// Hard offset of the checkerboard shadow.
    static let shadowOffset: CGFloat = 4
    /// Checkerboard cell (points). 1.5pt reads as print texture, not grey.
    static let checkerCell: CGFloat = 1.5
    static let cornerRadius: CGFloat = 12
    /// Typical wobble of a hand-drawn edge (points).
    static let wobble: CGFloat = 0.9

    // MARK: Type

    /// Root font design (SF Rounded: friendly like a felt-tip, still crisp).
    static let fontDesign: Font.Design = .rounded

    /// Page and hero titles: New York italic — the most "written" of the system faces.
    static func titleFont(_ style: Font.TextStyle = .largeTitle, weight: Font.Weight = .bold) -> Font {
        .system(style, design: .serif, weight: weight).italic()
    }

    /// Section headers.
    static func headingFont(_ style: Font.TextStyle = .title3) -> Font {
        .system(style, design: .serif, weight: .semibold).italic()
    }

    static func bodyFont(_ style: Font.TextStyle = .body, weight: Font.Weight = .regular) -> Font {
        .system(style, design: .rounded, weight: weight)
    }

    /// Handwriting (Noteworthy ships with iOS). Use sparingly: annotations and spoken words in art.
    static func handFont(_ size: CGFloat, relativeTo style: Font.TextStyle = .body) -> Font {
        .custom("Noteworthy-Bold", size: size, relativeTo: style)
    }

    /// Fixed-size handwriting for drawings (decorative text that must not reflow the art).
    static func handFont(fixed size: CGFloat) -> Font { .custom("Noteworthy-Bold", fixedSize: size) }

    /// Serif italic UIFont for navigation bars (scaled for Dynamic Type).
    static func uiTitleFont(size: CGFloat, weight: UIFont.Weight = .bold, textStyle: UIFont.TextStyle = .headline) -> UIFont {
        let base = UIFont.systemFont(ofSize: size, weight: weight)
        var descriptor = base.fontDescriptor.withDesign(.serif) ?? base.fontDescriptor
        descriptor = descriptor.withSymbolicTraits(descriptor.symbolicTraits.union(.traitItalic)) ?? descriptor
        return UIFontMetrics(forTextStyle: textStyle).scaledFont(for: UIFont(descriptor: descriptor, size: size))
    }

    /// Rounded UIFont for UIKit body text in this style.
    static func uiBodyFont(size: CGFloat, weight: UIFont.Weight = .regular, textStyle: UIFont.TextStyle = .body) -> UIFont {
        let base = UIFont.systemFont(ofSize: size, weight: weight)
        let descriptor = base.fontDescriptor.withDesign(.rounded) ?? base.fontDescriptor
        return UIFontMetrics(forTextStyle: textStyle).scaledFont(for: UIFont(descriptor: descriptor, size: size))
    }

    // NOTE: an environment `.fontDesign(_:)` (e.g. the root's `.rounded`) overrides the design of explicit
    // text-style fonts *and* custom fonts on the iOS 27 SDK. Use the `.scribbleTitleFont()` /
    // `.scribbleHeadingFont()` / `.scribbleHandFont()` view modifiers, which pin the design locally.

    // MARK: Seeds

    /// A seed that is stable across launches (unlike `hashValue`), e.g. from a section title.
    static func seed(for text: String) -> Int {
        var h: UInt64 = 0xCBF29CE484222325
        for b in text.utf8 { h = (h ^ UInt64(b)) &* 0x100000001B3 }
        return Int(truncatingIfNeeded: h & 0x7FFF_FFFF)
    }
}

extension View {
    /// Serif italic title font, pinned against an inherited `.fontDesign`.
    func scribbleTitleFont(_ style: Font.TextStyle = .largeTitle, weight: Font.Weight = .bold) -> some View {
        font(ScribbleKit.titleFont(style, weight: weight)).fontDesign(.serif)
    }

    /// Serif italic heading font, pinned against an inherited `.fontDesign`.
    func scribbleHeadingFont(_ style: Font.TextStyle = .title3) -> some View {
        font(ScribbleKit.headingFont(style)).fontDesign(.serif)
    }

    /// Handwriting (Noteworthy), pinned against an inherited `.fontDesign`.
    func scribbleHandFont(_ size: CGFloat, relativeTo style: Font.TextStyle = .body) -> some View {
        font(ScribbleKit.handFont(size, relativeTo: style)).fontDesign(nil)
    }
}

// MARK: - Deterministic noise

/// Seeded hash + smooth value noise. Same inputs → same wobble, so lines never shimmer between frames.
enum ScribbleNoise {
    /// Uniform in -1...1.
    static func hash(_ n: Int, _ seed: Int) -> Double {
        var x = UInt64(bitPattern: Int64(n)) &* 0x9E3779B97F4A7C15
        x ^= UInt64(bitPattern: Int64(seed)) &* 0xBF58476D1CE4E5B9
        x ^= x >> 30; x = x &* 0xBF58476D1CE4E5B9
        x ^= x >> 27; x = x &* 0x94D049BB133111EB
        x ^= x >> 31
        return Double(x >> 11) / Double(UInt64(1) << 53) * 2 - 1
    }

    /// Smooth 1-D value noise in about -1...1.
    static func value(_ x: Double, seed: Int) -> Double {
        let i = Int(floor(x))
        let f = x - floor(x)
        let u = f * f * (3 - 2 * f)
        return hash(i, seed) * (1 - u) + hash(i + 1, seed) * u
    }

    /// Two octaves: a slow bend plus a little hand tremor.
    static func wobble(_ x: Double, seed: Int) -> Double {
        value(x, seed: seed) * 0.78 + value(x * 2.7 + 17.3, seed: seed &+ 101) * 0.22
    }
}

// MARK: - Textures (checkerboard shadow, dot grid)

@MainActor
enum ScribbleTexture {
    private static var cache: [String: UIImage] = [:]

    /// 2×2-cell checkerboard tile in `color`, one cell = `cell` points.
    static func checker(_ color: UIColor, cell: CGFloat = ScribbleKit.checkerCell, scale: CGFloat) -> UIImage {
        let key = "c\(color.hashKey)-\(cell)-\(scale)"
        if let image = cache[key] { return image }
        let format = UIGraphicsImageRendererFormat()
        format.scale = scale
        format.opaque = false
        let image = UIGraphicsImageRenderer(size: CGSize(width: cell * 2, height: cell * 2), format: format).image { ctx in
            color.setFill()
            ctx.fill(CGRect(x: 0, y: 0, width: cell, height: cell))
            ctx.fill(CGRect(x: cell, y: cell, width: cell, height: cell))
        }
        cache[key] = image
        return image
    }

    /// One round dot per `spacing` tile.
    static func dots(_ color: UIColor, spacing: CGFloat = 18, dot: CGFloat = 1.6, scale: CGFloat) -> UIImage {
        let key = "d\(color.hashKey)-\(spacing)-\(dot)-\(scale)"
        if let image = cache[key] { return image }
        let format = UIGraphicsImageRendererFormat()
        format.scale = scale
        format.opaque = false
        let image = UIGraphicsImageRenderer(size: CGSize(width: spacing, height: spacing), format: format).image { ctx in
            color.setFill()
            let o = (spacing - dot) / 2
            ctx.cgContext.fillEllipse(in: CGRect(x: o, y: o, width: dot, height: dot))
        }
        cache[key] = image
        return image
    }

    static func checkerPaint(_ scheme: ColorScheme, scale: CGFloat, swatch: ScribbleKit.Swatch = .ink,
                             cell: CGFloat = ScribbleKit.checkerCell) -> ImagePaint {
        ImagePaint(image: Image(uiImage: checker(swatch.resolved(scheme), cell: cell, scale: scale)), scale: 1)
    }
}

private extension UIColor {
    var hashKey: String {
        var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
        getRed(&r, green: &g, blue: &b, alpha: &a)
        return "\(Int(r * 255))-\(Int(g * 255))-\(Int(b * 255))-\(Int(a * 255))"
    }
}

// MARK: - Paper background

/// Warm paper with a faint dot grid (ink-dark paper in dark mode). Ignores safe areas.
struct ScribblePaperBackground: View {
    var showsDots = true
    @Environment(\.colorScheme) private var scheme
    @Environment(\.displayScale) private var displayScale

    var body: some View {
        ScribbleKit.paper
            .overlay {
                if showsDots {
                    Rectangle().fill(ImagePaint(
                        image: Image(uiImage: ScribbleTexture.dots(ScribbleKit.Swatch.dots.resolved(scheme), scale: displayScale)),
                        scale: 1))
                }
            }
            .ignoresSafeArea()
            .accessibilityHidden(true)
    }
}

// MARK: - Clock (all motion goes through here)

struct ScribbleClock {
    /// Seconds since the view appeared (or the one-shot's end time when static).
    var time: Double
    /// True under Reduce Motion: draw the composed final frame, no motion.
    var isStatic: Bool
}

/// TimelineView wrapper with the Scribble motion rules: modest frame rate, paused off screen / in background,
/// a static frame under Reduce Motion, and one-shot timelines that stop (or drop to `holdFPS`) when done.
struct ScribbleTimeline<Content: View>: View {
    var fps: Double
    var duration: Double?
    var holdFPS: Double?
    private let content: (ScribbleClock) -> Content

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.scenePhase) private var scenePhase
    @State private var start = Date()
    @State private var isVisible = true
    @State private var finished = false

    init(fps: Double = 30, duration: Double? = nil, holdFPS: Double? = nil,
         @ViewBuilder content: @escaping (ScribbleClock) -> Content) {
        self.fps = fps
        self.duration = duration
        self.holdFPS = holdFPS
        self.content = content
    }

    var body: some View {
        Group {
            if reduceMotion {
                content(ScribbleClock(time: duration ?? 0, isStatic: true))
            } else if finished, holdFPS == nil {
                content(ScribbleClock(time: duration ?? 0, isStatic: false))
            } else {
                let rate = finished ? (holdFPS ?? fps) : fps
                TimelineView(.animation(minimumInterval: 1 / rate, paused: !isVisible || scenePhase == .background)) { timeline in
                    content(ScribbleClock(time: max(0, timeline.date.timeIntervalSince(start)), isStatic: false))
                }
            }
        }
        .onScrollVisibilityChange(threshold: 0.02) { isVisible = $0 }
        .onAppear {
            start = Date()
            finished = false
        }
        .task(id: start) {
            guard let duration, !reduceMotion else { return }
            try? await Task.sleep(for: .seconds(duration))
            if !Task.isCancelled { finished = true }
        }
    }
}

/// Easing helpers for timeline-driven drawings.
enum ScribbleEase {
    /// 0…1 progress of a segment that starts at `start` and lasts `duration`, eased in-out.
    static func segment(_ t: Double, _ start: Double, _ duration: Double) -> Double {
        smooth(min(1, max(0, (t - start) / duration)))
    }

    /// Linear 0…1 progress (pen speed is roughly constant while drawing).
    static func linear(_ t: Double, _ start: Double, _ duration: Double) -> Double {
        min(1, max(0, (t - start) / duration))
    }

    static func smooth(_ x: Double) -> Double { x * x * (3 - 2 * x) }
    static func easeOut(_ x: Double) -> Double { 1 - (1 - x) * (1 - x) }
    static func easeIn(_ x: Double) -> Double { x * x }
}
