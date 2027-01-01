import AVFoundation
import UIKit
import XCTest

// Typing while dictating (DictationTyping.swift). The bug: the live words are marked text, and the first key replaced
// them; at the end the whole recording's text went in on top.

// MARK: - A recognizer per piece

/// One piece's recognizer. `finalText` is what it finishes with (else what it heard last); `holdsFinish` keeps it finishing.
@MainActor
final class PieceBackend: SpeechRecognitionBackend {
    let name = "Fake"
    var onPartial: ((String) -> Void)?
    var finalText: String?
    var holdsFinish = false
    private(set) var buffers = 0
    private(set) var isFinished = false
    private var heard = ""

    func append(_ buffer: AVAudioPCMBuffer) { buffers += 1 }

    func finish(timeout: TimeInterval) async -> String {
        while holdsFinish { try? await Task.sleep(nanoseconds: 2_000_000) }
        isFinished = true
        return finalText ?? heard
    }

    func cancel() {}

    func hear(_ text: String) {
        heard = text
        onPartial?(text)
    }
}

// MARK: - The trail

final class DictationTrailTests: XCTestCase {
    func testTextAfterAPieceIsWhatWasTypedAndDictatedSince() {
        var trail = DictationTrail()
        trail.didInsert("before") // nothing dictated yet: not followed
        XCTAssertTrue(trail.isEmpty)
        let first = trail.add("Meet me at", context: "")
        trail.didInsert(" Ver")
        trail.didInsert("cel")
        let second = trail.add(" at nine", context: "Meet me at Vercel")
        trail.didInsert("!")
        XCTAssertEqual(trail.textAfter(first), " Vercel at nine!")
        XCTAssertEqual(trail.textAfter(second), "!")
        trail.settle(second, as: " at 9")
        XCTAssertEqual(trail.textAfter(first), " Vercel at 9!")
        XCTAssertTrue(trail.hasPending)
        trail.settle(first)
        XCTAssertFalse(trail.hasPending)
        XCTAssertEqual(trail.piece(first)?.text, "Meet me at", "it kept its live words")
    }

    func testDeletingIntoAPieceKeepsWhatIsLeftOfIt() {
        var trail = DictationTrail()
        let id = trail.add("Hello", context: "")
        trail.didInsert("ab")
        trail.didDelete()
        trail.didDelete()
        XCTAssertEqual(trail.piece(id)?.isPending, true, "only typed text went")
        trail.didDelete()
        XCTAssertEqual(trail.piece(id)?.text, "Hell")
        XCTAssertEqual(trail.piece(id)?.isPending, false, "its final text can't bring the deleted letter back")
    }

    func testADeleteGoesPastAPieceWithNoWords() {
        var trail = DictationTrail()
        let first = trail.add("Hi", context: "")
        trail.add("", context: "Hi")
        trail.didDelete()
        XCTAssertEqual(trail.piece(first)?.text, "H")
    }

    func testReachesDictation() {
        var trail = DictationTrail()
        XCTAssertFalse(trail.reachesDictation(wordLength: 4))
        trail.add("Meet me at", context: "")
        XCTAssertTrue(trail.reachesDictation(wordLength: 2))
        trail.didInsert("x")
        XCTAssertTrue(trail.reachesDictation(wordLength: 3), "“atx”")
        trail.didInsert(" Vercel")
        XCTAssertFalse(trail.reachesDictation(wordLength: 6))
    }

    func testWordsAfterTheCaption() {
        XCTAssertEqual(DictationTrail.wordsAfter("red green", in: "Red, green blue."), "blue.")
        XCTAssertEqual(DictationTrail.wordsAfter("red green", in: "Red green."), "")
        XCTAssertEqual(DictationTrail.wordsAfter("send the file", in: "Send the files today"), "today", "its last word changed")
        XCTAssertEqual(DictationTrail.wordsAfter("meet at five thirty with", in: "Meet at 5:30 with Sam"), "Sam")
        XCTAssertEqual(DictationTrail.wordsAfter("", in: "hello there"), "hello there")
        XCTAssertEqual(DictationTrail.wordsAfter("red green", in: "something else"), "", "no way to tell: nothing twice")
        // The caption's last word can also stand earlier in it, and the final text leave the last one out.
        XCTAssertEqual(DictationTrail.wordsAfter("I want to go to", in: "I want to go."), "")
        XCTAssertEqual(DictationTrail.wordsAfter("meet me at the cafe at", in: "Meet me at the cafe."), "")
        XCTAssertEqual(DictationTrail.wordsAfter("I want to go to", in: "I want to go to Rome."), "Rome.")
        XCTAssertEqual(DictationTrail.wordsAfter("to be or not to", in: "To be or not to be."), "be.")
        XCTAssertEqual(DictationTrail.wordsAfter("no no", in: "No no no way."), "no way.")
        XCTAssertEqual(DictationTrail.wordsAfter("bye bye", in: "Bye bye bye Sam."), "bye Sam.")
    }

    func testKnownText() {
        var trail = DictationTrail()
        XCTAssertNil(trail.knownText)
        trail.add(" at", context: "Meet")
        trail.didInsert(" Vercel")
        XCTAssertEqual(trail.knownText, "Meet at Vercel")
    }

    func testLongTypingEndsTheWait() {
        var trail = DictationTrail()
        trail.add("Hi", context: "")
        trail.didInsert(String(repeating: "a", count: DictationTrail.typedLimit + 1))
        XCTAssertFalse(trail.hasPending)
    }

    func testFittingAFinalTextBetweenTheTextAroundIt() {
        XCTAssertEqual(DictationTrail.fitting("Meet me at.", live: "Meet me at", before: " Vercel"), "Meet me at")
        XCTAssertEqual(DictationTrail.fitting("Meet me at.", live: "Meet me at", before: "\n"), "Meet me at.")
        XCTAssertEqual(DictationTrail.fitting("Is it on?", live: "Is it on?", before: " Yes"), "Is it on?", "the live words had it")
        XCTAssertEqual(DictationTrail.fitting("See you.", live: "See you", before: "", endsDictation: true), "See you.")
        XCTAssertEqual(DictationTrail.fitting("See you.", live: "See you", before: ""), "See you", "more is being said")
        XCTAssertEqual(DictationTrail.fitting("Room 5.30", live: "Room five thirty", before: " ok"), "Room 5.30")
    }
}

// MARK: - The shadow's one-step replacement

final class ShadowReplacementTests: XCTestCase {
    func testAHostStillShowingAnOlderTextIsBehindNotElsewhere() {
        var shadow = HostTextShadow()
        shadow.reset(before: "Plan:", after: "")
        shadow.didReplace(last: 0, with: " dinner", at: 1)
        shadow.didReplace(last: 7, with: " dinner with", at: 1)
        shadow.didInsert("!", at: 1)
        XCTAssertEqual(shadow.expectedText, "Plan: dinner with!")
        XCTAssertEqual(shadow.locate(host: "Plan: dinner with!", after: "", now: 1.1), .caughtUp)
        XCTAssertEqual(shadow.locate(host: "Plan: dinner with", after: "", now: 1.1), .behind(1))
        XCTAssertEqual(shadow.locate(host: "Plan: dinner", after: "", now: 1.1), .behind(2))
        XCTAssertEqual(shadow.locate(host: "Plan:", after: "", now: 1.1), .behind(3))
        XCTAssertEqual(shadow.locate(host: "Another paragraph", after: "", now: 1.1), .diverged)
    }
}

// MARK: - Typing while dictating

@MainActor
final class DictationTypingTests: XCTestCase {
    private var host: VoiceTestHost!
    private var vm: KeyboardViewModel!
    private var backends: [PieceBackend] = []
    private var clock: CFTimeInterval = 10
    /// New recognizers finish only when told to.
    private var newBackendsHold = false

    override func setUp() async throws {
        try await super.setUp()
        AppGroupConfig.clearLearnedWords()
        AppGroupConfig.autocorrectEnabled = true
        host = VoiceTestHost()
        clock = 10
        newBackendsHold = false
        VoiceLeftWords.forget()
        start()
    }

    override func tearDown() async throws {
        if vm.isDictationActive { vm.cancelDictation() }
        _ = vm.voiceTakePendingPieces() // or late words still waiting would be held during another test
        HeldDictationStore.removeAll()
        InProgressRecording.removeAll()
        VoiceLeftWords.forget()
        AppGroupConfig.clearLearnedWords()
        AppGroupConfig.voiceLiveTextEnabled = true
        try await super.tearDown()
    }

    private func start(cleanup: DictationPostProcessor? = nil) {
        vm = host.makeViewModel(cleanup: cleanup)
        backends = []
        vm.webViewEngine.makeBackend = { [unowned self] _ in
            let backend = PieceBackend()
            backend.holdsFinish = self.newBackendsHold
            self.backends.append(backend)
            return backend
        }
        vm.voice.now = { [unowned self] in self.clock }
    }

    private var speaker: PieceBackend { backends[backends.count - 1] }

    private func typeKeys(_ text: String) {
        for character in text {
            switch character {
            case " ": vm.handleSpaceTap()
            case "\n": vm.handleReturnTap()
            default: vm.handleCharacterTap(String(character))
            }
        }
    }

    private func waitUntil(_ what: String, timeout: TimeInterval = 3, file: StaticString = #filePath, line: UInt = #line,
                      until condition: () -> Bool) async throws {
        let deadline = Date().addingTimeInterval(timeout)
        while !condition() && Date() < deadline { try await Task.sleep(nanoseconds: 5_000_000) }
        XCTAssertTrue(condition(), what, file: file, line: line)
    }

    /// The recognizer for the words after typing is up, and the piece before them has its final text.
    private func waitForPiece(_ count: Int, file: StaticString = #filePath, line: UInt = #line) async throws {
        try await waitUntil("recognizer \(count)", file: file, line: line) { self.backends.count == count }
        try await waitUntil("piece settled", file: file, line: line) {
            !self.vm.voice.typing.trail.hasPending && self.vm.voice.typing.pending.isEmpty
        }
    }

    /// The recognizers of the ended pieces have finished, and their late words are where they belong. Not `trail.hasPending`
    /// alone: a delete or a cursor move clears that at once.
    private func waitUntilNothingIsLeft(file: StaticString = #filePath, line: UInt = #line) async throws {
        try await waitUntil("nothing left", timeout: 8, file: file, line: line) {
            self.vm.voice.typing.pending.isEmpty && self.vm.voice.typing.late.isEmpty
        }
    }

    private func finish(file: StaticString = #filePath, line: UInt = #line) async throws {
        clock += 2
        vm.confirmDictation()
        try await waitUntil("idle", file: file, line: line) { self.vm.state == .idle }
        XCTAssertEqual(host.marked, "", file: file, line: line)
    }

    // MARK: The bug

    /// Reported on 1.0.1: typing during a dictation erased the dictated words.
    func testTypingKeepsTheDictatedWords() {
        vm.startDictation()
        speaker.hear("Meet me at")
        XCTAssertEqual(host.marked, "Meet me at")
        typeKeys(" Vercel")
        XCTAssertEqual(host.visible, "Meet me at Vercel")
        XCTAssertEqual(host.marked, "", "committed, not marked any more")
        XCTAssertEqual(vm.state, .recording, "still listening")
    }

    func testTheWholeDictationGoesInOnceAroundTheTyping() async throws {
        vm.startDictation()
        speaker.hear("Meet me at")
        speaker.finalText = "Meet me at."
        typeKeys(" Vercel")
        try await waitForPiece(2)
        XCTAssertEqual(host.visible, "Meet me at Vercel", "no period in the middle of the sentence")
        clock += 1.2
        speaker.hear("at nine")
        XCTAssertEqual(host.marked, " at nine", "the next words show after what was typed")
        speaker.finalText = "at nine."
        try await finish()
        XCTAssertEqual(host.text, "Meet me at Vercel at nine.")
    }

    func testTheFinalTextReplacesExactlyItsWords() async throws {
        host.text = "Note:"
        vm.startDictation()
        speaker.hear("call jon")
        speaker.finalText = "Call John tomorrow."
        typeKeys("\n")
        typeKeys("ok")
        try await waitForPiece(2)
        XCTAssertEqual(host.text, "Note: Call John tomorrow.\nok", "a line break was typed next, so the period stays")
        XCTAssertEqual(host.after, "", "the cursor is back at the end")
    }

    /// The cursor moves in UTF-16 units and deletes go by characters.
    func testEmojiTypedAfterTheWords() async throws {
        vm.startDictation()
        speaker.hear("on my weigh")
        speaker.finalText = "On my way."
        vm.barInsert("👨‍👩‍👧")
        vm.barInsert("🇳🇵")
        try await waitForPiece(2)
        XCTAssertEqual(host.text, "On my way👨‍👩‍👧🇳🇵")
        XCTAssertEqual(host.after, "")
    }

    // MARK: Every way to edit

    func testEveryKindOfInsertKeepsTheWords() {
        let edits: [(name: String, edit: () -> Void, expected: String)] = [
            ("character", { self.vm.handleCharacterTap("x") }, "Hi therex"),
            ("space", { self.vm.handleSpaceTap() }, "Hi there "),
            ("punctuation", { self.vm.handleCharacterTap(",") }, "Hi there,"),
            ("swiped word", { self.vm.commitSwipe(words: ["friend"]) }, "Hi there friend"),
            ("emoji and paste", { self.vm.barInsert("👋") }, "Hi there👋"),
            ("editing panel", { self.vm.keysInsert("pasted") }, "Hi therepasted"),
            ("proxy", { self.vm.proxyInsert("!") }, "Hi there!"),
        ]
        for (name, edit, expected) in edits {
            host.text = ""
            start()
            vm.startDictation()
            speaker.hear("Hi there")
            edit()
            XCTAssertEqual(host.visible, expected, name)
            XCTAssertEqual(host.marked, "", name)
            XCTAssertEqual(vm.state, .recording, name)
            vm.cancelDictation()
            XCTAssertEqual(host.visible, expected, "\(name): ✕ leaves what is in the field")
        }
    }

    /// A swiped word is read on another queue: the words are committed when the finger lifts, and the swiped word goes in after
    /// them, before their final text looks for its place.
    func testASwipeStillBeingRead() async throws {
        vm.startDictation()
        speaker.hear("see you their")
        speaker.finalText = "See you there."
        let grid = KeyboardTestLayout.phone.makeGrid()
        let path = syntheticPath("hello", centers: grid.letterKeyCenters)
        vm.handleSwipe(path: path, times: path.indices.map { Double($0) * 0.012 }, keyPositions: grid.letterKeyPositions,
                       keyWidth: grid.letterKeyWidth)
        XCTAssertEqual(host.text, "See you their", "committed at once")
        XCTAssertEqual(host.marked, "")
        try await waitForPiece(2)
        try await waitUntil("the swiped word") { self.host.text != "See you there" && self.host.text != "See you their" }
        XCTAssertTrue(host.text.hasPrefix("See you there "), host.text)
    }

    func testASuggestionGoesInAfterTheWords() {
        vm.startDictation()
        speaker.hear("Meet me at")
        vm.applySuggestion(TextSuggestion(text: "the", kind: .prediction))
        XCTAssertEqual(host.visible, "Meet me at the ", "it replaced no dictated word")
    }

    func testASuggestionReplacesOnlyTheTypedPartOfAWord() {
        vm.startDictation()
        speaker.hear("Meet me at")
        typeKeys("th")
        vm.applySuggestion(TextSuggestion(text: "the", kind: .prediction))
        XCTAssertEqual(host.visible, "Meet me atthe ")
    }

    /// The bar's other reading replaces the whole swiped word, and nothing of the dictated ones before it.
    func testAnotherReadingOfASwipeAfterDictatedWords() async throws {
        vm.startDictation()
        speaker.hear("Meet me at")
        speaker.finalText = "Meet me there."
        vm.commitSwipe(words: ["Anne-Marit", "Helo"])
        XCTAssertEqual(host.visible, "Meet me at Anne-Marit")
        vm.applySuggestion(vm.suggestions[0])
        XCTAssertEqual(host.visible, "Meet me at Helo ")
        try await waitForPiece(2)
        XCTAssertEqual(host.visible, "Meet me there Helo ")
    }

    /// Dictated words came after the swipe: its other reading goes in after them, and replaces neither.
    func testAnotherReadingOfASwipeBeforeDictatedWords() {
        vm.commitSwipe(words: ["Anne-Marit", "Helo"])
        let other = vm.suggestions[0]
        vm.startDictation()
        speaker.hear("tomorrow")
        vm.applySuggestion(other)
        XCTAssertEqual(host.visible, "Anne-Marit tomorrow Helo ")
    }

    func testASwipedNameAfterDictatedWordsIsNotCorrected() {
        vm.startDictation()
        speaker.hear("ask")
        vm.commitSwipe(words: ["helo"])
        XCTAssertEqual(host.visible, "Ask helo")
        typeKeys(" ")
        XCTAssertEqual(host.visible, "Ask helo ")
    }

    func testAWordThatIsPartlyDictatedIsNotLearned() {
        vm.startDictation()
        speaker.hear("Meet me at")
        typeKeys("zqx")
        vm.applySuggestion(TextSuggestion(text: "atzqx", kind: .literal))
        XCTAssertEqual(host.visible, "Meet me atzqx ")
        XCTAssertFalse(vm.barIsKnownWord("atzqx"))
    }

    /// A key typed right after dictated words never corrects them.
    func testAutocorrectLeavesDictatedWordsAlone() {
        vm.startDictation()
        speaker.hear("Call teh")
        typeKeys(" ")
        XCTAssertEqual(host.visible, "Call teh ")
    }

    // What the app gets is one thing, what it tells the keyboard another: these look at the field (`VoiceTestHost`).

    func testAKeyRightAfterACaptionKeepsTheWordsOnce() async throws {
        host.text = "Plan:"
        vm.startDictation()
        speaker.hear("meet me")
        host.endTurn()
        speaker.hear("meet me at the office") // in the same turn as the key
        typeKeys("q")
        XCTAssertEqual(host.visible.lowercased(), "plan: meet me at the officeq")
        XCTAssertEqual(host.marked, "")
        try await waitForPiece(2)
        clock += 1.2
        speaker.hear("tomorrow")
        XCTAssertEqual(host.visible.lowercased(), "plan: meet me at the officeq tomorrow")
    }

    func testDeleteRightAfterACaption() {
        host.text = "Plan:"
        vm.startDictation()
        speaker.hear("meet me")
        host.endTurn()
        speaker.hear("meet me there")
        vm.beginDeletePress()
        vm.endDeletePress()
        XCTAssertEqual(host.visible.lowercased(), "plan: meet me ther")
        vm.beginDeletePress()
        vm.endDeletePress()
        XCTAssertEqual(host.visible.lowercased(), "plan: meet me the")
    }

    func testDeleteOnAOneLetterWord() {
        vm.startDictation()
        speaker.hear("I")
        host.endTurn()
        vm.beginDeletePress()
        vm.endDeletePress()
        XCTAssertEqual(host.visible, "")
        typeKeys("a")
        XCTAssertEqual(host.visible.lowercased(), "a")
    }

    /// Apps send on a change that is only a line break.
    func testReturnGoesInOnItsOwnAfterTheWords() async throws {
        vm.startDictation()
        speaker.hear("on my way")
        host.endTurn()
        typeKeys("\n")
        try await waitUntil("return") { self.host.changes.last == "\n" }
        XCTAssertEqual(host.changes.map { $0.lowercased() }, ["on my way", "\n"])
        XCTAssertEqual(host.text.lowercased(), "on my way\n")
    }

    /// ✓, a tap in another field before the final text, and back.
    func testLeavingAfterTheCheckMarkAndComingBackKeepsTheWords() async throws {
        vm.startDictation()
        speaker.hear("call the plumber")
        host.endTurn()
        speaker.holdsFinish = true
        let first = speaker
        clock += 2
        vm.confirmDictation()
        host.moveToOtherField()
        vm.voiceFieldMayHaveChanged()
        vm.voiceUnmarkLeftWords()
        vm.voiceCursorMayHaveMoved()
        first.holdsFinish = false
        try await waitUntil("idle") { self.vm.state == .idle }
        try await waitUntilNothingIsLeft()
        host.moveToOtherField()
        XCTAssertEqual(host.marked.lowercased(), "call the plumber", "still marked there")
        vm.voiceFieldMayHaveChanged()
        vm.voiceUnmarkLeftWords()
        host.endTurn()
        typeKeys("s")
        XCTAssertEqual(host.visible.lowercased(), "call the plumbers")
    }

    /// iOS stops the keyboard without a word: nothing is noted then any more.
    func testWordsStayAfterTheKeyboardWasStopped() {
        vm.startDictation()
        speaker.hear("call the plumber")
        host.endTurn()
        start()
        vm.voiceUnmarkLeftWords(isAppearing: true)
        host.endTurn()
        typeKeys("s")
        XCTAssertEqual(host.visible.lowercased(), "call the plumbers")
    }

    /// The final text comes with the return: its period went into the next message.
    func testNothingOfASentMessageGoesIntoTheNext() async throws {
        host.sendsOnReturn = true
        vm.startDictation()
        speaker.hear("on my way now")
        speaker.finalText = "On my way now."
        host.endTurn()
        typeKeys("\n")
        try await waitUntil("sent") { self.host.changes.last == "\n" }
        try await waitForPiece(2)
        XCTAssertEqual(host.visible, "")
        XCTAssertEqual(host.changes.map { $0.lowercased() }, ["on my way now", "\n"])
    }

    func testDeleteTakesOneCharacter() async throws {
        vm.startDictation()
        speaker.hear("Hello there")
        speaker.finalText = "Hello there."
        vm.beginDeletePress()
        vm.endDeletePress()
        XCTAssertEqual(host.visible, "Hello ther")
        vm.beginDeletePress()
        vm.endDeletePress()
        XCTAssertEqual(host.visible, "Hello the", "the next one works too")
        try await waitForPiece(2)
        XCTAssertEqual(host.visible, "Hello the", "the final text brings nothing back")
    }

    func testTheTrackpadCommitsTheWords() async throws {
        vm.startDictation()
        speaker.hear("Hello there")
        speaker.finalText = "Hello, there."
        vm.beginTrackpadMode()
        XCTAssertEqual(host.text, "Hello there")
        XCTAssertEqual(host.marked, "")
        vm.proxyAdjustPosition(-5)
        vm.endTrackpadMode()
        try await waitForPiece(2)
        XCTAssertEqual(host.visible, "Hello there", "the cursor moved, so the live words stay")
        XCTAssertEqual(host.after, "there", "and the cursor stays where it was put")
    }

    func testShiftIsNoEdit() {
        vm.startDictation()
        speaker.hear("Hello there")
        vm.handleShiftTap()
        XCTAssertEqual(host.marked, "Hello there")
        XCTAssertEqual(backends.count, 1)
    }

    // MARK: When words may be marked

    /// Asking the app for its field's settings nudges the cursor, which must never happen while words are marked. The check for
    /// it reads `voice.live`: whatever the state, marked text in the app shows there.
    func testMarkedTextInTheFieldAlwaysShowsInTheLiveState() async throws {
        func check(_ step: String) {
            XCTAssertEqual(host.marked.isEmpty, vm.voice.live?.marked.isEmpty != false, step)
        }
        vm.startDictation(); check("started")
        speaker.hear("one"); check("live")
        newBackendsHold = true
        backends[0].holdsFinish = true
        typeKeys(" two"); check("typed")
        XCTAssertTrue(vm.voice.typing.trail.hasPending)
        XCTAssertEqual(host.marked, "", "nothing is marked while a piece is being finished")
        backends[0].holdsFinish = false
        try await waitForPiece(2); check("settled")
        clock += 1.2
        speaker.hear("three"); check("next words")
        XCTAssertFalse(host.marked.isEmpty)
        clock += 2
        vm.confirmDictation(); check("finishing")
        typeKeys("!"); check("typed while finishing")
        speaker.holdsFinish = false
        try await waitUntil("idle") { self.vm.state == .idle }
        check("done")
    }

    // Asking iOS for a blank field's settings (`FieldSettingsCheck`) moves the cursor by nothing, which would commit marked words.

    private let blankField = FieldTraits(keyboardAppearance: .default)

    /// Counts the questions; in the host they end marked text, as any cursor move does.
    private func countFieldQuestions(_ count: @escaping () -> Void) {
        vm.adjustTextPositionHandler = { [unowned self] in
            if $0 == 0 {
                XCTAssertEqual(self.host.marked, "", "never while words are marked")
                count()
            }
            self.host.move(by: $0)
        }
    }

    func testAskingForFieldSettingsWaitsForMarkedWords() async throws {
        var asked = 0
        countFieldQuestions { asked += 1 }
        vm.startDictation()
        speaker.hear("see you their")
        speaker.finalText = "See you there."
        vm.handleTextDidChange(traits: blankField)
        XCTAssertEqual(asked, 0, "recording")
        speaker.holdsFinish = true
        clock += 2
        vm.confirmDictation()
        XCTAssertEqual(host.marked, "See you their")
        vm.handleTextDidChange(traits: blankField)
        XCTAssertEqual(asked, 0, "✓, and the words are still marked")
        speaker.holdsFinish = false
        try await waitUntil("idle") { self.vm.state == .idle }
        XCTAssertEqual(host.text, "See you there.")
        vm.handleTextDidChange(traits: blankField)
        XCTAssertEqual(asked, 1, "nothing in the way any more")
    }

    /// While a piece waits for its final text nothing is marked. The question may go out after ✓, and changes nothing.
    func testAskingForFieldSettingsLeavesAWaitingPieceAlone() async throws {
        var asked = 0
        countFieldQuestions { asked += 1 }
        vm.startDictation()
        speaker.hear("see you their")
        speaker.finalText = "See you there."
        backends[0].holdsFinish = true
        typeKeys(" ok")
        vm.handleTextDidChange(traits: blankField)
        XCTAssertEqual(asked, 0, "still recording")
        clock += 2
        vm.confirmDictation()
        let lastEdit = vm.voice.typing.lastHandEditAt
        vm.handleTextDidChange(traits: blankField)
        XCTAssertEqual(asked, 1)
        XCTAssertEqual(vm.voice.typing.lastHandEditAt, lastEdit, "no edit by hand")
        XCTAssertTrue(vm.voice.typing.trail.hasPending, "the piece's place is still known")
        XCTAssertNil(vm.voice.typing.finalPiece)
        backends[0].holdsFinish = false
        try await waitUntil("idle") { self.vm.state == .idle }
        XCTAssertEqual(host.visible, "See you there ok")
    }

    /// A final text goes in with a move back, deletes, an insert and a move forward. No question in between.
    func testAskingForFieldSettingsNeverSplitsAReplacement() async throws {
        var moves: [Int] = []
        vm.adjustTextPositionHandler = { [unowned self] in
            moves.append($0)
            self.host.move(by: $0)
        }
        vm.startDictation()
        speaker.hear("see you their")
        speaker.finalText = "See you there."
        backends[0].holdsFinish = true
        typeKeys(" ok")
        vm.cancelDictation() // the piece still gets its final text, and the state no longer says "recording"
        vm.deleteBackwardHandler = { [unowned self] in
            self.host.deleteBackward()
            self.vm.handleTextDidChange(traits: self.blankField) // an app that answers at once
        }
        backends[0].holdsFinish = false
        try await waitUntil("final text") { self.host.visible == "See you there ok" }
        XCTAssertEqual(moves, [-3, 3])
        vm.handleTextDidChange(traits: blankField)
        XCTAssertEqual(moves, [-3, 3, 0], "afterwards it may")
    }

    func testWordsWaitWhileTypingAndWhileAPieceIsFinishing() async throws {
        vm.startDictation()
        speaker.hear("Meet me at")
        backends[0].holdsFinish = true
        typeKeys(" V")
        XCTAssertEqual(backends.count, 1, "the next recognizer waits for this one to finish")
        backends[0].holdsFinish = false
        try await waitForPiece(2)
        speaker.hear("and")
        XCTAssertEqual(host.marked, "", "never inside a word being typed")
        typeKeys("ercel")
        XCTAssertEqual(host.visible, "Meet me at Vercel")
        clock += 1.2
        vm.voiceTick()
        XCTAssertEqual(host.marked, " and", "shown once typing paused, without a new caption")
    }

    /// The old recognizer's late words belong to the piece it heard.
    func testLateWordsFromTheFinishedRecognizerStayOutOfTheNextPiece() async throws {
        vm.startDictation()
        speaker.hear("Meet me at")
        typeKeys(" Vercel")
        backends[0].onPartial?("Meet me at the")
        XCTAssertEqual(vm.partialText, "")
        try await waitForPiece(2)
        clock += 1.2
        vm.voiceTick()
        XCTAssertEqual(host.visible, "Meet me at Vercel")
    }

    /// Typing before anything was heard changes nothing about the recording, only where the words go.
    func testTypingBeforeAnyWordsMovesTheirStart() async throws {
        vm.startDictation()
        typeKeys("Hi ")
        XCTAssertEqual(backends.count, 1)
        clock += 1.2
        speaker.hear("there")
        XCTAssertEqual(host.visible, "Hi there")
        speaker.finalText = "there."
        try await finish()
        XCTAssertEqual(host.text, "Hi there.")
    }

    // MARK: Keeping the live words

    func testAFinalTextIsNeverWrittenOverAnotherText() async throws {
        vm.startDictation()
        speaker.hear("send the file")
        speaker.finalText = "Send the files."
        backends[0].holdsFinish = true
        typeKeys(" now")
        host.text = "Something else" // sent, or another field's text
        backends[0].holdsFinish = false
        try await waitForPiece(2)
        XCTAssertEqual(host.text, "Something else", "nothing is written over text it doesn't know")
    }

    /// Return sent the message and the app emptied the field: the text before the cursor then looks like the old one cut short
    /// at the line break.
    func testAFinalTextNeverEditsTheNextMessage() async throws {
        vm.startDictation()
        speaker.hear("see you their")
        speaker.finalText = "See you there."
        backends[0].holdsFinish = true
        typeKeys("\n")
        host.text = ""
        typeKeys("Ok")
        backends[0].holdsFinish = false
        try await waitForPiece(2)
        XCTAssertEqual(host.visible, "Ok")
    }

    func testTheHostMustShowTheWholeChange() {
        XCTAssertTrue(HostTextShadow.host("See you their\nOk", endsWith: "their\nOk", showing: 8))
        XCTAssertTrue(HostTextShadow.host("their\u{00A0}ok", endsWith: "See you their ok", showing: 8))
        XCTAssertFalse(HostTextShadow.host("Ok", endsWith: "See you their\nOk", showing: 5))
        XCTAssertFalse(HostTextShadow.host("See you then\nOk", endsWith: "their\nOk", showing: 8))
    }

    /// The shadow keeps a few hundred characters. A long dictation still gets its final text.
    func testALongPieceGetsItsFinalText() async throws {
        let start = "Word" + String(repeating: " word", count: 109)
        vm.startDictation()
        for count in [40, 80, 109] { speaker.hear("Word" + String(repeating: " word", count: count)) }
        speaker.hear(start + " their")
        speaker.finalText = start + " there."
        typeKeys(" ok")
        try await waitForPiece(2)
        XCTAssertEqual(host.text, start + " there ok")
    }

    func testNothingMoreSaidEndsQuietly() async throws {
        vm.startDictation()
        speaker.hear("Meet me at")
        typeKeys(" Vercel")
        try await waitForPiece(2)
        try await finish()
        XCTAssertEqual(host.text, "Meet me at Vercel")
        XCTAssertNil(vm.barNotice)
    }

    func testCancelDropsOnlyWhatWasSaidSince() async throws {
        vm.startDictation()
        speaker.hear("Meet me at")
        typeKeys(" Vercel")
        try await waitForPiece(2)
        clock += 1.2
        speaker.hear("no wait")
        XCTAssertEqual(host.visible, "Meet me at Vercel no wait")
        vm.cancelDictation()
        XCTAssertEqual(host.visible, "Meet me at Vercel")
    }

    /// Said before the last edit, so not what ✕ is about.
    func testCancelLetsAnEarlierPieceFinish() async throws {
        vm.startDictation()
        speaker.hear("Meet me at")
        speaker.finalText = "Meet me there."
        backends[0].holdsFinish = true
        typeKeys(" Vercel")
        vm.cancelDictation()
        backends[0].holdsFinish = false
        try await waitUntil("final text") { self.host.visible == "Meet me there Vercel" }
        XCTAssertEqual(vm.state, .idle)
    }

    /// The words the caption hadn't shown come after ✕ too, but never into a word being typed.
    func testCancelKeepsTheLastWordsOfAnEarlierPiece() async throws {
        vm.startDictation()
        speaker.hear("Hello there")
        speaker.finalText = "Hello there friend."
        backends[0].holdsFinish = true
        vm.beginDeletePress()
        vm.endDeletePress()
        vm.cancelDictation()
        typeKeys("e")
        backends[0].holdsFinish = false
        try await waitUntil("waiting") { !self.vm.voice.typing.late.isEmpty }
        try await Task.sleep(nanoseconds: 300_000_000)
        XCTAssertEqual(host.visible, "Hello there", "still typing")
        clock += 1.2
        try await waitUntil("last word") { self.host.visible == "Hello there friend." }
    }

    func testLateWordsNeverGoIntoAPrivateField() async throws {
        vm.startDictation()
        speaker.hear("Hello there")
        speaker.finalText = "Hello there friend."
        backends[0].holdsFinish = true
        vm.beginDeletePress()
        vm.endDeletePress()
        vm.cancelDictation()
        vm.refreshState(hasFullAccess: true, needsInputModeSwitchKey: false, traits: FieldTraits(isSecureTextEntry: true))
        clock += 1.2
        backends[0].holdsFinish = false
        try await waitUntilNothingIsLeft()
        try await Task.sleep(nanoseconds: 300_000_000)
        XCTAssertEqual(host.visible, "Hello ther")
        XCTAssertNil(HeldDictationStore.current())
    }

    /// "Stop" said before ✕ is about that dictation, not the next one.
    func testStopInACancelledDictationLeavesTheNextOneAlone() async throws {
        vm.startDictation()
        speaker.hear("All done. Stop")
        speaker.finalText = "All done. Stop."
        backends[0].holdsFinish = true
        typeKeys("\n")
        vm.cancelDictation()
        vm.startDictation()
        backends[0].holdsFinish = false
        try await waitUntilNothingIsLeft()
        try await Task.sleep(nanoseconds: 50_000_000)
        XCTAssertEqual(vm.state, .recording)
    }

    // MARK: Late words: heard, but not in the field

    /// Dictates "Hello there friend." with "friend." not shown yet, and deletes a letter, so the live words stay. The
    /// recognizer goes on until `backends[0].holdsFinish` is false.
    private func dictateWithLateWord() {
        vm.startDictation()
        speaker.hear("Hello there")
        speaker.finalText = "Hello there friend."
        backends[0].holdsFinish = true
        vm.beginDeletePress()
        vm.endDeletePress()
        XCTAssertEqual(host.visible, "Hello ther")
    }

    private func waitUntilHeld(_ text: String, file: StaticString = #filePath, line: UInt = #line) async throws {
        // A final text looks for its place for 2 seconds first.
        try await waitUntil("held", timeout: 8, file: file, line: line) { HeldDictationStore.current()?.text == text }
    }

    /// Return after ✓ sent the message: its last words are for no other one.
    func testLateWordsNeverGoIntoTheNextMessageAfterConfirm() async throws {
        for next in ["", "Ok"] {
            HeldDictationStore.removeAll()
            host.text = ""
            start()
            vm.startDictation()
            speaker.hear("see you there")
            speaker.finalText = "See you there friend."
            backends[0].holdsFinish = true
            clock += 2
            vm.confirmDictation()
            typeKeys("\n")
            host.text = ""
            typeKeys(next)
            clock += 1.2
            backends[0].holdsFinish = false
            try await waitUntilHeld("friend.")
            XCTAssertEqual(host.visible, next)
            XCTAssertEqual(vm.state, .idle)
        }
    }

    func testLateWordsNeverGoIntoTheNextMessageAfterCancel() async throws {
        vm.startDictation()
        speaker.hear("see you there")
        speaker.finalText = "See you there friend."
        backends[0].holdsFinish = true
        typeKeys("\n")
        vm.cancelDictation()
        host.text = ""
        clock += 1.2
        backends[0].holdsFinish = false
        try await waitUntilHeld("friend.")
        XCTAssertEqual(host.visible, "")
    }

    /// Return sent the message and the dictation goes on: its last words don't join the next one.
    func testLateWordsNeverGoIntoTheNextMessageWhileRecording() async throws {
        vm.startDictation()
        speaker.hear("see you there")
        speaker.finalText = "See you there friend."
        backends[0].holdsFinish = true
        typeKeys("\n")
        host.text = ""
        typeKeys("Ok")
        backends[0].holdsFinish = false
        try await waitUntilHeld("friend.")
        try await waitForPiece(2)
        clock += 1.2
        speaker.hear("next")
        XCTAssertEqual(host.visible, "Ok next")
        XCTAssertEqual(vm.state, .recording)
        XCTAssertNil(vm.heldChip, "not while it is recording")
        vm.cancelDictation()
        XCTAssertEqual(vm.heldChip?.text, "friend.", "offered once ✕ has ended it")
    }

    /// "hi" is in "This" by chance: a few letters don't show that the message is still there.
    func testAShortMessageCountsAsSent() async throws {
        vm.startDictation()
        speaker.hear("hi")
        speaker.finalText = "Hi friend."
        backends[0].holdsFinish = true
        typeKeys("\n")
        host.text = ""
        typeKeys("This")
        backends[0].holdsFinish = false
        try await waitUntilHeld("friend.")
        XCTAssertEqual(host.visible, "This")
    }

    /// Words only the caption shows go in before the Return, however soon after a key it comes, and on their own: apps
    /// that send on return look for a change that is only a line break.
    func testCarriedWordsNeverGoIntoTheNextMessage() async throws {
        try await dictateWithCarriedWord()
        typeKeys("\n")
        XCTAssertEqual(host.visible.lowercased(), "hello ther friend. again", "the Return comes a turn later")
        try await waitUntil("return") { self.host.visible.lowercased() == "hello ther friend. again\n" }
        try await waitForPiece(3)
        host.text = ""
        typeKeys("Ok")
        clock += 1.2
        vm.voiceShowHeldWords()
        XCTAssertEqual(host.visible, "Ok")
        XCTAssertNil(HeldDictationStore.current())
    }

    /// A Return that only makes a new line changes nothing: the words go on.
    func testLateWordsGoOnAfterANewLine() async throws {
        dictateWithLateWord()
        typeKeys("\n")
        backends[0].holdsFinish = false
        try await waitUntil("carried") { self.vm.voice.typing.carry == "friend." }
        clock += 1.2
        vm.voiceShowHeldWords()
        XCTAssertEqual(host.visible.lowercased(), "hello ther\nfriend.")
        XCTAssertNil(HeldDictationStore.current())
    }

    /// Live words off: the whole text is still to come when Return sends what was typed.
    func testATextThatWasNeverShownNeverGoesIntoTheNextMessage() async throws {
        AppGroupConfig.voiceLiveTextEnabled = false
        vm.startDictation()
        speaker.hear("hello there")
        speaker.finalText = "Hello there."
        speaker.holdsFinish = true
        clock += 2
        vm.confirmDictation()
        typeKeys("ok\n")
        host.text = ""
        clock += 1.2
        speaker.holdsFinish = false
        try await waitUntilHeld("Hello there.")
        XCTAssertEqual(host.visible, "")
    }

    /// The same after ✓ and during its cleanup, which has its own way in.
    func testATextStillBeingCleanedUpNeverGoesIntoTheNextMessage() async throws {
        AppGroupConfig.voiceLiveTextEnabled = false
        let cleanup = SlowCleanup()
        start(cleanup: cleanup)
        vm.startDictation()
        speaker.hear("um hello there")
        clock += 2
        vm.confirmDictation()
        try await waitUntil("cleaning up") { self.vm.state == .cleaningUp }
        typeKeys("ok\n")
        host.text = ""
        clock += 1.2
        cleanup.answer = "Hello there."
        try await waitUntilHeld("Hello there.")
        XCTAssertEqual(host.visible, "")
    }

    /// `testCancelKeepsTheLastWordsOfAnEarlierPiece` with ✓.
    func testConfirmKeepsTheLastWordsOutOfAWordBeingTyped() async throws {
        vm.startDictation()
        speaker.hear("Hello there")
        speaker.finalText = "Hello there friend."
        backends[0].holdsFinish = true
        clock += 2
        vm.confirmDictation()
        vm.beginDeletePress()
        vm.endDeletePress()
        typeKeys("e")
        backends[0].holdsFinish = false
        try await waitUntil("waiting") { !self.vm.voice.typing.late.isEmpty }
        try await Task.sleep(nanoseconds: 300_000_000)
        XCTAssertEqual(host.visible, "Hello there", "still typing")
        clock += 1.2
        try await waitUntil("last word") { self.host.visible == "Hello there friend." }
        XCTAssertNil(HeldDictationStore.current())
    }

    func testLateWordsNeverReplaceASelection() async throws {
        dictateWithLateWord()
        vm.cancelDictation()
        clock += 1.2
        host.selected = "!"
        backends[0].holdsFinish = false
        try await waitUntil("waiting") { !self.vm.voice.typing.late.isEmpty }
        try await Task.sleep(nanoseconds: 300_000_000)
        XCTAssertEqual(host.visible, "Hello ther!")
        XCTAssertEqual(host.selected, "!")
        host.selected = nil
        try await waitUntil("last word") { self.host.visible == "Hello ther friend." }
    }

    func testLateWordsThatCannotGoInAreHeldAfterAWhile() async throws {
        dictateWithLateWord()
        vm.cancelDictation()
        backends[0].holdsFinish = false
        try await waitUntil("waiting") { !self.vm.voice.typing.late.isEmpty } // the clock stands still: still typing
        vm.voice.typing.late[0].tries = VoiceTypingState.lateAttempts
        try await waitUntilHeld("friend.")
        XCTAssertEqual(host.visible, "Hello ther")
        XCTAssertTrue(vm.voice.typing.late.isEmpty)
    }

    func testLateWordsStayOutOfADictationInAnotherField() async throws {
        dictateWithLateWord()
        vm.cancelDictation()
        host.document = UUID()
        host.text = "Another field"
        vm.startDictation()
        backends[0].holdsFinish = false
        try await waitUntilHeld("friend.")
        XCTAssertEqual(vm.voice.typing.carry, "")
        XCTAssertEqual(host.visible, "Another field")
        XCTAssertEqual(vm.state, .recording)
    }

    /// The next dictation goes on right after the text they belong to.
    func testLateWordsGoOnWithTheNextDictationInTheSamePlace() async throws {
        dictateWithLateWord()
        vm.cancelDictation()
        vm.startDictation()
        backends[0].holdsFinish = false
        try await waitUntil("shown") { self.host.visible == "Hello ther friend." }
        XCTAssertNil(HeldDictationStore.current())
    }

    /// The same place in the same field, but the message was sent in between.
    func testLateWordsStayOutOfADictationOfTheNextMessage() async throws {
        dictateWithLateWord()
        vm.cancelDictation()
        host.text = ""
        vm.startDictation()
        backends[0].holdsFinish = false
        try await waitUntilHeld("friend.")
        XCTAssertEqual(vm.voice.typing.carry, "")
        XCTAssertEqual(host.visible, "")
    }

    func testLeavingAfterCancelHoldsTheLastWords() async throws {
        dictateWithLateWord()
        vm.cancelDictation()
        vm.interruptDictationForDisappearance()
        XCTAssertNil(HeldDictationStore.current(), "nothing yet")
        backends[0].holdsFinish = false
        try await waitUntilHeld("friend.")
        XCTAssertEqual(host.visible, "Hello ther")
    }

    func testLeavingWhileLastWordsWaitHoldsThem() async throws {
        dictateWithLateWord()
        vm.cancelDictation()
        backends[0].holdsFinish = false
        try await waitUntil("waiting") { !self.vm.voice.typing.late.isEmpty }
        vm.interruptDictationForDisappearance()
        try await waitUntilHeld("friend.")
        clock += 1.2
        try await Task.sleep(nanoseconds: 300_000_000)
        XCTAssertEqual(host.visible, "Hello ther", "held, so not in the field as well")
    }

    private final class EndlessCleanup: DictationPostProcessor {
        private(set) var hasStarted = false
        private(set) var wasCancelled = false
        func process(_ transcript: String) async throws -> String {
            hasStarted = true
            do { try await Task.sleep(nanoseconds: 20_000_000_000) } catch {
                wasCancelled = true
                throw error
            }
            return transcript
        }
        func fallback(for transcript: String) -> String { transcript }
        func timeLimit(for transcript: String) -> TimeInterval? { 15 }
    }

    /// The cleanup of a piece typing ended may have a request out: it ends with the keyboard.
    func testLeavingEndsTheCleanupOfAPiece() async throws {
        let cleanup = EndlessCleanup()
        start(cleanup: cleanup)
        vm.startDictation()
        speaker.hear("Meet me at")
        speaker.finalText = "Meet me at"
        typeKeys(" Vercel")
        try await waitUntil("cleanup") { cleanup.hasStarted }
        XCTAssertFalse(cleanup.wasCancelled)
        vm.interruptDictationForDisappearance()
        try await waitUntil("cancelled") { cleanup.wasCancelled }
        try await waitUntil("forgotten") { self.vm.voice.typing.cleanups.isEmpty }
    }

    /// Private for a moment in the middle: the piece remembers it.
    func testAPieceRemembersThatItWasPrivate() async throws {
        vm.startDictation()
        speaker.hear("Hello there")
        backends[0].holdsFinish = true
        vm.keys.toggleIncognito()
        vm.keys.toggleIncognito()
        XCTAssertFalse(vm.isIncognito)
        vm.beginDeletePress()
        vm.endDeletePress()
        let piece = try XCTUnwrap(vm.voice.typing.pending.last?.piece)
        XCTAssertTrue(piece.staysOnPhone)
        backends[0].holdsFinish = false
    }

    /// Late words that join kept ones: one private part keeps all of it on the phone.
    func testLateWordsJoiningPrivateOnesStayOnThePhone() async throws {
        for (first, second) in [(false, false), (false, true), (true, false)] {
            HeldDictationStore.removeAll()
            start()
            for (index, staysOnPhone) in [first, second].enumerated() {
                let words = index == 0 ? "red" : "green"
                let piece = VoiceEndedPiece(number: index + 1, session: 7, caption: "so", staysOnPhone: staysOnPhone)
                vm.voiceHoldLateWords(of: [VoicePendingPiece(piece: piece, transcript: Task { "so " + words })], stoppedAt: Date())
                try await waitUntilHeld(index == 0 ? "red" : "red green")
                if index == 0, let id = HeldDictationStore.current()?.id { vm.voice.typing.heldLate = (7, id) }
            }
            XCTAssertEqual(HeldDictationStore.current()?.mayLeavePhone, !first && !second)
        }
    }

    /// Whether words may be held is decided when they are said.
    func testWordsSaidInIncognitoAreNotHeldOnceItIsOff() async throws {
        vm.keys.toggleIncognito()
        defer { if vm.isIncognito { vm.keys.toggleIncognito() } }
        dictateWithLateWord()
        vm.keys.toggleIncognito()
        XCTAssertFalse(vm.isIncognito)
        vm.interruptDictationForDisappearance()
        backends[0].holdsFinish = false
        try await waitUntil("finished") { self.backends[0].isFinished }
        try await Task.sleep(nanoseconds: 200_000_000)
        XCTAssertNil(HeldDictationStore.current())
    }

    /// The keyboard went without a word before ✓'s text came: the same rule.
    func testWordsSaidInIncognitoAreNotHeldWhenTheyCannotBeWritten() async throws {
        for wasPrivate in [true, false] {
            HeldDictationStore.removeAll()
            host.text = ""
            start()
            if wasPrivate { vm.keys.toggleIncognito() }
            defer { if vm.isIncognito { vm.keys.toggleIncognito() } }
            try await dictateWithCarriedWord()
            if wasPrivate { vm.keys.toggleIncognito() }
            XCTAssertFalse(vm.isIncognito)
            vm.canWriteHost = { false }
            vm.finishDictation(with: "again")
            XCTAssertEqual(vm.state, .idle)
            try await Task.sleep(nanoseconds: 200_000_000)
            XCTAssertEqual(HeldDictationStore.current()?.text, wasPrivate ? nil : "friend. again")
        }
    }

    /// ✕ drops what was said since the last edit ("again"), not a word from before it that was waiting to go in.
    func testCancelKeepsCarriedWords() async throws {
        try await dictateWithCarriedWord()
        clock += 1.2
        vm.cancelDictation()
        try await waitUntil("carried word") { self.host.visible == "Hello ther friend." }
        XCTAssertEqual(vm.voice.typing.trail.knownText, "Hello ther friend.", "later words of the same dictation find their place")
    }

    /// With Undo on offer they wait for it: Undo puts them in with the rest, and they go in alone when it is over.
    func testCarriedWordsGoInOnceUndoIsOver() async throws {
        try await dictateWithCarriedWord()
        vm.dictationStartedAt = vm.dictationNow().addingTimeInterval(-60)
        clock += 1.2
        vm.cancelDictation()
        XCTAssertNotNil(vm.heldRecovery.cancelRestore)
        try await Task.sleep(nanoseconds: 300_000_000)
        XCTAssertEqual(host.visible, "Hello ther")
        vm.dropCancelRestore()
        try await waitUntil("carried word") { self.host.visible == "Hello ther friend." }
    }

    /// One thing is kept for Paste Dictation at a time: a dictation's later last words join the earlier ones.
    func testLateWordsHeldOneAfterTheOtherStayTogether() async throws {
        dictateWithLateWord()
        vm.cancelDictation()
        host.text = ""
        clock += 1.2
        backends[0].holdsFinish = false
        try await waitUntilHeld("friend.")
        let id = HeldDictationStore.current()?.id
        let session = try XCTUnwrap(vm.voice.typing.heldLate?.session)
        vm.voiceHoldLateWords(of: [VoicePendingPiece(piece: VoiceEndedPiece(number: 9, session: session, caption: "red"),
                                                     transcript: Task { "red green" })], stoppedAt: Date())
        try await waitUntilHeld("friend. green")
        XCTAssertEqual(HeldDictationStore.current()?.id, id)
    }

    /// A few late words never push out a dictation that is waiting to be pasted.
    func testLateWordsNeverReplaceAHeldDictation() async throws {
        for keepsHistory in [true, false] {
            HeldDictationStore.removeAll()
            host.text = ""
            start()
            HeldDictationStore.hold(HeldDictation(source: .app, text: "An earlier note"))
            var history: [String] = []
            vm.words.historyEnabled = { keepsHistory }
            vm.words.appendHistory = { text, _ in history.append(text) }
            dictateWithLateWord()
            vm.cancelDictation()
            host.text = ""
            clock += 1.2
            backends[0].holdsFinish = false
            try await waitUntilNothingIsLeft()
            XCTAssertEqual(history.contains("friend."), keepsHistory)
            XCTAssertEqual(HeldDictationStore.current()?.text, "An earlier note")
            XCTAssertEqual(host.visible, "")
        }
    }

    /// A whole dictation the keyboard was stopped in is worth more than a few late words.
    func testAnInterruptedDictationReplacesHeldLateWords() async throws {
        dictateWithLateWord()
        vm.cancelDictation()
        host.text = ""
        clock += 1.2
        backends[0].holdsFinish = false
        try await waitUntilHeld("friend.")
        AppGroupConfig.voiceLiveTextEnabled = false
        vm.startDictation()
        speaker.hear("Buy milk")
        vm.interruptDictationForDisappearance()
        try await waitUntilHeld("Buy milk")
    }

    /// An error drops no more than ✕ does.
    func testAnErrorKeepsCarriedWords() async throws {
        try await dictateWithCarriedWord()
        clock += 1.2
        vm.webViewEngine.onError?("Stopped")
        XCTAssertEqual(vm.state, .error("Stopped"))
        try await waitUntil("carried word") { self.host.visible == "Hello ther friend." }
    }

    // MARK: Words the caption hadn't shown yet

    func testWordsHeardButNotShownBeforeADeleteGoOn() async throws {
        vm.startDictation()
        speaker.hear("Hello there")
        speaker.finalText = "Hello there friend."
        vm.beginDeletePress()
        vm.endDeletePress()
        try await waitForPiece(2)
        try await waitUntil("carried") { !self.vm.voice.typing.carry.isEmpty }
        clock += 1.2
        vm.voiceShowHeldWords()
        XCTAssertEqual(host.visible, "Hello ther friend.")
    }

    func testWordsHeardButNotShownBeforeATapGoWhereTheCursorIs() async throws {
        host.text = "Start"
        vm.startDictation()
        speaker.hear("red")
        clock += 0.5
        speaker.hear("red green")
        speaker.finalText = "red green blue"
        clock += 0.5
        host.text = "Another paragraph"
        host.marked = ""
        vm.voiceCursorMayHaveMoved()
        try await waitUntil("a new piece") { self.backends.count == 2 }
        try await waitUntil("carried") { self.vm.voice.typing.carry == "blue" }
        speaker.hear("yellow")
        clock += 1.2
        vm.voiceShowHeldWords()
        XCTAssertEqual(host.visible, "Another paragraph blue yellow")
        // The recognizer of this piece never heard "blue": its final text keeps it.
        speaker.finalText = "yellow."
        typeKeys("\n")
        try await waitForPiece(3)
        XCTAssertEqual(host.text, "Another paragraph blue yellow.\n")
    }

    /// The tap came right after the first words, before the app was seen with them.
    func testATapRightAfterTheFirstWords() async throws {
        host.text = "Start"
        vm.startDictation()
        speaker.hear("red")
        clock += 0.5
        host.marked = ""
        host.text = "Another paragraph"
        speaker.finalText = "red green"
        clock += 2
        vm.confirmDictation()
        try await waitUntil("idle") { self.vm.state == .idle }
        try await waitUntil("held") { HeldDictationStore.current()?.text == "green" }
        XCTAssertEqual(host.text, "Another paragraph", "nothing says that “green” belongs here")
    }

    /// An app with its own substitutions shows the words respelled: the cursor hasn't moved.
    func testAnAppThatRespellsTheWordsIsNoTap() {
        var live = LiveFieldText(startContext: "Note:")
        XCTAssertEqual(live.check(host: "Note:"), .agrees)
        live.didMark(" don't go")
        XCTAssertEqual(live.check(host: "Note: don’t go"), .agrees)
        live.didMark(" don't go now")
        XCTAssertFalse(live.cursorLeft(host: "Note: Don’t go now", after: "", hasText: true))
        XCTAssertTrue(live.cursorLeft(host: "Another paragraph", after: "", hasText: true))
        XCTAssertTrue(live.cursorLeft(host: "No", after: "", hasText: true))
        XCTAssertTrue(live.cursorLeft(host: "Note: don't go n", after: "ow", hasText: true), "a tap near the end of the words")
    }

    func testATapNearTheEndOfTheWordsIsNoRespelling() {
        var live = LiveFieldText(startContext: "Note:", startAfter: "")
        XCTAssertEqual(live.check(host: "Note:", after: ""), .agrees)
        live.didMark(" meet me at")
        XCTAssertEqual(live.check(host: "Note: meet me at", after: ""), .agrees)
        XCTAssertTrue(live.cursorLeft(host: "Note: meet me ", after: "at", hasText: true))
        XCTAssertFalse(live.cursorLeft(host: "Note: meet me ", after: "", hasText: true), "the app is only behind")
        XCTAssertFalse(live.cursorLeft(host: "Note: Meet me @at", after: "", hasText: true), "respelled")
        // Without any text after the cursor to go by, words that stop early count as a tap.
        var silent = LiveFieldText(startContext: "Note:")
        XCTAssertEqual(silent.check(host: "Note:"), .agrees)
        silent.didMark(" meet me at")
        XCTAssertEqual(silent.check(host: "Note: meet me at"), .agrees)
        XCTAssertTrue(silent.cursorLeft(host: "Note: meet me ", after: nil, hasText: true))
    }

    func testTypingAfterATapNearTheEndOfTheWords() async throws {
        vm.startDictation()
        speaker.hear("meet me")
        clock += 0.5
        speaker.hear("meet me at")
        clock += 0.5
        host.unmark()
        host.text = "Meet me "
        host.after = "at"
        typeKeys("x")
        XCTAssertEqual(host.visible, "Meet me xat")
        XCTAssertEqual(host.marked, "")
        try await waitForPiece(2)
        XCTAssertEqual(host.visible, "Meet me xat", "nothing is written twice")
    }

    /// Captions come several times a second: only time tells an app that leaves marked words out from a slow one.
    func testASlowAppThatCatchesUpIsNoTap() {
        var live = LiveFieldText(startContext: "Note:", startAfter: "")
        XCTAssertEqual(live.check(host: "Note:", after: "", now: 10), .agrees)
        for (index, words) in [" one", " one two", " one two three", " one two three four"].enumerated() {
            live.didMark(words)
            XCTAssertEqual(live.check(host: "Note:", after: "", now: 10.2 + Double(index) * 0.2), .agrees)
        }
        XCTAssertFalse(live.cursorLeft(host: "Note: one two three four", after: "", hasText: true))
        XCTAssertEqual(live.check(host: "Note:", after: "", now: 12.5), .agrees)
        XCTAssertTrue(live.cursorLeft(host: "Note: one two three four", after: "", hasText: true), "committed where they were")
        XCTAssertFalse(live.cursorLeft(host: "Note: one two three", after: "", hasText: true), "an older caption: still behind")
    }

    /// An app that never shows its text: nothing is replaced, and the next words are spaced after the typing.
    func testAnAppThatShowsNoText() async throws {
        vm.documentContextBeforeInputProvider = { nil }
        vm.documentContextAfterInputProvider = { nil }
        vm.startDictation()
        speaker.hear("Meet me at")
        speaker.finalText = "Meet me there."
        typeKeys(" Vercel")
        try await waitForPiece(2)
        XCTAssertEqual(host.visible, "Meet me at Vercel")
        clock += 1.2
        speaker.hear("at nine")
        XCTAssertEqual(host.visible, "Meet me at Vercel at nine")
    }

    func testHeldDeleteNeverEatsNewWords() async throws {
        vm.startDictation()
        speaker.hear("Hello there")
        vm.beginDeletePress()
        try await waitForPiece(2)
        clock += 1.2
        speaker.hear("again")
        XCTAssertEqual(host.marked, "", "the key is still down")
        vm.endDeletePress()
    }

    // MARK: ✓

    /// ✕ after typing on "Transcribing…" leaves the words, so Undo must not offer to write them again.
    func testCancelAfterTypingWhileTranscribingOffersNoUndo() {
        vm.startDictation()
        speaker.hear("see you there")
        speaker.holdsFinish = true
        vm.dictationStartedAt = Date().addingTimeInterval(-60)
        clock += 2
        vm.confirmDictation()
        typeKeys("!")
        vm.cancelDictation()
        XCTAssertEqual(host.visible, "See you there!")
        XCTAssertNil(vm.heldRecovery.cancelRestore)
        speaker.holdsFinish = false
    }

    /// A key calls Undo off while its text is still being made. The next dictation must show its words again.
    func testAKeyWhileUndoIsWorkingLeavesNoPieceWaiting() {
        vm.startDictation()
        speaker.hear("a long thought")
        speaker.holdsFinish = true
        vm.dictationStartedAt = vm.dictationNow().addingTimeInterval(-60)
        vm.cancelDictation()
        vm.performBarNoticeAction()
        XCTAssertEqual(vm.state, .transcribing)
        typeKeys("x")
        XCTAssertEqual(vm.state, .idle)
        XCTAssertFalse(vm.voice.typing.trail.hasPending)
        speaker.holdsFinish = false
        vm.startDictation()
        clock += 1.2
        speaker.hear("next")
        XCTAssertFalse(host.marked.isEmpty, "live words are back")
    }

    /// "Make it shorter. Send", then a key while the model is still at it: the unedited text isn't sent.
    func testTypingDuringAnEditByVoiceSendsNothing() async throws {
        let rewriter = SlowRewriter()
        vm.voice.rewriterProvider = { rewriter }
        vm.handleTextDidChange(traits: FieldTraits(returnKeyType: .send))
        vm.finishDictation(with: "see you there at nine")
        vm.finishDictation(with: "Make it shorter. Send.")
        XCTAssertEqual(vm.state, .cleaningUp)
        typeKeys("!")
        rewriter.isDone = true
        try await Task.sleep(nanoseconds: 100_000_000)
        XCTAssertEqual(host.text, "See you there at nine!")
        XCTAssertEqual(vm.state, .idle)
    }

    /// ✓ right after typing: the piece and what was said since both get their text.
    func testConfirmWhileAPieceIsFinishing() async throws {
        vm.startDictation()
        speaker.hear("Meet me at")
        speaker.finalText = "Meet me at."
        backends[0].holdsFinish = true
        typeKeys(" Vercel")
        clock += 2
        vm.confirmDictation()
        backends[0].holdsFinish = false
        try await waitUntil("idle") { self.vm.state == .idle }
        XCTAssertEqual(host.text, "Meet me at Vercel")
        XCTAssertEqual(backends.count, 2, "the audio since was given to a recognizer")
    }

    func testTypingAfterConfirmKeepsTheWordsAndTheFinalTextTakesTheirPlace() async throws {
        vm.startDictation()
        speaker.hear("see you their")
        speaker.finalText = "See you there."
        speaker.holdsFinish = true
        clock += 2
        vm.confirmDictation()
        XCTAssertEqual(vm.state, .transcribing)
        typeKeys(" ok")
        XCTAssertEqual(host.visible, "See you their ok")
        speaker.holdsFinish = false
        try await waitUntil("idle") { self.vm.state == .idle }
        XCTAssertEqual(host.text, "See you there ok")
    }

    func testTypingDuringTheCleanup() async throws {
        let cleanup = SlowCleanup()
        start(cleanup: cleanup)
        vm.startDictation()
        speaker.hear("um see you")
        clock += 2
        vm.confirmDictation()
        try await waitUntil("cleaning up") { self.vm.state == .cleaningUp }
        typeKeys(" ok")
        XCTAssertEqual(host.visible, "Um see you ok")
        cleanup.answer = "See you."
        try await waitUntil("idle") { self.vm.state == .idle }
        try await waitUntil("placed") { self.host.text == "See you ok" }
        XCTAssertNil(vm.cleanupUndo, "no Undo Cleanup: it could not find its text")
    }

    func testEachPieceIsCleanedUp() async throws {
        start(cleanup: VoiceUpperCleanup())
        vm.startDictation()
        speaker.hear("first")
        typeKeys("\n")
        try await waitForPiece(2)
        XCTAssertEqual(host.text, "First (cleaned)\n")
        XCTAssertNil(vm.cleanupUndo)
    }

    private struct OneKey: OwnKeyStoring {
        func key(for provider: CleanupProvider) throws -> String? { "not-a-real-key" }
        func save(_ key: String, for provider: CleanupProvider) throws {}
        func removeKey(for provider: CleanupProvider) throws {}
    }

    /// With the person's own key: the provider refuses, and this iPhone's model takes too long. The piece gets the rules' text
    /// after the model's usual time, and the late answer goes nowhere.
    func testAPieceOutOfTimeGetsTheRulesOnce() async throws {
        let suite = "aere.tests.ownKey.typing"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defaults.removePersistentDomain(forName: suite)
        defer { defaults.removePersistentDomain(forName: suite) }
        let settings = OwnKeySettings(defaults: defaults)
        settings.turnOn(.groq)
        final class Late: @unchecked Sendable { var isThere = false } // main thread only
        let late = Late()
        let cleanup = OwnKeyCleaner(local: DictationCleaner(style: .polished, languageCode: "en", cleanupLanguage: nil), settings: settings,
                                    store: OneKey(), send: { _, _, _ in OwnKeyReply(status: 401, retryAfter: nil, data: Data()) }, warmUp: {},
                                    onDevice: { _ in
                                        await withCheckedContinuation { done in
                                            DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {
                                                late.isThere = true
                                                done.resume()
                                            }
                                        }
                                        return "Could you send the slides, please?"
                                    })
        cleanup.onDeviceLimit = { _ in 0.3 }
        start(cleanup: cleanup)
        vm.startDictation()
        let said = "um can you send the slides"
        speaker.hear(said)
        typeKeys("\n")
        try await waitForPiece(2)
        try await waitUntil("placed") { self.host.text == FillerWordCleaner.clean(said) + "\n" }
        XCTAssertFalse(late.isThere)
        XCTAssertEqual(settings.health.problem, .keyRefused)
        try await waitUntil("the late answer") { late.isThere }
        try await Task.sleep(nanoseconds: 300_000_000)
        XCTAssertEqual(host.text, FillerWordCleaner.clean(said) + "\n")
    }

    // MARK: Commands

    func testCommandsInAPieceEndedByTypingNeverActOnTheField() async throws {
        host.text = "Keep this."
        vm.startDictation()
        speaker.hear("delete that")
        XCTAssertEqual(host.marked, "")
        typeKeys(" ok")
        try await waitForPiece(2)
        clock += 1.2
        vm.voiceTick()
        XCTAssertEqual(host.visible, "Keep this. ok")
        try await finish()
        XCTAssertEqual(host.text, "Keep this. ok")
    }

    func testStopInAPieceEndedByTypingEndsTheDictation() async throws {
        vm.startDictation()
        speaker.hear("All done. Stop")
        speaker.finalText = "All done. Stop."
        typeKeys("\n")
        try await waitUntil("idle") { self.vm.state == .idle }
        XCTAssertEqual(host.text, "All done.\n")
    }

    // MARK: Live words off

    func testWithLiveWordsOffTheCaptionGoesInBeforeTheTyping() async throws {
        AppGroupConfig.voiceLiveTextEnabled = false
        vm.startDictation()
        speaker.hear("Meet me at")
        speaker.finalText = "Meet me at."
        XCTAssertEqual(host.visible, "", "only the bar shows them")
        typeKeys(" Vercel")
        XCTAssertEqual(host.visible, "Meet me at Vercel")
        try await waitForPiece(2)
        speaker.finalText = "at nine."
        try await finish()
        XCTAssertEqual(host.text, "Meet me at Vercel at nine.")
    }

    /// Nobody saw the words in the field, so a letter typed next isn't meant to touch them.
    func testWithLiveWordsOffALetterStartsANewWord() async throws {
        AppGroupConfig.voiceLiveTextEnabled = false
        vm.startDictation()
        speaker.hear("Meet me at")
        speaker.finalText = "Meet me at."
        typeKeys("Vercel")
        XCTAssertEqual(host.visible, "Meet me at Vercel")
        try await waitForPiece(2)
        XCTAssertEqual(host.visible, "Meet me at Vercel")
    }

    func testWithLiveWordsOffAWordTypedAfterConfirmStaysAWord() async throws {
        AppGroupConfig.voiceLiveTextEnabled = false
        vm.startDictation()
        speaker.hear("hello there")
        speaker.finalText = "Hello there."
        speaker.holdsFinish = true
        clock += 2
        vm.confirmDictation()
        typeKeys("ok")
        speaker.holdsFinish = false
        try await waitUntil("idle") { self.vm.state == .idle }
        XCTAssertEqual(host.visible, "Hello there ok")
    }

    // MARK: A tap in the app's text

    func testATapElsewhereLeavesTheWordsAndGoesOnThere() async throws {
        host.text = "Start"
        vm.startDictation()
        speaker.hear("red")
        clock += 0.5
        speaker.hear("red green")
        clock += 0.5
        // The app commits the marked words where they are, and the cursor is in another paragraph.
        host.unmark()
        XCTAssertEqual(host.text, "Start red green")
        host.text = "Another paragraph"
        vm.voiceCursorMayHaveMoved()
        try await waitUntil("a new piece") { self.backends.count == 2 }
        clock += 1.2
        speaker.hear("blue")
        XCTAssertEqual(host.visible, "Another paragraph blue", "the words before the tap aren't written twice")
        try await finish()
        XCTAssertEqual(host.text, "Another paragraph blue")
    }

    func testOurOwnCommitIsNoTap() async throws {
        vm.startDictation()
        speaker.hear("red")
        clock += 0.5
        speaker.hear("red green")
        clock += 0.5
        vm.voiceCursorMayHaveMoved()
        typeKeys("!")
        vm.voiceCursorMayHaveMoved()
        vm.handleTextDidChange(traits: FieldTraits())
        try await waitForPiece(2)
        XCTAssertEqual(host.text, "Red green!")
        XCTAssertEqual(backends.count, 2, "one new piece, for the typing")
    }

    // MARK: Leaving, history

    /// The app no longer gets the edits of a keyboard that is going away: the words stay marked there.
    func testTypingAfterComingBackKeepsTheWords() async throws {
        vm.startDictation()
        speaker.hear("call the plumber")
        host.endTurn()
        host.dropsEdits = true
        vm.interruptDictationForDisappearance()
        host.endTurn()
        host.dropsEdits = false
        XCTAssertEqual(host.marked, "Call the plumber")
        start() // iOS makes a new keyboard for almost every appearance
        vm.voiceUnmarkLeftWords(isAppearing: true)
        host.endTurn()
        typeKeys("s")
        XCTAssertEqual(host.visible.lowercased(), "call the plumbers")
    }

    /// A tap in another field while dictating, and back: the keyboard stays up all along.
    func testComingBackFromAnotherFieldKeepsTheWords() async throws {
        let first = host.document
        vm.startDictation()
        speaker.hear("call the plumber")
        host.endTurn()
        host.document = UUID()
        host.dropsEdits = true // what reaches the first field from here on
        vm.voiceFieldMayHaveChanged()
        vm.voiceUnmarkLeftWords()
        host.endTurn()
        XCTAssertEqual(vm.state, .idle)
        host.document = first
        host.dropsEdits = false
        vm.voiceFieldMayHaveChanged()
        vm.voiceUnmarkLeftWords()
        host.endTurn()
        typeKeys("s")
        XCTAssertEqual(host.visible.lowercased(), "call the plumbers")
    }

    func testLeavingAfterTypingHoldsNothing() async throws {
        vm.startDictation()
        speaker.hear("call the plumber")
        typeKeys(" now")
        vm.interruptDictationForDisappearance()
        XCTAssertEqual(host.text, "Call the plumber now")
        XCTAssertNil(HeldDictationStore.current(), "the words are in the field")
    }

    // Words the recognizer heard and nobody has seen yet, when the keyboard goes away.

    func testTheLastWordsOfAPieceAreHeldWhenTheKeyboardGoes() async throws {
        vm.startDictation()
        speaker.hear("call the plumber")
        speaker.finalText = "Call the plumber today."
        backends[0].holdsFinish = true
        typeKeys(" now")
        vm.interruptDictationForDisappearance()
        XCTAssertNil(HeldDictationStore.current(), "nothing yet")
        backends[0].holdsFinish = false
        try await waitUntil("held") { HeldDictationStore.current()?.text == "today." }
        XCTAssertEqual(host.text, "Call the plumber now")
    }

    func testTheLastWordsAreHeldWhenTheKeyboardGoesAfterConfirmAndAKey() async throws {
        vm.startDictation()
        speaker.hear("call the plumber")
        speaker.finalText = "Call the plumber today."
        speaker.holdsFinish = true
        clock += 2
        vm.confirmDictation()
        typeKeys("!")
        vm.interruptDictationForDisappearance()
        XCTAssertEqual(vm.state, .idle)
        speaker.holdsFinish = false
        try await waitUntil("held") { HeldDictationStore.current()?.text == "today." }
        XCTAssertEqual(host.text, "Call the plumber!")
    }

    func testNoLastWordsAreHeldFromIncognito() async throws {
        vm.keys.toggleIncognito()
        defer { if vm.isIncognito { vm.keys.toggleIncognito() } }
        vm.startDictation()
        speaker.hear("call the plumber")
        speaker.finalText = "Call the plumber today."
        backends[0].holdsFinish = true
        typeKeys(" now")
        vm.interruptDictationForDisappearance()
        backends[0].holdsFinish = false
        try await waitUntil("finished") { self.backends[0].isFinished }
        try await Task.sleep(nanoseconds: 150_000_000)
        XCTAssertNil(HeldDictationStore.current())
    }

    /// The next recognizer is up and hasn't shown anything yet, but someone is speaking.
    func testSpeechWithoutACaptionKeepsItsRecording() async throws {
        vm.startDictation()
        speaker.hear("call the plumber")
        typeKeys(" now")
        try await waitForPiece(2)
        // The first chunk sets the noise floor.
        vm.webViewEngine.receivePCMForTesting([Int16](repeating: 20, count: 2_048), sampleRate: 48_000, decibels: -60)
        for _ in 0..<12 {
            vm.webViewEngine.receivePCMForTesting([Int16](repeating: 9_000, count: 2_048), sampleRate: 48_000, decibels: -8)
        }
        XCTAssertTrue(vm.webViewEngine.hasUnheardSpeech)
        vm.interruptDictationForDisappearance()
        XCTAssertEqual(HeldDictationStore.current()?.needsTranscription, true)
        HeldDictationStore.removeAll()
    }

    /// Dictates "Hello there friend." with "friend." not shown when ⌫ is pressed, then "again", which only the bar shows.
    private func dictateWithCarriedWord() async throws {
        vm.startDictation()
        speaker.hear("Hello there")
        speaker.finalText = "Hello there friend."
        vm.beginDeletePress()
        vm.endDeletePress()
        try await waitForPiece(2)
        try await waitUntil("carried") { self.vm.voice.typing.carry == "friend." }
        speaker.hear("again")
        XCTAssertEqual(host.visible, "Hello ther")
    }

    func testCarriedWordsAreHeldToo() async throws {
        try await dictateWithCarriedWord()
        vm.interruptDictationForDisappearance()
        try await waitUntil("held") { HeldDictationStore.current()?.text == "friend. again" }
        try await Task.sleep(nanoseconds: 100_000_000)
        XCTAssertEqual(HeldDictationStore.current()?.text, "friend. again", "also once the recognizer has finished")
    }

    func testCarriedWordsAreHeldWhileTranscribing() async throws {
        try await dictateWithCarriedWord()
        speaker.finalText = "Again!"
        speaker.holdsFinish = true
        vm.confirmDictation()
        vm.interruptDictationForDisappearance()
        speaker.holdsFinish = false
        try await waitUntil("held") { HeldDictationStore.current()?.text == "friend. Again!" }
    }

    func testCheckpointsKeepCarriedWords() async throws {
        try await dictateWithCarriedWord()
        vm.webViewEngine.receivePCMForTesting([Int16](repeating: 1_200, count: 2_048), sampleRate: 48_000, decibels: -28)
        vm.checkpointDictation()
        let record = try XCTUnwrap(InProgressRecording.load())
        XCTAssertEqual(record.leadingText, "friend.")
        XCTAssertEqual(record.fallbackText, "again")
        vm.cancelDictation()
    }

    func testUndoAfterCancelBringsCarriedWordsBack() async throws {
        try await dictateWithCarriedWord()
        vm.dictationStartedAt = vm.dictationNow().addingTimeInterval(-60)
        vm.cancelDictation()
        XCTAssertEqual(host.visible, "Hello ther")
        vm.performBarNoticeAction()
        try await waitUntil("restored") { self.host.visible == "Hello ther friend. again" }
    }

    /// Two pieces can be on their way at once: what they had left over keeps the order it was said in.
    func testCarriedWordsKeepTheirOrder() {
        var carried: [VoiceCarriedWords] = []
        let first = VoiceEndedPiece(number: 1), second = VoiceEndedPiece(number: 2)
        carried.add("later", from: second)
        carried.add("first", from: first)
        carried.add("on", from: second)
        carried.add("", from: first)
        XCTAssertEqual(carried.text, "first later on")
    }

    func testEachPieceIsOneHistoryEntry() async throws {
        var history: [String] = []
        vm.words.historyEnabled = { true }
        vm.words.appendHistory = { text, _ in history.append(text) }
        vm.startDictation()
        speaker.hear("Meet me at")
        typeKeys(" Vercel")
        try await waitForPiece(2)
        clock += 1.2
        speaker.hear("at nine")
        try await finish()
        XCTAssertEqual(history.map { $0.trimmingCharacters(in: .whitespaces) }, ["Meet me at", "at nine"])
    }
}

// MARK: - Dictation state machines

@MainActor
final class DictationStateTests: XCTestCase {
    func testCaptureStateMovesFromUnloadedToLoadingToIdleAndBack() {
        let engine = WebViewDictationEngine()
        guard case .unloaded = engine.capture else { return XCTFail("starts unloaded") }
        let container = UIView()
        engine.attach(to: container)
        engine.prepareCapture()
        guard case .loading(let webView) = engine.capture else { return XCTFail("loads the hidden web view") }
        XCTAssertEqual(container.subviews.count, 1)
        XCTAssertTrue(container.subviews.first === webView)
        XCTAssertEqual(webView.alpha, 0.01, accuracy: 0.0001)
        XCTAssertFalse(webView.isUserInteractionEnabled)
        engine.webView(webView, didFinish: nil)
        guard case .idle = engine.capture else { return XCTFail("idle once the page finishes") }
        engine.releaseCapture()
        guard case .unloaded = engine.capture else { return XCTFail("unloaded after release") }
        XCTAssertTrue(container.subviews.isEmpty)
    }

    func testDictationPhaseMovesFromIdleToRecordingToStoppingToIdle() async throws {
        let engine = WebViewDictationEngine(), container = UIView()
        engine.attach(to: container)
        engine.prepareCapture()
        guard case .loading = engine.capture else { return XCTFail("prepares the capture page") }
        engine.makeBackend = { _ in PieceBackend() }
        XCTAssertEqual(engine.phase, .idle)
        engine.start()
        XCTAssertEqual(engine.phase, .recording(receivedAudio: false))
        let stopping = Task { try? await engine.stopAndTranscribe() }
        await Task.yield()
        XCTAssertEqual(engine.phase, .stopping)
        _ = await stopping.value
        XCTAssertEqual(engine.phase, .idle)
        engine.cancel()
    }

    func testRecoveryStateGoesActiveTakenAndFailed() throws {
        let engine = WebViewDictationEngine()
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        engine.recoveryDirectory = { directory }
        engine.recordsForRecovery = true
        engine.makeBackend = { _ in PieceBackend() }
        engine.start()
        guard case .none = engine.recovery else { return XCTFail("no recording yet") }
        engine.receivePCMForTesting([Int16](repeating: 1, count: 32), sampleRate: 16_000)
        guard case .active(let file) = engine.recovery else { return XCTFail("recording opens on the first chunk") }
        XCTAssertEqual(engine.activeRecordingFileName, file.fileName)
        let taken = try XCTUnwrap(engine.takeRecording())
        XCTAssertEqual(taken.fileName, file.fileName)
        guard case .taken = engine.recovery else { return XCTFail("recording handed over") }
        XCTAssertNil(engine.takeRecording())
        engine.cancel()

        let unwritable = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try Data().write(to: unwritable)
        defer { try? FileManager.default.removeItem(at: unwritable) }
        engine.recoveryDirectory = { unwritable }
        engine.recordsForRecovery = true
        engine.makeBackend = { _ in PieceBackend() }
        engine.start()
        engine.receivePCMForTesting([Int16](repeating: 1, count: 32), sampleRate: 16_000)
        guard case .failed = engine.recovery else { return XCTFail("failed when the file can't be opened") }
        engine.cancel()
    }

    func testDictationPieceStateCoversLiveFinishingAndRewriting() {
        var typing = VoiceTypingState()
        guard case .live(endedPiece: false, needsContext: false) = typing.piece else { return XCTFail("starts live") }
        typing.liveNeedsContext = true
        guard case .live(endedPiece: false, needsContext: true) = typing.piece else { return XCTFail("live words read context") }
        typing.piece = .live(endedPiece: true, needsContext: true)
        XCTAssertTrue(typing.endedPiece)
        typing.piece = .finishing(piece: 9, ended: VoiceEndedPiece(number: 4, session: 1), wasShown: true, caption: "hello")
        XCTAssertEqual(typing.finalPiece, 9)
        XCTAssertTrue(typing.finalPieceWasShown)
        XCTAssertTrue(typing.endedPiece)
        typing.piece = .rewriting(endedPiece: true)
        XCTAssertTrue(typing.isRewriting)
        XCTAssertTrue(typing.endedPiece)
        XCTAssertNil(typing.finalPiece)
        XCTAssertFalse(typing.finalPieceWasShown)
    }
}

private final class SlowRewriter: VoiceEditRewriting {
    var isAvailable = true
    var isDone = false
    func rewrite(_ text: String, instruction: String) async throws -> String {
        while !isDone { try await Task.sleep(nanoseconds: 5_000_000) }
        return "shorter"
    }
}

/// Cleanup that answers when the test says so.
private final class SlowCleanup: DictationPostProcessor {
    var answer: String?
    func process(_ transcript: String) async throws -> String {
        while answer == nil { try await Task.sleep(nanoseconds: 5_000_000) }
        return answer ?? transcript
    }
    func fallback(for transcript: String) -> String { transcript }
}
