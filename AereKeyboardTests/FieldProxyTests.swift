import UIKit
import XCTest

/// iOS replaces the state behind the keyboard's `textDocumentProxy` on another thread, between `textWillChange` and
/// `textDidChange`, and crashes a keyboard that uses the proxy meanwhile. `FieldProxy` stays away from it then.
@MainActor
final class FieldProxyTests: XCTestCase {
    private var app: AppField!
    private var clock: CFTimeInterval = 100
    private var field: FieldProxy!

    override func setUp() async throws {
        try await super.setUp()
        app = AppField()
        clock = 100
        field = FieldProxy(proxy: { [unowned self] in app }, needsInputModeSwitchKey: { [unowned self] in app.globeKey() },
                           now: { [unowned self] in clock })
    }

    /// From here on any use of the proxy fails the test, until `didChange`.
    private func willChange() {
        field.willChange()
        app.isBeingReplaced = true
    }

    private func didChange() {
        app.isBeingReplaced = false
        field.didChange()
    }

    private func readEverything() -> [String] {
        [field.contextBefore ?? "nil", field.contextAfter ?? "nil", field.selectedText ?? "nil", "\(field.hasText)", "\(field.needsInputModeSwitchKey)",
         field.document?.uuidString ?? "nil", "\(field.declinesGrammarChecking)", "\(field.traits)"]
    }

    func testNothingTouchesTheProxyWhileItIsReplaced() {
        app.before = "Hello wrld"
        app.after = " and more"
        let earlier = readEverything()
        willChange()
        XCTAssertEqual(readEverything(), earlier, "what it said before")
        field.insert("x")
        field.deleteBackward()
        field.move(by: -1)
        field.setMarked("y")
        field.unmark()
        _ = readEverything()
        XCTAssertEqual(app.edits, [])
        XCTAssertEqual(app.usesWhileReplaced, 0)
        app.before = "The app's own text"
        didChange()
        XCTAssertEqual(app.edits, ["insert x", "delete", "move -1", "mark y", "unmark"], "in their order")
        app.edits = []
        field.insert("z")
        XCTAssertEqual(app.edits, ["insert z"], "at once again")
    }

    /// Letters, an autocorrect (deletes, the word, a space), a swiped word and Return, all in one change.
    func testWaitingEditsAreInTheTextRightAway() {
        app.before = "I saw teh"
        app.after = " end"
        willChange()
        for _ in 0..<3 { field.deleteBackward() }
        XCTAssertEqual(field.contextBefore, "I saw ")
        field.insert("the")
        field.insert(" ")
        field.insert("bird")
        XCTAssertEqual(field.contextBefore, "I saw the bird", "or the next autocorrect deletes the wrong letters")
        field.insert("\n")
        XCTAssertEqual(field.contextAfter, " end")
        didChange()
        XCTAssertEqual(app.before, "I saw the bird\n")
        XCTAssertEqual(field.contextBefore, "I saw the bird\n")
    }

    /// The text while edits wait is what the app shows after them.
    func testTheTextWhileEditsWaitIsWhatTheAppShowsAfterThem() {
        let edits: [[(FieldProxy) -> Void]] = [
            [{ $0.insert("👋🏽") }, { $0.deleteBackward() }],
            [{ $0.deleteBackward() }, { $0.deleteBackward() }, { $0.insert("é") }],
            [{ $0.move(by: -3) }, { $0.deleteBackward() }, { $0.move(by: 2) }],
            [{ $0.move(by: -99) }, { $0.insert("Oh. ") }, { $0.move(by: 99) }],
            [{ $0.setMarked("live") }, { $0.setMarked("live words") }, { $0.unmark() }, { $0.insert(".") }],
            [{ $0.setMarked("live") }, { $0.insert("Final") }],
            [{ $0.insert("a") }, { $0.setMarked("b") }, { $0.setMarked("") }, { $0.unmark() }],
        ]
        for (index, some) in edits.enumerated() {
            app.before = "Family 👨‍👩‍👧 ok"
            app.after = " then"
            willChange()
            some.forEach { $0(field) }
            let shown = [field.contextBefore, field.contextAfter, "\(field.hasText)"]
            didChange()
            XCTAssertEqual(shown, [field.contextBefore, field.contextAfter, "\(field.hasText)"], "edits \(index)")
        }
    }

    /// The first deletion takes a selection, whatever its length.
    func testADeleteTakesTheSelection() {
        app.before = "Keep "
        app.selected = "this"
        willChange()
        field.deleteBackward()
        XCTAssertNil(field.selectedText)
        XCTAssertEqual(field.contextBefore, "Keep ")
        didChange()
        XCTAssertEqual(app.before, "Keep ")
    }

    /// Words marked before the change: a letter takes their place, as in the app.
    func testMarkedWordsFromBeforeTheChange() {
        app.before = "Hi "
        field.setMarked("there")
        willChange()
        field.insert("Sam")
        XCTAssertEqual(field.contextBefore, "Hi Sam")
        didChange()
        XCTAssertEqual(app.before, "Hi Sam")
        field.setMarked("bye")
        willChange()
        field.unmark()
        XCTAssertEqual(field.contextBefore, "Hi Sambye")
        didChange()
        XCTAssertEqual(app.before, "Hi Sambye")
    }

    /// `textDidChange` may never come: typing goes on by itself.
    func testWithoutAnEndTypingGoesOnSoon() async throws {
        willChange()
        field.insert("a")
        clock += FieldProxy.patience - 0.001
        field.insert("b")
        XCTAssertEqual(app.edits, [])
        app.isBeingReplaced = false
        clock += 0.002
        field.insert("c")
        XCTAssertEqual(app.edits, ["insert a", "insert b", "insert c"], "with the next key")

        willChange()
        field.insert("d")
        app.isBeingReplaced = false
        clock += FieldProxy.patience + 0.001
        try await Task.sleep(nanoseconds: UInt64((FieldProxy.patience + 0.1) * 1_000_000_000))
        XCTAssertEqual(app.edits.last, "insert d", "without another key")
    }

    /// A timer from an earlier change doesn't end a later one.
    func testAnEarlierChangesTimeIsNotTheLaterOnes() async throws {
        willChange()
        didChange()
        clock += FieldProxy.patience / 2
        willChange()
        field.insert("a")
        clock += FieldProxy.patience / 2 + 0.01
        try await Task.sleep(nanoseconds: UInt64((FieldProxy.patience + 0.1) * 1_000_000_000))
        XCTAssertEqual(app.edits, [])
        didChange()
        XCTAssertEqual(app.edits, ["insert a"])
    }

    func testRepeatedAndUnpairedNotices() {
        field.didChange()
        field.insert("a")
        willChange()
        field.insert("b")
        // The next change begins: iOS is done with the first.
        app.isBeingReplaced = false
        willChange()
        XCTAssertEqual(app.edits, ["insert a", "insert b"])
        field.insert("c")
        XCTAssertEqual(field.contextBefore, "abc")
        didChange()
        field.didChange()
        XCTAssertEqual(app.edits, ["insert a", "insert b", "insert c"], "once")
    }

    func testEditsNeverGoIntoAnotherField() {
        app.before = "To Sam"
        willChange()
        field.insert(" private")
        app.document = UUID()
        app.before = "To all"
        didChange()
        XCTAssertEqual(app.edits, [])
        XCTAssertEqual(field.contextBefore, "To all", "and nothing of the last field is left")
        field.insert("!")
        XCTAssertEqual(app.before, "To all!")
    }

    /// Without a host connection there is no document. Edits then go where they always went.
    func testAFieldWithoutADocument() {
        app.document = nil
        XCTAssertNil(field.document)
        willChange()
        field.insert("a")
        didChange()
        XCTAssertEqual(app.edits, ["insert a"])
    }

    func testAPasswordIsNeverKept() {
        app.before = "hunter2"
        app.after = "3"
        app.isSecureTextEntry = true
        willChange()
        field.insert("x")
        XCTAssertNil(field.contextBefore)
        XCTAssertNil(field.contextAfter)
        XCTAssertNil(field.selectedText)
        XCTAssertTrue(field.hasText)
        XCTAssertTrue(field.traits.isSecureTextEntry)
        didChange()
        XCTAssertEqual(app.edits, ["insert x"])
    }

    /// Every edit is still timed once, when it is made (the touch log).
    func testEditsAreTimedWhenTheyAreMade() {
        var labels: [String] = []
        field.timed = { label, edit in
            labels.append(label())
            edit()
        }
        willChange()
        field.insert("a", label: "I emoji")
        field.deleteBackward()
        XCTAssertEqual(labels, [])
        didChange()
        XCTAssertEqual(labels, ["I emoji \"a\"", "D deleteBackward"])
    }

    /// The keyboard itself passes both notices on.
    func testTheKeyboardTellsItsField() {
        let controller = KeyboardViewController()
        controller.loadViewIfNeeded()
        var made: [String] = []
        controller.field.timed = { label, _ in made.append(label()) }
        controller.textWillChange(nil)
        controller.field.insert("a")
        XCTAssertEqual(made, [])
        controller.textDidChange(nil)
        XCTAssertEqual(made, ["I \"a\""])
    }

    /// Code that goes around `FieldProxy` can crash the keyboard again. This reads the keyboard's own sources.
    func testNothingElseUsesTheProxy() throws {
        let sources = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("AereKeyboard")
        let files = try XCTUnwrap(FileManager.default.enumerator(at: sources, includingPropertiesForKeys: nil)).compactMap { $0 as? URL }
            .filter { $0.pathExtension == "swift" && $0.lastPathComponent != "FieldProxy.swift" }
        XCTAssertGreaterThan(files.count, 50, "not run on the Mac that built it?")
        var uses: [String] = []
        for file in files {
            for (index, line) in try String(contentsOf: file, encoding: .utf8).components(separatedBy: "\n").enumerated() {
                let code = line.range(of: "//").map { String(line[..<$0.lowerBound]) } ?? line
                guard code.contains("textDocumentProxy") || code.contains("UITextDocumentProxy") else { continue }
                uses.append("\(file.lastPathComponent):\(index + 1): \(code.trimmingCharacters(in: .whitespaces))")
            }
            // iOS asks the same state for this one.
            if file.lastPathComponent == "KeyboardViewController.swift" { continue }
            XCTAssertFalse(try String(contentsOf: file, encoding: .utf8).contains("controller.needsInputModeSwitchKey"), file.lastPathComponent)
        }
        XCTAssertEqual(uses.count, 1, "use `field` instead:\n" + uses.joined(separator: "\n"))
        XCTAssertTrue(uses.first?.contains("FieldProxy(proxy:") == true, uses.first ?? "")
    }
}

/// A field in an app, as `UITextDocumentProxy` shows it (measured in the simulator with the real one).
private final class AppField: NSObject, UITextDocumentProxy {
    var before = ""
    var after = ""
    var selected: String?
    var marked = ""
    var document: UUID? = UUID()
    var edits: [String] = []
    var isBeingReplaced = false
    private(set) var usesWhileReplaced = 0

    private func use(_ name: String = #function) {
        guard isBeingReplaced else { return }
        usesWhileReplaced += 1
        XCTFail("\(name) while iOS replaces the state: the keyboard can crash here")
    }

    func globeKey() -> Bool {
        use()
        return true
    }

    var documentContextBeforeInput: String? { use(); return before }
    var documentContextAfterInput: String? { use(); return after }
    var selectedText: String? { use(); return selected }
    var documentInputMode: UITextInputMode? { use(); return nil }
    /// Like the real one, nil without a host, which Swift's type doesn't allow for.
    @objc var documentIdentifier: UUID { use(); return document ?? UUID() }
    override func perform(_ selector: Selector!) -> Unmanaged<AnyObject>? {
        guard selector == #selector(getter: UITextDocumentProxy.documentIdentifier) else { return super.perform(selector) }
        use()
        return document.map { Unmanaged.passRetained($0 as NSUUID).autorelease() }
    }
    var hasText: Bool { use(); return !(before + after + marked + (selected ?? "")).isEmpty }
    var isSecureTextEntry = false

    func insertText(_ text: String) {
        use()
        edits.append("insert \(text)")
        before += text
        marked = ""
        selected = nil
    }

    func deleteBackward() {
        use()
        edits.append("delete")
        if !marked.isEmpty { marked.removeLast() } else if selected?.isEmpty == false { selected = nil } else { before = String(before.dropLast()) }
    }

    func adjustTextPosition(byCharacterOffset offset: Int) {
        use()
        edits.append("move \(offset)")
        let all = (before + after) as NSString, cursor = min(max(0, before.utf16.count + offset), all.length)
        before = all.substring(to: cursor)
        after = all.substring(from: cursor)
    }

    func setMarkedText(_ markedText: String, selectedRange: NSRange) {
        use()
        edits.append("mark \(markedText)")
        marked = markedText
        selected = nil
    }

    func unmarkText() {
        use()
        edits.append("unmark")
        before += marked
        marked = ""
    }
}
