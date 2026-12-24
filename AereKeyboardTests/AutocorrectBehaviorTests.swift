import UIKit
import XCTest

/// In-memory text document harness mimicking `UITextDocumentProxy` with exact cursor position
/// (`documentContextBeforeInput` + `documentContextAfterInput`) for end-to-end `KeyboardViewModel` testing.
@MainActor
class MockDocument {
    var before: String = ""
    var after: String = ""

    var fullText: String { before + after }

    func insert(_ text: String) {
        before.append(text)
    }

    func deleteBackward() {
        guard !before.isEmpty else { return }
        before.removeLast()
    }

    func adjustCursor(by offset: Int) {
        if offset < 0 {
            let steps = min(-offset, before.count)
            for _ in 0..<steps {
                let ch = before.removeLast()
                after.insert(ch, at: after.startIndex)
            }
        } else if offset > 0 {
            let steps = min(offset, after.count)
            for _ in 0..<steps {
                let ch = after.removeFirst()
                before.append(ch)
            }
        }
    }

    func reset(before: String = "", after: String = "") {
        self.before = before
        self.after = after
    }
}

@MainActor
final class AutocorrectBehaviorTests: XCTestCase {
    private var doc: MockDocument!
    private var vm: KeyboardViewModel!

    override func setUp() async throws {
        try await super.setUp()
        AppGroupConfig.clearLearnedWords()
        AppGroupConfig.autocorrectEnabled = true
        AppGroupConfig.autoCapitalizationEnabled = true
        AppGroupConfig.doubleSpacePeriodEnabled = true

        doc = MockDocument()
        vm = KeyboardViewModel()
        vm.insertTextHandler = { [weak doc] text in doc?.insert(text) }
        vm.deleteBackwardHandler = { [weak doc] in doc?.deleteBackward() }
        vm.adjustTextPositionHandler = { [weak doc] offset in doc?.adjustCursor(by: offset) }
        vm.documentContextBeforeInputProvider = { [weak doc] in doc?.before }
        vm.documentContextAfterInputProvider = { [weak doc] in doc?.after }
        vm.hasTextProvider = { [weak doc] in !(doc?.fullText.isEmpty ?? true) }

        vm.refreshState(
            hasFullAccess: true,
            needsInputModeSwitchKey: false,
            traits: FieldTraits(
                returnKeyType: .default,
                keyboardType: .default,
                autocorrectionType: .yes,
                autocapitalizationType: .none,
                isSecureTextEntry: false,
                enablesReturnKeyAutomatically: false,
                hasText: false
            )
        )
    }

    override func tearDown() async throws {
        AppGroupConfig.clearLearnedWords()
        vm = nil
        doc = nil
        try await super.tearDown()
    }

    // MARK: - Typing Helpers

    private func typeWord(_ word: String) {
        for ch in word {
            vm.handleCharacterTap(String(ch))
        }
        vm.refreshSuggestionsImmediate()
    }

    private func typeAndSpace(_ word: String) {
        typeWord(word)
        vm.handleSpaceTap()
    }

    private func pressBackspaceOnce() {
        vm.beginDeletePress()
        vm.endDeletePress()
    }

    // MARK: - 1. Classic Typos & Spelling Autocorrect

    func testClassicTyposOnSpace() {
        let cases: [(String, String)] = [
            ("teh", "the"),
            ("helo", "hello"),
            ("definately", "definitely"),
            ("becuase", "because"),
            ("recieve", "receive"),
            ("seperate", "separate"),
            ("thier", "their"),
            ("freind", "friend"),
            ("tommorow", "tomorrow"),
            ("accomodate", "accommodate"),
            ("wrold", "world"),
            ("jsut", "just"),
            ("wiht", "with"),
            ("peopel", "people"),
            ("restaraunt", "restaurant")
        ]

        for (typed, expected) in cases {
            doc.reset()
            vm.refreshState(hasFullAccess: true, needsInputModeSwitchKey: false, traits: FieldTraits(autocapitalizationType: .none))
            typeAndSpace(typed)
            XCTAssertEqual(doc.before, expected + " ", "Expected '\(typed)' + Space -> '\(expected) ', got '\(doc.before)'")
        }
    }

    // MARK: - 2. QWERTY Spatial Proximity Typos

    func testQwertySpatialProximityTypos() {
        let cases: [(String, String)] = [
            ("whst", "what"),
            ("abour", "about"),
            ("goibg", "going"),
            ("thibk", "think"),
            ("tge", "the"),
            ("woukd", "would"),
            ("hsve", "have"),
            ("rhat", "that"),
            ("frim", "from"),
            ("helllo", "hello"),
            ("thhe", "the")
        ]

        for (typed, expected) in cases {
            doc.reset()
            vm.refreshState(hasFullAccess: true, needsInputModeSwitchKey: false, traits: FieldTraits(autocapitalizationType: .none))
            typeAndSpace(typed)
            XCTAssertEqual(doc.before, expected + " ", "QWERTY typo '\(typed)' -> expected '\(expected) ', got '\(doc.before)'")
        }
    }

    // MARK: - 3. Standalone "i" -> "I" & Contractions

    func testStandaloneIAndContractions() {
        // Standalone "i" -> "I"
        typeAndSpace("i")
        XCTAssertEqual(doc.before, "I ")

        // Standalone "i" with comma
        doc.reset(before: "yes ")
        typeWord("i")
        vm.handleCharacterTap(",")
        XCTAssertEqual(doc.before, "yes I,")

        // Unambiguous contractions
        let contractions: [(String, String)] = [
            ("im", "I'm"),
            ("ive", "I've"),
            ("i'm", "I'm"),
            ("i'll", "I'll"),
            ("dont", "don't"),
            ("cant", "can't"),
            ("wont", "won't"),
            ("didnt", "didn't"),
            ("youre", "you're"),
            ("theyre", "they're"),
            ("thats", "that's"),
            ("whats", "what's"),
            ("couldve", "could've")
        ]

        for (typed, expected) in contractions {
            doc.reset()
            typeAndSpace(typed)
            XCTAssertEqual(doc.before, expected + " ", "Contraction '\(typed)' -> expected '\(expected) ', got '\(doc.before)'")
        }
    }

    // MARK: - 4. Context-Aware Ambiguous Contractions (Apple Nuance)

    func testContextAwareContractions() {
        // "ill" at sentence start -> "I'll "
        doc.reset()
        typeAndSpace("ill")
        XCTAssertEqual(doc.before, "I'll ")

        // "I feel ill" -> keeps "ill" (does NOT corrupt to "I'll")
        doc.reset(before: "I feel ")
        typeAndSpace("ill")
        XCTAssertEqual(doc.before, "I feel ill ")

        // "id" at sentence start -> "I'd "
        doc.reset()
        typeAndSpace("id")
        XCTAssertEqual(doc.before, "I'd ")

        // "my id" -> keeps "id"
        doc.reset(before: "my ")
        typeAndSpace("id")
        XCTAssertEqual(doc.before, "my id ")

        // "lets" at sentence start -> "let's "
        doc.reset()
        typeAndSpace("lets")
        XCTAssertEqual(doc.before, "let's ")

        // "he lets" -> keeps "lets"
        doc.reset(before: "he ")
        typeAndSpace("lets")
        XCTAssertEqual(doc.before, "he lets ")

        // "were" & "its" are valid words — not force-corrected, but offer soft contraction pill
        doc.reset()
        typeWord("were")
        XCTAssertTrue(vm.suggestions.contains(where: { $0.text == "we're" && $0.kind == .prediction }))
        vm.handleSpaceTap()
        XCTAssertEqual(doc.before, "were ")

        doc.reset()
        typeWord("its")
        XCTAssertTrue(vm.suggestions.contains(where: { $0.text == "it's" && $0.kind == .prediction }))
        vm.handleSpaceTap()
        XCTAssertEqual(doc.before, "its ")
    }

    // MARK: - 5. Punctuation & Return Triggers

    func testPunctuationAndReturnTriggerAutocorrect() {
        // Period
        doc.reset()
        typeWord("helo")
        vm.handleCharacterTap(".")
        XCTAssertEqual(doc.before, "hello.")

        // Comma
        doc.reset()
        typeWord("dont")
        vm.handleCharacterTap(",")
        XCTAssertEqual(doc.before, "don't,")

        // Exclamation
        doc.reset()
        typeWord("teh")
        vm.handleCharacterTap("!")
        XCTAssertEqual(doc.before, "the!")

        // Question mark
        doc.reset()
        typeWord("whats")
        vm.handleCharacterTap("?")
        XCTAssertEqual(doc.before, "what's?")

        // Return key
        doc.reset()
        typeWord("helo")
        vm.handleReturnTap()
        XCTAssertEqual(doc.before, "hello\n")

        // Long-press domain suffix ".com" must NOT autocorrect domain prefix
        doc.reset()
        typeWord("tehsite")
        vm.handleCharacterTap(".com", fromLongPress: true)
        XCTAssertEqual(doc.before, "tehsite.com")
    }

    // MARK: - 6. Brand / Proper Capitalization, Case Preservation, Acronyms & Double-Cap Slips

    func testCapitalizationAcronymsAndDoubleInitialCap() {
        // Apple brands & weekdays
        let brands: [(String, String)] = [
            ("iphone", "iPhone"),
            ("ipad", "iPad"),
            ("ios", "iOS"),
            ("macos", "macOS"),
            ("monday", "Monday")
        ]
        for (typed, expected) in brands {
            doc.reset()
            typeAndSpace(typed)
            XCTAssertEqual(doc.before, expected + " ")
        }

        // Capitalized typos preserve leading capital
        doc.reset()
        typeAndSpace("Helo")
        XCTAssertEqual(doc.before, "Hello ")

        doc.reset()
        typeAndSpace("Dont")
        XCTAssertEqual(doc.before, "Don't ")

        // Double-initial-capital Shift slip
        doc.reset()
        typeAndSpace("THe")
        XCTAssertEqual(doc.before, "The ")

        doc.reset()
        typeAndSpace("THis")
        XCTAssertEqual(doc.before, "This ")

        // ALL-CAPS acronyms (Caps Lock OFF) are NOT mangled
        for acronym in ["NASA", "JSON", "API", "HTML", "FYI", "LGTM"] {
            doc.reset()
            typeAndSpace(acronym)
            XCTAssertEqual(doc.before, acronym + " ", "Acronym '\(acronym)' must not be autocorrected")
        }

        // Mixed-case code identifiers are NOT mangled
        for ident in ["myVar", "SwiftUI", "viewModel"] {
            doc.reset()
            typeAndSpace(ident)
            XCTAssertEqual(doc.before, ident + " ", "Identifier '\(ident)' must not be autocorrected")
        }

        // Missed-space common pairs
        doc.reset()
        typeAndSpace("inthe")
        XCTAssertEqual(doc.before, "in the ")

        doc.reset()
        typeAndSpace("thankyou")
        XCTAssertEqual(doc.before, "thank you ")

        doc.reset()
        typeAndSpace("alot")
        XCTAssertEqual(doc.before, "a lot ")
    }

    /// A dropped Space tap between two real words (seen on-device during fast two-thumb typing)
    /// is repaired on the next Space, while real single-word corrections still win.
    func testDroppedSpaceBetweenRealWordsIsRepaired() {
        for (typed, expected) in [("okaytesting", "okay testing"), ("typingquickly", "typing quickly"), ("howit", "how it")] {
            doc.reset()
            typeAndSpace(typed)
            XCTAssertEqual(doc.before, expected + " ", "Missed-space '\(typed)' -> expected '\(expected) ', got '\(doc.before)'")
        }

        // Single-word typo beats a split ("testinf" must become "testing", not "test inf")
        doc.reset()
        typeAndSpace("testinf")
        XCTAssertEqual(doc.before, "testing ")
    }

    // MARK: - 7. Gibberish, Elongation, Non-Prose & Mid-Word Safety Guards

    func testSafetyGuardsPreventOverCorrection() {
        // Gibberish
        for garbage in ["asdfgh", "xzqwp", "zzzzz"] {
            doc.reset()
            typeAndSpace(garbage)
            XCTAssertEqual(doc.before, garbage + " ", "Gibberish '\(garbage)' must not be over-corrected")
        }

        // Expressive elongation
        for expressive in ["heyyyy", "nooooo", "sooooo"] {
            doc.reset()
            typeAndSpace(expressive)
            XCTAssertEqual(doc.before, expressive + " ", "Expressive '\(expressive)' must stay intact")
        }

        // @handle, #tag, path, dot-notation
        doc.reset(before: "@")
        typeAndSpace("teh")
        XCTAssertEqual(doc.before, "@teh ")

        doc.reset(before: "#")
        typeAndSpace("helo")
        XCTAssertEqual(doc.before, "#helo ")

        doc.reset(before: "foo.")
        typeAndSpace("helo")
        XCTAssertEqual(doc.before, "foo.helo ")

        // Mid-word cursor: cursor between "helo" and "world" must NOT autocorrect
        doc.reset(before: "helo", after: "world")
        vm.handleSpaceTap()
        XCTAssertEqual(doc.before, "helo ")
        XCTAssertEqual(doc.after, "world")
    }

    // MARK: - 8. Apple-Exact Undo / Revert Behavior (Backspace + Revert Chip + Learning)

    func testBackspaceRevertAndNoReAutocorrect() {
        // Space-triggered autocorrect -> Backspace reverts to original & suppresses re-correction
        doc.reset()
        typeAndSpace("teh")
        XCTAssertEqual(doc.before, "the ")
        XCTAssertEqual(vm.suggestions.first?.kind, .revert)
        XCTAssertEqual(vm.suggestions.first?.text, "teh")

        pressBackspaceOnce()
        XCTAssertEqual(doc.before, "teh")

        // Pressing Space again must keep "teh " (never re-autocorrect!)
        vm.handleSpaceTap()
        XCTAssertEqual(doc.before, "teh ")

        // Punctuation-triggered autocorrect -> Backspace reverts to original
        doc.reset()
        typeWord("dont")
        vm.handleCharacterTap(",")
        XCTAssertEqual(doc.before, "don't,")
        XCTAssertEqual(vm.suggestions.first?.kind, .revert)
        XCTAssertEqual(vm.suggestions.first?.text, "dont")

        pressBackspaceOnce()
        XCTAssertEqual(doc.before, "dont")
    }

    func testTapRevertChipRestoresOriginalAndLearnsWord() {
        doc.reset()
        typeAndSpace("helo")
        XCTAssertEqual(doc.before, "hello ")

        // Slot 1 must be the `.revert` chip for "helo"
        guard let revertChip = vm.suggestions.first, revertChip.kind == .revert else {
            return XCTFail("Expected .revert chip in Slot 1 after autocorrect, got \(vm.suggestions)")
        }
        XCTAssertEqual(revertChip.text, "helo")

        // Tapping `↩ “helo”` restores "helo " (preserving the space!) and learns "helo"
        vm.applySuggestion(revertChip)
        XCTAssertEqual(doc.before, "helo ")
        XCTAssertTrue(AppGroupConfig.learnedWords.contains("helo"))

        // Typing "helo" again now respects the learned dictionary
        typeAndSpace("helo")
        XCTAssertEqual(doc.before, "helo helo ")
    }

    func testTapRevertChipAfterPunctuationPreservesPunctuation() {
        doc.reset()
        typeWord("helo")
        vm.handleCharacterTap(".")
        XCTAssertEqual(doc.before, "hello.")

        guard let revertChip = vm.suggestions.first, revertChip.kind == .revert else {
            return XCTFail("Expected .revert chip after punctuation autocorrect")
        }
        vm.applySuggestion(revertChip)
        XCTAssertEqual(doc.before, "helo.")
    }

    func testBackspacingOntoRecentlyAutocorrectedWordShowsRevertChip() {
        doc.reset()
        typeAndSpace("wrold")
        XCTAssertEqual(doc.before, "world ")

        // User keeps typing "x" then backspaces twice to land at end of "world"
        vm.handleCharacterTap("x")
        XCTAssertEqual(doc.before, "world x")
        pressBackspaceOnce()
        pressBackspaceOnce()
        XCTAssertEqual(doc.before, "world")

        guard let revertChip = vm.suggestions.first, revertChip.kind == .revert else {
            return XCTFail("Expected .revert chip when backspacing back onto 'world', got \(vm.suggestions)")
        }
        XCTAssertEqual(revertChip.text, "wrold")
        vm.applySuggestion(revertChip)
        XCTAssertEqual(doc.before, "wrold")
    }

    /// Keeping a word is honoured at once for the session, and learned permanently the SECOND time (one
    /// accidental tap mustn't make a typo stick forever).
    func testTapLiteralSlotKeepsWordAndLearnsItTheSecondTime() {
        let word = "flurb" + String((0..<4).map { _ in "qxzjkv".randomElement()! })
        vm.usePersonalLanguage(PersonalLanguage(defaults: nil))
        doc.reset()
        typeWord(word)
        XCTAssertEqual(vm.suggestions.first?.kind, .literal)
        XCTAssertEqual(vm.suggestions.first?.text, word)

        if let literal = vm.suggestions.first {
            vm.applySuggestion(literal)
        }
        XCTAssertEqual(doc.before, word + " ")
        XCTAssertFalse(AppGroupConfig.learnedWords.contains(word), "not learned after one tap")

        typeWord(word)
        if let literal = vm.suggestions.first(where: { $0.kind == .literal }) {
            vm.applySuggestion(literal)
        }
        XCTAssertTrue(AppGroupConfig.learnedWords.contains(word), "learned the second time")
    }

    func testPersonalFixAppliesAfterTheSameFixTwice() {
        let personal = PersonalLanguage(defaults: nil)
        personal.noteFix(typed: "keyfol", fixed: "Keyfold")
        XCTAssertNil(personal.fix(for: "keyfol"), "once isn't enough")
        personal.noteFix(typed: "keyfol", fixed: "Keyfold")
        XCTAssertEqual(personal.fix(for: "keyfol"), "Keyfold")
        vm.usePersonalLanguage(personal)
        doc.reset()
        typeWord("keyfol")
        XCTAssertEqual(vm.suggestions.first(where: { $0.kind == .autocorrect })?.text, "Keyfold")
        personal.removeFix(for: "keyfol")
        XCTAssertNil(personal.fix(for: "keyfol"), "a revert forgets it")
    }

    func testFrequentWordPairsLeadNextWordPredictions() {
        let personal = PersonalLanguage(defaults: nil)
        personal.notePair("grab", "boba")
        XCTAssertTrue(personal.frequentNext(after: "grab").isEmpty, "seen once: not yet")
        personal.notePair("grab", "boba")
        XCTAssertEqual(personal.frequentNext(after: "grab"), ["boba"])
        XCTAssertEqual(personal.noteRejection(of: "zork"), false)
        XCTAssertEqual(personal.noteRejection(of: "zork"), true)
    }

    /// `nextCounts` (the personal cache component's counts) holds only suggestible pairs, with their counts.
    func testPersonalNextCountsHoldOnlySuggestiblePairs() {
        let personal = PersonalLanguage(defaults: nil)
        personal.notePair("see", "you")
        XCTAssertEqual(personal.nextCounts(after: "see"), [:], "seen once: not counted")
        personal.notePair("see", "you")
        personal.notePair("See", "you")
        personal.notePair("see", "it")
        XCTAssertEqual(personal.nextCounts(after: "SEE"), ["you": 3])
    }

    /// The next-word mix keeps its shipped behaviour unless a test turns an experiment knob on.
    func testNeuralMixExperimentKnobsDefaultOff() {
        XCTAssertEqual(TextPredictionEngine.neuralWeight, 0.7)
        XCTAssertFalse(TextPredictionEngine.neuralMixLogLinear)
        XCTAssertNil(TextPredictionEngine.neuralWeightByOrder)
        XCTAssertEqual(TextPredictionEngine.neuralEntropySlope, 0)
        XCTAssertEqual(TextPredictionEngine.personalNextMode, 0)
        XCTAssertEqual(TextPredictionEngine.oneLetterPenalty, 0)
        XCTAssertEqual(TextPredictionEngine.neuralPoolTop, 24)
        XCTAssertEqual(TextPredictionEngine.ngramPoolNext, 8)
    }

    /// The distribution's entropy is a proper one: between 0 and ln V nats, and consistent with its log-probs.
    func testNeuralDistributionEntropy() throws {
        let neural = NeuralPredictor.shared
        try XCTSkipUnless(neural.isAvailable, "neural model not bundled")
        let dist = try XCTUnwrap(neural.computeNow([]))
        let v = Double(neural.vocabularySize)
        XCTAssertGreaterThan(dist.entropy, 0)
        XCTAssertLessThan(Double(dist.entropy), log(v))
        let direct = -dist.logProbs.reduce(0.0) { $0 + exp(Double($1)) * Double($1) }
        XCTAssertEqual(Double(dist.entropy), direct, accuracy: 1e-2)
    }

    // MARK: - 9. QuickType Auto-Space Absorption

    func testAutoSpaceAbsorptionOnPunctuationAndSpace() {
        // Tapping a suggestion pill appends a trailing auto-space; tapping "." absorbs it!
        doc.reset()
        typeWord("helo")
        guard let autoPill = vm.suggestions.first(where: { $0.kind == .autocorrect }) else {
            return XCTFail("Expected autocorrect suggestion for 'helo'")
        }
        vm.applySuggestion(autoPill)
        XCTAssertEqual(doc.before, "hello ")

        vm.handleCharacterTap(".")
        XCTAssertEqual(doc.before, "hello.", "Expected auto-space to be absorbed before period")

        // Tapping a suggestion pill then tapping Space once does NOT produce double space
        doc.reset()
        typeWord("helo")
        if let pill = vm.suggestions.first(where: { $0.kind == .autocorrect }) {
            vm.applySuggestion(pill)
        }
        XCTAssertEqual(doc.before, "hello ")
        vm.handleSpaceTap()
        XCTAssertEqual(doc.before, "hello ", "Single Space right after QuickType pill must not insert double space")
    }

    // MARK: - 10. Double-Space Period & Auto-Capitalization Reset on Backspace

    func testDoubleSpacePeriodAndAutoCapResetOnDelete() {
        vm.refreshState(
            hasFullAccess: true,
            needsInputModeSwitchKey: false,
            traits: FieldTraits(autocapitalizationType: .sentences)
        )
        XCTAssertEqual(vm.shiftState, .shifted)

        typeWord("helo")
        vm.handleSpaceTap()
        XCTAssertEqual(doc.before, "hello ")

        // Second rapid Space -> ". " and auto-cap activates
        vm.handleSpaceTap()
        XCTAssertEqual(doc.before, "hello. ")
        XCTAssertEqual(vm.shiftState, .shifted)

        // Backspace over the space -> cursor is after ".", auto-cap must turn OFF!
        pressBackspaceOnce()
        XCTAssertEqual(doc.before, "hello.")
        XCTAssertEqual(vm.shiftState, .lowercase)
    }

    // MARK: - 12. Full Natural Messy Sentence End-to-End

    func testFullMessySentenceEndToEnd() {
        vm.refreshState(
            hasFullAccess: true,
            needsInputModeSwitchKey: false,
            traits: FieldTraits(autocapitalizationType: .sentences)
        )

        // Simulate realistic thumb typing with Shift auto-cap active:
        func typeKey(_ ch: String) {
            let text = (vm.shiftState.isUppercased && ch.count == 1 && ch.first?.isLetter == true)
                ? ch.uppercased()
                : ch
            vm.handleCharacterTap(text)
        }
        func typeLetters(_ s: String) {
            for c in s { typeKey(String(c)) }
        }

        // "im goibg to teh store becuase i dont have alot of time."
        typeLetters("im"); vm.handleSpaceTap()
        typeLetters("goibg"); vm.handleSpaceTap()
        typeLetters("to"); vm.handleSpaceTap()
        typeLetters("teh"); vm.handleSpaceTap()
        typeLetters("store"); vm.handleSpaceTap()
        typeLetters("becuase"); vm.handleSpaceTap()
        typeLetters("i"); vm.handleSpaceTap()
        typeLetters("dont"); vm.handleSpaceTap()
        typeLetters("have"); vm.handleSpaceTap()
        typeLetters("alot"); vm.handleSpaceTap()
        typeLetters("of"); vm.handleSpaceTap()
        typeLetters("time"); typeKey(".")

        XCTAssertEqual(doc.before, "I'm going to the store because I don't have a lot of time.")

        // Start a second sentence with double-space or Space + typo + punctuation
        vm.handleSpaceTap()
        XCTAssertEqual(vm.shiftState, .shifted)
        typeLetters("ill"); vm.handleSpaceTap()
        typeLetters("br"); // partial / short non-fix? Let's test "be right back!"
        pressBackspaceOnce(); pressBackspaceOnce()
        typeLetters("be"); vm.handleSpaceTap()
        typeLetters("right"); vm.handleSpaceTap()
        typeLetters("back"); typeKey("!")

        XCTAssertEqual(
            doc.before,
            "I'm going to the store because I don't have a lot of time. I'll be right back!"
        )
    }

    // MARK: - 11. Respects Field Traits (Password / URL / Autocorrection Disabled)

    func testRespectsFieldTraitsDisablingAutocorrect() {
        let disabledTraits: [FieldTraits] = [
            FieldTraits(autocorrectionType: .no),
            FieldTraits(isSecureTextEntry: true),
            FieldTraits(keyboardType: .URL),
            FieldTraits(keyboardType: .emailAddress)
        ]

        for traits in disabledTraits {
            doc.reset()
            vm.refreshState(hasFullAccess: true, needsInputModeSwitchKey: false, traits: traits)
            typeAndSpace("teh")
            XCTAssertEqual(doc.before, "teh ", "Autocorrect must be disabled for traits: \(traits)")
            XCTAssertFalse(vm.suggestions.contains { $0.kind == .autocorrect }, "Nothing may be marked for auto-apply: \(traits)")
            if traits.isSecureTextEntry {
                XCTAssertTrue(vm.suggestions.isEmpty, "Secure fields never show suggestions")
            }
        }
    }

    /// Browser address bars and many search fields only turn autocorrection off. Like Apple's keyboard, the bar
    /// must still show words there (device report: suggestions stayed empty in other apps).
    func testSuggestionsStillShowWhenAFieldOnlyDisablesAutocorrection() {
        for traits in [FieldTraits(keyboardType: .webSearch, autocorrectionType: .no), FieldTraits(keyboardType: .URL)] {
            doc.reset()
            vm.refreshState(hasFullAccess: true, needsInputModeSwitchKey: false, traits: traits)
            XCTAssertFalse(vm.suggestions.isEmpty, "Next-word predictions must show for \(traits)")
            typeWord("teh")
            vm.refreshSuggestionsImmediate()
            XCTAssertFalse(vm.suggestions.isEmpty, "Completions/corrections must show while typing for \(traits)")
            XCTAssertTrue(vm.suggestions.contains { $0.text.lowercased() == "the" }, "Got \(vm.suggestions.map(\.text))")
            XCTAssertFalse(vm.suggestions.contains { $0.kind == .autocorrect })
        }
        doc.reset()
        vm.refreshState(hasFullAccess: true, needsInputModeSwitchKey: false, traits: FieldTraits(keyboardType: .numberPad))
        XCTAssertTrue(vm.suggestions.isEmpty, "Number pads show no suggestions")
    }

    // MARK: - 13. Language-Model Accuracy Table (Apple-parity autocorrect)

    /// Types `text` key by key: " " is the space bar, "\n" return, everything else a key tap.
    private func typeText(_ text: String) {
        for ch in text {
            switch ch {
            case " ": vm.handleSpaceTap()
            case "\n": vm.handleReturnTap()
            default: vm.handleCharacterTap(String(ch))
            }
        }
    }

    private struct AccuracyCase {
        let category: String
        let prefix: String
        let typed: String
        let expected: String
    }

    private static func table(_ category: String, _ pairs: [(String, String)], prefix: String = "") -> [AccuracyCase] {
        pairs.map { AccuracyCase(category: category, prefix: prefix, typed: $0.0 + " ", expected: prefix + $0.1 + " ") }
    }

    private static let accuracyTable: [AccuracyCase] =
        table("adjacent-key", [
            ("hsve", "have"), ("tge", "the"), ("whst", "what"), ("abour", "about"), ("goibg", "going"),
            ("thibk", "think"), ("woukd", "would"), ("rhat", "that"), ("frim", "from"), ("jusy", "just"),
            ("pleasr", "please"), ("somethimg", "something"), ("probabky", "probably"), ("todsy", "today"),
            ("tomorroe", "tomorrow"), ("meetimg", "meeting"), ("kniw", "know"), ("eant", "want"), ("wirk", "work"),
            ("realky", "really"), ("gping", "going"), ("yoi", "you"), ("hpw", "how"), ("thst", "that"),
        ]) +
        table("transposition", [
            ("teh", "the"), ("adn", "and"), ("waht", "what"), ("taht", "that"), ("wrok", "work"), ("thsi", "this"),
            ("ahve", "have"), ("knwo", "know"), ("yuo", "you"), ("jsut", "just"), ("whihc", "which"), ("cna", "can"),
            ("sohuld", "should"), ("liek", "like"), ("tiem", "time"), ("peolpe", "people"),
        ]) +
        table("missing-letter", [
            ("becuse", "because"), ("tomorow", "tomorrow"), ("realy", "really"), ("helo", "hello"), ("wich", "which"),
            ("diffrent", "different"), ("intresting", "interesting"), ("acros", "across"),
            ("befor", "before"), ("finaly", "finally"), ("remeber", "remember"), ("beautful", "beautiful"),
            ("happend", "happened"), ("probaly", "probably"), ("mesage", "message"), ("nevr", "never"),
        ]) +
        // "thnk" is one letter from both "think" and "thank"; as a sentence's first word the model's <s> context
        // rightly prefers "Thank", so the case needs a left context.
        table("missing-letter", [("thnk", "think")], prefix: "I ") +
        table("extra-letter", [
            ("helllo", "hello"), ("thhe", "the"), ("yourr", "your"), ("whatt", "what"), ("goood", "good"),
            ("bacck", "back"), ("annd", "and"), ("beforre", "before"), ("knoww", "know"), ("thiss", "this"),
            ("worrk", "work"), ("peoplle", "people"),
        ]) +
        [
            AccuracyCase(category: "retroactive", prefix: "", typed: "th cat ", expected: "the cat "),
            AccuracyCase(category: "retroactive", prefix: "", typed: "tye cat ", expected: "the cat "),
            AccuracyCase(category: "retroactive", prefix: "I ", typed: "hsve a ", expected: "I have a "),
            AccuracyCase(category: "retroactive", prefix: "", typed: "i lobe you ", expected: "I love you "),
            AccuracyCase(category: "retroactive", prefix: "", typed: "see you tomorow ", expected: "see you tomorrow "),
            AccuracyCase(category: "retroactive", prefix: "", typed: "th e ", expected: "the "),
            AccuracyCase(category: "retroactive", prefix: "", typed: "th ing ", expected: "thing "),
            AccuracyCase(category: "retroactive", prefix: "", typed: "wh ich ", expected: "which "),
            AccuracyCase(category: "retroactive", prefix: "", typed: "th cat.", expected: "the cat."),
        ] +
        table("space-repair", [
            ("thecat", "the cat"), ("iwant", "I want"), ("seeyou", "see you"), ("letme", "let me"),
            ("canyou", "can you"), ("wantto", "want to"), ("andthen", "and then"), ("thisbis", "this is"),
            ("itnis", "it is"), ("whatbis", "what is"), ("sobmuch", "so much"),
        ]) +
        table("contraction", [
            ("dont", "don't"), ("im", "I'm"), ("ive", "I've"), ("cant", "can't"), ("wont", "won't"),
            ("didnt", "didn't"), ("youre", "you're"), ("isnt", "isn't"), ("wasnt", "wasn't"), ("theyre", "they're"),
            ("thats", "that's"), ("whats", "what's"), ("Im", "I'm"), ("ill", "I'll"), ("id", "I'd"), ("i", "I"),
        ]) +
        table("contraction", [("ill", "ill")], prefix: "I feel ") +
        table("contraction", [("id", "id")], prefix: "my ") +
        table("keep-valid", [
            ("quixotic", "quixotic"), ("ephemeral", "ephemeral"), ("serendipity", "serendipity"),
            ("kerfuffle", "kerfuffle"), ("form", "form"), ("quiet", "quiet"), ("quite", "quite"), ("lose", "lose"),
            ("loose", "loose"), ("than", "than"), ("then", "then"), ("lol", "lol"), ("omg", "omg"), ("btw", "btw"),
            ("idk", "idk"), ("gonna", "gonna"), ("kinda", "kinda"),
        ]) +
        table("keep-name", [("Sanskar", "Sanskar"), ("Xochitl", "Xochitl"), ("Priyanka", "Priyanka"), ("Tye", "Tye")],
              prefix: "I met ") +
        [
            AccuracyCase(category: "keep-nonprose", prefix: "", typed: "www.gogle.com ", expected: "www.gogle.com "),
            AccuracyCase(category: "keep-nonprose", prefix: "", typed: "john@gmial.com ", expected: "john@gmial.com "),
            AccuracyCase(category: "keep-nonprose", prefix: "at 3", typed: "pm ", expected: "at 3pm "),
            AccuracyCase(category: "keep-nonprose", prefix: "#", typed: "teh ", expected: "#teh "),
        ]

    /// Runs the whole table end-to-end through the view model and reports per-category accuracy.
    func testLanguageModelAccuracyTable() {
        var passed: [String: Int] = [:]
        var total: [String: Int] = [:]
        var failures: [String] = []
        for c in Self.accuracyTable {
            AppGroupConfig.clearLearnedWords()
            vm = makeFreshViewModel()
            doc.reset(before: c.prefix)
            typeText(c.typed)
            total[c.category, default: 0] += 1
            if doc.before == c.expected {
                passed[c.category, default: 0] += 1
            } else {
                failures.append("[\(c.category)] '\(c.prefix)\(c.typed)' -> '\(doc.before)' (expected '\(c.expected)')")
            }
        }
        let categories = ["adjacent-key", "transposition", "missing-letter", "extra-letter", "retroactive",
                          "space-repair", "contraction", "keep-valid", "keep-name", "keep-nonprose"]
        var lines: [String] = []
        for cat in categories {
            lines.append("ACCURACY \(cat): \(passed[cat] ?? 0)/\(total[cat] ?? 0)")
        }
        let sumPassed = passed.values.reduce(0, +), sumTotal = total.values.reduce(0, +)
        lines.append("ACCURACY TOTAL: \(sumPassed)/\(sumTotal)")
        print(lines.joined(separator: "\n"))
        for f in failures { print("ACCURACY FAIL \(f)") }
        XCTAssertTrue(failures.isEmpty, "Accuracy table failures:\n" + failures.joined(separator: "\n"))
    }

    /// Held-out cases written after the scoring weights were tuned on `accuracyTable` (never tuned against).
    /// Reported, with a soft floor, so regressions show up without over-fitting the weights to a fixed list.
    private static let holdoutTable: [AccuracyCase] =
        table("holdout", [
            ("wheb", "when"), ("ehat", "what"), ("coukd", "could"), ("sorru", "sorry"), ("tgank", "thank"),
            ("plwase", "please"), ("dinmer", "dinner"), ("mothrr", "mother"), ("evrning", "evening"),
            ("hte", "the"), ("aobut", "about"), ("wnat", "want"), ("gonig", "going"), ("comign", "coming"),
            ("nkow", "know"), ("rigth", "right"), ("agin", "again"), ("becaus", "because"), ("evry", "every"),
            ("frend", "friend"), ("litle", "little"), ("differnt", "different"), ("togther", "together"),
            ("probem", "problem"), ("excercise", "exercise"), ("tthe", "the"), ("andd", "and"), ("whaat", "what"),
            ("reallly", "really"), ("pleasee", "please"), ("isthe", "is the"), ("willbe", "will be"),
            ("doyou", "do you"), ("ifyou", "if you"), ("thatbis", "that is"), ("zeitgeist", "zeitgeist"),
            ("ubiquitous", "ubiquitous"), ("lmao", "lmao"), ("tbh", "tbh"), ("brb", "brb"),
        ]) +
        table("holdout", [("Jamal", "Jamal"), ("Kwame", "Kwame")], prefix: "with ") +
        [
            AccuracyCase(category: "holdout", prefix: "", typed: "th dog ", expected: "the dog "),
            AccuracyCase(category: "holdout", prefix: "", typed: "tye end ", expected: "the end "),
            AccuracyCase(category: "holdout", prefix: "", typed: "i hsve to go ", expected: "I have to go "),
            AccuracyCase(category: "holdout", prefix: "", typed: "wo rk ", expected: "work "),
        ]

    func testHeldOutAccuracy() {
        var failures: [String] = []
        for c in Self.holdoutTable {
            AppGroupConfig.clearLearnedWords()
            vm = makeFreshViewModel()
            doc.reset(before: c.prefix)
            typeText(c.typed)
            if doc.before != c.expected {
                failures.append("'\(c.prefix)\(c.typed)' -> '\(doc.before)' (expected '\(c.expected)')")
            }
        }
        let total = Self.holdoutTable.count
        print("ACCURACY HOLDOUT: \(total - failures.count)/\(total)")
        for f in failures { print("ACCURACY HOLDOUT FAIL \(f)") }
        XCTAssertGreaterThanOrEqual(Double(total - failures.count) / Double(total), 0.85, failures.joined(separator: "\n"))
    }

    private func makeFreshViewModel() -> KeyboardViewModel {
        let fresh = KeyboardViewModel()
        fresh.insertTextHandler = { [weak doc] text in doc?.insert(text) }
        fresh.deleteBackwardHandler = { [weak doc] in doc?.deleteBackward() }
        fresh.adjustTextPositionHandler = { [weak doc] offset in doc?.adjustCursor(by: offset) }
        fresh.documentContextBeforeInputProvider = { [weak doc] in doc?.before }
        fresh.documentContextAfterInputProvider = { [weak doc] in doc?.after }
        fresh.hasTextProvider = { [weak doc] in !(doc?.fullText.isEmpty ?? true) }
        fresh.refreshState(hasFullAccess: true, needsInputModeSwitchKey: false, traits: FieldTraits(autocapitalizationType: .none))
        return fresh
    }

    // MARK: - 14. Retroactive Fixes: Revert, Learning, Guards

    // These need a typo that the space bar leaves alone and only the next word fixes. Two-letter tokens are
    // only corrected on space into very common words, so "jb" stays "jb" until "is" makes it "job is".
    // ("th" no longer works: since the margin rule the space bar corrects it to "the" by itself. It only stayed
    // "th" on simulators whose shared keyboard dictionary had learned "th" in an earlier test run.)

    /// A personal model of the test's own, so rejection counts don't carry over from other tests.
    @discardableResult
    private func usePrivatePersonalLanguage() -> PersonalLanguage {
        let personal = PersonalLanguage(defaults: nil)
        vm.usePersonalLanguage(personal)
        return personal
    }

    func testRetroactiveFixRevertsOnBackspaceAndIsNotReapplied() {
        usePrivatePersonalLanguage()
        typeText("jb ")
        XCTAssertEqual(doc.before, "jb ", "Precondition: the space bar leaves the two-letter typo alone")
        typeText("is ")
        XCTAssertEqual(doc.before, "job is ")
        guard let chip = vm.suggestions.first, chip.kind == .revert else {
            return XCTFail("Expected revert chip after a retroactive fix, got \(vm.suggestions)")
        }
        XCTAssertEqual(chip.text, "jb", "The chip quotes the word that was changed")

        pressBackspaceOnce()
        XCTAssertEqual(doc.before, "jb is", "Backspace restores both words as typed")
        vm.handleSpaceTap()
        XCTAssertEqual(doc.before, "jb is ", "A reverted retroactive fix is never re-applied")
    }

    /// Reverting keeps the word for the session; it is learned for good the SECOND time it is turned down.
    func testRetroactiveFixRevertChipRestoresAndLearns() {
        let personal = usePrivatePersonalLanguage()
        typeText("jb is ")
        XCTAssertEqual(doc.before, "job is ")
        guard let chip = vm.suggestions.first, chip.kind == .revert else {
            return XCTFail("Expected revert chip, got \(vm.suggestions)")
        }
        vm.applySuggestion(chip)
        XCTAssertEqual(doc.before, "jb is ")
        XCTAssertFalse(AppGroupConfig.learnedWords.contains("jb"), "Not learned after one revert")

        typeText("jb was ")
        XCTAssertEqual(doc.before, "jb is jb was ", "A kept word is never corrected retroactively")

        // Next session: turning the same fix down again learns the word.
        doc.reset()
        vm = makeFreshViewModel()
        vm.usePersonalLanguage(personal)
        typeText("jb is ")
        XCTAssertEqual(doc.before, "job is ")
        guard let again = vm.suggestions.first, again.kind == .revert else {
            return XCTFail("Expected revert chip, got \(vm.suggestions)")
        }
        vm.applySuggestion(again)
        XCTAssertEqual(doc.before, "jb is ")
        XCTAssertTrue(AppGroupConfig.learnedWords.contains("jb"), "Learned the second time")
    }

    func testRetroactiveFixNeverTouchesWordsPickedFromTheBarOrEditedText() {
        // Word picked from the bar (literal) is locked.
        usePrivatePersonalLanguage()
        typeWord("jb")
        guard let literal = vm.suggestions.first, literal.kind == .literal else {
            return XCTFail("Expected literal slot")
        }
        vm.applySuggestion(literal)
        typeText("is ")
        XCTAssertEqual(doc.before, "jb is ")

        // Host text no longer matches what we inserted (another edit happened): never edit blind.
        doc.reset()
        AppGroupConfig.clearLearnedWords()
        vm = makeFreshViewModel()
        usePrivatePersonalLanguage()
        typeText("jb ")
        doc.before = "xx "            // the host changed the text under us
        typeText("is ")
        XCTAssertEqual(doc.before, "xx is ")

        // Never across a sentence end or punctuation.
        doc.reset()
        vm = makeFreshViewModel()
        usePrivatePersonalLanguage()
        typeText("jb. is ")
        XCTAssertEqual(doc.before, "jb. is ")
    }

    func testSpaceRepairRevertsOnBackspace() {
        typeText("thecat ")
        XCTAssertEqual(doc.before, "the cat ")
        XCTAssertEqual(vm.suggestions.first?.kind, .revert)
        XCTAssertEqual(vm.suggestions.first?.text, "thecat")
        pressBackspaceOnce()
        XCTAssertEqual(doc.before, "thecat")
    }

    /// Mirrors the E2E UI test: text prefilled before the keyboard appears, then a single Space.
    func testPrefilledTextAutocorrectsOnFirstSpace() {
        doc.reset(before: "I think whst")
        vm = makeFreshViewModel()
        vm.handleSpaceTap()
        XCTAssertEqual(doc.before, "I think what ")
    }

    func testLearnedSlangIsNeverCorrected() {
        AppGroupConfig.addLearnedWord("skrrt")
        AppGroupConfig.addLearnedWord("yeet")
        vm = makeFreshViewModel()
        typeText("skrrt yeet ")
        XCTAssertEqual(doc.before, "skrrt yeet ")
    }

    // MARK: - 15. Suggestion Bar Content (3 native slots)

    func testSuggestionBarSlotsWhileTypingAndBetweenWords() {
        // Pending correction: [ “typed” | bold correction | next best ]
        typeWord("hsve")
        XCTAssertEqual(vm.suggestions.count, 3, "\(vm.suggestions)")
        XCTAssertEqual(vm.suggestions[0], TextSuggestion(text: "hsve", kind: .literal))
        XCTAssertEqual(vm.suggestions[1], TextSuggestion(text: "have", kind: .autocorrect))
        XCTAssertEqual(vm.suggestions[2].kind, .prediction)

        // Valid word: literal + language-model completions, no forced correction.
        doc.reset()
        vm = makeFreshViewModel()
        typeWord("the")
        XCTAssertEqual(vm.suggestions.first, TextSuggestion(text: "the", kind: .literal))
        XCTAssertFalse(vm.suggestions.contains(where: { $0.kind == .autocorrect }))
        XCTAssertEqual(vm.suggestions.count, 3)
        XCTAssertTrue(vm.suggestions.dropFirst().allSatisfy { $0.text.hasPrefix("the") && $0.kind == .prediction },
                      "\(vm.suggestions)")

        // Context-aware completion: after "thank ", "y" completes to "you".
        doc.reset()
        vm = makeFreshViewModel()
        typeText("thank ")
        typeWord("y")
        XCTAssertTrue(vm.suggestions.contains(where: { $0.text == "you" && $0.kind == .prediction }), "\(vm.suggestions)")

        // Between words: bigram next-word predictions, best one in the middle slot.
        doc.reset()
        vm = makeFreshViewModel()
        typeText("thank ")
        vm.refreshSuggestionsImmediate()
        XCTAssertEqual(vm.suggestions.count, 3)
        XCTAssertEqual(vm.suggestions[1], TextSuggestion(text: "you", kind: .prediction), "\(vm.suggestions)")

        doc.reset()
        vm = makeFreshViewModel()
        typeText("going ")
        vm.refreshSuggestionsImmediate()
        XCTAssertEqual(vm.suggestions[1].text, "to", "\(vm.suggestions)")
        XCTAssertTrue(vm.suggestions.allSatisfy { $0.kind == .prediction })

        // Right after a correction: the original word is the left (quoted) slot; one tap reverts it.
        doc.reset()
        vm = makeFreshViewModel()
        typeText("teh ")
        XCTAssertEqual(vm.suggestions.first, TextSuggestion(text: "teh", kind: .revert))
        XCTAssertEqual(vm.suggestions.first?.displayLabel, "“teh”")
    }

    // MARK: - 16. Performance

    /// 50 keystrokes through the full view-model path with a synchronous suggestion refresh after EVERY key
    /// (worst case: no background precompute). Per-keystroke main-thread work must stay well under 5 ms on average.
    func testFiftyKeystrokeSequenceStaysWithinBudget() {
        let text = "the quick brown fox jumps ovr teh lazy dog and thw"
        XCTAssertEqual(text.count, 50)
        // Warm-up (first-touch page faults of the mapped model, UITextChecker spin-up).
        typeText("warm up ")
        doc.reset()
        vm = makeFreshViewModel()

        var samples: [Double] = []
        for ch in text {
            let start = CACurrentMediaTime()
            if ch == " " {
                vm.handleSpaceTap()
            } else {
                vm.handleCharacterTap(String(ch))
            }
            vm.refreshSuggestionsImmediate()
            samples.append((CACurrentMediaTime() - start) * 1000)
        }
        let total = samples.reduce(0, +)
        let avg = total / Double(samples.count)
        let sorted = samples.sorted()
        let p95 = sorted[Int(Double(sorted.count) * 0.95) - 1]
        print(String(format: "TIMING 50 keystrokes: total %.2f ms, avg %.3f ms, p95 %.3f ms, max %.3f ms",
                     total, avg, p95, sorted.last ?? 0))
        XCTAssertEqual(doc.before, "the quick brown fox jumps over the lazy dog and thw")
        XCTAssertLessThan(avg, 5.0, "Average per-keystroke work must stay under 5 ms")

        measure {
            doc.reset()
            for ch in text {
                if ch == " " { vm.handleSpaceTap() } else { vm.handleCharacterTap(String(ch)) }
                vm.refreshSuggestionsImmediate()
            }
        }
    }
}

// MARK: - Language Model API

final class LanguageModelTests: XCTestCase {
    private var lm: LanguageModel!

    override func setUpWithError() throws {
        lm = try XCTUnwrap(LanguageModel.shared, "en_US.kbdict must be bundled")
    }

    func testVocabularyAndFrequencies() throws {
        XCTAssertGreaterThan(lm.vocabularySize, 50_000)
        XCTAssertLessThanOrEqual(lm.vocabularySize, 60_000)
        XCTAssertTrue(lm.contains("the"))
        XCTAssertTrue(lm.contains("The"), "lookup is case-insensitive")
        XCTAssertTrue(lm.contains("don’t"), "curly apostrophes fold to '")
        XCTAssertFalse(lm.contains("teh"))
        let the = try XCTUnwrap(lm.logFrequency("the"))
        let cat = try XCTUnwrap(lm.logFrequency("cat"))
        XCTAssertGreaterThan(the, cat)
        XCTAssertLessThan(the, 0)
        XCTAssertNil(lm.logFrequency("qzxv"))
        XCTAssertEqual(lm.displayForm(of: try XCTUnwrap(lm.wordID("i"))), "I")
        XCTAssertEqual(lm.key(of: try XCTUnwrap(lm.wordID("Monday"))), "monday")
    }

    func testCompletionsAreBestFirstAndPrefixRangesAreContiguous() throws {
        let comps = lm.completions(prefix: "th", limit: 5)
        XCTAssertEqual(comps.first?.word, "the")
        XCTAssertEqual(comps.count, 5)
        XCTAssertTrue(comps.allSatisfy { $0.word.hasPrefix("th") })
        XCTAssertEqual(comps.map(\.logProbability), comps.map(\.logProbability).sorted(by: >))

        let range = lm.idRange(prefix: Array("tho".utf8))
        XCTAssertFalse(range.isEmpty)
        for id in range { XCTAssertTrue(lm.key(of: id).hasPrefix("tho")) }
        XCTAssertFalse(lm.key(of: range.upperBound).hasPrefix("tho"))
    }

    func testBigramsTrigramsAndNextWords() throws {
        XCTAssertNotNil(lm.bigramLogProb(prev: "the", word: "cat"))
        XCTAssertNil(lm.bigramLogProb(prev: "quixotic", word: "zebra"))
        XCTAssertNotNil(lm.bigramLogProb(prev: "thank", word: "you"))
        let thank = try XCTUnwrap(lm.wordID("thank")), you = try XCTUnwrap(lm.wordID("you"))
        // Kneser-Ney: the stored bigram is a backoff (continuation) distribution; the full model is what counts.
        let youAfterThank = lm.contextLogProb(prev2ID: nil, prev1ID: thank, atSentenceStart: true, wordID: you)
        XCTAssertGreaterThan(youAfterThank, -1.0, "P(you | <s> thank) is high")
        let probe = lm.ngramContext(prev2: lm.wordID("can"), prev1: lm.wordID("you"), startsSentence: true)
        XCTAssertGreaterThan(lm.logProb(try XCTUnwrap(lm.wordID("please")), context: probe),
                             lm.logProb(try XCTUnwrap(lm.wordID("the")), context: probe), "4-gram context <s> can you")
        XCTAssertEqual(lm.nextWords(after: "thank", limit: 3).first, "you")
        XCTAssertEqual(lm.nextWords(after: "going", limit: 1), ["to"])
        XCTAssertFalse(lm.nextWords(after: nil, limit: 3).isEmpty, "sentence-start predictions")
        let i = try XCTUnwrap(lm.wordID("i")), want = try XCTUnwrap(lm.wordID("want")), to = try XCTUnwrap(lm.wordID("to"))
        XCTAssertNotNil(lm.trigramLogProb(prev2ID: i, prev1ID: want, wordID: to))
    }

    func testSwipeIndexByFirstAndLastLetterSortedByLength() {
        let ids = lm.candidates(first: "t", last: "e", lengthRange: 3...5)
        let words = ids.map { lm.key(of: $0) }
        XCTAssertTrue(words.contains("the"))
        XCTAssertTrue(words.contains("there"))
        let lengths = words.map { $0.replacingOccurrences(of: "'", with: "").count }
        XCTAssertEqual(lengths, lengths.sorted())
        XCTAssertTrue(lengths.allSatisfy { (3...5).contains($0) })
        XCTAssertTrue(words.allSatisfy { $0.first == "t" && $0.last == "e" })
    }

    func testOffensiveWordsAreKnownButNeverSuggested() throws {
        // Flagged words still count as words (never "corrected away")...
        let flagged = (0..<lm.vocabularySize).first { lm.isOffensive(id: $0) }
        let id = try XCTUnwrap(flagged)
        XCTAssertTrue(lm.contains(lm.key(of: id)))
        // ...but are never completions, predictions or swipe candidates.
        let word = lm.key(of: id)
        XCTAssertFalse(lm.completions(prefix: String(word.prefix(2)), limit: 500).contains { lm.isOffensive(id: $0.id) })
        if let f = word.first, let l = word.last, f.isLetter, l.isLetter {
            XCTAssertFalse(lm.candidates(first: f, last: l, lengthRange: 1...30).contains(id))
        }
    }

    /// Mapping the model must not add dirty memory: its pages are clean and file-backed.
    func testModelIsMemoryMappedNotHeapResident() throws {
        let url = try XCTUnwrap(Bundle(for: LanguageModel.self).url(forResource: "en_US", withExtension: "kbdict"))
        let before = Self.physFootprint()
        let model = try XCTUnwrap(LanguageModel(url: url))
        // Touch every word, frequency and bigram row once.
        var checksum: Float = 0
        for id in 0..<model.vocabularySize {
            checksum += model.logFrequency(id: id)
            _ = model.nextWordIDs(prev2ID: nil, prev1ID: id, limit: 1)
        }
        let after = Self.physFootprint()
        let deltaMB = Double(Int64(after) - Int64(before)) / 1_048_576
        print(String(format: "MEMORY model file %.2f MB, phys_footprint delta after full scan %.2f MB (total %.1f MB)",
                     Double(model.byteCount) / 1_048_576, deltaMB, Double(after) / 1_048_576))
        XCTAssertLessThan(checksum, 0)
        XCTAssertLessThan(deltaMB, 2.0, "Mapped model pages must not count as dirty memory")
    }

    func testDecoderLatency() throws {
        let decoder = AutocorrectDecoder(lm: lm)
        let words = ["hsve", "thibk", "somethimg", "beautful", "probabky", "intresting", "wrok", "tge", "abour", "goibg"]
        let ctx = AutocorrectDecoder.Context(prev2: nil, prev1: "i", startsSentence: true)
        _ = decoder.analyze(typed: "warm", taps: nil, context: ctx)
        let start = CACurrentMediaTime()
        var n = 0
        for _ in 0..<5 {
            for w in words {
                _ = decoder.analyze(typed: w, taps: nil, context: ctx)
                n += 1
            }
        }
        let avg = (CACurrentMediaTime() - start) * 1000 / Double(n)
        print(String(format: "TIMING decoder analyze avg %.3f ms per word", avg))
        XCTAssertLessThan(avg, 5.0)
    }

    private static func physFootprint() -> UInt64 {
        var info = task_vm_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<natural_t>.size)
        let kr = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count)
            }
        }
        return kr == KERN_SUCCESS ? info.phys_footprint : 0
    }
}

/// Return after a correction reaches the host one main-loop turn after the word. iOS gives the host everything a
/// keyboard inserts in one turn as a single change, and hosts that send on return only act on a lone "\n".
@MainActor
final class CorrectedReturnTests: XCTestCase {
    private var doc: MockDocument!
    private var vm: KeyboardViewModel!
    /// What the keyboard inserted, one entry per `insertText`.
    private var inserts: [String] = []
    /// A field that acts on return and keeps its text (Go, a live search, a plain form field): no line break goes in,
    /// and the keyboard isn't told.
    private var hostSwallowsReturn = false
    /// What the proxy claims the text is, when it only follows the keyboard's own edits and is never set right (so it
    /// keeps a line break the field never added). Nil: it shows the field's text.
    private var proxyClaim: String?
    /// Work waiting for the next turn; `runTurn` runs it.
    private var waiting: [() -> Void] = []

    override func setUp() async throws {
        try await super.setUp()
        AppGroupConfig.clearLearnedWords()
        AppGroupConfig.autocorrectEnabled = true
        AppGroupConfig.autoCapitalizationEnabled = true
        start()
    }

    override func tearDown() async throws {
        AppGroupConfig.clearLearnedWords()
        vm = nil; doc = nil; waiting = []
        try await super.tearDown()
    }

    /// A fresh field and keyboard (an undone correction leaves its word alone for the rest of a session).
    private func start(returnKey: UIReturnKeyType = .default, autocorrection: UITextAutocorrectionType = .default,
                       autocapitalization: UITextAutocapitalizationType = .none) {
        doc = MockDocument()
        vm = KeyboardViewModel()
        connect()
        vm.refreshState(hasFullAccess: false, needsInputModeSwitchKey: false,
                        traits: FieldTraits(returnKeyType: returnKey, autocorrectionType: autocorrection,
                                            autocapitalizationType: autocapitalization))
        inserts = []
        waiting = []
    }

    private func connect() {
        vm.usePersonalLanguage(PersonalLanguage(defaults: nil)) // nothing these tests undo is learned for real
        vm.nextTurn = { [weak self] in self?.waiting.append($0) }
        vm.insertTextHandler = { [weak self] text in
            guard let self else { return }
            self.inserts.append(text)
            self.proxyClaim?.append(text)
            if text == "\n", self.hostSwallowsReturn { return }
            self.doc.insert(text)
        }
        vm.deleteBackwardHandler = { [weak self] in
            self?.doc.deleteBackward()
            if self?.proxyClaim?.isEmpty == false { self?.proxyClaim?.removeLast() }
        }
        vm.adjustTextPositionHandler = { [weak self] in self?.doc.adjustCursor(by: $0) }
        vm.documentContextBeforeInputProvider = { [weak self] in self?.proxyClaim ?? self?.doc.before }
        vm.documentContextAfterInputProvider = { [weak self] in self?.doc.after }
        vm.hasTextProvider = { [weak self] in !(self?.doc.fullText.isEmpty ?? true) }
    }

    private func type(_ text: String) {
        for ch in text { ch == " " ? vm.handleSpaceTap() : vm.handleCharacterTap(String(ch)) }
    }

    private func typeThenReturn(_ text: String) {
        type(text)
        inserts = []
        vm.handleReturnTap()
    }

    private func pressBackspace() {
        vm.beginDeletePress()
        vm.endDeletePress()
    }

    private func offersUndo() -> Bool {
        vm.refreshSuggestionsImmediate()
        return vm.suggestions.contains { $0.kind == .revert }
    }

    private func runTurn() {
        let work = waiting
        waiting = []
        work.forEach { $0() }
    }

    func testReturnWaitsOneTurnAfterTheCorrection() {
        for key in [UIReturnKeyType.default, .send, .go, .search, .done] {
            start(returnKey: key)
            typeThenReturn("good morfing")
            XCTAssertEqual(inserts, ["morning"], "return type \(key.rawValue)")
            runTurn()
            XCTAssertEqual(inserts, ["morning", "\n"], "return type \(key.rawValue)")
            vm.flushPendingReturn()
            XCTAssertEqual(doc.before, "good morning\n", "never sent twice")
        }
    }

    /// A web page (autocorrection is always set there) would handle the return before the word.
    func testReturnStaysWithTheWordInAWebField() {
        for key in [UIReturnKeyType.default, .send, .go] {
            start(returnKey: key, autocorrection: .yes)
            typeThenReturn("good morfing")
            XCTAssertEqual(inserts, ["morning\n"], "return type \(key.rawValue)")
            XCTAssertTrue(waiting.isEmpty)
            pressBackspace()
            XCTAssertEqual(doc.before, "good morfing", "backspace undoes it")
        }
    }

    func testReturnWaitsAfterAJointFixToo() {
        typeThenReturn("th e")
        XCTAssertEqual(inserts, ["the"])
        runTurn()
        XCTAssertEqual(inserts, ["the", "\n"])
        XCTAssertEqual(doc.before, "the\n")
    }

    /// With the real main loop: not in the turn of the key press, and there right after it.
    func testReturnGoesInOnTheNextMainLoopTurn() async {
        vm.nextTurn = { DispatchQueue.main.async(execute: $0) }
        typeThenReturn("good morfing")
        XCTAssertEqual(inserts, ["morning"])
        await withCheckedContinuation { done in DispatchQueue.main.async { done.resume() } }
        XCTAssertEqual(inserts, ["morning", "\n"])
    }

    func testOnlyReturnAfterACorrectionWaits() {
        typeThenReturn("good morning")
        XCTAssertEqual(inserts, ["\n"], "nothing corrected: at once")
        XCTAssertTrue(waiting.isEmpty)

        start()
        type("good morfing")
        inserts = []
        vm.handleSpaceTap()
        XCTAssertEqual(inserts, ["morning "], "space stays in one piece with the word")

        start()
        type("good morfing")
        inserts = []
        vm.handleCharacterTap(".")
        XCTAssertEqual(inserts, ["morning."])
        XCTAssertTrue(waiting.isEmpty)
    }

    // MARK: Whatever comes next, the return goes first, once

    func testALaterKeyComesAfterTheReturn() {
        typeThenReturn("good morfing")
        type("h")
        XCTAssertEqual(inserts, ["morning", "\n", "h"])
        runTurn()
        XCTAssertEqual(doc.before, "good morning\nh")

        start()
        typeThenReturn("good morfing")
        vm.handleReturnTap()
        runTurn()
        XCTAssertEqual(doc.before, "good morning\n\n")
    }

    /// A correction followed by a return of its own can't be undone: backspace takes only the line break, and the bar
    /// doesn't offer the original at the end of the word (not even from an earlier fix to the same word).
    func testBackspaceAfterTheReturnDeletesOnlyTheLineBreak() {
        for (typed, fixed) in [("good morfing", "good morning"), ("good morfing good morfing", "good morning good morning")] {
            for turnFirst in [true, false] {
                let name = "\(typed), turnFirst \(turnFirst)"
                start()
                typeThenReturn(typed)
                if turnFirst { runTurn() }
                XCTAssertFalse(offersUndo(), name)
                pressBackspace()
                runTurn()
                XCTAssertEqual(doc.before, fixed, name)
                XCTAssertFalse(offersUndo(), name)
            }
        }
    }

    /// The field took the return and kept its text without a line break: undoing "morning\n" there left "goodmorfing".
    /// Also when the proxy goes on claiming the line break, so that after one backspace it shows "good morning" where
    /// the field has "good mornin".
    func testBackspaceDeletesOneCharacterWhereTheFieldKeepsItsTextOnReturn() {
        hostSwallowsReturn = true
        defer { hostSwallowsReturn = false; proxyClaim = nil }
        for key in [UIReturnKeyType.default, .go, .search, .done, .send] {
            for (typed, fixed) in [("good morfing", "good morning"), ("th e", "the"), ("I wnet ot", "I went to")] {
                for (turnFirst, proxyIsWrong) in [(true, false), (false, false), (true, true), (false, true)] {
                    let name = "\(typed), return type \(key.rawValue), turnFirst \(turnFirst), proxyIsWrong \(proxyIsWrong)"
                    proxyClaim = proxyIsWrong ? "" : nil
                    start(returnKey: key)
                    typeThenReturn(typed)
                    if turnFirst { runTurn() }
                    XCTAssertEqual(doc.before, fixed, name)
                    XCTAssertFalse(offersUndo(), name)
                    pressBackspace()
                    runTurn()
                    XCTAssertEqual(doc.before, String(fixed.dropLast()), name)
                    if proxyIsWrong { XCTAssertEqual(proxyClaim, fixed, name) }
                    XCTAssertFalse(offersUndo(), name)
                }
            }
        }
    }

    /// The same at an earlier corrected word: with the proxy one character ahead, "good the" is really "good th".
    func testNoUndoOfAnEarlierWordAfterTheReturn() {
        hostSwallowsReturn = true
        proxyClaim = ""
        defer { hostSwallowsReturn = false; proxyClaim = nil }
        start()
        typeThenReturn("good teh morfing")
        runTurn()
        let sent = doc.before
        XCTAssertTrue(sent.hasPrefix("good the ") && sent != "good the morfing", "both words are corrected: \(sent)")
        for _ in 0..<(sent.count - "good th".count) { pressBackspace() }
        XCTAssertEqual(doc.before, "good th")
        XCTAssertEqual(proxyClaim, "good the")
        XCTAssertFalse(offersUndo())
    }

    func testASwipedWordComesAfterTheReturn() {
        typeThenReturn("good morfing")
        vm.commitSwipe(words: ["hello"])
        runTurn()
        XCTAssertEqual(doc.before, "good morning\nhello", "on the new line, so without a space before it")
    }

    func testASuggestionTapComesAfterTheReturn() {
        typeThenReturn("good morfing")
        vm.applySuggestion(TextSuggestion(text: "hello", kind: .prediction))
        runTurn()
        XCTAssertEqual(doc.before, "good morning\nhello ")
    }

    func testAnotherKeyboardComesAfterTheReturn() {
        var textAtSwitch: String?
        vm.nextKeyboardHandler = { [weak self] in textAtSwitch = self?.doc.before }
        typeThenReturn("good morfing")
        vm.handleGlobeTap()
        XCTAssertEqual(textAtSwitch, "good morning\n")
        runTurn()
        XCTAssertEqual(doc.before, "good morning\n")
    }

    func testDictationComesAfterTheReturn() {
        typeThenReturn("good morfing")
        vm.startDictation()
        XCTAssertEqual(doc.before, "good morning\n")
        vm.cancelDictation()
        runTurn()
        XCTAssertEqual(doc.before, "good morning\n")
    }

    func testTheKeyboardGoingAwaySendsTheReturnFirst() {
        let controller = KeyboardViewController(nibName: nil, bundle: nil)
        controller.loadViewIfNeeded()
        vm = controller.viewModelForTesting
        connect()
        vm.refreshState(hasFullAccess: false, needsInputModeSwitchKey: false,
                        traits: FieldTraits(autocapitalizationType: .none))
        typeThenReturn("good morfing")
        XCTAssertEqual(doc.before, "good morning")
        controller.viewWillDisappear(false)
        XCTAssertEqual(doc.before, "good morning\n")
        runTurn()
        XCTAssertEqual(doc.before, "good morning\n")
    }

    // MARK: Never into another field

    func testReturnIsDroppedInAnotherField() {
        var field = UUID()
        vm.voice.documentIdentifier = { field }
        typeThenReturn("good morfing")
        field = UUID()
        doc.reset(before: "another field")
        runTurn()
        XCTAssertEqual(doc.before, "another field")
        type(" h")
        XCTAssertEqual(doc.before, "another field h", "and it never comes later")
    }

    func testReturnIsDroppedWhenTheTextChangedUnderIt() {
        typeThenReturn("good morfing")
        doc.reset(before: "")
        runTurn()
        XCTAssertEqual(doc.before, "", "the host emptied the field")

        start()
        typeThenReturn("good morfing")
        doc.reset(before: "something else")
        vm.handleTextDidChange(traits: FieldTraits(autocapitalizationType: .none))
        runTurn()
        XCTAssertEqual(doc.before, "something else")
    }

    func testReturnIsKeptWhenTheHostOnlyRestyledTheTextBeforeTheWord() {
        typeThenReturn("good morfing")
        doc.reset(before: "Good, morning")
        runTurn()
        XCTAssertEqual(doc.before, "Good, morning\n")
    }

    // MARK: The keyboard itself doesn't wait

    func testShiftIsUpForTheNewLineAtOnce() {
        start(autocapitalization: .sentences)
        type("Good morfing")
        XCTAssertEqual(vm.shiftState, .lowercase)
        vm.handleReturnTap()
        XCTAssertEqual(doc.before, "Good morning")
        XCTAssertEqual(vm.shiftState, .shifted, "before the return reaches the host")
        runTurn()
        XCTAssertEqual(vm.shiftState, .shifted)
    }
}
