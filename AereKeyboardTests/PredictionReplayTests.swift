import UIKit
import XCTest

/// Offline prediction harness: the live benchmark's `testPrediction` (benchmarks/AereBench, KeyboardBenchTests)
/// replayed through the real `KeyboardViewModel`, without a simulator UI, OCR or timing.
///
/// Per sentence (a fresh document, one fresh in-memory `PersonalLanguage` for the whole run, so pairs learned from
/// earlier sentences count as they do live):
/// - before each letter of a word, the bar is read: the three slots as `KeyboardView` lays them out, normalised
///   like the bench's `SuggestionReader` (lower case, straight apostrophes, quotes and edge punctuation dropped).
///   One-letter slots ("I", "a") are ignored, because the bench's OCR doesn't read them; so are slots with no
///   letters (emoji chips);
/// - the intended word is taken from the bar as soon as it shows (one keystroke), and the keyboard's own space after
///   a pick counts as typed; otherwise the letters are tapped at their key centres, shift-aware, so the context is
///   auto-capitalised exactly as the live field's is;
/// - a space ends every word (one keystroke) unless a pick already added it.
///
/// Keystroke savings = 1 − keystrokes / (letters + 1 per word); next-word top-3 = the word was in the bar read
/// right after the previous space (words after the first). For sentences with punctuation and digits (dev400,
/// locked300): trailing ".,!?;:" are typed exactly after the word (each a keystroke, and in the baseline); a token
/// with a digit or no letters is typed exactly and isn't a prediction target; a sentence that ends in punctuation
/// gets no final space (it is sent as it is), in keystrokes and baseline alike. For the bench's 40 sentences (letters
/// only) this is exactly the bench's procedure.
///
/// Records: one JSON line per sentence in the bench's schema (`type: prediction`), written to
/// `$EVAL_OUT/prediction-<set>.jsonl` when TEST_RUNNER_EVAL_OUT is set, so benchmarks/analyze.py reads them.
@MainActor
final class PredictionReplayTests: XCTestCase {
    struct Stats: CustomStringConvertible {
        var sentences = 0
        var keystrokes = 0
        var baseline = 0
        var nextHits = 0
        var nextN = 0
        var exact = 0
        var accepted = 0
        var predictableWords = 0
        var keystrokeSavings: Double { 1 - Double(keystrokes) / Double(max(1, baseline)) }
        var nextTop3: Double { Double(nextHits) / Double(max(1, nextN)) }
        var description: String {
            String(format: "sentences=%d ksr=%.2f top3=%.2f keystrokes=%d baseline=%d next=%d/%d exact=%d accepted=%d/%d",
                   sentences, keystrokeSavings * 100, nextTop3 * 100, keystrokes, baseline, nextHits, nextN, exact,
                   accepted, predictableWords)
        }
    }

    /// The bench's 40 prediction sentences (benchmarks/corpus/typing/make_plans.py: `test[::3][:40]`).
    static var benchSentences: [String] {
        Array(stride(from: 0, to: TypingReplayCorpus.test.count, by: 3).map { TypingReplayCorpus.test[$0] }.prefix(40))
    }

    override func setUp() async throws {
        try await super.setUp()
        AppGroupConfig.autocorrectEnabled = true
        AppGroupConfig.autoCapitalizationEnabled = true
        AppGroupConfig.showNumberRow = false
        // The bench waits 250 ms before each tap; two spaces never come within the double-space window there.
        AppGroupConfig.doubleSpacePeriodEnabled = false
        // The bar as the live keyboard draws it with default settings: emoji and calculator chips on, and the emoji
        // catalog loaded (the keyboard prewarms it when it appears; without it no emoji chip ever shows).
        // NW_EMOJI=0 (diagnostic only): no emoji chips, to see how many hits the chip in the right slot costs.
        AppGroupConfig.emojiSuggestionsEnabled = ProcessInfo.processInfo.environment["NW_EMOJI"] != "0"
        // NW_EMOJI_MEANING=0 (diagnostic only): no emoji by meaning (EmojiMeaning.swift), to see what its chips cost.
        AppGroupConfig.emojiMeaningEnabled = ProcessInfo.processInfo.environment["NW_EMOJI_MEANING"] != "0"
        AppGroupConfig.calculatorChipEnabled = true
        _ = EmojiCatalog.shared()
        // Opt-in neural next-word model (TEST_RUNNER_NEURAL=1, perf-judge.sh --neural). Its boundary pass runs inline
        // here; on the keyboard it runs off main right after the space (`TextPredictionEngine.prefetchNeuralBoundary`),
        // well inside the bench's 250 ms settle. NEURAL_ASYNC=1 replays that timing instead.
        if ProcessInfo.processInfo.environment["NEURAL"] == "1" {
            TextPredictionEngine.neuralOverride = true
            let env = ProcessInfo.processInfo.environment
            // NEURAL_ASYNC=1: the keyboard's own timing instead. Nothing is computed inline; before every read of the
            // bar the replay waits, as the bench does, for the one-frame coalesce, the off-main analysis and the
            // neural pass to land (`settle`). Slower (a few ms per read), and it reproduces what the live bench saw.
            TextPredictionEngine.neuralSynchronous = !Self.liveTiming
            if Self.liveTiming { _ = NeuralPredictor.shared.computeNow([]) }
            // NW_BOUNDARY_PREFETCH=0: the keyboard before the boundary pass started at the space (for A/B runs).
            if env["NW_BOUNDARY_PREFETCH"] == "0" { TextPredictionEngine.boundaryPrefetch = false }
            if let w = env["NEURAL_WEIGHT"].flatMap(Double.init) {
                TextPredictionEngine.neuralWeight = w
            }
            // Experiment knobs (NW_*), tuning on dev400 only.
            if env["NW_LOGLINEAR"] == "1" { TextPredictionEngine.neuralMixLogLinear = true }
            if let v = env["NW_BYORDER"] { TextPredictionEngine.neuralWeightByOrder = v.split(separator: ",").compactMap { Double($0) } }
            if let v = env["NW_ENT_SLOPE"].flatMap(Double.init) { TextPredictionEngine.neuralEntropySlope = v }
            if let v = env["NW_ENT_REF"].flatMap(Double.init) { TextPredictionEngine.neuralEntropyRef = v }
            if let v = env["NW_PERSONAL"].flatMap(Int.init) { TextPredictionEngine.personalNextMode = v }
            if let v = env["NW_PERSONAL_MU"].flatMap(Double.init) { TextPredictionEngine.personalNextMu = v }
            if let v = env["NW_POOL_TOP"].flatMap(Int.init) { TextPredictionEngine.neuralPoolTop = v }
            if let v = env["NW_POOL_NGRAM"].flatMap(Int.init) { TextPredictionEngine.ngramPoolNext = v }
            if let v = env["NW_ONELETTER"].flatMap(Double.init) { TextPredictionEngine.oneLetterPenalty = v }
        }
    }

    override func tearDown() async throws {
        TextPredictionEngine.neuralOverride = nil
        TextPredictionEngine.neuralSynchronous = false
        TextPredictionEngine.boundaryPrefetch = true
        AppGroupConfig.emojiSuggestionsEnabled = true
        AppGroupConfig.emojiMeaningEnabled = true
        TextPredictionEngine.neuralWeight = 0.7
        TextPredictionEngine.neuralMixLogLinear = false
        TextPredictionEngine.neuralWeightByOrder = nil
        TextPredictionEngine.neuralEntropySlope = 0
        TextPredictionEngine.personalNextMode = 0
        TextPredictionEngine.oneLetterPenalty = 0
        TextPredictionEngine.neuralPoolTop = 24
        TextPredictionEngine.ngramPoolNext = 8
        AppGroupConfig.doubleSpacePeriodEnabled = true
        try await super.tearDown()
    }

    /// NEURAL_ASYNC=1 (with NEURAL=1): the bar is read with the keyboard's own async timing (see `setUp`).
    static let liveTiming = ProcessInfo.processInfo.environment["NEURAL_ASYNC"] == "1"

    /// Live timing: runs the main run loop until the bar has settled. First one coalesce window (the keyboard's
    /// 16 ms refresh debounce), then until the off-main work is drained and the bar hasn't changed for two rounds.
    static func settle(_ vm: KeyboardViewModel) {
        func spin(_ s: TimeInterval) { RunLoop.main.run(until: Date().addingTimeInterval(s)) }
        spin(Double(KeyboardViewModel.suggestionCoalesceNanoseconds) / 1e9 + 0.004)
        var last = vm.suggestions
        var stable = 0
        for _ in 0..<60 {
            vm.waitForBackgroundWork()
            spin(0.003)
            if vm.suggestions == last { stable += 1; if stable >= 2 { break } } else { stable = 0; last = vm.suggestions }
        }
    }

    // MARK: Tests

    /// Calibration against the live bench (Aere, simulator, 2026-11-23): keystroke savings 42.9%, next-word top-3 21.4%.
    func testPredictionBench40() throws {
        let s = try run(Self.benchSentences, set: "bench40")
        XCTAssertEqual(s.sentences, 40)
        XCTAssertGreaterThan(s.keystrokeSavings, 0)
    }

    /// Sentences from a text file, one per line (`PREDICTION_FILE=<path>`, set `PREDICTION_SET` for the record names). Used for
    /// outside corpora, e.g. the genuine mobile emails of the Vertanen noisy-typing dataset (tools/typing-bench). Opt-in.
    func testPredictionFromFile() throws {
        guard let path = ProcessInfo.processInfo.environment["PREDICTION_FILE"] else { throw XCTSkip("set PREDICTION_FILE") }
        let lines = try String(contentsOfFile: path, encoding: .utf8).split(separator: "\n").map(String.init).filter { !$0.isEmpty }
        let s = try run(lines, set: ProcessInfo.processInfo.environment["PREDICTION_SET"] ?? "file", write: false)
        XCTAssertGreaterThan(s.keystrokeSavings, 0)
    }

    func testPredictionDev400() throws {
        let s = try run(EvalCorpus.dev400, set: "dev400")
        XCTAssertGreaterThan(s.keystrokeSavings, 0)
    }

    /// The locked set: final judging only (TEST_RUNNER_EVAL_LOCKED=1). Never tune on its output.
    func testPredictionLocked300() throws {
        guard EvalCorpus.lockedRunAllowed else { throw XCTSkip("locked set: set TEST_RUNNER_EVAL_LOCKED=1 (judging only)") }
        _ = try run(EvalCorpus.locked300, set: "locked300")
    }

    /// The harness's bookkeeping on a sentence whose every word is easy: picks add their own space, keystrokes
    /// never exceed the baseline, and the text comes out as the sentence.
    func testPredictionHarnessBookkeeping() throws {
        let s = try run(["thanks for letting me know", "see you tomorrow."], set: "selftest", write: false)
        XCTAssertEqual(s.sentences, 2)
        XCTAssertLessThanOrEqual(s.keystrokes, s.baseline)
        XCTAssertEqual(s.exact, 2, "both sentences come out exactly")
    }

    /// After a space the bar is drawn at once from the n-gram, and the neural pass for the new boundary starts off
    /// main; when it lands the bar is redrawn with it, as the inline (synchronous) path draws it. Before
    /// `TextPredictionEngine.boundaryPrefetch` nothing asked for that pass until the next letter, so the bar right
    /// after a space never had the model in it.
    func testBoundaryPassRedrawsTheBarAfterASpace() throws {
        guard NeuralPredictor.shared.isAvailable else { throw XCTSkip("no bundled next-word model") }
        _ = try XCTUnwrap(LanguageModel.shared)
        TextPredictionEngine.neuralOverride = true
        TextPredictionEngine.neuralSynchronous = false
        _ = NeuralPredictor.shared.computeNow([])
        XCTAssertEqual(NeuralPredictor.shared.loadState, .loaded)
        func type(_ words: String, into vm: KeyboardViewModel) {
            for word in words.split(separator: " ") {
                for ch in word { vm.handleCharacterTap(String(ch)) }
                vm.handleSpaceTap()
            }
        }
        final class Field { var text = "" }
        func makeViewModel(_ field: Field) -> KeyboardViewModel {
            let vm = KeyboardViewModel()
            vm.insertTextHandler = { field.text.append($0) }
            vm.deleteBackwardHandler = { if !field.text.isEmpty { field.text.removeLast() } }
            vm.documentContextBeforeInputProvider = { field.text }
            vm.documentContextAfterInputProvider = { "" }
            vm.hasTextProvider = { !field.text.isEmpty }
            vm.postProcessorProvider = { nil }
            vm.usePersonalLanguage(PersonalLanguage(defaults: nil))
            vm.refreshState(hasFullAccess: true, needsInputModeSwitchKey: true, traits: FieldTraits())
            return vm
        }
        // A sentence no other test types, so its boundary distributions aren't cached yet.
        let sentence = "my cousin wants the blue umbrella back by"
        let asyncField = Field()
        let vm = makeViewModel(asyncField)
        type(sentence, into: vm)
        Self.settle(vm)
        let drawn = vm.suggestions.map(\.text)

        TextPredictionEngine.neuralSynchronous = true
        let syncField = Field()
        let reference = makeViewModel(syncField)
        type(sentence, into: reference)
        reference.refreshSuggestionsImmediate()
        XCTAssertEqual(asyncField.text, syncField.text)
        XCTAssertEqual(drawn, reference.suggestions.map(\.text), "the bar after the space is the model's")

        TextPredictionEngine.boundaryPrefetch = false
        TextPredictionEngine.neuralSynchronous = false
        let oldField = Field()
        let old = makeViewModel(oldField)
        type("my cousin wants the green umbrella back by", into: old)
        Self.settle(old)
        XCTAssertNil(NeuralPredictor.shared.cachedDistribution(
            for: TextPredictionEngine().neuralContext(before: oldField.text, activeWord: "") ?? []),
            "without the boundary pass nothing computes the distribution after a space")
    }

    // MARK: Harness

    /// Bar slots as the bench's OCR would read them: `KeyboardView`'s three-slot layout, normalised, one-letter and
    /// letterless slots dropped.
    static func readSlots(_ suggestions: [TextSuggestion]) -> [(text: String, suggestion: TextSuggestion)?] {
        KeyboardView.slotSuggestions(suggestions).map { s in
            guard let s else { return nil }
            let text = normalize(s.text)
            guard text.count > 1, text.contains(where: \.isLetter) else { return nil }
            return (text, s)
        }
    }

    /// `SuggestionReader.normalize` of the bench.
    static func normalize(_ s: String) -> String {
        s.lowercased()
            .replacingOccurrences(of: "\u{2019}", with: "'")
            .trimmingCharacters(in: CharacterSet(charactersIn: "\"\u{201C}\u{201D}'.,!? "))
    }

    private static let trailingPunctuation = Set(".,!?;:")

    func run(_ sentences: [String], set: String, write: Bool = true) throws -> Stats {
        let savedLearned = AppGroupConfig.learnedWords
        AppGroupConfig.learnedWords = []
        defer { AppGroupConfig.learnedWords = savedLearned }
        _ = try XCTUnwrap(LanguageModel.shared)
        let grid = TypingReplayTests.makeLiveGrid()
        let letters = grid.letterAndSpaceFrames.letters
        let personal = PersonalLanguage(defaults: nil)
        let writer = write ? EvalRecordWriter(name: "prediction-\(set)", kb: "aere-replay") : nil
        var stats = Stats()

        for (si, sentence) in sentences.enumerated() {
            var text = ""
            let vm = KeyboardViewModel()
            vm.insertTextHandler = { text.append($0) }
            vm.deleteBackwardHandler = { if !text.isEmpty { text.removeLast() } }
            vm.documentContextBeforeInputProvider = { text }
            vm.documentContextAfterInputProvider = { "" }
            vm.hasTextProvider = { !text.isEmpty }
            vm.postProcessorProvider = { nil }
            vm.usePersonalLanguage(personal)
            vm.refreshState(hasFullAccess: true, needsInputModeSwitchKey: true, traits: FieldTraits())
            grid.letterPriorProvider = { vm.nextLetterPrior(forPrefix: $0) }
            grid.wordEndProbabilityProvider = { vm.wordEndProbability(forPrefix: $0) }
            grid.periodEndProbabilityProvider = { vm.periodEndProbability(forPrefix: $0) }

            func tapLetter(_ ch: Character) throws {
                let frame = try XCTUnwrap(letters[Character(ch.lowercased())], "no key for \(ch)")
                let centre = CGPoint(x: frame.midX, y: frame.midY)
                grid.activeWordPrefix = vm.activeWordPrefix
                vm.recordLetterTapGeometry(grid.letterLogLikelihoods(at: centre))
                let raw = String(ch).lowercased()
                vm.handleCharacterTap(vm.shiftState.isUppercased ? raw.uppercased() : raw)
            }
            func bar() -> [(text: String, suggestion: TextSuggestion)?] {
                if Self.liveTiming { Self.settle(vm) } else { vm.refreshSuggestionsImmediate() }
                return Self.readSlots(vm.suggestions)
            }

            let tokens = sentence.split(separator: " ").map(String.init)
            var keystrokes = 0
            var baseline = 0
            var wordRecords: [[String: Any]] = []
            for (wi, token) in tokens.enumerated() {
                var core = Substring(token)
                var trailing: [Character] = []
                while let last = core.last, Self.trailingPunctuation.contains(last) { trailing.insert(last, at: 0); core = core.dropLast() }
                let isWord = core.contains(where: \.isLetter) && !core.contains(where: \.isNumber)
                // A message that ends in punctuation is sent as it is: no final space (as in the typing replay).
                let endsMessage = wi == tokens.count - 1 && !trailing.isEmpty
                guard isWord else {
                    // Numbers and symbols: typed exactly, not a prediction target.
                    for ch in token { vm.handleCharacterTap(String(ch)); keystrokes += 1 }
                    baseline += token.count
                    if !endsMessage { vm.handleSpaceTap(); keystrokes += 1; baseline += 1 }
                    continue
                }
                let wordLetters = Array(core.filter(\.isLetter))
                let target = Self.normalize(String(core))
                baseline += wordLetters.count + trailing.count + (endsMessage ? 0 : 1)
                stats.predictableWords += 1
                var typed = 0
                var accepted: Int?
                var nextWordBar: [String] = []
                while typed <= wordLetters.count {
                    let slots = bar()
                    if typed == 0 { nextWordBar = slots.map { $0?.text ?? "" } }
                    if typed < wordLetters.count, let slot = slots.compactMap({ $0 }).first(where: { $0.text == target }) {
                        vm.applySuggestion(slot.suggestion)
                        keystrokes += 1
                        accepted = typed
                        break
                    }
                    if typed == wordLetters.count { break }
                    // Letters in the word that aren't on the letter keys (apostrophes) are never tapped, as in the bench.
                    try tapLetter(wordLetters[typed])
                    keystrokes += 1
                    typed += 1
                }
                for p in trailing { vm.handleCharacterTap(String(p)); keystrokes += 1 }
                if endsMessage {
                    // Sent as it is.
                } else if accepted != nil && trailing.isEmpty {
                    // Most keyboards add a space after a picked suggestion; add one where this one didn't.
                    if !text.hasSuffix(" ") { vm.handleSpaceTap(); keystrokes += 1 }
                } else {
                    vm.handleSpaceTap()
                    keystrokes += 1
                }
                if accepted != nil { stats.accepted += 1 }
                let hit = nextWordBar.contains(target)
                if wi > 0 { stats.nextN += 1; if hit { stats.nextHits += 1 } }
                wordRecords.append([
                    "w": String(core), "idx": wi, "acceptedAfter": accepted.map { $0 as Any } ?? NSNull(),
                    "barBefore": nextWordBar, "nextTop3": hit,
                ])
            }
            stats.sentences += 1
            stats.keystrokes += keystrokes
            stats.baseline += baseline
            if TypingReplayTests.words(text) == TypingReplayTests.words(sentence) { stats.exact += 1 }
            writer?.write([
                // The bench's own ids for its 40 sentences, so analyze.py pairs offline and live records.
                "type": "prediction", "id": set == "bench40" ? String(format: "pred-%03d", si) : String(format: "pred-%@-%03d", set, si),
                "ref": sentence, "out": text,
                "keystrokes": keystrokes, "baseline": baseline, "words": wordRecords,
            ])
        }
        print("JUDGE prediction set=\(set) \(stats)")
        if let path = writer?.path { print("JUDGE records \(path)") }
        return stats
    }
}

/// Writes benchmark records (one JSON object per line, the schema of benchmarks/analyze.py) to
/// `$EVAL_OUT/<name>.jsonl`. Nil when TEST_RUNNER_EVAL_OUT isn't set. The file is replaced on first write.
final class EvalRecordWriter {
    let path: String
    private let kb: String
    private let handle: FileHandle

    init?(name: String, kb: String) {
        guard let dir = ProcessInfo.processInfo.environment["EVAL_OUT"], !dir.isEmpty else { return nil }
        try? FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
        path = (dir as NSString).appendingPathComponent("\(name).jsonl")
        FileManager.default.createFile(atPath: path, contents: nil)
        guard let h = FileHandle(forWritingAtPath: path) else { return nil }
        handle = h
        self.kb = kb
    }

    deinit { try? handle.close() }

    func write(_ record: [String: Any]) {
        var r = record
        r["kb"] = kb
        r["device"] = "iphone-duo-closed-replay"
        r["run"] = ProcessInfo.processInfo.environment["EVAL_RUN"] ?? "r0"
        r["at"] = ISO8601DateFormatter().string(from: Date())
        guard let data = try? JSONSerialization.data(withJSONObject: r, options: [.sortedKeys]) else { return }
        handle.write(data)
        handle.write(Data("\n".utf8))
    }
}
