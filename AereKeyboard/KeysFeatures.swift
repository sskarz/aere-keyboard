import UIKit

// Keyboard-side touches after Gboard (docs/research/capabilities/05 §2.6, §3.5, §4.7):
//   • slide left from delete to delete whole words, with a preview in the bar and a Restore chip (after Hex's
//     `DeleteWordSwipe`, MIT);
//   • a text-editing panel (arrows, word and line jumps, select, copy / cut / paste, select all, clear all);
//   • one-handed mode (the keys narrow towards one side);
//   • symbols on letters (a → @ …; the hints and long-press live in KeyboardLayoutData / the key grid);
//   • ":emoji" shortcodes in the suggestion bar (token rules after Hex's `EmojiShortcode`, MIT);
//   • a manual Incognito switch (`AppGroupConfig.isIncognitoActive`, read by every feature that learns or stores).
// Pure logic first (unit tested in KeysFeaturesTests), then `KeysController`, which the view model owns.

// MARK: - keys: ••• entries

/// One entry this agent adds to the keyboard's ••• menu. The menu itself belongs to the suggestion bar; it maps these
/// into its own items (`KeyboardViewModel.keysMoreMenuEntries()`).
struct KeysMoreMenuEntry {
    let id: String
    let title: String
    let systemImage: String
    let isOn: Bool
    let perform: () -> Void
}

// MARK: - Delete-swipe

/// Words as Option-Delete counts them: the spaces and punctuation before the cursor go with the word in front of them
/// ("Hello, world. " ends in "world. "). Ported from Hex (`DeleteWordSwipe.wordLength`, MIT).
enum DeleteWordSwipe {
    /// The first word goes once the finger is half a key left of where it went down, then one more per key width.
    static let activationFraction: CGFloat = 0.5
    /// Longest the preview and the delete reach (the host only shows the paragraph around the cursor anyway).
    static let maxWords = 40

    /// Characters at the end of `before` that make up its last word plus the spaces and punctuation after it; nil when
    /// nothing is before the cursor.
    static func wordLength(before: String) -> Int? {
        guard !before.isEmpty else { return nil }
        var count = 0
        var index = before.endIndex
        while index > before.startIndex, !isWordCharacter(before[before.index(before: index)]) {
            index = before.index(before: index)
            count += 1
        }
        while index > before.startIndex, isWordCharacter(before[before.index(before: index)]) {
            index = before.index(before: index)
            count += 1
        }
        return count
    }

    /// Letters, digits, emoji and the apostrophe inside "don't" belong to a word.
    static func isWordCharacter(_ character: Character) -> Bool {
        if character.isLetter || character.isNumber || character == "_" { return true }
        if character == "'" || character == "’" { return true }
        return character.unicodeScalars.first?.properties.isEmojiPresentation == true
            || (character.unicodeScalars.count > 1 && character.unicodeScalars.first?.properties.isEmoji == true)
    }

    /// The length of each successive word step back from the end of `before` (the first entry is the last word).
    static func stepLengths(before: String, maxSteps: Int = maxWords) -> [Int] {
        var lengths: [Int] = []
        var rest = Substring(before)
        while lengths.count < maxSteps, let n = wordLength(before: String(rest)), n > 0 {
            lengths.append(n)
            rest = rest.dropLast(n)
        }
        return lengths
    }

    /// How many words a slide `travel` points to the left asks for, with key pitch `pitch`.
    static func wordCount(travel: CGFloat, pitch: CGFloat) -> Int {
        let step = max(1, pitch)
        let start = activationFraction * step
        guard travel >= start else { return 0 }
        return Int(((travel - start) / step).rounded(.down)) + 1
    }
}

/// One slide from the delete key: the text it may delete, and how much it would delete now.
struct DeleteSwipePlan: Equatable {
    let before: String
    let lengths: [Int]
    private(set) var words = 0

    init(before: String) {
        self.before = before
        self.lengths = DeleteWordSwipe.stepLengths(before: before)
    }

    /// Sets the requested word count (clamped to the words there are). Returns whether it changed.
    @discardableResult
    mutating func setWords(_ requested: Int) -> Bool {
        let clamped = min(max(0, requested), lengths.count)
        guard clamped != words else { return false }
        words = clamped
        return true
    }

    var doomedCount: Int { lengths.prefix(words).reduce(0, +) }
    var doomed: String { String(before.suffix(doomedCount)) }
    var kept: String { String(before.dropLast(doomedCount)) }

    /// What the bar shows: the end of the text that stays, and the words that will go.
    var preview: KeysBarContent {
        .deleteSwipe(kept: String(kept.suffix(24)).replacingOccurrences(of: "\n", with: " "),
                     doomed: doomed.replacingOccurrences(of: "\n", with: " ⏎ "))
    }
}

// MARK: - Emoji shortcodes

/// A ":name" right before the cursor, after whitespace or at the start of the field, so a colon inside a word
/// ("abc:pizza") or a chat emoticon (":-D", ":+1") is not one. Token rules ported from Hex (`EmojiShortcode`, MIT).
enum EmojiShortcode {
    static let minimumNameLength = 2

    struct Token: Equatable {
        /// The name after the colon, as typed.
        let name: String
        /// ":name", which a pick replaces.
        let text: String

        /// The name in the emoji index's words ("sweat_smile" → "sweat smile").
        var lookupName: String {
            name.lowercased().split { $0 == "_" || $0 == "+" || $0 == "-" }.joined(separator: " ")
        }
    }

    static func token(before text: String?) -> Token? {
        guard let text else { return nil }
        var index = text.endIndex
        var typed: [Character] = []
        while index > text.startIndex {
            let previous = text.index(before: index)
            let character = text[previous]
            guard isNameCharacter(character) else { break }
            typed.append(character)
            index = previous
        }
        guard index > text.startIndex else { return nil }
        let colonIndex = text.index(before: index)
        guard text[colonIndex] == ":" else { return nil }
        if colonIndex > text.startIndex, !text[text.index(before: colonIndex)].isWhitespace { return nil }
        let name = String(typed.reversed())
        guard let first = name.first, first.isASCII, first.isLetter || first.isNumber,
              name.filter({ $0.isLetter || $0.isNumber }).count >= minimumNameLength else { return nil }
        return Token(name: name, text: ":" + name)
    }

    private static func isNameCharacter(_ character: Character) -> Bool {
        guard character.isASCII else { return false }
        return character.isLetter || character.isNumber || character == "_" || character == "+" || character == "-"
    }

    /// Up to `limit` emoji the token names, best first (Aere's emoji search: label words, then keywords).
    static func emoji(for token: Token, in catalog: EmojiCatalog, limit: Int = 3) -> [String] {
        var seen = Set<String>()
        return catalog.search(token.lookupName, limit: limit + 4)
            .map(\.glyph)
            .filter { seen.insert($0).inserted }
            .prefix(limit)
            .map { $0 }
    }

    /// The bar's chips: tapping one replaces ":name" with the emoji and a space.
    static func chips(for token: Token, emoji: [String]) -> [TextSuggestion] {
        emoji.map { TextSuggestion(text: $0, kind: .chip(.insert($0, replacing: token.text.count, trailingSpace: true))) }
    }
}

// MARK: - Text-editing panel

enum EditingAction: String, CaseIterable, Equatable {
    case left, right, up, down, wordLeft, wordRight, lineStart, lineEnd
    case select, selectAll, copy, cut, paste, delete, clearAll, close

    /// Arrows and delete repeat while held.
    var repeats: Bool {
        switch self {
        case .left, .right, .up, .down, .wordLeft, .wordRight, .delete: return true
        default: return false
        }
    }

    var title: String {
        switch self {
        case .left: return "Left"
        case .right: return "Right"
        case .up: return "Up"
        case .down: return "Down"
        case .wordLeft: return "Word"
        case .wordRight: return "Word"
        case .lineStart: return "Line Start"
        case .lineEnd: return "Line End"
        case .select: return "Select"
        case .selectAll: return "Select All"
        case .copy: return "Copy"
        case .cut: return "Cut"
        case .paste: return "Paste"
        case .delete: return "Delete"
        case .clearAll: return "Clear All"
        case .close: return "ABC"
        }
    }

    var systemImage: String? {
        switch self {
        case .left: return "chevron.left"
        case .right: return "chevron.right"
        case .up: return "chevron.up"
        case .down: return "chevron.down"
        case .wordLeft: return "chevron.left.2"
        case .wordRight: return "chevron.right.2"
        case .lineStart: return "arrow.left.to.line"
        case .lineEnd: return "arrow.right.to.line"
        case .delete: return "delete.left"
        default: return nil
        }
    }

    var accessibilityLabel: String {
        switch self {
        case .wordLeft: return "Previous word"
        case .wordRight: return "Next word"
        case .close: return "Back to letters"
        default: return title
        }
    }
}

/// What the editing panel knows about the host's text: the text around the cursor (as the host showed it, then kept
/// in step with every edit and move the panel sent), the cursor, and Aere's own selection (an anchor; a keyboard
/// can't select in the host). Positions are `Character`s; offsets sent to the host are UTF-16 units
/// (`TrackpadLineNavigator.hostOffset`, see the CLAUDE.md gotcha).
struct EditingTextModel: Equatable {
    private(set) var text: [Character]
    private(set) var cursor: Int
    /// The fixed end of the selection while Select is on (nil: no selection).
    private(set) var anchor: Int?
    /// The sticky column for consecutive up / down moves.
    private(set) var goalColumn: Int?
    /// A move stepped past the known text: the host must say where the cursor is before the next move.
    private(set) var needsResync = false

    init(before: String, after: String) {
        text = Array(before) + Array(after)
        cursor = before.count
    }

    init(text: String, cursor: Int, anchor: Int?) {
        self.text = Array(text)
        self.cursor = min(max(0, cursor), self.text.count)
        self.anchor = anchor.map { min(max(0, $0), self.text.count) }
    }

    var before: String { String(text[..<cursor]) }
    var after: String { String(text[cursor...]) }
    var isSelecting: Bool { anchor != nil }

    var selectionRange: Range<Int>? {
        guard let anchor else { return nil }
        return min(anchor, cursor)..<max(anchor, cursor)
    }

    var selectedText: String { selectionRange.map { String(text[$0]) } ?? "" }
    var hasSelection: Bool { !(selectionRange?.isEmpty ?? true) }

    mutating func beginSelection() { anchor = cursor }
    mutating func endSelection() { anchor = nil }

    /// Select all of the known text, the cursor at its end. Returns the host offset to send.
    mutating func selectAllKnown() -> Int {
        anchor = 0
        return moveCursor(to: text.count)
    }

    /// Where `action` puts the cursor in the known text (nil for actions that aren't moves).
    func target(for action: EditingAction, wrapColumns: Int?) -> (cursor: Int, goalColumn: Int?)? {
        switch action {
        case .left: return (cursor - 1, nil)
        case .right: return (cursor + 1, nil)
        case .wordLeft: return (Self.previousWordStart(in: text, from: cursor), nil)
        case .wordRight: return (Self.nextWordEnd(in: text, from: cursor), nil)
        case .lineStart, .lineEnd:
            let lines = TrackpadLineNavigator.lines(of: text, wrapColumns: wrapColumns)
            guard let line = lines.first(where: { $0.contains(cursor) }) ?? lines.last else { return (cursor, nil) }
            return (action == .lineStart ? line.start : line.start + line.maxColumn, nil)
        case .up, .down:
            let result = TrackpadLineNavigator.move(in: text, cursor: cursor, lines: action == .up ? -1 : 1,
                                                    goalColumn: goalColumn, wrapColumns: wrapColumns)
            if result.overflow != 0 { return (action == .up ? -1 : text.count + 1, result.goalColumn) }
            return (result.cursor, result.goalColumn)
        default:
            return nil
        }
    }

    /// Performs a move. Returns the host offset to send (0: none). Past the edge of the known text the cursor
    /// still steps one character (the host may have more text there) unless a selection is being made, which stays
    /// within what is known.
    mutating func move(_ action: EditingAction, wrapColumns: Int?) -> Int {
        guard !needsResync, let (target, goal) = target(for: action, wrapColumns: wrapColumns) else { return 0 }
        let vertical = action == .up || action == .down
        goalColumn = vertical ? goal : nil
        if target < 0 || target > text.count {
            if isSelecting { return moveCursor(to: min(max(0, target), text.count)) }
            if target < 0 && cursor > 0 { return moveCursor(to: 0) }
            if target > text.count && cursor < text.count { return moveCursor(to: text.count) }
            needsResync = true
            return target < 0 ? -1 : 1
        }
        return moveCursor(to: target)
    }

    /// Moves the cursor to `target` (in the known text) and returns the host offset.
    mutating func moveCursor(to target: Int) -> Int {
        let target = min(max(0, target), text.count)
        let offset = TrackpadLineNavigator.hostOffset(in: text, from: cursor, to: target)
        cursor = target
        return offset
    }

    /// The panel deleted `count` characters before the cursor.
    mutating func didDeleteBackward(_ count: Int) {
        let n = min(count, cursor)
        text.removeSubrange((cursor - n)..<cursor)
        cursor -= n
        if let a = anchor { anchor = min(a, cursor) }
        goalColumn = nil
    }

    /// The panel inserted `string` at the cursor.
    mutating func didInsert(_ string: String) {
        let chars = Array(string)
        text.insert(contentsOf: chars, at: cursor)
        cursor += chars.count
        goalColumn = nil
    }

    /// What to send to delete the selection: move to its end (host offset), then delete `count` characters.
    func selectionDeletion() -> (offset: Int, count: Int)? {
        guard let range = selectionRange, !range.isEmpty else { return nil }
        return (TrackpadLineNavigator.hostOffset(in: text, from: cursor, to: range.upperBound), range.count)
    }

    /// Applies `selectionDeletion()` to the model.
    mutating func didDeleteSelection() {
        guard let range = selectionRange, !range.isEmpty else { return }
        text.removeSubrange(range)
        cursor = range.lowerBound
        anchor = nil
        goalColumn = nil
    }

    /// Brings in what the host shows around its cursor. When it lines up with the known text, anything new is
    /// merged in (the selection keeps its place). When it doesn't, the host is taken as it is once it has had time to
    /// catch up (`settled`), and the selection ends. Returns whether the known text and the host agree.
    @discardableResult
    mutating func reconcile(hostBefore: String?, hostAfter: String?, settled: Bool) -> Bool {
        let hb = Array(hostBefore ?? ""), ha = Array(hostAfter ?? "")
        let kb = Array(text[..<cursor]), ka = Array(text[cursor...])
        let beforeAgrees = hb.count <= kb.count ? kb.suffix(hb.count).elementsEqual(hb) : hb.suffix(kb.count).elementsEqual(kb)
        let afterAgrees = ha.count <= ka.count ? ka.prefix(ha.count).elementsEqual(ha) : ha.prefix(ka.count).elementsEqual(ka)
        if !needsResync, beforeAgrees, afterAgrees {
            if hb.count > kb.count {
                let extra = hb.count - kb.count
                text.insert(contentsOf: hb.prefix(extra), at: 0)
                cursor += extra
                if let a = anchor { anchor = a + extra }
            }
            if ha.count > ka.count { text.append(contentsOf: ha.suffix(ha.count - ka.count)) }
            return true
        }
        guard settled else { return false }
        text = hb + ha
        cursor = hb.count
        anchor = isSelecting ? cursor : nil
        goalColumn = nil
        needsResync = false
        return false
    }

    // MARK: Word jumps (Option-Left / Option-Right)

    static func previousWordStart(in text: [Character], from cursor: Int) -> Int {
        var i = min(max(0, cursor), text.count)
        while i > 0, !DeleteWordSwipe.isWordCharacter(text[i - 1]) { i -= 1 }
        while i > 0, DeleteWordSwipe.isWordCharacter(text[i - 1]) { i -= 1 }
        return i == cursor ? cursor - 1 : i
    }

    static func nextWordEnd(in text: [Character], from cursor: Int) -> Int {
        var i = min(max(0, cursor), text.count)
        while i < text.count, !DeleteWordSwipe.isWordCharacter(text[i]) { i += 1 }
        while i < text.count, DeleteWordSwipe.isWordCharacter(text[i]) { i += 1 }
        return i == cursor ? cursor + 1 : i
    }
}

/// Steps through a whole document a keyboard only sees a paragraph of (hosts show the text around the cursor), for
/// Select All and Clear All. Each step moves the cursor or deletes, waits for the host to show the new text, and reads
/// it again. Capped, so a huge document stops after `maxSteps`.
///
/// On the main actor: without it, async functions run on a background thread, and the field may only be used on the main one.
@MainActor
struct HostTextWalker {
    var before: () -> String?
    var after: () -> String?
    var adjust: (Int) -> Void
    var deleteBackward: (Int) -> Void
    var pause: () async -> Void
    var maxSteps = 60

    private static func utf16(_ s: String) -> Int { s.utf16.count }

    // Every loop stops when its task is cancelled (the panel closed, the keyboard went away): `pause` returns at once then, so
    // it would run on, without pauses, in a field nobody is editing any more.

    /// Moves the cursor to the end of the document.
    func moveToEnd() async {
        var steps = 0
        while steps < maxSteps, !Task.isCancelled {
            steps += 1
            let a = after() ?? ""
            if !a.isEmpty {
                adjust(Self.utf16(a))
                await pause()
                continue
            }
            // At the end of a paragraph the host shows nothing after the cursor, even with paragraphs below: step
            // over what follows (a line break) and see whether the cursor moved.
            let b0 = before() ?? ""
            adjust(1)
            await pause()
            if (before() ?? "") == b0 && (after() ?? "").isEmpty { return }
        }
    }

    /// The whole document's text, leaving the cursor at its start.
    func readAll() async -> String {
        await moveToEnd()
        var text = ""
        var steps = 0
        while steps < maxSteps, !Task.isCancelled {
            steps += 1
            let b = before() ?? ""
            if b.isEmpty { break }
            text = b + text
            adjust(-Self.utf16(b))
            await pause()
        }
        return text
    }

    /// Deletes the whole document; returns what was deleted.
    func deleteAll() async -> String {
        await moveToEnd()
        var deleted = ""
        var steps = 0
        while steps < maxSteps, !Task.isCancelled {
            steps += 1
            let b = before() ?? ""
            if b.isEmpty { break }
            deleteBackward(b.count)
            deleted = b + deleted
            await pause()
        }
        return deleted
    }
}

// MARK: - Bar content

/// What this agent's features show in the suggestion bar (in place of the suggestions).
enum KeysBarContent: Equatable {
    /// Sliding left from delete: the end of the text that stays, and the words that go on lift (struck through).
    case deleteSwipe(kept: String, doomed: String)
    /// The editing panel's selection: the text around it with the selected part highlighted.
    case selection(leading: String, selected: String, trailing: String)
    /// A one-line message, with an action when `actionTitle` is set ("Deleted “brown fox” · Restore").
    case notice(message: String, actionTitle: String?)

    var isTappable: Bool {
        if case .notice(_, let action) = self { return action != nil }
        return false
    }
}

/// What a tap on the bar's notice does.
enum KeysBarAction: Equatable {
    /// Puts back what a delete-swipe deleted, if the text before the cursor still ends with `keptSuffix`.
    case restoreDeleted(text: String, keptSuffix: String)
    /// Puts back what Clear All deleted, in the same field and after the text it left (its end; empty: it left none).
    case undoClear(text: String, document: UUID?, keptSuffix: String)
}

// MARK: - Grid configuration

/// The editing panel's buttons that depend on the state.
struct EditingPanelState: Equatable {
    var isSelecting = false
    var hasSelection = false
    var canCopy = false
    var canPaste = false
    var isBusy = false
}

/// Everything the key grid needs from these features, pushed with the rest of its state (`syncGridFromViewModel`).
struct KeysGridConfiguration: Equatable {
    var deleteSwipeEnabled = true
    var showSymbolHints = false
    var oneHandedSide: OneHandedSide = .off
    var showsIncognito = false
    var learnsTouches = true
    var editingPanel: EditingPanelState?
    /// The look (Settings › Appearance › Keyboard Look; KeyColors.swift).
    var keyColors: KeyColorTheme = .standard
    /// Settings › Appearance › Swipe Trail (SwipeTrail.swift).
    var swipeTrail = SwipeTrailStyle.ink
    /// Key flicks per width (Settings › Layout › Key Flicks; KeyFlicks.swift).
    var keyFlicks = KeyFlickPreference()
}

/// What the key grid reports back.
@MainActor
protocol KeysGridActions: AnyObject {
    /// The finger on delete moved half a key left. True: the slide takes over (hold-to-repeat stops).
    func deleteSwipeShouldBegin() -> Bool
    func deleteSwipeMoved(words: Int)
    /// The finger lifted (`commit`) or the touch was cancelled.
    func deleteSwipeEnded(commit: Bool)
    func performEditingAction(_ action: EditingAction)
    func oneHandedSwapSide()
    func oneHandedFullWidth()
}

// MARK: - The controller

/// State and behaviour of the features above. Owned by `KeyboardViewModel` (`keys`); it edits the host only through
/// the view model's `keys…` hooks, so the view model's shadow of the host text, the word being typed and the
/// suggestions stay right.
@MainActor
final class KeysController: KeysGridActions {
    private unowned let viewModel: KeyboardViewModel

    init(viewModel: KeyboardViewModel) {
        self.viewModel = viewModel
        isIncognito = AppGroupConfig.isIncognitoActive
        oneHandedSide = AppGroupConfig.oneHandedSide
    }

    /// Characters per visual line in the host (set by the controller from the keyboard's width and the body font).
    var wrapColumnsProvider: (() -> Int?)?

    // MARK: Settings and appearance

    private(set) var oneHandedSide: OneHandedSide
    private(set) var isIncognito: Bool
    private(set) var slideToTypeEnabled = AppGroupConfig.slideToTypeEnabled
    private var deleteSwipeEnabled = AppGroupConfig.deleteSwipeEnabled
    private var symbolHintsEnabled = AppGroupConfig.symbolHintsEnabled
    private var shortcodesEnabled = AppGroupConfig.emojiShortcodesEnabled
    private var keyColors = AppGroupConfig.keyColorTheme
    private var swipeTrail = AppGroupConfig.swipeTrailStyle
    private var keyFlicks = AppGroupConfig.keyFlickPreference

    /// The keyboard appeared: re-read the settings; Incognito ends after a long absence.
    func refreshOnAppear() {
        slideToTypeEnabled = AppGroupConfig.slideToTypeEnabled
        deleteSwipeEnabled = AppGroupConfig.deleteSwipeEnabled
        symbolHintsEnabled = AppGroupConfig.symbolHintsEnabled
        shortcodesEnabled = AppGroupConfig.emojiShortcodesEnabled
        keyColors = AppGroupConfig.keyColorTheme
        swipeTrail = AppGroupConfig.swipeTrailStyle
        keyFlicks = AppGroupConfig.keyFlickPreference
        oneHandedSide = AppGroupConfig.oneHandedSide
        setIncognitoState(AppGroupConfig.refreshIncognitoOnAppear())
        endDeleteSwipe()
        closeEditingPanel(notify: false)
        clearBar()
    }

    func keyboardWillDisappear() {
        AppGroupConfig.noteIncognitoSeen()
        incognitoUpTimer?.invalidate()
        incognitoUpTimer = nil
        endDeleteSwipe()
        closeEditingPanel(notify: false)
        clearBar()
    }

    /// Whether a slide across the letters types a word: the Slide to Type setting, and never in a password, code or
    /// card field (the decoder is a dictionary).
    var swipeTypingEnabled: Bool { slideToTypeEnabled && !viewModel.isPrivacyMode }

    /// Each appearance: loads the swipe network ahead of the first swipe, or drops it when nothing can use it (Slide to Type is
    /// off, or no typing language has English's letter layout, the only one it reads).
    func prepareSwipeNetwork() {
        let languages = viewModel.languageSettings.enabled.filter(TypingLanguageSupport.hasLayout)
        let isRead = languages.isEmpty || languages.contains { TypingLanguageLayout.forLanguage($0).letterRows == TypingLanguageLayout.english.letterRows }
        if !slideToTypeEnabled || !isRead {
            SwipeDecoder.queue.async { SwipeNetwork.shared.unload() }
        } else if swipeTypingEnabled {
            SwipeDecoder.queue.async { SwipeNetwork.shared.prewarm() }
        }
        viewModel.prepareSwipeWords()
    }

    func gridConfiguration(emojiSearch: Bool) -> KeysGridConfiguration {
        let isWide = viewModel.layoutMetrics.isWide
        return KeysGridConfiguration(
            deleteSwipeEnabled: deleteSwipeEnabled && !emojiSearch && !viewModel.isPrivacyMode,
            showSymbolHints: symbolHintsEnabled,
            oneHandedSide: isWide ? .off : oneHandedSide,
            showsIncognito: isIncognito,
            learnsTouches: !isIncognito,
            editingPanel: editing == nil ? nil : panelState,
            keyColors: keyColors,
            swipeTrail: swipeTrail,
            keyFlicks: keyFlicks)
    }

    // MARK: ••• entries

    func moreMenuEntries() -> [KeysMoreMenuEntry] {
        var entries: [KeysMoreMenuEntry] = [
            KeysMoreMenuEntry(id: "keys.editing", title: "Edit", systemImage: "character.cursor.ibeam",
                              isOn: editing != nil) { [weak self] in self?.toggleEditingPanel() },
        ]
        if !viewModel.layoutMetrics.isWide {
            entries.append(KeysMoreMenuEntry(
                id: "keys.oneHanded", title: "One-Handed",
                systemImage: oneHandedSide == .left ? "keyboard.onehanded.left" : "keyboard.onehanded.right",
                isOn: oneHandedSide != .off) { [weak self] in self?.toggleOneHanded() })
        }
        entries.append(KeysMoreMenuEntry(id: "keys.incognito", title: "Incognito", systemImage: "eyeglasses",
                                         isOn: isIncognito) { [weak self] in self?.toggleIncognito() })
        return entries
    }

    // MARK: Incognito

    func toggleIncognito() {
        viewModel.feedback.playModifierTap()
        viewModel.isShowingMoreMenu = false
        AppGroupConfig.setIncognito(!isIncognito)
        setIncognitoState(AppGroupConfig.isIncognitoActive)
        if isIncognito {
            KeyboardEventChannel.post(.incognitoOn) // lesson event
        }
        showNotice(isIncognito ? "Incognito on: nothing you type is learned" : "Incognito off",
                   action: nil, lifetime: 3)
    }

    /// While the keyboard is up with Incognito on, the app must not take it for one that has been away too long.
    private var incognitoUpTimer: Timer?

    deinit { incognitoUpTimer?.invalidate() }

    private func setIncognitoState(_ on: Bool) {
        isIncognito = on
        incognitoUpTimer?.invalidate()
        incognitoUpTimer = on ? Timer.scheduledTimer(withTimeInterval: AppGroupConfig.incognitoUpInterval, repeats: true) { _ in
            AppGroupConfig.noteIncognitoStillUp()
        } : nil
        viewModel.keysApplyIncognito(on)
        viewModel.onGridStateChanged?()
    }

    // MARK: One-handed

    func toggleOneHanded() {
        viewModel.feedback.playModifierTap()
        viewModel.isShowingMoreMenu = false
        setOneHanded(oneHandedSide == .off ? .right : .off)
    }

    func oneHandedSwapSide() {
        viewModel.feedback.playModifierTap()
        setOneHanded(oneHandedSide == .left ? .right : .left)
    }

    func oneHandedFullWidth() {
        viewModel.feedback.playModifierTap()
        setOneHanded(.off)
    }

    func setOneHanded(_ side: OneHandedSide) {
        guard side != oneHandedSide else { return }
        oneHandedSide = side
        AppGroupConfig.oneHandedSide = side
        if side != .off {
            KeyboardEventChannel.post(.oneHandedOn) // lesson event
        }
        viewModel.onGridStateChanged?()
    }

    // MARK: Emoji shortcodes

    /// The bar's emoji for a ":name" before the cursor, or nil (normal suggestions).
    func shortcodeChips(contextBefore: String?) -> [TextSuggestion]? {
        guard shortcodesEnabled, viewModel.fieldRole == .standard,
              let token = EmojiShortcode.token(before: contextBefore) else { return nil }
        guard let catalog = EmojiCatalog.loadedCatalog else {
            EmojiCatalog.prewarm() // loads off main; the next keystroke finds it
            return nil
        }
        let emoji = EmojiShortcode.emoji(for: token, in: catalog)
        let chips = EmojiShortcode.chips(for: token, emoji: emoji)
        offeredShortcodeChips = chips
        return chips.isEmpty ? nil : chips
    }

    /// The chips last offered for a ":name" (to tell a shortcode pick from other emoji chips).
    private var offeredShortcodeChips: [TextSuggestion] = []

    /// The view model applied a suggestion from the bar.
    func suggestionApplied(_ suggestion: TextSuggestion) {
        guard offeredShortcodeChips.contains(suggestion) else { return }
        offeredShortcodeChips = []
        KeyboardEventChannel.post(.shortcodeUsed) // lesson event
    }

    // MARK: Bar

    private var barAction: KeysBarAction?
    private var barTimer: Timer?

    private func setBar(_ content: KeysBarContent?) {
        if viewModel.keysBarContent != content { viewModel.keysBarContent = content }
    }

    private func clearBar() {
        barTimer?.invalidate()
        barTimer = nil
        barAction = nil
        setBar(nil)
    }

    private func showNotice(_ message: String, action: (title: String, action: KeysBarAction)?, lifetime: TimeInterval) {
        barTimer?.invalidate()
        barAction = action?.action
        setBar(.notice(message: message, actionTitle: action?.title))
        let shown = viewModel.keysBarContent
        // A main-run-loop timer (not a display link): it fires even while the extension's frame clock stalls.
        barTimer = Timer.scheduledTimer(withTimeInterval: lifetime, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, self.viewModel.keysBarContent == shown else { return }
                self.barAction = nil
                self.setBar(self.selectionPreview)
            }
        }
    }

    /// Typing, a suggestion, a delete or dictation: a notice (Restore, Undo) is no longer about the text there is.
    func inputHappened() {
        guard deleteSwipe == nil, case .notice = viewModel.keysBarContent else { return }
        clearBar()
        setBar(selectionPreview)
    }

    /// A tap on the bar while it shows a notice with an action. Where the text can't go back in, the notice stays.
    func performBarAction() {
        guard let action = barAction else { return }
        let before = viewModel.keysContextBefore()
        switch action {
        case .restoreDeleted(let text, let keptSuffix):
            guard keptSuffix.isEmpty || before.hasSuffix(keptSuffix) else { return }
            putBack(text)
            editing?.didInsert(text)
        case .undoClear(let text, let document, let keptSuffix):
            let shown = viewModel.voice.documentIdentifier?()
            guard document == nil || shown == nil || document == shown,
                  keptSuffix.isEmpty ? before.isEmpty : before.hasSuffix(keptSuffix) else { return }
            putBack(text)
            if editing != nil { editing = EditingTextModel(before: text, after: "") }
        }
        viewModel.keysResyncAfterEdit()
        refreshPanel()
    }

    private func putBack(_ text: String) {
        clearBar()
        viewModel.feedback.playKeyTap()
        viewModel.keysInsert(text)
    }

    // MARK: Delete-swipe

    private var deleteSwipe: DeleteSwipePlan?

    func deleteSwipeShouldBegin() -> Bool {
        guard deleteSwipeEnabled, viewModel.state == .idle, !viewModel.isPrivacyMode,
              viewModel.keysTakeOverDeletePress() else { return false }
        barTimer?.invalidate()
        barAction = nil
        var plan = DeleteSwipePlan(before: viewModel.keysContextBefore())
        plan.setWords(0)
        deleteSwipe = plan
        setBar(plan.preview)
        viewModel.feedback.playSelectionTick()
        return true
    }

    func deleteSwipeMoved(words: Int) {
        guard var plan = deleteSwipe else { return }
        if plan.setWords(words) {
            deleteSwipe = plan
            setBar(plan.preview)
            viewModel.feedback.playSelectionTick()
        }
    }

    func deleteSwipeEnded(commit: Bool) {
        guard let plan = deleteSwipe else { return }
        deleteSwipe = nil
        setBar(nil)
        guard commit, plan.doomedCount > 0 else {
            viewModel.keysResyncAfterEdit()
            return
        }
        viewModel.keysDeleteBackward(plan.doomedCount)
        editing?.didDeleteBackward(plan.doomedCount)
        KeyboardEventChannel.post(.deleteSwipeUsed) // lesson event
        viewModel.feedback.playModifierTap()
        let preview = plan.doomed.trimmingCharacters(in: .whitespacesAndNewlines)
        let shown = preview.count > 18 ? "…" + String(preview.suffix(17)) : preview
        let words = plan.words == 1 ? "1 word" : "\(plan.words) words"
        showNotice("Deleted \(shown.isEmpty ? words : "“\(shown)”")",
                   action: ("Restore", .restoreDeleted(text: plan.doomed, keptSuffix: String(plan.kept.suffix(12)))),
                   lifetime: 5)
        viewModel.keysResyncAfterEdit()
        refreshPanel()
    }

    private func endDeleteSwipe() {
        deleteSwipe = nil
    }

    // MARK: Editing panel

    private(set) var editing: EditingTextModel?
    private var walkTask: Task<Void, Never>?
    private var isWalking = false

    var isEditingPanelShown: Bool { editing != nil }

    private var panelState: EditingPanelState {
        let canCopyText = viewModel.hasFullAccess && !viewModel.isPrivacyMode
        return EditingPanelState(isSelecting: editing?.isSelecting ?? false,
                                 hasSelection: editing?.hasSelection ?? false,
                                 canCopy: canCopyText && (editing?.hasSelection ?? false),
                                 canPaste: viewModel.hasFullAccess,
                                 isBusy: isWalking)
    }

    func toggleEditingPanel() {
        viewModel.feedback.playModifierTap()
        viewModel.isShowingMoreMenu = false
        if editing != nil { closeEditingPanel(notify: true) } else { openEditingPanel() }
    }

    func openEditingPanel() {
        guard viewModel.state == .idle else { return }
        viewModel.clearTextSelection()
        editing = EditingTextModel(before: viewModel.keysContextBefore(), after: viewModel.keysContextAfter())
        refreshPanel()
    }

    func closeEditingPanel(notify: Bool) {
        walkTask?.cancel()
        walkTask = nil
        isWalking = false
        guard editing != nil else { return }
        editing = nil
        if case .selection = viewModel.keysBarContent { setBar(nil) }
        if notify {
            viewModel.keysResyncAfterEdit()
            viewModel.onGridStateChanged?()
        }
    }

    private var selectionPreview: KeysBarContent? {
        guard let model = editing, model.isSelecting else { return nil }
        let range = model.selectionRange ?? model.cursor..<model.cursor
        let leading = String(model.text[..<range.lowerBound].suffix(24)).replacingOccurrences(of: "\n", with: " ")
        let trailing = String(model.text[range.upperBound...].prefix(24)).replacingOccurrences(of: "\n", with: " ")
        return .selection(leading: leading, selected: String(model.text[range]).replacingOccurrences(of: "\n", with: " ⏎ "),
                          trailing: trailing)
    }

    /// Pushes the panel's state to the grid and the selection to the bar.
    private func refreshPanel() {
        if editing != nil {
            if case .notice = viewModel.keysBarContent {} else { setBar(selectionPreview) }
        }
        viewModel.onGridStateChanged?()
    }

    /// Moves or deletes never reached the field: the cursor and the selection are not where the panel has them.
    func editsWereDropped() {
        guard editing != nil, !isWalking else { return }
        editing = EditingTextModel(before: viewModel.keysContextBefore(), after: viewModel.keysContextAfter())
        refreshPanel()
    }

    private func reconcileWithHost() {
        guard var model = editing else { return }
        let settled = CACurrentMediaTime() - viewModel.keysLastAdjustTime >= KeyboardViewModel.hostSettleSeconds
        model.reconcile(hostBefore: viewModel.keysHostContextBefore(), hostAfter: viewModel.keysContextAfter(),
                        settled: settled)
        editing = model
    }

    func performEditingAction(_ action: EditingAction) {
        guard editing != nil, !isWalking || action == .close else { return }
        if action == .close {
            viewModel.feedback.playModifierTap()
            closeEditingPanel(notify: true)
            return
        }
        viewModel.voiceHandEditBegins(.move) // voice: words being dictated are committed before the text is read
        reconcileWithHost()
        guard var model = editing else { return }
        switch action {
        case .left, .right, .up, .down, .wordLeft, .wordRight, .lineStart, .lineEnd:
            let offset = model.move(action, wrapColumns: wrapColumnsProvider?())
            editing = model
            if offset != 0 {
                viewModel.keysAdjust(offset)
                viewModel.feedback.playSelectionTick()
            }
        case .select:
            viewModel.feedback.playModifierTap()
            if model.isSelecting { model.endSelection() } else { model.beginSelection() }
            editing = model
        case .selectAll:
            viewModel.feedback.playModifierTap()
            startSelectAll()
        case .copy:
            guard panelState.canCopy else { return }
            viewModel.feedback.playKeyTap()
            viewModel.copyToPasteboardHandler?(model.selectedText)
            viewModel.barNoteOwnCopy(model.selectedText)
            showNotice("Copied", action: nil, lifetime: 1.5)
        case .cut:
            guard panelState.canCopy else { return }
            viewModel.feedback.playKeyTap()
            viewModel.copyToPasteboardHandler?(model.selectedText)
            viewModel.barNoteOwnCopy(model.selectedText)
            deleteSelection(&model)
            editing = model
            viewModel.keysResyncAfterEdit()
        case .paste:
            guard viewModel.hasFullAccess, let text = viewModel.readClipboardHandler?(), !text.isEmpty else { return }
            viewModel.feedback.playKeyTap()
            deleteSelection(&model)
            viewModel.keysInsert(text)
            model.didInsert(text)
            editing = model
            viewModel.keysResyncAfterEdit()
        case .delete:
            viewModel.feedback.playSelectionTick()
            if model.hasSelection {
                deleteSelection(&model)
            } else if model.cursor > 0 || !(viewModel.keysHostContextBefore() ?? "").isEmpty {
                viewModel.keysDeleteBackward(1)
                model.didDeleteBackward(1)
            }
            editing = model
            viewModel.keysResyncAfterEdit()
        case .clearAll:
            viewModel.feedback.playModifierTap()
            startClearAll()
        case .close:
            break
        }
        KeyboardEventChannel.post(.editingPanelUsed) // lesson event
        refreshPanel()
    }

    private func deleteSelection(_ model: inout EditingTextModel) {
        guard let deletion = model.selectionDeletion() else {
            if model.isSelecting { model.endSelection() }
            return
        }
        if deletion.offset != 0 { viewModel.keysAdjust(deletion.offset) }
        viewModel.keysDeleteBackward(deletion.count)
        model.didDeleteSelection()
    }

    private var walker: HostTextWalker {
        HostTextWalker(
            before: { [weak self] in self?.viewModel.keysHostContextBefore() },
            after: { [weak self] in self?.viewModel.keysContextAfter() },
            adjust: { [weak self] in self?.viewModel.keysAdjust($0) },
            deleteBackward: { [weak self] in self?.viewModel.keysDeleteBackward($0) },
            pause: { try? await Task.sleep(nanoseconds: 70_000_000) })
    }

    private func startSelectAll() {
        guard walkTask == nil else { return }
        isWalking = true
        showNotice("Selecting all…", action: nil, lifetime: 10)
        let walker = self.walker
        walkTask = Task { [weak self] in
            let text = await walker.readAll()
            guard let self, !Task.isCancelled, self.editing != nil else { return }
            // The cursor is at the start: select to the end.
            var model = EditingTextModel(text: text, cursor: 0, anchor: nil)
            let offset = model.selectAllKnown()
            if offset != 0 { self.viewModel.keysAdjust(offset) }
            self.editing = model
            self.finishWalk()
        }
    }

    private func startClearAll() {
        guard walkTask == nil else { return }
        isWalking = true
        showNotice("Clearing…", action: nil, lifetime: 10)
        let walker = self.walker, document = viewModel.voice.documentIdentifier?()
        walkTask = Task { [weak self] in
            let deleted = await walker.deleteAll()
            guard let self else { return }
            guard !Task.isCancelled else {
                // Its panel closed. What is gone already can come back, while the keyboard is still in that field.
                if !deleted.isEmpty, self.walkTask == nil, self.viewModel.canReadHost(),
                   self.viewModel.voice.documentIdentifier?() == document {
                    self.viewModel.keysResyncAfterEdit()
                    self.showNotice("Cleared some text", action: ("Undo", self.undoClear(deleted)), lifetime: 8)
                }
                return
            }
            if self.editing != nil { self.editing = EditingTextModel(before: "", after: "") }
            self.finishWalk()
            self.viewModel.keysResyncAfterEdit()
            if !deleted.isEmpty {
                self.showNotice("Cleared all text", action: ("Undo", self.undoClear(deleted)), lifetime: 8)
            } else {
                self.clearBar()
            }
            self.refreshPanel()
        }
    }

    private func undoClear(_ text: String) -> KeysBarAction {
        .undoClear(text: text, document: viewModel.voice.documentIdentifier?(), keptSuffix: String(viewModel.keysContextBefore().suffix(12)))
    }

    private func finishWalk() {
        walkTask = nil
        isWalking = false
        if case .notice = viewModel.keysBarContent { clearBar() }
        refreshPanel()
    }
}

// MARK: - The view model's side

extension KeyboardViewModel {
    /// This agent's ••• menu entries (Edit, One-Handed, Incognito), for the suggestion bar's menu.
    func keysMoreMenuEntries() -> [KeysMoreMenuEntry] { keys.moreMenuEntries() }

    /// The one Incognito flag (see `AppGroupConfig.isIncognitoActive`), for features that hold the view model.
    var isIncognito: Bool { keys.isIncognito }
}
