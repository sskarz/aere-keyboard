import UIKit
import XCTest

/// Names and the person's own words in swipes (`SwipeExtraWords`): they can be swiped, stay as they went in, and don't take the
/// place of ordinary words. Every contact here is made up.
@MainActor
final class SwipeNamesTests: XCTestCase {
    private var buffer = ""
    private var vm: KeyboardViewModel!
    private var personal: PersonalLanguage!
    private var languages: KeyboardLanguageSettings!

    override func setUp() async throws {
        try await super.setUp()
        AppGroupConfig.clearLearnedWords()
        AppGroupConfig.autocorrectEnabled = true
        AppGroupConfig.autoCapitalizationEnabled = true
        AppGroupConfig.slideToTypeEnabled = true
        languages = AppGroupConfig.keyboardLanguages
        SwipeNetwork.shared.prewarm()
        start()
    }

    override func tearDown() async throws {
        AppGroupConfig.keyboardLanguages = languages
        AppGroupConfig.activeTypingLanguage = nil
        AppGroupConfig.clearLearnedWords()
        vm = nil
        try await super.tearDown()
    }

    private func start() {
        buffer = ""
        vm = KeyboardViewModel()
        personal = PersonalLanguage(defaults: nil)
        vm.usePersonalLanguage(personal)
        vm.insertTextHandler = { [unowned self] in buffer.append($0) }
        vm.deleteBackwardHandler = { [unowned self] in if !buffer.isEmpty { buffer.removeLast() } }
        vm.documentContextBeforeInputProvider = { [unowned self] in buffer }
        vm.documentContextAfterInputProvider = { "" }
        vm.hasTextProvider = { [unowned self] in !buffer.isEmpty }
        vm.refreshState(hasFullAccess: false, needsInputModeSwitchKey: false, traits: FieldTraits(autocapitalizationType: .none))
    }

    private func start(in language: KeyboardLanguage) {
        AppGroupConfig.keyboardLanguages = KeyboardLanguageSettings(enabled: [.english, language], bilingualTyping: false)
        start()
        vm.setTypingLanguage(language)
        XCTAssertEqual(vm.typingLanguage, language)
        vm.usePersonalLanguage(personal)
    }

    private func contacts(_ names: [String]) {
        vm.updateLexicon(names.map { (input: $0, text: $0) })
        SwipeVocabulary.buildQueue.sync {} // built, however slow this machine is
    }

    private func extras(_ vocabulary: SwipeVocabulary, _ decoders: [SwipeDecoder]) -> [SwipeExtraWords] {
        vocabulary.prepare(for: decoders.map(\.model))
        SwipeVocabulary.buildQueue.sync {}
        return SwipeDecoder.queue.sync { vocabulary.extras(for: decoders) }
    }

    private func written(_ table: SwipeWordTable?) -> [String] { table.map { t in (0..<t.count).map(t.written) } ?? [] }

    private func swipe(_ word: String) {
        let grid = KeyboardTestLayout.phone.makeGrid()
        let letters = String(decoding: SwipeWordTable.letters(of: word) ?? [], as: UTF8.self)
        let path = syntheticPath(letters, centers: grid.letterKeyCenters)
        vm.handleSwipe(path: path, times: path.indices.map { Double($0) * 0.012 }, keyPositions: grid.letterKeyPositions,
                       keyWidth: grid.letterKeyWidth)
        vm.flushPendingSwipe()
    }

    private func read(_ word: String, extra: SwipeExtraWords?, prev1: String? = nil, jitter: CGFloat = 0,
                      decoder: SwipeDecoder) -> [SwipeDecoder.Candidate] {
        let grid = KeyboardTestLayout.phone.makeGrid()
        let letters = String(decoding: SwipeWordTable.letters(of: word) ?? [], as: UTF8.self)
        let path = syntheticPath(letters, centers: grid.letterKeyCenters, jitter: jitter * grid.letterKeyWidth)
        return decoder.decode(path: path, times: path.indices.map { Double($0) * 0.012 }, keyCenters: grid.letterKeyCenters,
                              keyWidth: grid.letterKeyWidth, prev1: prev1, extra: extra)
    }

    private func english() throws -> SwipeDecoder {
        SwipeNetwork.shared.prewarm()
        return try XCTUnwrap(SwipeDecoder.shared)
    }

    // MARK: Each kind of word

    func testAContactsNameCanBeSwiped() {
        contacts(["Quillon", "Brindlemarsh"])
        buffer = "ask"
        swipe("Quillon")
        XCTAssertEqual(buffer, "ask Quillon")
        swipe("Brindlemarsh")
        XCTAssertEqual(buffer, "ask Quillon Brindlemarsh")
    }

    func testWithoutTheContactItIsAnotherWord() {
        swipe("Quillon")
        XCTAssertNotEqual(buffer, "Quillon")
    }

    func testAccentsAndCapitalsAreKept() {
        contacts(["Zoë", "Íñigo", "McKendrow", "O’Hanrallan", "Anne-Marit"])
        buffer = "ask"
        for name in ["Zoë", "Íñigo", "McKendrow", "O’Hanrallan", "Anne-Marit"] {
            buffer = "ask"
            swipe(name)
            XCTAssertEqual(buffer, "ask \(name)")
        }
    }

    func testMyWordsAndLearnedWordsCanBeSwiped() throws {
        let decoder = try english()
        let vocabulary = SwipeVocabulary()
        vocabulary.setAdded(["kubectl", "Aerekey"])
        vocabulary.setLearned([["blorpish"]])
        let extra = self.extras(vocabulary, [decoder])[0]
        for word in ["kubectl", "Aerekey", "blorpish"] {
            XCTAssertEqual(read(word, extra: extra, prev1: "the", decoder: decoder).first?.word, word)
        }
    }

    /// "Annemarie" is a dictionary's word: My Words' spelling takes its place, and typing still knows the two parts.
    func testADoubleNameInMyWordsIsSwipedWhole() throws {
        let decoder = try english()
        var words = DictationVocabulary()
        words.terms = [VocabularyTerm(written: "Anne-Marie")]
        XCTAssertEqual(words.knownWords, ["anne", "marie"])
        let vocabulary = SwipeVocabulary()
        vocabulary.setAdded(words.swipeWords)
        let extra = self.extras(vocabulary, [decoder])[0]
        for word in ["Anne-Marie", "Marie"] {
            XCTAssertEqual(read(word, extra: extra, prev1: "ask", decoder: decoder).first?.word, word)
        }
    }

    func testBundledNamesCanBeSwiped() throws {
        let names = try XCTUnwrap(SwipeWordTable.names, "names.kbnames is bundled")
        XCTAssertEqual(names.count, 20_000)
        XCTAssertLessThan(names.byteCount, 500_000)
        for name in ["Keith", "Danny", "Hailey", "McKenna", "O'Leary"] {
            buffer = "ask"
            swipe(name)
            XCTAssertEqual(buffer, "ask \(name)")
        }
        // The path of "any", which is meant far more often: the name is in the bar.
        buffer = "ask"
        swipe("Amy")
        XCTAssertEqual(buffer, "ask any")
        XCTAssertTrue(vm.suggestions.contains { $0.text == "Amy" })
    }

    func testShiftAndCapsLockWorkAsForOtherWords() {
        contacts(["McKendrow"])
        vm.handleShiftTap()
        vm.handleShiftTap()
        XCTAssertEqual(vm.shiftState, .capsLock)
        swipe("McKendrow")
        XCTAssertEqual(buffer, "MCKENDROW")
    }

    // MARK: Staying as it went in

    func testASwipedNameSurvivesSpacePunctuationAndReturn() {
        for name in ["Quillon", "Zoë", "Keith", "Kaitlyn", "Mateo"] {
            for after in [" ", ".", ",", "\n"] {
                start()
                contacts(["Quillon", "Zoë"])
                buffer = "ask"
                swipe(name)
                XCTAssertEqual(buffer, "ask \(name)")
                XCTAssertFalse(vm.suggestions.contains { $0.kind == .autocorrect }, "\(name)")
                switch after {
                case " ": vm.handleSpaceTap()
                case "\n":
                    vm.handleReturnTap()
                    vm.flushPendingEdits()
                default: vm.handleCharacterTap(after)
                }
                XCTAssertEqual(buffer, "ask \(name)\(after)")
                guard after == " " else { continue }
                // Nor does the next word change it.
                for letter in "tomorow" { vm.handleCharacterTap(String(letter)) }
                vm.handleSpaceTap()
                XCTAssertTrue(buffer.hasPrefix("ask \(name) "), buffer)
            }
        }
    }

    /// The rule itself, where a capital in the middle of a sentence or the lexicon doesn't already protect the word: a slip that
    /// is corrected when the keyboard hasn't noted it as swiped, at a sentence's start, in lower case, and in German.
    func testASwipedWordNoDictionaryHasIsLeftAlone() {
        for (language, before, word) in [(KeyboardLanguage.english, "", "Helo"), (.english, "ask", "helo"), (.english, "Hi.", "Helo"),
                                         (.german, "", "Nciht"), (.german, "das ist", "nciht")] {
            for after in [" ", ".", ",", "\n"] {
                for isNoted in [true, false] {
                    if language == .english { start() } else { start(in: language) }
                    buffer = before
                    vm.commitSwipe(words: [word])
                    let swiped = before.isEmpty ? word : "\(before) \(word)"
                    XCTAssertEqual(buffer, swiped)
                    if !isNoted {
                        vm.keysApplyIncognito(true) // forgets it
                        vm.keysApplyIncognito(false)
                    }
                    vm.refreshSuggestionsImmediate()
                    let isOffered = vm.suggestions.contains { $0.kind == .autocorrect }
                    switch after {
                    case " ": vm.handleSpaceTap()
                    case "\n":
                        vm.handleReturnTap()
                        vm.flushPendingEdits()
                    default: vm.handleCharacterTap(after)
                    }
                    if isNoted {
                        XCTAssertFalse(isOffered, "\(language) \(swiped)")
                        XCTAssertEqual(buffer, swiped + after)
                    } else {
                        XCTAssertNotEqual(buffer, swiped + after, "the control: without the rule it is corrected")
                    }
                }
            }
        }
    }

    /// The bar's other reading takes the place of the whole swiped word, hyphens and French elisions included, and stays too.
    func testAnotherReadingReplacesTheWholeSwipedWord() {
        for swiped in ["Anne-Marit", "Winston-Salem", "Port-au-Prince", "O'Hanrallan"] {
            start()
            buffer = "ask"
            vm.commitSwipe(words: [swiped, "Helo"])
            vm.applySuggestion(vm.suggestions[0])
            XCTAssertEqual(buffer, "ask Helo ")
        }
        start(in: .french)
        buffer = "avec"
        vm.commitSwipe(words: ["D'Angelo", "Danielo"])
        vm.applySuggestion(vm.suggestions[0])
        XCTAssertEqual(buffer, "avec Danielo ")
        // Only the swipe's own readings: a word the bar offers for what stands there replaces that.
        start()
        buffer = "ask"
        vm.commitSwipe(words: ["Anne-Marit", "Helo"])
        vm.applySuggestion(TextSuggestion(text: "Marital", kind: .prediction))
        XCTAssertEqual(buffer, "ask Anne-Marital ")
    }

    func testANamePickedFromTheBarIsLeftAloneToo() {
        for isPicked in [true, false] {
            start()
            vm.commitSwipe(words: ["hello", "Helo"])
            if isPicked {
                vm.applySuggestion(vm.suggestions[0])
                XCTAssertEqual(buffer, "Helo ")
                vm.beginDeletePress() // back onto the word
                vm.endDeletePress()
            } else {
                buffer = "Helo"
            }
            XCTAssertEqual(buffer, "Helo")
            vm.refreshSuggestionsImmediate()
            XCTAssertEqual(vm.suggestions.contains { $0.kind == .autocorrect }, !isPicked)
        }
    }

    // MARK: Ordinary words come first

    /// Common words whose path is that of a name or close to one, also swiped loosely, with every name in the way.
    func testCommonWordsStillWin() throws {
        let decoder = try english()
        let extra = SwipeVocabulary.build(["Thé", "Wass", "Annd", "Hav", "Goode", "Wille", "Tow", "Frm", "Yoo", "Thees", "Hombe"],
                                          learned: [], models: [decoder.model], names: SwipeWordTable.names)[0]
        let words = ["the", "was", "and", "have", "good", "will", "two", "from", "you", "these", "home", "it", "also", "what", "this",
                     "that", "with", "when", "love", "like", "time", "going", "really", "because", "about", "would", "there"]
        for jitter: CGFloat in [0, 0.15, 0.25] {
            for word in words {
                let before = read(word, extra: nil, prev1: "and", jitter: jitter, decoder: decoder).first?.word
                let after = read(word, extra: extra, prev1: "and", jitter: jitter, decoder: decoder).first?.word
                XCTAssertEqual(after, before, "\(word) at \(jitter)")
            }
        }
    }

    /// Without names or own words, words and scores are those from before there were any.
    func testAnEmptyLexiconChangesNothing() throws {
        let decoder = try english()
        for word in ["hello", "keyboard", "the", "quick", "people"] {
            let before = read(word, extra: nil, decoder: decoder)
            XCTAssertEqual(read(word, extra: SwipeExtraWords(), decoder: decoder), before)
            XCTAssertFalse(before.isEmpty)
        }
        let empty = SwipeVocabulary.build([], learned: [], models: [decoder.model], names: nil)[0]
        XCTAssertTrue(empty.isEmpty)
    }

    // MARK: Two languages

    func testAWordOfYoursCountsOnceInTwoLanguages() throws {
        let english = try english()
        let portuguese = try XCTUnwrap(TypingLanguageResources.load(.portuguese)?.swipeDecoder)
        let vocabulary = SwipeVocabulary()
        vocabulary.setLexicon([("Quillon", "Quillon"), ("Obrigado", "Obrigado")])
        let extras = self.extras(vocabulary, [english, portuguese])
        XCTAssertEqual(extras[0].own?.count, 1, "Portuguese has the other")
        XCTAssertNil(extras[1].own)
        XCTAssertNil(extras[1].names, "the bundled names are English's")
        // The likelier language changes from word to word: the same table goes along.
        let turned = SwipeDecoder.queue.sync { vocabulary.extras(for: [portuguese, english]) }
        XCTAssertTrue(turned[0].own === extras[0].own)
        XCTAssertNil(turned[1].own)
        XCTAssertNotNil(turned[1].names)
    }

    func testASwipedNameIsNotDoubledInTwoLanguages() {
        AppGroupConfig.keyboardLanguages = KeyboardLanguageSettings(enabled: [.english, .portuguese], bilingualTyping: true)
        start()
        contacts(["Quillon"])
        swipe("Quillon")
        XCTAssertEqual(buffer, "Quillon")
        XCTAssertFalse(vm.suggestions.contains { $0.text.lowercased() == "quillon" })
    }

    // MARK: What goes into the table

    func testPhrasesAreSplitAndShortcutsLeftOut() throws {
        XCTAssertEqual(SwipeVocabulary.words(in: "Anne-Marit O'Hanrallan (work)"), ["Anne-Marit", "Anne", "Marit", "O'Hanrallan", "work"])
        XCTAssertEqual(SwipeVocabulary.words(in: "quillon@example.com 555-0100 🎾"), [])
        let decoder = try english()
        let vocabulary = SwipeVocabulary()
        vocabulary.setLexicon([("omw", "Onmywayish"), ("Quillon Vantreek", "Quillon Vantreek")])
        let own = try XCTUnwrap(self.extras(vocabulary, [decoder])[0].own)
        XCTAssertEqual(Set((0..<own.count).map(own.written)), ["Quillon", "Vantreek"])
    }

    /// The dictionary's words are left to it. Its own names come out as the person writes them.
    func testWordsTheDictionaryHasAreLeftToIt() throws {
        let decoder = try english()
        let extra = SwipeVocabulary.build(["Will", "Paul", "Thé"], learned: [], models: [decoder.model], names: nil)[0]
        let own = extra.own.map { table in (0..<table.count).map(table.written) }
        XCTAssertEqual(own, ["Thé"], "not the dictionary's “the”")
        XCTAssertEqual(Array(extra.known.values), ["Paul"], "“will” is a word first")
    }

    /// My Words are written as they stand there, contacts as they are when that says something about the name.
    func testWhichSpellingIsTyped() throws {
        let model = try english().model
        func own(_ lexicon: [String], added: [String] = [], learned: Set<String> = []) -> [String] {
            written(SwipeVocabulary.build(lexicon, added: added, learned: [learned], models: [model], names: SwipeWordTable.names)[0].own)
        }
        XCTAssertEqual(own(["Mckendrow"], added: ["McKendrow"]), ["McKendrow"])
        XCTAssertEqual(own(["McKendrow"], learned: ["mckendrow"]), ["McKendrow"])
        XCTAssertEqual(own(["MCKENNA"]), ["McKenna"], "the bundled spelling")
        XCTAssertEqual(own(["mckenna"]), ["McKenna"])
        XCTAssertEqual(own(["McKenna"], added: ["MckennA"]), ["MckennA"])
        XCTAssertEqual(own([], learned: ["mckenna"]), ["McKenna"])
        let paul = SwipeVocabulary.build(["PAUL"], learned: [], models: [model], names: nil)[0]
        XCTAssertNil(paul.own)
        XCTAssertEqual(Array(paul.known.values), ["Paul"], "the dictionary's spelling")
    }

    /// A dictionary can have a name both with and without its accent. Both come out as the person writes it, unless they know both.
    func testAnAccentedNameKeepsItsAccentWhereTheDictionaryHasBoth() throws {
        let model = try XCTUnwrap(TypingLanguageResources.load(.portuguese)?.swipeDecoder).model
        let plain = try XCTUnwrap(model.wordID("Garcia")), accented = try XCTUnwrap(model.wordID("García"))
        func known(_ names: [String]) -> [LanguageModel.WordID: String] {
            SwipeVocabulary.build(names, learned: [], models: [model], names: nil)[0].known
        }
        XCTAssertEqual(known(["García"]), [plain: "García", accented: "García"])
        XCTAssertEqual(known(["García", "Garcia"]), [plain: "Garcia", accented: "García"])
    }

    /// "I'm" has a capital, but isn't another way to write the name Im; nor is "William's" one of Williams.
    func testANameDoesNotTakeAnOrdinaryWordsPlace() throws {
        let model = try english().model
        let names = ["Im", "Ive", "Ill", "Id", "Williams", "Thé"]
        let known = SwipeVocabulary.build(names, learned: [], models: [model], names: nil)[0].known
        for word in ["I'm", "I've", "I'll", "I'd", "William's", "the"] {
            if let id = model.wordID(word) { XCTAssertNil(known[id], word) }
        }
    }

    func testNoBundledNameIsASlipTheKeyboardCorrects() throws {
        let names = try XCTUnwrap(SwipeWordTable.names)
        for slip in Array(TextPredictionEngine.unconditionalFixes.keys) + Array(TextPredictionEngine.brandTypoFixes.keys) {
            guard let letters = SwipeWordTable.letters(of: slip) else { continue }
            XCTAssertNil(names.written(letters: letters), slip)
        }
    }

    func testATableReadsBackAsItWasBuilt() throws {
        let words = ["Quillon", "José", "kubectl", "McKendrow", "Aa", "O'Hanrallan", "Quillan"]
        let table = try XCTUnwrap(SwipeWordTable.build(words.enumerated().map { ($0.element, Float($0.offset)) }))
        var found: [String: Float] = [:]
        for first in 0..<26 {
            for last in 0..<26 {
                table.forEach(first: first, last: last) { i, letters, n in
                    let word = table.written(i)
                    XCTAssertEqual(SwipeWordTable.letters(of: word), Array(UnsafeBufferPointer(start: letters, count: n)))
                    found[word] = table.rarity(i)
                }
            }
        }
        XCTAssertEqual(found.count, words.count)
        for (i, word) in words.enumerated() { XCTAssertEqual(try XCTUnwrap(found[word]), Float(i), accuracy: 0.03, word) }
    }

    func testADamagedTableIsRefused() throws {
        let good = try Data(contentsOf: XCTUnwrap(Bundle(for: Self.self).url(forResource: "names", withExtension: "kbnames")))
        XCTAssertNotNil(SwipeWordTable(good as NSData))
        XCTAssertNil(SwipeWordTable(good.dropLast() as NSData))
        XCTAssertNil(SwipeWordTable(Data() as NSData))
        for at in [0, 4, 8, 12, 40, 3000, 6000] {
            var bad = good
            bad[at] ^= 0x15
            XCTAssertNil(SwipeWordTable(bad as NSData), "byte \(at)")
        }
        // A bucket that ends far past the last word, with later ones in order again.
        for bucket in [1, 300, 675] {
            var bad = good
            bad[16 + bucket * 4 + 3] ^= 0x15
            XCTAssertNil(SwipeWordTable(bad as NSData), "bucket \(bucket)")
        }
    }

    // MARK: Privacy

    /// A swiped name's word pairs are learned like a tapped one's, but not in Incognito. The list of names itself never is.
    func testIncognitoLearnsNothingFromASwipedName() {
        for isIncognito in [false, true] {
            start()
            contacts(["Quillon", "Brindlemarsh"])
            vm.keysApplyIncognito(isIncognito)
            for _ in 0..<PersonalLanguage.pairsToSuggest {
                buffer = "ask"
                swipe("Quillon")
                vm.handleSpaceTap()
                XCTAssertEqual(buffer, "ask Quillon ")
            }
            XCTAssertEqual(personal.nextCounts(after: "ask"), isIncognito ? [:] : ["quillon": PersonalLanguage.pairsToSuggest])
            XCTAssertTrue(AppGroupConfig.learnedWords.isEmpty)
            vm.keysApplyIncognito(false)
        }
    }

    // MARK: Speed

    /// Made-up names, 6,000 at most.
    private func manyNames(_ count: Int) -> [String] {
        let starts = ["Bra", "Cor", "Dal", "Fen", "Gri", "Hol", "Jor", "Kel", "Lun", "Mor", "Nev", "Pel", "Quor", "Ros", "Sel", "Tor", "Vel", "Wen", "Yar", "Zel"]
        let middles = ["and", "ell", "ick", "ond", "ump", "art", "esk", "ift", "olm", "urn", "ask", "ept", "ilt", "orb", "usk"]
        let ends = ["ano", "bert", "cott", "dine", "ery", "ford", "gan", "hild", "ison", "kin", "low", "mar", "nor", "ota", "pe", "ric", "son", "ton", "vik", "wyn"]
        let names = ends.flatMap { c in middles.flatMap { b in starts.map { $0 + b + c } } }
        XCTAssertGreaterThanOrEqual(names.count, count)
        return Array(names.prefix(count))
    }

    /// Against the same work without them, in turns, the best of several: however slow or busy the machine is, a real slowdown shows.
    func testThousandsOfContactsStayQuick() throws {
        let decoder = try english()
        func seconds(_ body: () -> Void) -> Double {
            let start = CACurrentMediaTime()
            body()
            return CACurrentMediaTime() - start
        }
        func build(_ names: [String]) -> SwipeExtraWords {
            SwipeVocabulary.build(names, learned: [], models: [decoder.model], names: SwipeWordTable.names)[0]
        }
        let few = manyNames(600), many = manyNames(6000), extra = build(many)
        XCTAssertGreaterThan(extra.own?.count ?? 0, 5900)
        XCTAssertLessThan(extra.own?.byteCount ?? .max, 200_000)
        let words = ["hello", "keyboard", "people", "because", "tomorrow", "thanks", "going", "really"]
        var buildFew = Double.infinity, buildMany = Double.infinity, without = Double.infinity, with = Double.infinity
        for _ in 0..<7 {
            buildFew = min(buildFew, seconds { _ = build(few) })
            buildMany = min(buildMany, seconds { _ = build(many) })
            without = min(without, seconds { for word in words { _ = read(word, extra: nil, decoder: decoder) } })
            with = min(with, seconds { for word in words { _ = read(word, extra: extra, decoder: decoder) } })
        }
        print("SWIPE names: built in \(buildFew * 1000) ms for 600 contacts, \(buildMany * 1000) ms for 6000; "
              + "a swipe \(without / 8 * 1000) ms -> \(with / 8 * 1000) ms")
        XCTAssertLessThan(buildMany, buildFew * 20, "ten times the contacts")
        XCTAssertLessThan(with, without * 1.5)
    }

    /// A swipe right after a long list arrives doesn't wait for its table, and none is lost.
    func testASwipeDoesNotWaitForThousandsOfContacts() {
        contacts([])
        vm.updateLexicon((manyNames(6000) + ["Quillon"]).map { (input: $0, text: $0) })
        swipe("hello")
        XCTAssertEqual(buffer, "hello")
        SwipeVocabulary.buildQueue.sync {}
        swipe("Quillon")
        XCTAssertEqual(buffer, "hello Quillon")
    }

    /// Not a limit, a measurement: how many of the commonest bundled names a space changes when they are tapped, not swiped.
    func testReportsWhatTappingBundledNamesDoes() throws {
        let names = try XCTUnwrap(SwipeWordTable.names)
        let common = (0..<names.count).sorted { (names.rarity($0), $0) < (names.rarity($1), $1) }.prefix(200).map(names.written)
        for style in ["As written", "Lower case"] {
            var changed: [String] = []
            for name in common where name.allSatisfy(\.isLetter) {
                start()
                buffer = "ask "
                for letter in style == "As written" ? name : name.lowercased() { vm.handleCharacterTap(String(letter)) }
                let typed = buffer
                vm.handleSpaceTap()
                if buffer != typed + " " { changed.append("\(typed.dropFirst(4))>\(buffer.dropFirst(4).dropLast())") }
            }
            print("TAPPED NAMES \(style): \(changed.count) of \(common.count) changed: \(changed.joined(separator: " "))")
        }
    }
}
