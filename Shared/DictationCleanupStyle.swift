import Foundation

/// How dictated text is cleaned up after ✓, before it is inserted. Chosen in the Aere app ("Dictation Cleanup"),
/// read by the keyboard on every dictation.
public enum DictationCleanupStyle: String, CaseIterable, Identifiable {
    /// Drop um / uh / er / hmm, verbal tics, false starts and stutters; fix punctuation and capitalization. Wording and
    /// order otherwise kept. Casual keeps them too, written like a text. Every other style also restructures the
    /// dictation (Gboard Rambler-style) before applying its tone: `DictationCleanupInstructions.rambler`. Every style
    /// resolves a spoken change of mind ("at 5, actually nevermind, let's do 6" → "at 6"):
    /// `DictationCleanupInstructions.repairRule`.
    case removeFillers
    case polished
    case casual
    /// Professional, email-ready.
    case professional
    case concise
    case bulletList
    /// The user's own instruction (`AppGroupConfig.dictationCleanupCustomPrompt`).
    case custom

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .removeFillers: return "Remove Fillers"
        case .polished: return "Polished"
        case .casual: return "Casual"
        case .professional: return "Professional"
        case .concise: return "Concise"
        case .bulletList: return "Bullet List"
        case .custom: return "Custom"
        }
    }

    /// One line for the style picker.
    public var summary: String {
        switch self {
        case .removeFillers: return "Removes um, uh, like, you know, repeated words and anything you take back, and fixes punctuation. Your words stay the same."
        case .polished: return "Cuts the fillers and rambling, puts your thoughts in order, and writes clean, well-written sentences."
        case .casual: return "Cuts the fillers and anything you take back but keeps your words, written like a text to a friend: lower case, commas, no periods."
        case .professional: return "Cuts the fillers and rambling and tidies your thoughts into a clear, courteous work message."
        case .concise: return "Cuts the fillers, rambling and padding: the same message in about half the words."
        case .bulletList: return "Tidies what you said into a bulleted list, one point per line."
        case .custom: return "Cuts the fillers and tidies your thoughts, then rewrites them the way your own instruction says."
        }
    }

    /// A short before / after for the style picker.
    public var example: (before: String, after: String) {
        switch self {
        case .removeFillers:
            return ("um so I I think we should uh leave at five", "So I think we should leave at five")
        case .polished:
            return ("so the meeting got moved its now on thursday i think at 3 and uh we need the slides before then",
                    "The meeting has been moved to Thursday, I think at 3, and we need the slides before then.")
        case .casual:
            return ("Um, I'm running a little late. Probably 10 minutes. Can you save me a seat?",
                    "i'm running a little late, probably 10 minutes, can you save me a seat?")
        case .professional:
            return ("hey can you send me that report thing by friday i kinda need it for the client call",
                    "Could you please send me the report by Friday? I need it for the client call.")
        case .concise:
            return ("I just wanted to let you know that I'm running a little bit late, like 15 minutes, because the traffic is really bad",
                    "Running 15 minutes late, bad traffic.")
        case .bulletList:
            return ("for the trip we need to book the flights um get travel insurance and uh rent a car in Lisbon",
                    "• Book the flights\n• Get travel insurance\n• Rent a car in Lisbon")
        case .custom:
            return ("I realised the colour was wrong", "Follows what you write below")
        }
    }
}

extension AppGroupConfig {
    private static let dictationCleanupEnabledKey = "dictation.cleanupEnabled"
    private static let dictationCleanupStyleKey = "dictation.cleanupStyle"
    private static let dictationCleanupCustomPromptKey = "dictation.cleanupCustomPrompt"

    /// Longest custom instruction kept (the on-device model's context is small).
    public static let dictationCleanupCustomPromptLimit = 300

    /// Master switch for cleaning up dictation after ✓. Default: on.
    public static var dictationCleanupEnabled: Bool {
        get { defaults.object(forKey: dictationCleanupEnabledKey) as? Bool ?? true }
        set { defaults.set(newValue, forKey: dictationCleanupEnabledKey) }
    }

    /// Default: Remove Fillers.
    public static var dictationCleanupStyle: DictationCleanupStyle {
        get { defaults.string(forKey: dictationCleanupStyleKey).flatMap(DictationCleanupStyle.init(rawValue:)) ?? .removeFillers }
        set { defaults.set(newValue.rawValue, forKey: dictationCleanupStyleKey) }
    }

    /// The Custom style's instruction, e.g. "British spelling, no emoji". Default: empty.
    public static var dictationCleanupCustomPrompt: String {
        get { defaults.string(forKey: dictationCleanupCustomPromptKey) ?? "" }
        set { defaults.set(String(newValue.prefix(dictationCleanupCustomPromptLimit)), forKey: dictationCleanupCustomPromptKey) }
    }
}
