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

    override func setUp() async throws {
        try await super.setUp()
        AppGroupConfig.clearLearnedWords()
        AppGroupConfig.autocorrectEnabled = true
        AppGroupConfig.autoCapitalizationEnabled = true
        start()
    }

    /// A fresh field and keyboard.
    private func start(_ existing: KeyboardViewModel? = nil, autocapitalization: UITextAutocapitalizationType = .none) {
        doc = LaggingDocument()
        vm = existing ?? KeyboardViewModel()
        vm.usePersonalLanguage(PersonalLanguage(defaults: nil))
        vm.insertTextHandler = { [weak doc] in doc?.insert($0) }
        vm.deleteBackwardHandler = { [weak doc] in doc?.deleteBackward() }
        vm.adjustTextPositionHandler = { [weak doc] in doc?.adjustCursor(by: $0) }
        vm.documentContextBeforeInputProvider = { [weak doc] in doc?.hostBefore }
        vm.documentContextAfterInputProvider = { [weak doc] in doc?.after }
        vm.hasTextProvider = { [weak doc] in !(doc?.fullText.isEmpty ?? true) }
        appear(autocapitalization: autocapitalization)
    }

    private func appear(autocapitalization: UITextAutocapitalizationType = .none) {
        vm.refreshState(hasFullAccess: false, needsInputModeSwitchKey: false, traits: FieldTraits(autocapitalizationType: autocapitalization))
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

    /// With the swipe read by the decoder too, which gets "the" as its context.
    func testAMistypedWordBeforeADecodedSwipeIsCorrected() async {
        typeLetters("teh")
        swipe("people")
        await settle()
        XCTAssertEqual(doc.before, "the people")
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
        start(autocapitalization: .sentences)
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
        doc.keystrokeLag = 1
        for ch in "teh" { typeLetters(String(ch)); doc.keystrokeDone() }
        XCTAssertEqual(doc.hostBefore, "te")
        vm.commitSwipe(words: ["cat"])
        XCTAssertEqual(doc.before, "the cat")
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
    }

    /// Return on its own turn, as after a correction: apps that send on return look for a change that is only a line break.
    func testReturnRightAfterASwipeGoesInOnItsOwnTurn() async {
        swipe("people")
        vm.handleReturnTap()
        XCTAssertEqual(doc.before, "people")
        await settle()
        XCTAssertEqual(doc.before, "people\n")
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
