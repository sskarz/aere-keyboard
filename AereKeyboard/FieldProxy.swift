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
@MainActor
final class FieldProxy {
    /// What the field said in `textWillChange`, and the waiting edits.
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
        var edits: [Edit] = []
        var since: CFTimeInterval
    }

    fileprivate enum Edit {
        case insert(String, label: String)
        case deleteBackward
        case move(Int)
        case mark(String)
        case unmark
    }

    private let proxy: () -> UITextDocumentProxy
    private let globeKey: () -> Bool
    private let now: () -> CFTimeInterval
    /// Wraps each edit as it is made (the touch log).
    var timed: (_ label: () -> String, _ edit: () -> Void) -> Void = { $1() }

    /// iOS replaces the state in microseconds. Should `textDidChange` not come, the proxy is used again after this long.
    static let patience: CFTimeInterval = 0.1
    /// Set from `textWillChange` to `textDidChange`.
    private var change: Reading?
    /// The text we marked in the field. The proxy doesn't tell.
    private var marked = ""

    init(proxy: @escaping () -> UITextDocumentProxy, needsInputModeSwitchKey: @escaping () -> Bool,
         now: @escaping () -> CFTimeInterval = CACurrentMediaTime) {
        self.proxy = proxy
        globeKey = needsInputModeSwitchKey
        self.now = now
    }

    // MARK: The change

    /// The last thing `textWillChange` does. (Twice in a row: the first change is through.)
    func willChange() {
        finish()
        change = readAll()
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.patience) { [weak self] in _ = self?.reading }
    }

    /// The first thing `textDidChange` does.
    func didChange() { finish() }

    /// Nil while the proxy may be used.
    private var reading: Reading? {
        if let change, now() - change.since >= Self.patience { finish() }
        return change
    }

    /// Makes the waiting edits, in their order. Not in another field: they were typed into the last one.
    private func finish() {
        guard let done = change else { return }
        change = nil
        guard !done.edits.isEmpty else { return }
        guard done.document == nil || done.document == readDocument() else {
            AppGroupConfig.appendLog("KeyboardExt", "The field changed under \(done.edits.count) edits: not made")
            return
        }
        for edit in done.edits { make(edit) }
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
        guard reading != nil else { return make(edit) }
        switch edit {
        case .insert, .mark:
            // It replaces marked words. Those of the same moment would reach the app after it (see `voiceInsertOverMarkedWords`).
            while case .mark? = change?.edits.last { change?.edits.removeLast() }
        default: break
        }
        change?.edits.append(edit)
        change?.show(edit)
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
            marked = ""
        }
    }

    // MARK: Reads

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
                       declinesGrammarChecking: readDeclinesGrammarChecking(), needsInputModeSwitchKey: globeKey(), since: now())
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
