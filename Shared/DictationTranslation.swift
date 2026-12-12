import Foundation
import NaturalLanguage
#if canImport(Translation)
import Translation
#endif

/// "Translate What I Say" (after Hex): a finished dictation is translated on device into the language picked in
/// the keyboard's language tray, using Apple's Translation framework.
///
/// - On iOS 26+ a keyboard can translate on its own (`TranslationSession(installedSource:target:)`, no UI), but it
///   can't download languages: the Aere app does that (Dictation › Translate), and the keyboard only offers
///   languages whose packs are installed.
/// - Everything runs on device; nothing is sent anywhere.
enum DictationTranslation {
    /// Languages offered in the app (BCP-47 codes Apple's Translation supports; the app checks each pair).
    static let catalog: [String] = [
        "en", "es", "fr", "de", "it", "pt", "nl", "pl", "ru", "uk", "tr",
        "ar", "hi", "id", "th", "vi", "ja", "ko", "zh-Hans", "zh-Hant",
    ]

    /// How many target languages the keyboard's tray shows.
    static let maxLanguages = 5

    /// "Spanish", in the user's own language.
    static func displayName(_ code: String) -> String {
        Locale.current.localizedString(forIdentifier: code)?.localizedCapitalized ?? code
    }

    /// "ES", "ZH": the tray chip's short label.
    static func shortLabel(_ code: String) -> String {
        String(code.split(separator: "-").first ?? Substring(code)).uppercased()
    }

    /// The language the dictation was spoken in: the speech model's language.
    static var spokenLanguage: Locale.Language {
        OnDeviceSpeechModel.preferredLocale.language
    }

    /// The language `text` is written in, when the recognizer is confident (a dictation may differ from the
    /// keyboard's language). Falls back to `spokenLanguage`.
    static func sourceLanguage(for text: String) -> Locale.Language {
        let recognizer = NLLanguageRecognizer()
        recognizer.processString(text)
        if let (language, confidence) = recognizer.languageHypotheses(withMaximum: 1).first, confidence >= 0.8 {
            return Locale.Language(identifier: language.rawValue)
        }
        return spokenLanguage
    }

    /// Whether `text` is already in `target` (nothing to translate).
    static func isAlready(_ text: String, in target: String) -> Bool {
        sourceLanguage(for: text).languageCode == Locale.Language(identifier: target).languageCode
    }

    enum Failure: Error, Equatable {
        /// Older than iOS 26: a keyboard can't translate without showing UI.
        case unsupportedOS
        /// The language pack isn't on this iPhone (download it in the Aere app).
        case notInstalled(String)
        /// The pair isn't supported, or the translation itself failed.
        case failed

        /// One line for the suggestion bar.
        var note: String {
            switch self {
            case .unsupportedOS: return "Translation needs iOS 26 · inserted as spoken"
            case .notInstalled(let code): return "Download \(DictationTranslation.displayName(code)) in Aere · inserted as spoken"
            case .failed: return "Couldn't translate · inserted as spoken"
            }
        }
    }

    /// Translates `text` into `target` on device. Throws a `Failure` (the caller inserts the text as spoken).
    static func translate(_ text: String, to target: String) async throws -> String {
        guard !isAlready(text, in: target) else { return text }
        #if canImport(Translation)
        if #available(iOS 26.0, *) {
            let source = sourceLanguage(for: text)
            let targetLanguage = Locale.Language(identifier: target)
            let status = await LanguageAvailability().status(from: source, to: targetLanguage)
            switch status {
            case .installed: break
            case .supported: throw Failure.notInstalled(target)
            default: throw Failure.failed
            }
            do {
                // A new session for every translation: a kept one dies when the keyboard is suspended.
                let session = TranslationSession(installedSource: source, target: targetLanguage)
                let response = try await session.translate(text)
                let result = response.targetText.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !result.isEmpty else { throw Failure.failed }
                return result
            } catch let failure as Failure {
                throw failure
            } catch {
                throw Failure.failed
            }
        }
        #endif
        throw Failure.unsupportedOS
    }
}

extension AppGroupConfig {
    private static let translateTargetKey = "dictation.translateTarget"
    private static let translateLanguagesKey = "dictation.translateLanguages"

    /// The language dictation is translated into, or nil to insert it as spoken. Set from the keyboard's tray.
    public static var dictationTranslateTarget: String? {
        get { defaults.string(forKey: translateTargetKey).flatMap { $0.isEmpty ? nil : $0 } }
        set { defaults.set(newValue, forKey: translateTargetKey) }
    }

    /// The languages the user added in the app (downloaded there), shown in the keyboard's language tray.
    public static var dictationTranslateLanguages: [String] {
        get { defaults.stringArray(forKey: translateLanguagesKey) ?? [] }
        set {
            let unique = newValue.reduce(into: [String]()) { if !$0.contains($1) { $0.append($1) } }
            defaults.set(Array(unique.prefix(DictationTranslation.maxLanguages)), forKey: translateLanguagesKey)
            if let target = dictationTranslateTarget, !unique.contains(target) { dictationTranslateTarget = nil }
        }
    }
}
