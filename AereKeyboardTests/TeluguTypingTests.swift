import UIKit
import XCTest

/// Telugu typed in English letters, alone and beside English (docs/research/telugu.md), with the keyboard's real model and
/// letter table. The English model's build drops every training line that equals a string literal of AereKeyboardTests/*.swift,
/// so literals here are Telugu, single words or mixed text; the test sentences are in Fixtures/telugu-*.tsv.
@MainActor
final class TeluguTypingTests: XCTestCase {
    private static let withEnglish = KeyboardLanguageSettings(enabled: [.english, .telugu], bilingualTyping: true)

    override func setUp() async throws {
        try await super.setUp()
        TypingLanguageEngine.loadsTeluguAtOnce = true
        AppGroupConfig.autocorrectEnabled = true
        AppGroupConfig.autoCapitalizationEnabled = true
        AppGroupConfig.doubleSpacePeriodEnabled = false
        TextPredictionEngine.boundaryPrefetch = false
    }

    override func tearDown() async throws {
        TypingLanguageEngine.loadsTeluguAtOnce = false
        TypingLanguageResources.keepOnly([])
        AppGroupConfig.keyboardLanguages = KeyboardLanguageSettings()
        AppGroupConfig.activeTypingLanguage = nil
        AppGroupConfig.doubleSpacePeriodEnabled = true
        TextPredictionEngine.boundaryPrefetch = true
        try await super.tearDown()
    }

    /// The rows of a fixture, split at tabs.
    static func rows(_ name: String) throws -> [[String]] {
        let url = try XCTUnwrap(Bundle(for: TeluguTypingTests.self).url(forResource: name, withExtension: "tsv"), name)
        return try String(contentsOf: url, encoding: .utf8).split(whereSeparator: \.isNewline).filter { !$0.hasPrefix("#") }
            .map { $0.split(separator: "\t", omittingEmptySubsequences: false).map(String.init) }
    }

    private func router(_ settings: KeyboardLanguageSettings) -> TypingLanguageEngine {
        let router = TypingLanguageEngine(english: TextPredictionEngine())
        router.personal = PersonalLanguage(defaults: nil)
        router.apply(settings, active: settings.primary)
        return router
    }

    private func bar(_ router: TypingLanguageEngine, _ context: String) -> [TextSuggestion] {
        router.suggestions(forContextBeforeInput: context, enabled: true)
    }

    /// No two suggestions are one word (the typed word in quotes aside).
    private func assertOneSpellingEach(_ items: [TextSuggestion], _ context: String, file: StaticString = #filePath, line: UInt = #line) {
        let texts = items.filter { $0.kind != .literal }.map(\.text)
        for (i, a) in texts.enumerated() {
            for b in texts.dropFirst(i + 1) where a.lowercased() != b.lowercased() {
                let bothEnglish = LanguageModel.shared?.contains(a) == true && LanguageModel.shared?.contains(b) == true
                XCTAssertTrue(bothEnglish || TeluguSpelling.offerKey(a) != TeluguSpelling.offerKey(b), "\(a) and \(b) after \(context)", file: file, line: line)
            }
            XCTAssertFalse(texts.dropFirst(i + 1).contains { $0.lowercased() == a.lowercased() }, "\(a) twice after \(context)", file: file, line: line)
        }
    }

    // MARK: Settings, names, layout

    func testNamesAndSettings() throws {
        XCTAssertEqual(KeyboardLanguage.telugu.rawValue, "te-Latn")
        XCTAssertEqual(KeyboardLanguage.telugu.endonym, "Telugu")
        XCTAssertEqual(TypingLanguageSupport.spaceBarName(.telugu), "Telugu")
        XCTAssertEqual(TypingLanguageSupport.shortTag(.telugu), "TE")
        XCTAssertEqual(TypingLanguageSupport.shortTag(.spanish), "ES")
        XCTAssertTrue(TypingLanguageSupport.typingLanguages.contains(.telugu))
        let data = try JSONEncoder().encode(Self.withEnglish)
        XCTAssertEqual(try JSONDecoder().decode(KeyboardLanguageSettings.self, from: data), Self.withEnglish)
        let stored = Data(#"{"enabled":["en","te-Latn"],"bilingualTyping":true,"twoLanguageDictation":false}"#.utf8)
        XCTAssertEqual(try JSONDecoder().decode(KeyboardLanguageSettings.self, from: stored), Self.withEnglish)
        XCTAssertEqual(LanguageModel.resourceName(for: .telugu), "te_Latn")
    }

    func testTeluguIsTypedOnEnglishsKeys() {
        let telugu = TypingLanguageLayout.forLanguage(.telugu)
        XCTAssertEqual(telugu.letterRows, KeyboardLayoutData.letterRows)
        XCTAssertTrue(telugu.hasEnglishShape)
        XCTAssertEqual(telugu.flickLayoutName, "qwerty")
        let keys = Array(KeyboardLayoutData.letterRows.joined()) + Array(KeyboardLayoutData.numberRows.joined())
        for key in keys {
            for on in [false, true] {
                XCTAssertEqual(telugu.alternates(for: key, isUppercased: on, includeTopRowNumbers: on, includeLetterSymbols: on),
                               KeyboardLayoutData.alternates(for: key, isUppercased: on, includeTopRowNumbers: on, includeLetterSymbols: on), key)
            }
            XCTAssertEqual(telugu.topRowDigit(for: key), KeyboardLayoutData.topRowDigitMap[key])
        }
        XCTAssertEqual(TypingLanguageLayout.resolve(primary: .english, partner: .telugu), .english, "nothing on the keys changes")
        XCTAssertEqual(TypingLanguageLayout.resolve(primary: .telugu, partner: .english), telugu)
        XCTAssertEqual(TypingLanguageLayout.resolve(primary: .german, partner: .telugu), TypingLanguageLayout.forLanguage(.german))
        XCTAssertEqual(TypingLanguageLayout.resolve(primary: .telugu, partner: .spanish)
            .alternates(for: "n", isUppercased: false, includeTopRowNumbers: false).prefix(2), ["n", "ñ"])
    }

    func testTheSpaceBarNamesBothLanguages() {
        AppGroupConfig.keyboardLanguages = Self.withEnglish
        AppGroupConfig.activeTypingLanguage = nil
        let vm = KeyboardViewModel()
        vm.documentContextBeforeInputProvider = { "" }
        vm.refreshState(hasFullAccess: true, needsInputModeSwitchKey: true, traits: FieldTraits())
        XCTAssertEqual(vm.spaceBarLabel, "English · Telugu")
        XCTAssertEqual(vm.typingLayout, .english)
    }

    // MARK: Spelling

    func testSoundKeysMatchTheModelBuilders() throws {
        let rows = try Self.rows("telugu-sound-keys")
        XCTAssertGreaterThan(rows.count, 90)
        for row in rows { XCTAssertEqual(TeluguSpelling.soundKey(row[0]), row[1], row[0]) }
    }

    func testSpellingsEndingsAndLetters() throws {
        XCTAssertTrue(TeluguSpelling.isSameWord("vastanu", "Vasthaanu"))
        XCTAssertFalse(TeluguSpelling.isSameWord("vastanu", "vastunna"))
        XCTAssertEqual(TeluguSpelling.otherEndings(of: "chesthunav"), ["chesthunava", "chesthunaru"])
        XCTAssertEqual(TeluguSpelling.otherEndings(of: "chesthunnaavu"), ["chesthunnaava", "chesthunnaaru"])
        for name in ["pranav", "arnav", "vaibhav", "av", "nav"] { XCTAssertEqual(TeluguSpelling.otherEndings(of: name), [], name) }
        let letters = try XCTUnwrap(TeluguLetters.bundled())
        XCTAssertTrue(TeluguSpelling.mayBeSpelling("bayaluderava", of: "bayalderava", letters: letters))
        XCTAssertTrue(TeluguSpelling.mayBeSpelling("vasthaanu", of: "vastanu", letters: letters))
        for (typed, other) in [("nen", "nenu"), ("theeskunnadu", "theskunnadu"), ("perigindo", "perigindi"), ("aindo", "ayindi"),
                                ("manchode", "manchide")] {
            XCTAssertTrue(TeluguSpelling.mayBeSpelling(typed, of: other, letters: letters), typed)
        }
        XCTAssertFalse(TeluguSpelling.mayBeSpelling("wathc", of: "watch", letters: letters), "one sound key, but no Telugu letters")
        XCTAssertFalse(TeluguSpelling.mayBeSpelling("vachadu", of: "vachava", letters: letters), "two letters apart")
        XCTAssertFalse(TeluguSpelling.mayBeSpelling("nenurepu", of: "nenu repu", letters: letters), "a missing space is a slip")
        XCTAssertEqual(TeluguSpelling.stem(of: "Officeki"), "office")
        XCTAssertEqual(TeluguSpelling.stem(of: "friendstho"), "friends")
        for word in ["naku", "wantto", "chestunnav"] { XCTAssertNil(TeluguSpelling.stem(of: word), word) }
        XCTAssertTrue(TeluguSpelling.cutsEnding("office ki"))
        XCTAssertFalse(TeluguSpelling.cutsEnding("repu vastanu"))
        XCTAssertFalse(TeluguSpelling.cutsEnding("want to", orTo: false))
        for word in ["chesthunnava", "vellipothunnav", "matladatha"] { XCTAssertTrue(letters.looksTelugu(word), word) }
        for word in ["wathc", "tomorrwo", "githbu", "lo"] { XCTAssertFalse(letters.looksTelugu(word), word) }
        XCTAssertNil(letters.nats("don't"))
        XCTAssertNil(letters.nats(""))
    }

    /// A doubled letter that makes another word keeps it apart; one that is only spelling doesn't, nor do d and dh.
    func testWordsADoubledLetterTellsApart() {
        for (a, b) in [("vadu", "vaddu"), ("vaadu", "vaddhu"), ("chepa", "cheppa"), ("raadu", "raddu"), ("paalu", "pallu"), ("ani", "anni")] {
            XCTAssertNotEqual(TeluguSpelling.offerKey(a), TeluguSpelling.offerKey(b), "\(a) \(b)")
        }
        for (a, b) in [("vadu", "vaadu"), ("vaddu", "vaddhu"), ("ippudu", "ipudu"), ("undi", "undhi"), ("kada", "kadha"),
                       ("nuvvu", "nuvu"), ("cheppa", "cheppaa")] {
            XCTAssertEqual(TeluguSpelling.offerKey(a), TeluguSpelling.offerKey(b), "\(a) \(b)")
        }
        let router = router(Self.withEnglish)
        XCTAssertEqual(router.distinctSwipedWords(["vaddu", "vadu", "vaadu", "vaddhu"]), ["vaddu", "vadu"])
        XCTAssertEqual(router.distinctSwipedWords(["ippudu", "ipudu", "undi", "undhi"]), ["ippudu", "undi"])
    }

    func testOneSlip() {
        for (typed, word) in [("thinga", "things"), ("songa", "song"), ("personla", "personal"), ("nigt", "night")] {
            XCTAssertTrue(TeluguSpelling.isOneSlip(typed, of: word), typed)
        }
        for (typed, word) in [("movieki", "movie"), ("officeki", "offices"), ("song", "song"), ("abcd", "badc"), ("aab", "a")] {
            XCTAssertFalse(TeluguSpelling.isOneSlip(typed, of: word), typed)
        }
    }

    // MARK: The space bar

    /// In an English sentence a slip that happens to end like a Telugu word is fixed as with English alone, and what English
    /// would offer stays in the bar.
    func testEnglishSlipsThatEndLikeTelugu() {
        let both = router(Self.withEnglish), alone = router(KeyboardLanguageSettings())
        for (before, typed) in [("These are the ", "thinga"), ("I love this ", "songa"), ("How do you ", "feela"),
                                ("This is a ", "personla"), ("That is not ", "normla"), ("What is the ", "totla")] {
            let english = alone.pendingAutocorrect(forContextBeforeInput: before + typed, enabled: true)?.replacement
            XCTAssertNotNil(english, typed)
            XCTAssertEqual(both.pendingAutocorrect(forContextBeforeInput: before + typed, enabled: true)?.replacement, english, typed)
        }
        for text in ["officeki", "movieki", "I will come to the officeki", "We are going to the movieki", "nenu officeki", "nenu movieki"] {
            XCTAssertNil(both.pendingAutocorrect(forContextBeforeInput: text, enabled: true), text)
        }
    }

    /// A word the user took back from a correction twice stays, also when English has it and would change it.
    func testAWordTheUserKeptTwiceStays() throws {
        for active in [KeyboardLanguage.english, .telugu] {
            let router = router(Self.withEnglish)
            router.apply(Self.withEnglish, active: active)
            let text = "Can you call me when you vet"
            XCTAssertEqual(router.pendingAutocorrect(forContextBeforeInput: text, enabled: true)?.replacement, "get", "\(active)")
            let telugu = try XCTUnwrap(router.engine(for: .telugu))
            defer { telugu.forgetWord("vet") }
            for _ in 0..<2 { telugu.learnAndIgnoreWord("vet") }
            XCTAssertTrue(telugu.isLearnedWord("vet"))
            XCTAssertNil(router.pendingAutocorrect(forContextBeforeInput: text, enabled: true), "\(active)")
        }
    }

    /// Every decision of telugu-cases.tsv: spellings stay, English slips are corrected.
    func testDecisions() throws {
        for row in try Self.rows("telugu-cases") {
            let enabled = row[0].split(separator: ",").map { $0 == "te" ? KeyboardLanguage.telugu : .english }
            let router = router(KeyboardLanguageSettings(enabled: enabled, bilingualTyping: true))
            let fix = router.pendingAutocorrect(forContextBeforeInput: row[1], enabled: true)?.replacement
            XCTAssertEqual(fix ?? "=", row[2], "\(row[0]): \(row[1])")
            assertOneSpellingEach(bar(router, row[1]), row[1])
        }
    }

    /// No spelling our own sentences use is changed on the space bar, in English with Telugu.
    func testSpellingsOfTheDevSentencesStay() throws {
        let router = router(Self.withEnglish)
        var changed: [String] = [], words = 0
        for row in try Self.rows("telugu-dev") {
            var context = ""
            for word in row[2].split(separator: " ").map(String.init) {
                context += word
                if word.allSatisfy(\.isLetter), LanguageModel.shared?.contains(word) != true {
                    words += 1
                    if let fix = router.pendingAutocorrect(forContextBeforeInput: context, enabled: true) {
                        changed.append("\(word) > \(fix.replacement)")
                    }
                }
                context += " "
            }
        }
        let line = "TELUGU-SPELLINGS words=\(words) changed=\(changed.count) \(changed.joined(separator: ", "))"
        print(line)
        add(XCTAttachment(string: line))
        XCTAssertGreaterThan(words, 300)
        XCTAssertLessThanOrEqual(Double(changed.count), 0.01 * Double(words), line)
    }

    func testALoneLetterStaysInATeluguSentence() {
        let router = router(Self.withEnglish)
        XCTAssertNil(router.pendingAutocorrect(forContextBeforeInput: "e", enabled: true), "e is a Telugu word")
        XCTAssertNil(router.pendingAutocorrect(forContextBeforeInput: "nenu i", enabled: true))
        XCTAssertEqual(router.pendingAutocorrect(forContextBeforeInput: "i", enabled: true)?.replacement, "I")
    }

    /// A fix of the last two words may put a missing space in, but not cut an ending off or change a Telugu word.
    func testJointFixes() throws {
        let router = router(Self.withEnglish)
        let telugu = try XCTUnwrap(router.engine(for: .telugu)), english = try XCTUnwrap(router.engine(for: .english))
        func allows(_ original: String, _ replacement: String) -> Bool {
            router.allows(RetroactiveCorrection(deleteCount: original.count, replacement: replacement, original: original),
                          telugu: telugu, other: english, lead: telugu, contextBefore: "nenu " + original)
        }
        XCTAssertTrue(allows("repuvastanu bro", "repu vastanu bro"))
        XCTAssertFalse(allows("officeki vastanu", "office ki vastanu"))
        XCTAssertFalse(allows("officeki vastanu", "office vastanu"))
        XCTAssertFalse(allows("repu vasthanu", "repu vastanu"), "another spelling")
    }

    /// Two languages with one reading: the side that won is the one its cost is read from.
    func testTheWinningSidesCostCounts() {
        let auto = [TextSuggestion(text: "xy", kind: .literal), TextSuggestion(text: "xyz", kind: .autocorrect)]
        let out = BilingualMerge.merge(word: "xy", primary: auto, partner: auto, primaryWeight: 0.5, primaryKnows: false,
                                       partnerKnows: false, literalCost: 2) { _, fromPrimary in fromPrimary ? 10 : 1 }
        XCTAssertEqual(out.first { $0.kind == .autocorrect }?.text, "xyz")
    }

    // MARK: Fix

    /// iOS's checkers know no Telugu: a Telugu sentence is never offered ✨ Fix, a mixed one only for its English.
    func testFixLeavesTeluguAlone() {
        let router = router(Self.withEnglish)
        XCTAssertEqual(router.teluguShare(of: "nenu malli malli cheppanu."), .most)
        XCTAssertEqual(router.teluguShare(of: "nenu officeki vasthunnanu"), .most)
        let mixed = "please call me after the meeting repu malli malli"
        XCTAssertEqual(router.teluguShare(of: mixed), .part)
        XCTAssertEqual(self.router(KeyboardLanguageSettings()).teluguShare(of: mixed), .nothing)
        func issues(_ sentence: String, flagged: [String]) -> Int {
            ProofreadPrecheck.issueCount(in: sentence, spellCheck: { _ in flagged }, isKnownWord: { router.isKnownWord($0) },
                                         isForeign: { router.isTeluguWord($0) })
        }
        XCTAssertEqual(issues(mixed, flagged: ["repu", "malli"]), 0)
        XCTAssertEqual(issues(mixed + " chesthunnaava", flagged: ["chesthunnaava"]), 0)
        XCTAssertEqual(issues("please call me tommorow malli", flagged: ["tommorow", "malli"]), 1, "English mistakes still count")
        TypingLanguageEngine.loadsTeluguAtOnce = false
        XCTAssertEqual(self.router(Self.withEnglish).teluguShare(of: mixed), .most, "not told apart yet")
    }

    // MARK: The bar

    /// A sentence starts in the user's spelling as soon as they have one.
    func testSentenceStartsFollowTheUsersSpelling() throws {
        let router = router(KeyboardLanguageSettings(enabled: [.telugu]))
        let word = try XCTUnwrap(bar(router, "").first { $0.text.count >= 3 }?.text.lowercased())
        let own = word + String(word.suffix(1))
        XCTAssertTrue(TeluguSpelling.isSameWord(word, own))
        for _ in 0..<2 { router.notePersonalPair(contextBefore: own + " ") }
        XCTAssertTrue(bar(router, "").contains { $0.text.lowercased() == own }, "\(bar(router, "").map(\.text)) for \(own)")
    }

    func testTheBarFinishesTeluguWords() {
        let router = router(Self.withEnglish)
        let after = bar(router, "Nenu 10 minutes lo vas")
        XCTAssertEqual(after.first?.text, "vas")
        XCTAssertGreaterThanOrEqual(after.count, 2)
        XCTAssertTrue(after.dropFirst().allSatisfy { $0.text.hasPrefix("vas") && $0.kind == .prediction }, "\(after.map(\.text))")
        assertOneSpellingEach(after, "vas")
        // The endings keep the spelling being typed.
        let style = bar(router, "Nuvvu em chesthunav").map(\.text)
        XCTAssertEqual(style, ["chesthunav", "chesthunava", "chesthunaru"])
        let next = bar(router, "Nenu repu ")
        XCTAssertEqual(next.count, 3)
        assertOneSpellingEach(next, "Nenu repu")
        XCTAssertTrue(next.contains { ["office", "vastanu", "vasta", "ravadam"].contains($0.text) }, "\(next.map(\.text))")
    }

    func testTheUsersOwnSpellingWins() {
        let personal = PersonalLanguage(defaults: nil)
        let sound = TeluguSpelling.offerKey("vastunna")
        personal.noteSpelling("vasthunnaa", sound: sound)
        XCTAssertNil(personal.spelling(forSound: sound), "once is not a habit")
        personal.noteSpelling("vasthunnaa", sound: sound)
        personal.noteSpelling("vastunna", sound: sound)
        XCTAssertEqual(personal.spelling(forSound: sound), "vasthunnaa")

        let router = TypingLanguageEngine(english: TextPredictionEngine())
        router.injectedPersonalFactory = { _ in personal }
        router.apply(Self.withEnglish, active: .english)
        let own = bar(router, "Nenu 10 minutes lo vasthu")
        XCTAssertTrue(own.contains { $0.text == "vasthunnaa" }, "\(own.map(\.text))")
        XCTAssertFalse(bar(router, "Nenu 10 minutes lo vast").contains { $0.text == "vastunna" }, "not the other spelling too")
        // What is typed stays: on the way to the user's "vasthanu" the list's "vastanu" is never offered.
        for _ in 0..<2 { personal.noteSpelling("vasthanu", sound: TeluguSpelling.offerKey("vasthanu")) }
        for typed in ["vasth", "vastha", "vasthan"] {
            let offered = bar(router, "Nenu repu " + typed).filter { $0.kind == .prediction }.map(\.text)
            XCTAssertFalse(offered.contains { !$0.hasPrefix(typed) && router.isTeluguWord($0) }, "\(typed): \(offered)")
        }
        XCTAssertTrue(bar(router, "Nenu repu vasthan").contains { $0.text == "vasthanu" })
        // Typing teaches it.
        for _ in 0..<2 { router.notePersonalPair(contextBefore: "nenu repu osthaanu ") }
        XCTAssertEqual(personal.spelling(forSound: TeluguSpelling.offerKey("osthaanu")), "osthaanu")
    }

    /// A model saved before spellings were kept still loads, and spellings are saved.
    func testSpellingsAreStoredBesideAnOlderModel() throws {
        let suite = "telugu-spellings-tests"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set(Data(#"{"rejections":{},"fixCounts":{},"fixes":{},"pairs":{"nenu repu":3}}"#.utf8), forKey: "k")
        let first = PersonalLanguage(defaults: defaults, storageKey: "k")
        XCTAssertEqual(first.nextCounts(after: "nenu"), ["repu": 3])
        for _ in 0..<2 { first.noteSpelling("chala", sound: "cala") }
        first.save()
        XCTAssertEqual(PersonalLanguage(defaults: defaults, storageKey: "k").spelling(forSound: "cala"), "chala")
    }

    func testFewSpellingsAreKeptPerWordAndNeverTheOneJustTypedDropped() {
        let personal = PersonalLanguage(defaults: nil)
        for word in ["a1", "a2", "a3", "a4"] { for _ in 0..<3 { personal.noteSpelling(word, sound: "s") } }
        for _ in 0..<4 { personal.noteSpelling("a5", sound: "s") }
        XCTAssertEqual(personal.spelling(forSound: "s"), "a5")
        for i in 0..<PersonalLanguage.maxSpellings { for _ in 0..<2 { personal.noteSpelling("w\(i)", sound: "w\(i)") } }
        personal.noteSpelling("new", sound: "new") // over the limit: the least used half goes
        personal.noteSpelling("new", sound: "new")
        XCTAssertEqual(personal.spelling(forSound: "new"), "new")
    }

    // MARK: Swipes

    /// Until Telugu is in, a swipe is read as English where English is typed too.
    func testSwipesWhileTeluguLoads() {
        TypingLanguageEngine.loadsTeluguAtOnce = false
        for active in [KeyboardLanguage.english, .telugu] {
            let router = TypingLanguageEngine(english: TextPredictionEngine())
            router.personal = PersonalLanguage(defaults: nil)
            router.apply(Self.withEnglish, active: active)
            let decoders = router.swipeDecoders(contextBefore: "nenu ")
            XCTAssertEqual(decoders.count, 1, "\(active)")
            XCTAssertTrue(decoders.first?.decoder === SwipeDecoder.shared, "\(active)")
        }
    }

    func testSwipedWordsAreOneSpellingEach() {
        let router = router(Self.withEnglish)
        XCTAssertEqual(router.swipeCandidateLimit, 8)
        XCTAssertEqual(router.swipeDecoders(contextBefore: "nenu repu ").count, 2)
        XCTAssertEqual(router.distinctSwipedWords(["vastanu", "vasthanu", "vastunna", "vastaanu", "vasta"]), ["vastanu", "vastunna", "vasta"])
        let english = self.router(KeyboardLanguageSettings())
        XCTAssertEqual(english.swipeCandidateLimit, 3)
        XCTAssertEqual(english.distinctSwipedWords(["to", "too", "tho"]), ["to", "too", "tho"], "English alone is untouched")
    }

    func testTeluguWordsCanBeSwiped() throws {
        let router = router(Self.withEnglish)
        let grid = KeyboardTestLayout.phone.makeGrid()
        var missed: [String] = []
        let words = ["nenu", "chala", "vastanu", "cheppu", "ekkada", "enduku", "repu", "matladu", "bagundi", "chestunnav"]
        for word in words {
            let path = syntheticPath(word, centers: grid.letterKeyCenters)
            let times = path.indices.map { Double($0) * 0.012 }
            let decoder = try XCTUnwrap(router.swipeDecoders(contextBefore: "nenu ").first { $0.decoder !== SwipeDecoder.shared }).decoder
            let read = decoder.decode(path: path, times: times, keyCenters: grid.letterKeyCenters, keyWidth: grid.letterKeyWidth,
                                      prev2: nil, prev1: nil, atSentenceStart: false, limit: 3).map(\.word)
            if !read.contains(where: { TeluguSpelling.isSameWord($0, word) }) { missed.append("\(word): \(read)") }
        }
        XCTAssertLessThanOrEqual(missed.count, 1, missed.joined(separator: "; "))
    }

    // MARK: Loading and letting go

    /// Telugu's files are read on a queue after the keyboard shows; until then nothing is corrected, and hiding drops them.
    func testTeluguLoadsInTheBackgroundAndGoesWhenTheKeyboardHides() async {
        TypingLanguageEngine.loadsTeluguAtOnce = false
        let router = router(Self.withEnglish)
        XCTAssertTrue(router.isWaitingForTelugu)
        XCTAssertNil(router.engine(for: .telugu), "never read where it is first used")
        XCTAssertFalse(router.isBilingual)
        XCTAssertNil(router.pendingAutocorrect(forContextBeforeInput: "repu evening movie wathc", enabled: true))
        router.updateLexicon([(input: "omw", text: "On my way!")])
        await withCheckedContinuation { done in router.loadInBackground { done.resume() } }
        XCTAssertTrue(router.isBilingual)
        XCTAssertNotNil(router.pendingAutocorrect(forContextBeforeInput: "repu evening movie wathc", enabled: true))
        XCTAssertEqual(router.pendingAutocorrect(forContextBeforeInput: "nenu omw", enabled: true)?.replacement, "On my way!",
                       "what was told before it was in")
        if let load = TypingLanguageEngine.lastLoad {
            print(String(format: "TELUGU-LOAD total=%.1fms reading=%.1fms", load.total, load.reading))
        }
        router.releaseBackgroundLanguages()
        XCTAssertTrue(router.isWaitingForTelugu)
        // A load the keyboard hid during is dropped.
        router.loadInBackground { XCTFail("the keyboard hid") }
        router.releaseBackgroundLanguages()
        try? await Task.sleep(nanoseconds: 800_000_000)
        XCTAssertTrue(router.isWaitingForTelugu)
    }

    func testNothingOfTelugusLoadsWithoutIt() async {
        TypingLanguageEngine.loadsTeluguAtOnce = false
        for settings in [KeyboardLanguageSettings(), KeyboardLanguageSettings(enabled: [.english, .spanish]),
                         KeyboardLanguageSettings(enabled: [.english, .telugu], bilingualTyping: false)] {
            let router = router(settings)
            XCTAssertFalse(router.isWaitingForTelugu, "\(settings.enabled)")
            router.loadInBackground { XCTFail("\(settings.enabled) needs no Telugu") }
        }
        try? await Task.sleep(nanoseconds: 500_000_000)
    }

    /// English beside Telugu before it is in, and after it goes: no English word is learned from a Telugu sentence.
    func testNothingIsLearnedWhileTeluguIsMissing() throws {
        TypingLanguageEngine.loadsTeluguAtOnce = false
        let router = router(Self.withEnglish)
        for _ in 0..<3 {
            router.notePersonalPair(contextBefore: "nenu repu ")
            router.notePersonalFix(typed: "vastnu", picked: "vastanu")
            router.learnAndIgnoreWord("zqvastanu")
        }
        XCTAssertTrue(try XCTUnwrap(router.engine(for: .english)).isIgnoredForTesting("zqvastanu"), "kept as typed meanwhile")
        router.isPrivate = true
        router.learnAndIgnoreWord("zqsecret")
        router.isPrivate = false
        XCTAssertFalse(try XCTUnwrap(router.engine(for: .english)).isIgnoredForTesting("zqsecret"), "nothing in a private field")
        XCTAssertFalse(router.learnWordNow("zqvastanu"))
        XCTAssertFalse(router.isLearnedWord("zqvastanu"))
        XCTAssertEqual(router.personal.nextCounts(after: "nenu"), [:])
        XCTAssertNil(router.personal.fix(for: "vastnu"))
    }

    private func waitUntil(_ what: String, _ condition: () -> Bool) async {
        let deadline = Date().addingTimeInterval(5)
        while !condition(), Date() < deadline { try? await Task.sleep(nanoseconds: 30_000_000) }
        XCTAssertTrue(condition(), what)
    }

    /// On the Duo `viewDidAppear` can be late or never come: Telugu loads all the same.
    func testTeluguLoadsWithoutViewDidAppear() async {
        TypingLanguageEngine.loadsTeluguAtOnce = false
        AppGroupConfig.keyboardLanguages = Self.withEnglish
        AppGroupConfig.activeTypingLanguage = nil
        let controller = KeyboardViewController()
        controller.loadViewIfNeeded()
        controller.beginAppearanceTransition(true, animated: false) // viewWillAppear alone, and no window
        let model = controller.viewModelForTesting
        XCTAssertTrue(model.isWaitingForLanguages, "nothing is read before the first frame")
        await waitUntil("loaded without viewDidAppear") { !model.isWaitingForLanguages }
        controller.endAppearanceTransition()
        controller.beginAppearanceTransition(false, animated: false)
        controller.endAppearanceTransition()
        await waitUntil("gone when it hides") { model.isWaitingForLanguages }
    }

    func testAKeyPressStartsTheLoadToo() async {
        TypingLanguageEngine.loadsTeluguAtOnce = false
        AppGroupConfig.keyboardLanguages = Self.withEnglish
        AppGroupConfig.activeTypingLanguage = nil
        var text = ""
        let vm = KeyboardViewModel()
        vm.insertTextHandler = { text.append($0) }
        vm.documentContextBeforeInputProvider = { text }
        vm.refreshState(hasFullAccess: true, needsInputModeSwitchKey: true, traits: FieldTraits())
        XCTAssertTrue(vm.isWaitingForLanguages)
        vm.handleCharacterTap("n")
        await waitUntil("loaded by the first key") { !vm.isWaitingForLanguages }
        vm.releaseLanguagesAfterHiding()
    }

    func testASwipeStartsTheLoadToo() async {
        TypingLanguageEngine.loadsTeluguAtOnce = false
        AppGroupConfig.keyboardLanguages = Self.withEnglish
        AppGroupConfig.activeTypingLanguage = nil
        var text = ""
        let vm = KeyboardViewModel()
        vm.insertTextHandler = { text.append($0) }
        vm.documentContextBeforeInputProvider = { text }
        vm.refreshState(hasFullAccess: true, needsInputModeSwitchKey: true, traits: FieldTraits())
        XCTAssertTrue(vm.isWaitingForLanguages)
        let grid = KeyboardTestLayout.phone.makeGrid()
        vm.handleSwipe(path: syntheticPath("hello", centers: grid.letterKeyCenters), keyPositions: grid.letterKeyCenters.mapValues { [$0] },
                       keyWidth: grid.letterKeyWidth)
        await waitUntil("loaded by the first swipe") { !vm.isWaitingForLanguages }
        vm.flushPendingSwipe()
        vm.releaseLanguagesAfterHiding()
    }

    /// The Duo can show the keyboard's view with no appearance callback at all.
    func testTeluguLoadsWithoutViewWillAppear() async throws {
        TypingLanguageEngine.loadsTeluguAtOnce = false
        AppGroupConfig.keyboardLanguages = Self.withEnglish
        AppGroupConfig.activeTypingLanguage = nil
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        let controller = KeyboardViewController()
        window.isHidden = false
        window.addSubview(controller.view)
        controller.view.frame = window.bounds
        let model = controller.viewModelForTesting
        XCTAssertTrue(model.isWaitingForLanguages, "nothing is read before the first frame")
        await waitUntil("loaded without viewWillAppear") { !model.isWaitingForLanguages }
        controller.view.removeFromSuperview()
        window.isHidden = true
        model.releaseLanguagesAfterHiding()
    }

    /// Hiding while the files are read leaves nothing of them, the user's Telugu store included.
    func testHidingDuringTheLoadLeavesNothing() async {
        TypingLanguageEngine.loadsTeluguAtOnce = false
        let code = KeyboardLanguage.telugu.rawValue
        PersonalLanguage.releaseLanguageStore(code)
        let router = TypingLanguageEngine(english: TextPredictionEngine())
        router.apply(Self.withEnglish, active: .english)
        router.loadInBackground { XCTFail("the keyboard hid") }
        router.releaseBackgroundLanguages()
        try? await Task.sleep(nanoseconds: 1_000_000_000)
        XCTAssertTrue(router.isWaitingForTelugu)
        XCTAssertFalse(PersonalLanguage.holdsLanguageStore(code))
    }
}

// MARK: - Typing replays

extension TypingLanguagesTests {
    private func useTelugu() throws {
        TypingLanguageResources.overrides = [:]
        TypingLanguageResources.overrides[.telugu] = try XCTUnwrap(TypingLanguageResources.read(.telugu), "te_Latn.kbdict isn't bundled")
    }

    private func total(_ sentences: [String], _ settings: KeyboardLanguageSettings, _ name: String) throws -> ReplayResult {
        var total = ReplayResult()
        for seed: UInt64 in [23, 24, 25] {
            let r = try replay(sentences, settings: settings, seed: seed, otherModels: [.telugu: XCTUnwrap(TypingLanguageResources.load(.telugu)).model])
            total.words += r.words; total.errors += r.errors; total.accentOnlyErrors += r.accentOnlyErrors
            total.rawErrors += r.rawErrors; total.falseCorrections += r.falseCorrections
            total.cleanWords += r.cleanWords; total.crossLanguageCorrections += r.crossLanguageCorrections
            total.wrongWords.merge(r.wrongWords) { a, _ in a }
        }
        let line = "TELUGU-TYPING set=\(name) \(total)"
        print(line)
        add(XCTAttachment(string: line))
        return total
    }

    /// Sentences of telugu-<set>.tsv that a tap replay can type (letters and spaces).
    private func sentences(_ set: String, _ kinds: Set<String>) throws -> [String] {
        try TeluguTypingTests.rows("telugu-" + set).filter { kinds.contains($0[0]) }.map { row in
            row[2].split(separator: " ").map { $0.filter { $0.isLetter || $0 == "'" } }.filter { !$0.isEmpty }.joined(separator: " ")
        }
    }

    func testTeluguAloneReplay() throws {
        try useTelugu()
        let r = try total(sentences("dev", ["te"]), KeyboardLanguageSettings(enabled: [.telugu]), "dev telugu alone")
        XCTAssertLessThan(r.errors, r.rawErrors, "\(r)")
        XCTAssertLessThanOrEqual(Double(r.falseCorrections), 0.03 * Double(r.cleanWords), "\(r)")
    }

    func testTeluguMixedReplay() throws {
        try useTelugu()
        let mixed = try sentences("dev", ["bi-te", "en-in-te"])
        XCTAssertGreaterThanOrEqual(mixed.count, 40)
        let on = try total(mixed, KeyboardLanguageSettings(enabled: [.english, .telugu], bilingualTyping: true), "dev mixed en+te")
        let off = try total(mixed, KeyboardLanguageSettings(), "dev mixed english only")
        XCTAssertLessThan(on.falseCorrections * 4, off.falseCorrections, "Telugu words stay: \(on) / \(off)")
        XCTAssertLessThan(on.errors, on.rawErrors, "\(on)")
        XCTAssertLessThanOrEqual(Double(on.falseCorrections), 0.02 * Double(on.cleanWords), "\(on)")
    }

    /// English sentences with Telugu enabled too: the typos are still corrected nearly as often.
    func testEnglishSentencesWithTeluguOn() throws {
        try useTelugu()
        let english = Array(EvalCorpus.dev400.prefix(80))
        let on = try total(english, KeyboardLanguageSettings(enabled: [.english, .telugu], bilingualTyping: true), "dev400 en+te")
        let alone = try total(english, KeyboardLanguageSettings(), "dev400 english only")
        // Which words Telugu costs, and which it saves: common ones matter most.
        let lost = on.wrongWords.filter { alone.wrongWords[$0.key] == nil }.values.sorted()
        let saved = alone.wrongWords.filter { on.wrongWords[$0.key] == nil }.values.sorted()
        print("TELUGU-ENGLISH lost=\(lost.count): \(lost.joined(separator: ", "))")
        print("TELUGU-ENGLISH saved=\(saved.count): \(saved.joined(separator: ", "))")
        let fixedOn = Double(on.rawErrors - on.errors), fixedAlone = Double(alone.rawErrors - alone.errors)
        XCTAssertGreaterThan(fixedOn, 0.97 * fixedAlone, "\(on) / \(alone)") // measured: 0.984
        XCTAssertLessThanOrEqual(on.falseCorrections, alone.falseCorrections + 3, "\(on) / \(alone)")
    }

    /// The part of the sentences nobody tuned on. Run once, at the end: `TEST_RUNNER_TELUGU_FINAL=1`. Numbers only.
    func testTeluguFinalSentences() throws {
        guard ProcessInfo.processInfo.environment["TELUGU_FINAL"] == "1" else { throw XCTSkip("once, at the end: TEST_RUNNER_TELUGU_FINAL=1") }
        try useTelugu()
        let both = KeyboardLanguageSettings(enabled: [.english, .telugu], bilingualTyping: true)
        _ = try total(sentences("test", ["te"]), KeyboardLanguageSettings(enabled: [.telugu]), "final telugu alone")
        _ = try total(sentences("test", ["te"]), both, "final telugu en+te")
        _ = try total(sentences("test", ["bi-te", "en-in-te"]), both, "final mixed en+te")
        _ = try total(sentences("test", ["bi-te", "en-in-te"]), KeyboardLanguageSettings(), "final mixed english only")
    }

    // MARK: Memory

    /// English alone, then English with Telugu at rest, the most while typing and swiping, and after hiding. Alone in a fresh
    /// process: `TEST_RUNNER_MEMORY_PROBE=1`.
    func testTeluguMemoryProbe() async throws {
        guard ProcessInfo.processInfo.environment["MEMORY_PROBE"] == "1" else {
            throw XCTSkip("run alone in a fresh process: TEST_RUNNER_MEMORY_PROBE=1")
        }
        TypingLanguageResources.overrides = [:]
        // The probe types into the shared stores, as the keyboard does: nothing of it stays.
        PersonalLanguage.forgetIfResetInTheApp()
        defer {
            AppGroupConfig.clearLearnedWords()
            PersonalLanguage.forgetIfResetInTheApp()
        }
        func settle() async { try? await Task.sleep(nanoseconds: 2_000_000_000) }
        var text = "", peak = 0.0
        func sample() { peak = max(peak, PerformanceBenchmarks.vmInfoMB().footprint) }
        func keyboard(_ settings: KeyboardLanguageSettings) -> KeyboardViewModel {
            AppGroupConfig.keyboardLanguages = settings
            AppGroupConfig.activeTypingLanguage = nil
            text = ""
            let vm = KeyboardViewModel()
            vm.insertTextHandler = { text.append($0) }
            vm.deleteBackwardHandler = { if !text.isEmpty { text.removeLast() } }
            vm.documentContextBeforeInputProvider = { text }
            vm.documentContextAfterInputProvider = { "" }
            vm.hasTextProvider = { !text.isEmpty }
            vm.postProcessorProvider = { nil }
            vm.refreshState(hasFullAccess: true, needsInputModeSwitchKey: true, traits: FieldTraits())
            vm.loadLanguagesAfterAppearing()
            return vm
        }
        let grid = KeyboardTestLayout.phone.makeGrid()
        func use(_ vm: KeyboardViewModel, _ sentences: [String]) async {
            for sentence in sentences {
                text = ""
                for ch in sentence {
                    if ch == " " { vm.handleSpaceTap() } else { vm.handleCharacterTap(String(ch)) }
                    vm.refreshSuggestionsImmediate()
                }
                vm.handleSpaceTap()
                sample()
                for word in sentence.lowercased().split(separator: " ").prefix(4) where word.count > 2 && word.allSatisfy({ $0.isLetter && $0.isASCII }) {
                    let path = syntheticPath(String(word), centers: grid.letterKeyCenters)
                    vm.handleSwipe(path: path, times: path.indices.map { Double($0) * 0.012 }, keyPositions: grid.letterKeyPositions, keyWidth: grid.letterKeyWidth)
                    SwipeDecoder.queue.sync {}
                    await Task.yield()
                    sample()
                }
            }
        }
        let englishSentences = Array(EvalCorpus.dev400.prefix(40)), mixed = try sentences("dev", ["te", "bi-te"])
        var fields: [String] = []
        for (name, settings, sentences) in [("english", KeyboardLanguageSettings(), englishSentences),
                                            ("telugu", KeyboardLanguageSettings(enabled: [.english, .telugu]), mixed)] {
            let vm = keyboard(settings)
            await settle()
            fields.append(String(format: "%@_rest=%.2f", name, PerformanceBenchmarks.vmInfoMB().footprint))
            peak = 0
            await use(vm, sentences)
            await settle()
            fields.append(String(format: "%@_peak=%.2f %@_after=%.2f", name, peak, name, PerformanceBenchmarks.vmInfoMB().footprint))
            vm.saveTypingLanguageModels()
            vm.releaseLanguagesAfterHiding()
            await settle()
            fields.append(String(format: "%@_hidden=%.2f", name, PerformanceBenchmarks.vmInfoMB().footprint))
        }
        print("MEMPROBE-TELUGU " + fields.joined(separator: " "))
    }
}
