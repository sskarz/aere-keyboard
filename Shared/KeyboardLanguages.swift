import Foundation

/// The languages the user types and dictates in, set in the app (Settings › Languages) and read by the keyboard.
///
/// Contract shared by the typing-languages and multilingual-dictation workstreams (extend, don't rename):
/// - `enabled` is ordered; the first is the primary language. English alone is the default and must behave exactly
///   as Aere does today.
/// - `bilingualTyping`: with two languages enabled, one layout types both, and autocorrect and predictions decide per
///   word which language you are writing in (no globe switch needed). Off: the globe/language key cycles them.
/// - `twoLanguageDictation`: dictation listens for both of the first two enabled languages and keeps the better
///   reading per phrase.
/// - Typing support (layout, dictionary, model) and dictation support differ per language; each workstream owns its
///   own capability tables and must not offer what it can't do.
enum KeyboardLanguage: String, Codable, CaseIterable, Sendable, Identifiable {
    case english = "en"
    case spanish = "es"
    case french = "fr"
    case german = "de"
    case italian = "it"
    case portuguese = "pt"
    case dutch = "nl"
    case polish = "pl"
    case swedish = "sv"

    var id: String { rawValue }

    /// The BCP 47 locale used for speech and spelling ("en-US", "es-ES", …).
    var localeIdentifier: String {
        switch self {
        case .english: return "en-US"
        case .spanish: return "es-ES"
        case .french: return "fr-FR"
        case .german: return "de-DE"
        case .italian: return "it-IT"
        case .portuguese: return "pt-BR"
        case .dutch: return "nl-NL"
        case .polish: return "pl-PL"
        case .swedish: return "sv-SE"
        }
    }

    /// The language's own name for itself, as the picker shows it.
    var endonym: String {
        Locale(identifier: rawValue).localizedString(forLanguageCode: rawValue)?.capitalized(with: Locale(identifier: rawValue)) ?? rawValue
    }
}

struct KeyboardLanguageSettings: Codable, Equatable, Sendable {
    var enabled: [KeyboardLanguage] = [.english]
    var bilingualTyping: Bool = true
    var twoLanguageDictation: Bool = false

    var primary: KeyboardLanguage { enabled.first ?? .english }
    var isEnglishOnly: Bool { enabled == [.english] }
    /// The two languages typed together when bilingual typing is on.
    var bilingualPair: (KeyboardLanguage, KeyboardLanguage)? {
        guard bilingualTyping, enabled.count >= 2 else { return nil }
        return (enabled[0], enabled[1])
    }

    static func == (a: Self, b: Self) -> Bool {
        a.enabled == b.enabled && a.bilingualTyping == b.bilingualTyping && a.twoLanguageDictation == b.twoLanguageDictation
    }
}

extension AppGroupConfig {
    private static let keyboardLanguagesKey = "languages.settings"

    static var keyboardLanguages: KeyboardLanguageSettings {
        get {
            guard let data = defaults.data(forKey: keyboardLanguagesKey),
                  let value = try? JSONDecoder().decode(KeyboardLanguageSettings.self, from: data),
                  !value.enabled.isEmpty else { return KeyboardLanguageSettings() }
            return value
        }
        set {
            guard let data = try? JSONEncoder().encode(newValue) else { return }
            defaults.set(data, forKey: keyboardLanguagesKey)
        }
    }
}
