import Foundation

/// How the keyboard visualises live dictation in the suggestion bar. Chosen in the Aere app, read by the
/// keyboard each time it appears.
public enum DictationVisualStyle: String, CaseIterable, Identifiable {
    /// Aere's hand-drawn look: an ink line scribbles with your voice on a paper note and untangles into one
    /// clean line at a red text cursor when you finish. The default, except under the Black and Liquid Glass looks.
    case scribble
    /// Classic level bars.
    case bars
    /// 1-bit dithered pixel field (Aere's dither look).
    case dither
    /// Siri-style horizontal light streak that lengthens, brightens and ripples with your voice.
    case glow

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .bars: return "Bars"
        case .dither: return "Dither"
        case .glow: return "Light"
        case .scribble: return "Scribble"
        }
    }
}

extension AppGroupConfig {
    private static let dictationVisualStyleKey = "keyboard.dictationVisualStyle"

    /// The effect the person picked, nil until they pick one (so "never picked" and "picked Scribble" stay apart: the
    /// default depends on the keyboard's look).
    public static var chosenDictationVisualStyle: DictationVisualStyle? {
        get { defaults.string(forKey: dictationVisualStyleKey).flatMap(DictationVisualStyle.init(rawValue:)) }
        set { defaults.set(newValue?.rawValue, forKey: dictationVisualStyleKey) }
    }

    /// The effect in use: the picked one, else the look's (`KeyColorTheme.defaultDictationEffect`: scribble, or Light
    /// under Black and Liquid Glass).
    public static var dictationVisualStyle: DictationVisualStyle {
        get { chosenDictationVisualStyle ?? keyColorTheme.defaultDictationEffect }
        set { chosenDictationVisualStyle = newValue }
    }
}
