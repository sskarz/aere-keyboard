import Foundation

// Multilingual dictation (docs/research/multilingual-dictation.md): which language dictation listens in, which Parakeet
// model the keyboard runs, and how a person moves from one model to the other without ever losing the one they use.
// Pure, compiled into the app, the keyboard and the tests.
//
// - English alone (the default) behaves exactly as before: the iPhone's own locale for Apple's speech, Parakeet v2.
// - With another language enabled (Settings › Languages), dictation follows the active typing language (else the
//   first enabled one) for Apple's live text, and the multilingual Parakeet v3 writes the final text.
// - v3 is worse than v2 on English in our benchmark (2–4x the word error rate on noisy clips; NVIDIA's own cards say
//   about 5% worse on average), so English-only users keep v2 until the owner decides otherwise
//   (`ParakeetModelLineup.multilingualForEnglishOnly`).

// MARK: - Models

/// The Parakeet TDT 0.6B models the keyboard can run.
enum ParakeetModelVersion: String, CaseIterable, Sendable, Codable {
    /// English only, 464.4 MB.
    case v2
    /// 25 European languages, 483.1 MB.
    case v3

    var folderName: String {
        switch self {
        case .v2: return "parakeet-tdt-0.6b-v2"
        case .v3: return "parakeet-tdt-0.6b-v3"
        }
    }

    var title: String {
        switch self {
        case .v2: return "Parakeet (English)"
        case .v3: return "Parakeet (multilingual)"
        }
    }

    /// v3's languages (ISO 639-1), from NVIDIA's model card.
    static let v3Languages: Set<String> = [
        "bg", "cs", "da", "de", "el", "en", "es", "et", "fi", "fr", "hr", "hu", "it",
        "lt", "lv", "mt", "nl", "pl", "pt", "ro", "ru", "sk", "sl", "sv", "uk",
    ]

    func supports(languageCode code: String) -> Bool {
        switch self {
        case .v2: return code == "en"
        case .v3: return Self.v3Languages.contains(code)
        }
    }

    func supports(_ language: KeyboardLanguage) -> Bool {
        supports(languageCode: language.rawValue)
    }

    var other: ParakeetModelVersion { self == .v2 ? .v3 : .v2 }
}

/// Which model each person should have, and which one the keyboard loads now.
enum ParakeetModelLineup {
    /// Owner decision: whether English-only users move to v3 too. Off: v3's English was clearly worse than v2's in
    /// the benchmark (docs/research/multilingual-dictation.md), so only people who dictate another language get it.
    static let multilingualForEnglishOnly = false

    /// The model this person should have: v2 for English alone, v3 as soon as another language is enabled.
    static func target(languages: KeyboardLanguageSettings,
                       multilingualForEnglishOnly: Bool = multilingualForEnglishOnly) -> ParakeetModelVersion {
        languages.dictation.isEnglishOnly && !multilingualForEnglishOnly ? .v2 : .v3
    }

    /// The models the keyboard may load, best first: the target when it's complete, then the other one while the
    /// target downloads (the old model stays in use until the new one is verified).
    static func loadOrder(target: ParakeetModelVersion, complete: Set<ParakeetModelVersion>) -> [ParakeetModelVersion] {
        [target, target.other].filter { complete.contains($0) }
    }

    /// Whether `version` writes anything for these languages (v2 only English, v3 all of Aere's).
    static func serves(_ version: ParakeetModelVersion, languages: KeyboardLanguageSettings) -> Bool {
        languages.dictation.enabled.contains { version.supports($0) }
    }

    static func currentTarget() -> ParakeetModelVersion {
        target(languages: AppGroupConfig.keyboardLanguages)
    }
}

/// Moving from one model to the other, one derivation for the app (what to download, delete and show), the keyboard
/// (what to load) and the tests.
///
/// v2 present, v3 wanted: v2 stays in use while v3 downloads (`.downloading`), and after a failure (`.failed`, tried
/// again later). Once v3 is downloaded and checked (`.verified`) the keyboard switches to it; once the keyboard says
/// v3 is ready (on the Neural Engine) v2 goes (`.cleanup`). A v3 the keyboard can't load leaves v2 in use: v2 is only
/// deleted after the switch worked. The same steps run the other way (v3 to v2) when someone goes back to English only.
enum ParakeetMigration: Equatable {
    /// Nothing downloaded: download the target (Apple writes the text meanwhile).
    case fresh(ParakeetModelVersion)
    /// The target is in, nothing else on disk.
    case current(ParakeetModelVersion)
    /// `from` writes the text while `to` downloads.
    case downloading(from: ParakeetModelVersion, to: ParakeetModelVersion)
    /// `to`'s download failed (network, space, a bad file): `from` stays in use and it's tried again later.
    case failed(from: ParakeetModelVersion, to: ParakeetModelVersion)
    /// `to` is downloaded and checked; the keyboard switches to it. `from` stays until the keyboard has `to` ready.
    case verified(from: ParakeetModelVersion, to: ParakeetModelVersion)
    /// The keyboard runs `keep`: delete `remove` (complete or a partial download).
    case cleanup(remove: ParakeetModelVersion, keep: ParakeetModelVersion)

    /// - complete: versions downloaded and marked complete; onDisk: versions with anything on disk.
    /// - keyboardReady: the version the keyboard last said it has ready (nil: none, or not known).
    static func resolve(target: ParakeetModelVersion, complete: Set<ParakeetModelVersion>,
                        onDisk: Set<ParakeetModelVersion>, downloadFailed: Bool,
                        keyboardReady: ParakeetModelVersion?) -> ParakeetMigration {
        let other = target.other
        if complete.contains(target) {
            if complete.contains(other) {
                return keyboardReady == target ? .cleanup(remove: other, keep: target) : .verified(from: other, to: target)
            }
            return onDisk.contains(other) ? .cleanup(remove: other, keep: target) : .current(target)
        }
        if complete.contains(other) {
            return downloadFailed ? .failed(from: other, to: target) : .downloading(from: other, to: target)
        }
        return .fresh(target)
    }

    /// Whether the app downloads `target` now (fresh or migrating; the policy still asks for consent and space).
    var downloadsTarget: Bool {
        switch self {
        case .fresh, .downloading, .failed: return true
        case .current, .verified, .cleanup: return false
        }
    }

    /// A model is in use while the target downloads: the download is a background migration, not a first download.
    var isMigrating: Bool {
        switch self {
        case .downloading, .failed, .verified: return true
        case .fresh, .current, .cleanup: return false
        }
    }

    /// The version to delete now, if any.
    var removable: ParakeetModelVersion? {
        if case .cleanup(let remove, _) = self { return remove }
        return nil
    }

    static func current(downloadFailed: Bool = false,
                        settings: KeyboardParakeetSettings = KeyboardParakeetSettings()) -> ParakeetMigration {
        resolve(target: ParakeetModelLineup.currentTarget(), complete: ParakeetModelStore.completeVersions,
                onDisk: ParakeetModelStore.versionsOnDisk, downloadFailed: downloadFailed,
                keyboardReady: settings.keyboardReadyVersion)
    }
}

// MARK: - Dictation language

/// The language one dictation listens in (and, with two-language dictation, the second one it also hears).
struct DictationLanguageChoice: Equatable, Sendable {
    let language: KeyboardLanguage
    /// Two-language dictation's other language (`KeyboardLanguageSettings.twoLanguageDictation`).
    let second: KeyboardLanguage?
    /// The locale Apple's speech is asked for.
    let locale: Locale
    /// English alone: the iPhone's own locale, exactly as before languages existed.
    let followsDevice: Bool

    /// ISO 639-1 code ("en", "es"): the post-processing rules' key (spoken symbols, voice commands, fillers).
    var code: String { language.rawValue }
    /// The recognized language's code as the number formatting and the cleanup's fast path read it: for English
    /// alone the iPhone locale's, as before (those rules turn themselves off for a non-English locale).
    var speechLanguageCode: String? { followsDevice ? locale.language.languageCode?.identifier : code }
    /// The language for rules that are English unless told otherwise (fillers, the cleanup prompt): nil for English
    /// alone, so those run exactly as before.
    var rulesLanguage: String? { followsDevice ? nil : code }
    var isEnglish: Bool { language == .english }
}

enum DictationLanguageRouter {
    /// The typing language the keyboard shows now, set by the keyboard when it switches (globe key or bilingual
    /// typing). Nil: the first enabled language. Keyboard process only.
    nonisolated(unsafe) static var activeTypingLanguage: KeyboardLanguage?

    /// - English alone: the iPhone's locale (`OnDeviceSpeechModel.preferredLocale` before), unchanged.
    /// - Otherwise: the active typing language when it's enabled, else the first enabled one, in the iPhone's region
    ///   where that language is spoken there ("es-MX" in Mexico), else its usual region.
    /// - Two-language dictation: the other of the first two enabled languages is heard too.
    static func resolve(settings: KeyboardLanguageSettings, active: KeyboardLanguage?, deviceLocale: Locale,
                        region: String?) -> DictationLanguageChoice {
        let settings = settings.dictation // a language that is only typed counts as not enabled
        if settings.isEnglishOnly {
            let locale = deviceLocale.language.languageCode == nil ? Locale(identifier: "en-US") : deviceLocale
            return DictationLanguageChoice(language: .english, second: nil, locale: locale, followsDevice: true)
        }
        let firstTwo = Array(settings.enabled.prefix(2))
        var language = settings.primary
        if let active, settings.enabled.contains(active) { language = active }
        var second: KeyboardLanguage?
        if settings.twoLanguageDictation, firstTwo.count == 2 {
            if !firstTwo.contains(language) { language = firstTwo[0] }
            second = firstTwo.first { $0 != language }
        }
        return DictationLanguageChoice(language: language, second: second,
                                       locale: Locale(identifier: localeIdentifier(for: language, region: region)),
                                       followsDevice: false)
    }

    /// The BCP 47 locale for a language in the iPhone's region: Mexico's Spanish in Mexico, the Americas' (Apple's
    /// es-US) across Latin America and the US (Hex's rule), Canada's French in Canada, Portugal's Portuguese in
    /// Portugal, Austria's and Switzerland's German there, and the language's usual region elsewhere.
    static func localeIdentifier(for language: KeyboardLanguage, region: String?) -> String {
        let region = region?.uppercased()
        switch language {
        case .english:
            let regions: Set<String> = ["US", "GB", "AU", "CA", "IN", "IE", "NZ", "ZA", "SG"]
            return region.map { regions.contains($0) ? "en-\($0)" : "en-US" } ?? "en-US"
        case .spanish:
            let americas: Set<String> = ["419", "AR", "BO", "CL", "CO", "CR", "CU", "DO", "EC", "SV", "GT", "HN", "NI",
                                         "PA", "PY", "PE", "PR", "US", "UY", "VE"]
            if region == "MX" { return "es-MX" }
            if let region, americas.contains(region) { return "es-US" }
            return "es-ES"
        case .french:
            if let region, ["CA", "BE", "CH"].contains(region) { return "fr-\(region)" }
            return "fr-FR"
        case .german:
            if let region, ["AT", "CH"].contains(region) { return "de-\(region)" }
            return "de-DE"
        case .portuguese:
            return region == "PT" ? "pt-PT" : "pt-BR"
        default:
            return language.localeIdentifier
        }
    }

    /// The dictation language now, as the keyboard would dictate.
    static func current(settings: KeyboardLanguageSettings = AppGroupConfig.keyboardLanguages) -> DictationLanguageChoice {
        resolve(settings: settings, active: activeTypingLanguage, deviceLocale: Locale.current,
                region: Locale.current.region?.identifier)
    }

    /// The language code the post-processing rules use: "en" for English alone (whatever the iPhone's locale, as
    /// before), else the dictation language's.
    static var currentCode: String { current().code }
}

/// Whether Parakeet writes one dictation's final text, by language: the loaded model must know the language (v2 only
/// English) and, with two-language dictation, both of them. Pure, for tests.
enum ParakeetLanguageRoute {
    static func supports(_ version: ParakeetModelVersion, choice: DictationLanguageChoice) -> Bool {
        guard version.supports(choice.language) else { return false }
        return choice.second.map(version.supports) ?? true
    }
}

/// Languages the keyboard found no Apple speech model for on this iPhone, for the app's Languages page ("Dictation
/// isn't available in … on this iPhone"). The keyboard writes it as it looks the model up (with Full Access).
enum DictationLanguageAvailability {
    static let key = "dictation.languages.unavailable"

    static var unavailable: Set<KeyboardLanguage> {
        Set((AppGroupConfig.defaults.stringArray(forKey: key) ?? []).compactMap(KeyboardLanguage.init(rawValue:)))
    }

    static func markUnavailable(_ language: KeyboardLanguage) {
        var set = unavailable
        guard set.insert(language).inserted else { return }
        AppGroupConfig.defaults.set(set.map(\.rawValue).sorted(), forKey: key)
    }

    static func markAvailable(_ language: KeyboardLanguage) {
        var set = unavailable
        guard set.remove(language) != nil else { return }
        AppGroupConfig.defaults.set(set.map(\.rawValue).sorted(), forKey: key)
    }
}
