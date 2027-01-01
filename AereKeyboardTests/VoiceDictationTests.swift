import AVFoundation
import UIKit
import XCTest

// Voice features (VoiceDictation.swift, SpokenFormatting.swift): spoken formatting (A11), voice commands (A2), live
// words in the field (A1), edit by voice (A3) and open mic. The guard sentences in `HexCases` are ported from Hex's
// `TranscriptCleanupTests` (github.com/anomalyco/hex, MIT, commit bfa2520).

// MARK: - A11 Spoken formatting

final class SpokenFormattingTests: XCTestCase {
    func testNumbersBecomeDigits() {
        for (heard, written) in HexCases.numbersWritten {
            XCTAssertEqual(SpokenNumbers.digits(in: heard, language: "en-US"), written, heard)
        }
    }

    func testNumbersLeaveTheRestAsSaid() {
        for heard in HexCases.numbersAsSaid {
            XCTAssertEqual(SpokenNumbers.digits(in: heard, language: "en-US"), heard, heard)
        }
        XCTAssertEqual(SpokenNumbers.digits(in: "Cinco punto cinco.", language: "es-ES"), "Cinco punto cinco.")
    }

    /// Aere's change: after "at", "by", "until" … a clock time needs no "am" / "pm".
    func testTimesAfterAPreposition() {
        for (heard, written) in [
            ("Let's meet at five thirty.", "Let's meet at 5:30."),
            ("Dinner at seven fifteen tomorrow", "Dinner at 7:15 tomorrow"),
            ("Be home by ten forty five.", "Be home by 10:45."),
            ("Open until eleven oh five", "Open until 11:05"),
            ("From nine thirty to ten", "From 9:30 to 10"),
            ("at five thirty pm", "at 5:30 pm"),
        ] {
            XCTAssertEqual(SpokenFormatting.apply(heard), written, heard)
        }
        for heard in [
            "We shipped build one thirty this morning.",
            "I ate breakfast at eight.",
            "The app is four ninety nine a month.",
            "Meet at five thirty people later",
            "at five thirty percent",
        ] {
            XCTAssertEqual(SpokenFormatting.apply(heard), heard, heard)
        }
    }

    func testNumberedListsAndBullets() {
        XCTAssertEqual(SpokenLists.format("Here is my shopping list. First, eggs. Second, milk, third, bread.", language: "en"),
                       "Here is my shopping list.\n1. Eggs\n2. Milk\n3. Bread")
        XCTAssertEqual(SpokenLists.format("Number one, call the bank. Number two, pay rent. Number three, email Sam.", language: "en"),
                       "1. Call the bank\n2. Pay rent\n3. Email Sam")
        XCTAssertEqual(SpokenLists.format("One, buy tickets. Two, book the hotel. Three, pack.", language: "en"),
                       "1. Buy tickets\n2. Book the hotel\n3. Pack")
        XCTAssertEqual(SpokenLists.format("First, preheat the oven. Second, mix. And finally, bake. Thanks!", language: "en"),
                       "1. Preheat the oven\n2. Mix\n3. Bake\nThanks!")
        XCTAssertEqual(SpokenLists.format("Groceries, bullet, eggs, bullet, milk, bullet bread.", language: "en"),
                       "Groceries:\n- Eggs\n- Milk\n- Bread")
        XCTAssertEqual(SpokenLists.format("1. Eggs\n2. Milk", language: "en"), "1. Eggs\n2. Milk", "already a list: unchanged")
    }

    /// Aere's change: a short list said without commas.
    func testListsSaidWithoutCommas() {
        XCTAssertEqual(SpokenFormatting.apply("one milk two eggs"), "1. Milk\n2. Eggs")
        XCTAssertEqual(SpokenFormatting.apply("Shopping list one milk two eggs three bread."),
                       "Shopping list:\n1. Milk\n2. Eggs\n3. Bread")
        XCTAssertEqual(SpokenFormatting.apply("One milk two eggs. See you soon."), "1. Milk\n2. Eggs\nSee you soon.")
        for prose in [
            "One of them said two words.",
            "I have one dog two cats.",
            "One more thing two people asked.",
            "One day two weeks ago.",
            "Test one two three four.",
        ] {
            XCTAssertFalse(SpokenFormatting.apply(prose).contains("\n"), prose)
        }
    }

    func testProseIsNoList() {
        for sentence in HexCases.prose {
            XCTAssertEqual(SpokenLists.format(sentence, language: "en-US"), sentence, sentence)
            XCTAssertFalse(SpokenFormatting.apply(sentence).contains("\n"), sentence)
        }
    }

    func testSpokenEmailAddresses() {
        for (spoken, written) in [
            ("sam at gmail dot com", "sam@gmail.com"),
            ("My email is sam at gmail dot com.", "My email is sam@gmail.com."),
            ("john dot smith at outlook dot com", "john.smith@outlook.com"),
            ("Email me at work: priya at acme dot co dot uk", "Email me at work: priya@acme.co.uk"),
            ("My email is john at gmail.com.", "My email is john@gmail.com."),
            ("john at the rate gmail dot com", "john@gmail.com"),
            ("Mail it to John at the rate Gmail dot com.", "Mail it to john@gmail.com."),
            ("Write to support at the rate hex.app today", "Write to support@hex.app today"),
            ("ravi at the rate, gmail dot com", "ravi@gmail.com"),
        ] {
            XCTAssertEqual(SpokenEmails.addresses(in: spoken), written, spoken)
        }
        for prose in [
            "Meet me at the office at 5.",
            "Look at that dot on the map.",
            "I work at google dot com",
            "Prices are growing at the rate of 5% a year.",
            "We are spending at the rate we planned.",
            "Wait at the gate dot com",
            "Send it to priya@yahoo.com",
            "I'm at gmail dot com",
            "We met at Starbucks.",
        ] {
            XCTAssertEqual(SpokenEmails.addresses(in: prose), prose, prose)
        }
    }

    /// The dictation path: spoken symbols first ("dot com"), then emails, lists, numbers.
    @MainActor
    func testFinishedDictationIsFormatted() {
        let host = VoiceTestHost()
        let vm = host.makeViewModel()
        vm.finishDictation(with: "meet at five thirty and email sam at gmail dot com")
        XCTAssertEqual(host.text, "Meet at 5:30 and email sam@gmail.com")
        host.text = ""
        vm.finishDictation(with: "shopping list one milk two eggs three bread")
        XCTAssertEqual(host.text, "Shopping list:\n1. Milk\n2. Eggs\n3. Bread")

        AppGroupConfig.voiceFormattingEnabled = false
        defer { AppGroupConfig.voiceFormattingEnabled = true }
        host.text = ""
        vm.finishDictation(with: "meet at five thirty")
        XCTAssertEqual(host.text, "Meet at five thirty", "the setting turns it off")
    }
}

// MARK: - Casual keeps its lower case at the start of the field

@MainActor
final class CasualStartTests: XCTestCase {
    /// Reported by onboarding: Casual's text got a capital when the dictation started the field
    /// (`composeDictationInsertion` capitalizes a sentence start). Casual is all lower case.
    func testCasualStaysLowerCaseAtTheStartOfTheField() async throws {
        let host = VoiceTestHost()
        let vm = host.makeViewModel(cleanup: DictationCleaner(style: .casual))
        vm.cleanupTimeout = 0.3
        vm.finishDictation(with: "Hey are you coming tonight")
        let deadline = Date().addingTimeInterval(15)
        while vm.state != .idle && Date() < deadline { try await Task.sleep(nanoseconds: 20_000_000) }
        XCTAssertEqual(vm.state, .idle)
        XCTAssertEqual(host.text.first.map { $0.isLowercase }, true, host.text)
        XCTAssertEqual(DictationTextFormatter.adaptToContext("hey there", before: "", capitalizesSentenceStart: false), "hey there")
        XCTAssertEqual(KeyboardViewModel.composeDictationInsertion("lol ok", framing: .init(), context: "Done.", capitalizes: false),
                       " lol ok")
        XCTAssertEqual(KeyboardViewModel.composeDictationInsertion("lol ok", framing: .init(), context: "Done."), " Lol ok",
                       "other styles still start a sentence with a capital")
    }
}

// MARK: - A fake host field (marked text, a selection, the return key)

/// A text field as the keyboard sees it through `UITextDocumentProxy`: committed text before the cursor, marked text
/// after it (shown in the context like UIKit's text views do), a selection after the cursor.
@MainActor
final class VoiceTestHost {
    /// What the app holds: the text before the cursor, the marked words, the text after the cursor, a selection.
    private struct Field {
        var text = "", marked = "", after = ""
        var selected: String?

        mutating func insert(_ s: String) {
            marked = ""
            selected = nil
            text += s
        }

        mutating func deleteBackward() {
            if !marked.isEmpty { marked = ""; return }
            if let sel = selected, !sel.isEmpty { selected = nil; return }
            if !text.isEmpty { text.removeLast() }
        }

        mutating func setMarked(_ s: String) {
            selected = nil
            marked = s
        }

        mutating func unmark() {
            text += marked
            marked = ""
        }

        /// In UTF-16 units, like `adjustTextPosition(byCharacterOffset:)`.
        mutating func move(by offset: Int) {
            unmark()
            let all = (text + after) as NSString
            let at = min(max(0, text.utf16.count + offset), all.length)
            text = all.substring(to: at)
            after = all.substring(from: at)
        }
    }

    // Measured in five kinds of field (docs/research/voice-commands-and-live-text.md): iOS gives the app the keyboard's edits
    // of one main-loop turn together, inserts, deletes and moves first and marked text after them. Until then the keyboard is
    // shown the text as it would be had they gone in one by one (`expected`), also when it comes out otherwise.
    private var field = Field()
    private var expected: Field?
    private var edits: [(inout Field) -> Void] = []
    private var mark: String?
    private var unmarks = false
    private var inserted = ""
    /// What the app got, change by change: what the keyboard inserts and deletes ("⌫") in one turn is one change.
    private(set) var changes: [String] = []

    private func edit(_ change: @escaping (inout Field) -> Void, isMark: Bool = false) {
        if expected == nil {
            expected = field
            DispatchQueue.main.async { [weak self] in self?.endTurn() }
        }
        change(&expected!)
        if !isMark { edits.append(change) }
    }

    /// The app gets the edits of this turn. Reading or changing the field in a test does it too.
    func endTurn() {
        guard expected != nil else { return }
        expected = nil
        if !dropsEdits {
            for edit in edits { edit(&field) }
            if let mark, !(mark.isEmpty && field.marked.isEmpty) { field.setMarked(mark) }
            if unmarks { field.unmark() }
            if sendsOnReturn, inserted == "\n" { field = Field() }
        }
        if !inserted.isEmpty { changes.append(inserted) }
        inserted = ""
        edits = []
        mark = nil
        unmarks = false
    }

    private func now<T>(_ part: WritableKeyPath<Field, T>) -> T {
        endTurn()
        return field[keyPath: part]
    }

    private func change<T>(_ part: WritableKeyPath<Field, T>, to value: T) {
        endTurn()
        field[keyPath: part] = value
    }

    var text: String { get { now(\.text) } set { change(\.text, to: newValue) } }
    var marked: String { get { now(\.marked) } set { change(\.marked, to: newValue) } }
    var after: String { get { now(\.after) } set { change(\.after, to: newValue) } }
    var selected: String? { get { now(\.selected) } set { change(\.selected, to: newValue) } }
    /// A host that doesn't put marked text in `documentContextBeforeInput` (one that misbehaves).
    var showsMarkedText = true
    /// The keyboard is going away: the app gets nothing more from it.
    var dropsEdits = false
    /// A chat app: a change that is only a line break sends the message.
    var sendsOnReturn = false
    var document = UUID()
    private var otherField = Field()
    private var otherDocument = UUID()
    /// A tap in the app's other field, or back in the first.
    func moveToOtherField() {
        endTurn()
        swap(&field, &otherField)
        swap(&document, &otherDocument)
    }

    /// iOS shows a keyboard only the last part of a long text.
    var showsAtMost = Int.max
    private(set) var markedCalls: [String] = []

    /// What the keyboard is shown.
    var context: String {
        let shown = expected ?? field
        return String((showsMarkedText ? shown.text + shown.marked : shown.text).suffix(showsAtMost))
    }
    var contextAfter: String { (expected ?? field).after }
    /// What the user sees.
    var visible: String { text + marked + (selected ?? "") + after }

    // The keyboard's edits.
    func insert(_ s: String) {
        edit { $0.insert(s) }
        inserted += s
    }

    func deleteBackward() {
        edit { $0.deleteBackward() }
        if inserted.isEmpty || inserted.last == "⌫" { inserted += "⌫" } else { inserted.removeLast() }
    }

    func move(by offset: Int) { edit { $0.move(by: offset) } }

    func setMarked(_ s: String) {
        edit({ $0.setMarked(s) }, isMark: true)
        mark = s
        unmarks = false
        markedCalls.append(s)
    }

    func unmark() {
        edit({ $0.unmark() }, isMark: true)
        unmarks = true
    }

    func makeViewModel(cleanup: DictationPostProcessor? = nil) -> KeyboardViewModel {
        AppGroupConfig.defaults.removeObject(forKey: WebViewDictationEngine.syntheticTranscriptKey)
        AppGroupConfig.interruptedDictation = nil
        HeldDictationStore.removeAll()
        InProgressRecording.removeAll()
        let vm = KeyboardViewModel()
        vm.insertTextHandler = { [unowned self] in self.insert($0) }
        vm.deleteBackwardHandler = { [unowned self] in self.deleteBackward() }
        vm.adjustTextPositionHandler = { [unowned self] offset in
            self.move(by: offset)
        }
        vm.documentContextBeforeInputProvider = { [unowned self] in self.context }
        vm.documentContextAfterInputProvider = { [unowned self] in (self.expected ?? self.field).after }
        vm.hasTextProvider = { [unowned self] in
            let shown = self.expected ?? self.field
            return !(shown.text + shown.marked + (shown.selected ?? "") + shown.after).isEmpty
        }
        vm.postProcessorProvider = { cleanup }
        vm.hasFullAccess = true
        vm.voice.setMarkedText = { [unowned self] in self.setMarked($0) }
        vm.voice.unmarkText = { [unowned self] in self.unmark() }
        vm.voice.selectedText = { [unowned self] in (self.expected ?? self.field).selected }
        vm.voice.documentIdentifier = { [unowned self] in self.document }
        return vm
    }
}

/// A recognizer the test speaks into.
@MainActor
final class VoiceFakeBackend: SpeechRecognitionBackend {
    let name = "Fake"
    var onPartial: ((String) -> Void)?
    var heard = ""
    func append(_ buffer: AVAudioPCMBuffer) {}
    func finish(timeout: TimeInterval) async -> String { heard }
    func cancel() {}
    func hear(_ text: String) {
        heard = text
        onPartial?(text)
    }
}

final class VoiceFakeRewriter: VoiceEditRewriting {
    var isAvailable = true
    var answer: String?
    private(set) var requests: [(text: String, instruction: String)] = []
    func rewrite(_ text: String, instruction: String) async throws -> String {
        requests.append((text, instruction))
        guard let answer else { throw DictationCleanerError.unavailable }
        return answer
    }
}

/// Cleanup that changes the text, for Undo Cleanup.
final class VoiceUpperCleanup: DictationPostProcessor {
    func process(_ transcript: String) async throws -> String { transcript + " (cleaned)" }
    func fallback(for transcript: String) -> String { transcript }
    func immediateResult(for transcript: String) -> String? { transcript + " (cleaned)" }
}

// MARK: - A2 Voice commands

@MainActor
final class VoiceCommandTests: XCTestCase {
    private var host: VoiceTestHost!
    private var vm: KeyboardViewModel!

    override func setUp() async throws {
        try await super.setUp()
        host = VoiceTestHost()
        vm = host.makeViewModel()
    }

    func testCommandsCountOnlyAsWholeSentences() {
        XCTAssertEqual(VoiceCommandParser.command(for: "Delete that."), .deleteThat)
        XCTAssertEqual(VoiceCommandParser.command(for: "clear all"), .clearAll)
        XCTAssertEqual(VoiceCommandParser.command(for: "Send!"), .send)
        XCTAssertNil(VoiceCommandParser.command(for: "I'll send it tomorrow."))
        XCTAssertNil(VoiceCommandParser.command(for: "Delete the photo."))
        XCTAssertNil(VoiceCommandParser.command(for: "Clear skies today."))
        XCTAssertNil(VoiceCommandParser.command(for: "Please stop calling me."))

        XCTAssertEqual(VoiceCommandParser.batches("I'll send it tomorrow and delete that file."),
                       [VoiceBatch(text: "I'll send it tomorrow and delete that file.")])
        XCTAssertEqual(VoiceCommandParser.batches("Hi Sam. Send."), [VoiceBatch(text: "Hi Sam.", after: [.send])])
        XCTAssertEqual(VoiceCommandParser.batches("Hello there. Delete that. Hi Sam."), [VoiceBatch(text: "Hi Sam.")])
        XCTAssertEqual(VoiceCommandParser.batches("Delete that."), [VoiceBatch(before: [.deleteThat])])
        XCTAssertEqual(VoiceCommandParser.batches("Undo. Undo."), [VoiceBatch(before: [.undo, .undo])])
        XCTAssertEqual(VoiceCommandParser.batches("Hi. Send. How are you? Send."),
                       [VoiceBatch(text: "Hi.", after: [.send]), VoiceBatch(text: "How are you?", after: [.send])])
        XCTAssertEqual(VoiceCommandParser.batches("See you at five there. Delete."), [VoiceBatch(text: "See you at five")])
        XCTAssertEqual(VoiceCommandParser.batches("Hi Sam send"), [VoiceBatch(text: "Hi Sam send")],
                       "without a pause it's a word")
        XCTAssertEqual(VoiceCommandParser.batches("Hi Sam send", liveCommand: .send), [VoiceBatch(text: "Hi Sam", after: [.send])],
                       "the spotter heard it at a pause")
        XCTAssertEqual(VoiceCommandParser.batches("Okay, delete that", liveCommand: .deleteThat), [VoiceBatch()],
                       "said after a pause, \"delete that\" takes the words before it out")
    }

    func testSpotterNeedsAPauseOnBothSides() {
        var spotter = LiveCommandSpotter(startedAt: 0)
        spotter.update("I will", at: 0.3)
        spotter.update("I will send", at: 0.6)
        XCTAssertNil(spotter.tick(at: 1.2))
        XCTAssertNil(spotter.tick(at: 1.7), "\"I will send\" is no command")
        spotter.update("I will send. Send", at: 3.0)
        XCTAssertNil(spotter.tick(at: 3.5), "no pause after it yet")
        XCTAssertEqual(spotter.tick(at: 4.1), .send, "said on its own, a pause before and after")
        XCTAssertNil(spotter.tick(at: 5), "once")
        spotter.update("I will send. Send. Stop", at: 6)
        spotter.update("I will send. Send. Stop it now", at: 6.4)
        XCTAssertNil(spotter.tick(at: 7.5), "\"stop it now\" is words")
    }

    func testDeleteThatRemovesTheLastDictationAndUndoPutsItBack() {
        host.text = "Notes:"
        vm.finishDictation(with: "pick up the dry cleaning")
        XCTAssertEqual(host.text, "Notes: pick up the dry cleaning")
        vm.finishDictation(with: "Delete that.")
        XCTAssertEqual(host.text, "Notes:")
        XCTAssertEqual(vm.barNotice?.message, "Deleted “pick up the dry cleaning”")
        XCTAssertEqual(vm.barNotice?.actionTitle, "Undo")
        vm.performBarNoticeAction()
        XCTAssertEqual(host.text, "Notes: pick up the dry cleaning", "the notice's Undo puts it back exactly")
        vm.finishDictation(with: "delete that")
        vm.finishDictation(with: "Undo.")
        XCTAssertEqual(host.text, "Notes: pick up the dry cleaning", "spoken undo does too")
    }

    func testDeleteThatInsideOneDictationDropsWhatWasJustSaid() {
        vm.finishDictation(with: "Hello there. Delete that. Hi Sam, how are you?")
        XCTAssertEqual(host.text, "Hi Sam, how are you?")
    }

    func testDeleteRemovesTheLastWordAndClearTheLastSentence() {
        host.text = "Hi there. See you at the park"
        vm.finishDictation(with: "Delete.")
        XCTAssertEqual(host.text, "Hi there. See you at the ")
        vm.finishDictation(with: "Clear.")
        XCTAssertEqual(host.text, "Hi there.")
        XCTAssertEqual(vm.barNotice?.message, "Cleared last sentence")
        vm.performBarNoticeAction()
        XCTAssertEqual(host.text, "Hi there. See you at the ")
    }

    func testClearAllEmptiesTheFieldAndUndoRestoresIt() {
        host.text = "First line\nSecond"
        host.after = " and the rest"
        vm.finishDictation(with: "Clear all.")
        XCTAssertEqual(host.visible, "")
        XCTAssertEqual(vm.barNotice?.message, "Cleared all")
        vm.performBarNoticeAction()
        XCTAssertEqual(host.visible, "First line\nSecond and the rest")
    }

    func testUndoNeverDeletesWhatTheUserTypedSince() {
        vm.finishDictation(with: "see you soon")
        host.text += " typed"
        vm.finishDictation(with: "undo")
        XCTAssertEqual(host.text, "See you soon typed")
        XCTAssertEqual(vm.barNotice?.message, "Nothing to undo")
    }

    func testSendOnlyWhereTheReturnKeyIsSend() async throws {
        vm.finishDictation(with: "On my way. Send.")
        XCTAssertEqual(host.text, "On my way.", "the return key isn't Send: no return, and \"send\" isn't typed")
        XCTAssertTrue(vm.barNotice?.message.hasPrefix("Tap Send") == true)

        host.text = ""
        vm.handleTextDidChange(traits: FieldTraits(returnKeyType: .send))
        vm.finishDictation(with: "On my way. Send.")
        try await Task.sleep(nanoseconds: 50_000_000) // the return goes in a turn later
        XCTAssertEqual(host.text, "On my way.\n")
        XCTAssertEqual(vm.barNotice?.message, "Sent")
    }

    func testCommandsOffAreWords() {
        AppGroupConfig.voiceCommandsEnabled = false
        defer { AppGroupConfig.voiceCommandsEnabled = true }
        vm.finishDictation(with: "Delete that.")
        XCTAssertEqual(host.text, "Delete that.")
    }

    func testCommandHeardAtAPauseEndsTheDictation() async throws {
        let backend = VoiceFakeBackend()
        var clock: CFTimeInterval = 100
        vm.webViewEngine.makeBackend = { _ in backend }
        vm.voice.now = { clock }
        vm.handleTextDidChange(traits: FieldTraits(returnKeyType: .send))
        vm.startDictation()
        XCTAssertEqual(vm.state, .recording)
        clock = 101; backend.hear("Running late")
        clock = 101.4; backend.hear("Running late, see you soon")
        clock = 102.6; vm.voiceTick()
        XCTAssertEqual(vm.state, .recording, "a pause after words is no command")
        clock = 103; backend.hear("Running late, see you soon. Send")
        clock = 103.5; vm.voiceTick()
        XCTAssertEqual(vm.state, .recording)
        clock = 104.2; vm.voiceTick()
        XCTAssertNotEqual(vm.state, .recording, "\"send\" at a pause finished the dictation")
        try await waitUntilIdle()
        // The return goes in on its own, a moment after the text.
        for _ in 0..<100 where !host.text.hasSuffix("\n") { try await Task.sleep(nanoseconds: 10_000_000) }
        XCTAssertEqual(host.text, "Running late, see you soon.\n")
    }

    private func waitUntilIdle(timeout: TimeInterval = 3) async throws {
        let deadline = Date().addingTimeInterval(timeout)
        while vm.state != .idle && Date() < deadline { try await Task.sleep(nanoseconds: 10_000_000) }
        XCTAssertEqual(vm.state, .idle)
    }
}

// MARK: - A1 Live words in the field

@MainActor
final class LiveFieldTextTests: XCTestCase {
    private var host: VoiceTestHost!
    private var vm: KeyboardViewModel!
    private var backend: VoiceFakeBackend!

    override func setUp() async throws {
        try await super.setUp()
        host = VoiceTestHost()
        vm = host.makeViewModel()
        backend = VoiceFakeBackend()
        let backend = backend!
        vm.webViewEngine.makeBackend = { _ in backend }
        clock = 10
        vm.voice.now = { [unowned self] in self.clock }
    }

    /// The test's clock (a ✓ within 0.45 s of the start would be open mic's double tap).
    private var clock: CFTimeInterval = 10

    override func tearDown() async throws {
        if vm.state == .recording { vm.cancelDictation() }
        try await super.tearDown()
    }

    private func waitUntilIdle(timeout: TimeInterval = 3) async throws {
        let deadline = Date().addingTimeInterval(timeout)
        while vm.state != .idle && Date() < deadline { try await Task.sleep(nanoseconds: 10_000_000) }
        XCTAssertEqual(vm.state, .idle)
    }

    func testWordsAreMarkedWhileSpeakingThenReplacedByTheFinalText() async throws {
        host.text = "Plan:"
        vm.startDictation()
        backend.hear("dinner with")
        XCTAssertEqual(host.marked, " dinner with", "spaced like the final insert")
        backend.hear("dinner with Sam at five thirty")
        XCTAssertEqual(host.marked, " dinner with Sam at 5:30", "numbers formatted live too")
        XCTAssertEqual(host.text, "Plan:", "nothing committed yet")
        backend.heard = "Dinner with Sam at five thirty."
        clock += 2
        vm.confirmDictation()
        try await waitUntilIdle()
        XCTAssertEqual(host.marked, "")
        XCTAssertEqual(host.text, "Plan: Dinner with Sam at 5:30.", "the final text replaced the marked words once")
        XCTAssertEqual(host.changes, [" Dinner with Sam at 5:30."], "in one piece, over the marked words")
    }

    /// A command is never shown as words in the field (taking marked words out lost the next delete in a UIKit text
    /// view), so "delete that" deletes exactly the last dictation.
    func testCommandsAreNeverMarkedInTheField() async throws {
        XCTAssertEqual(LiveFieldText.withoutTrailingCommand("Hi Sam. Send"), "Hi Sam.")
        XCTAssertEqual(LiveFieldText.withoutTrailingCommand("Delete"), "")
        XCTAssertEqual(LiveFieldText.withoutTrailingCommand("Delete the photos"), "Delete the photos")
        XCTAssertEqual(LiveFieldText.withoutTrailingCommand("Hi Sam. Send. Stop"), "Hi Sam.")
        host.text = "Plan:"
        vm.finishDictation(with: "dinner at seven")
        vm.startDictation()
        backend.hear("Delete")
        backend.hear("Delete that")
        XCTAssertEqual(host.marked, "")
        XCTAssertTrue(host.markedCalls.isEmpty)
        backend.heard = "Delete that."
        clock += 2
        vm.confirmDictation()
        try await waitUntilIdle()
        XCTAssertEqual(host.text, "Plan:")
    }

    func testCancelTakesTheMarkedWordsOut() {
        host.text = "Hi"
        vm.startDictation()
        backend.hear("something I didn't mean")
        XCTAssertFalse(host.marked.isEmpty)
        vm.cancelDictation()
        XCTAssertEqual(host.visible, "Hi")
    }

    /// UIKit text views (iOS 27.3 simulator) leave marked text out of `documentContextBeforeInput`: that's fine.
    func testAHostThatLeavesMarkedTextOutOfItsContextStillShowsTheWords() async throws {
        host.showsMarkedText = false
        host.text = "Start"
        vm.startDictation()
        backend.hear("red")
        backend.hear("red green")
        backend.hear("red green blue")
        XCTAssertEqual(host.marked, " red green blue")
        backend.heard = "red green blue."
        clock += 2
        vm.confirmDictation()
        try await waitUntilIdle()
        XCTAssertEqual(host.text, "Start red green blue.")
    }

    /// The cursor moved while recording (the host committed the words where they were): the bar caption takes over.
    func testWhenTheFieldChangesUnderTheWordsTheCaptionTakesOver() async throws {
        host.text = "Start"
        vm.startDictation()
        backend.hear("red")
        host.unmark()
        host.text = "Another paragraph" // the user tapped elsewhere
        backend.hear("red green")
        backend.hear("red green blue")
        XCTAssertEqual(host.marked, "", "taken out again after the host disagreed twice")
        XCTAssertEqual(vm.partialText, "red green blue", "the bar caption still shows the words")
        backend.heard = "red green blue."
        clock += 2
        vm.confirmDictation()
        try await waitUntilIdle()
        XCTAssertEqual(host.text, "Another paragraph red green blue.", "inserted the usual way, once")

        // The rest of this keyboard session, that field gets the caption only.
        let before = host.markedCalls.count
        vm.startDictation()
        backend.hear("again")
        XCTAssertEqual(host.markedCalls.count, before)
        vm.cancelDictation()
    }

    func testLeavingTheKeyboardKeepsTheWordsInTheField() {
        host.text = "Note"
        vm.startDictation()
        backend.hear("call the plumber")
        vm.interruptDictationForDisappearance()
        XCTAssertEqual(host.text, "Note call the plumber")
        XCTAssertEqual(host.marked, "")
        XCTAssertNil(HeldDictationStore.current(), "nothing to paste back: the words are in the field")
    }

    func testUndoCleanupStillWorks() async throws {
        vm = host.makeViewModel(cleanup: VoiceUpperCleanup())
        let backend = backend!
        vm.webViewEngine.makeBackend = { _ in backend }
        vm.voice.now = { [unowned self] in self.clock }
        vm.startDictation()
        backend.hear("hello there")
        clock += 2
        vm.confirmDictation()
        try await waitUntilIdle()
        XCTAssertEqual(host.text, "Hello there (cleaned)")
        vm.undoCleanup()
        XCTAssertEqual(host.text, "Hello there")
        vm.finishDictation(with: "delete that")
        XCTAssertEqual(host.text, "", "the ledger followed Undo Cleanup")
    }

    func testSettingOffKeepsWordsInTheBar() {
        AppGroupConfig.voiceLiveTextEnabled = false
        defer { AppGroupConfig.voiceLiveTextEnabled = true }
        vm.startDictation()
        backend.hear("just the bar")
        XCTAssertEqual(host.marked, "")
        XCTAssertEqual(vm.partialText, "just the bar")
        vm.cancelDictation()
    }

    func testNoMarkedTextOverAHostSelection() {
        host.text = "Meet "
        host.selected = "Saturday"
        vm.startDictation()
        backend.hear("change it")
        XCTAssertEqual(host.selected, "Saturday", "an edit by voice may want the selection")
        vm.cancelDictation()
    }
}

// MARK: - A3 Edit by voice

@MainActor
final class VoiceEditTests: XCTestCase {
    private var host: VoiceTestHost!
    private var vm: KeyboardViewModel!
    private var rewriter: VoiceFakeRewriter!

    override func setUp() async throws {
        try await super.setUp()
        host = VoiceTestHost()
        vm = host.makeViewModel()
        rewriter = VoiceFakeRewriter()
        let rewriter = rewriter!
        vm.voice.rewriterProvider = { rewriter }
    }

    private func waitUntilIdle(timeout: TimeInterval = 3) async throws {
        let deadline = Date().addingTimeInterval(timeout)
        while vm.state != .idle && Date() < deadline { try await Task.sleep(nanoseconds: 10_000_000) }
        XCTAssertEqual(vm.state, .idle)
    }

    func testParsingInstructions() {
        XCTAssertEqual(VoiceEditInstruction.parse("Change Saturday to Sunday.", explicit: false), .replace("Saturday", "Sunday"))
        XCTAssertEqual(VoiceEditInstruction.parse("replace the cat with the dog", explicit: false), .replace("the cat", "the dog"))
        XCTAssertEqual(VoiceEditInstruction.parse("Add a pizza emoji.", explicit: false), .addEmoji("🍕"))
        XCTAssertEqual(VoiceEditInstruction.parse("Make it shorter.", explicit: false), .rewrite("Make it shorter."))
        XCTAssertEqual(VoiceEditInstruction.parse("Make it more professional", explicit: false), .rewrite("Make it more professional"))
        XCTAssertNil(VoiceEditInstruction.parse("Can you make it shorter?", explicit: false))
        XCTAssertNil(VoiceEditInstruction.parse("See you on Saturday.", explicit: false))
        XCTAssertEqual(VoiceEditInstruction.parse("more casual please", explicit: true), .rewrite("more casual please"))
        XCTAssertEqual(VoiceEditInstruction.parse("Change it to the past tense", explicit: false), .rewrite("Change it to the past tense"))
        XCTAssertEqual(VoiceTextEdits.replacing("saturday", with: "sunday", in: "See you Saturday at 5."), "See you Sunday at 5.")
        XCTAssertNil(VoiceTextEdits.replacing("Sat", with: "Sun", in: "See you Saturday"), "whole words only")

        // A live caption is judged without the commands said after it ("stop" in open mic), as the final text is.
        XCTAssertTrue(VoiceEditInstruction.mayBeInstruction("Change Saturday", commands: true))
        XCTAssertTrue(VoiceEditInstruction.mayBeInstruction("Change Saturday to Sunday. Stop", commands: true))
        XCTAssertTrue(VoiceEditInstruction.mayBeInstruction("Change Saturday to Sunday. Send. Stop", commands: true))
        XCTAssertTrue(VoiceEditInstruction.mayBeInstruction("Change Saturday. To Sunday", commands: true),
                      "the engine's period inside it: still what the final text edits with")
        XCTAssertFalse(VoiceEditInstruction.mayBeInstruction("See you on Saturday. Stop", commands: true))
        XCTAssertFalse(VoiceEditInstruction.mayBeInstruction("Change of plans. We're meeting Sunday", commands: true))
    }

    func testChangeXToYEditsTheLastDictationWithUndo() {
        host.text = "Re:"
        vm.finishDictation(with: "let's meet on Saturday at the cafe")
        XCTAssertEqual(host.text, "Re: let's meet on Saturday at the cafe")
        vm.finishDictation(with: "Change Saturday to Sunday.")
        XCTAssertEqual(host.text, "Re: let's meet on Sunday at the cafe")
        XCTAssertEqual(vm.barNotice?.message, "Edited")
        vm.performBarNoticeAction()
        XCTAssertEqual(host.text, "Re: let's meet on Saturday at the cafe")
    }

    /// "Change Saturday to Sunday" is a change of mind, not a word the speech model got wrong. Found on the Duo used
    /// for the voice UI tests: after two such edits "Learn from my fixes" had `saturday → Sunday`, and every later
    /// dictation of "Saturday" came out as "Sunday".
    func testAnEditByVoiceIsNeverLearnedAsAFix() {
        defer { DictationVocabulary.reload(learnedRecords: []) }
        for _ in 0..<3 {
            host.text = ""
            vm.wordsDidAppear()
            vm.finishDictation(with: "see you on Saturday at the park")
            vm.finishDictation(with: "Change Saturday to Sunday.")
            vm.handleTextDidChange(traits: FieldTraits(hasText: true))
            XCTAssertEqual(host.text, "See you on Sunday at the park")
            vm.wordsKeyboardWillHide() // settles the dictation followed for fixes
        }
        host.text = ""
        vm.wordsDidAppear()
        vm.finishDictation(with: "Saturday works for me")
        XCTAssertEqual(host.text, "Saturday works for me")
        XCTAssertTrue(DictationLearningRule.active(vm.words.loadRecords()).isEmpty, "nothing learned")
    }

    func testChangeWithAWordThatIsNotThereIsDictatedText() {
        vm.finishDictation(with: "the car needs a service")
        vm.finishDictation(with: "Change the oil to synthetic.")
        XCTAssertEqual(host.text, "The car needs a service Change the oil to synthetic.")
    }

    func testAddAnEmoji() {
        vm.finishDictation(with: "pizza tonight?")
        vm.finishDictation(with: "add a pizza emoji")
        XCTAssertEqual(host.text, "Pizza tonight? 🍕")
    }

    func testRewriteUsesTheModelAndCanBeUndone() async throws {
        vm.finishDictation(with: "hey so I was wondering if maybe we could possibly meet tomorrow")
        rewriter.answer = "Could we meet tomorrow?"
        vm.finishDictation(with: "Make it shorter.")
        XCTAssertEqual(vm.state, .cleaningUp)
        XCTAssertEqual(vm.postProcessLabel, "Editing…")
        try await waitUntilIdle()
        XCTAssertEqual(host.text, "Could we meet tomorrow?")
        XCTAssertEqual(rewriter.requests.first?.instruction, "Make it shorter.")
        vm.performBarNoticeAction()
        XCTAssertEqual(host.text, "Hey so I was wondering if maybe we could possibly meet tomorrow")
    }

    func testWithoutAppleIntelligenceAnInstructionIsDictatedText() {
        rewriter.isAvailable = false
        vm.finishDictation(with: "the plan is set")
        vm.finishDictation(with: "Make it shorter.")
        XCTAssertEqual(host.text, "The plan is set Make it shorter.")
    }

    func testEditsTheHostSelection() {
        host.text = "Meet "
        host.selected = "Saturday"
        host.after = " at 5"
        vm.finishDictation(with: "change Saturday to Sunday")
        XCTAssertEqual(host.visible, "Meet Sunday at 5")
    }

    func testTheEditActionOnATwoThumbSelection() async throws {
        let backend = VoiceFakeBackend()
        vm.webViewEngine.makeBackend = { _ in backend }
        host.text = "The meeting is on Tuesday"
        var selection = TextSelection(before: host.text, after: "")
        selection.offset = -7
        vm.voiceStartEdit(selection)
        XCTAssertEqual(vm.state, .recording)
        XCTAssertEqual(vm.voiceRecordingHint, "Say how to change it")
        backend.hear("change it to Wednesday")
        XCTAssertEqual(host.marked, "", "an instruction is never marked in the field")
        rewriter.answer = "Wednesday"
        vm.confirmDictation()
        try await waitUntilIdle()
        XCTAssertEqual(host.text, "The meeting is on Wednesday")
    }

    func testEditOffMeansWords() {
        AppGroupConfig.voiceEditEnabled = false
        defer { AppGroupConfig.voiceEditEnabled = true }
        vm.finishDictation(with: "see you Saturday")
        vm.finishDictation(with: "Change Saturday to Sunday.")
        XCTAssertEqual(host.text, "See you Saturday Change Saturday to Sunday.")
        XCTAssertFalse(vm.textSelectionActions.contains(.edit))
    }
}

// MARK: - Open mic

@MainActor
final class OpenMicTests: XCTestCase {
    private var host: VoiceTestHost!
    private var vm: KeyboardViewModel!
    private var backend: VoiceFakeBackend!
    private var clock: CFTimeInterval = 50

    override func setUp() async throws {
        try await super.setUp()
        host = VoiceTestHost()
        vm = host.makeViewModel()
        backend = VoiceFakeBackend()
        let backend = backend!
        vm.webViewEngine.makeBackend = { _ in backend }
        clock = 50
        vm.voice.now = { [unowned self] in self.clock }
    }

    override func tearDown() async throws {
        if vm.state == .recording { vm.cancelDictation() }
        try await super.tearDown()
    }

    private func waitFor(_ state: KeyboardDictationState, timeout: TimeInterval = 3) async throws {
        let deadline = Date().addingTimeInterval(timeout)
        while vm.state != state && Date() < deadline { try await Task.sleep(nanoseconds: 10_000_000) }
        XCTAssertEqual(vm.state, state)
    }

    func testDoubleTapTurnsOnOpenMicWithoutTheSilenceStop() {
        vm.startDictation()
        clock += 0.2
        vm.confirmDictationFromTap()
        XCTAssertEqual(vm.state, .recording, "the second tap didn't stop it")
        XCTAssertTrue(vm.voice.openMic)
        XCTAssertEqual(vm.voiceRecordingHint, "Open mic · say “stop” to end")
        XCTAssertGreaterThan(vm.webViewEngine.silenceTimeout, 1e9, "no silence stop")
        clock += 3
        vm.confirmDictationFromTap()
        XCTAssertNotEqual(vm.state, .recording, "a later ✓ ends it")
    }

    /// The silence stop, a stalled capture and the spotter finish the dictation however soon they come: only a tap is
    /// a double tap (found by `CaptureStallTests`, whose stall comes within the double-tap window).
    func testOnlyATapIsADoubleTap() {
        vm.startDictation()
        clock += 0.1
        vm.confirmDictation()
        XCTAssertNotEqual(vm.state, .recording)
        XCTAssertFalse(vm.voice.openMic)
    }

    func testAQuickTapIsNotADoubleTapWhenOff() {
        AppGroupConfig.voiceOpenMicEnabled = false
        defer { AppGroupConfig.voiceOpenMicEnabled = true }
        vm.startDictation()
        clock += 0.2
        vm.confirmDictationFromTap()
        XCTAssertNotEqual(vm.state, .recording)
    }

    /// Together with the text the return would only be a new line: apps send on a change that is just a return.
    func testSendGoesInOnItsOwnAfterTheText() async throws {
        vm.handleTextDidChange(traits: FieldTraits(returnKeyType: .send))
        vm.startDictation()
        backend.hear("on my way")
        host.endTurn()
        backend.hear("On my way. Send.")
        clock += 2
        vm.confirmDictation()
        try await waitFor(.idle)
        let deadline = Date().addingTimeInterval(2)
        while host.changes.last != "\n", Date() < deadline { try await Task.sleep(nanoseconds: 10_000_000) }
        XCTAssertEqual(host.changes, ["On my way.", "\n"])
        XCTAssertEqual(host.visible, "On my way.\n")
    }

    /// The keyboard went without a word: the text is held once, nothing is sent, and the microphone stays off.
    func testNothingRunsOnAfterTheKeyboardIsGone() async throws {
        defer { HeldDictationStore.removeAll() }
        for (cleanup, showsLiveWords) in [(nil, false), (VoiceUpperCleanup(), false), (nil, true)] as [(DictationPostProcessor?, Bool)] {
            HeldDictationStore.removeAll()
            vm.postProcessorProvider = { cleanup }
            vm.handleTextDidChange(traits: FieldTraits(returnKeyType: .send))
            vm.startDictation()
            clock += 0.2
            vm.confirmDictationFromTap()
            XCTAssertTrue(vm.voice.openMic)
            vm.voice.openMicState = .on(continues: true)
            if showsLiveWords {
                backend.hear("On my way")
                host.endTurn()
                XCTAssertEqual(host.marked, "On my way")
            }
            let changes = host.changes, marks = host.markedCalls.count
            vm.canWriteHost = { false }
            vm.dismissBarNotice()
            vm.finishDictation(with: "On my way. Send.")
            for _ in 0..<20 { try await Task.sleep(nanoseconds: 10_000_000) }
            XCTAssertEqual(vm.state, .idle, "not listening again")
            XCTAssertFalse(vm.voice.openMic)
            XCTAssertTrue(vm.voice.pendingAfter.isEmpty)
            XCTAssertNil(vm.voice.live)
            XCTAssertNil(vm.barNotice, "nothing was sent")
            XCTAssertEqual(host.changes, changes)
            XCTAssertEqual(host.markedCalls.count, marks)
            if showsLiveWords {
                XCTAssertNil(HeldDictationStore.current(), "the words are in the field already")
            } else {
                XCTAssertEqual(HeldDictationStore.current()?.text, "On my way. Send.")
            }
            vm.canWriteHost = { true }
        }
    }

    /// The same when it goes during the cleanup.
    func testAKeyboardThatGoesDuringCleanupHoldsTheText() async throws {
        final class Slow: DictationPostProcessor {
            func process(_ transcript: String) async throws -> String {
                try await Task.sleep(nanoseconds: 100_000_000)
                return transcript + " (cleaned)"
            }
            func fallback(for transcript: String) -> String { transcript }
        }
        defer { HeldDictationStore.removeAll() }
        vm.postProcessorProvider = { Slow() }
        vm.startDictation()
        vm.finishDictation(with: "On my way.")
        XCTAssertEqual(vm.state, .cleaningUp)
        let changes = host.changes
        vm.canWriteHost = { false }
        try await waitFor(.idle)
        XCTAssertEqual(HeldDictationStore.current()?.text, "On my way.")
        XCTAssertEqual(host.changes, changes)
    }

    /// Open mic goes on after it, and doesn't push the return into the text before it.
    func testOpenMicListensAgainAfterSend() async throws {
        vm.handleTextDidChange(traits: FieldTraits(returnKeyType: .send))
        vm.startDictation()
        clock += 0.2
        vm.confirmDictationFromTap()
        XCTAssertTrue(vm.voice.openMic)
        clock += 1; backend.hear("On my way")
        clock += 1.5; vm.voiceTick()
        clock += 0.5; backend.hear("On my way. Send") // heard while listening: ✓ would end open mic
        clock += 1.2; vm.voiceTick()
        let deadline = Date().addingTimeInterval(3)
        while host.changes.last != "\n" || vm.state != .recording, Date() < deadline { try await Task.sleep(nanoseconds: 10_000_000) }
        XCTAssertEqual(host.changes, ["On my way.", "\n"])
        XCTAssertEqual(vm.state, .recording, "open mic goes on")
        XCTAssertTrue(vm.voice.openMic)
    }

    /// Dictates `words` with `caption` marked in the field on the way.
    private func dictate(_ words: String, showing caption: String) async throws {
        vm.startDictation()
        backend.hear(caption)
        host.endTurn()
        XCTAssertFalse(host.marked.isEmpty, "the caption is in the field")
        backend.hear(words)
        clock += 2
        vm.confirmDictation()
        try await waitFor(.idle)
        host.endTurn()
    }

    /// The app gets a command's deletes before the emptied marked words, and the first one only took those.
    func testDeleteThatAfterWordsWereMarked() async throws {
        vm.finishDictation(with: "Hello there.")
        try await dictate("Delete that. See you at six.", showing: "delete tha see you")
        XCTAssertEqual(host.visible, "See you at six.")
    }

    func testClearAfterWordsWereMarked() async throws {
        host.text = "Hi there. See you at the park."
        try await dictate("Clear.", showing: "clea")
        XCTAssertEqual(host.visible, "Hi there.")
    }

    func testUndoAfterWordsWereMarked() async throws {
        host.text = "Notes:"
        vm.finishDictation(with: "call the plumber")
        try await dictate("Undo.", showing: "and do")
        XCTAssertEqual(host.visible, "Notes:")
    }

    func testChangeAfterWordsWereMarked() async throws {
        vm.finishDictation(with: "See you on Saturday.")
        try await dictate("Change Saturday to Sunday.", showing: "chain saturday")
        XCTAssertEqual(host.visible, "See you on Sunday.")
    }

    /// "send" after an edit or a command, not only after dictated text.
    func testSendAfterAnEditGoesInOnItsOwn() async throws {
        vm.handleTextDidChange(traits: FieldTraits(returnKeyType: .send))
        vm.finishDictation(with: "See you on Saturday.")
        host.endTurn()
        try await dictate("Change Saturday to Sunday. Send.", showing: "chain saturday")
        try await waitForReturn()
        XCTAssertEqual(host.visible, "See you on Sunday.\n")
        XCTAssertEqual(host.changes.last, "\n", "\(host.changes)")
    }

    func testSendAfterARewriteGoesInOnItsOwn() async throws {
        final class Shorter: VoiceEditRewriting {
            var isAvailable: Bool { true }
            func rewrite(_ text: String, instruction: String) async throws -> String { "See you." }
        }
        vm.voice.rewriterProvider = { Shorter() }
        vm.handleTextDidChange(traits: FieldTraits(returnKeyType: .send))
        vm.finishDictation(with: "I will see you on Saturday.")
        host.endTurn()
        try await dictate("Make it shorter. Send.", showing: "naked short")
        try await waitForReturn()
        XCTAssertEqual(host.visible, "See you.\n")
        XCTAssertEqual(host.changes.last, "\n", "\(host.changes)")
    }

    func testSendAfterDeleteThatGoesInOnItsOwn() async throws {
        vm.handleTextDidChange(traits: FieldTraits(returnKeyType: .send))
        vm.finishDictation(with: "On my way.")
        vm.finishDictation(with: "Or not.")
        host.endTurn()
        try await dictate("Delete that. Send.", showing: "delete tha")
        try await waitForReturn()
        XCTAssertEqual(host.visible, "On my way.\n")
        XCTAssertEqual(host.changes.last, "\n", "\(host.changes)")
    }

    /// The rewrite failed: "send" was meant for the shorter text.
    func testSendAfterAFailedRewriteDoesNotSend() async throws {
        let failing = VoiceFakeRewriter()
        vm.voice.rewriterProvider = { failing }
        vm.handleTextDidChange(traits: FieldTraits(returnKeyType: .send))
        vm.finishDictation(with: "I will see you on Saturday.")
        vm.finishDictation(with: "Make it shorter. Send.")
        try await waitFor(.idle)
        try await Task.sleep(nanoseconds: 100_000_000)
        XCTAssertEqual(host.visible, "I will see you on Saturday.")
        XCTAssertEqual(vm.barNotice?.message, "Couldn't edit that. Try again.")
    }

    func testClearAllLeavesTheTextSaidAfterIt() async throws {
        host.text = "Something old."
        vm.finishDictation(with: "Clear all. See you at six.")
        try await Task.sleep(nanoseconds: 400_000_000)
        XCTAssertEqual(host.visible, "See you at six.")
    }

    /// Only the end of a long text is gone when "send" comes.
    func testSendAfterClearAllSendsNothingOld() async throws {
        host.showsAtMost = 12
        host.text = "The first paragraph. The second."
        vm.handleTextDidChange(traits: FieldTraits(returnKeyType: .send))
        vm.finishDictation(with: "Clear all. Send.")
        try await Task.sleep(nanoseconds: 600_000_000)
        XCTAssertEqual(host.visible, "", "all of it is cleared")
        XCTAssertFalse(host.changes.contains { $0.contains("\n") }, "\(host.changes)")

        host.text = "The first paragraph. The second."
        vm.finishDictation(with: "Clear all. Hi Sam. Send.")
        try await Task.sleep(nanoseconds: 300_000_000)
        XCTAssertFalse(host.changes.contains { $0.contains("\n") }, "\(host.changes)")
        XCTAssertTrue(vm.barNotice?.message.hasPrefix("Tap Send to send.") == true, vm.barNotice?.message ?? "nil")
        host.text = ""
        vm.finishDictation(with: "Hi Sam. Send.")
        try await waitForReturn()
        XCTAssertEqual(host.visible, "Hi Sam.\n", "the next one is sent again")
    }

    private func waitForReturn() async throws {
        let deadline = Date().addingTimeInterval(1)
        while !host.visible.hasSuffix("\n"), Date() < deadline { try await Task.sleep(nanoseconds: 10_000_000) }
    }

    func testOpenMicListensAgainAfterACommandAndStopEndsIt() async throws {
        vm.handleTextDidChange(traits: FieldTraits(returnKeyType: .send))
        vm.startDictation()
        clock += 0.2
        vm.confirmDictationFromTap()
        XCTAssertTrue(vm.voice.openMic)
        clock += 1; backend.hear("Hi Sam")
        clock += 1.5; vm.voiceTick()
        clock += 0.5; backend.hear("Hi Sam. Send")
        clock += 1.2; vm.voiceTick()
        try await waitFor(.recording)
        XCTAssertEqual(host.text, "Hi Sam.\n")
        XCTAssertTrue(vm.voice.openMic, "still open mic after \"send\"")

        backend.heard = ""
        clock += 1; backend.hear("Stop")
        clock += 1.2; vm.voiceTick()
        try await waitFor(.idle)
        XCTAssertFalse(vm.voice.openMic)
        XCTAssertEqual(host.text, "Hi Sam.\n", "\"stop\" isn't typed")
    }

    /// Found capturing App Store screenshots on the unfolded Duo: "change Saturday to Sunday" [pause] "stop" in open mic
    /// gave "Saunday". At "Stop" the caption became two sentences, so it no longer looked like an instruction and was
    /// marked in the field; at the end those marked words were taken out, which loses the next delete in a UIKit text
    /// view, and the edit's first delete was that one.
    func testOpenMicChangeXToYThenStopEditsExactly() async throws {
        vm.finishDictation(with: "See you on Saturday at the park.")
        XCTAssertEqual(host.text, "See you on Saturday at the park.")
        vm.startDictation()
        clock += 0.2
        vm.confirmDictationFromTap()
        XCTAssertTrue(vm.voice.openMic)
        clock += 1; backend.hear("Change Saturday")
        clock += 0.3; backend.hear("Change Saturday to Sunday")
        clock += 0.3; backend.hear("Change Saturday to Sunday.") // the engine's period at the pause
        clock += 1.2; vm.voiceTick()
        XCTAssertEqual(vm.state, .recording, "an instruction is no command")
        clock += 0.4; backend.hear("Change Saturday to Sunday. Stop")
        XCTAssertFalse(host.markedCalls.contains { $0.contains("Change") }, "an instruction is never marked in the field")
        clock += 1.2; vm.voiceTick()
        try await waitFor(.idle)
        XCTAssertFalse(vm.voice.openMic, "\"stop\" ended open mic")
        XCTAssertEqual(host.visible, "See you on Sunday at the park.")
        XCTAssertEqual(vm.barNotice?.message, "Edited")
    }
}

// MARK: - Hex's guard sentences (ported, MIT)

enum HexCases {
    static let numbersWritten: [(String, String)] = [
        ("Between five and ten minutes.", "Between 5 and 10 minutes."),
        ("Two or three days.", "2 or 3 days."),
        ("One to two hours.", "1 to 2 hours."),
        ("Meet at seven fifteen pm.", "Meet at 7:15 pm."),
        ("Seven oh five am.", "7:05 am."),
        ("At five o'clock.", "At 5 o'clock."),
        ("It's one mile away.", "It's 1 mile away."),
        ("It costs one dollar.", "It costs $1."),
        ("Five million dollars.", "$5 million."),
        ("Two thousand and five.", "2005."),
        ("May second.", "May 2nd."),
        ("On the first of may.", "On the 1st of may."),
        ("On September thirtieth.", "On September 30th."),
        ("Five point five dollars.", "$5.50."),
        ("Call five five five, one two three, four five six seven.", "Call 555-123-4567."),
        ("Built in nineteen oh five.", "Built in 1905."),
        ("It's minus one.", "It's -1."),
        ("Twenty-five people.", "25 people."),
        ("Two hundred people.", "200 people."),
        ("Three point five million.", "3.5 million."),
        ("Twenty one guns.", "21 guns."),
        ("Six feet.", "6 feet."),
        ("A hundred and fifty people came.", "150 people came."),
        ("About a hundred and twenty.", "About 120."),
        ("It was a hundred and five degrees.", "It was 105 degrees."),
        ("I gave a hundred and ten percent.", "I gave 110%."),
        ("A thousand and one nights.", "1001 nights."),
        ("One point twenty one gigawatts.", "1.21 gigawatts."),
        ("Ten to fifteen percent.", "10 to 15%."),
        ("Five to ten percent.", "5 to 10%."),
        ("Fifty one percent.", "51%."),
        ("One in ten people.", "1 in 10 people."),
        ("Eight out of ten cats.", "8 out of 10 cats."),
        ("Nine times out of ten.", "9 times out of 10."),
        ("From zero to one hundred.", "From 0 to 100."),
        ("She is five foot six.", "She is 5 foot 6."),
        ("The code is oh four seven two.", "The code is 0472."),
        ("My zip is nine oh two one oh.", "My zip is 90210."),
        ("Area fifty one.", "Area 51."),
        ("Apollo thirteen.", "Apollo 13."),
        ("I shop at Forever Twenty One.", "I shop at Forever 21."),
        ("iPhone seventeen pro.", "iPhone 17 pro."),
        ("Windows eleven.", "Windows 11."),
        ("Twenty people came.", "20 people came."),
    ]
    static let numbersAsSaid: [String] = [
        "One of them is broken.",
        "No one came to the meeting.",
        "That's the one I wanted.",
        "For once, it worked.",
        "To be honest, I won the game.",
        "I want to go too.",
        "Give me a second.",
        "We'll go through them one by one.",
        "We need one more chair.",
        "Use half a cup of sugar.",
        "Two thirds of the team agreed.",
        "I'll be there in one and a half hours.",
        "She finished first in the race.",
        "This is the third time I've asked.",
        "The app is four ninety nine a month.",
        "Lunch was twelve fifty.",
        "The score was three to one.",
        "Kids aged eight to twelve can join.",
        "I ate breakfast at eight.",
        "We shipped build one thirty this morning.",
        "I work nine to five.",
        "The five point plan.",
        "Back in the nineteen nineties.",
        "Just my two cents.",
        "Ten to five.",
        "One or two people came.",
        "We sold 2,400 units.",
        "The app is $4.99 a month.",
        "Meet at 7:15.",
        "He lives on the twenty first floor.",
        "Have you tried GPT five yet?",
        "The deadline is march third.",
        "Two plus two equals four.",
        "Five, six, seven.",
        "Five five.",
        "It's a two-way street.",
        "Take a ten-minute break.",
        "Quarter past two.",
        "Twenty past six.",
        "Two of us went.",
        "Those two are fine.",
        "Two dozen eggs.",
        "A hundred people.",
        "I love Twenty One Pilots.",
        "Use Eleven Labs for the voice.",
        "Ten Thousand Villages has nice gifts.",
        "I watched Fifty Shades of Grey.",
        "We saw Twelve Angry Men.",
        "I watch Sixty Minutes.",
        "Let's get Five Guys for lunch.",
        "We went to Six Flags.",
        "Ten minus five is five.",
        "Ten times two is twenty.",
        "Ten minus five.",
        "At one point two people left.",
        "Oh one more thing.",
        "A hundred percent.",
        "It cost a hundred dollars.",
        "It's a couple hundred bucks.",
        "A few thousand people came.",
        "A million reasons.",
        "Half a million people.",
        "Two to three hundred people.",
        "One or two hundred people.",
    ]
    static let prose: [String] = [
        "The first time I saw it, I loved it.",
        "She is one of the best.",
        "I have two dogs and three cats.",
        "Don't second guess yourself.",
        "At first I didn't like it, but then I did.",
        "First things first, let's eat.",
        "He finished first and I finished second.",
        "One day we'll go there.",
        "Give me one second.",
        "It's the second time this week.",
        "We bought a new line of shoes.",
        "The bullet points are on the slide.",
        "I need to dash, see you.",
        "Number one fans only.",
        "One, two, three, go!",
        "Step by step, we got there.",
        "Who came first, the chicken or the egg?",
        "My first car was red and my second was blue.",
        "Two, maybe three people came.",
        "One more thing, call me later.",
        "The 1st time I saw it, I had to 2nd guess myself, one of the best, I have 2 dogs.",
        "First of all, thank you for coming.",
        "A bullet hit the wall.",
        "In the first place, it was not my fault.",
        "Add a new paragraph about pricing.",
        "Firstly, I disagree.",
        "We'll meet at 1, 2, or 3.",
        "Chapter one, two and three are done.",
        "One, two, buckle my shoe. Three, four, shut the door.",
        "He said one thing, then another.",
        "I was second in line, and first in my heart.",
        "The second half was better than the first.",
        "One of them said two words.",
        "First come, first served.",
        "Second to none.",
        "We'll do it in one, two weeks.",
        "Item one is missing.",
        "Point taken, next item please.",
        "Meet me at 1:30. 2 people are coming.",
        "That's a new line for me.",
        "Our new line of credit is ready.",
        "Third time's the charm.",
        "I came in second, and then first the next year.",
        "Last, but not least, thanks.",
        "One, I'm tired.",
        "First, let me say thanks for coming.",
        "Finally, we're done. Lastly, go home.",
        "The dash cam caught it.",
        "Number two pencils only.",
        "There are two options. One, we wait.",
    ]
}
