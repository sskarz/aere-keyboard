import UIKit
import XCTest

/// `MockDocument` whose `documentContextBeforeInput` can trail the real text, as a slow host's does: edits apply to
/// the real text in order (like `UITextDocumentProxy`), but the keyboard reads the text as it was `keystrokeLag`
/// keystrokes ago, or `opLag` single proxy calls ago (which can land in the middle of a correction's deletes).
@MainActor
final class LaggingDocument: MockDocument {
    var keystrokeLag = 0
    var opLag = 0
    private var keystrokeStates: [String] = [""]
    private var opStates: [String] = [""]

    override func insert(_ text: String) {
        super.insert(text)
        noteOp()
    }

    override func deleteBackward() {
        super.deleteBackward()
        noteOp()
    }

    override func reset(before: String = "", after: String = "") {
        super.reset(before: before, after: after)
        keystrokeStates = [before]
        opStates = [before]
    }

    private func noteOp() {
        opStates.append(self.before)
        if opStates.count > 200 { opStates.removeFirst(opStates.count - 200) }
    }

    /// Call after every key the test presses.
    func keystrokeDone() {
        keystrokeStates.append(self.before)
        if keystrokeStates.count > 64 { keystrokeStates.removeFirst(keystrokeStates.count - 64) }
    }

    /// The host has caught up with everything sent so far.
    func catchUp() {
        keystrokeStates = [self.before]
        opStates = [self.before]
    }

    /// What the keyboard reads before the cursor.
    var hostBefore: String {
        if opLag > 0 { return opStates[max(0, opStates.count - 1 - opLag)] }
        if keystrokeLag > 0 { return keystrokeStates[max(0, keystrokeStates.count - 1 - keystrokeLag)] }
        return self.before
    }

    /// Most apps say nil, not "", when nothing is before the cursor.
    var saysNilWhenEmpty = false
    var reportedBefore: String? { saysNilWhenEmpty && hostBefore.isEmpty ? nil : hostBefore }
}

/// Several typos in a row, fixed together the way Apple's keyboard does, with a host that keeps up and one that
/// lags. See docs/research/multi-word-autocorrect.md. Independent of the simulator's shared learned-word
/// dictionary: every test uses its own in-memory personal model, and no test rejects the same word twice.
@MainActor
final class MultiWordAutocorrectTests: XCTestCase {
    private var doc: LaggingDocument!
    private var vm: KeyboardViewModel!

    override func setUp() async throws {
        try await super.setUp()
        AppGroupConfig.clearLearnedWords()
        AppGroupConfig.autocorrectEnabled = true
        AppGroupConfig.autoCapitalizationEnabled = true
        AppGroupConfig.doubleSpacePeriodEnabled = true
        doc = LaggingDocument()
        vm = makeViewModel()
    }

    override func tearDown() async throws {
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
        fresh.documentContextBeforeInputProvider = { [weak doc] in doc?.hostBefore }
        fresh.documentContextAfterInputProvider = { [weak doc] in doc?.after }
        fresh.hasTextProvider = { [weak doc] in !(doc?.fullText.isEmpty ?? true) }
        fresh.postProcessorProvider = { nil }
        fresh.usePersonalLanguage(PersonalLanguage(defaults: nil))
        fresh.refreshState(hasFullAccess: true, needsInputModeSwitchKey: false, traits: FieldTraits(autocapitalizationType: .none))
        return fresh
    }

    /// A fresh document (optionally prefilled) and view model; `keystrokeLag` / `opLag` set how far the host trails.
    private func start(before: String = "", keystrokeLag: Int = 0, opLag: Int = 0) {
        doc.reset(before: before)
        doc.keystrokeLag = keystrokeLag
        doc.opLag = opLag
        vm = makeViewModel()
    }

    /// Types `text` key by key: " " is the space bar, "\n" return, everything else a key tap.
    private func type(_ text: String) {
        for ch in text {
            switch ch {
            case " ": vm.handleSpaceTap()
            case "\n": vm.handleReturnTap()
            default: vm.handleCharacterTap(String(ch))
            }
            doc.keystrokeDone()
        }
    }

    /// Like `type`, but every letter comes with tap geometry of a finger landing squarely on that key (what a thumb
    /// aimed at the wrong key looks like): substitutions get expensive, so a typo needs its neighbour's evidence.
    private func typeAimed(_ text: String) {
        for ch in text {
            if let byte = ch.asciiValue, ch.isLetter, ch.isLowercase {
                var geometry: [Character: Double] = [ch: -0.05]
                for other in UInt8(0x61)...UInt8(0x7A) where other != byte && AutocorrectDecoder.adjacent(byte, other) {
                    geometry[Character(UnicodeScalar(other))] = -3.5
                }
                vm.recordLetterTapGeometry(geometry)
            }
            switch ch {
            case " ": vm.handleSpaceTap()
            default: vm.handleCharacterTap(String(ch))
            }
            doc.keystrokeDone()
        }
    }

    private func pressBackspace() {
        vm.beginDeletePress()
        vm.endDeletePress()
        doc.keystrokeDone()
    }

    // MARK: - Probe sentences (doc §2.1) with 2–3 adjacent typos

    struct Probe { let typed: String; let expected: String }

    /// Each probe ends with a space (the last word is committed). These are fixed together, as Apple's keyboard does.
    static let probes: [Probe] = [
        Probe(typed: "thsi si a tset ", expected: "this is a test "),
        Probe(typed: "i wnet ot teh sotre yesterdya ", expected: "I went to the store yesterday "),
        Probe(typed: "can yuo sned me teh ", expected: "can you send me the "),
        Probe(typed: "teh meetign got moevd ", expected: "the meeting got moved "),
        Probe(typed: "waht tiem si teh moive ", expected: "what time is the movie "),
        Probe(typed: "thnaks for lettign me konw ", expected: "thanks for letting me know "),
        Probe(typed: "pleaes cal me bakc ", expected: "please call me back "),
        Probe(typed: "i jsut gto hoem ", expected: "I just got home "),
        Probe(typed: "wehre did yuo prak teh car ", expected: "where did you park the car "),
        Probe(typed: "taht soudns liek a graet paln ", expected: "that sounds like a great plan "),
        Probe(typed: "dont froget ot bring yuor jakcet ", expected: "don't forget to bring your jacket "),
    ]

    /// Harder probes, reported and not gated: each needs more than the previous and current word. "fiel" at the end
    /// has no right context ("the fuel" vs "the file"); "hwo aer" → the model prefers "who are" until "you" comes;
    /// "food luck" falls 2.9 nats short of the 5 needed to replace a real word; "to thre" → "the" over "three".
    static let stretchProbes: [Probe] = [
        Probe(typed: "can yuo sned me teh fiel ", expected: "can you send me the file "),
        Probe(typed: "hwo aer yuo ", expected: "how are you "),
        Probe(typed: "food lcuk wiht teh exma ", expected: "good luck with the exam "),
        Probe(typed: "hwo aer yuo dong ", expected: "how are you doing "),
        Probe(typed: "teh meetign got moevd ot thre ", expected: "the meeting got moved to three "),
        // "movie star" is the likelier reading without a right context.
        Probe(typed: "waht tiem dose teh moive strat ", expected: "what time does the movie start "),
    ]

    private func run(_ probes: [Probe], keystrokeLag: Int = 0, opLag: Int = 0, label: String) -> [String] {
        var failures: [String] = []
        for p in probes {
            AppGroupConfig.clearLearnedWords()
            start(keystrokeLag: keystrokeLag, opLag: opLag)
            type(p.typed)
            let line = "PROBE \(label) '\(p.typed)' -> '\(doc.before)'"
            print(line)
            if doc.before != p.expected { failures.append(line + " (expected '\(p.expected)')") }
        }
        _ = run(stretch: label, keystrokeLag: keystrokeLag, opLag: opLag)
        return failures
    }

    private func run(stretch label: String, keystrokeLag: Int, opLag: Int) -> Int {
        var ok = 0
        for p in Self.stretchProbes {
            AppGroupConfig.clearLearnedWords()
            start(keystrokeLag: keystrokeLag, opLag: opLag)
            type(p.typed)
            if doc.before == p.expected { ok += 1 }
            print("PROBE-STRETCH \(label) '\(p.typed)' -> '\(doc.before)'")
        }
        return ok
    }

    func testProbeSentencesWithSyncedHost() {
        let failures = run(Self.probes, label: "synced")
        XCTAssertTrue(failures.isEmpty, failures.joined(separator: "\n"))
    }

    func testProbeSentencesWithHostOneKeystrokeBehind() {
        let failures = run(Self.probes, keystrokeLag: 1, label: "lag1")
        XCTAssertTrue(failures.isEmpty, failures.joined(separator: "\n"))
    }

    func testProbeSentencesWithHostThreeKeystrokesBehind() {
        let failures = run(Self.probes, keystrokeLag: 3, label: "lag3")
        XCTAssertTrue(failures.isEmpty, failures.joined(separator: "\n"))
    }

    /// The host's text can also stop in the middle of a correction (after some of its deletes).
    func testProbeSentencesWithHostBehindByProxyCalls() {
        var failures: [String] = []
        for lag in [1, 2, 5, 9] {
            failures += run(Self.probes, opLag: lag, label: "oplag\(lag)")
        }
        XCTAssertTrue(failures.isEmpty, failures.joined(separator: "\n"))
    }

    /// Return after a correction reaches the host after the word: a host that shows the word but not yet the line
    /// break is only behind, and the next word is still corrected in the right place.
    func testTypingOnAfterACorrectedReturnWithHostBehind() {
        for lag in [0, 1, 2, 5] {
            start(opLag: lag)
            type("good morfing\nteh ")
            XCTAssertEqual(doc.before, "good morning\nthe ", "lag \(lag)")
        }
    }

    // MARK: - Two adjacent typos no longer block each other

    func testTwoAdjacentTyposAreBothFixed() {
        let cases: [(String, String)] = [
            ("i wnet ot ", "I went to "),
            ("teh sotre ", "the store "),
            ("yuo sned ", "you send "),
            ("I hsve teh ", "I have the "),
            ("waht tiem ", "what time "),
        ]
        var failures: [String] = []
        for (typed, expected) in cases {
            start()
            type(typed)
            if doc.before != expected { failures.append("'\(typed)' -> '\(doc.before)' (expected '\(expected)')") }
        }
        XCTAssertTrue(failures.isEmpty, failures.joined(separator: "\n"))
    }

    /// Taps that land squarely on the wrong keys make each typo expensive on its own, so each word alone gets the
    /// wrong fix or none: before the joint decision "pleasr senf" became "pleaser sent" and "bw" stayed "bw".
    /// Decided as a pair, both words come out right.
    func testAdjacentTyposNoLongerBlockEachOther() {
        let cases: [(String, String)] = [
            ("pleasr senf the ", "please send the "),
            ("i wiill bw witjing ", "I will be waiting "),
            ("my sistr hsd a bsby ", "my sister has a baby "),
        ]
        var failures: [String] = []
        for lag in [0, 2] {
            for (typed, expected) in cases {
                start(keystrokeLag: lag)
                typeAimed(typed)
                if doc.before != expected { failures.append("lag\(lag) '\(typed)' -> '\(doc.before)' (expected '\(expected)')") }
            }
        }
        XCTAssertTrue(failures.isEmpty, failures.joined(separator: "\n"))
    }

    // MARK: - Clean text

    static let cleanSentences = [
        "this is a test ",
        "I went to the store yesterday ",
        "can you send me the file when you get a chance ",
        "how are you doing today ",
        "the meeting got moved to three ",
        "thanks for letting me know ",
        "good luck with the exam ",
        "I think we should leave early tomorrow ",
        "she said she would meet us there ",
        "my flight lands at seven thirty ",
        "the form is on the desk ",
        "I met Sanskar at the cafe ",
        "we are out of coffee again ",
        "let me know if you need anything else ",
        "the kids are already asleep ",
        "he was quite quiet then ",
        "I lost my keys at the office ",
        "lol that was so funny ",
    ]

    func testCleanSentencesAreUnchanged() {
        var failures: [String] = []
        for lag in [0, 2] {
            for s in Self.cleanSentences {
                start(keystrokeLag: lag)
                type(s)
                if doc.before != s { failures.append("lag\(lag) '\(s)' -> '\(doc.before)'") }
            }
        }
        XCTAssertTrue(failures.isEmpty, failures.joined(separator: "\n"))
    }

    // MARK: - What must never change

    /// Text before the keyboard's window (prefilled, or before a sentence end) is never edited.
    func testTextBeforeTheWindowIsNeverChanged() {
        for lag in [0, 1, 3] {
            // Prefilled typos the keyboard didn't type.
            start(before: "wnet ot ", keystrokeLag: lag)
            type("teh sotre ")
            XCTAssertEqual(doc.before, "wnet ot the store ", "lag \(lag)")

            // Earlier sentence.
            start(keystrokeLag: lag)
            type("jb. teh sotre ")
            XCTAssertTrue(doc.before.hasPrefix("jb. "), "lag \(lag): \(doc.before)")
            XCTAssertTrue(doc.before.hasSuffix("the store "), "lag \(lag): \(doc.before)")

            // After a comma.
            start(keystrokeLag: lag)
            type("jb, teh sotre ")
            XCTAssertTrue(doc.before.hasPrefix("jb, "), "lag \(lag): \(doc.before)")
        }
    }

    /// A word picked from the bar (the quoted literal or a suggestion) is the user's choice: never changed later.
    func testPickedWordsAreNeverChanged() {
        start()
        type("wnet")
        vm.refreshSuggestionsImmediate()
        guard let literal = vm.suggestions.first, literal.kind == .literal else {
            return XCTFail("Expected the literal slot, got \(vm.suggestions)")
        }
        vm.applySuggestion(literal)
        type("ot teh ")
        XCTAssertEqual(doc.before, "wnet to the ")

        start()
        type("jb")
        vm.refreshSuggestionsImmediate()
        guard let lit2 = vm.suggestions.first, lit2.kind == .literal else { return XCTFail("\(vm.suggestions)") }
        vm.applySuggestion(lit2)
        type("is ")
        XCTAssertEqual(doc.before, "jb is ")
    }

    /// Learned words and contact names are never corrected, alone or as the neighbour of a typo.
    func testLearnedWordsAreNeverChanged() {
        AppGroupConfig.addLearnedWord("skrrt")
        AppGroupConfig.addLearnedWord("jb")
        start()
        type("skrrt teh jb sotre ")
        XCTAssertEqual(doc.before, "skrrt the jb store ")
    }

    /// A word whose correction the user reverted stays as typed, also when the next word would make it look fixable.
    func testRevertedWordsAreNeverChangedAgain() {
        start()
        type("i wnet ")
        XCTAssertEqual(doc.before, "I went ")
        pressBackspace()
        XCTAssertEqual(doc.before, "I wnet")
        type(" ot teh ")
        XCTAssertEqual(doc.before, "I wnet to the ")
    }

    /// The host's text changed under the keyboard (another edit): nothing is deleted blind.
    func testDivergedHostTextIsNeverEdited() {
        for lag in [0, 2] {
            start(keystrokeLag: lag)
            type("jb ")
            doc.before = "xx "
            doc.catchUp()
            type("is ")
            XCTAssertEqual(doc.before, "xx is ", "lag \(lag)")
        }
    }

    /// Edits never reach further back than about 48 characters.
    func testEditsAreCappedInLength() {
        XCTAssertEqual(TextPredictionEngine.maxJointEditSpan, 48)
        start()
        type("jb is ")
        XCTAssertEqual(doc.before, "job is ", "a 5-character span is fixed")

        // The same fix with the cap below its span is not made (real spans past 48 characters need two long words).
        let saved = TextPredictionEngine.maxJointEditSpan
        TextPredictionEngine.maxJointEditSpan = 4
        defer { TextPredictionEngine.maxJointEditSpan = saved }
        start()
        type("jb is ")
        XCTAssertEqual(doc.before, "jb is ")
    }

    // MARK: - Undo, per word

    /// Backspace right after a correction restores what was typed (the whole span of a joint fix).
    func testBackspaceRestoresTheLastFix() {
        for lag in [0, 1] {
            start(keystrokeLag: lag)
            type("jb is ")
            XCTAssertEqual(doc.before, "job is ", "lag \(lag)")
            pressBackspace()
            XCTAssertEqual(doc.before, "jb is", "lag \(lag)")
            vm.handleSpaceTap()
            XCTAssertEqual(doc.before, "jb is ", "lag \(lag): not re-applied")
        }
    }

    /// Every changed word gets its own revert record: moving the cursor back onto any fixed word (also one fixed
    /// retroactively) shows its original in slot 1, and tapping it restores just that word.
    func testRevertChipAppearsOnEachFixedWord() {
        start()
        type("i wnet ot teh sotre ")
        XCTAssertEqual(doc.before, "I went to the store ")

        // Back onto "the" (cursor right after it).
        doc.adjustCursor(by: -7)
        XCTAssertEqual(doc.before, "I went to the")
        vm.handleTextDidChange(traits: FieldTraits(autocapitalizationType: .none))
        vm.refreshSuggestionsImmediate()
        XCTAssertEqual(vm.suggestions.first, TextSuggestion(text: "teh", kind: .revert), "\(vm.suggestions)")

        // Back onto "went".
        doc.adjustCursor(by: -7)
        XCTAssertEqual(doc.before, "I went")
        vm.handleTextDidChange(traits: FieldTraits(autocapitalizationType: .none))
        vm.refreshSuggestionsImmediate()
        guard let chip = vm.suggestions.first, chip.kind == .revert else {
            return XCTFail("Expected a revert chip on 'went', got \(vm.suggestions)")
        }
        XCTAssertEqual(chip.text, "wnet")
        vm.applySuggestion(chip)
        XCTAssertEqual(doc.fullText, "I wnet to the store ")
    }

    /// The chip also comes back for a word that was fixed retroactively by the word after it.
    func testRevertChipAppearsOnARetroactivelyFixedWord() {
        start()
        type("jb is ")
        XCTAssertEqual(doc.before, "job is ")
        doc.adjustCursor(by: -4)
        XCTAssertEqual(doc.before, "job")
        vm.handleTextDidChange(traits: FieldTraits(autocapitalizationType: .none))
        vm.refreshSuggestionsImmediate()
        guard let chip = vm.suggestions.first, chip.kind == .revert else {
            return XCTFail("Expected a revert chip on 'job', got \(vm.suggestions)")
        }
        XCTAssertEqual(chip.text, "jb")
        vm.applySuggestion(chip)
        XCTAssertEqual(doc.fullText, "jb is ")
    }

    // MARK: - Late text-change notices

    /// A `textDidChange` that only reports the keyboard's own edit, arriving after the 120 ms echo window, keeps
    /// the look-back window and the backspace revert.
    func testLateEchoOfOurOwnEditKeepsTheWindow() {
        checkLateEchoKeepsTheWindow(identifier: nil)
        checkLateEchoKeepsTheWindow(identifier: UUID())
    }

    /// The field's identifier can also be there only after the keyboard appeared, as here.
    private func checkLateEchoKeepsTheWindow(identifier: UUID?) {
        start()
        vm.voice.documentIdentifier = { identifier }
        type("jb ")
        RunLoop.main.run(until: Date().addingTimeInterval(0.16))
        vm.handleTextDidChange(traits: FieldTraits(autocapitalizationType: .none))
        type("is ")
        XCTAssertEqual(doc.before, "job is ", "the window survived the late notice")

        RunLoop.main.run(until: Date().addingTimeInterval(0.16))
        vm.handleTextDidChange(traits: FieldTraits(autocapitalizationType: .none))
        pressBackspace()
        XCTAssertEqual(doc.before, "jb is", "backspace still reverts after a late notice")
    }

    /// A late notice while the host is still catching up (its text is an earlier state of ours) keeps state too.
    func testLateEchoWhileTheHostIsBehindKeepsTheWindow() {
        start(keystrokeLag: 2)
        type("i wnet ")
        RunLoop.main.run(until: Date().addingTimeInterval(0.16))
        vm.handleTextDidChange(traits: FieldTraits(autocapitalizationType: .none))
        type("ot teh ")
        XCTAssertEqual(doc.before, "I went to the ")
    }

    /// A real edit (the text no longer matches anything the keyboard typed) still resets everything.
    func testRealExternalEditStillResets() {
        start()
        type("jb ")
        doc.before = "hello "
        doc.catchUp()
        RunLoop.main.run(until: Date().addingTimeInterval(0.16))
        vm.handleTextDidChange(traits: FieldTraits(autocapitalizationType: .none))
        type("is ")
        XCTAssertEqual(doc.before, "hello is ")
    }

    // MARK: - Space-aware decoding (two-word readings)

    /// Types `text`, giving every letter a centred tap; letters in `spaceTaps` (by index into `text`) get the
    /// geometry of a thumb that landed in the gap under that letter, aimed at the space bar.
    private func typeWithSpaceTaps(_ text: String, spaceTaps: Set<Int>) {
        for (i, ch) in text.enumerated() {
            if ch.isLetter {
                var geometry: [Character: Double] = [ch: -0.05]
                if let byte = ch.asciiValue {
                    for other in UInt8(0x61)...UInt8(0x7A) where other != byte && AutocorrectDecoder.adjacent(byte, other) {
                        geometry[Character(UnicodeScalar(other))] = -3.5
                    }
                }
                geometry[" "] = spaceTaps.contains(i) ? -0.3 : -6
                vm.recordLetterTapGeometry(geometry)
            }
            if ch == " " { vm.handleSpaceTap() } else { vm.handleCharacterTap(String(ch)) }
            doc.keystrokeDone()
        }
    }

    /// A skipped space between two words, each with its own typo, comes out as both words.
    func testRunTogetherWordsWithTyposInEachHalfAreSplit() {
        for (typed, expected) in [("tehcat ", "the cat "), ("wnatto ", "want to "), ("thnakyou ", "thank you ")] {
            start()
            type(typed)
            XCTAssertEqual(doc.before, expected, "\(typed)")
        }
    }

    /// A letter whose tap landed where the space bar is likelier is read as the space ("photosvfrom" → "photos from").
    func testSpaceTapThatLandedOnALetterIsSplit() {
        start()
        typeWithSpaceTaps("photosvfrom ", spaceTaps: [6])
        XCTAssertEqual(doc.before, "photos from ")
    }

    /// Words that are themselves real words, names, and non-prose tokens are never split.
    func testNoFalseSplits() {
        for word in ["into ", "cannot ", "onto ", "without ", "anyone ", "someday "] {
            start()
            type(word)
            XCTAssertEqual(doc.before, word)
        }
        for (prefix, typed) in [("I met ", "Sanskar "), ("", "www.forthe.com "), ("", "me@inthe.app "), ("", "@isthe "),
                                ("", "#tothe ")] {
            start(before: prefix)
            type(typed)
            XCTAssertEqual(doc.before, prefix + typed, "\(typed)")
        }
    }

    /// Without a space likelihood (a centred tap) a letter is never dropped to make a split.
    func testCentredLetterTapIsNotEatenBySplit() {
        start()
        typeWithSpaceTaps("thisbis ", spaceTaps: [])
        XCTAssertNotEqual(doc.before, "this is ")
    }

    /// Both words of a split enter the look-back window: the next word can still revise the second one.
    func testBothWordsOfASplitEnterTheLookBackWindow() {
        start()
        type("thecat ")
        XCTAssertEqual(doc.before, "the cat ")
        type("jb is ")
        XCTAssertEqual(doc.before, "the cat job is ")
        start()
        type("iwent ot ")
        XCTAssertEqual(doc.before, "I went to ")
    }

    /// Backspace right after a split restores the token as typed, and the split is not re-applied.
    func testBackspaceRestoresATypedTokenAfterASplit() {
        start()
        type("tehcat ")
        XCTAssertEqual(doc.before, "the cat ")
        pressBackspace()
        XCTAssertEqual(doc.before, "tehcat")
        vm.handleSpaceTap()
        XCTAssertEqual(doc.before, "tehcat ")
    }

    /// The decoder: one restart from the root, with typos allowed in each half and scored by the language model.
    func testDecoderSplitSearch() throws {
        let lm = try XCTUnwrap(LanguageModel.shared)
        let decoder = AutocorrectDecoder(lm: lm)
        XCTAssertEqual(decoder.splits(typed: "tehcat", context: .none, limit: 3).first?.word, "the cat")
        XCTAssertEqual(decoder.splits(typed: "goingtp", context: .none, limit: 3).first?.word, "going to")
        // A letter tap only becomes the space when its geometry says the space bar was near.
        let far: [[Character: Double]] = "thisbis".map { [$0: -0.05, " ": -9] }
        var near = far
        near[4] = ["b": -0.7, "v": -1.6, "n": -1.6, " ": -0.4]
        XCTAssertNotEqual(decoder.splits(typed: "thisbis", taps: far, context: .none, limit: 3).first?.word, "this is")
        XCTAssertEqual(decoder.splits(typed: "thisbis", taps: near, context: .none, limit: 3).first?.word, "this is")
    }

    // MARK: - Lone letters (docs/research/short-word-correction.md)

    /// A lone letter that isn't a word becomes the short word its context asks for: "i" aimed and its neighbour hit,
    /// or a two-letter word with one tap lost.
    func testLoneLetterBecomesTheShortWordTheContextWants() {
        let cases: [(String, String)] = [
            ("and k think ", "and I think "),
            ("and u am ", "and I am "),
            ("but j was ", "but I was "),
            ("in y car ", "in my car "),
            ("going t the ", "going to the "),
        ]
        var failures: [String] = []
        for lag in [0, 2] {
            for (typed, expected) in cases {
                start(keystrokeLag: lag)
                type(typed)
                if doc.before != expected { failures.append("lag\(lag) '\(typed)' -> '\(doc.before)' (expected '\(expected)')") }
            }
        }
        XCTAssertTrue(failures.isEmpty, failures.joined(separator: "\n"))
    }

    /// "a", "I", a deliberate single letter, texting shorthand and numbers stay as typed.
    func testLoneLettersThatAreMeantStay() {
        let cases = [
            "I have a dog ",
            "see u later ",
            "love u ",
            "plan b is fine ",
            "room B is free ",
            "it is 5 k away ",
            "vitamin d helps ",
        ]
        var failures: [String] = []
        for lag in [0, 2] {
            for s in cases {
                start(keystrokeLag: lag)
                type(s)
                if doc.before != s { failures.append("lag\(lag) '\(s)' -> '\(doc.before)'") }
            }
        }
        XCTAssertTrue(failures.isEmpty, failures.joined(separator: "\n"))
    }

    // MARK: - Instrumentation

    func testLagCountersSeeSkippedAndRescuedCommits() {
        let before = AutocorrectLagStats.shared.snapshot()
        start(keystrokeLag: 3)
        type("i wnet ot teh sotre ")
        let after = AutocorrectLagStats.shared.snapshot()
        XCTAssertGreaterThan(after.laggingCommits, before.laggingCommits, "commits made while the host was behind are counted")
        XCTAssertFalse(AutocorrectLagStats.shared.report().isEmpty)
    }
}
