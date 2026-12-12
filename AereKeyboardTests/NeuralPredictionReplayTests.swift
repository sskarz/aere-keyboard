import XCTest

/// In-process prediction replay, mirroring `benchmarks/`' `testPrediction` (simulator, OCR'd bar) without the UI:
/// each sentence is typed letter by letter through `KeyboardViewModel` (auto-capitalised, exact letters, no
/// typos). Before every letter the bar is read, and the intended word is taken from it as soon as it shows, as
/// a person would. One-letter slots are ignored (the bench's OCR misses "I" / "a" on every keyboard). Personal
/// learning starts fresh for each run and learns as the run types, as on a reset keyboard.
///
/// - Keystroke savings = 1 − keystrokes used / (letters + spaces). A pick costs one keystroke and adds the space.
/// - Next-word top-3 = the next word was in the bar right after the space (words after the first).
///
/// Sets: the bench's 40 prediction sentences and `TypingReplayCorpus.dev` for tuning; `TypingReplayCorpus.test`
/// only with `PREDICTION_HELDOUT=1` (held-out, scored at most a few times; see docs/research/neural-next-word.md).
@MainActor
final class NeuralPredictionReplayTests: XCTestCase {
    struct Score: CustomStringConvertible {
        var keystrokes = 0
        var baseline = 0
        var nextHits = 0
        var nextTotal = 0
        var sentences = 0
        var savings: Double { 1 - Double(keystrokes) / Double(max(1, baseline)) }
        var nextTop3: Double { Double(nextHits) / Double(max(1, nextTotal)) }
        var description: String {
            String(format: "sentences=%d keystrokeSavings=%.1f%% nextTop3=%.1f%% (%d/%d) keystrokes=%d/%d",
                   sentences, savings * 100, nextTop3 * 100, nextHits, nextTotal, keystrokes, baseline)
        }
    }

    /// The bench's prediction set (`benchmarks/corpus/typing/sentences.json`, "prediction"), written for this project.
    static let benchSentences: [String] = [
        "are you free for a call this afternoon", "can you remind me to buy some apples",
        "we are almost there just five more minutes", "the internet is really slow today",
        "my sister just had a baby girl", "what should we have for dinner",
        "please don't tell anyone about the surprise", "the bus was late so i walked",
        "i will text you when i get there", "it is supposed to rain all weekend",
        "we need to book the hotel soon", "the game starts at eight",
        "the shop closes at six today", "please bring some snacks for the trip",
        "she is moving to a new city next month", "do you know where the remote is",
        "the coffee here is really good", "the team played really well tonight",
        "i will be there as soon as i can", "the baby finally fell asleep",
        "the house is a mess right now", "the hike was longer than i thought",
        "i forgot to reply to your message", "we will figure it out together",
        "the tickets sold out in minutes", "the meeting notes are in the shared folder",
        "i have to work late tonight", "i will see you at the airport",
        "i need to charge my laptop", "my neighbor has a new puppy",
        "can you grab some bread on the way home", "she always knows what to say",
        "the doctor appointment is at ten", "the new update fixed the problem",
        "the library is open until nine", "the meeting is in the big conference room",
        "the ice cream shop is finally open", "i will think about it and let you know",
        "it took forever to find a parking spot", "we should leave before the traffic gets bad",
    ]

    /// `PREDICTION_VERBOSE=letters`: also trace the bar before every letter.
    static let traceLetters = ProcessInfo.processInfo.environment["PREDICTION_VERBOSE"] == "letters"

    private final class Document {
        var text = ""
    }

    /// `oneLetterPicks`: also take "I" / "a" from the bar (a person can; the bench's OCR can't read them).
    static func replay(_ sentences: [String], verbose: Bool = false, oneLetterPicks: Bool = false) -> Score {
        // Default settings, as in the bench (other tests on this simulator may have changed them).
        AppGroupConfig.autocorrectEnabled = true
        AppGroupConfig.autoCapitalizationEnabled = true
        let personal = PersonalLanguage(defaults: nil)
        var score = Score()
        for sentence in sentences {
            let doc = Document()
            let vm = KeyboardViewModel()
            vm.insertTextHandler = { doc.text.append($0) }
            vm.deleteBackwardHandler = { if !doc.text.isEmpty { doc.text.removeLast() } }
            vm.documentContextBeforeInputProvider = { doc.text }
            vm.documentContextAfterInputProvider = { "" }
            vm.hasTextProvider = { !doc.text.isEmpty }
            vm.postProcessorProvider = { nil }
            vm.usePersonalLanguage(personal)
            vm.refreshState(hasFullAccess: true, needsInputModeSwitchKey: true, traits: FieldTraits())

            var trace: [String] = []
            for (wi, word) in sentence.split(separator: " ").map(String.init).enumerated() {
                let letters = Array(word.filter(\.isLetter))
                let target = word.lowercased()
                score.baseline += letters.count + 1
                var typed = 0
                var accepted: Int?
                while typed <= letters.count {
                    vm.refreshSuggestionsImmediate()
                    let bar = vm.suggestions
                    if typed == 0 && wi > 0 {
                        score.nextTotal += 1
                        if bar.contains(where: { $0.text.lowercased() == target }) { score.nextHits += 1 }
                        if verbose { trace.append("[\(bar.map(\.text).joined(separator: "|"))]") }
                    } else if verbose && Self.traceLetters {
                        trace.append("\(String(letters.prefix(typed)))[\(bar.map(\.text).joined(separator: "|"))]")
                    }
                    if typed < letters.count,
                       let pick = bar.first(where: { ($0.text.count > 1 || oneLetterPicks) && $0.text.lowercased() == target && !$0.isChip }) {
                        vm.applySuggestion(pick)
                        score.keystrokes += 1
                        accepted = typed
                        break
                    }
                    if typed == letters.count { break }
                    vm.handleCharacterTap(String(letters[typed]))
                    score.keystrokes += 1
                    typed += 1
                }
                if accepted != nil {
                    if !doc.text.hasSuffix(" ") { vm.handleSpaceTap(); score.keystrokes += 1 }
                } else {
                    vm.handleSpaceTap()
                    score.keystrokes += 1
                }
                if verbose { trace.append("\(word)@\(accepted.map(String.init) ?? "-")") }
            }
            score.sentences += 1
            if verbose { print("PRED-TRACE \(sentence) => \(doc.text) :: \(trace.joined(separator: " "))") }
        }
        return score
    }

    private var env: [String: String] { ProcessInfo.processInfo.environment }
    private var verbose: Bool { env["PREDICTION_VERBOSE"] != nil }

    override func tearDown() {
        TextPredictionEngine.neuralOverride = nil
        TextPredictionEngine.neuralSynchronous = false
        super.tearDown()
    }

    /// Scores `sentences` with the n-gram alone and with the neural model mixed in (the A/B of
    /// `diagnostics.neuralPredictor`). The neural pass runs inline here; on the keyboard it runs off main after the
    /// space, well inside the bench's 250 ms settle.
    private func scoreBothArms(_ name: String, _ sentences: [String]) -> (ngram: Score, neural: Score) {
        if let w = env["NEURAL_WEIGHT"].flatMap(Double.init) { TextPredictionEngine.neuralWeight = w }
        TextPredictionEngine.neuralSynchronous = true
        TextPredictionEngine.neuralOverride = false
        let ngram = Self.replay(sentences, verbose: verbose)
        print("PREDICTION set=\(name) neural=off \(ngram)")
        TextPredictionEngine.neuralOverride = true
        let neural = Self.replay(sentences, verbose: verbose)
        print("PREDICTION set=\(name) neural=on weight=\(TextPredictionEngine.neuralWeight) \(neural)")
        return (ngram, neural)
    }

    func testPredictionBenchSentences() throws {
        let (ngram, neural) = scoreBothArms("bench40", Self.benchSentences)
        XCTAssertGreaterThan(ngram.savings, 0.30)
        try XCTSkipUnless(NeuralPredictor.shared.isAvailable, "neural model not bundled")
        XCTAssertGreaterThan(neural.savings, ngram.savings)
    }

    func testPredictionDevSet() throws {
        let (ngram, neural) = scoreBothArms("dev", TypingReplayCorpus.dev)
        XCTAssertGreaterThan(ngram.savings, 0.30)
        try XCTSkipUnless(NeuralPredictor.shared.isAvailable, "neural model not bundled")
        XCTAssertGreaterThan(neural.savings, ngram.savings)
    }

    /// Diagnostic (NW_DIAG=1): what one-letter chips ("I", "a") are worth to a person on dev400's words (punctuation
    /// and number tokens dropped), i.e. the keystrokes the bench's OCR can't see. Prints both arms; asserts nothing.
    func testOneLetterChipValueDev400() throws {
        try XCTSkipUnless(env["NW_DIAG"] == "1", "diagnostic only on request (NW_DIAG=1)")
        TextPredictionEngine.neuralSynchronous = true
        TextPredictionEngine.neuralOverride = true
        if let v = env["NW_ONELETTER"].flatMap(Double.init) { TextPredictionEngine.oneLetterPenalty = v }
        defer { TextPredictionEngine.oneLetterPenalty = 0 }
        let sentences = EvalCorpus.dev400.map { s in
            s.split(separator: " ").map { $0.trimmingCharacters(in: CharacterSet(charactersIn: ".,!?;:")) }
                .filter { !$0.isEmpty && !$0.contains(where: \.isNumber) && $0.contains(where: \.isLetter) }
                .joined(separator: " ")
        }
        let ocr = Self.replay(sentences)
        let person = Self.replay(sentences, oneLetterPicks: true)
        print("NWDIAG penalty=\(TextPredictionEngine.oneLetterPenalty) ocr: \(ocr)")
        print("NWDIAG penalty=\(TextPredictionEngine.oneLetterPenalty) person: \(person) one-letter picks saved \(ocr.keystrokes - person.keystrokes)")
    }

    func testPredictionHeldOutSet() throws {
        try XCTSkipUnless(env["PREDICTION_HELDOUT"] != nil, "held-out scoring only on request (PREDICTION_HELDOUT=1)")
        _ = scoreBothArms("test", TypingReplayCorpus.test)
    }
}
