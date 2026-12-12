import UIKit
import XCTest

/// A host's Send button never reaches the keyboard, so a word stopped on ("good morfing") must already be fixed
/// by then. These pin the pause commit (`KeyboardViewModel.applyIdleCommit`) and what it must not break.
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
                        traits: FieldTraits(returnKeyType: .default, keyboardType: .default, autocorrectionType: .yes,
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
        vm.refreshSuggestionsImmediate()
    }

    /// The reported bug: typed "good morfing", stopped, host Send tapped. The text must already say "morning".
    func testPauseAppliesPendingAutocorrectBeforeAHostSend() {
        type("good morfing")
        XCTAssertTrue(vm.applyIdleCommit())
        XCTAssertEqual(doc.before, "good morning")
    }

    func testPauseLeavesAWordAutocorrectWouldNotChange() {
        type("good morning")
        XCTAssertFalse(vm.applyIdleCommit())
        XCTAssertEqual(doc.before, "good morning")
    }

    func testPauseDoesNothingWhenTheHostTextDiffersFromWhatWasTyped() {
        type("good morfing")
        doc.reset(before: "something else entirely") // the host changed under us: never edit blind
        XCTAssertFalse(vm.applyIdleCommit())
        XCTAssertEqual(doc.before, "something else entirely")
    }

    func testPauseDoesNothingMidWord() {
        type("good morfing")
        doc.adjustCursor(by: -2)
        XCTAssertFalse(vm.applyIdleCommit())
    }

    func testPauseDoesNothingWithAutocorrectOff() {
        AppGroupConfig.autocorrectEnabled = false
        vm.refreshState(hasFullAccess: true, needsInputModeSwitchKey: false,
                        traits: FieldTraits(autocorrectionType: .no, autocapitalizationType: .none))
        type("good morfing")
        XCTAssertFalse(vm.applyIdleCommit())
        XCTAssertEqual(doc.before, "good morfing")
    }

    /// Resuming the same word after a pause must give the user's own word back, not "morningx".
    func testTypingOnAfterAPauseCommitRestoresTheWordAsTyped() {
        type("good morf")
        // "morf" may not be an autocorrect case; use a word that is, then continue it.
        doc.reset(); vm.refreshState(hasFullAccess: true, needsInputModeSwitchKey: false, traits: FieldTraits(autocapitalizationType: .none))
        type("teh")
        XCTAssertTrue(vm.applyIdleCommit())
        XCTAssertEqual(doc.before, "the")
        type("m")
        XCTAssertEqual(doc.before, "tehm")
    }

    func testSpaceAfterAPauseCommitKeepsTheFixWithoutDoubleCorrecting() {
        type("good morfing")
        XCTAssertTrue(vm.applyIdleCommit())
        vm.handleSpaceTap()
        XCTAssertEqual(doc.before, "good morning ")
    }

    func testReturnAfterAPauseCommitKeepsTheFix() {
        type("good morfing")
        XCTAssertTrue(vm.applyIdleCommit())
        vm.handleReturnTap()
        XCTAssertEqual(doc.before, "good morning\n")
    }

    /// Return and punctuation themselves still fix the word (the keyboard's own return is Send in some apps).
    func testReturnStillAppliesAPendingAutocorrect() {
        type("good morfing")
        vm.handleReturnTap()
        XCTAssertEqual(doc.before, "good morning\n")
    }

    func testBackspaceAfterAPauseCommitRestoresWhatWasTyped() {
        type("good teh")
        XCTAssertTrue(vm.applyIdleCommit())
        XCTAssertEqual(doc.before, "good the")
        vm.beginDeletePress(); vm.endDeletePress()
        XCTAssertEqual(doc.before, "good teh")
    }

    func testPauseTimerFiresOnItsOwn() async throws {
        type("good morfing")
        try await Task.sleep(nanoseconds: KeyboardViewModel.idleCommitNanoseconds + 400_000_000)
        XCTAssertEqual(doc.before, "good morning")
    }

    func testAnotherLetterBeforeThePauseCancelsTheTimer() async throws {
        type("teh")
        try await Task.sleep(nanoseconds: KeyboardViewModel.idleCommitNanoseconds / 2)
        type("x")
        try await Task.sleep(nanoseconds: KeyboardViewModel.idleCommitNanoseconds / 2 + 100_000_000)
        XCTAssertEqual(doc.before, "tehx", "the pause restarts from the last letter")
    }

    /// Review finding: a space makes the fix final, so a later letter must never "revert" an earlier word.
    func testLetterAfterSpaceNeverRevertsAnEarlierPauseFix() {
        type("teh")
        XCTAssertTrue(vm.applyIdleCommit())
        vm.handleSpaceTap()
        type("x")
        XCTAssertEqual(doc.before, "the x")
    }

    /// Review finding: a trackpad drag in progress means the cursor or a selection is moving; never edit then.
    func testPauseDoesNothingWhileTheTrackpadIsActive() {
        type("teh")
        vm.beginTrackpadMode()
        XCTAssertFalse(vm.applyIdleCommit())
        XCTAssertEqual(doc.before, "teh")
    }
}
