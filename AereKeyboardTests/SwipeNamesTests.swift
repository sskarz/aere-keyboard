import UIKit
import XCTest

/// Names and the person's own words in swipes (`SwipeExtraWords`): they can be swiped, stay as they went in, and don't take the
/// place of ordinary words. Every contact here is made up.
@MainActor
final class SwipeNamesTests: XCTestCase {
    private var buffer = ""
    private var vm: KeyboardViewModel!

    override func setUp() async throws {
        try await super.setUp()
        AppGroupConfig.clearLearnedWords()
        AppGroupConfig.autocorrectEnabled = true
        AppGroupConfig.autoCapitalizationEnabled = true
        AppGroupConfig.slideToTypeEnabled = true
        SwipeNetwork.shared.prewarm()
        start()
    }

    override func tearDown() async throws {
        AppGroupConfig.clearLearnedWords()
        vm = nil
        try await super.tearDown()
    }

    private func start() {
        buffer = ""
        vm = KeyboardViewModel()
        vm.usePersonalLanguage(PersonalLanguage(defaults: nil))
        vm.insertTextHandler = { [unowned self] in buffer.append($0) }
        vm.deleteBackwardHandler = { [unowned self] in if !buffer.isEmpty { buffer.removeLast() } }
        vm.documentContextBeforeInputProvider = { [unowned self] in buffer }
        vm.documentContextAfterInputProvider = { "" }
        vm.hasTextProvider = { [unowned self] in !buffer.isEmpty }
        vm.refreshState(hasFullAccess: false, needsInputModeSwitchKey: false, traits: FieldTraits(autocapitalizationType: .none))
    }

    private func contacts(_ names: [String]) { vm.updateLexicon(names.map { (input: $0, text: $0) }) }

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
        let extra = SwipeDecoder.queue.sync { vocabulary.extras(for: [decoder]) }[0]
        for word in ["kubectl", "Aerekey", "blorpish"] {
            XCTAssertEqual(read(word, extra: extra, prev1: "the", decoder: decoder).first?.word, word)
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
        let extras = SwipeDecoder.queue.sync { vocabulary.extras(for: [english, portuguese]) }
        XCTAssertEqual(extras[0].own?.count, 1, "Portuguese has the other")
        XCTAssertNil(extras[1].own)
        XCTAssertNil(extras[1].names, "the bundled names are English's")
    }

    func testASwipedNameIsNotDoubledInTwoLanguages() {
        let before = AppGroupConfig.keyboardLanguages
        defer { AppGroupConfig.keyboardLanguages = before }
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
        let own = try XCTUnwrap(SwipeDecoder.queue.sync { vocabulary.extras(for: [decoder]) }[0].own)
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
    }

    // MARK: Privacy

    func testNothingIsKeptOrLearned() {
        contacts(["Quillon"])
        vm.keysApplyIncognito(true)
        buffer = "ask"
        swipe("Quillon")
        vm.handleSpaceTap()
        XCTAssertEqual(buffer, "ask Quillon ")
        XCTAssertFalse(AppGroupConfig.learnedWords.contains { $0.lowercased() == "quillon" })
        vm.keysApplyIncognito(false)
    }

    // MARK: Speed

    /// 6,000 made-up contacts: the table is built once, and reading a swipe takes little longer.
    func testThousandsOfContactsStayQuick() throws {
        let decoder = try english()
        let starts = ["Bra", "Cor", "Dal", "Fen", "Gri", "Hol", "Jor", "Kel", "Lun", "Mor", "Nev", "Pel", "Quor", "Ros", "Sel", "Tor", "Vel", "Wen", "Yar", "Zel"]
        let middles = ["and", "ell", "ick", "ond", "ump", "art", "esk", "ift", "olm", "urn", "ask", "ept", "ilt", "orb", "usk"]
        let ends = ["ano", "bert", "cott", "dine", "ery", "ford", "gan", "hild", "ison", "kin", "low", "mar", "nor", "ota", "pe", "ric", "son", "ton", "vik", "wyn"]
        let names = starts.flatMap { a in middles.flatMap { b in ends.map { a + b + $0 } } }
        XCTAssertEqual(names.count, 6000)
        let vocabulary = SwipeVocabulary()
        vocabulary.setLexicon(names.map { ($0, $0) })
        func seconds(_ body: () -> Void) -> Double {
            let start = CACurrentMediaTime()
            body()
            return CACurrentMediaTime() - start
        }
        var extra = SwipeExtraWords()
        let build = seconds { extra = SwipeDecoder.queue.sync { vocabulary.extras(for: [decoder]) }[0] }
        XCTAssertGreaterThan(extra.own?.count ?? 0, 5900)
        XCTAssertLessThan(extra.own?.byteCount ?? .max, 200_000)
        let words = ["hello", "keyboard", "people", "because", "tomorrow", "thanks", "going", "really"]
        func decodes(_ extra: SwipeExtraWords?) -> Double {
            (0..<5).map { _ in seconds { for word in words { _ = read(word, extra: extra, decoder: decoder) } } }.min()!
        }
        let without = decodes(nil), with = decodes(extra)
        print("SWIPE names: 6000 contacts built in \(Int(build * 1000)) ms, a swipe \(without / 8 * 1000) ms -> \(with / 8 * 1000) ms")
        // Unoptimised test builds: generous limits. The optimised numbers come from tools/train_swipe/bench.sh.
        XCTAssertLessThan(build, 2)
        XCTAssertLessThan(with, without * 1.5 + 0.02)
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
