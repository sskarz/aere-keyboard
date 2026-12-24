import UIKit
import XCTest

/// Autocorrect acts on a key press only: a pause in typing never changes the text. After a pause, space, return and
/// punctuation still fix the word, and backspace deletes one letter.
@MainActor
final class PauseCommitTests: XCTestCase {
    private var doc: MockDocument!
    private var vm: KeyboardViewModel!

    override func setUp() async throws {
        try await super.setUp()
        AppGroupConfig.clearLearnedWords()
        AppGroupConfig.autocorrectEnabled = true
        doc = MockDocument()
        vm = KeyboardViewModel()
        vm.insertTextHandler = { [weak doc] in doc?.insert($0) }
        vm.deleteBackwardHandler = { [weak doc] in doc?.deleteBackward() }
        vm.adjustTextPositionHandler = { [weak doc] in doc?.adjustCursor(by: $0) }
        vm.documentContextBeforeInputProvider = { [weak doc] in doc?.before }
        vm.documentContextAfterInputProvider = { [weak doc] in doc?.after }
        vm.hasTextProvider = { [weak doc] in !(doc?.fullText.isEmpty ?? true) }
        vm.refreshState(hasFullAccess: true, needsInputModeSwitchKey: false,
                        traits: FieldTraits(returnKeyType: .default, keyboardType: .default, autocorrectionType: .default,
                                            autocapitalizationType: .none, isSecureTextEntry: false,
                                            enablesReturnKeyAutomatically: false, hasText: false))
    }

    override func tearDown() async throws {
        AppGroupConfig.clearLearnedWords()
        vm = nil; doc = nil
        try await super.tearDown()
    }

    private func type(_ text: String) {
        for ch in text { ch == " " ? vm.handleSpaceTap() : vm.handleCharacterTap(String(ch)) }
    }

    /// Types `text`, then stops for longer than anyone pauses between two keys of a word.
    private func typeAndPause(_ text: String) async throws {
        type(text)
        try await Task.sleep(nanoseconds: 1_200_000_000)
    }

    // MARK: The pause itself changes nothing

    func testPauseLeavesAMisspelledWordAsTyped() async throws {
        try await typeAndPause("good morfing")
        XCTAssertEqual(doc.before, "good morfing")
    }

    func testPauseLeavesAShortTypoAsTyped() async throws {
        try await typeAndPause("teh")
        XCTAssertEqual(doc.before, "teh")
    }

    func testTypingOnAfterAPauseContinuesTheSameWord() async throws {
        try await typeAndPause("teh")
        type("m")
        XCTAssertEqual(doc.before, "tehm")
    }

    // MARK: The next key still corrects

    func testSpaceAfterAPauseCorrects() async throws {
        try await typeAndPause("good morfing")
        vm.handleSpaceTap()
        XCTAssertEqual(doc.before, "good morning ")
    }

    /// The keyboard's own return key is Send in some apps, so it must fix the word first.
    func testReturnAfterAPauseCorrects() async throws {
        try await typeAndPause("good morfing")
        vm.handleReturnTap()
        vm.flushPendingReturn() // the return follows its corrected word one turn later
        XCTAssertEqual(doc.before, "good morning\n")
    }

    func testPunctuationAfterAPauseCorrects() async throws {
        try await typeAndPause("good morfing")
        type(".")
        XCTAssertEqual(doc.before, "good morning.")
    }

    func testReturnWithoutAPauseCorrects() {
        type("good morfing")
        vm.handleReturnTap()
        vm.flushPendingReturn() // the return follows its corrected word one turn later
        XCTAssertEqual(doc.before, "good morning\n")
    }

    // MARK: Backspace

    func testBackspaceAfterAPauseDeletesOneLetter() async throws {
        try await typeAndPause("good morfing")
        vm.beginDeletePress(); vm.endDeletePress()
        XCTAssertEqual(doc.before, "good morfin")
    }
}
