import UIKit
import XCTest

// W2 "context smarts": the text field's words as dictation vocabulary (FieldVocabulary.swift) and emoji by meaning
// (EmojiMeaning.swift, tools/build_emoji_meaning.swift).

// MARK: - Extraction

final class FieldVocabularyExtractionTests: XCTestCase {
    private let dictionary: Set<String> = [
        "we", "store", "vectors", "in", "not", "a", "quadrant", "it", "is", "fast", "vector", "database", "the",
        "stores", "run", "apply", "ask", "team", "work", "and", "ping", "about", "mail", "now", "ship", "today", "pushed", "to", "builds", "i",
        "try", "or", "at", "commit", "met", "will", "said", "hi", "use", "for", "john",
    ]
    private func terms(_ before: String, after: String? = nil, known: Set<String> = []) -> [String] {
        FieldVocabulary.extract(before: before, after: after, known: known, isDictionaryWord: dictionary.contains)
    }

    func testACapitalMidSentenceIsKeptAndOrdinaryWordsAreNot() {
        XCTAssertEqual(terms("We store vectors in Qdrant, not a quadrant. It is fast."), ["Qdrant"])
    }

    func testACapitalOnlyAtASentenceStartIsDropped() {
        XCTAssertEqual(terms("Qdrant is a vector database. The database stores vectors."), [])
        XCTAssertEqual(terms("Loading\nQdrant"), [], "A line break starts a sentence")
    }

    func testAcronymsMixedCaseAndDigits() {
        XCTAssertEqual(terms("we ship the API and UI today"), ["API", "UI"])
        XCTAssertEqual(terms("i pushed it to PostgreSQL and iPhone builds"), ["PostgreSQL", "iPhone"])
        XCTAssertEqual(terms("try gpt4o or Qwen3 at 10am, commit 353ad51d at 2nd 100ms 1080p"), ["gpt4o", "Qwen3"])
        XCTAssertEqual(terms("ERROR WARNING CHANGELOG"), [], "Shouted labels and long all-caps words are no names")
    }

    func testHandlesAndUnknownLowercaseWordsButNotEmails() {
        XCTAssertEqual(terms("ping @sskarz and @john about it"), ["sskarz", "john"])
        XCTAssertEqual(terms("run kubectl apply"), ["kubectl"])
        XCTAssertEqual(terms("mail sam@gmail.com now"), [], "An e-mail address is skipped whole")
        XCTAssertEqual(terms("see https://example.com/Path now"), [])
        XCTAssertEqual(terms("try teh"), [], "A short unknown lowercase word is likelier a typo")
        XCTAssertEqual(terms("it doesn’t work, ask Qdrant's team"), ["Qdrant"], "Contractions are skipped, possessives kept")
    }

    func testTheTextAfterTheCursorCountsAndKnownTermsAreLeftOut() {
        XCTAssertEqual(terms("i met", after: " Sanskar and Qdrant"), ["Sanskar", "Qdrant"])
        XCTAssertEqual(terms("i met Sanskar and Qdrant", known: ["sanskar"]), ["Qdrant"], "My Words are already hints")
    }

    func testUnknownWordsComeFirstThenFrequencyThenFirstAppearanceAndAtMost24() {
        // "Will" is a dictionary word (it is kept, after the unknown ones); Vercel twice beats Qdrant once.
        XCTAssertEqual(terms("i met Will, Qdrant and Vercel. i said hi to Vercel"), ["Vercel", "Qdrant", "Will"])
        let many = (0..<40).map { "Term\(String(UnicodeScalar(65 + $0 % 26)!))x\(String(UnicodeScalar(97 + $0 / 26)!))" }
        let result = terms("i use " + many.joined(separator: " and "))
        XCTAssertEqual(result.count, FieldVocabulary.maxTerms)
        XCTAssertEqual(result.first, many.first)
    }

    func testOnlyTheEndOfALongTextBeforeTheCursorIsRead() {
        let far = "i met Faraway. " + String(repeating: "the ", count: 600)
        XCTAssertEqual(terms(far + "i met Nearby"), ["Nearby"])
    }

    /// Ordinary sentences give no terms with the real dictionary (dev400: everyday chat).
    func testEverydaySentencesGiveAlmostNothingWithTheRealDictionary() throws {
        _ = try XCTUnwrap(LanguageModel.shared)
        var extracted: [String] = []
        for sentence in EvalCorpus.dev400 {
            extracted += FieldVocabulary.extract(before: "ok. " + sentence, after: nil,
                                                 isDictionaryWord: DictationVocabulary.isDictionaryWord)
        }
        print("FIELDWORDS dev400 extracted \(extracted.count) terms from \(EvalCorpus.dev400.count) sentences: \(extracted.prefix(40))")
        // Each extracted term is a name-like word (a capital, a digit), never a plain lowercase dictionary word.
        for term in extracted {
            let lower = term.lowercased()
            XCTAssertTrue(term != lower || !DictationVocabulary.isDictionaryWord(lower), term)
        }
    }

    func testExtractingIsCheap() {
        let text = String(repeating: "We store vectors in Qdrant with kubectl and the iPhone API. ", count: 40)
        let start = CACurrentMediaTime()
        for _ in 0..<20 {
            _ = FieldVocabulary.extract(before: text, after: text, isDictionaryWord: DictationVocabulary.isDictionaryWord)
        }
        let ms = (CACurrentMediaTime() - start) * 1000 / 20
        print("FIELDWORDS extract \(String(format: "%.2f", ms)) ms for 2000 characters")
        XCTAssertLessThan(ms, 30, "Runs once on the main thread at dictation start")
    }
}

// MARK: - Hints: order and caps

final class FieldVocabularyHintsTests: XCTestCase {
    func testMyWordsFirstThenFieldWordsThenTheLexiconAtMostAHundred() {
        var vocabulary = DictationVocabulary()
        vocabulary.terms = [VocabularyTerm(written: "Aere")]
        vocabulary.learned = [LearnedDictationFix(heard: "hex", meant: "Hex", count: 2, lastAt: 0)]
        let field = ["Qdrant", "aere", "Vercel"] + (0..<30).map { "Field\($0)" }
        let lexicon = ["Sanskar", "qdrant"] + (0..<200).map { "Name\($0)" }
        let hints = vocabulary.hints(fieldWords: field, appendingLexicon: lexicon)
        XCTAssertEqual(Array(hints.prefix(4)), ["Aere", "Hex", "Qdrant", "Vercel"], "No duplicate of a word of yours")
        XCTAssertEqual(hints[34], "Sanskar", "The lexicon after every field word")
        XCTAssertFalse(hints.contains("qdrant"))
        XCTAssertEqual(hints.count, DictationVocabulary.maxHints)
    }

    func testNoFieldWordsLeavesTheHintsAsBefore() {
        var vocabulary = DictationVocabulary()
        vocabulary.terms = [VocabularyTerm(written: "Aere")]
        XCTAssertEqual(vocabulary.hints(fieldWords: [], appendingLexicon: ["Sanskar"]), ["Aere", "Sanskar"])
    }
}

// MARK: - The final text: the guarded spelling pass

final class FieldVocabularySpellingTests: XCTestCase {
    private func spell(_ terms: [String], _ text: String, protected: Set<String> = []) -> String {
        FieldVocabulary.spell(terms, in: text, language: "en", isProtected: protected.contains)
    }

    func testSameLettersTakeTheFieldSpelling() {
        XCTAssertEqual(spell(["Qdrant"], "we keep it in qdrant, mostly"), "we keep it in Qdrant, mostly")
        XCTAssertEqual(spell(["GPT4"], "ask gpt4's opinion"), "ask GPT4's opinion")
        XCTAssertEqual(spell(["iOS"], "IOS works"), "iOS works")
    }

    func testSoundAlikeNamesTakeTheFieldSpelling() {
        XCTAssertEqual(spell(["Vercel"], "we deploy on Versal now"), "we deploy on Vercel now")
        XCTAssertEqual(spell(["Sanskar"], "thanks Sanscar!"), "thanks Sanskar!")
    }

    func testAWordTheDictionaryKnowsIsNeverRewritten() {
        XCTAssertEqual(spell(["Vercel"], "we deploy on Versal now", protected: ["versal"]), "we deploy on Versal now")
        XCTAssertEqual(spell(["Qdrant"], "the quadrant", protected: ["quadrant"]), "the quadrant")
        // A field word the dictionary knows takes no part ("Will" is only a hint).
        XCTAssertEqual(spell(["Will", "Mark"], "Will said Mark", protected: ["will", "mark"]), "Will said Mark")
    }

    func testLowercaseFieldWordsAndPhrasesTakeNoPart() {
        XCTAssertEqual(spell(["kubectl"], "Kubectl works"), "Kubectl works", "No capital or digit: only a hint")
        XCTAssertEqual(spell(["Node.js"], "node js and nodejs"), "node js and nodejs")
    }

    func testMyWordsWinOverFieldWords() {
        var vocabulary = DictationVocabulary()
        vocabulary.terms = [VocabularyTerm(written: "QDrant")]
        let text = vocabulary.apply(to: "we use qdrant")
        XCTAssertEqual(vocabulary.applyFieldWords(text, fieldWords: ["Qdrant"], isProtected: { _ in false }), "we use QDrant")
        XCTAssertEqual(DictationVocabulary().finalSpelling("we use qdrant", fieldWords: ["Qdrant"]), "we use Qdrant")
        XCTAssertEqual(DictationVocabulary().finalSpelling("aere", fieldWords: []), "aere")
    }

    /// Hard field words (made-up spellings close to common words) over every one of the dictionary's 20,000 most
    /// frequent words, capitalised mid-sentence (where the sound-alike pass looks) and lower-case: none is rewritten.
    func testCommonWordsAreNeverRewritten() throws {
        let lm = try XCTUnwrap(LanguageModel.shared)
        let field = ["Thier", "Becuz", "Wil", "Marc", "Bil", "Jeph", "Stasy", "Haylee", "Mykel", "Jonn", "Freind",
                     "Kwik", "Nite", "Lyte", "Qdrant", "Vercel", "Sanskar", "GPT4", "Figgma", "Noshun", "Jyra", "Aere",
                     "Teem", "Meating", "Tommorow", "Gud", "Thanx", "Wether", "Peple", "Werk"]
        var ids = Array(0..<lm.vocabularySize)
        ids.sort { lm.logFrequency(id: $0) > lm.logFrequency(id: $1) }
        var checked = 0
        var rewritten: [String] = []
        for id in ids.prefix(20_000) {
            let word = lm.key(of: id)
            guard word.count >= 2, word.allSatisfy(\.isLetter) else { continue }
            for form in [word, word.prefix(1).uppercased() + word.dropFirst()] {
                let text = "so I told \(form) about it"
                let out = DictationVocabulary().applyFieldWords(text, fieldWords: field)
                checked += 1
                if out != text { rewritten.append("\(form) -> \(out)") }
            }
        }
        print("FIELDWORDS false corrections: \(rewritten.count) of \(checked) common-word sentences \(rewritten.prefix(20))")
        XCTAssertEqual(rewritten, [], "A word the dictionary knows is never rewritten by a field word")
    }

    /// The dev400 chat sentences with the same field words: no change at all.
    func testEverydaySentencesAreLeftAlone() {
        let field = ["Qdrant", "Vercel", "Sanskar", "GPT4", "Figgma", "Haylee", "Mykel", "Jonn", "Stasy", "Jeph"]
        var changed: [String] = []
        for sentence in EvalCorpus.dev400 {
            let out = DictationVocabulary().applyFieldWords(sentence, fieldWords: field)
            if out != sentence { changed.append("\(sentence) -> \(out)") }
        }
        print("FIELDWORDS dev400 changed \(changed.count) of \(EvalCorpus.dev400.count) \(changed.prefix(10))")
        XCTAssertEqual(changed, [])
    }
}

// MARK: - The keyboard's hook: privacy

@MainActor
final class FieldVocabularyHookTests: XCTestCase {
    private var vm: KeyboardViewModel!
    private var before = ""

    override func setUp() async throws {
        try await super.setUp()
        AppGroupConfig.fieldWordsInDictationEnabled = true
        vm = KeyboardViewModel()
        before = "deploy it on Vercel with Qdrant"
        vm.documentContextBeforeInputProvider = { [unowned self] in self.before }
        vm.documentContextAfterInputProvider = { "" }
        DictationVocabulary.fieldWords = []
    }

    override func tearDown() async throws {
        AppGroupConfig.fieldWordsInDictationEnabled = true
        DictationVocabulary.fieldWords = []
        vm = nil
        try await super.tearDown()
    }

    func testReadsTheFieldAtDictationStart() {
        vm.refreshState(hasFullAccess: true, needsInputModeSwitchKey: true, traits: FieldTraits())
        vm.fieldWordsWillStartDictation()
        XCTAssertEqual(Set(DictationVocabulary.fieldWords), ["Vercel", "Qdrant"])
    }

    func testNothingIsReadWithTheSettingOffInSecureFieldsOrInIncognito() {
        AppGroupConfig.fieldWordsInDictationEnabled = false
        vm.refreshState(hasFullAccess: true, needsInputModeSwitchKey: true, traits: FieldTraits())
        vm.fieldWordsWillStartDictation()
        XCTAssertEqual(DictationVocabulary.fieldWords, [])

        AppGroupConfig.fieldWordsInDictationEnabled = true
        var secure = FieldTraits()
        secure.isSecureTextEntry = true
        var reads = 0
        vm.documentContextBeforeInputProvider = { [unowned self] in reads += 1; return self.before }
        vm.refreshState(hasFullAccess: true, needsInputModeSwitchKey: true, traits: secure)
        reads = 0
        vm.fieldWordsWillStartDictation()
        XCTAssertEqual(DictationVocabulary.fieldWords, [])
        XCTAssertEqual(reads, 0, "A secure field's text is never read")

        AppGroupConfig.setIncognito(true)
        defer { AppGroupConfig.setIncognito(false) }
        let incognito = KeyboardViewModel()
        incognito.documentContextBeforeInputProvider = { [unowned self] in reads += 1; return self.before }
        incognito.documentContextAfterInputProvider = { "" }
        incognito.refreshState(hasFullAccess: true, needsInputModeSwitchKey: true, traits: FieldTraits())
        XCTAssertTrue(incognito.isIncognito)
        reads = 0
        incognito.fieldWordsWillStartDictation()
        XCTAssertEqual(DictationVocabulary.fieldWords, [])
        XCTAssertEqual(reads, 0, "Incognito: nothing is read")
    }
}

// MARK: - Emoji by meaning

@MainActor
final class EmojiMeaningTests: XCTestCase {
    private func table(_ lines: [String]) -> EmojiMeaning {
        EmojiMeaning(data: Data((lines.joined(separator: "\n") + "\n").utf8))
    }

    func testLookupFindsEveryLineAndNothingElse() {
        let meaning = table(["bat\ts\t🦇", "cat\tb\t🐱 🐈", "cats\tb\t🐈", "celebrate\tb\t🎉 🥳 🎊", "zoo\ts\t🦁 🐘"])
        XCTAssertEqual(meaning.entry(for: "bat"), .init(offersChip: false, emoji: ["🦇"]))
        XCTAssertEqual(meaning.entry(for: "cat"), .init(offersChip: true, emoji: ["🐱", "🐈"]))
        XCTAssertEqual(meaning.entry(for: "cats")?.emoji, ["🐈"])
        XCTAssertEqual(meaning.entry(for: "celebrate")?.emoji, ["🎉", "🥳", "🎊"])
        XCTAssertEqual(meaning.entry(for: "zoo")?.emoji, ["🦁", "🐘"])
        for absent in ["ca", "catz", "aaa", "zzz", "celebrat", "dog", "Cat", "café", ""] {
            XCTAssertNil(meaning.entry(for: absent), absent)
        }
        XCTAssertNil(table([]).entry(for: "cat"))
    }

    func testTheBundledTableIsSortedSmallAndSane() throws {
        let meaning = try XCTUnwrap(EmojiMeaning.shared)
        print("EMOJI_MEANING bundled table \(meaning.byteCount) bytes")
        XCTAssertLessThan(meaning.byteCount, 600_000)
        let url = try XCTUnwrap(Bundle(for: EmojiMeaning.self).url(forResource: "emoji_meaning", withExtension: "txt"))
        let lines = try String(contentsOf: url, encoding: .utf8).split(separator: "\n")
        var previous: [UInt8] = []
        for line in lines {
            let word = Array(line.split(separator: "\t")[0].utf8)
            XCTAssertTrue(previous.lexicographicallyPrecedes(word), String(line))
            previous = word
        }
        // Every word in the file is found.
        for line in lines.prefix(2_000) {
            XCTAssertNotNil(meaning.entry(for: String(line.split(separator: "\t")[0])), String(line))
        }
        XCTAssertEqual(meaning.entry(for: "celebrate")?.offersChip, true)
        XCTAssertTrue(meaning.entry(for: "celebrate")?.emoji.contains(where: ["🎉", "🎊", "🥳"].contains) == true)
        XCTAssertTrue(meaning.entry(for: "hilarious")?.emoji.contains(where: ["😂", "🤣"].contains) == true)
        for everyday in ["tomorrow", "probably", "actually", "never", "remember", "said", "the", "and"] {
            XCTAssertNotEqual(meaning.entry(for: everyday)?.offersChip, true, "\(everyday) gets no chip")
        }
        XCTAssertNil(meaning.entry(for: "unhappy"), "A negation never gets its stem's emoji")
    }

    func testLookupIsCheap() throws {
        let meaning = try XCTUnwrap(EmojiMeaning.shared)
        let words = EvalCorpus.dev400.flatMap { $0.lowercased().split(separator: " ").map(String.init) }
        let start = CACurrentMediaTime()
        var found = 0
        for word in words where meaning.entry(for: word) != nil { found += 1 }
        let us = (CACurrentMediaTime() - start) * 1_000_000 / Double(max(1, words.count))
        print("EMOJI_MEANING lookup \(String(format: "%.1f", us)) µs a word (\(found) of \(words.count) dev400 words have an entry)")
        XCTAssertLessThan(us, 50)
    }

    /// What the table costs in memory: it is mapped, so looking up every word in it adds clean file-backed pages
    /// (which iOS can drop), not dirty memory or footprint.
    func testTheTableAddsNoDirtyMemory() throws {
        let url = try XCTUnwrap(Bundle(for: EmojiMeaning.self).url(forResource: "emoji_meaning", withExtension: "txt"))
        let words = try String(contentsOf: url, encoding: .utf8).split(separator: "\n").map { String($0.split(separator: "\t")[0]) }
        let before = PerformanceBenchmarks.vmInfoMB()
        let meaning = try XCTUnwrap(EmojiMeaning(contentsOf: url))
        var found = 0
        for word in words where meaning.entry(for: word) != nil { found += 1 }
        let after = PerformanceBenchmarks.vmInfoMB()
        print(String(format: "EMOJI_MEANING memory: every one of %d words looked up: footprint %+.2f MB, dirty %+.2f MB, file %+.2f MB",
                     found, after.footprint - before.footprint, after.dirty - before.dirty, after.file - before.file))
        XCTAssertEqual(found, words.count)
        XCTAssertLessThan(after.footprint - before.footprint, 1.0)
    }

    private func catalog() throws -> EmojiCatalog {
        try XCTUnwrap(EmojiCatalog.bundledResourceURL.flatMap {
            try? EmojiCatalog(contentsOf: $0, maxEmojiVersion: EmojiVersionSupport.current)
        })
    }

    func testExactMatchesWinAndMeaningFillsIn() throws {
        let catalog = try catalog()
        let meaning = table(["celebrate\tb\t🎉 🥳", "pizza\tb\t🍔", "tomorrow\ts\t🤔", "zap\tb\t🫨"])
        let suggester = EmojiSuggester(catalog: catalog, meaning: meaning)
        XCTAssertEqual(suggester.emoji(for: "pizza"), "🍕", "The exact name wins")
        XCTAssertEqual(suggester.emoji(for: "Celebrate"), "🎉")
        XCTAssertNil(suggester.emoji(for: "celebrate", byMeaning: false))
        XCTAssertNil(suggester.emoji(for: "tomorrow"), "Search-only entries never reach the bar")
        XCTAssertNil(EmojiSuggester(catalog: nil, meaning: meaning).emoji(for: "celebrate"), "No catalog, no meaning")
        XCTAssertNil(EmojiSuggester(catalog: catalog).emoji(for: "celebrate"), "Without the table, as before")
        let old = try EmojiCatalog(contentsOf: XCTUnwrap(EmojiCatalog.bundledResourceURL), maxEmojiVersion: 60)
        XCTAssertNil(EmojiSuggester(catalog: old, meaning: meaning).emoji(for: "zap"), "An emoji this iOS can't draw is skipped")
    }

    /// The bar: a meaning chip only while the word is typed (replacing it), never after its space, where the right
    /// slot stays the next word's prediction (measured: it cost next-word top-3 hits there).
    func testMeaningChipOnlyWhileTypingTheWord() {
        let preds = [TextSuggestion(text: "celebrate", kind: .literal), TextSuggestion(text: "celebrated", kind: .prediction),
                     TextSuggestion(text: "celebration", kind: .prediction)]
        func input(_ context: String) -> SmartChips.Input {
            SmartChips.Input(contextBefore: context, role: .standard, emojiLookup: { _ in nil },
                             emojiMeaningLookup: { $0 == "celebrate" ? "🎉" : nil })
        }
        let typing = SmartChips.decorate(preds, input("let's celebrate"))
        XCTAssertEqual(typing.last?.text, "🎉")
        XCTAssertEqual(typing.last?.kind, .chip(.insert("🎉", replacing: 9, trailingSpace: true)))
        XCTAssertFalse(SmartChips.decorate(preds, input("let's celebrate ")).contains { $0.text == "🎉" })
        // The exact table still offers after the space, as before.
        var exact = input("pizza ")
        exact.emojiLookup = { $0 == "pizza" ? "🍕" : nil }
        XCTAssertEqual(SmartChips.decorate(preds, exact).last?.text, "🍕")
    }

    func testEmojiSearchAddsMeaningAfterTheNamedHits() throws {
        let catalog = try catalog()
        let plain = catalog.search("pizza")
        XCTAssertEqual(catalog.searchIncludingMeaning("pizza").first, plain.first, "Exact hits stay first")
        let starving = catalog.searchIncludingMeaning("starving").map(\.glyph)
        let plainStarving = catalog.search("starving").map(\.glyph)
        XCTAssertGreaterThan(starving.count, plainStarving.count)
        XCTAssertTrue(starving.contains(where: ["🍕", "🍔", "🍗", "😋", "🤤"].contains), "\(starving)")
        XCTAssertEqual(catalog.searchIncludingMeaning("starving", meaning: nil).map(\.glyph), plainStarving)
        XCTAssertEqual(catalog.searchIncludingMeaning("red apple").map(\.glyph), catalog.search("red apple").map(\.glyph))
    }
}

// MARK: - The cheaper extraction gives exactly the same words

/// `FieldVocabulary.extract` as it was before it asked the dictionary only about words that can be terms (2026-11-29),
/// kept as it was (with its private constants) so the two can be compared on the same texts.
private enum OriginalFieldVocabulary {
    static let stoplist: Set<String> = [
        "recent", "sidebar", "settings", "search", "home", "file", "edit", "view", "window", "help", "new", "open",
        "save", "close", "share", "more", "today", "info", "debug", "error", "warn", "todo", "fixme", "note", "trace",
        "monday", "tuesday", "wednesday", "thursday", "friday", "saturday", "sunday", "january", "february", "march",
        "april", "may", "june", "july", "august", "september", "october", "november", "december",
    ]

    static func looksLikeTerm(_ token: FieldVocabulary.Token, unknownToDictionary: Bool) -> Bool {
        let chars = Array(token.text)
        let letters = chars.filter(\.isLetter).count
        guard letters > 0 else { return false }
        if chars.contains(where: \.isNumber) { return FieldVocabulary.plausibleDigits(chars) }
        if FieldVocabulary.isAcronym(token.text) { return true }
        let uppercase = chars.filter(\.isUppercase).count
        if uppercase == letters { return false }
        if chars.dropFirst().contains(where: \.isUppercase) { return true }
        if chars[0].isUppercase { return !token.sentenceStart }
        guard chars.allSatisfy({ $0.isLetter }) else { return token.isHandle }
        return token.isHandle || (unknownToDictionary && chars.count >= 4)
    }

    static func extract(before: String?, after: String?, known: Set<String> = [],
                        isDictionaryWord: (String) -> Bool) -> [String] {
        let text = String((before ?? "").suffix(1_500)) + " " + String((after ?? "").prefix(500))
        struct Candidate { let term: String; var count: Int; let first: Int; let unknown: Bool }
        var candidates: [Candidate] = []
        var slots: [String: Int] = [:]
        for (index, token) in FieldVocabulary.tokens(text).enumerated() {
            let term = token.text
            let length = term.count
            let minimum = FieldVocabulary.isAcronym(term) ? 2 : 3
            guard length >= minimum, length <= 32 else { continue }
            let key = term.lowercased()
            guard !stoplist.contains(key), !known.contains(key) else { continue }
            let unknown = !isDictionaryWord(key)
            guard looksLikeTerm(token, unknownToDictionary: unknown) else { continue }
            if let slot = slots[key] {
                candidates[slot].count += 1
            } else {
                slots[key] = candidates.count
                candidates.append(Candidate(term: term, count: 1, first: index, unknown: unknown))
            }
        }
        candidates.sort {
            if $0.unknown != $1.unknown { return $0.unknown }
            if $0.count != $1.count { return $0.count > $1.count }
            return $0.first < $1.first
        }
        return candidates.prefix(24).map(\.term)
    }
}

final class FieldVocabularyEquivalenceTests: XCTestCase {
    func testSameWordsAsTheOriginalExtraction() throws {
        _ = try XCTUnwrap(LanguageModel.shared)
        let lookup = DictationVocabulary.isDictionaryWord
        var texts: [(String, String)] = []
        // Everyday chat (dev400 only, never the locked set), in long windows and one sentence at a time.
        let chat = EvalCorpus.dev400.joined(separator: " ")
        for start in stride(from: 0, to: chat.count, by: 700) {
            let window = String(chat.dropFirst(start).prefix(1_800))
            texts.append((window, String(window.prefix(300))))
        }
        texts += EvalCorpus.dev400.map { ("ok. " + $0, "") }
        // Names, handles, code, digits, possessives, contractions, e-mails and URLs, mixed with chat.
        let technical = [
            "Hey Priya, the Vercel deploy for kubectl and GPT4 is on the iOS board at 5:30; ask @sskarz about Qdrant's API.",
            "WARNING: CHANGELOG.md says Node.js 18 and gpt-4o work; my_var = 353ad51d, v10, 3rd, 5pm, 12kg, abc123.",
            "Email sam@gmail.com or see https://example.com/path. I can't, don't, won't. PostgreSQL, iPhone, McDonald's!",
            "\"Kafka\" vs (SQS): Datadog, PagerDuty, Linear, and Notion. Zoë and Café Müller, a naïve façade.",
            "Monday's meeting with Sanskar about Aere and Parakeet v3 on the ANE, then Friday's TestFlight upload. 🎉🙂",
        ]
        for a in technical {
            for b in technical { texts.append((a + " " + b, b)) }
        }
        // Random mixes of those words.
        var generator = SystemRandomNumberGenerator()
        let pool = (technical + EvalCorpus.dev400.prefix(80)).joined(separator: " ").split(separator: " ").map(String.init)
        for _ in 0..<300 {
            let words = (0..<Int.random(in: 1...220, using: &generator)).map { _ in pool.randomElement(using: &generator)! }
            let cut = Int.random(in: 0...words.count, using: &generator)
            texts.append((words[..<cut].joined(separator: " "), words[cut...].joined(separator: " ")))
        }
        let known: Set<String> = ["vercel", "aere"]
        var terms = 0
        for (before, after) in texts {
            for k in [Set<String>(), known] {
                let now = FieldVocabulary.extract(before: before, after: after, known: k, isDictionaryWord: lookup)
                XCTAssertEqual(now, OriginalFieldVocabulary.extract(before: before, after: after, known: k, isDictionaryWord: lookup),
                               "\(before.prefix(80)) | \(after.prefix(40))")
                terms += now.count
            }
        }
        print("FIELDWORDS equivalence: \(texts.count * 2) texts, \(terms) terms, identical")
        XCTAssertGreaterThan(terms, 100)
    }

    /// Side by side on the same texts: what the mic press saves.
    func testCheaperThanTheOriginalExtraction() throws {
        _ = try XCTUnwrap(LanguageModel.shared)
        let lookup = DictationVocabulary.isDictionaryWord
        let chat = String(EvalCorpus.dev400.joined(separator: " ").prefix(1_500))
        let names = String(String(repeating: "Hey Priya, the Vercel deploy for kubectl and GPT4 is on the iOS board at 5:30, "
            + "ask @sskarz about Qdrant before lunch. ", count: 18).suffix(1_500))
        for (name, text) in [("chat", chat), ("names", names)] {
            var now: [Double] = [], original: [Double] = []
            for i in 0..<41 {
                var start = CACurrentMediaTime()
                _ = FieldVocabulary.extract(before: text, after: "", isDictionaryWord: lookup)
                let a = (CACurrentMediaTime() - start) * 1000
                start = CACurrentMediaTime()
                _ = OriginalFieldVocabulary.extract(before: text, after: "", isDictionaryWord: lookup)
                let b = (CACurrentMediaTime() - start) * 1000
                if i > 0 { now.append(a); original.append(b) }
            }
            now.sort(); original.sort()
            print(String(format: "PERF fieldWords.extract(%@) now median=%.3fms, original median=%.3fms", name,
                         now[now.count / 2], original[original.count / 2]))
        }
    }
}
