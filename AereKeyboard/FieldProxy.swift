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
    }

    /// The text on both sides of the cursor.
    private struct Around: Equatable {
        let before: String
        let after: String
    }

    private struct Waiting {
        var edit: Edit
        let turn: Int
        /// The field it is for.
        let document: UUID?
        let isSecret: Bool
        /// The text around the cursor it was made for: a turn's first edit has it.
        var text: Around?
        /// It was still waiting when the keyboard went.
        var isLeft = false
    }

    private let proxy: () -> UITextDocumentProxy
    private let globeKey: () -> Bool
    private let now: () -> CFTimeInterval
    private let nextTurn: (@escaping () -> Void) -> Void
    /// Whether the field can still take an edit. Asked again when a waiting one is made.
    var canEdit: () -> Bool = { true }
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
        // A return would send the message after the keyboard has closed. What was typed after it was for the next one.
        if let end = waiting.firstIndex(where: { if case .insert(let text, _) = $0.edit { text.hasSuffix("\n") } else { false } }) {
            waiting.removeSubrange((end + 1)...)
            if case .insert(let text, let label) = waiting.removeLast().edit, text != "\n" { insert(String(text.dropLast()), label: label) }
        }
        for index in waiting.indices { waiting[index].isLeft = true }
    }

    /// `viewWillAppear`.
    func enter() { hasLeft = false }

    /// Runs `action` once no edit waits, now if none does: for what leaves the field. Not if the keyboard goes first.
    func afterEdits(_ action: @escaping () -> Void) {
        endChangeIfLate()
        if waiting.isEmpty { action() } else { whenDone.append(action) }
    }

    // MARK: Waiting edits

    /// Whether an edit made now would wait.
    var isBusy: Bool {
        endChangeIfLate()
        return change != nil || isResting || !waiting.isEmpty
    }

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
        makeGroup(group.map(\.edit), for: first.text)
        nextTurn { [weak self] in
            self?.isResting = false
            self?.justKept = ""
            self?.proceed()
        }
    }

    /// The rest at once: with the keyboard gone there may be no next turn.
    private func makeLast() {
        dropMisplaced()
        let last = waiting
        waiting = []
        guard let first = last.first else { return }
        let edits = last.map(\.edit)
        makeGroup(justKept.isEmpty ? Self.inOneTurn(edits, marked: marked) : Self.inOneTurn([.unmark] + edits, marked: justKept), for: first.text)
        justKept = ""
    }

    /// Makes them, or only what was typed if the app has put another text there.
    private func makeGroup(_ edits: [Edit], for text: Around?) {
        guard let text, !Self.fits(edits, madeFor: text, now: around(readAll())) else { return edits.forEach(make) }
        var typed = TypedOnly()
        let kept = edits.compactMap { typed.keeps($0) }
        kept.forEach(make)
        var count = edits.count - kept.count
        // The return after a corrected word comes a turn later. Without the word it would send an empty message.
        if kept.isEmpty, edits.contains(where: { if case .insert = $0 { true } else { false } }),
           case .insert("\n", _)? = waiting.first?.edit { waiting.removeFirst() }
        // What still waits reckoned with these: a delete after them would take something else.
        var rest: [Waiting] = [], turn: Int?
        for var next in waiting {
            if next.turn != turn { typed.corrects = false }
            turn = next.turn
            guard let edit = typed.keeps(next.edit) else {
                count += 1
                continue
            }
            (next.edit, next.text) = (edit, nil)
            rest.append(next)
        }
        waiting = rest
        tellDropped(count, why: "the app changed the text")
    }

    private func around(_ reading: Reading) -> Around { Around(before: reading.before ?? "", after: reading.after ?? "") }

    /// Edits typed into another field, or that this one can't take any more.
    private func dropMisplaced() {
        guard !waiting.isEmpty else { return }
        let canEdit = canEdit(), document = readDocument(), isSecret = readTraits().isSecureTextEntry, count = waiting.count
        waiting.removeAll {
            // What is left from before the keyboard went needs a field that is surely the same.
            $0.isSecret != isSecret || ($0.isLeft ? document == nil || $0.document != document : !canEdit || differs($0.document, document))
        }
        if waiting.count < count { tellDropped(count - waiting.count, why: canEdit ? "another field" : "the keyboard has gone") }
    }

    /// Nil says nothing: some apps never tell.
    private func differs(_ one: UUID?, _ other: UUID?) -> Bool { one != nil && other != nil && one != other }

    /// Letters go in anywhere. Edits that delete or move are left out only if the app has clearly emptied or replaced the text: it
    /// often shows ours late, cut, or with other quotes.
    private static func fits(_ edits: [Edit], madeFor old: Around, now: Around) -> Bool {
        guard now != old else { return true }
        // How far the edits reach to both sides of the cursor.
        var left = 0, right = 0, at = 0, gone = 0, typed = 0, deletes = false, moves = false
        for edit in edits {
            switch edit {
            case .insert(let text, _), .mark(let text): typed += text.count
            case .deleteBackward where typed > 0: typed -= 1
            case .deleteBackward:
                deletes = true
                gone += 1
                left = max(left, gone - at)
            case .move(let offset) where offset != 0:
                moves = true
                at += offset
                (left, right) = (max(left, -at), max(right, at))
                (gone, typed) = (0, 0)
            case .move, .unmark: break
            }
        }
        let before = isStill(old.before, now.before, reach: deletes ? left : 0)
        guard moves else { return left == 0 || old.before.isEmpty || before }
        let after = isStill(String(old.after.reversed()), String(now.after.reversed()), reach: deletes ? right : 0)
        // An app may show only the cursor's paragraph: with nothing on one side, the other one tells.
        if !deletes { return before || after || (old.before + old.after).isEmpty }
        return (left == 0 || old.before.isEmpty || before || (now.before.isEmpty && after))
            && (right == 0 || old.after.isEmpty || after || (now.after.isEmpty && before))
    }

    /// Whether `new` can be `old`, the text up to the cursor, as an app shows it. Of an empty one nothing can be said: false.
    /// `reach`: so many characters go. If they are there, that is enough.
    private static func isStill(_ old: String, _ new: String, reach: Int) -> Bool {
        func plain(_ text: String) -> [Character] {
            text.suffix(200).lowercased().map { $0 == "’" || $0 == "‘" ? "'" : $0 == "“" || $0 == "”" ? "\"" : $0 == "\u{A0}" ? " " : $0 }
        }
        let old = plain(old), new = plain(new)
        guard !old.isEmpty, !new.isEmpty else { return false }
        if reach > 0, new.count >= reach, new.suffix(reach) == old.suffix(reach) { return true }
        /// `one` without its last characters, and as much of `other` as there is, are the same.
        func isBehind(_ one: [Character], _ other: [Character], short: (_ shown: Int) -> Bool) -> Bool {
            (0..<min(one.count, 64)).contains { late in
                let shown = one.dropLast(late), common = min(shown.count, other.count)
                return (common >= 4 || short(shown.count)) && shown.suffix(common) == other.suffix(common)
            }
        }
        // Without the last letters, or still with those that were just deleted or moved over.
        return isBehind(old, new) { new.count <= $0 } || isBehind(new, old) { old.count == $0 }
    }

    /// Of edits that would delete or move in another text: what was typed. A correction is one insert, the word and the key after it.
    private struct TypedOnly {
        /// Characters typed since, right before the cursor: those may be deleted again.
        private var typed = 0
        /// The next insert of this turn puts back what was deleted.
        var corrects = false

        mutating func keeps(_ edit: Edit) -> Edit? {
            switch edit {
            case .insert(let text, let label):
                var text = text
                if corrects, text.count > 1 || text == "\n" {
                    corrects = false
                    guard let key = text.last, !key.isLetter, !key.isNumber, key != "\n" else { return nil }
                    text = String(key)
                }
                corrects = false
                typed += text.count
                return .insert(text, label: label)
            case .deleteBackward where typed > 0: typed -= 1
            case .deleteBackward:
                corrects = true
                return nil
            case .move(let offset) where offset != 0:
                typed = 0
                return nil
            case .mark(let text): typed = text.count
            case .move, .unmark: break
            }
            return edit
        }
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
        let text = waiting.last?.turn == turn || shown.traits.isSecureTextEntry ? nil : around(shown), count = waiting.count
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
        waiting.append(Waiting(edit: edit, turn: turn, document: shown.document, isSecret: shown.traits.isSecureTextEntry, text: text))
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
