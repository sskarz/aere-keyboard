import XCTest
import UIKit

/// Spoken punctuation, mid-sentence casing, push-to-talk and interrupted-dictation recovery (ideas from Hex).
final class DictationTextFormatterTests: XCTestCase {
    private func spoken(_ text: String) -> String { DictationTextFormatter.applySpokenCommands(text) }

    func testSpokenPunctuationBecomesSymbols() {
        XCTAssertEqual(spoken("Hello comma world period"), "Hello, world.")
        XCTAssertEqual(spoken("Is it ready question mark"), "Is it ready?")
        XCTAssertEqual(spoken("wow exclamation point that's great"), "wow! That's great")
        XCTAssertEqual(spoken("three things colon eggs comma milk"), "three things: eggs, milk")
        XCTAssertEqual(spoken("first semicolon second"), "first; second")
        XCTAssertEqual(spoken("done full stop"), "done.")
    }

    func testRecognizerPunctuationAroundACommandIsAbsorbed() {
        XCTAssertEqual(spoken("Hello, comma, world."), "Hello, world.")
        XCTAssertEqual(spoken("Thanks. Period."), "Thanks.")
        XCTAssertEqual(spoken("Really, question mark."), "Really?")
    }

    func testLineBreaks() {
        XCTAssertEqual(spoken("Thanks. New line. Bye."), "Thanks.\nBye.")
        XCTAssertEqual(spoken("dear Sam new paragraph thanks for coming"), "dear Sam\n\nThanks for coming")
        XCTAssertEqual(spoken("milk new line eggs new line bread"), "milk\nEggs\nBread")
        XCTAssertEqual(spoken("see you new line"), "see you\n")
        XCTAssertEqual(spoken("New line, hello"), "\nHello")
    }

    func testCommandWordsInsideOtherWordsAreLeftAlone() {
        XCTAssertEqual(spoken("The commander was in a coma"), "The commander was in a coma")
        XCTAssertEqual(spoken("periodic newline colonial"), "periodic newline colonial")
    }

    func testPlainTextIsUnchanged() {
        XCTAssertEqual(spoken("Hey, I'm running a little late."), "Hey, I'm running a little late.")
        XCTAssertEqual(spoken("Meet at 3:30, OK?"), "Meet at 3:30, OK?")
    }

    func testMidSentenceDictationStartsLowercase() {
        XCTAssertEqual(DictationTextFormatter.adaptToContext("Maybe we go", before: "I was thinking"), "maybe we go")
        XCTAssertEqual(DictationTextFormatter.adaptToContext("The bus is late", before: "and "), "the bus is late")
        XCTAssertEqual(DictationTextFormatter.adaptToContext("Let's meet", before: "ok so"), "let's meet")
    }

    func testNamesAcronymsAndIKeepTheirCapitals() {
        XCTAssertEqual(DictationTextFormatter.adaptToContext("Paris is nice", before: "I think"), "Paris is nice")
        XCTAssertEqual(DictationTextFormatter.adaptToContext("I agree", before: "and"), "I agree")
        XCTAssertEqual(DictationTextFormatter.adaptToContext("NASA called", before: "so"), "NASA called")
        XCTAssertEqual(DictationTextFormatter.adaptToContext("I'm in", before: "count me"), "I'm in")
    }

    func testSentenceStartsAreCapitalized() {
        XCTAssertEqual(DictationTextFormatter.adaptToContext("hello there", before: ""), "Hello there")
        XCTAssertEqual(DictationTextFormatter.adaptToContext("hello", before: "Done. "), "Hello")
        XCTAssertEqual(DictationTextFormatter.adaptToContext("hello", before: "Done?\n"), "Hello")
        XCTAssertEqual(DictationTextFormatter.adaptToContext("so yes", before: "Wow!"), "So yes")
    }

    func testInsertionAddsSpacingAndLineBreaks() {
        typealias VM = KeyboardViewModel
        XCTAssertEqual(VM.composeDictationInsertion("Maybe tomorrow", framing: .init(), context: "See you"), " maybe tomorrow")
        XCTAssertEqual(VM.composeDictationInsertion("bye", framing: .init(leading: "\n"), context: "Thanks"), "\nBye")
        XCTAssertEqual(VM.composeDictationInsertion("Apples", framing: .init(trailing: "\n"), context: ""), "Apples\n")
        XCTAssertEqual(VM.composeDictationInsertion(", and more", framing: .init(), context: "apples"), ", and more")
        XCTAssertEqual(VM.composeDictationInsertion("", framing: .init(leading: "\n"), context: "Hi"), "\n")
        XCTAssertEqual(VM.composeDictationInsertion("ok", framing: .init(), context: "Hi. "), "Ok")
    }

    func testFramingSplitsOuterLineBreaks() {
        let (framing, body) = DictationFraming.split("\nHello\nthere\n\n")
        XCTAssertEqual(framing, DictationFraming(leading: "\n", trailing: "\n\n"))
        XCTAssertEqual(body, "Hello\nthere")
    }
}

@MainActor
final class DictationFlowTests: XCTestCase {
    private var text = ""
    private var vm: KeyboardViewModel!

    override func setUp() async throws {
        try await super.setUp()
        text = ""
        AppGroupConfig.interruptedDictation = nil
        HeldDictationStore.removeAll()
        InProgressRecording.removeAll()
        vm = KeyboardViewModel()
        vm.insertTextHandler = { [unowned self] in self.text.append($0) }
        vm.deleteBackwardHandler = { [unowned self] in if !self.text.isEmpty { self.text.removeLast() } }
        vm.documentContextBeforeInputProvider = { [unowned self] in self.text }
        vm.documentContextAfterInputProvider = { "" }
        vm.hasTextProvider = { [unowned self] in !self.text.isEmpty }
        vm.postProcessorProvider = { nil } // cleanup off: insert straight away
        vm.hasFullAccess = true
    }

    override func tearDown() async throws {
        AppGroupConfig.interruptedDictation = nil
        HeldDictationStore.removeAll()
        InProgressRecording.removeAll()
        try await super.tearDown()
    }

    func testFinishedDictationAppliesSpokenCommandsAndContextCasing() {
        text = "I was thinking"
        vm.finishDictation(with: "Maybe we go comma then eat period New line. See you")
        XCTAssertEqual(text, "I was thinking maybe we go, then eat.\nSee you")
    }

    func testTrailingSpokenLineBreakIsKept() {
        text = "Shopping list:"
        vm.finishDictation(with: "new line milk new line")
        XCTAssertEqual(text, "Shopping list:\nMilk\n")
    }

    func testHoldingTheMicMakesReleaseFinishTheDictation() {
        vm.startSyntheticDictation(style: .bars)
        XCTAssertEqual(vm.state, .recording)
        vm.micPressReachedHoldThreshold()
        XCTAssertTrue(vm.isPushToTalkHeld)
        vm.micPressEnded(heldFor: 0.8, startedRecording: true)
        XCTAssertFalse(vm.isPushToTalkHeld)
        XCTAssertEqual(vm.state, .idle, "release finished the dictation")
    }

    func testAQuickTapKeepsRecording() {
        vm.startSyntheticDictation(style: .bars)
        vm.micPressEnded(heldFor: 0.1, startedRecording: true)
        XCTAssertEqual(vm.state, .recording, "a tap starts dictation and leaves it running until ✓")
        _ = vm.stopSyntheticDictation()
    }

    /// The main thread was busy (the keyboard just came up): the threshold's timer fired before the lift was seen.
    func testAQuickTapSeenLateKeepsRecording() {
        vm.startSyntheticDictation(style: .bars)
        vm.micPressReachedHoldThreshold()
        vm.micPressEnded(heldFor: KeyboardViewModel.micHeldFor(finger: 0.08, seen: 0.6), startedRecording: true)
        XCTAssertFalse(vm.isPushToTalkHeld)
        XCTAssertEqual(vm.state, .recording, "the finger lifted after 80 ms: a tap, however late it is seen")
        _ = vm.stopSyntheticDictation()
    }

    func testTheMicCountsAsHeldOnlyWhenFingerAndKeyboardAgree() {
        XCTAssertLessThan(KeyboardViewModel.micHeldFor(finger: 0.1, seen: 2), KeyboardViewModel.pushToTalkThreshold)
        XCTAssertLessThan(KeyboardViewModel.micHeldFor(finger: 0.5, seen: 0.2), KeyboardViewModel.pushToTalkThreshold)
        XCTAssertGreaterThanOrEqual(KeyboardViewModel.micHeldFor(finger: 0.8, seen: 0.7), KeyboardViewModel.pushToTalkThreshold)
    }

    func testAPressThatDidNotStartRecordingDoesNothingOnRelease() {
        vm.startSyntheticDictation(style: .bars)
        vm.micPressEnded(heldFor: 2, startedRecording: false)
        XCTAssertEqual(vm.state, .recording)
        _ = vm.stopSyntheticDictation()
    }

    func testDismissingTheKeyboardMidDictationOffersItBack() {
        vm.startSyntheticDictation(style: .bars)
        vm.partialText = "so the plan is new line call Sam"
        vm.interruptDictationForDisappearance()
        XCTAssertEqual(vm.state, .idle)
        XCTAssertEqual(text, "", "nothing is inserted into whatever field comes next")

        vm.offerInterruptedDictationIfAny()
        XCTAssertEqual(vm.recoverableDictation, "so the plan is new line call Sam")

        text = "Notes:"
        vm.pasteRecoverableDictation()
        XCTAssertEqual(text, "Notes: so the plan is\nCall Sam")
        XCTAssertNil(vm.recoverableDictation)
        XCTAssertNil(HeldDictationStore.current(), "pasted once, then forgotten")
    }

    /// Owner, 2026-11-29: the chip stayed in the way of the suggestions, so it no longer comes back with the keyboard:
    /// the ••• menu's Paste Dictation has it.
    func testRecoveryOfferStepsAsideWhenTheUserTypesAndStaysInTheMenu() {
        AppGroupConfig.interruptedDictation = "hello there" // the older store is taken over once
        vm.offerInterruptedDictationIfAny()
        XCTAssertEqual(vm.recoverableDictation, "hello there")
        XCTAssertNil(AppGroupConfig.interruptedDictation)
        vm.dismissCleanupUndo() // what typing / picking a suggestion / starting dictation call
        XCTAssertNil(vm.recoverableDictation, "the chip steps aside while typing")
        vm.offerInterruptedDictationIfAny()
        XCTAssertNil(vm.recoverableDictation, "not offered again in the same appearance")
        XCTAssertNotNil(HeldDictationStore.current(), "still held")
        vm.refreshState(hasFullAccess: true, needsInputModeSwitchKey: false, traits: FieldTraits())
        vm.offerInterruptedDictationIfAny()
        XCTAssertNil(vm.recoverableDictation, "the keyboard came back: still not on the bar")
        XCTAssertEqual(vm.heldMenuChip?.text, "hello there", "the menu offers it")
    }

    func testNothingIsSavedWhenNothingWasHeard() {
        vm.startSyntheticDictation(style: .bars)
        vm.interruptDictationForDisappearance()
        vm.offerInterruptedDictationIfAny()
        XCTAssertNil(vm.recoverableDictation)
    }
}
