import AVFAudio
import Foundation
import Speech

// Two-language dictation (`KeyboardLanguageSettings.twoLanguageDictation`, Settings › Languages): dictation hears the
// first two enabled languages and keeps the better reading per phrase. docs/research/multilingual-dictation.md has the
// measurements behind the design:
// - With the multilingual Parakeet (v3) loaded, it writes the final text alone: it hears both languages without being
//   told (mixed English + Spanish clips 22.5% WER, against 21.7% for Apple's two-reading merge), and is far better on
//   one language at a time (0.5% English and 0% Spanish, against 7.1% and 2.5% for the merge).
// - Without it (still downloading, the memory gate, a recording over 90 s), Apple reads the recording in both
//   languages after ✓ and `TwoLanguageMerger` (ported from Hex) keeps the more confident reading per phrase. The live
//   caption stays one language, the one dictation listens in.
// Hex's `ios/HEXShared/AppleSpeechTwoLanguage.swift` (MIT) is the model for the Apple path; see THIRD_PARTY_NOTICES.md.

/// The Apple side of two-language dictation, in the keyboard.
@MainActor
enum TwoLanguageDictation {
    /// The two locales, once both Apple models are on the iPhone (for the current choice).
    private static var readyPair: (primary: Locale, secondary: Locale, key: String)?
    private static var preparingKey: String?
    private static var installRequested: Set<String> = []
    /// Longest the merge may hold ✓ before Apple's single-language text goes in instead.
    static let timeout: TimeInterval = 3

    private static func key(_ choice: DictationLanguageChoice) -> String? {
        choice.second.map { "\(choice.locale.identifier)+\($0.rawValue)" }
    }

    /// Whether the dictation keeps a 16 kHz copy of its audio for the second reading.
    static var wantsAudio: Bool {
        guard let readyPair, let key = key(DictationLanguageRouter.current()) else { return false }
        return readyPair.key == key
    }

    /// Finds both languages' Apple models when the keyboard appears or the language changes, and starts the second
    /// one's download (once per process) when it's missing; it never waits for one.
    static func prepare(_ choice: DictationLanguageChoice) {
        guard let key = key(choice), let second = choice.second else {
            readyPair = nil
            return
        }
        guard readyPair?.key != key, preparingKey != key else { return }
        guard #available(iOS 26.0, *) else { return }
        preparingKey = key
        Task { @MainActor in
            defer { if preparingKey == key { preparingKey = nil } }
            let secondLocale = Locale(identifier: DictationLanguageRouter.localeIdentifier(
                for: second, region: Locale.current.region?.identifier))
            guard let primary = await SpeechTranscriber.supportedLocale(equivalentTo: choice.locale),
                  let secondary = await SpeechTranscriber.supportedLocale(equivalentTo: secondLocale) else {
                AppGroupConfig.appendLog("WebViewMic", "Two languages: no Apple model for \(key)")
                return
            }
            var installed = true
            for locale in [primary, secondary] {
                let module = transcriber(for: locale)
                let status = await AssetInventory.status(forModules: [module])
                guard status != .installed else { continue }
                installed = false
                if status == .supported, installRequested.insert(locale.identifier).inserted {
                    Task.detached(priority: .utility) {
                        _ = try? await AssetInventory.reserve(locale: locale)
                        if let request = try? await AssetInventory.assetInstallationRequest(supporting: [module]) {
                            try? await request.downloadAndInstall()
                        }
                    }
                }
            }
            guard installed, DictationLanguageRouter.current().second == second else { return }
            readyPair = (primary, secondary, key)
            AppGroupConfig.appendLog("WebViewMic", "Two languages ready: \(primary.identifier) + \(secondary.identifier)")
        }
    }

    /// The merged text for a dictation Parakeet didn't write, or nil to keep Apple's single-language text: no pair
    /// ready, a reading that failed, the time limit, or a second reading that never won a phrase.
    static func finalText(samples: [Float], vocabulary: [String] = []) async -> String? {
        guard #available(iOS 26.0, *), let pair = readyPair, wantsAudio, !samples.isEmpty else { return nil }
        guard let url = try? writeWAV(samples) else { return nil }
        let started = Date()
        let work = Task { @MainActor () -> String? in
            defer { try? FileManager.default.removeItem(at: url) }
            return await merged(url, primary: pair.primary, secondary: pair.secondary, vocabulary: vocabulary)
        }
        let box = ResultBox()
        let finished = await OneShotSignal.wait(for: Task { @MainActor in box.value = await work.value }, timeout: timeout)
        let result = box.value
        let ms = Int(Date().timeIntervalSince(started) * 1000)
        AppGroupConfig.appendLog("WebViewMic", finished
            ? "Two languages: \(result == nil ? "kept the first language" : "merged") in \(ms) ms"
            : "Two languages: over \(Int(timeout)) s, kept the first language")
        return finished ? result : nil
    }

    // MARK: - Reading twice (Hex's `AppleSpeechTwoLanguage`)

    @available(iOS 26.0, *)
    private static func merged(_ url: URL, primary: Locale, secondary: Locale, vocabulary: [String]) async -> String? {
        async let first = reading(url, locale: primary, vocabulary: vocabulary)
        async let second = reading(url, locale: secondary, vocabulary: vocabulary)
        guard let a = await first, !a.words.isEmpty, let b = await second, !b.words.isEmpty else { return nil }
        let merged = TwoLanguageMerger.merge(primary: a.words, secondary: b.words)
        guard merged.usedSecondary, !merged.text.isEmpty else { return nil }
        return merged.text
    }

    @available(iOS 26.0, *)
    private static func transcriber(for locale: Locale) -> SpeechTranscriber {
        SpeechTranscriber(locale: locale, transcriptionOptions: [], reportingOptions: [],
                          attributeOptions: [.audioTimeRange, .transcriptionConfidence])
    }

    @available(iOS 26.0, *)
    private static func reading(_ url: URL, locale: Locale,
                                vocabulary: [String]) async -> (text: String, words: [TwoLanguageTimedWord])? {
        let transcriber = transcriber(for: locale)
        let analyzer = SpeechAnalyzer(modules: [transcriber],
                                      options: .init(priority: .userInitiated, modelRetention: .lingering))
        do {
            let file = try AVAudioFile(forReading: url)
            if !vocabulary.isEmpty {
                let context = AnalysisContext()
                context.contextualStrings[.general] = Array(vocabulary.prefix(100))
                try? await analyzer.setContext(context)
            }
            try await analyzer.start(inputAudioFile: file, finishAfterFile: true)
            var text = ""
            var words: [TwoLanguageTimedWord] = []
            for try await result in transcriber.results where result.isFinal {
                text += String(result.text.characters)
                words += timedWords(in: result.text)
            }
            return (text.trimmingCharacters(in: .whitespacesAndNewlines), words)
        } catch {
            AppGroupConfig.appendLog("WebViewMic", "Two languages: \(locale.identifier) reading failed: \(error.localizedDescription)")
            return nil
        }
    }

    /// One word per timed run with its characters, time range and confidence; a run without letters or a usable
    /// range stays on the word before it (Hex's `AppleSpeechTwoLanguage.words(in:)`).
    @available(iOS 26.0, *)
    static func timedWords(in text: AttributedString) -> [TwoLanguageTimedWord] {
        var words: [TwoLanguageTimedWord] = []
        var prefix = ""
        for run in text.runs {
            let characters = String(text[run.range].characters)
            guard !characters.isEmpty else { continue }
            let hasLetterOrNumber = characters.contains { $0.isLetter || $0.isNumber }
            if let range = run.audioTimeRange {
                let start = range.start.seconds
                let end = range.end.seconds
                if start.isFinite, end.isFinite, end >= start {
                    let confidence = min(1, max(0, run.transcriptionConfidence ?? 0.5))
                    if hasLetterOrNumber {
                        words.append(TwoLanguageTimedWord(text: prefix + characters, start: max(0, start),
                                                          end: max(0, end), confidence: confidence))
                        prefix = ""
                    } else if !words.isEmpty {
                        words[words.count - 1] = words[words.count - 1].appending(characters, endingAt: max(0, end))
                    } else {
                        prefix += characters
                    }
                    continue
                }
            }
            if !words.isEmpty {
                words[words.count - 1] = words[words.count - 1].appending(characters, endingAt: nil)
            } else {
                prefix += characters
            }
        }
        return words
    }

    /// Names those files, so `HeldDictationStore.removeStrayAudio` finds one that a keyboard iOS ended left behind.
    nonisolated static let filePrefix = "two-language-"

    /// The samples as a 16 kHz mono float WAV in the keyboard's temporary folder (Apple reads files whole).
    static func writeWAV(_ samples: [Float]) throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("\(filePrefix)\(UUID().uuidString).wav")
        let format = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: ParakeetAudioBuffer.sampleRate,
                                   channels: 1, interleaved: false)!
        let file = try AVAudioFile(forWriting: url, settings: format.settings)
        guard let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(samples.count)) else {
            throw DictationEngineError.noTranscript
        }
        buffer.frameLength = AVAudioFrameCount(samples.count)
        samples.withUnsafeBufferPointer { pointer in
            if let base = pointer.baseAddress { buffer.floatChannelData?[0].update(from: base, count: samples.count) }
        }
        try file.write(from: buffer)
        return url
    }
}

@MainActor
private final class ResultBox {
    var value: String?
}

// MARK: - A language Apple can't dictate here

/// A dictation in a language Apple has no model for on this iPhone, written by the multilingual Parakeet alone: no
/// live caption, the final text at ✓ (`WebViewDictationEngine` keeps the audio for it as for any Parakeet dictation).
@MainActor
final class ParakeetOnlySpeechBackend: SpeechRecognitionBackend {
    let name: String
    var onPartial: ((String) -> Void)?

    init(language: KeyboardLanguage) {
        name = "Parakeet only (\(language.rawValue), no Apple model)"
    }

    func append(_ buffer: AVAudioPCMBuffer) {}
    func finish(timeout: TimeInterval) async -> String { "" }
    func cancel() {}
}

/// Why a dictation in an enabled language can't start.
enum DictationLanguageError: LocalizedError, Equatable {
    case notOnThisIPhone(KeyboardLanguage)

    var errorDescription: String? {
        switch self {
        case .notOnThisIPhone(let language):
            let name = Locale(identifier: "en").localizedString(forLanguageCode: language.rawValue) ?? language.rawValue
            return "Dictation in \(name) isn't available on this iPhone yet."
        }
    }
}
