import UIKit
import XCTest

/// Real-word errors: a slip that lands on another vocabulary word ("five me" for "give me"). The rescorer
/// (`RealWordRescorer`) and the joint decision that uses it on the previous word. See
/// docs/research/real-word-correction.md. Every test uses its own in-memory personal model, so nothing depends on the
/// simulator's shared learned-word dictionary.
@MainActor
final class RealWordCorrectionTests: XCTestCase {
    private var doc: MockDocument!
    private var vm: KeyboardViewModel!
    private var savedNeural: (Bool?, Bool)!

    override func setUp() async throws {
        try await super.setUp()
        AppGroupConfig.clearLearnedWords()
        AppGroupConfig.autocorrectEnabled = true
        AppGroupConfig.autoCapitalizationEnabled = true
        savedNeural = (TextPredictionEngine.neuralOverride, TextPredictionEngine.neuralSynchronous)
        TextPredictionEngine.neuralOverride = false
        doc = MockDocument()
        vm = makeViewModel()
    }

    override func tearDown() async throws {
        (TextPredictionEngine.neuralOverride, TextPredictionEngine.neuralSynchronous) = savedNeural
        RealWordRescorer.enabled = true
        AppGroupConfig.clearLearnedWords()
        vm = nil
        doc = nil
        try await super.tearDown()
    }

    private func makeViewModel() -> KeyboardViewModel {
        let fresh = KeyboardViewModel()
        fresh.insertTextHandler = { [weak doc] text in doc?.insert(text) }
        fresh.deleteBackwardHandler = { [weak doc] in doc?.deleteBackward() }
        fresh.adjustTextPositionHandler = { [weak doc] offset in doc?.adjustCursor(by: offset) }
        fresh.documentContextBeforeInputProvider = { [weak doc] in doc?.before }
        fresh.documentContextAfterInputProvider = { [weak doc] in doc?.after }
        fresh.hasTextProvider = { [weak doc] in !(doc?.fullText.isEmpty ?? true) }
        fresh.postProcessorProvider = { nil }
        fresh.usePersonalLanguage(PersonalLanguage(defaults: nil))
        fresh.refreshState(hasFullAccess: true, needsInputModeSwitchKey: false, traits: FieldTraits(autocapitalizationType: .none))
        return fresh
    }

    /// Types `text` key by key with no tap geometry (" " is the space bar).
    private func type(_ text: String) {
        for ch in text {
            if ch == " " { vm.handleSpaceTap() } else { vm.handleCharacterTap(String(ch)) }
        }
    }

    private func typed(_ text: String) -> String {
        doc.reset()
        vm = makeViewModel()
        type(text)
        return doc.before
    }

    /// Types `text` with tap geometry: every letter dead centre on its key, except the letters at `seams` (index in
    /// `text` → the neighbouring key), which land on the seam between the two keys.
    private func typedWithTaps(_ text: String, seams: [Int: Character] = [:]) -> String {
        doc.reset()
        vm = makeViewModel()
        for (i, ch) in text.enumerated() {
            if ch == " " { vm.handleSpaceTap(); continue }
            let letter = Character(ch.lowercased())
            if let other = seams[i] {
                vm.recordLetterTapGeometry([letter: log(0.5), other: log(0.5)])
            } else if letter.isLetter {
                vm.recordLetterTapGeometry([letter: 0])
            }
            vm.handleCharacterTap(String(ch))
        }
        return doc.before
    }

    // MARK: - The rule

    func testGainWeighsTapsAgainstContext() {
        let lambda = AutocorrectDecoder.lmWeight
        let literal = RealWordRescorer.Reading(id: 1, display: "five", channel: 0.0, logProb: -9)
        let alt = RealWordRescorer.Reading(id: 2, display: "give", channel: 0.4, logProb: -3)
        XCTAssertEqual(RealWordRescorer.gain(of: alt, over: literal),
                       6 - RealWordRescorer.channelWeight * 0.4 / lambda, accuracy: 1e-9)
        // A seam tap (the literal's own taps cost something) narrows the gap.
        let seam = RealWordRescorer.Reading(id: 1, display: "five", channel: 0.2, logProb: -9)
        XCTAssertGreaterThan(RealWordRescorer.gain(of: alt, over: seam), RealWordRescorer.gain(of: alt, over: literal))
    }

    func testBestNeedsTheMarginAndABoundedEdit() {
        let literal = RealWordRescorer.Reading(id: 1, display: "five", channel: 0, logProb: -9)
        let close = RealWordRescorer.Reading(id: 2, display: "give", channel: 0.3, logProb: -1)
        let far = RealWordRescorer.Reading(id: 3, display: "fine", channel: RealWordRescorer.maxChannel + 0.1, logProb: 0)
        let weak = RealWordRescorer.Reading(id: 4, display: "dive", channel: 0.3, logProb: -8)
        XCTAssertEqual(RealWordRescorer.best(literal: literal, alternatives: [close, far], typedLength: 4, marginNats: 5)?.display, "give")
        XCTAssertNil(RealWordRescorer.best(literal: literal, alternatives: [far], typedLength: 4, marginNats: 5),
                     "an edit past maxChannel is never considered")
        XCTAssertNil(RealWordRescorer.best(literal: literal, alternatives: [weak], typedLength: 4, marginNats: 5),
                     "the typed word keeps its prior unless the context clearly beats it")
        XCTAssertNil(RealWordRescorer.best(literal: literal, alternatives: [literal], typedLength: 4, marginNats: -100))
    }

    // MARK: - The previous word, with its right neighbour (n-gram only)

    /// Correctly spelled slips the next word gives away. Each is one adjacent-key substitution.
    static let rightContextCases: [(typed: String, expected: String)] = [
        ("can you five me a call ", "can you give me a call "),
        ("i can't fond the remote ", "I can't find the remote "),
    ]

    func testPreviousWordIsFixedOnceTheNextWordArrives() {
        for c in Self.rightContextCases {
            XCTAssertEqual(typed(c.typed), c.expected, "typed \(c.typed.debugDescription)")
        }
    }

    /// The taps decide how much the context may say: a tap on the seam between two keys leaves the choice to the
    /// context, a tap dead centre on its key keeps the typed word.
    func testSeamTapLetsTheContextDecide() {
        // "can you five me": the "f" landed between f and g.
        XCTAssertEqual(typedWithTaps("can you five me a call ", seams: [8: "g"]), "can you give me a call ")
        XCTAssertEqual(typedWithTaps("can you five me a call "), "can you five me a call ", "a centre tap on f keeps \"five\"")
    }

    /// Correctly typed sentences whose words have close neighbours: the typed word's prior holds.
    static let cleanSentences = [
        "we have five dollars left ",
        "there is a kink in the hose ",
        "my new car is red ",
        "the span of the bridge is long ",
        "we found the cake in the fridge ",
        "the bill was paid on time ",
        "she gave me a ride home ",
        "that was a good game last night ",
        "put the box on the table ",
        "can you mow the lawn ",
        "the hood of the car is open ",
        "he ran to the store ",
    ]

    func testCleanSentencesAreLeftAlone() {
        for s in Self.cleanSentences {
            XCTAssertEqual(typed(s), s, "clean text must be unchanged")
            XCTAssertEqual(typedWithTaps(s), s, "clean text typed dead centre must be unchanged")
        }
    }

    func testLearnedAndCapitalisedWordsAreNeverRescored() {
        _ = vm // fresh model per call below
        XCTAssertEqual(typed("can you Five me "), "can you Five me ", "a capitalised word mid-sentence is a name")
    }

    // MARK: - The word being committed, with the neural model's left context

    func testNeuralLeftContextFixesTheCommittedWord() throws {
        TextPredictionEngine.neuralOverride = true
        TextPredictionEngine.neuralSynchronous = true
        guard TextPredictionEngine().activeNeural != nil else { throw XCTSkip("neural model not bundled") }
        // "she was petting the fog", the "f" between f and d: "the fog" is a common pair, so the n-gram rule leaves it;
        // only the neural model's view of the whole left context ("petting the") fixes it, at the word's own space.
        // (Sentence-initial "the fog is barking" no longer works since the 2026-11-25 fine-tune: on Tatoeba-style
        // text "The fog ..." is a likely start, so left context alone shouldn't decide it.)
        XCTAssertEqual(typedWithTaps("she was petting the fog ", seams: [20: "d"]), "she was petting the dog ")
        XCTAssertEqual(typedWithTaps("she was petting the fog "), "she was petting the fog ", "a centre tap on f keeps \"fog\"")
        RealWordRescorer.enabled = false
        XCTAssertEqual(typedWithTaps("she was petting the fog ", seams: [20: "d"]), "she was petting the fog ",
                       "without the rescorer the n-gram rule leaves it")
    }

    func testNeuralLeftContextLeavesCleanTextAlone() throws {
        TextPredictionEngine.neuralOverride = true
        TextPredictionEngine.neuralSynchronous = true
        guard TextPredictionEngine().activeNeural != nil else { throw XCTSkip("neural model not bundled") }
        // Real taps: dead centre on each key. (With no tap geometry at all, an adjacent key costs about as little as
        // a seam tap does, and "a kink in the hose" reads as "a link in the hose" on the left context alone.)
        for s in Self.cleanSentences {
            XCTAssertEqual(typedWithTaps(s), s, "clean text must be unchanged with the neural model")
        }
    }
}
