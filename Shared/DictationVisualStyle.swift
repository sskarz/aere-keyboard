import Foundation

/// How the keyboard visualises live dictation in the suggestion bar. Chosen in the Aere app, read by the
/// keyboard each time it appears.
public enum DictationVisualStyle: String, CaseIterable, Identifiable {
    /// Aere's hand-drawn look: an ink line scribbles with your voice on a paper note and untangles into one
    /// clean line at a red text cursor when you finish. The default.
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

    /// Default: scribble (the app's identity).
    public static var dictationVisualStyle: DictationVisualStyle {
        get { defaults.string(forKey: dictationVisualStyleKey).flatMap(DictationVisualStyle.init(rawValue:)) ?? .scribble }
        set { defaults.set(newValue.rawValue, forKey: dictationVisualStyleKey) }
    }
}
