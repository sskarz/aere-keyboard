import Foundation
import Speech

/// Apple's on-device speech models (`SpeechAnalyzer`, iOS 26+): which module and language Aere
/// dictates with, whether that model is on the iPhone, and its download. Shared by the app (which
/// downloads the model during setup) and the keyboard (which transcribes with it).
///
/// Why this engine: `SpeechTranscriber` is Apple's newest long-form model (≈2% WER on LibriSpeech
/// test-clean, streaming partial results), and it runs out of process, so it adds almost nothing to
/// the keyboard extension's tight memory limit. Larger open models (Parakeet, Whisper) need 0.5–1 GB
/// of RAM and can only run in the container app, which a keyboard can't switch back from.
enum OnDeviceSpeechModel {
    enum Module: String, Equatable, Sendable {
        /// `SpeechTranscriber`: the newest, most accurate model; fewer languages.
        case speechTranscriber
        /// `DictationTranscriber`: the Siri dictation model; covers the languages `SpeechTranscriber` lacks.
        case dictationTranscriber
    }

    struct Choice: Equatable, Sendable {
        let module: Module
        let locale: Locale

        var displayName: String {
            let language = Locale.current.localizedString(forIdentifier: locale.identifier) ?? locale.identifier
            switch module {
            case .speechTranscriber: return "Apple Speech (\(language))"
            case .dictationTranscriber: return "Apple Dictation (\(language))"
            }
        }
    }

    enum Status: Equatable, Sendable {
        /// iOS 25 or earlier: the classic `SFSpeechRecognizer` on-device model is used instead.
        case unsupportedOS
        /// Neither module transcribes this language on this iPhone.
        case unsupportedLanguage
        /// The model can be downloaded (the classic recognizer is used until it is).
        case downloadable
        case downloading
        case installed
    }

    /// The language dictation uses: the iPhone's language when a model covers it, else US English.
    static var preferredLocale: Locale {
        Locale.current.language.languageCode == nil ? Locale(identifier: "en-US") : Locale.current
    }

    /// The best module for `locale`: `SpeechTranscriber` when it covers the language, else `DictationTranscriber`.
    @available(iOS 26.0, *)
    static func choose(for locale: Locale = preferredLocale) async -> Choice? {
        if SpeechTranscriber.isAvailable,
           let supported = await SpeechTranscriber.supportedLocale(equivalentTo: locale) {
            return Choice(module: .speechTranscriber, locale: supported)
        }
        if let supported = await DictationTranscriber.supportedLocale(equivalentTo: locale) {
            return Choice(module: .dictationTranscriber, locale: supported)
        }
        return nil
    }

    /// A fresh module for one dictation, reporting volatile (live) results for the partial text.
    @available(iOS 26.0, *)
    static func makeModule(_ choice: Choice) -> any SpeechModule {
        switch choice.module {
        case .speechTranscriber:
            return SpeechTranscriber(locale: choice.locale, preset: .progressiveTranscription)
        case .dictationTranscriber:
            return DictationTranscriber(locale: choice.locale, preset: .progressiveLongDictation)
        }
    }

    /// The live-text companion for `choice`: `DictationTranscriber` in the same language, run on the same audio
    /// next to `SpeechTranscriber`. `SpeechTranscriber` reports live words in bursts about once a second, 0.7–0.8 s
    /// (p90 ~1.1 s) behind speech; `DictationTranscriber` reports every ~0.25 s, 0.3–0.5 s (p90 ~0.55 s) behind
    /// (M4 Pro Mac, same clips). Its final text is less accurate (no punctuation, "detailed" for "detail"), so it
    /// only feeds the live caption and `SpeechTranscriber` still writes the inserted text. Nil when `choice` is
    /// already `DictationTranscriber`, or the language has no dictation model.
    @available(iOS 26.0, *)
    static func liveCompanion(for choice: Choice) async -> Choice? {
        guard choice.module == .speechTranscriber,
              let supported = await DictationTranscriber.supportedLocale(equivalentTo: choice.locale) else { return nil }
        return Choice(module: .dictationTranscriber, locale: supported)
    }

    @available(iOS 26.0, *)
    static func status(of choice: Choice) async -> Status {
        switch await AssetInventory.status(forModules: [makeModule(choice)]) {
        case .installed: return .installed
        case .downloading: return .downloading
        case .supported: return .downloadable
        case .unsupported: return .unsupportedLanguage
        @unknown default: return .downloadable
        }
    }

    /// The status for the iPhone's language, whatever the OS.
    static func currentStatus() async -> (Choice?, Status) {
        guard #available(iOS 26.0, *) else { return (nil, .unsupportedOS) }
        guard let choice = await choose() else { return (nil, .unsupportedLanguage) }
        return (choice, await status(of: choice))
    }

    /// Downloads and installs the model (a no-op when it is already installed). The system downloads
    /// it once for all apps; the app reserves the language so iOS keeps it.
    @available(iOS 26.0, *)
    static func install(_ choice: Choice, progress: (@Sendable (Double) -> Void)? = nil) async throws {
        _ = try? await AssetInventory.reserve(locale: choice.locale)
        guard let request = try await AssetInventory.assetInstallationRequest(supporting: [makeModule(choice)]) else {
            progress?(1)
            installLiveCompanionInBackground(for: choice)
            return
        }
        let watched = request.progress
        let monitor = Task {
            while !Task.isCancelled {
                progress?(watched.fractionCompleted)
                try? await Task.sleep(nanoseconds: 200_000_000)
            }
        }
        defer { monitor.cancel() }
        try await request.downloadAndInstall()
        progress?(1)
        installLiveCompanionInBackground(for: choice)
    }

    /// Also fetches the live-caption companion (`liveCompanion(for:)`), quietly and separately: it only speeds up
    /// the live text, so the main model's install never waits for it or fails because of it.
    @available(iOS 26.0, *)
    static func installLiveCompanionInBackground(for choice: Choice) {
        Task.detached(priority: .utility) {
            guard let live = await liveCompanion(for: choice), await status(of: live) != .installed,
                  let request = try? await AssetInventory.assetInstallationRequest(supporting: [makeModule(live)]) else { return }
            try? await request.downloadAndInstall()
        }
    }
}
