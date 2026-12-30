import XCTest

/// A text field as a UIKit host shows it to a keyboard: cursor offsets in UTF-16 units (an emoji is two), deleteBackward
/// removes one `Character`, and the context before / after the cursor stops at the paragraph around it.
@MainActor
final class FakeTextHost {
    var text: [Character] = []
    var cursor = 0 // in Characters
    var limitsToParagraph = false

    init(_ s: String = "", cursor: Int? = nil, limitsToParagraph: Bool = false) {
        text = Array(s)
        self.cursor = cursor ?? text.count
        self.limitsToParagraph = limitsToParagraph
    }

    var string: String { String(text) }

    var before: String {
        var start = cursor
        if limitsToParagraph {
            // The paragraph's start; at a paragraph's start the host shows just the line break.
            while start > 0, text[start - 1] != "\n" { start -= 1 }
            if start == cursor, start > 0 { start -= 1 }
        } else {
            start = 0
        }
        return String(text[start..<cursor])
    }

    var after: String {
        var end = cursor
        if limitsToParagraph {
            while end < text.count, text[end] != "\n" { end += 1 }
        } else {
            end = text.count
        }
        return String(text[cursor..<end])
    }

    func insert(_ s: String) {
        let chars = Array(s)
        text.insert(contentsOf: chars, at: cursor)
        cursor += chars.count
    }

    func deleteBackward() {
        guard cursor > 0 else { return }
        text.remove(at: cursor - 1)
        cursor -= 1
    }

    /// UIKit's `adjustTextPosition(byCharacterOffset:)`: the offset counts UTF-16 units.
    func adjust(_ utf16Offset: Int) {
        var remaining = utf16Offset
        while remaining > 0, cursor < text.count {
            remaining -= text[cursor].utf16.count
            cursor += 1
        }
        while remaining < 0, cursor > 0 {
            cursor -= 1
            remaining += text[cursor].utf16.count
        }
    }

    func attach(to vm: KeyboardViewModel) {
        vm.insertTextHandler = { [unowned self] in self.insert($0) }
        vm.deleteBackwardHandler = { [unowned self] in self.deleteBackward() }
        vm.adjustTextPositionHandler = { [unowned self] in self.adjust($0) }
        vm.documentContextBeforeInputProvider = { [unowned self] in self.before }
        vm.documentContextAfterInputProvider = { [unowned self] in self.after }
        vm.hasTextProvider = { [unowned self] in !self.text.isEmpty }
    }
}

/// Delete-swipe, the editing panel, one-handed mode, symbols on letters, :emoji shortcodes and Incognito
/// (KeysFeatures.swift).
@MainActor
final class KeysFeaturesTests: XCTestCase {
    private var host: FakeTextHost!
    private var vm: KeyboardViewModel!
    private var pasteboard: String?

    override func setUp() async throws {
        try await super.setUp()
        AppGroupConfig.setIncognito(false)
        AppGroupConfig.resetIncognitoProcessStateForTesting()
        AppGroupConfig.deleteSwipeEnabled = true
        AppGroupConfig.slideToTypeEnabled = true
        host = FakeTextHost()
        vm = KeyboardViewModel()
        vm.usePersonalLanguage(PersonalLanguage(defaults: nil))
        host.attach(to: vm)
        vm.postProcessorProvider = { nil }
        vm.hasFullAccess = true
        pasteboard = nil
        vm.copyToPasteboardHandler = { [unowned self] in self.pasteboard = $0 }
        vm.readClipboardHandler = { [unowned self] in self.pasteboard }
        vm.refreshState(hasFullAccess: true, needsInputModeSwitchKey: false, traits: FieldTraits())
    }

    override func tearDown() async throws {
        AppGroupConfig.setIncognito(false)
        AppGroupConfig.resetIncognitoProcessStateForTesting()
        AppGroupConfig.oneHandedSide = .off
        AppGroupConfig.slideToTypeEnabled = true
        try await super.tearDown()
    }

    private func place(_ s: String, cursor: Int? = nil, paragraphs: Bool = false) {
        host.text = Array(s)
        host.cursor = cursor ?? host.text.count
        host.limitsToParagraph = paragraphs
        vm.refreshState(hasFullAccess: true, needsInputModeSwitchKey: false, traits: FieldTraits())
    }

    // MARK: Delete-swipe: words

    func testWordLengthTakesTheSpacesAndPunctuationAfterAWord() {
        XCTAssertEqual(DeleteWordSwipe.wordLength(before: "Hello, world. "), 7) // "world. "
        XCTAssertEqual(DeleteWordSwipe.wordLength(before: "Hello"), 5)
        XCTAssertEqual(DeleteWordSwipe.wordLength(before: "don't"), 5)
        XCTAssertNil(DeleteWordSwipe.wordLength(before: ""))
    }

    func testStepLengthsWalkBackWordByWord() {
        XCTAssertEqual(DeleteWordSwipe.stepLengths(before: "the quick brown fox"), [3, 6, 6, 4]) // "fox", "brown ", "quick ", "the "
        XCTAssertEqual(DeleteWordSwipe.stepLengths(before: "the quick brown fox", maxSteps: 2), [3, 6])
    }

    func testEmojiCountAsWordsAndAreOneCharacter() {
        // "see you 👋🏽" : the waving hand with a skin tone is one Character (4 UTF-16 units).
        XCTAssertEqual(DeleteWordSwipe.stepLengths(before: "see you 👋🏽"), [1, 4, 4])
        XCTAssertEqual(DeleteWordSwipe.stepLengths(before: "ok 👨‍👩‍👧"), [1, 3])
    }

    func testWordCountNeedsHalfAKeyThenOneKeyPerWord() {
        let pitch: CGFloat = 40
        XCTAssertEqual(DeleteWordSwipe.wordCount(travel: 10, pitch: pitch), 0)
        XCTAssertEqual(DeleteWordSwipe.wordCount(travel: 20, pitch: pitch), 1)
        XCTAssertEqual(DeleteWordSwipe.wordCount(travel: 59, pitch: pitch), 1)
        XCTAssertEqual(DeleteWordSwipe.wordCount(travel: 60, pitch: pitch), 2)
        XCTAssertEqual(DeleteWordSwipe.wordCount(travel: 140, pitch: pitch), 4)
        XCTAssertEqual(DeleteWordSwipe.wordCount(travel: -30, pitch: pitch), 0)
    }

    func testPlanPreviewsKeptTextAndDoomedWords() {
        var plan = DeleteSwipePlan(before: "I love the brown fox")
        XCTAssertTrue(plan.setWords(2))
        // Option-Delete: the space stays with the word before it, so the cursor is ready for the next word.
        XCTAssertEqual(plan.doomed, "brown fox")
        XCTAssertEqual(plan.kept, "I love the ")
        XCTAssertEqual(plan.preview, .deleteSwipe(kept: "I love the ", doomed: "brown fox"))
        XCTAssertFalse(plan.setWords(2))
        plan.setWords(99) // clamped to the words there are
        XCTAssertEqual(plan.words, 5)
        XCTAssertEqual(plan.kept, "")
    }

    // MARK: Delete-swipe: the whole flow

    func testSlideFromDeletePutsBackTheFirstCharacterPreviewsAndDeletesOnLift() {
        place("I love the brown fox")
        vm.beginDeletePress() // touch-down deletes "x" at once, like Apple's
        XCTAssertEqual(host.string, "I love the brown fo")
        XCTAssertTrue(vm.keys.deleteSwipeShouldBegin())
        XCTAssertEqual(host.string, "I love the brown fox", "the slide takes over: the character comes back")
        vm.keys.deleteSwipeMoved(words: 2)
        XCTAssertEqual(vm.keysBarContent, .deleteSwipe(kept: "I love the ", doomed: "brown fox"))
        XCTAssertEqual(host.string, "I love the brown fox", "nothing is deleted before the lift")
        vm.keys.deleteSwipeMoved(words: 1) // slid back: one word less
        XCTAssertEqual(vm.keysBarContent, .deleteSwipe(kept: "I love the brown ", doomed: "fox"))
        vm.keys.deleteSwipeMoved(words: 2)
        vm.keys.deleteSwipeEnded(commit: true)
        XCTAssertEqual(host.string, "I love the ")
        guard case .notice(_, let action)? = vm.keysBarContent else { return XCTFail("Restore chip expected") }
        XCTAssertEqual(action, "Restore")
        vm.keys.performBarAction()
        XCTAssertEqual(host.string, "I love the brown fox")
        XCTAssertNil(vm.keysBarContent)
    }

    func testSlidingBackToTheStartDeletesNothing() {
        place("hello world")
        vm.beginDeletePress()
        XCTAssertTrue(vm.keys.deleteSwipeShouldBegin())
        vm.keys.deleteSwipeMoved(words: 1)
        vm.keys.deleteSwipeMoved(words: 0)
        vm.keys.deleteSwipeEnded(commit: true)
        XCTAssertEqual(host.string, "hello world")
        XCTAssertNil(vm.keysBarContent)
    }

    func testCancelledSlideDeletesNothing() {
        place("hello world")
        vm.beginDeletePress()
        XCTAssertTrue(vm.keys.deleteSwipeShouldBegin())
        vm.keys.deleteSwipeMoved(words: 2)
        vm.keys.deleteSwipeEnded(commit: false)
        XCTAssertEqual(host.string, "hello world")
    }

    func testTypingAfterADeleteSwipeRetiresRestore() {
        place("one two three")
        vm.beginDeletePress()
        XCTAssertTrue(vm.keys.deleteSwipeShouldBegin())
        vm.keys.deleteSwipeMoved(words: 1)
        vm.keys.deleteSwipeEnded(commit: true)
        XCTAssertEqual(host.string, "one two ")
        vm.handleCharacterTap("s")
        XCTAssertNil(vm.keysBarContent, "any input retires the Restore chip")
    }

    func testRestoreIsSkippedWhenTheTextMovedOn() {
        place("one two three")
        vm.beginDeletePress()
        XCTAssertTrue(vm.keys.deleteSwipeShouldBegin())
        vm.keys.deleteSwipeMoved(words: 1)
        vm.keys.deleteSwipeEnded(commit: true)
        host.text = Array("something else"); host.cursor = host.text.count // edited elsewhere
        vm.keys.performBarAction()
        XCTAssertEqual(host.string, "something else")
    }

    func testSlideCannotTakeOverWithoutADeletePress() {
        place("hello world")
        XCTAssertFalse(vm.keys.deleteSwipeShouldBegin(), "no press in progress: hold-to-repeat owns delete")
    }

    func testSlideIsOffInPasswordFieldsAndWhenTheSettingIsOff() {
        place("secret words")
        var traits = FieldTraits()
        traits.isSecureTextEntry = true
        vm.refreshState(hasFullAccess: true, needsInputModeSwitchKey: false, traits: traits)
        vm.beginDeletePress()
        XCTAssertFalse(vm.keys.deleteSwipeShouldBegin())
        XCTAssertFalse(vm.keys.gridConfiguration(emojiSearch: false).deleteSwipeEnabled)
        vm.endDeletePress()

        AppGroupConfig.deleteSwipeEnabled = false
        place("plain words")
        XCTAssertFalse(vm.keys.gridConfiguration(emojiSearch: false).deleteSwipeEnabled)
        AppGroupConfig.deleteSwipeEnabled = true
        place("plain words")
        XCTAssertTrue(vm.keys.gridConfiguration(emojiSearch: false).deleteSwipeEnabled)
        XCTAssertFalse(vm.keys.gridConfiguration(emojiSearch: true).deleteSwipeEnabled, "emoji search types into its own field")
    }

    // MARK: Slide to Type (the setting)

    func testSlideToTypeIsOnByDefaultAndRoundTrips() {
        let key = "keyboard.slideToTypeEnabled"
        AppGroupConfig.defaults.removeObject(forKey: key)
        XCTAssertTrue(AppGroupConfig.slideToTypeEnabled, "on until the user turns it off")
        AppGroupConfig.slideToTypeEnabled = false
        XCTAssertFalse(AppGroupConfig.slideToTypeEnabled)
        XCTAssertEqual(AppGroupConfig.defaults.object(forKey: key) as? Bool, false)
        AppGroupConfig.slideToTypeEnabled = true
        XCTAssertTrue(AppGroupConfig.slideToTypeEnabled)
    }

    func testSlideToTypeIsReadWhenTheKeyboardAppearsAndNeverOnInPasswordFields() {
        place("")
        XCTAssertTrue(vm.keys.swipeTypingEnabled)

        AppGroupConfig.slideToTypeEnabled = false
        place("")
        XCTAssertFalse(vm.keys.swipeTypingEnabled)

        AppGroupConfig.slideToTypeEnabled = true
        place("")
        XCTAssertTrue(vm.keys.swipeTypingEnabled)
        var traits = FieldTraits()
        traits.isSecureTextEntry = true
        vm.refreshState(hasFullAccess: true, needsInputModeSwitchKey: false, traits: traits)
        XCTAssertFalse(vm.keys.swipeTypingEnabled, "a password field wins over the setting")
    }

    /// The network's weights are only in memory while something can use them.
    func testTheSwipeNetworkIsLoadedOnlyWhereItIsUsed() {
        let languages = AppGroupConfig.keyboardLanguages
        defer {
            AppGroupConfig.keyboardLanguages = languages
            AppGroupConfig.slideToTypeEnabled = true
        }
        func isLoaded(_ enabled: [KeyboardLanguage], slideToType: Bool = true) -> Bool {
            AppGroupConfig.keyboardLanguages = KeyboardLanguageSettings(enabled: enabled)
            AppGroupConfig.slideToTypeEnabled = slideToType
            place("")
            vm.shareDictationState() // a test before this one may have left it on, and then nothing loads
            vm.keys.prepareSwipeNetwork()
            SwipeDecoder.queue.sync {}
            return SwipeNetwork.shared.loadState == .loaded
        }
        XCTAssertTrue(isLoaded([.english]))
        XCTAssertFalse(isLoaded([.english], slideToType: false), "gone once Slide to Type is off")
        XCTAssertTrue(isLoaded([.spanish, .portuguese]))
        XCTAssertFalse(isLoaded([.spanish, .french, .german]), "gone once no language uses it")
        XCTAssertTrue(isLoaded([.german, .english]))
    }

    /// Off, a slide is a tap that moved: the letter the finger came down on, never a swipe. On, the same slide is one.
    func testWithSlideToTypeOffASlideIsATap() throws {
        for on in [true, false] {
            let grid = NativeKeyboardGridView(frame: CGRect(x: 0, y: 0, width: 452, height: 220))
            grid.showNumberRow = false
            grid.page = .letters
            grid.swipeTypingEnabled = on
            grid.layoutIfNeeded()
            var typed = "", swipes = 0
            grid.onCharacterCommit = { text, _ in typed += text }
            grid.onTimedSwipeCompleted = { _, _, _, _ in swipes += 1 }

            // f to just past g: more than one key, so a swipe when the setting is on.
            let start = try XCTUnwrap(grid.letterKeyCenters["f"])
            let travel = grid.letterKeyWidth * 1.3
            let touch = SlideTouch(start, at: 50)
            grid.touchesBegan([touch], with: nil)
            for i in 1...10 {
                touch.move(to: CGPoint(x: start.x + travel * CGFloat(i) / 10, y: start.y), at: 50 + Double(i) * 0.015)
                grid.touchesMoved([touch], with: nil)
            }
            touch.fakePhase = .ended
            grid.touchesEnded([touch], with: nil)

            XCTAssertEqual(swipes, on ? 1 : 0)
            XCTAssertEqual(typed, on ? "" : "f")
        }
    }

    func testSlideToTypeLessonFollowsTheSetting() {
        XCTAssertTrue(LessonCatalog.available.contains { $0.id == "swipe" })
        AppGroupConfig.slideToTypeEnabled = false
        XCTAssertFalse(LessonCatalog.available.contains { $0.id == "swipe" })
    }

    private final class SlideTouch: UITouch {
        private var point: CGPoint
        private var time: TimeInterval
        var fakePhase: UITouch.Phase = .began
        init(_ point: CGPoint, at time: TimeInterval) { self.point = point; self.time = time; super.init() }
        func move(to point: CGPoint, at time: TimeInterval) { self.point = point; self.time = time; fakePhase = .moved }
        override var timestamp: TimeInterval { time }
        override var phase: UITouch.Phase { fakePhase }
        override var majorRadius: CGFloat { 20 }
        override func location(in view: UIView?) -> CGPoint { point }
    }

    func testPlainDeleteTapStillDeletesOneCharacter() {
        place("hello")
        vm.beginDeletePress()
        vm.endDeletePress()
        XCTAssertEqual(host.string, "hell")
    }

    func testDeleteSwipeAcrossEmoji() {
        place("party 🎉🎉 time")
        vm.beginDeletePress()
        XCTAssertTrue(vm.keys.deleteSwipeShouldBegin())
        vm.keys.deleteSwipeMoved(words: 2)
        vm.keys.deleteSwipeEnded(commit: true)
        XCTAssertEqual(host.string, "party ")
        vm.keys.performBarAction()
        XCTAssertEqual(host.string, "party 🎉🎉 time")
    }

    // MARK: Editing panel: the model

    func testWordJumpsAreOptionArrows() {
        let text = Array("Hello, big world")
        XCTAssertEqual(EditingTextModel.previousWordStart(in: text, from: 16), 11)
        XCTAssertEqual(EditingTextModel.previousWordStart(in: text, from: 11), 7)
        XCTAssertEqual(EditingTextModel.previousWordStart(in: text, from: 7), 0)
        XCTAssertEqual(EditingTextModel.nextWordEnd(in: text, from: 0), 5)
        XCTAssertEqual(EditingTextModel.nextWordEnd(in: text, from: 5), 10)
    }

    func testMovesSendUTF16OffsetsOverEmoji() {
        var model = EditingTextModel(before: "a👍🏽b", after: "")
        XCTAssertEqual(model.move(.left, wrapColumns: nil), -1) // over "b"
        XCTAssertEqual(model.move(.left, wrapColumns: nil), -4) // over the thumbs-up with a skin tone
        XCTAssertEqual(model.cursor, 1)
        XCTAssertEqual(model.move(.lineEnd, wrapColumns: nil), 5)
        XCTAssertEqual(model.move(.lineStart, wrapColumns: nil), -6)
    }

    func testLineStartAndEndFollowHardLines() {
        var model = EditingTextModel(before: "first line\nsecond", after: " line\nthird")
        XCTAssertEqual(model.move(.lineStart, wrapColumns: nil), -6)
        XCTAssertEqual(model.before, "first line\n")
        _ = model.move(.lineEnd, wrapColumns: nil)
        XCTAssertEqual(model.after, "\nthird")
        _ = model.move(.down, wrapColumns: nil)
        XCTAssertEqual(model.before, "first line\nsecond line\nthird")
        _ = model.move(.up, wrapColumns: nil)
        XCTAssertEqual(model.before, "first line\nsecond line", "the column sticks, clamped to the line")
    }

    func testSelectionExtendsAndDeletes() {
        var model = EditingTextModel(before: "keep this", after: " text")
        model.beginSelection()
        _ = model.move(.wordLeft, wrapColumns: nil)
        XCTAssertEqual(model.selectedText, "this")
        let deletion = model.selectionDeletion()
        XCTAssertEqual(deletion?.offset, 4)
        XCTAssertEqual(deletion?.count, 4)
        model.didDeleteSelection()
        XCTAssertEqual(model.before, "keep ")
        XCTAssertFalse(model.isSelecting)
    }

    func testReconcileMergesWhatTheHostShowsAndResetsWhenItDisagrees() {
        var model = EditingTextModel(before: "world", after: "")
        model.beginSelection()
        XCTAssertTrue(model.reconcile(hostBefore: "hello world", hostAfter: "!", settled: false))
        XCTAssertEqual(model.before, "hello world")
        XCTAssertEqual(model.after, "!")
        XCTAssertEqual(model.selectionRange, 11..<11, "the anchor moved with the text that came in front")
        XCTAssertFalse(model.reconcile(hostBefore: "other", hostAfter: "", settled: false))
        XCTAssertEqual(model.before, "hello world", "a host that is behind is not believed yet")
        XCTAssertFalse(model.reconcile(hostBefore: "other", hostAfter: "", settled: true))
        XCTAssertEqual(model.before, "other")
    }

    // MARK: Editing panel: with the view model

    func testPanelArrowsMoveTheHostCursor() {
        place("one two three", cursor: 13)
        vm.keys.openEditingPanel()
        XCTAssertNotNil(vm.keys.gridConfiguration(emojiSearch: false).editingPanel)
        vm.keys.performEditingAction(.wordLeft)
        XCTAssertEqual(host.cursor, 8)
        vm.keys.performEditingAction(.left)
        XCTAssertEqual(host.cursor, 7)
        vm.keys.performEditingAction(.lineStart)
        XCTAssertEqual(host.cursor, 0)
        vm.keys.performEditingAction(.lineEnd)
        XCTAssertEqual(host.cursor, 13)
        vm.keys.performEditingAction(.close)
        XCTAssertNil(vm.keys.gridConfiguration(emojiSearch: false).editingPanel)
    }

    func testPanelSelectCopyCutPaste() {
        place("copy this word")
        vm.keys.openEditingPanel()
        vm.keys.performEditingAction(.select)
        vm.keys.performEditingAction(.wordLeft)
        XCTAssertEqual(vm.keysBarContent, .selection(leading: "copy this ", selected: "word", trailing: ""))
        XCTAssertEqual(vm.keys.gridConfiguration(emojiSearch: false).editingPanel?.canCopy, true)
        vm.keys.performEditingAction(.copy)
        XCTAssertEqual(pasteboard, "word")
        vm.keys.performEditingAction(.cut)
        XCTAssertEqual(host.string, "copy this ")
        vm.keys.performEditingAction(.paste)
        vm.keys.performEditingAction(.paste)
        XCTAssertEqual(host.string, "copy this wordword")
    }

    func testPanelCopyAndCutGoIntoTheClipboardPanel() async {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("clips-\(UUID().uuidString).json")
        let wasOn = AppGroupConfig.clipboardHistoryEnabled
        AppGroupConfig.defaults.set(true, forKey: "bar.clipboardHistory")
        defer {
            AppGroupConfig.defaults.set(wasOn, forKey: "bar.clipboardHistory")
            AppGroupConfig.deleteClips(at: url)
        }
        vm.barTools.clipFiles = ClipFiles { ClipboardHistoryStore(url: url) }
        // A field that says what it is: in one that doesn't, copies aren't kept.
        host.text = Array("copy this word")
        host.cursor = host.text.count
        vm.refreshState(hasFullAccess: true, needsInputModeSwitchKey: false, traits: FieldTraits(textContentType: .name))
        XCTAssertFalse(vm.fieldTraits.isBlank)
        vm.keys.openEditingPanel()
        for (action, expected) in [(EditingAction.copy, "word"), (.cut, "this ")] {
            if action == .cut { vm.keys.performEditingAction(.select) } // ends the first selection
            vm.keys.performEditingAction(.select)
            vm.keys.performEditingAction(.wordLeft)
            vm.keys.performEditingAction(action)
            XCTAssertEqual(pasteboard, expected)
            let saved = await vm.barTools.clipFiles.run { $0.items.map(\.text) }
            XCTAssertTrue(saved.contains(expected), "\(action): \(saved)")
        }
    }

    func testPanelDeleteRemovesTheSelectionOrOneCharacter() {
        place("abc def")
        vm.keys.openEditingPanel()
        vm.keys.performEditingAction(.delete)
        XCTAssertEqual(host.string, "abc de")
        vm.keys.performEditingAction(.select)
        vm.keys.performEditingAction(.wordLeft)
        vm.keys.performEditingAction(.delete)
        XCTAssertEqual(host.string, "abc ")
    }

    func testCopyIsOffWithoutFullAccess() {
        place("text")
        vm.refreshState(hasFullAccess: false, needsInputModeSwitchKey: false, traits: FieldTraits())
        vm.hasFullAccess = false
        vm.keys.openEditingPanel()
        vm.keys.performEditingAction(.select)
        vm.keys.performEditingAction(.wordLeft)
        let state = vm.keys.gridConfiguration(emojiSearch: false).editingPanel
        XCTAssertEqual(state?.canCopy, false)
        XCTAssertEqual(state?.canPaste, false)
    }

    // MARK: Whole-document walks

    private func walker(_ host: FakeTextHost) -> HostTextWalker {
        HostTextWalker(before: { host.before }, after: { host.after }, adjust: { host.adjust($0) },
                       deleteBackward: { n in for _ in 0..<n { host.deleteBackward() } }, pause: {})
    }

    func testWalkerReadsAWholeDocumentShownOneParagraphAtATime() async {
        let doc = "First para.\nSecond 👋 para.\n\nFourth."
        let host = FakeTextHost(doc, cursor: 14, limitsToParagraph: true)
        let text = await walker(host).readAll()
        XCTAssertEqual(text, doc)
        XCTAssertEqual(host.cursor, 0)
    }

    func testWalkerDeletesTheWholeDocument() async {
        let doc = "One.\nTwo.\nThree."
        let host = FakeTextHost(doc, cursor: 2, limitsToParagraph: true)
        let deleted = await walker(host).deleteAll()
        XCTAssertEqual(deleted, doc)
        XCTAssertEqual(host.string, "")
    }

    func testClearAllHasUndo() async throws {
        place("Line one\nLine two", cursor: 3, paragraphs: true)
        vm.keys.openEditingPanel()
        vm.keys.performEditingAction(.clearAll)
        for _ in 0..<100 where !host.string.isEmpty { try await Task.sleep(nanoseconds: 50_000_000) }
        XCTAssertEqual(host.string, "")
        for _ in 0..<40 {
            if case .notice(_, "Undo")? = vm.keysBarContent { break }
            try await Task.sleep(nanoseconds: 50_000_000)
        }
        guard case .notice(_, let action)? = vm.keysBarContent else { return XCTFail("Undo expected") }
        XCTAssertEqual(action, "Undo")
        vm.keys.performBarAction()
        XCTAssertEqual(host.string, "Line one\nLine two")
    }

    /// Its panel closed midway: what is gone can come back.
    func testAClearAllThatWasStoppedHasUndo() async throws {
        let text = (1...40).map { "Line \($0)" }.joined(separator: "\n")
        place(text, paragraphs: true)
        vm.keys.openEditingPanel()
        vm.keys.performEditingAction(.clearAll)
        for _ in 0..<200 where host.string.count > text.count - 20 { try await Task.sleep(nanoseconds: 20_000_000) }
        vm.keys.closeEditingPanel(notify: true)
        try await Task.sleep(nanoseconds: 200_000_000)
        let left = host.string
        XCTAssertFalse(left.isEmpty)
        XCTAssertLessThan(left.count, text.count)
        XCTAssertEqual(vm.keysBarContent, .notice(message: "Cleared some text", actionTitle: "Undo"))
        vm.keys.performBarAction()
        XCTAssertEqual(host.string, text)
        XCTAssertNil(vm.keys.editing, "the panel stays closed")
    }

    /// The notice stays 8 s. Tapped with the cursor in another field, or elsewhere in the text, it must not put the text there.
    func testUndoOfAClearAllOnlyWhereItWas() async throws {
        let text = (1...20).map { "Line \($0)" }.joined(separator: "\n")
        for stopped in [true, false] {
            for (name, puts, change) in [
                ("as it was", true, { _ in }),
                ("another field", false, { $0 = UUID() }),
            ] as [(String, Bool, (inout UUID) -> Void)] {
                var document = UUID()
                vm.voice.documentIdentifier = { document }
                try await clear(text, stops: stopped)
                let cleared = document
                change(&document)
                let left = host.string
                vm.keys.performBarAction()
                XCTAssertEqual(host.string, puts ? text : left, "\(name), stopped: \(stopped)")
                if !puts {
                    // Not lost: back in the field, Undo still works.
                    guard case .notice(_, "Undo")? = vm.keysBarContent else { return XCTFail("the notice has gone") }
                    document = cleared
                    vm.keys.performBarAction()
                    XCTAssertEqual(host.string, text, "back, stopped: \(stopped)")
                }
                XCTAssertNil(vm.keysBarContent)
                vm.keys.closeEditingPanel(notify: false)
            }
            vm.voice.documentIdentifier = { nil }
            try await clear(text, stops: stopped)
            if stopped { host.cursor -= 3 } else { place("New text") }
            let left = host.string
            vm.keys.performBarAction()
            XCTAssertEqual(host.string, left, "elsewhere, stopped: \(stopped)")
            vm.keys.closeEditingPanel(notify: false)
        }
    }

    /// Clear All, to the end or stopped midway.
    private func clear(_ text: String, stops: Bool) async throws {
        place(text, paragraphs: true)
        vm.keys.openEditingPanel()
        vm.keys.performEditingAction(.clearAll)
        for _ in 0..<400 where host.string.count > (stops ? text.count - 20 : 0) { try await Task.sleep(nanoseconds: 10_000_000) }
        if stops { vm.keys.closeEditingPanel(notify: true) }
        for _ in 0..<100 {
            if case .notice(_, "Undo")? = vm.keysBarContent { return }
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        XCTFail("no Undo")
    }

    /// With the keyboard gone nobody could tap it, and in another field it would put the text into that one.
    func testAStoppedClearAllOffersNoUndoElsewhere() async throws {
        for isHidden in [true, false] {
            vm.canReadHost = { true }
            var document = UUID()
            vm.voice.documentIdentifier = { document }
            place((1...40).map { "Line \($0)" }.joined(separator: "\n"), paragraphs: true)
            let count = host.string.count
            vm.keys.openEditingPanel()
            vm.keys.performEditingAction(.clearAll)
            for _ in 0..<200 where host.string.count == count { try await Task.sleep(nanoseconds: 20_000_000) }
            XCTAssertLessThan(host.string.count, count)
            if isHidden { vm.canReadHost = { false } } else { document = UUID() }
            vm.keys.closeEditingPanel(notify: false)
            try await Task.sleep(nanoseconds: 200_000_000)
            if case .notice(_, "Undo")? = vm.keysBarContent { XCTFail("hidden: \(isHidden)") }
        }
    }

    /// The field may only be used on the main thread.
    func testTheWalkerStaysOnTheMainThread() async {
        let host = FakeTextHost("One.\nTwo.\nThree.", cursor: 2, limitsToParagraph: true)
        var isElsewhere = false
        func look() { if !Thread.isMainThread { isElsewhere = true } }
        let walker = HostTextWalker(before: { look(); return host.before }, after: { look(); return host.after },
                                    adjust: { look(); host.adjust($0) },
                                    deleteBackward: { n in look(); for _ in 0..<n { host.deleteBackward() } },
                                    pause: { try? await Task.sleep(nanoseconds: 1_000_000) })
        _ = await walker.readAll()
        _ = await walker.deleteAll()
        XCTAssertEqual(host.string, "")
        XCTAssertFalse(isElsewhere)
    }

    func testSelectAllSelectsTheWholeDocument() async throws {
        place("Alpha\nBeta", cursor: 2, paragraphs: true)
        vm.keys.openEditingPanel()
        vm.keys.performEditingAction(.selectAll)
        for _ in 0..<100 {
            if case .selection? = vm.keysBarContent { break }
            try await Task.sleep(nanoseconds: 50_000_000)
        }
        XCTAssertEqual(vm.keysBarContent, .selection(leading: "", selected: "Alpha ⏎ Beta", trailing: ""))
        XCTAssertEqual(host.cursor, host.text.count)
        vm.keys.performEditingAction(.copy)
        XCTAssertEqual(pasteboard, "Alpha\nBeta")
    }

    // MARK: Emoji shortcodes

    func testShortcodeTokenRules() {
        XCTAssertEqual(EmojiShortcode.token(before: "I want :pizza")?.text, ":pizza")
        XCTAssertEqual(EmojiShortcode.token(before: ":pi")?.name, "pi")
        XCTAssertNil(EmojiShortcode.token(before: ":p"), "one letter is just a colon")
        XCTAssertNil(EmojiShortcode.token(before: "abc:pizza"), "a colon inside a word")
        XCTAssertNil(EmojiShortcode.token(before: "time 10:30"))
        XCTAssertNil(EmojiShortcode.token(before: "smile :-D"))
        XCTAssertNil(EmojiShortcode.token(before: "pizza"))
        XCTAssertEqual(EmojiShortcode.token(before: "ok :sweat_smile")?.lookupName, "sweat smile")
    }

    func testShortcodeFindsPizzaAndChipsReplaceTheToken() throws {
        let catalog = try XCTUnwrap(EmojiCatalog.shared())
        let token = try XCTUnwrap(EmojiShortcode.token(before: "lunch :pizza"))
        let emoji = EmojiShortcode.emoji(for: token, in: catalog)
        XCTAssertEqual(emoji.first, "🍕")
        let chips = EmojiShortcode.chips(for: token, emoji: emoji)
        XCTAssertEqual(chips.first?.kind, .chip(.insert("🍕", replacing: 6, trailingSpace: true)))
    }

    func testTypingAShortcodeShowsEmojiAndTappingReplacesIt() throws {
        _ = try XCTUnwrap(EmojiCatalog.shared())
        AppGroupConfig.emojiShortcodesEnabled = true
        place("lunch ")
        for ch in ":pizza" { vm.handleCharacterTap(String(ch)) }
        vm.refreshSuggestionsImmediate()
        let chip = try XCTUnwrap(vm.suggestions.first { $0.text == "🍕" }, "\(vm.suggestions.map(\.text))")
        vm.applySuggestion(chip)
        XCTAssertEqual(host.string, "lunch 🍕 ")
    }

    // MARK: Symbols on letters

    func testLetterSymbolsComeFirstOnTouchAndHold() {
        let a = KeyboardLayoutData.alternates(for: "a", isUppercased: false, includeTopRowNumbers: false, includeLetterSymbols: true)
        XCTAssertEqual(a.first, "@")
        XCTAssertTrue(a.contains("à"))
        let d = KeyboardLayoutData.alternates(for: "d", isUppercased: true, includeTopRowNumbers: false, includeLetterSymbols: true)
        XCTAssertEqual(d, ["$", "D"])
        let plain = KeyboardLayoutData.alternates(for: "d", isUppercased: false, includeTopRowNumbers: false)
        XCTAssertEqual(plain, [])
        XCTAssertNil(KeyboardLayoutData.letterSymbolMap["q"], "the top row keeps its digits")
    }

    func testGridDrawsSymbolHintsOnlyWhenOn() {
        let grid = NativeKeyboardGridView(frame: CGRect(x: 0, y: 0, width: 402, height: 230))
        grid.layoutIfNeeded()
        grid.keysConfig.showSymbolHints = true
        XCTAssertEqual(grid.keyKind(at: CGPoint(x: 30, y: 120)).flatMap { $0.letter }, "a")
    }

    // MARK: One-handed

    func testOneHandedNarrowsTheKeysAndLeavesARail() throws {
        let grid = NativeKeyboardGridView(frame: CGRect(x: 0, y: 0, width: 402, height: 230))
        grid.layoutIfNeeded()
        let fullDelete = try XCTUnwrap(grid.renderedKeyFrames.first { if case .delete = $0.kind { return true }; return false })
        grid.keysConfig.oneHandedSide = .right
        let rail = KeyboardLayoutMetrics.oneHandedRailWidth(forKeyboardWidth: 402)
        let frames = grid.renderedKeyFrames.map(\.visualFrame)
        XCTAssertGreaterThanOrEqual(frames.map(\.minX).min() ?? 0, rail)
        XCTAssertEqual(frames.map(\.maxX).max() ?? 0, fullDelete.visualFrame.maxX, accuracy: 0.5)
        XCTAssertNotNil(grid.oneHandedRail)
        XCTAssertEqual(grid.oneHandedRail?.frame.width ?? 0, rail, accuracy: 0.5)
        // Same rows: the key height doesn't change.
        XCTAssertEqual(grid.renderedKeyFrames.first?.visualFrame.height ?? 0,
                       NativeKeyboardGridView.init(frame: .zero).metrics.keyHeight, accuracy: 0.5)

        grid.keysConfig.oneHandedSide = .left
        let left = grid.renderedKeyFrames.map(\.visualFrame)
        XCTAssertLessThanOrEqual(left.map(\.maxX).max() ?? 0, 402 - rail + 0.5)
        // Taps in the rail never reach a key.
        XCTAssertEqual(grid.hitTest(CGPoint(x: 402 - rail / 2, y: 150), with: nil), grid.oneHandedRail)

        grid.keysConfig.oneHandedSide = .off
        XCTAssertNil(grid.oneHandedRail)
    }

    func testOneHandedKeepsTheUsersBottomRowAndKeyHeight() throws {
        let grid = NativeKeyboardGridView(frame: CGRect(x: 0, y: 0, width: 402, height: 260))
        var layout = BottomRowLayout.seeded(showEmojiKey: true, needsGlobe: false)
        layout.heightPreset = .extraLarge
        grid.bottomRowLayout = layout
        grid.layoutIfNeeded()
        let height = try XCTUnwrap(grid.renderedKeyFrames.first?.visualFrame.height)
        grid.keysConfig.oneHandedSide = .right
        XCTAssertEqual(grid.renderedKeyFrames.first?.visualFrame.height ?? 0, height, accuracy: 0.5)
        XCTAssertTrue(grid.renderedKeyFrames.contains { if case .emoji = $0.kind { return true }; return false })
    }

    func testOneHandedIsNotUsedOnTheUnfoldedKeyboard() {
        let grid = NativeKeyboardGridView(frame: CGRect(x: 0, y: 0, width: 800, height: 220))
        grid.layoutIfNeeded()
        grid.keysConfig.oneHandedSide = .right
        XCTAssertNil(grid.oneHandedRail)
        XCTAssertEqual(grid.oneHandedSideInUse, .off)
    }

    func testOneHandedMenuEntryAndRail() {
        place("")
        XCTAssertTrue(vm.keysMoreMenuEntries().contains { $0.id == "keys.oneHanded" })
        vm.keys.toggleOneHanded()
        XCTAssertEqual(AppGroupConfig.oneHandedSide, .right)
        XCTAssertEqual(vm.keys.gridConfiguration(emojiSearch: false).oneHandedSide, .right)
        vm.keys.oneHandedSwapSide()
        XCTAssertEqual(vm.keys.oneHandedSide, .left)
        vm.keys.oneHandedFullWidth()
        XCTAssertEqual(vm.keys.oneHandedSide, .off)
    }

    // MARK: Incognito

    func testIncognitoIsOneFlagAndStopsLearning() {
        place("")
        XCTAssertFalse(vm.isIncognito)
        vm.keys.toggleIncognito()
        XCTAssertTrue(vm.isIncognito)
        XCTAssertTrue(AppGroupConfig.isIncognitoActive)
        let config = vm.keys.gridConfiguration(emojiSearch: false)
        XCTAssertTrue(config.showsIncognito)
        XCTAssertFalse(config.learnsTouches)
        // Holding a suggestion doesn't add it to the dictionary.
        vm.addSuggestionToDictionary(TextSuggestion(text: "zqxjv", kind: .prediction))
        XCTAssertFalse(AppGroupConfig.learnedWords.contains("zqxjv"))
        vm.keys.toggleIncognito()
        XCTAssertFalse(AppGroupConfig.isIncognitoActive)
    }

    func testIncognitoEndsAfterTheKeyboardWasAwayForAWhile() {
        let start = Date()
        AppGroupConfig.setIncognito(true, at: start)
        AppGroupConfig.noteIncognitoSeen(at: start)
        XCTAssertTrue(AppGroupConfig.refreshIncognitoOnAppear(now: start.addingTimeInterval(60)))
        AppGroupConfig.resetIncognitoProcessStateForTesting()
        AppGroupConfig.setIncognito(true, at: start)
        XCTAssertFalse(AppGroupConfig.refreshIncognitoOnAppear(now: start.addingTimeInterval(AppGroupConfig.incognitoIdleLimit + 5)))
        XCTAssertFalse(AppGroupConfig.isIncognitoActive)
    }

    /// What the app goes by: it never sees the keyboard appear, so a switch left on days ago must not count.
    func testTheAppSeesIncognitoOnlyWhileTheKeyboardIsAround() {
        let limit = AppGroupConfig.incognitoIdleLimit
        let start = Date()
        XCTAssertFalse(AppGroupConfig.isIncognitoStillOn(now: start))
        AppGroupConfig.setIncognito(true, at: start)
        XCTAssertTrue(AppGroupConfig.isIncognitoStillOn(now: start.addingTimeInterval(limit - 5)))
        XCTAssertFalse(AppGroupConfig.isIncognitoStillOn(now: start.addingTimeInterval(limit + 5)))
        XCTAssertTrue(AppGroupConfig.isIncognitoActive, "only the keyboard turns it off")
        // A keyboard that stays up says so, and coming back counts too.
        AppGroupConfig.noteIncognitoStillUp(at: start.addingTimeInterval(limit - 5))
        XCTAssertTrue(AppGroupConfig.isIncognitoStillOn(now: start.addingTimeInterval(limit + 5)))
        XCTAssertTrue(AppGroupConfig.refreshIncognitoOnAppear(now: start.addingTimeInterval(limit + 5)))
        XCTAssertTrue(AppGroupConfig.isIncognitoStillOn(now: start.addingTimeInterval(2 * limit)))
        // Frozen for longer than the limit: the next appearance ends it.
        AppGroupConfig.noteIncognitoStillUp(at: start.addingTimeInterval(4 * limit))
        XCTAssertFalse(AppGroupConfig.refreshIncognitoOnAppear(now: start.addingTimeInterval(4 * limit)))
    }

    func testIncognitoKeepsEmojiRecentsUnchanged() {
        let defaults = UserDefaults(suiteName: "keys.incognito.emoji")!
        defaults.removePersistentDomain(forName: "keys.incognito.emoji")
        let store = EmojiStore(defaults: defaults)
        AppGroupConfig.setIncognito(true)
        store.recordUse("🍕")
        XCTAssertFalse(store.hasUserRecents)
        AppGroupConfig.setIncognito(false)
        store.recordUse("🍕")
        XCTAssertTrue(store.hasUserRecents)
    }

    func testMenuEntries() {
        place("")
        let ids = vm.keysMoreMenuEntries().map(\.id)
        XCTAssertEqual(ids, ["keys.editing", "keys.oneHanded", "keys.incognito"])
        vm.keysMoreMenuEntries().first { $0.id == "keys.editing" }?.perform()
        XCTAssertTrue(vm.keys.isEditingPanelShown)
        XCTAssertTrue(vm.keysMoreMenuEntries().first { $0.id == "keys.editing" }?.isOn ?? false)
    }
}
