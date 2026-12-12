import XCTest
import UIKit

/// ✨ Fix for grammar slips with no spelling error ("i has went to the store"): the precheck's grammar rules
/// (`ProofreadPrecheck.grammarSlipCount`), the "Fix it" lesson's own sentence, and the offer surviving a space typed
/// after the period.
final class ProofreadGrammarTests: XCTestCase {
    private func issues(_ sentence: String) -> Int {
        ProofreadPrecheck.issueCount(in: sentence, spellCheck: { _ in [] }, isKnownWord: { _ in false })
    }

    func testGrammarSlipsWithNoSpellingErrorAreFlagged() {
        let slips = [
            // Subject–verb agreement.
            "i has a new phone.", "I has a new phone.", "he have a car now.", "she have two cats.",
            "they has a big house.", "we has to leave soon.", "it have to be today.", "i is so tired today.",
            "you is my best friend.", "they was at the park.", "we was late again.", "he don't know yet.",
            "she don't care at all.", "you was right about that.", "they is coming over later.",
            "i wants to go home.", "and you has the keys.", "she want a new job.", "he go to school there.",
            // Wrong past forms after have / has / had.
            "she has went home already.", "we have went there before.", "they had went to bed.",
            "he has came back early.", "I have saw that movie.", "she has did her homework.",
            "we have ate dinner already.", "I've went there twice.", "they hadn't came home yet.",
            "you have already went too far.", "the kids have ran outside.", "I should have went earlier.",
            // "seen" without have.
            "i seen him at the store.", "we seen that one already.",
            // Old slips still count.
            "you could of told me.",
        ]
        for sentence in slips {
            XCTAssertGreaterThan(issues(sentence), 0, "\(sentence) should get ✨ Fix")
        }
    }

    func testCorrectSentencesScoreZero() {
        let correct = [
            "I have gone home.", "He doesn't like it.", "They were late again.", "She has a dog.",
            "We had eaten already.", "He has gone to work.", "I was there yesterday.", "You were right.",
            "It has been ages.", "They have seen it twice.", "Have you seen my keys?", "We've done it before.",
            // A helper verb before the subject keeps the plain verb right.
            "Does he have a car?", "Did she go home early?", "What would she have done?", "Can it have two colors?",
            "Where'd he go after lunch?", "Why doesn't she want to come?", "Let it have some room.",
            "Would they like some tea?", "Are we done yet?", "Is she done with it?",
            // "you" and "it" as objects, and pairs across punctuation.
            "The gift I gave you is lovely.", "The guy who called you was rude.", "Let's get it, have fun.",
            "I told you, is that okay?", "Get it done today.",
            // "had" ending a relative clause.
            "Everything I had went to rent.", "The money that we had went fast.",
            // Lowercase i alone is fine (the Casual style is all lower case).
            "i went to the store yesterday.", "i think we should go, i'll bring snacks",
            "i have a question about it.", "he said i was right.",
            // Subjunctive and fillers.
            "If he were here he'd know.", "she like totally forgot about it.", "He need not worry about it.",
        ]
        for sentence in correct {
            XCTAssertEqual(issues(sentence), 0, "\(sentence) has no slip")
        }
    }

    func testTheFixItLessonSentenceTripsThePrecheck() {
        // With the real spell checker, as the keyboard runs it: "i has went" has no misspelling, only grammar slips.
        let checker = UITextChecker()
        let language = UITextChecker.availableLanguages.first { $0.hasPrefix("en") } ?? "en_US"
        let count = ProofreadPrecheck.issueCount(in: "i has went to the store yesterday.", spellCheck: {
            ProofreadPrecheck.misspelledWords($0, checker: checker, language: language)
        }, isKnownWord: { _ in false })
        XCTAssertGreaterThanOrEqual(count, 2, "\"i has\" and \"has went\"")
    }

    func testEveryFixLessonDemoTripsThePrecheck() {
        var checked = 0
        for lesson in LessonCatalog.all {
            guard case .chip(let label, let before, _) = lesson.demo, label.contains("Fix") else { continue }
            checked += 1
            XCTAssertGreaterThan(issues(before), 0, "\(lesson.id): the demo's \"\(before)\" must get ✨ Fix")
            // What the user has after typing the period the lesson asks for.
            let typed = lesson.starterText + "."
            XCTAssertGreaterThan(issues(typed), 0, "\(lesson.id): \"\(typed)\" must get ✨ Fix")
        }
        XCTAssertGreaterThan(checked, 0, "the Fix it lesson has a ✨ Fix demo")
    }

    func testOfferSurvivesSpacesAfterThePeriodButNotTheNextWord() throws {
        let target = try XCTUnwrap(SentenceFinder.endedSentence(in: "i has went to the store yesterday."))
        let offer = ProofreadOffer(target: target, issues: 2)
        XCTAssertTrue(offer.matches(contextBefore: "i has went to the store yesterday."))
        let spaced = try XCTUnwrap(offer.updated(contextBefore: "i has went to the store yesterday. "))
        XCTAssertEqual(spaced.target.trailing, " ", "the replacement keeps the space")
        XCTAssertEqual(spaced.target.text, "i has went to the store yesterday.")
        XCTAssertNotNil(offer.updated(contextBefore: "i has went to the store yesterday.\n"))
        XCTAssertNil(offer.updated(contextBefore: "i has went to the store yesterday. Then"), "the next word hides it")
        XCTAssertNil(offer.updated(contextBefore: "i has went to the store yesterday"), "the period deleted")
        XCTAssertNil(offer.updated(contextBefore: "i has went to the store yesterday. It was fun."))
    }
}

/// The lesson's sentence on the view model: the chip shows after the period and stays when a space follows.
@MainActor
final class ProofreadLessonViewModelTests: XCTestCase {
    private var text = ""
    private var vm: KeyboardViewModel!

    override func setUp() async throws {
        try await super.setUp()
        text = ""
        AppGroupConfig.proofreadEnabled = true
        // Stands in for Apple Intelligence (Debug hook), so the chip can show in the simulator.
        AppGroupConfig.defaults.set("{fix}", forKey: WritingToolsEngine.debugFakeResultKey)
        vm = KeyboardViewModel()
        vm.insertTextHandler = { [unowned self] in self.text.append($0) }
        vm.deleteBackwardHandler = { [unowned self] in if !self.text.isEmpty { self.text.removeLast() } }
        vm.documentContextBeforeInputProvider = { [unowned self] in self.text }
        vm.documentContextAfterInputProvider = { "" }
        vm.hasTextProvider = { [unowned self] in !self.text.isEmpty }
        vm.refreshState(hasFullAccess: true, needsInputModeSwitchKey: true, traits: FieldTraits())
    }

    override func tearDown() async throws {
        AppGroupConfig.defaults.removeObject(forKey: WritingToolsEngine.debugFakeResultKey)
        vm = nil
        try await super.tearDown()
    }

    private var fixChip: TextSuggestion? {
        vm.suggestions.first { if case .chip(.proofread) = $0.kind { return true } else { return false } }
    }

    private func waitFor(_ what: String, timeout: TimeInterval = 4, _ condition: () -> Bool) async {
        let deadline = Date().addingTimeInterval(timeout)
        while !condition(), Date() < deadline { try? await Task.sleep(nanoseconds: 30_000_000) }
        XCTAssertTrue(condition(), what)
    }

    func testLessonSentenceGetsTheChipAfterThePeriodAndKeepsItAfterASpace() async throws {
        text = "i has went to the store yesterday."
        vm.refreshSuggestionsImmediate()
        await waitFor("✨ Fix after the lesson's sentence") { fixChip != nil }
        XCTAssertEqual(vm.suggestions.first.map { KeyboardView.isFixChip($0) }, true, "in the first slot")

        text += " "
        vm.refreshSuggestionsImmediate()
        XCTAssertNotNil(fixChip, "a space after the period keeps ✨ Fix")

        vm.applySuggestion(try XCTUnwrap(fixChip))
        await waitFor("the sentence is replaced, the space kept") { text == "I has went to the store yesterday. " }
    }

    func testASpaceTypedDuringTheCheckStillGetsTheChip() async throws {
        text = "i has went to the store yesterday."
        vm.refreshSuggestionsImmediate()
        text += " " // within the check's short pause
        vm.refreshSuggestionsImmediate()
        await waitFor("✨ Fix after the space too") { fixChip != nil }
    }
}
