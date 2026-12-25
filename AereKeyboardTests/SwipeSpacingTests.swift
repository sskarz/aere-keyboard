import UIKit
import XCTest

/// After a swiped word the keyboard leaves no trailing space (so a following swipe can add one, and Backspace deletes
/// the word whole). Typing letters afterwards must still start a new word: "good morning" + "mom" is
/// "good morning mom", not "good morningmom". Also what a swipe does to the word typed before it, in a slow app, and to a key
/// pressed before its word is in.
@MainActor
final class SwipeSpacingTests: XCTestCase {
    private var doc: LaggingDocument!
    private var vm: KeyboardViewModel!
    private var field: UUID?

    override func setUp() async throws {
        try await super.setUp()
        AppGroupConfig.clearLearnedWords()
        AppGroupConfig.autocorrectEnabled = true
        AppGroupConfig.autoCapitalizationEnabled = true
        start()
    }

    /// A fresh field and keyboard.
    private func start(_ existing: KeyboardViewModel? = nil, autocapitalization: UITextAutocapitalizationType = .none,
                       autocorrection: UITextAutocorrectionType = .default, saysNilWhenEmpty: Bool = false) {
        doc = LaggingDocument()
        doc.saysNilWhenEmpty = saysNilWhenEmpty
        vm = existing ?? KeyboardViewModel()
        vm.usePersonalLanguage(PersonalLanguage(defaults: nil))
        vm.insertTextHandler = { [weak doc] in doc?.insert($0) }
        vm.deleteBackwardHandler = { [weak doc] in doc?.deleteBackward() }
        vm.adjustTextPositionHandler = { [weak doc] in doc?.adjustCursor(by: $0) }
        vm.documentContextBeforeInputProvider = { [weak doc] in doc?.reportedBefore }
        vm.documentContextAfterInputProvider = { [weak doc] in doc?.after }
        vm.hasTextProvider = { [weak doc] in !(doc?.fullText.isEmpty ?? true) }
        appear(autocapitalization: autocapitalization, autocorrection: autocorrection)
    }

    private func appear(autocapitalization: UITextAutocapitalizationType = .none, autocorrection: UITextAutocorrectionType = .default) {
        vm.refreshState(hasFullAccess: false, needsInputModeSwitchKey: false,
                        traits: FieldTraits(autocorrectionType: autocorrection, autocapitalizationType: autocapitalization))
    }

    override func tearDown() async throws {
        AppGroupConfig.clearLearnedWords()
        AppGroupConfig.autocorrectEnabled = true
        vm = nil; doc = nil
        try await super.tearDown()
    }

    private func typeLetters(_ s: String) { for ch in s { vm.handleCharacterTap(String(ch)) } }

    /// The finger's whole way, on the iPhone's keyboard. Its word goes in on a later turn of the main thread (`settle`), so
    /// whatever the test does next comes before it.
    private func swipe(_ word: String) {
        let grid = KeyboardTestLayout.phone.makeGrid()
        let path = syntheticPath(word, centers: grid.letterKeyCenters)
        vm.handleSwipe(path: path, times: path.indices.map { Double($0) * 0.012 }, keyPositions: grid.letterKeyPositions, keyWidth: grid.letterKeyWidth)
    }

    /// Every word and return on its way has arrived, or was dropped.
    private func settle() async {
        SwipeDecoder.queue.sync {}
        for _ in 0..<3 {
            await withCheckedContinuation { done in DispatchQueue.main.async { done.resume() } }
        }
    }

    func testLettersAfterASwipeStartANewWord() {
        vm.commitSwipe(words: ["good"])
        vm.commitSwipe(words: ["morning"])
        typeLetters("mom")
        XCTAssertEqual(doc.before, "good morning mom")
    }

    func testOnlyTheFirstLetterAddsTheSpace() {
        vm.commitSwipe(words: ["hello"])
        typeLetters("abc")
        XCTAssertEqual(doc.before, "hello abc")
    }

    func testPunctuationAfterASwipeAddsNoSpace() {
        vm.commitSwipe(words: ["hello"])
        vm.handleCharacterTap(",")
        XCTAssertEqual(doc.before, "hello,")
    }

    func testDigitsAndOpeningMarksAfterASwipeGoInAfterASpace() {
        vm.commitSwipe(words: ["call"])
        vm.handleCharacterTap("5")
        XCTAssertEqual(doc.before, "call 5")
        doc.reset()
        vm.commitSwipe(words: ["hello"])
        vm.handleCharacterTap("(")
        XCTAssertEqual(doc.before, "hello (")
    }

    func testClosingMarksAfterASwipeStayAgainstTheWord() {
        for mark in [".", "!", "?", ")", ":", ";", "-", "'"] {
            doc.reset()
            vm.commitSwipe(words: ["hello"])
            vm.handleCharacterTap(mark)
            XCTAssertTrue(doc.before.hasPrefix("hello") && !doc.before.hasPrefix("hello "), "\(mark): \(doc.before)")
        }
    }

    func testSpaceAfterASwipeIsASingleSpace() {
        vm.commitSwipe(words: ["hello"])
        vm.handleSpaceTap()
        typeLetters("a")
        XCTAssertEqual(doc.before, "hello a")
    }

    func testNoSpaceWhenTheCursorMovedAwayFromTheSwipedWord() {
        vm.commitSwipe(words: ["hello"])
        doc.adjustCursor(by: -2) // cursor now inside the word
        typeLetters("x")
        XCTAssertEqual(doc.before, "helx", "typing inside a word adds no space")
    }

    func testNoSpaceAfterATypedWordWithNoSwipe() {
        typeLetters("abc")
        XCTAssertEqual(doc.before, "abc")
    }

    func testBackspaceAfterSwipeStillDeletesWholeWordThenLettersTypeNormally() {
        vm.commitSwipe(words: ["good"])
        vm.commitSwipe(words: ["morning"])
        vm.beginDeletePress(); vm.endDeletePress()
        XCTAssertEqual(doc.before, "good ")
        typeLetters("x")
        XCTAssertEqual(doc.before, "good x", "no extra space once the swiped word is gone")
    }

    /// Review finding: "the" swiped, then the cursor lands at the end of "breathe": that is not the swiped word.
    func testNoSpaceWhenTheSwipedWordIsOnlyTheEndOfALongerWord() {
        vm.commitSwipe(words: ["the"])
        doc.reset(before: "breathe")
        typeLetters("s")
        XCTAssertEqual(doc.before, "breathes")
    }

    func testEndsAtWordStart() {
        XCTAssertTrue(KeyboardViewModel.endsAtWordStart("good morning", word: "morning"))
        XCTAssertTrue(KeyboardViewModel.endsAtWordStart("morning", word: "morning"))
        XCTAssertFalse(KeyboardViewModel.endsAtWordStart("breathe", word: "the"))
        XCTAssertFalse(KeyboardViewModel.endsAtWordStart("don't", word: "t"))
    }

    // MARK: A word typed before the swipe

    func testAMistypedWordBeforeASwipeIsCorrected() {
        typeLetters("teh")
        vm.commitSwipe(words: ["cat"])
        XCTAssertEqual(doc.before, "the cat")
        typeLetters("x")
        XCTAssertEqual(doc.before, "the cat x")
    }

    /// With the swipe read by the decoder too, which gets "the" as its context: after "teh" it reads the second one as "to".
    func testAMistypedWordBeforeADecodedSwipeIsCorrected() async {
        for word in ["people", "top"] {
            start()
            typeLetters("teh")
            swipe(word)
            await settle()
            XCTAssertEqual(doc.before, "the " + word)
        }
    }

    func testBackspaceAfterACorrectionAndASwipeTakesBackTheSwipe() {
        typeLetters("teh")
        vm.commitSwipe(words: ["cat"])
        vm.beginDeletePress(); vm.endDeletePress()
        XCTAssertEqual(doc.before, "the ", "the swiped word, not the correction")
        vm.beginDeletePress(); vm.endDeletePress()
        XCTAssertEqual(doc.before, "the")
    }

    /// The same text as the space bar and then the swipe, whatever is before it and however the keyboard is set.
    func testATypedWordIsCommittedAsBySpace() {
        for (autocorrect, capsLock) in [(true, false), (false, false), (true, true)] {
            for typed in ["teh", "hello", "i", "dont", "(teh", "\"teh", "good morfing"] {
                var texts: [String] = []
                for space in [true, false] {
                    AppGroupConfig.autocorrectEnabled = autocorrect
                    start()
                    if capsLock { vm.handleShiftTap(); vm.handleShiftTap() }
                    for ch in typed {
                        ch == " " ? vm.handleSpaceTap() : vm.handleCharacterTap(capsLock ? ch.uppercased() : String(ch))
                    }
                    if space { vm.handleSpaceTap() }
                    vm.commitSwipe(words: ["cat"])
                    texts.append(doc.before)
                }
                XCTAssertEqual(texts[1], texts[0], "\(typed), autocorrect \(autocorrect), caps lock \(capsLock)")
            }
        }
    }

    func testWithAutocorrectOffTheWordStaysAsTyped() {
        AppGroupConfig.autocorrectEnabled = false
        start()
        typeLetters("teh")
        vm.commitSwipe(words: ["cat"])
        XCTAssertEqual(doc.before, "teh cat")
    }

    func testAnOpeningMarkBeforeASwipeStaysAgainstTheWord() {
        for mark in ["(", "\"", "'", "/"] {
            start()
            vm.handleCharacterTap(mark)
            vm.commitSwipe(words: ["cat"])
            XCTAssertEqual(doc.before, mark + "cat")
        }
    }

    /// Straight quotes open and close: only where a word can start is it an opening one.
    func testAClosingQuoteBeforeASwipeGetsASpace() {
        for quote in ["\"", "'"] {
            for (before, text) in [("say \(quote)hello\(quote)", "say \(quote)hello\(quote) cat"), ("say \(quote)", "say \(quote)cat"),
                                   ("(\(quote)", "(\(quote)cat")] {
                start()
                doc.reset(before: before)
                appear()
                vm.commitSwipe(words: ["cat"])
                XCTAssertEqual(doc.before, text)
            }
        }
    }

    func testWithTwoLanguagesATypedWordIsCorrectedToo() {
        let languages = AppGroupConfig.keyboardLanguages
        defer { AppGroupConfig.keyboardLanguages = languages }
        AppGroupConfig.keyboardLanguages = KeyboardLanguageSettings(enabled: [.english, .spanish], bilingualTyping: true)
        start()
        typeLetters("teh")
        vm.commitSwipe(words: ["cat"])
        XCTAssertEqual(doc.before, "the cat")
    }

    /// French "l'" is not a closing quote.
    func testAFrenchElisionStaysAgainstTheSwipedWord() {
        let languages = AppGroupConfig.keyboardLanguages
        defer { AppGroupConfig.keyboardLanguages = languages }
        AppGroupConfig.keyboardLanguages = KeyboardLanguageSettings(enabled: [.french])
        for apostrophe in ["'", "’"] {
            start()
            typeLetters("l" + apostrophe)
            vm.commitSwipe(words: ["homme"])
            XCTAssertEqual(doc.before, "l" + apostrophe + "homme")
        }
    }

    // MARK: Capitals

    /// The space a swipe adds can start a sentence, or a word in a field where each has a capital.
    func testTheCapitalComesWithTheSpaceTheSwipeAdds() {
        var now: CFTimeInterval = 100
        func text(_ typed: String, _ field: UITextAutocapitalizationType, shiftTaps: Int = 0, word: String) -> String {
            start(autocapitalization: field)
            vm.shiftClock = { now }
            typeLetters(typed)
            for _ in 0..<shiftTaps { now += 1; vm.handleShiftTap() }
            vm.commitSwipe(words: [word])
            return doc.before
        }
        XCTAssertEqual(text("hello.", .sentences, word: "there"), "hello. There")
        XCTAssertEqual(text("New", .words, word: "york"), "New York")
        XCTAssertEqual(text("teh", .words, word: "cat"), "the Cat", "after a correction too")
        XCTAssertEqual(text("hello", .sentences, word: "there"), "hello there")
        XCTAssertEqual(text("hello", .sentences, shiftTaps: 1, word: "there"), "hello There", "a tapped shift stays")
        XCTAssertEqual(text("hello.", .sentences, shiftTaps: 2, word: "there"), "hello. there", "also when it was tapped off")
        XCTAssertEqual(text("hello.", .none, word: "there"), "hello. there")
    }

    func testASwipeInsideAWordCorrectsNothing() {
        typeLetters("teh")
        doc.adjustCursor(by: -1)
        vm.commitSwipe(words: ["cat"])
        XCTAssertEqual(doc.fullText, "te cath")
    }

    /// Only letters that were tapped are corrected: the word before the cursor can be the last swipe's, also when the keyboard
    /// has read it back from the field.
    func testASwipedWordIsNeverCorrectedByTheNextSwipe() {
        vm.commitSwipe(words: ["teh"])
        vm.commitSwipe(words: ["cat"])
        XCTAssertEqual(doc.before, "teh cat")

        doc.reset(before: "teh")
        appear()
        XCTAssertEqual(vm.activeWordPrefix, "teh")
        vm.commitSwipe(words: ["cat"])
        XCTAssertEqual(doc.before, "teh cat")
    }

    // MARK: An app that shows the text late

    func testSpacingAndBackspaceWhenTheAppIsBehind() {
        for saysNil in [false, true] { checkSpacingAndBackspaceWhenTheAppIsBehind(saysNilWhenEmpty: saysNil) }
    }

    private func checkSpacingAndBackspaceWhenTheAppIsBehind(saysNilWhenEmpty: Bool) {
        start(autocapitalization: .sentences, saysNilWhenEmpty: saysNilWhenEmpty)
        doc.keystrokeLag = 1
        vm.commitSwipe(words: ["hello"])
        XCTAssertEqual(vm.shiftState, .lowercase, "the field isn't empty any more, whatever the app shows")
        doc.keystrokeDone()
        XCTAssertEqual(doc.hostBefore, "")
        vm.commitSwipe(words: ["there"])
        XCTAssertEqual(doc.before, "Hello there")
        doc.keystrokeDone()
        XCTAssertEqual(doc.hostBefore, "Hello")
        vm.beginDeletePress(); vm.endDeletePress()
        XCTAssertEqual(doc.before, "Hello ", "the whole word")
    }

    func testAMistypedWordIsCorrectedWhenTheAppIsBehind() {
        for (lag, shown) in [(1, "te"), (5, "")] {
            start(saysNilWhenEmpty: true)
            doc.keystrokeLag = lag
            for ch in "teh" { typeLetters(String(ch)); doc.keystrokeDone() }
            XCTAssertEqual(doc.hostBefore, shown)
            vm.commitSwipe(words: ["cat"])
            XCTAssertEqual(doc.before, "the cat")
        }
    }

    /// Right after the cursor moved nothing is known but what the app shows, and the tapped letters.
    func testLettersTheAppDoesntShowYetAfterACursorMove() {
        doc.reset(before: "hello ")
        appear()
        vm.moveCursor(by: -1)
        vm.moveCursor(by: 1)
        doc.opLag = 3
        typeLetters("teh")
        XCTAssertEqual(doc.hostBefore, "hello ")
        vm.commitSwipe(words: ["cat"])
        XCTAssertEqual(doc.before, "hello the cat")
    }

    /// Some apps never show their text. After a pause the word still being typed is not taken for an edit made there.
    func testAnAppThatNeverShowsItsText() async throws {
        start(saysNilWhenEmpty: true)
        vm.documentContextBeforeInputProvider = { nil }
        typeLetters("teh")
        try await Task.sleep(nanoseconds: UInt64((HostTextShadow.maxLagSeconds + 0.1) * 1_000_000_000))
        vm.handleSpaceTap()
        XCTAssertEqual(doc.before, "the ")
        vm.commitSwipe(words: ["cat"])
        vm.commitSwipe(words: ["sat"])
        XCTAssertEqual(doc.before, "the cat sat")
    }

    /// Nil from a keyboard that isn't shown says nothing about the field.
    func testNothingIsKnownOfAFieldThatCantBeRead() {
        vm.commitSwipe(words: ["hello"])
        vm.documentContextBeforeInputProvider = { nil }
        vm.canReadHost = { false }
        appear()
        vm.keysInsert("x")
        XCTAssertEqual(vm.barContextBefore, "")
    }

    // MARK: Before the word is in

    func testQuickSwipesAllGoInInOrder() async {
        for word in ["people", "would", "think"] { swipe(word) }
        await settle()
        XCTAssertEqual(doc.before, "people would think")
    }

    func testAKeyRightAfterASwipeComesAfterItsWord() async {
        let keys: [(name: String, press: (KeyboardViewModel) -> Void, text: String)] = [
            ("letter", { $0.handleCharacterTap("a") }, "people a"),
            ("comma", { $0.handleCharacterTap(",") }, "people,"),
            ("space", { $0.handleSpaceTap() }, "people "),
            ("return", { $0.handleReturnTap() }, "people\n"),
            ("delete", { $0.beginDeletePress(); $0.endDeletePress() }, ""),
            ("cursor", { $0.moveCursor(by: -1) }, "peopl"),
            ("shift", { $0.handleShiftTap() }, "people"),
            ("suggestion", { $0.applySuggestion(TextSuggestion(text: "other", kind: .prediction)) }, "people"),
        ]
        for key in keys {
            start()
            swipe("people")
            key.press(vm)
            await settle()
            XCTAssertEqual(doc.before, key.text, key.name)
        }
        start()
        swipe("people")
        vm.handleShiftTap()
        await settle()
        XCTAssertEqual(vm.shiftState, .shifted, "for the next letter")

        // These only read the text or leave the field, so the word has to be in at once.
        let readers: [(KeyboardViewModel) -> Void] = [{ $0.beginTrackpadMode() }, { $0.useAutoFillKeyboard() }]
        for (i, read) in readers.enumerated() {
            start()
            swipe("people")
            read(vm)
            XCTAssertEqual(doc.before, "people", "reader \(i)")
        }
    }

    /// Return on its own turn, as after a correction: apps that send on return look for a change that is only a line break.
    func testReturnRightAfterASwipeGoesInOnItsOwnTurn() async {
        swipe("people")
        vm.handleReturnTap()
        XCTAssertEqual(doc.before, "people")
        await settle()
        XCTAssertEqual(doc.before, "people\n")
    }

    /// A web page would handle a return on its own turn before the word.
    func testReturnRightAfterASwipeStaysWithTheWordInAWebField() {
        start(autocorrection: .yes)
        swipe("people")
        vm.handleReturnTap()
        XCTAssertEqual(doc.before, "people\n")
    }

    /// A clip, a finished dictation, a spoken command or a rewrite that lands while the word is being worked out.
    func testALateResultComesAfterTheSwipedWord() async {
        swipe("people")
        vm.barInsert(" clip")
        await settle()
        XCTAssertEqual(doc.before, "people clip")

        start()
        swipe("people")
        vm.insertDictatedTranscript("would")
        await settle()
        XCTAssertEqual(doc.before, "people would")

        start()
        swipe("people")
        vm.finishDictation(with: "Delete that.")
        await settle()
        XCTAssertEqual(doc.before, "", "the command is about the swiped word")

        start()
        doc.reset(before: "teh sentence")
        appear()
        swipe("people")
        XCTAssertFalse(vm.applyRewrite(RewriteTarget(text: "teh sentence", source: .sentence), with: "the sentence", notice: ""))
        await settle()
        XCTAssertEqual(doc.before, "teh sentence people", "the text changed, so nothing is replaced")
    }

    func testTheWordIsInBeforeTheKeyboardLeavesTheText() async {
        var atGlobe: String?
        vm.nextKeyboardHandler = { [weak self] in atGlobe = self?.doc.before }
        swipe("people")
        vm.handleGlobeTap()
        XCTAssertEqual(atGlobe, "people")

        start()
        swipe("people")
        vm.startDictation()
        XCTAssertEqual(doc.before, "people")
        vm.state = .idle

        let controller = KeyboardViewController(nibName: nil, bundle: nil)
        controller.loadViewIfNeeded()
        start(controller.viewModelForTesting)
        swipe("people")
        controller.viewWillDisappear(false)
        XCTAssertEqual(doc.before, "people")
        await settle()
        XCTAssertEqual(doc.before, "people", "only once")
    }

    func testASwipesWordNeverGoesIntoAnotherField() async {
        // The keyboard appears for the next field.
        swipe("people")
        doc.reset(before: "another field")
        appear()
        await settle()
        XCTAssertEqual(doc.before, "another field")

        // The host moves to it without the keyboard appearing again.
        start()
        swipe("people")
        doc.reset(before: "another field")
        vm.handleTextDidChange(traits: FieldTraits(autocapitalizationType: .none))
        await settle()
        XCTAssertEqual(doc.before, "another field")

        // Only the field's identity says so.
        start()
        var field = UUID()
        vm.voice.documentIdentifier = { field }
        swipe("people")
        field = UUID()
        vm.handleCharacterTap("a")
        await settle()
        XCTAssertEqual(doc.before, "a")
    }

    // MARK: Moving to another field with the keyboard open

    /// The keyboard is open in one field; the host moves to another, which iOS reports as a text change.
    private func startInAField(_ autocapitalization: UITextAutocapitalizationType, saysNilWhenEmpty: Bool = false, hasIdentifier: Bool = true) {
        start(autocapitalization: autocapitalization, saysNilWhenEmpty: saysNilWhenEmpty)
        field = hasIdentifier ? UUID() : nil
        vm.voice.documentIdentifier = { [unowned self] in self.field }
        appear(autocapitalization: autocapitalization)
    }

    private func moveToAnotherField(_ text: String = "", _ autocapitalization: UITextAutocapitalizationType = .sentences) {
        if field != nil { field = UUID() }
        doc.reset(before: text)
        vm.handleTextDidChange(traits: FieldTraits(autocapitalizationType: autocapitalization))
    }

    func testAnotherEmptyFieldStartsWithItsCapital() {
        for saysNil in [false, true] {
            for hasIdentifier in [false, true] {
                startInAField(.none, saysNilWhenEmpty: saysNil, hasIdentifier: hasIdentifier)
                moveToAnotherField()
                XCTAssertEqual(vm.shiftState, .shifted, "a tapped letter; nil: \(saysNil), identifier: \(hasIdentifier)")
                vm.commitSwipe(words: ["hello"])
                XCTAssertEqual(doc.before, "Hello", "nil: \(saysNil), identifier: \(hasIdentifier)")
                XCTAssertEqual(vm.shiftState, .lowercase)
                typeLetters("a")
                XCTAssertEqual(doc.before, "Hello a")
            }
        }
    }

    /// An empty field looks like the one before it did a few letters ago: right after the last key, and once its echo is due.
    func testAnEmptyFieldRightAfterTypingInAnother() async throws {
        for saysNil in [false, true] {
            for wait: UInt64 in [0, 160] {
                startInAField(.sentences, saysNilWhenEmpty: saysNil)
                typeLetters("teh")
                XCTAssertEqual(vm.shiftState, .lowercase)
                try await Task.sleep(nanoseconds: wait * 1_000_000)
                moveToAnotherField()
                XCTAssertEqual(vm.shiftState, .shifted, "nil: \(saysNil), after \(wait) ms")
                vm.commitSwipe(words: ["cat"])
                XCTAssertEqual(doc.before, "Cat", "nil: \(saysNil), after \(wait) ms")
            }
        }
    }

    /// iOS can name the new field before it shows its text.
    func testTheNewFieldsTextComesLate() {
        startInAField(.sentences)
        typeLetters("hello")
        moveToAnotherField("hello")
        doc.reset()
        vm.handleTextDidChange(traits: FieldTraits(autocapitalizationType: .sentences))
        XCTAssertEqual(vm.shiftState, .shifted)
    }

    func testNothingCarriesOverToAFieldWithTheSameText() async {
        startInAField(.none)
        typeLetters("teh")
        vm.handleSpaceTap()
        XCTAssertEqual(doc.before, "the ")
        moveToAnotherField("the ", .none)
        vm.beginDeletePress(); vm.endDeletePress()
        XCTAssertEqual(doc.before, "the", "the correction was made in the other field")

        startInAField(.none)
        vm.commitSwipe(words: ["hello"])
        moveToAnotherField("hello", .none)
        XCTAssertNil(vm.lastSwipedWord)
        vm.beginDeletePress(); vm.endDeletePress()
        XCTAssertEqual(doc.before, "hell")

        startInAField(.none, hasIdentifier: false)
        swipe("people")
        moveToAnotherField()
        await settle()
        XCTAssertEqual(doc.before, "")

        // Shift was tapped for the other field: with and without typing there, and also when the keyboard appears again.
        for (typed, appears) in [("hello", false), ("", false), ("", true)] {
            startInAField(.sentences)
            typeLetters(typed)
            vm.handleShiftTap()
            if appears { doc.reset(before: "hello."); appear(autocapitalization: .sentences) } else { moveToAnotherField("hello.") }
            vm.commitSwipe(words: ["there"])
            XCTAssertEqual(doc.before, "hello. There", "typed: \(typed), appears: \(appears)")
        }
    }

    /// A late echo in the same field changes nothing. Only new capitals count, also where web fields share an identifier.
    func testALateEchoInTheSameFieldKeepsTheTappedShift() async throws {
        for hasIdentifier in [false, true] {
            startInAField(.sentences, hasIdentifier: hasIdentifier)
            vm.commitSwipe(words: ["hello"])
            vm.handleShiftTap()
            try await Task.sleep(nanoseconds: 160_000_000)
            vm.handleTextDidChange(traits: FieldTraits(autocapitalizationType: .sentences))
            XCTAssertNotNil(vm.lastSwipedWord)
            vm.commitSwipe(words: ["there"])
            XCTAssertEqual(doc.before, "Hello There")
        }

        startInAField(.none)
        vm.handleTextDidChange(traits: FieldTraits(autocapitalizationType: .sentences))
        XCTAssertEqual(vm.shiftState, .shifted)
    }

    func testAFieldsOwnCapsLockEndsWithTheField() {
        for hasIdentifier in [false, true] {
            startInAField(.allCharacters, hasIdentifier: hasIdentifier)
            XCTAssertEqual(vm.shiftState, .capsLock)
            vm.commitSwipe(words: ["hello"])
            XCTAssertEqual(doc.before, "HELLO")
            XCTAssertEqual(vm.shiftState, .capsLock, "it stays on in its field")
            moveToAnotherField()
            XCTAssertEqual(vm.shiftState, .shifted)
            vm.commitSwipe(words: ["hello"])
            XCTAssertEqual(doc.before, "Hello")
        }
        startInAField(.allCharacters)
        moveToAnotherField("", .allCharacters)
        XCTAssertEqual(vm.shiftState, .capsLock, "the next field asks for it too")
        appear(autocapitalization: .none)
        XCTAssertEqual(vm.shiftState, .lowercase, "the keyboard appears for another field")
    }

    func testATappedCapsLockStaysInTheNextField() {
        // Also in a field with all capitals, where the first tap turns the field's own off.
        for (field, taps) in [(UITextAutocapitalizationType.sentences, 2), (.allCharacters, 3)] {
            startInAField(field)
            for _ in 0..<taps { vm.handleShiftTap() }
            XCTAssertEqual(vm.shiftState, .capsLock)
            moveToAnotherField("", .none)
            XCTAssertEqual(vm.shiftState, .capsLock)
            appear()
            XCTAssertEqual(vm.shiftState, .capsLock)
        }
    }

    // MARK: After the word

    func testReturnAndAnotherFieldForgetTheSwipedWord() {
        vm.commitSwipe(words: ["hello"])
        vm.handleReturnTap()
        XCTAssertNil(vm.lastSwipedWord)

        vm.commitSwipe(words: ["hello"])
        doc.reset(before: "say hello")
        appear()
        vm.beginDeletePress(); vm.endDeletePress()
        XCTAssertEqual(doc.before, "say hell", "a word this keyboard didn't swipe goes letter by letter")
    }
}
