import UIKit

/// Every read and edit of the field the keyboard types into. Nothing else uses `textDocumentProxy` (`FieldProxyTests` looks).
///
/// When the app changes its text, iOS replaces the state behind the proxy on a background thread, without a lock: it calls
/// `textWillChange` on the main thread, replaces the state, and calls `textDidChange` on the main thread. Whatever uses the proxy
/// between the two, a read or an edit, can meet a state that is just being freed, and the keyboard crashes in
/// `-[_UITextDocumentInterface _controllerState]` (two crash reports from an iPhone on iOS 27.4 beta, December 2026). Inside the two
/// calls the other thread waits, so there the proxy is safe.
///
/// So between them edits wait, and reads get what the field said before, with those edits: as if both had come a moment earlier.
///
/// The app gets all edits of one main-loop turn as one change, whatever that means there ("word\n" is a new line, "\n" alone sends
/// the message). So edits that waited are made as they came: those of one turn together, those of the next a turn later.
@MainActor
final class FieldProxy {
    /// What the field says.
    fileprivate struct Reading {
        var before: String?
        var after: String?
        var selected: String?
        var marked = ""
        var hasText: Bool
        var document: UUID?
        var traits: FieldTraits
        var declinesGrammarChecking: Bool
        var needsInputModeSwitchKey: Bool
    }

    fileprivate enum Edit {
        case insert(String, label: String)
        case deleteBackward
        case move(Int)
        case mark(String)
        case unmark

        var isReturn: Bool { if case .insert("\n", _) = self { true } else { false } }
    }

    private struct Waiting {
        let edit: Edit
        let turn: Int
        /// The field it is for, and the text before the cursor it was made for (a turn's first edit).
        let document: UUID?
        let before: String?
    }

    private let proxy: () -> UITextDocumentProxy
    private let globeKey: () -> Bool
    private let now: () -> CFTimeInterval
    private let nextTurn: (@escaping () -> Void) -> Void
    /// Whether the field can still take an edit. Asked again when a waiting one is made.
    var canEdit: () -> Bool = { true }
    /// Whether this text before the cursor is ours, late or not. If the app wrote another, a waiting correction would delete from it.
    var isOurText: (String?) -> Bool = { _ in true }
    /// Waiting edits were not made: what the keyboard knows of the text is wrong.
    var onDrop: () -> Void = {}
    /// Wraps each edit as it is made (the touch log).
    var timed: (_ label: () -> String, _ edit: () -> Void) -> Void = { $1() }

    /// iOS replaces the state in microseconds. Should `textDidChange` not come, the proxy is used again after this long.
    static let patience: CFTimeInterval = 0.1
    /// Set from `textWillChange` to `textDidChange`: what the field said, and since when.
    private var change: (reading: Reading, since: CFTimeInterval)? { didSet { shown = nil } }
    private var waiting: [Waiting] = [] { didSet { shown = nil } }
    /// The field with the waiting edits in it, kept so that thousands of them (Clear All) aren't put together for each new one.
    private var shown: Reading?
    /// Waiting edits were made in this turn: the next ones have to wait for another. `proceed` is on its way.
    private var isResting = false
    /// Marked words that waiting edits made plain text in this turn.
    private var justKept = ""
    /// Counts main-loop turns, but only those with waiting edits.
    private var turn = 0
    private var countsTurn = false
    /// The keyboard is gone. What was typed before that may still go in.
    private var hasLeft = false
    /// The text we marked in the field. The proxy doesn't tell.
    private var marked = ""
    private var whenDone: [() -> Void] = []

    init(proxy: @escaping () -> UITextDocumentProxy, needsInputModeSwitchKey: @escaping () -> Bool,
         now: @escaping () -> CFTimeInterval = CACurrentMediaTime,
         nextTurn: @escaping (@escaping () -> Void) -> Void = { DispatchQueue.main.async(execute: $0) }) {
        self.proxy = proxy
        globeKey = needsInputModeSwitchKey
        self.now = now
        self.nextTurn = nextTurn
    }

    // MARK: The change

    /// The last thing `textWillChange` does. (Twice in a row: the first change is through.)
    func willChange() {
        didChange()
        change = (readAll(), now())
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.patience) { [weak self] in self?.endChangeIfLate() }
    }

    /// The first thing `textDidChange` does.
    func didChange() {
        change = nil
        proceed()
    }

    private func endChangeIfLate() {
        if let change, now() - change.since >= Self.patience { didChange() }
    }

    /// The keyboard goes: the last thing `viewWillDisappear` does. There are no more turns to wait for.
    func leave() {
        endChangeIfLate()
        whenDone = []
        hasLeft = true
        if change == nil { return makeLast() }
        waiting.removeAll { $0.edit.isReturn } // it would send the message after the keyboard has closed
    }

    /// `viewWillAppear`.
    func enter() { hasLeft = false }

    /// Runs `action` once no edit waits, now if none does: for what leaves the field. Not if the keyboard goes first.
    func afterEdits(_ action: @escaping () -> Void) {
        endChangeIfLate()
        if waiting.isEmpty { action() } else { whenDone.append(action) }
    }

    // MARK: Waiting edits

    /// Makes the oldest turn's edits, and the next turn's a turn later. Called whenever a change is over or a turn has passed.
    private func proceed() {
        guard change == nil, !isResting else { return }
        if hasLeft { return makeLast() }
        dropMisplaced()
        guard let first = waiting.first else {
            let actions = whenDone
            whenDone = []
            return actions.forEach { $0() }
        }
        let group = waiting.prefix { $0.turn == first.turn }
        waiting.removeFirst(group.count)
        isResting = true
        if fits(group) {
            group.forEach { make($0.edit) }
        } else {
            tellDropped(group.count, why: "the app changed the text")
        }
        nextTurn { [weak self] in
            self?.isResting = false
            self?.justKept = ""
            self?.proceed()
        }
    }

    /// The rest at once: with the keyboard gone there may be no next turn.
    private func makeLast() {
        let last = waiting
        waiting = []
        guard !last.isEmpty else { return }
        // Before `viewWillDisappear` is over the keyboard may write as always, later only into a field that is surely the same.
        let document = readDocument()
        let isSame = canEdit() ? last.allSatisfy { !differs($0.document, document) } : document != nil && last.allSatisfy { $0.document == document }
        guard isSame, fits(last[...]) else { return tellDropped(last.count, why: "the keyboard has gone") }
        let edits = last.map(\.edit)
        (justKept.isEmpty ? Self.inOneTurn(edits, marked: marked) : Self.inOneTurn([.unmark] + edits, marked: justKept)).forEach(make)
        justKept = ""
    }

    /// Edits typed into another field, or that this one can't take any more.
    private func dropMisplaced() {
        guard !waiting.isEmpty else { return }
        let canEdit = canEdit(), document = readDocument(), count = waiting.count
        waiting.removeAll { !canEdit || differs($0.document, document) }
        if waiting.count < count { tellDropped(count - waiting.count, why: canEdit ? "another field" : "the keyboard has gone") }
    }

    /// Nil says nothing: some apps never tell.
    private func differs(_ one: UUID?, _ other: UUID?) -> Bool { one != nil && other != nil && one != other }

    /// Letters can go in anywhere, but what deletes or moves was meant for the text there was.
    private func fits(_ group: ArraySlice<Waiting>) -> Bool {
        var typed = 0, reachesBack = false
        for waiting in group {
            switch waiting.edit {
            case .insert(let text, _): typed += text.count
            case .deleteBackward: typed -= 1
            case .move(let offset): reachesBack = reachesBack || offset != 0
            case .mark, .unmark: break
            }
            reachesBack = reachesBack || typed < 0
        }
        guard reachesBack, let first = group.first, !readTraits().isSecureTextEntry else { return true }
        let before = proxy().documentContextBeforeInput
        return (before ?? "") == (first.before ?? "") || isOurText(before)
    }

    private func tellDropped(_ count: Int, why: String) {
        AppGroupConfig.appendLog("KeyboardExt", "\(count) waiting edits not made: \(why)")
        onDrop()
    }

    /// The same edits for one turn. iOS sends the app a turn's inserts and deletes first and marked text after them, so words that
    /// `unmarkText` was to keep would be lost to the next letter: they go in as text (see `voiceInsertOverMarkedWords`).
    fileprivate static func inOneTurn(_ edits: [Edit], marked: String) -> [Edit] {
        var made: [Edit] = [], marked = marked, mark: String?
        func keepMarked() {
            if !marked.isEmpty { made.append(.insert(marked, label: "I marked")) }
            (marked, mark) = ("", nil)
        }
        for edit in edits {
            switch edit {
            case .insert:
                made.append(edit)
                (marked, mark) = ("", nil)
            case .deleteBackward where !marked.isEmpty:
                marked.removeLast()
                mark = marked
            case .deleteBackward: made.append(edit)
            case .move(let offset):
                keepMarked()
                if offset != 0 { made.append(edit) }
            case .mark(let text): (marked, mark) = (text, text)
            case .unmark: if marked.isEmpty, mark != nil { continue } else { keepMarked() }
            }
        }
        if let mark { made += [.mark(mark), .unmark] }
        return made
    }

    // MARK: Edits

    func insert(_ text: String, label: String = "I") { edit(.insert(text, label: label)) }
    func deleteBackward() { edit(.deleteBackward) }
    /// Moves the cursor by UTF-16 units.
    func move(by offset: Int) { edit(.move(offset)) }
    /// Marked text with the cursor behind it.
    func setMarked(_ text: String) { edit(.mark(text)) }
    func unmark() { edit(.unmark) }

    private func edit(_ edit: Edit) {
        endChangeIfLate()
        guard change != nil || isResting || !waiting.isEmpty else { return make(edit) }
        var shown = reading ?? readAll()
        let before = waiting.last?.turn == turn ? nil : shown.before, count = waiting.count
        switch edit {
        case .insert, .mark:
            // It replaces marked words. Those of the same moment would reach the app after it (see `voiceInsertOverMarkedWords`).
            while case .mark? = waiting.last?.edit { waiting.removeLast() }
        default: break
        }
        if !countsTurn {
            countsTurn = true
            nextTurn { [weak self] in
                self?.turn += 1
                self?.countsTurn = false
            }
        }
        let isWhole = waiting.count == count
        waiting.append(Waiting(edit: edit, turn: turn, document: shown.document, before: before))
        guard isWhole else { return }
        shown.show(edit)
        self.shown = shown
    }

    private func make(_ edit: Edit) {
        let proxy = proxy()
        switch edit {
        case .insert(let text, let label):
            timed({ "\(label) \(text.debugDescription)" }) { proxy.insertText(text) }
            marked = ""
        case .deleteBackward: timed({ "D deleteBackward" }) { proxy.deleteBackward() }
        case .move(let offset): proxy.adjustTextPosition(byCharacterOffset: offset)
        case .mark(let text):
            timed({ "M \(text.count)" }) {
                proxy.setMarkedText(text, selectedRange: NSRange(location: (text as NSString).length, length: 0))
            }
            marked = text
        case .unmark:
            proxy.unmarkText()
            if isResting { justKept = marked }
            marked = ""
        }
    }

    // MARK: Reads

    /// The field with the waiting edits in it. Nil while nothing waits: the proxy itself may be asked.
    private var reading: Reading? {
        endChangeIfLate()
        guard change != nil || !waiting.isEmpty else { return nil }
        if let shown { return shown }
        var reading = change?.reading ?? readAll()
        for waiting in waiting where !differs(waiting.document, reading.document) { reading.show(waiting.edit) }
        shown = reading
        return reading
    }

    var contextBefore: String? { if let reading { reading.before } else { proxy().documentContextBeforeInput } }
    var contextAfter: String? { if let reading { reading.after } else { proxy().documentContextAfterInput } }
    var selectedText: String? { if let reading { reading.selected } else { proxy().selectedText } }
    var hasText: Bool { if let reading { reading.hasText } else { proxy().hasText } }
    var needsInputModeSwitchKey: Bool { if let reading { reading.needsInputModeSwitchKey } else { globeKey() } }
    var traits: FieldTraits { if let reading { reading.traits } else { readTraits() } }
    var document: UUID? { if let reading { reading.document } else { readDocument() } }
    /// iOS 27: the field asks for no grammar checking.
    var declinesGrammarChecking: Bool { if let reading { reading.declinesGrammarChecking } else { readDeclinesGrammarChecking() } }

    private func readAll() -> Reading {
        let proxy = proxy(), traits = readTraits(), isSecret = traits.isSecureTextEntry
        return Reading(before: isSecret ? nil : proxy.documentContextBeforeInput, after: isSecret ? nil : proxy.documentContextAfterInput,
                       selected: isSecret ? nil : proxy.selectedText, marked: marked, hasText: traits.hasText, document: readDocument(), traits: traits,
                       declinesGrammarChecking: readDeclinesGrammarChecking(), needsInputModeSwitchKey: globeKey())
    }

    private func readDeclinesGrammarChecking() -> Bool {
        if #available(iOS 27.0, *) { return proxy().grammarCheckingType == .no }
        return false
    }

    /// `documentIdentifier`, read through Objective-C: it is nil without a host connection (and Swift's non-optional `UUID` traps on
    /// that).
    private func readDocument() -> UUID? {
        guard let proxy = proxy() as? NSObject,
              proxy.responds(to: #selector(getter: UITextDocumentProxy.documentIdentifier)),
              let value = proxy.perform(#selector(getter: UITextDocumentProxy.documentIdentifier))?.takeUnretainedValue()
        else { return nil }
        return (value as? NSUUID).map { $0 as UUID }
    }

    private func readTraits() -> FieldTraits {
        let proxy = proxy()
        return FieldTraits(
            returnKeyType: proxy.returnKeyType ?? .default,
            keyboardType: proxy.keyboardType ?? .default,
            autocorrectionType: proxy.autocorrectionType ?? .default,
            autocapitalizationType: proxy.autocapitalizationType ?? .sentences,
            isSecureTextEntry: proxy.isSecureTextEntry ?? false,
            enablesReturnKeyAutomatically: proxy.enablesReturnKeyAutomatically ?? false,
            hasText: proxy.hasText,
            textContentType: proxy.textContentType ?? nil,
            keyboardAppearance: proxy.keyboardAppearance ?? .default
        )
    }
}

private extension FieldProxy.Reading {
    /// What iOS's proxy says right after such an edit (measured in the simulator, iOS 27.3).
    mutating func show(_ edit: FieldProxy.Edit) {
        guard !traits.isSecureTextEntry else { return }
        switch edit {
        case .insert(let text, _):
            before = (before ?? "") + text
            (selected, marked) = (nil, "")
        case .deleteBackward:
            if !marked.isEmpty { marked.removeLast() } else if selected?.isEmpty == false { selected = nil } else { before = before.map { String($0.dropLast()) } }
        case .move(let offset):
            let left = before ?? "", all = (left + (after ?? "")) as NSString
            let cursor = min(max(0, (left as NSString).length + offset), all.length)
            before = all.substring(to: cursor)
            after = all.substring(from: cursor)
        case .mark(let text):
            (selected, marked) = (nil, text)
        case .unmark:
            before = (before ?? "") + marked
            marked = ""
        }
        hasText = [before, after, selected, marked].contains { $0?.isEmpty == false }
    }
}
