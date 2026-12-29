import UIKit

// MARK: - Looks (Settings › Appearance › Keyboard Look)

/// The keyboard's look. `.standard`, the default, draws the iPhone keys exactly as before (no extra layers at all).
///
/// - `.black` and `.glass` are looks of the whole keyboard: the bar, the panels and the callouts follow
///   (`KeyboardChrome`), and Black also paints the background (`KeyboardBackdrop`).
/// - The colours are looks of the keys only, drawn with Aere's hand-drawn ink edges and hatched shadow; the background
///   stays the system's own platter in light and dark, and the bar and panels stay as in the iPhone look.
///
/// The palette idea (keys in a colour of their own on the system glass, one recipe per colour, a return key in an
/// action colour) follows Hex's Key colors lab (`KeyboardTheme.swift`, MIT); the colours are Aere's own (the app's
/// paper, ink and cursor red, `ScribbleKit.Swatch`).
enum KeyColorTheme: String, CaseIterable, Identifiable, Sendable {
    /// The iPhone look (default).
    case standard
    /// Pure black behind charcoal keys with white letters, in light mode too (OLED screens).
    case black
    /// Translucent keys and controls with a bright rim.
    case glass
    /// Aere's cards: warm paper faces with ink letters and an ink edge (slate and chalk in dark).
    case card
    /// The app's main button: ink faces with paper letters.
    case ink
    /// The cursor red.
    case red
    /// Fountain-pen blue.
    case blue
    /// Moss green.
    case green

    var id: String { rawValue }

    var title: String {
        switch self {
        case .standard: return "iPhone"
        case .black: return "Black"
        case .glass: return "Liquid Glass"
        case .card: return "Paper"
        case .ink: return "Ink"
        case .red: return "Red"
        case .blue: return "Blue"
        case .green: return "Green"
        }
    }

    /// The colours, or nil for the iPhone look.
    var palette: KeyColorPalette? {
        switch self {
        case .standard: return nil
        case .black: return .black
        case .glass: return .glass
        case .card: return .card
        case .ink: return .ink
        case .red: return .red
        case .blue: return .blue
        case .green: return .green
        }
    }
}

/// How a coloured key's face is drawn.
enum KeyFinish: Sendable {
    /// A rough ink edge and a hatched shadow (KeyInkKeycaps.swift).
    case ink
    /// One flat colour, as the iPhone's own keys.
    case flat
    /// Drawn glass (KeyboardGlass.swift); `KeyColorSet.face` is what it amounts to on the platter, and what Reduce
    /// Transparency shows.
    case glass
}

/// One theme in light and dark.
struct KeyColorPalette: Equatable, Sendable {
    let light: KeyColorSet
    let dark: KeyColorSet
    var finish = KeyFinish.ink

    func colors(dark isDark: Bool) -> KeyColorSet { isDark ? dark : light }
}

/// Every colour the themed keys use, as opaque hex values (so the type stays a plain value and contrast can be
/// checked exactly: the faces are opaque, so nothing depends on the platter behind them).
struct KeyColorSet: Equatable, Sendable {
    /// Letter, modifier and space faces (the iPhone look draws them alike; so do the themes).
    let face: UInt32
    /// A pressed face (also the disabled return key's).
    let pressed: UInt32
    /// Letters and glyphs.
    let label: UInt32
    /// Small characters on the keys: digit and symbol hints, key flicks.
    let hint: UInt32
    /// The hand-drawn edge.
    let outline: UInt32
    /// The hatched shadow's ink.
    let shadow: UInt32
    /// The key callout and the alternates bubble.
    let callout: UInt32
    /// The chosen alternate in the bubble.
    let selectedFill: UInt32
    let selectedLabel: UInt32
    /// The return key when the field has an action (Go, Send, Search) and the mic key while dictating.
    let actionFill: UInt32
    let actionLabel: UInt32
    /// The slide-to-type trail (drawn at 55%).
    let trail: UInt32

    static func color(_ hex: UInt32, alpha: CGFloat = 1) -> UIColor {
        UIColor(red: CGFloat((hex >> 16) & 0xFF) / 255, green: CGFloat((hex >> 8) & 0xFF) / 255,
                blue: CGFloat(hex & 0xFF) / 255, alpha: alpha)
    }

    var faceColor: UIColor { Self.color(face) }
    var pressedColor: UIColor { Self.color(pressed) }
    var labelColor: UIColor { Self.color(label) }
    var hintColor: UIColor { Self.color(hint) }
    var outlineColor: UIColor { Self.color(outline) }
    var shadowColor: UIColor { Self.color(shadow) }
    var calloutColor: UIColor { Self.color(callout) }
    var selectedFillColor: UIColor { Self.color(selectedFill) }
    var selectedLabelColor: UIColor { Self.color(selectedLabel) }
    var actionFillColor: UIColor { Self.color(actionFill) }
    var actionLabelColor: UIColor { Self.color(actionLabel) }
    var trailColor: UIColor { Self.color(trail) }
}

extension KeyColorPalette {
    // Ink, paper, chalk and the cursor red are the app's (`ScribbleKit.Swatch`: ink 151515 / chalk F2F0E8,
    // card FFFDF8, accent C92A2A / FF6B6B). Every label, hint and callout pair is at least 4.5:1 (WCAG AA for
    // text), and each key's edge or face is at least 3:1 against the platter (AA for UI components); see
    // `KeyColorsTests`.

    /// The action colour of the smooth looks: the iPhone's blue, dark enough for a white label (5.5:1) and still 3:1 on
    /// a black or charcoal surface.
    static let actionBlue: UInt32 = 0x0A64D6

    static let black: KeyColorPalette = {
        let colors = KeyColorSet(face: 0x1C1C1E, pressed: 0x3A3A3C, label: 0xFFFFFF, hint: 0xA8A8AD, outline: 0x48484A,
                                 shadow: 0x000000, callout: 0x2C2C2E, selectedFill: actionBlue, selectedLabel: 0xFFFFFF,
                                 actionFill: actionBlue, actionLabel: 0xFFFFFF, trail: 0xFFFFFF)
        return KeyColorPalette(light: colors, dark: colors, finish: .flat)
    }()

    static let glass = KeyColorPalette(
        light: KeyColorSet(face: 0xF1F1F4, pressed: 0xFFFFFF, label: 0x000000, hint: 0x4A4A4F, outline: 0xB4B5BB,
                           shadow: 0x000000, callout: 0xFFFFFF, selectedFill: actionBlue, selectedLabel: 0xFFFFFF,
                           actionFill: actionBlue, actionLabel: 0xFFFFFF, trail: 0x0A64D6),
        dark: KeyColorSet(face: 0x434344, pressed: 0x606061, label: 0xFFFFFF, hint: 0xE5E5EA, outline: 0x77777A,
                          shadow: 0x000000, callout: 0x4A4A4C, selectedFill: actionBlue, selectedLabel: 0xFFFFFF,
                          actionFill: actionBlue, actionLabel: 0xFFFFFF, trail: 0xFFFFFF),
        finish: .glass)

    static let card = KeyColorPalette(
        light: KeyColorSet(face: 0xFFFDF8, pressed: 0xDEDCD6, label: 0x151515, hint: 0x5B5953, outline: 0x151515,
                           shadow: 0x151515, callout: 0xFFFDF8, selectedFill: 0xC92A2A, selectedLabel: 0xFFFFFF,
                           actionFill: 0x151515, actionLabel: 0xF7F5EF, trail: 0xC92A2A),
        dark: KeyColorSet(face: 0x4A4843, pressed: 0x6A675F, label: 0xF2F0E8, hint: 0xCFCBC0, outline: 0xF2F0E8,
                          shadow: 0xF2F0E8, callout: 0x5A5852, selectedFill: 0xFF6B6B, selectedLabel: 0x151515,
                          actionFill: 0xF2F0E8, actionLabel: 0x151515, trail: 0xFF6B6B))

    static let ink = KeyColorPalette(
        light: KeyColorSet(face: 0x1C1B19, pressed: 0x46443F, label: 0xF7F5EF, hint: 0xC4C0B6, outline: 0x151515,
                           shadow: 0x151515, callout: 0x2A2926, selectedFill: 0xC92A2A, selectedLabel: 0xFFFFFF,
                           actionFill: 0xC92A2A, actionLabel: 0xFFFFFF, trail: 0xC92A2A),
        dark: KeyColorSet(face: 0x0E0E0D, pressed: 0x3A3936, label: 0xF2F0E8, hint: 0xA8A59C, outline: 0xF2F0E8,
                          shadow: 0xF2F0E8, callout: 0x1D1D1B, selectedFill: 0xFF6B6B, selectedLabel: 0x151515,
                          actionFill: 0xB52626, actionLabel: 0xFFFFFF, trail: 0xFF6B6B))

    static let red = KeyColorPalette(
        light: KeyColorSet(face: 0xC22626, pressed: 0x951B1B, label: 0xFFFFFF, hint: 0xFFDADA, outline: 0x6E1010,
                           shadow: 0x6E1010, callout: 0xB32323, selectedFill: 0xFFFFFF, selectedLabel: 0xA31F1F,
                           actionFill: 0x151515, actionLabel: 0xFFFFFF, trail: 0x151515),
        dark: KeyColorSet(face: 0x9A2020, pressed: 0xB93A3A, label: 0xFFFFFF, hint: 0xFFC9C9, outline: 0xFF9A9A,
                          shadow: 0xFF9A9A, callout: 0xA52424, selectedFill: 0xFFFFFF, selectedLabel: 0x8E1C1C,
                          actionFill: 0xF2F0E8, actionLabel: 0x8E1C1C, trail: 0xFFFFFF))

    static let blue = KeyColorPalette(
        light: KeyColorSet(face: 0x23439B, pressed: 0x183073, label: 0xFFFFFF, hint: 0xD2DDFF, outline: 0x101F4D,
                           shadow: 0x101F4D, callout: 0x1F3C8C, selectedFill: 0xFFFFFF, selectedLabel: 0x1F3C8C,
                           actionFill: 0x151515, actionLabel: 0xFFFFFF, trail: 0x151515),
        dark: KeyColorSet(face: 0x24407F, pressed: 0x36569E, label: 0xFFFFFF, hint: 0xC8D6FF, outline: 0x9DB5FF,
                          shadow: 0x9DB5FF, callout: 0x2A4889, selectedFill: 0xFFFFFF, selectedLabel: 0x1F3C8C,
                          actionFill: 0xF2F0E8, actionLabel: 0x1F3C8C, trail: 0xFFFFFF))

    static let green = KeyColorPalette(
        light: KeyColorSet(face: 0x2C5C3B, pressed: 0x1D4128, label: 0xFFFFFF, hint: 0xCFE7D6, outline: 0x10281A,
                           shadow: 0x10281A, callout: 0x285435, selectedFill: 0xFFFFFF, selectedLabel: 0x285435,
                           actionFill: 0x151515, actionLabel: 0xFFFFFF, trail: 0x151515),
        dark: KeyColorSet(face: 0x2A5038, pressed: 0x3C6A4C, label: 0xFFFFFF, hint: 0xC6E3CF, outline: 0x9FD1B0,
                          shadow: 0x9FD1B0, callout: 0x2F5A3F, selectedFill: 0xFFFFFF, selectedLabel: 0x285435,
                          actionFill: 0xF2F0E8, actionLabel: 0x285435, trail: 0xFFFFFF))
}

// MARK: - Contrast (WCAG 2.x)

enum KeyColorContrast {
    /// WCAG relative luminance of an sRGB hex colour.
    static func luminance(_ hex: UInt32) -> Double {
        func channel(_ v: UInt32) -> Double {
            let c = Double(v) / 255
            return c <= 0.03928 ? c / 12.92 : pow((c + 0.055) / 1.055, 2.4)
        }
        return 0.2126 * channel((hex >> 16) & 0xFF) + 0.7152 * channel((hex >> 8) & 0xFF) + 0.0722 * channel(hex & 0xFF)
    }

    /// Contrast ratio, 1...21.
    static func ratio(_ a: UInt32, _ b: UInt32) -> Double {
        let la = luminance(a), lb = luminance(b)
        return (max(la, lb) + 0.05) / (min(la, lb) + 0.05)
    }

    /// The system keyboard platter behind the keys (sampled from iOS 27.3 screenshots).
    static func platter(dark: Bool) -> UInt32 { dark ? 0x222223 : 0xE2E3E8 }
}

// MARK: - Setting

extension AppGroupConfig {
    private static let keyColorThemeKey = "keyboard.keyColors"

    /// Settings › Appearance › Keyboard Look. The keyboard re-reads it each time it appears.
    static var keyColorTheme: KeyColorTheme {
        get { defaults.string(forKey: keyColorThemeKey).flatMap(KeyColorTheme.init(rawValue:)) ?? .standard }
        set { defaults.set(newValue.rawValue, forKey: keyColorThemeKey) }
    }
}
