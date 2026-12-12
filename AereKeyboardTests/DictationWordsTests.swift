import UIKit
import XCTest

// My Words (A4), Learn from my fixes (A5), dictation history and Paste Last (A6).

// MARK: - Replacement matching

final class DictationReplacementTests: XCTestCase {
    private func fix(_ heard: String, _ meant: String) -> DictationCorrection { DictationCorrection(heard: heard, meant: meant) }

    func testReplacementKeepsMeantCapitalsAndFollowsTheOriginalOtherwise() {
        XCTAssertEqual(DictationCorrections.apply([fix("aere", "Aere")], to: "i use aere daily"), "i use Aere daily")
        XCTAssertEqual(DictationCorrections.apply([fix("pm", "PM")], to: "see you at 5 pm"), "see you at 5 PM")
        // A lowercase output at a sentence start still starts the sentence.
        XCTAssertEqual(DictationCorrections.apply([fix("gonna", "going to")], to: "Gonna be late"), "Going to be late")
        // Shouted input stays shouted.
        XCTAssertEqual(DictationCorrections.apply([fix("asap", "soon")], to: "come ASAP"), "come SOON")
    }

    func testReplacementIsCaseInsensitiveOnTheHeardSide() {
        XCTAssertEqual(DictationCorrections.apply([fix("Aere", "Aere")], to: "AERE and aere"), "AERE and Aere")
        XCTAssertEqual(DictationCorrections.apply([fix("air ear", "Aere")], to: "I love Air Ear a lot"), "I love Aere a lot")
    }

    func testPossessiveIsKept() {
        XCTAssertEqual(DictationCorrections.apply([fix("aere", "Aere")], to: "aere's keyboard"), "Aere's keyboard")
        XCTAssertEqual(DictationCorrections.apply([fix("aere", "Aere")], to: "aere’s keyboard"), "Aere’s keyboard")
    }

    func testWholeWordsOnly() {
        let fixes = [fix("air", "Aere")]
        XCTAssertEqual(DictationCorrections.apply(fixes, to: "airplane and chair"), "airplane and chair")
        XCTAssertEqual(DictationCorrections.apply(fixes, to: "hot-air balloon"), "hot-air balloon", "Never inside a hyphenated word")
        XCTAssertEqual(DictationCorrections.apply(fixes, to: "air.com"), "air.com", "Never inside a dotted token")
        XCTAssertEqual(DictationCorrections.apply(fixes, to: "fresh air."), "fresh Aere.", "A sentence-ending period is fine")
        XCTAssertEqual(DictationCorrections.apply(fixes, to: "air, please"), "Aere, please")
    }

    func testPhrasesMustBeJoinedBySpaces() {
        XCTAssertEqual(DictationCorrections.apply([fix("new york", "New York")], to: "new, york"), "new, york")
        XCTAssertEqual(DictationCorrections.apply([fix("new york", "New York")], to: "in new  york"), "in New York")
    }

    func testFirstRuleForTheSameHeardWordsWins() {
        XCTAssertEqual(DictationCorrections.apply([fix("air", "Aere"), fix("air", "Air")], to: "air"), "Aere")
    }

    func testVocabularySpellingAcrossCaseSpacesAndHyphens() {
        XCTAssertEqual(VocabularySpelling.apply(["TestFlight"], to: "upload to testflight"), "upload to TestFlight")
        XCTAssertEqual(VocabularySpelling.apply(["TestFlight"], to: "upload to test flight"), "upload to TestFlight",
                       "A compound term matches its words said apart")
        XCTAssertEqual(VocabularySpelling.apply(["TestFlight"], to: "test-flight's build"), "TestFlight's build")
        XCTAssertEqual(VocabularySpelling.apply(["iPhone 17"], to: "my iphone 17 broke"), "my iPhone 17 broke")
        XCTAssertEqual(VocabularySpelling.apply(["Shell"], to: "she'll come"), "she'll come", "Contractions never match")
        XCTAssertEqual(VocabularySpelling.apply(["Aere"], to: "Aere aere AERE"), "Aere Aere Aere")
    }

    func testVocabularySpellingDoesNotGlueOrdinaryWords() {
        XCTAssertEqual(VocabularySpelling.apply(["Sunday"], to: "sun day"), "sun day", "Only compound terms glue")
    }

    func testSoundAlikeSpellsNamesTheWayTheUserDoes() {
        XCTAssertEqual(SoundAlikeSpelling.apply(["Stacey"], to: "I met Stacy today", language: "en"), "I met Stacey today")
        XCTAssertEqual(SoundAlikeSpelling.apply(["Katherine"], to: "Catherine said hi", language: "en"), "Katherine said hi")
        XCTAssertEqual(SoundAlikeSpelling.apply(["Stacey"], to: "I met stacy today", language: "en"), "I met stacy today",
                       "Only a word speech capitalized is a name")
        XCTAssertEqual(SoundAlikeSpelling.apply(["Stacey"], to: "I met Stacy", language: "fr"), "I met Stacy", "English only")
        XCTAssertEqual(SoundAlikeSpelling.apply(["Stacey"], to: "Stacy's phone", language: "en"), "Stacey's phone")
    }

    func testVocabularyPipelineOrder() {
        var vocabulary = DictationVocabulary()
        vocabulary.terms = [VocabularyTerm(written: "Aere", soundsLike: ["air", "arey"]), VocabularyTerm(written: "Stacey")]
        vocabulary.replacements = [WordReplacement(heard: "arey", write: "AREY")]
        vocabulary.learned = [LearnedDictationFix(heard: "air", meant: "Air", count: 2, lastAt: 0)]
        vocabulary.language = "en"
        // Your replacement beats your sounds-like; your sounds-like beats a learned fix.
        XCTAssertEqual(vocabulary.apply(to: "I love air and arey, ask Stacy"), "I love Aere and AREY, ask Stacey")
    }

    func testApplyReportingSaysWhatChangedTheText() {
        var vocabulary = DictationVocabulary()
        vocabulary.terms = [VocabularyTerm(written: "Aere")]
        vocabulary.learned = [LearnedDictationFix(heard: "hex", meant: "Hex", count: 2, lastAt: 0)]
        XCTAssertTrue(vocabulary.applyReporting(to: "aere").usedMyWords)
        XCTAssertFalse(vocabulary.applyReporting(to: "aere").usedLearned)
        XCTAssertTrue(vocabulary.applyReporting(to: "hex").usedLearned)
        XCTAssertFalse(vocabulary.applyReporting(to: "hex").usedMyWords)
        XCTAssertEqual(vocabulary.applyReporting(to: "plain words").text, "plain words")
    }

    func testFinalSpellingRestoresCaseAfterCleanupAndIsIdempotent() {
        var vocabulary = DictationVocabulary()
        vocabulary.terms = [VocabularyTerm(written: "Aere")]
        vocabulary.replacements = [WordReplacement(heard: "pm", write: "PM"), WordReplacement(heard: "sam", write: "Sam Smith")]
        let cased = vocabulary.finalSpelling("i use aere at 5 pm, ask sam smith")
        XCTAssertEqual(cased, "i use Aere at 5 PM, ask Sam Smith")
        XCTAssertEqual(vocabulary.finalSpelling(cased), cased)
        XCTAssertEqual(DictationVocabulary().finalSpelling("aere"), "aere", "Nothing to do without words")
    }

    func testHintsPutYourWordsFirstWithoutDuplicatesAndAtMostAHundred() {
        var vocabulary = DictationVocabulary()
        vocabulary.terms = [VocabularyTerm(written: "Aere"), VocabularyTerm(written: "TestFlight")]
        vocabulary.learned = [LearnedDictationFix(heard: "hex", meant: "Hex", count: 2, lastAt: 0)]
        vocabulary.replacements = [WordReplacement(heard: "my mail", write: "me@example.com"),
                                   WordReplacement(heard: "pm", write: "PM")]
        let hints = vocabulary.hints(appendingLexicon: ["aere", "Sanskar"] + (0..<200).map { "Name\($0)" })
        XCTAssertEqual(Array(hints.prefix(5)), ["Aere", "TestFlight", "Hex", "PM", "Sanskar"])
        XCTAssertEqual(hints.count, 100)
        XCTAssertFalse(hints.contains("me@example.com"), "An email is no recognition hint")
    }

    func testLexiconHintsDropContactNamesWhenAsked() {
        let entries: [(input: String, text: String)] = [("Sanskar", "Sanskar"), ("omw", "On my way!"), ("Al", "Al")]
        XCTAssertEqual(DictationVocabulary.lexiconHints(entries, includeContacts: true), ["Sanskar", "On my way!"])
        XCTAssertEqual(DictationVocabulary.lexiconHints(entries, includeContacts: false), ["On my way!"])
    }

    func testKnownWordsForAutocorrect() {
        var vocabulary = DictationVocabulary()
        vocabulary.terms = [VocabularyTerm(written: "Aere"), VocabularyTerm(written: "Plan B")]
        vocabulary.learned = [LearnedDictationFix(heard: "hex", meant: "Hexx", count: 2, lastAt: 0)]
        XCTAssertEqual(vocabulary.knownWords, ["aere", "plan", "hexx"])
    }
}

// MARK: - Words file and rules

final class MyWordsFileTests: XCTestCase {
    func testRoundTrip() {
        let terms = [VocabularyTerm(written: "Aere", soundsLike: ["air", "arey"]), VocabularyTerm(written: "Sanskar")]
        let replacements = [WordReplacement(heard: "pm", write: "PM")]
        let text = MyWordsFile.export(terms: terms, replacements: replacements)
        let parsed = MyWordsFile.parse(text)
        XCTAssertEqual(parsed.terms, terms)
        XCTAssertEqual(parsed.replacements, replacements)
        XCTAssertEqual(parsed.skipped, 0)
    }

    func testParseAcceptsArrowsNotesAndSkipsBadLines() {
        let parsed = MyWordsFile.parse("""
        # notes
          Aere (sounds like air)
        a → b
        x
        heard -> heard
        \(String(repeating: "z", count: 300))

        """)
        XCTAssertEqual(parsed.terms, [VocabularyTerm(written: "Aere", soundsLike: ["air"])])
        XCTAssertEqual(parsed.replacements, [WordReplacement(heard: "a", write: "b")])
        XCTAssertEqual(parsed.skipped, 3, "A one-letter word, a replacement to itself and a 300-character line")
    }

    func testMergeKeepsExistingEntries() {
        let parsed = MyWordsFile.Parsed(terms: [VocabularyTerm(written: "aere"), VocabularyTerm(written: "Hex")],
                                        replacements: [WordReplacement(heard: "PM", write: "p.m.")])
        let merged = MyWordsFile.merge(parsed, intoTerms: [VocabularyTerm(written: "Aere")],
                                       replacements: [WordReplacement(heard: "pm", write: "PM")])
        XCTAssertEqual(merged.terms.map(\.written), ["Aere", "Hex"])
        XCTAssertEqual(merged.replacements, [WordReplacement(heard: "pm", write: "PM")])
        XCTAssertEqual(merged.added, 1)
    }

    func testRules() {
        XCTAssertNil(MyWordsRules.cleanTerm(written: " a "))
        XCTAssertEqual(MyWordsRules.cleanTerm(written: " Aere ", soundsLike: ["air", " AIR ", "", "aere"])?.soundsLike, ["air"],
                       "Duplicates and the word itself are dropped")
        XCTAssertNil(MyWordsRules.cleanReplacement(heard: "same", write: "same"))
        XCTAssertNil(MyWordsRules.cleanReplacement(heard: "...", write: "x"))
        XCTAssertEqual(MyWordsRules.cleanReplacement(heard: " my mail ", write: " me@x.com "),
                       WordReplacement(heard: "my mail", write: "me@x.com"))
    }
}

// MARK: - Learning inference

@MainActor
final class DictationEditLearningTests: XCTestCase {
    private func span(_ text: String) -> DictationSpan { DictationSpan(text: text, startIsCertain: true, endIsCertain: true) }

    func testClassifierFindsAWordSubstitution() throws {
        let result = try XCTUnwrap(DictationEditClassifier.classify(heard: "I love air keyboard", inserted: "I love air keyboard",
                                                                    final: span("I love Aere keyboard")))
        XCTAssertEqual(result.outcome, .edited)
        XCTAssertEqual(result.pairs.map(\.kind), [.substituted])
        XCTAssertEqual(result.pairs.first?.heard, "air")
        XCTAssertEqual(result.pairs.first?.meant, "Aere")
    }

    func testClassifierOutcomes() {
        XCTAssertEqual(DictationEditClassifier.classify(heard: nil, inserted: "see you soon", final: span("see you soon"))?.outcome, .kept)
        XCTAssertEqual(DictationEditClassifier.classify(heard: nil, inserted: "see you soon", final: span(""))?.outcome, .deleted)
        XCTAssertEqual(DictationEditClassifier.classify(heard: nil, inserted: "see you soon",
                                                        final: span("totally different words here"))?.outcome, .rewritten)
        XCTAssertFalse(DictationEditClassifier.isPlausibleFix("air", "elephant"), "A different word is new writing, not a fix")
        XCTAssertTrue(DictationEditClassifier.isPlausibleFix("air", "Aere"))
    }

    func testWordsTypedAfterTheDictationAreNotFixes() throws {
        let result = try XCTUnwrap(DictationEditClassifier.classify(heard: nil, inserted: "see you soon",
                                                                    final: span("see you soon and thanks")))
        XCTAssertTrue(result.pairs.allSatisfy { $0.kind != .substituted })
    }

    func testSpanLocatorFindsTheDictationBetweenItsAnchors() throws {
        let insertion = DictationInsertion(inserted: " I love air", before: "Hello there.", after: " Bye.")
        let found = try XCTUnwrap(DictationSpanLocator.locate(insertion, before: "Hello there. I love Aere", after: " Bye."))
        XCTAssertEqual(found.text, " I love Aere")
        XCTAssertNil(DictationSpanLocator.locate(insertion, before: "Something else", after: "entirely"),
                     "Another field: the anchors are gone")
    }

    func testTrackerReportsAnEditWhenTheKeyboardHides() {
        var results: [DictationEditResult] = []
        let tracker = DictationEditTracker(now: { 0 })
        tracker.onResult = { results.append($0) }
        tracker.willInsert(heard: "meet at the air office", inserted: " meet at the air office",
                           context: .init(before: "Let's", after: "", hasText: true))
        tracker.observe(.init(before: "Let's meet at the air office", after: "", hasText: true), fromKeys: false)
        tracker.observe(.init(before: "Let's meet at the Aere office", after: "", hasText: true), fromKeys: true)
        tracker.finish(nil)
        XCTAssertEqual(results.count, 1)
        XCTAssertEqual(results.first?.pairs.first.map { "\($0.heard)→\($0.meant)" }, "air→Aere")
    }

    func testTrackerSettlesAfterTheEditWindow() {
        var time: TimeInterval = 0
        var results: [DictationEditResult] = []
        let tracker = DictationEditTracker(now: { time })
        tracker.onResult = { results.append($0) }
        tracker.willInsert(heard: nil, inserted: "hello there", context: .init(before: "", after: "", hasText: false))
        tracker.observe(.init(before: "hello there", after: "", hasText: true), fromKeys: false)
        time = DictationEditTracker.editWindow + 1
        tracker.observe(.init(before: "hello there friend", after: "", hasText: true), fromKeys: true)
        XCTAssertEqual(results.map(\.outcome), [.kept])
        XCTAssertFalse(tracker.isTracking)
    }

    func testTwoFixesBecomeALearnedFix() {
        let edit = DictationEditResult(outcome: .edited, pairs: [
            DictationEditPair(kind: .substituted, heard: "air", inserted: "air", meant: "Aere"),
        ], wordCount: 4, changedWordCount: 1)
        var records = DictationLearning.merging(edit, into: [], at: 1)
        XCTAssertTrue(DictationLearningRule.active(records).isEmpty, "Once is not enough")
        records = DictationLearning.merging(edit, into: records, at: 2)
        XCTAssertEqual(DictationLearningRule.active(records).map(\.meant), ["Aere"])
        records[0].isEnabled = false
        XCTAssertTrue(DictationLearningRule.active(records).isEmpty, "Switched off on the app page")
        XCTAssertEqual(DictationLearningRule.learned(records).count, 1)
    }

    func testKeepingTheHeardWordContradictsTheFix() {
        let edit = DictationEditResult(outcome: .edited, pairs: [
            DictationEditPair(kind: .substituted, heard: "air", inserted: "air", meant: "Aere"),
        ], wordCount: 4, changedWordCount: 1)
        var records = DictationLearning.merging(edit, into: [], at: 1)
        records = DictationLearning.merging(edit, into: records, at: 2)
        // A later dictation where "air" was heard and left alone, while another word was fixed.
        let kept = DictationEditResult(outcome: .edited, pairs: [
            DictationEditPair(kind: .substituted, heard: "fine", inserted: "fine", meant: "Fine"),
        ], wordCount: 5, changedWordCount: 1, keptHeard: [["fresh", "air", "is"]])
        records = DictationLearning.merging(kept, into: records, at: 3)
        XCTAssertFalse(DictationLearningRule.active(records).contains { $0.heard == "air" })
    }

    func testChangingAnAppliedFixBackContradictsIt() {
        let fix = LearnedDictationFix(heard: "air", meant: "Aere", count: 2, lastAt: 0)
        let undone = DictationEditResult(outcome: .edited, pairs: [
            DictationEditPair(kind: .substituted, heard: "air", inserted: "Aere", meant: "air"),
        ], wordCount: 3, changedWordCount: 1)
        XCTAssertTrue(DictationLearning.contradicts(undone, fix))
        let extended = DictationEditResult(outcome: .edited, pairs: [
            DictationEditPair(kind: .substituted, heard: "air", inserted: "Aere", meant: "Aere's"),
        ], wordCount: 3, changedWordCount: 1)
        XCTAssertFalse(DictationLearning.contradicts(extended, fix), "Adding 's isn't changing it")
    }

    func testTwoMeaningsForTheSameWordAreNeverApplied() {
        let records = [LearnedDictationFix(heard: "air", meant: "Aere", count: 3, lastAt: 0),
                       LearnedDictationFix(heard: "air", meant: "Ayr", count: 2, lastAt: 0)]
        XCTAssertTrue(DictationLearningRule.active(records).isEmpty)
    }

    func testCaseOnlyChangesTeachOnlyCapitals() {
        let lower = DictationEditResult(outcome: .edited, pairs: [
            DictationEditPair(kind: .substituted, heard: "Monday", inserted: "Monday", meant: "monday"),
        ], wordCount: 3, changedWordCount: 1)
        XCTAssertTrue(DictationLearning.merging(lower, into: [], at: 0).isEmpty)
        let capital = DictationEditResult(outcome: .edited, pairs: [
            DictationEditPair(kind: .substituted, heard: "aere", inserted: "aere", meant: "Aere"),
        ], wordCount: 3, changedWordCount: 1)
        XCTAssertEqual(DictationLearning.merging(capital, into: [], at: 0).count, 1)
    }

    func testRecordsAreCapped() {
        var records: [LearnedDictationFix] = (0..<DictationLearningRule.maxRecords).map {
            LearnedDictationFix(heard: "w\($0)", meant: "W\($0)x", count: 1, lastAt: TimeInterval($0))
        }
        let edit = DictationEditResult(outcome: .edited, pairs: [
            DictationEditPair(kind: .substituted, heard: "new", inserted: "new", meant: "knew"),
        ], wordCount: 3, changedWordCount: 1)
        records = DictationLearning.merging(edit, into: records, at: 999)
        XCTAssertEqual(records.count, DictationLearningRule.maxRecords)
        XCTAssertFalse(records.contains { $0.heard == "w0" }, "The oldest one-off goes first")
    }
}

// MARK: - History

final class DictationHistoryTests: XCTestCase {
    func testRingBufferKeepsTheLastTwentyNewestFirst() {
        var items: [DictationHistoryItem] = []
        let start = Date(timeIntervalSince1970: 1_000_000)
        for i in 0..<25 { items = DictationHistory.adding("note \(i)", at: start.addingTimeInterval(Double(i)), to: items) }
        XCTAssertEqual(items.count, DictationHistory.maxItems)
        XCTAssertEqual(items.first?.text, "note 24")
        XCTAssertEqual(items.last?.text, "note 5")
    }

    func testOldItemsExpireAfterSevenDays() {
        let start = Date(timeIntervalSince1970: 1_000_000)
        var items = DictationHistory.adding("old", at: start, to: [])
        items = DictationHistory.adding("new", at: start.addingTimeInterval(DictationHistory.maxAge + 1), to: items)
        XCTAssertEqual(items.map(\.text), ["new"])
        XCTAssertEqual(DictationHistory.pruned(items, now: start.addingTimeInterval(2 * DictationHistory.maxAge + 5)), [])
    }

    func testRepeatsMoveToTheTopAndEmptyTextIsIgnored() {
        let start = Date(timeIntervalSince1970: 1_000_000)
        var items = DictationHistory.adding("a", at: start, to: [])
        items = DictationHistory.adding("b", at: start.addingTimeInterval(1), to: items)
        items = DictationHistory.adding("  a ", at: start.addingTimeInterval(2), to: items)
        items = DictationHistory.adding("   ", at: start.addingTimeInterval(3), to: items)
        XCTAssertEqual(items.map(\.text), ["a", "b"])
    }

    func testLongTextIsCut() {
        let items = DictationHistory.adding(String(repeating: "x", count: 9_000), at: Date(), to: [])
        XCTAssertEqual(items.first?.text.count, DictationHistory.maxLength)
    }

    func testSearch() {
        let now = Date()
        let items = [DictationHistoryItem(text: "Meet at the Café", at: now), DictationHistoryItem(text: "Call mum", at: now)]
        XCTAssertEqual(DictationHistory.search(items, for: "cafe").map(\.text), ["Meet at the Café"])
        XCTAssertEqual(DictationHistory.search(items, for: " ").count, 2)
    }
}

// MARK: - The keyboard's session (history, learning, Paste Last)

@MainActor
final class DictationWordsSessionTests: XCTestCase {
    private var time = Date(timeIntervalSince1970: 2_000_000)
    private var session: DictationWordsSession!
    private var history: [DictationHistoryItem] = []
    private var records: [LearnedDictationFix] = []
    private var field = ""

    override func setUp() async throws {
        try await super.setUp()
        history = []
        records = []
        field = ""
        session = DictationWordsSession(now: { [unowned self] in self.time })
        session.historyEnabled = { true }
        session.appendHistory = { [unowned self] text, date in self.history = DictationHistory.adding(text, at: date, to: self.history) }
        session.newestHistoryItem = { [unowned self] in self.history.first }
        session.learningEnabled = { true }
        session.loadRecords = { [unowned self] in self.records }
        session.saveRecords = { [unowned self] in self.records = $0 }
        session.contextProvider = { [unowned self] in (self.field, "") }
        session.didAppear()
    }

    private func dictate(_ text: String, private isPrivate: Bool = false) {
        let before = field
        let inserted = (before.isEmpty ? "" : " ") + text
        field += inserted
        session.didInsert(inserted, body: inserted, before: before, after: "", isPrivate: isPrivate)
    }

    private func edit(_ text: String) {
        field = text
        session.observe(before: field, after: "", hasText: !field.isEmpty, fromKeys: true, isPrivate: false)
    }

    func testHistoryRecordsEachDictation() {
        dictate("hello there")
        dictate("see you soon")
        XCTAssertEqual(history.map(\.text), ["see you soon", "hello there"])
    }

    func testNothingIsKeptFromAPrivateField() {
        dictate("1234", private: true)
        XCTAssertTrue(history.isEmpty)
        XCTAssertFalse(session.tracker.isTracking)
        XCTAssertNil(session.lastDictationText)
    }

    func testHistoryOffKeepsOnlyTheSessionsLastDictation() {
        session.historyEnabled = { false }
        dictate("hello there")
        XCTAssertTrue(history.isEmpty)
        XCTAssertEqual(session.lastDictationText, "hello there")
    }

    func testTheSameFixTwiceIsLearned() {
        for _ in 0..<2 {
            field = ""
            dictate("I love air keyboard")
            edit("I love Aere keyboard")
            session.keyboardWillHide()
        }
        XCTAssertEqual(DictationLearningRule.active(records).map { "\($0.heard)→\($0.meant)" }, ["air→Aere"])
    }

    func testAFixMadeBeforeDictatingAgainCountsForThatDictation() {
        let saved = DictationVocabulary.current
        DictationVocabulary.current = DictationVocabulary()
        session.onLearned = { [unowned self] in DictationVocabulary.reload(learnedRecords: self.records) }
        defer { DictationVocabulary.current = saved }
        // Dictate, fix, dictate again, fix: no keyboard hide in between.
        dictate(session.prepare("I love air keyboard"))
        edit("I love Aere keyboard")
        dictate(session.prepare("I love air keyboard"))
        XCTAssertEqual(field, "I love Aere keyboard I love air keyboard", "Seen once is not learned")
        edit("I love Aere keyboard I love Aere keyboard")
        // The third dictation starts: the second fix settles first, so this one is already fixed.
        XCTAssertEqual(session.prepare("my air keyboard"), "my Aere keyboard")
    }

    func testNoLearningWhenSwitchedOff() {
        session.learningEnabled = { false }
        field = ""
        dictate("I love air keyboard")
        edit("I love Aere keyboard")
        session.keyboardWillHide()
        XCTAssertTrue(records.isEmpty)
    }

    func testAPasswordFieldStopsFollowing() {
        dictate("I love air keyboard")
        session.observe(before: "secret", after: "", hasText: true, fromKeys: true, isPrivate: true)
        XCTAssertFalse(session.tracker.isTracking)
        session.keyboardWillHide()
        XCTAssertTrue(records.isEmpty)
    }

    /// Owner, 2026-11-29: the chip stayed in the way of the suggestions. An earlier dictation is in the ••• menu
    /// (Paste Last Dictation), not on the bar of an empty field.
    func testAnEarlierDictationIsNotOfferedOnTheBar() {
        dictate("remind me to call mum")
        XCTAssertNil(session.pasteOffer(before: "", after: ""))
        session.didAppear()
        XCTAssertNil(session.pasteOffer(before: "", after: ""), "another field or app: the menu has it")
        XCTAssertEqual(session.lastDictationText, "remind me to call mum")
    }

    func testAFailedLandingsChipGoesAtTheNextInput() async throws {
        field = "Hi"
        session.didInsert(" hello there", body: " hello there", before: field, after: "", isPrivate: false)
        try await Task.sleep(nanoseconds: UInt64((DictationWordsSession.landingCheckDelay + 0.3) * 1_000_000_000))
        XCTAssertEqual(session.pasteOffer(before: "Hi", after: ""), "hello there")
        session.dropBarOffer()
        XCTAssertNil(session.pasteOffer(before: "Hi", after: ""), "typed instead: the menu has it")
    }

    func testFailedLandingIsOfferedUntilItLands() async throws {
        field = "Hi"
        let before = field
        session.didInsert(" hello there", body: " hello there", before: before, after: "", isPrivate: false)
        // The host never took the text: the field is unchanged when the check runs.
        try await Task.sleep(nanoseconds: UInt64((DictationWordsSession.landingCheckDelay + 0.3) * 1_000_000_000))
        XCTAssertEqual(session.pasteOffer(before: "Hi", after: ""), "hello there")
        XCTAssertNil(session.pasteOffer(before: "Hi hello there", after: ""), "Landed now")
    }

    func testLandingCheck() {
        XCTAssertTrue(DictationWordsSession.didLand(inserted: " hello", before: "Hi", now: "Hi hello"))
        XCTAssertTrue(DictationWordsSession.didLand(inserted: " hello", before: "Hi", now: "Hi there"), "Something else changed")
        XCTAssertFalse(DictationWordsSession.didLand(inserted: " hello", before: "Hi", now: "Hi"))
    }
}

// MARK: - In the keyboard

/// A cleanup that lower-cases everything (as Casual does).
private final class LowercasingCleanup: DictationPostProcessor {
    func process(_ transcript: String) async throws -> String {
        transcript.lowercased().replacingOccurrences(of: "um ", with: "")
    }
    func fallback(for transcript: String) -> String { transcript }
}

@MainActor
final class DictationWordsKeyboardTests: XCTestCase {
    private var text = ""
    private var vm: KeyboardViewModel!
    private var saved = DictationVocabulary()

    override func setUp() async throws {
        try await super.setUp()
        saved = DictationVocabulary.current
        text = ""
        vm = KeyboardViewModel()
        vm.insertTextHandler = { [unowned self] in self.text.append($0) }
        vm.deleteBackwardHandler = { [unowned self] in if !self.text.isEmpty { self.text.removeLast() } }
        vm.documentContextBeforeInputProvider = { [unowned self] in self.text }
        vm.documentContextAfterInputProvider = { "" }
        vm.hasTextProvider = { [unowned self] in !self.text.isEmpty }
        vm.postProcessorProvider = { nil }
        vm.hasFullAccess = true
    }

    override func tearDown() async throws {
        DictationVocabulary.current = saved
        try await super.tearDown()
    }

    func testMyWordsApplyToTheFinalTranscript() {
        var vocabulary = DictationVocabulary()
        vocabulary.terms = [VocabularyTerm(written: "Aere", soundsLike: ["air"])]
        DictationVocabulary.current = vocabulary
        text = "Note:"
        vm.finishDictation(with: "I dictate with air every day")
        XCTAssertEqual(text, "Note: I dictate with Aere every day")
    }

    func testCleanupCannotLowerCaseYourWords() async throws {
        var vocabulary = DictationVocabulary()
        vocabulary.terms = [VocabularyTerm(written: "Aere")]
        DictationVocabulary.current = vocabulary
        vm.postProcessorProvider = { LowercasingCleanup() }
        vm.finishDictation(with: "um I dictate with aere every day")
        let deadline = Date().addingTimeInterval(2)
        while vm.state != .idle && Date() < deadline { try await Task.sleep(nanoseconds: 10_000_000) }
        XCTAssertEqual(text, "I dictate with Aere every day")
    }

    func testLastDictationChipAndMenuEntry() {
        vm.finishDictation(with: "remind me to call mum")
        XCTAssertEqual(vm.wordsMoreMenuEntries().map(\.title), ["Paste Last Dictation"])
        // Another field: the keyboard appears again, empty.
        text = ""
        vm.words.didAppear()
        XCTAssertNil(vm.wordsPasteLastChip(contextBefore: ""), "not on the bar (owner, 2026-11-29): the menu has it")

        text = "Ok."
        vm.wordsMoreMenuEntries().first?.perform()
        XCTAssertEqual(text, "Ok. Remind me to call mum")
    }

    func testNoChipInAPasswordField() {
        vm.finishDictation(with: "remind me to call mum")
        text = ""
        vm.words.didAppear()
        var traits = FieldTraits()
        traits.isSecureTextEntry = true
        vm.refreshState(hasFullAccess: true, needsInputModeSwitchKey: false, traits: traits)
        XCTAssertNil(vm.wordsPasteLastChip(contextBefore: ""))
        XCTAssertTrue(vm.wordsMoreMenuEntries().isEmpty)
    }

    func testAFixMadeTwiceIsAppliedToTheNextDictation() {
        vm.refreshState(hasFullAccess: true, needsInputModeSwitchKey: false, traits: FieldTraits())
        for _ in 0..<2 {
            text = ""
            vm.finishDictation(with: "I love air keyboard")
            XCTAssertEqual(text, "I love air keyboard")
            text = "I love Aere keyboard"
            vm.words.observe(before: text, after: "", hasText: true, fromKeys: true, isPrivate: false)
            vm.wordsKeyboardWillHide()
        }
        text = ""
        vm.finishDictation(with: "the air keyboard is fast")
        XCTAssertEqual(text, "The Aere keyboard is fast")
    }
}
