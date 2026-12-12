import UIKit
import XCTest

/// After a swiped word the keyboard leaves no trailing space (so a following swipe can add one, and Backspace deletes
/// the word whole). Typing letters afterwards must still start a new word: "good morning" + "mom" is
/// "good morning mom", not "good morningmom".
@MainActor
final class SwipeSpacingTests: XCTestCase {
    private var doc: MockDocument!
    private var vm: KeyboardViewModel!

    override func setUp() async throws {
        try await super.setUp()
        AppGroupConfig.clearLearnedWords()
        doc = MockDocument()
        vm = KeyboardViewModel()
        vm.insertTextHandler = { [weak doc] in doc?.insert($0) }
        vm.deleteBackwardHandler = { [weak doc] in doc?.deleteBackward() }
        vm.adjustTextPositionHandler = { [weak doc] in doc?.adjustCursor(by: $0) }
        vm.documentContextBeforeInputProvider = { [weak doc] in doc?.before }
        vm.documentContextAfterInputProvider = { [weak doc] in doc?.after }
        vm.hasTextProvider = { [weak doc] in !(doc?.fullText.isEmpty ?? true) }
        vm.refreshState(hasFullAccess: true, needsInputModeSwitchKey: false, traits: FieldTraits(autocapitalizationType: .none))
    }

    override func tearDown() async throws {
        AppGroupConfig.clearLearnedWords()
        vm = nil; doc = nil
        try await super.tearDown()
    }

    private func typeLetters(_ s: String) { for ch in s { vm.handleCharacterTap(String(ch)) } }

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
}
