import Foundation

// Dictate with Aere: the keyboard's text pipeline for a finished dictation, in the app (and the unit tests). Every
// step is a keyboard file the app compiles unchanged (SpokenSymbols, SpokenFormatting, DictationVocabulary,
// DictationCleaner, KeyboardBarFeatures).

/// The keyboard's pipeline for a finished dictation (`KeyboardViewModel.finishDictation`), minus what needs a text
/// field: spoken symbols, spoken formatting, My Words, the cleanup style (or Translate What I Say), formatting again,
/// your spellings, and a capital at the start (Casual stays lower case).
@MainActor
final class KeyboardPipelinePolisher: OutsideDictationPolishing {
    /// The keyboard's `cleanupTimeout` and `translationTimeout`.
    static let cleanupTimeout: TimeInterval = 4
    static let translationTimeout: TimeInterval = 8

    private let makeProcessor: () -> DictationPostProcessor?
    private let loadVocabulary: () -> DictationVocabulary
    private let formats: () -> Bool

    /// The defaults read the person's settings from the App Group, as the keyboard does; tests pass their own.
    init(processor: @escaping () -> DictationPostProcessor? = { DictationPostProcessing.fromSettings() },
         vocabulary: @escaping () -> DictationVocabulary = { DictationVocabulary.load() },
         formats: @escaping () -> Bool = { AppGroupConfig.voiceFormattingEnabled }) {
        makeProcessor = processor
        loadVocabulary = vocabulary
        self.formats = formats
    }

    func polish(_ transcript: String, staysOnPhone: Bool) async -> String {
        let vocabulary = loadVocabulary()
        let spoken = DictationTextFormatter.applySpokenCommands(transcript.trimmingCharacters(in: .whitespacesAndNewlines))
        let formatted = format(spoken)
        let worded = vocabulary.apply(to: formatted)
        let body = worded.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !body.isEmpty else { return body }
        let processor = makeProcessor()
        if staysOnPhone { DictationPostProcessing.ownKeyCleaner(of: processor)?.staysOnPhone = true }
        var cleaned = body
        if let processor {
            cleaned = await Self.run(processor, on: body)
        }
        let text = vocabulary.finalSpelling(format(cleaned.trimmingCharacters(in: .whitespacesAndNewlines)))
        let final = text.isEmpty ? body : text
        let casual = processor?.writesLowerCase == true && final != body
        return DictationTextFormatter.adaptToContext(final, before: "", capitalizesSentenceStart: !casual)
    }

    private func format(_ text: String) -> String {
        formats() ? SpokenFormatting.apply(text, language: SpokenFormatting.dictationLanguage) : text
    }

    /// The processor's answer, or its fallback when it fails or runs past its time limit. Cancelling ends its work too, with
    /// a request that is out.
    static func run(_ processor: DictationPostProcessor, on text: String) async -> String {
        if let instant = processor.immediateResult(for: text) { return instant }
        processor.prepare()
        let limit = processor.timeLimit(for: text) ?? cleanupTimeout
        let timeout = processor is TranslatingPostProcessor ? max(limit, translationTimeout) : limit
        let box = ResultBox()
        let work = Task { @MainActor in
            box.value = try? await processor.process(text)
        }
        await withTaskCancellationHandler {
            _ = await OneShotSignal.wait(for: work, timeout: timeout)
        } onCancel: {
            work.cancel()
        }
        work.cancel()
        return box.value ?? processor.fallback(for: text)
    }

    @MainActor private final class ResultBox { var value: String? }
}

