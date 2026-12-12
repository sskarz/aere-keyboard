import XCTest

/// The suggestion-bar features after Hex: two-thumb selection, dictation trays, Translate What I Say, and
/// hold-a-suggestion to add it to the dictionary.
@MainActor
final class KeyboardBarFeaturesTests: XCTestCase {
    /// A text field with a cursor (the keyboard sees text before / after it, like `UITextDocumentProxy`).
    private var text = ""
    private var cursor = 0
    private var pasteboard: String?
    private var vm: KeyboardViewModel!

    private var before: String { String(text.prefix(cursor)) }
    private var after: String { String(text.dropFirst(cursor)) }

    override func setUp() async throws {
        try await super.setUp()
        text = ""
        cursor = 0
        pasteboard = nil
        vm = KeyboardViewModel()
        vm.insertTextHandler = { [unowned self] s in
            self.text = self.before + s + self.after
            self.cursor += s.count
        }
        vm.deleteBackwardHandler = { [unowned self] in
            guard self.cursor > 0 else { return }
            self.text = String(self.before.dropLast()) + self.after
            self.cursor -= 1
        }
        vm.adjustTextPositionHandler = { [unowned self] offset in
            self.cursor = min(max(0, self.cursor + offset), self.text.count)
        }
        vm.documentContextBeforeInputProvider = { [unowned self] in self.before }
        vm.documentContextAfterInputProvider = { [unowned self] in self.after }
        vm.hasTextProvider = { [unowned self] in !self.text.isEmpty }
        vm.copyToPasteboardHandler = { [unowned self] in self.pasteboard = $0 }
        vm.postProcessorProvider = { nil }
        vm.hasFullAccess = true
    }

    private func place(_ s: String, cursorAt index: Int) {
        text = s
        cursor = index
    }

    /// Hold space, touch with the other thumb, slide `steps`, lift.
    private func select(_ steps: Int) {
        vm.beginTrackpadMode()
        vm.beginTextSelection()
        vm.moveCursor(by: steps)
        vm.endTrackpadMode()
    }

    // MARK: Selection

    func testSelectionModelTracksTheSelectedText() {
        var selection = TextSelection(before: "hello big ", after: "world today")
        selection.offset = -4
        XCTAssertEqual(selection.selectedText, "big ")
        XCTAssertEqual(selection.surrounding().leading, "hello ")
        XCTAssertEqual(selection.surrounding().trailing, "world today")
        selection.offset = 5
        XCTAssertEqual(selection.selectedText, "world")
        XCTAssertEqual(selection.surrounding().trailing, " today")
    }

    func testSelectingRightwardsThenDelete() {
        place("hello world today", cursorAt: 6)
        select(5)
        XCTAssertEqual(vm.textSelection?.phase, .actions)
        XCTAssertEqual(vm.textSelection?.selectedText, "world")
        XCTAssertEqual(cursor, 11, "the cursor follows the moving end")
        vm.performTextSelectionAction(.delete)
        XCTAssertEqual(text, "hello  today")
        XCTAssertEqual(cursor, 6)
        XCTAssertNil(vm.textSelection)
    }

    func testSelectingLeftwardsThenCut() {
        place("hello world today", cursorAt: 11)
        select(-5)
        XCTAssertEqual(vm.textSelection?.selectedText, "world")
        vm.performTextSelectionAction(.cut)
        XCTAssertEqual(pasteboard, "world")
        XCTAssertEqual(text, "hello  today")
        XCTAssertEqual(cursor, 6)
    }

    func testCopyLeavesTheText() {
        place("one two three", cursorAt: 4)
        select(3)
        vm.performTextSelectionAction(.copy)
        XCTAssertEqual(pasteboard, "two")
        XCTAssertEqual(text, "one two three")
    }

    func testSelectionStopsAtTheVisibleText() {
        place("ab cd", cursorAt: 3)
        select(10)
        XCTAssertEqual(vm.textSelection?.selectedText, "cd", "can't select past what the host showed")
        XCTAssertEqual(cursor, 5)
    }

    func testEmptySelectionAndCancel() {
        place("abc", cursorAt: 1)
        select(0)
        XCTAssertNil(vm.textSelection, "lifting without moving selects nothing")

        select(1)
        vm.performTextSelectionAction(.cancel)
        XCTAssertNil(vm.textSelection)
        XCTAssertEqual(text, "abc")
    }

    func testTypingEndsTheSelection() {
        place("abc def", cursorAt: 4)
        select(3)
        XCTAssertNotNil(vm.textSelection)
        vm.handleCharacterTap("x")
        XCTAssertNil(vm.textSelection)
    }

    func testCopyActionsNeedFullAccess() {
        XCTAssertEqual(vm.textSelectionActions, [.delete, .cut, .copy, .dictate, .edit, .cancel]) // voice: Edit by voice
        vm.hasFullAccess = false
        XCTAssertEqual(vm.textSelectionActions, [.delete, .cancel])
    }

    // MARK: Hold to add to the dictionary

    func testHoldingASuggestionAddsTheWordWithUndo() {
        let word = "zorbleflux"
        defer { AppGroupConfig.learnedWords = AppGroupConfig.learnedWords.filter { $0 != word } }
        vm.addSuggestionToDictionary(TextSuggestion(text: word, kind: .literal))
        XCTAssertTrue(AppGroupConfig.learnedWords.contains(word))
        XCTAssertEqual(vm.barNotice?.action, .undoAddWord(word))

        vm.performBarNoticeAction()
        XCTAssertNil(vm.barNotice)
        XCTAssertFalse(AppGroupConfig.learnedWords.contains(word), "Undo forgets it again")
    }

    func testNoticeGoesAwayOnInput() {
        vm.showBarNotice(BarNotice(message: "hi"))
        vm.handleCharacterTap("a")
        XCTAssertNil(vm.barNotice)
    }

    // MARK: Trays

    func testStyleTrayPagesAndSelects() {
        let saved = (AppGroupConfig.dictationCleanupEnabled, AppGroupConfig.dictationCleanupStyle)
        defer {
            AppGroupConfig.dictationCleanupEnabled = saved.0
            AppGroupConfig.dictationCleanupStyle = saved.1
        }
        vm.state = .recording
        vm.toggleDictationTray(.style)
        XCTAssertEqual(vm.dictationTray, .style)
        XCTAssertEqual(vm.trayItems.count, DictationCleanupStyle.allCases.count + 1, "As Said + every style")
        XCTAssertEqual(vm.trayPageCount, 2)
        XCTAssertEqual(vm.trayPageItems.first?.title, "As Said")

        vm.nextTrayPage()
        vm.selectTrayItem(atPageIndex: 0) // first style on page 2
        let expected = DictationStyleChoice.all[KeyboardView.trayItemsPerPage]
        XCTAssertEqual(vm.styleChoice, expected)
        XCTAssertEqual(DictationStyleChoice.current, expected, "saved as the app's setting")
        XCTAssertEqual(vm.dictationTray, .none, "picking closes the tray")

        vm.toggleDictationTray(.style)
        vm.selectTrayItem(atPageIndex: 0)
        XCTAssertEqual(vm.styleChoice, .asSaid)
        XCTAssertFalse(AppGroupConfig.dictationCleanupEnabled)
    }

    func testLanguageTrayAndTraysCloseWhenRecordingEnds() {
        let saved = (AppGroupConfig.dictationTranslateLanguages, AppGroupConfig.dictationTranslateTarget)
        defer {
            AppGroupConfig.dictationTranslateLanguages = saved.0
            AppGroupConfig.dictationTranslateTarget = saved.1
        }
        AppGroupConfig.dictationTranslateLanguages = ["es", "fr"]
        AppGroupConfig.dictationTranslateTarget = nil
        vm.reloadDictationTraySettings()
        vm.state = .recording
        vm.toggleDictationTray(.language)
        XCTAssertEqual(vm.trayItems.map(\.isSelected), [true, false, false])
        vm.selectTrayItem(atPageIndex: 2)
        XCTAssertEqual(vm.translateTarget, "fr")
        XCTAssertEqual(AppGroupConfig.dictationTranslateTarget, "fr")

        vm.toggleDictationTray(.language)
        vm.state = .idle
        XCTAssertEqual(vm.dictationTray, .none)
    }

    func testRemovingALanguageClearsItAsTarget() {
        let saved = (AppGroupConfig.dictationTranslateLanguages, AppGroupConfig.dictationTranslateTarget)
        defer {
            AppGroupConfig.dictationTranslateLanguages = saved.0
            AppGroupConfig.dictationTranslateTarget = saved.1
        }
        AppGroupConfig.dictationTranslateLanguages = ["es", "de"]
        AppGroupConfig.dictationTranslateTarget = "de"
        AppGroupConfig.dictationTranslateLanguages = ["es"]
        XCTAssertNil(AppGroupConfig.dictationTranslateTarget)
    }

    // MARK: Translate What I Say

    func testTranslationRunsAfterCleanupAndOffersUndo() async throws {
        let translator = TranslatingPostProcessor(inner: nil, target: "es")
        translator.translate = { text, target in
            XCTAssertEqual(target, "es")
            return text.lowercased() == "where is the station" ? "Dónde está la estación" : text
        }
        vm.postProcessorProvider = { translator }
        vm.finishDictation(with: "where is the station")
        XCTAssertEqual(vm.postProcessLabel, "Translating…")
        try await waitUntilIdle()
        XCTAssertEqual(text, "Dónde está la estación")
        XCTAssertEqual(vm.cleanupUndoTitle, "Undo Translation")
        XCTAssertNil(vm.barNotice)
        vm.undoCleanup()
        XCTAssertEqual(text, "Where is the station")
    }

    func testFailedTranslationInsertsAsSpokenWithANote() async throws {
        let translator = TranslatingPostProcessor(inner: nil, target: "de")
        translator.translate = { _, target in throw DictationTranslation.Failure.notInstalled(target) }
        vm.postProcessorProvider = { translator }
        vm.finishDictation(with: "see you soon")
        try await waitUntilIdle()
        XCTAssertEqual(text, "See you soon")
        XCTAssertEqual(vm.barNotice?.message, DictationTranslation.Failure.notInstalled("de").note)
    }

    func testAlreadyInTargetLanguageIsLeftAlone() {
        XCTAssertTrue(DictationTranslation.isAlready("This sentence is plainly written in English.", in: "en"))
        XCTAssertFalse(DictationTranslation.isAlready("This sentence is plainly written in English.", in: "es"))
        XCTAssertEqual(DictationTranslation.shortLabel("zh-Hans"), "ZH")
    }

    private func waitUntilIdle(timeout: TimeInterval = 2) async throws {
        let deadline = Date().addingTimeInterval(timeout)
        while vm.state != .idle && Date() < deadline {
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        XCTAssertEqual(vm.state, .idle)
    }
}
