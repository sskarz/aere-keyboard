import UIKit
import XCTest

/// iOS replaces the state behind the keyboard's `textDocumentProxy` on another thread, between `textWillChange` and
/// `textDidChange`, and crashes a keyboard that uses the proxy meanwhile. `FieldProxy` stays away from it then.
@MainActor
final class FieldProxyTests: XCTestCase {
    private var app: AppField!
    private var clock: CFTimeInterval = 100
    private var field: FieldProxy!
    private var nextTurns: [() -> Void] = []
    private var drops = 0

    override func setUp() async throws {
        try await super.setUp()
        app = AppField()
        clock = 100
        nextTurns = []
        drops = 0
        field = FieldProxy(proxy: { [unowned self] in app }, needsInputModeSwitchKey: { [unowned self] in app.globeKey() },
                           now: { [unowned self] in clock }, nextTurn: { [unowned self] in nextTurns.append($0) })
        field.onDrop = { [unowned self] in drops += 1 }
    }

    /// The main loop goes round once.
    private func turn() {
        let blocks = nextTurns
        nextTurns = []
        app.edits.append("|")
        blocks.forEach { $0() }
        if app.edits.last == "|" { app.edits.removeLast() }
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
        app.after = " and something else"
        didChange()
        XCTAssertEqual(app.edits, ["insert x", "delete", "move -1", "mark y", "unmark"], "in their order")
        app.edits = []
        field.insert("z")
        XCTAssertEqual(app.edits, [], "the app would get it as one with the others")
        turn()
        XCTAssertEqual(app.edits, ["|", "insert z"])
        turn()
        field.insert("!")
        XCTAssertEqual(app.edits, ["|", "insert z", "insert !"], "at once again")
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
            turn()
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
        turn()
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
        XCTAssertEqual(app.edits, ["insert a", "insert b"], "with the next key")
        turn()
        XCTAssertEqual(app.edits, ["insert a", "insert b", "|", "insert c"])
        turn()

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
        XCTAssertEqual(app.edits, ["insert a", "insert b"])
        turn()
        turn()
        XCTAssertEqual(app.edits, ["insert a", "insert b", "|", "insert c"], "once")
    }

    func testEditsNeverGoIntoAnotherField() {
        app.before = "To Sam"
        willChange()
        field.insert(" private")
        app.document = UUID()
        app.before = "To all"
        didChange()
        XCTAssertEqual(app.edits, [])
        XCTAssertEqual(drops, 1, "the view model hears of it")
        XCTAssertEqual(field.contextBefore, "To all", "and nothing of the last field is left")
        field.insert("!")
        XCTAssertEqual(app.before, "To all!")
    }

    /// The same when `textDidChange` never comes.
    func testEditsForAnotherFieldAreReportedWithoutAnEndToo() async throws {
        willChange()
        field.insert("a")
        app.isBeingReplaced = false
        app.document = UUID()
        clock += FieldProxy.patience + 0.001
        try await Task.sleep(nanoseconds: UInt64((FieldProxy.patience + 0.1) * 1_000_000_000))
        XCTAssertEqual(app.edits, [])
        XCTAssertEqual(drops, 1)
    }

    /// Nil says nothing about the field.
    func testAFieldWithoutADocument() {
        for (earlier, later) in [(nil, nil), (UUID(), nil), (nil, UUID())] as [(UUID?, UUID?)] {
            app.edits = []
            app.document = earlier
            XCTAssertEqual(field.document, earlier)
            willChange()
            field.insert("a")
            app.document = later
            didChange()
            turn()
            XCTAssertEqual(app.edits, ["insert a"])
            XCTAssertEqual(drops, 0)
        }
    }

    // MARK: Turns

    /// Each turn's edits stay one change for the app.
    func testTurnsStayApart() {
        willChange()
        field.insert("on my way")
        field.insert(".")
        turn()
        field.insert("\n")
        turn()
        field.deleteBackward()
        XCTAssertEqual(field.contextBefore, "on my way.")
        app.edits = []
        didChange()
        XCTAssertEqual(app.edits, ["insert on my way", "insert ."])
        field.insert("later")
        for _ in 0..<4 { turn() }
        XCTAssertEqual(app.edits, ["insert on my way", "insert .", "|", "insert \n", "|", "delete", "insert later"], "a key in the turn of the last one")
        XCTAssertEqual(app.before, "on my way.later")
    }

    /// Another change begins while turns are still waiting.
    func testAChangeBetweenTheTurns() {
        willChange()
        for letter in ["a", "b", "c", "d"] {
            field.insert(letter)
            turn()
        }
        app.edits = []
        didChange()
        willChange()
        turn() // must not touch the proxy
        turn()
        XCTAssertEqual(app.edits, ["insert a"])
        XCTAssertEqual(field.contextBefore, "abcd")
        didChange()
        XCTAssertEqual(app.edits, ["insert a", "insert b"])
        for _ in 0..<3 { turn() }
        XCTAssertEqual(app.before, "abcd")
        XCTAssertEqual(app.edits, ["insert a", "insert b", "|", "insert c", "|", "insert d"])
    }

    /// What leaves the field waits for the edits.
    func testLeavingForAnotherKeyboardWaitsForTheEdits() {
        var isAway = false
        field.afterEdits { isAway = true }
        XCTAssertTrue(isAway, "nothing waits")
        isAway = false
        willChange()
        field.insert("a")
        turn()
        field.insert("b")
        field.afterEdits { isAway = true }
        didChange()
        turn()
        XCTAssertFalse(isAway)
        turn()
        XCTAssertTrue(isAway)
        XCTAssertEqual(app.before, "ab")
    }

    // MARK: The app wrote something else

    /// Emptied, or another text: the word stays away, the key after it goes in, and so does the next letter.
    func testACorrectionIsNotMadeInAnotherText() {
        for other in ["", "New text", "So"] {
            drops = 0
            app.before = "I saw teh"
            willChange()
            for _ in 0..<3 { field.deleteBackward() }
            field.insert("the ")
            turn()
            field.insert("b")
            app.before = other
            app.edits = []
            didChange()
            XCTAssertEqual(app.edits, ["insert  "])
            XCTAssertEqual(drops, 1)
            turn()
            turn()
            XCTAssertEqual(app.before, other + " b")
        }
    }

    /// When it isn't clear that the app changed the text, corrections are made as without the guard.
    func testACorrectionIsMadeWhenTheTextIsOnlyShownOtherwise() {
        for shown in ["I saw teh", "I saw te", "I sa", "teh", "te", "saw te", "Hello. I saw te", "i saw teh", "It’s how I saw teh"] {
            app.before = "I saw teh"
            willChange()
            for _ in 0..<3 { field.deleteBackward() }
            field.insert("the ")
            app.before = shown
            didChange()
            turn()
            XCTAssertTrue(app.before.hasSuffix("the "), shown)
            XCTAssertEqual(drops, 0, shown)
        }
    }

    /// A step is made as without the guard, also when the text is shown as it was before the last ones or only up to the paragraph's
    /// ends. In an emptied field or another text it isn't.
    func testTheCursorStaysInAnotherText() {
        let shown: [(before: String, after: String, moves: Bool)] = [
            ("I saw it", " there", true), ("I saw", " there", true), ("I sa", "w it there", true), ("saw it", "", true), ("", " there", true),
            ("Earlier. I saw it", " there and more", true), ("", "", false), ("New text", "", false), ("So", "of it", false),
        ]
        for text in shown {
            drops = 0
            (app.before, app.after) = ("I saw it", " there")
            willChange()
            field.move(by: -3)
            turn()
            field.insert("\n")
            (app.before, app.after) = (text.before, text.after)
            app.edits = []
            didChange()
            XCTAssertEqual(app.edits.isEmpty, !text.moves, "\(text)")
            XCTAssertEqual(drops, text.moves ? 0 : 1, "\(text)")
            turn()
            turn()
            XCTAssertEqual(app.edits.last, "insert \n", "a return of its own goes in")
        }
    }

    /// Steps over several turns, in an app that shows the text as it was before all of them after each one.
    func testStepsInALateApp() {
        (app.before, app.after) = ("I saw it over", " there")
        willChange()
        for _ in 0..<6 {
            field.move(by: -1)
            turn()
        }
        for _ in 0..<2 { field.deleteBackward() }
        app.edits = []
        didChange()
        for _ in 0..<8 {
            (app.before, app.after) = ("I saw it over", " there")
            turn()
        }
        XCTAssertEqual(app.edits.filter { $0.hasPrefix("move") }.count, 6)
        XCTAssertEqual(app.edits.filter { $0.hasPrefix("delete") }.count, 2)
        XCTAssertEqual(drops, 0)
    }

    /// What was to be deleted after a step that isn't made would be something else. Letters typed since go in and may be deleted.
    func testNothingIsDeletedAfterAStepThatIsNotMade() {
        for turns in [0, 1] {
            drops = 0
            (app.before, app.after) = ("I saw", " it there")
            willChange()
            field.move(by: 3)
            for _ in 0..<turns { turn() }
            for _ in 0..<3 { field.deleteBackward() }
            turn()
            field.insert("a")
            field.insert("b")
            field.deleteBackward()
            turn()
            for _ in 0..<2 { field.deleteBackward() }
            field.insert("c")
            (app.before, app.after) = ("Something else", "")
            didChange()
            for _ in 0..<6 { turn() }
            XCTAssertEqual(app.before, "Something elsec")
            XCTAssertEqual(drops, 1)
        }
    }

    // MARK: The keyboard goes

    func testLeavingMakesWhatWaits() {
        willChange()
        field.insert("Bye")
        turn()
        field.insert("\n")
        turn()
        field.insert("a")
        app.edits = []
        didChange()
        field.leave() // still before the end of `viewWillDisappear`
        XCTAssertEqual(app.before, "Bye\na")
        turn()
        turn()
        XCTAssertEqual(app.before, "Bye\na", "once")
    }

    /// The change is still open in `viewWillDisappear`: letters go in after it, a return would send a message nobody looks at.
    func testLeavingDuringAChange() {
        var isAway = false
        willChange()
        field.insert("Bye")
        turn()
        field.insert("\n")
        field.afterEdits { isAway = true }
        field.leave()
        field.canEdit = { false }
        XCTAssertEqual(app.before, "")
        didChange()
        XCTAssertEqual(app.before, "Bye")
        for _ in 0..<3 { turn() }
        XCTAssertEqual(app.before, "Bye")
        XCTAssertFalse(isAway)
    }

    /// After that only into a field that is surely the same one.
    func testNothingGoesIntoAnUnknownFieldAfterLeaving() {
        for (earlier, later) in [(nil, nil), (UUID(), nil), (UUID(), UUID())] as [(UUID?, UUID?)] {
            field.enter()
            field.canEdit = { true }
            app.document = earlier
            willChange()
            field.insert("a")
            field.leave()
            field.canEdit = { false }
            app.document = later
            didChange()
            turn()
            XCTAssertEqual(app.before, "")
        }
    }

    /// The keyboard went during a change and is back within it: what waits still needs a field that is surely the same.
    func testBackBeforeTheChangeIsOver() {
        for (name, change, goesIn) in [
            ("the same", { _ in }, true),
            ("unknown", { $0.document = nil }, false),
            ("another", { $0.document = UUID() }, false),
            ("a password", { $0.isSecureTextEntry = true }, false),
        ] as [(String, (AppField) -> Void, Bool)] {
            app.document = UUID()
            app.isSecureTextEntry = false
            app.before = ""
            willChange()
            field.insert("a")
            field.leave()
            field.enter()
            change(app)
            didChange()
            turn()
            XCTAssertEqual(app.before, goesIn ? "a" : "", name)
        }
    }

    /// What was typed after a return was for the next message: a backspace mustn't reach into this one.
    func testNothingAfterAReturnThatStaysAway() {
        for (text, left) in [("\n", "Bye"), ("!\n", "Bye!")] {
            field.enter()
            app.before = ""
            willChange()
            field.insert("Bye")
            turn()
            field.insert(text)
            turn()
            field.deleteBackward()
            field.insert("a")
            field.leave()
            didChange()
            XCTAssertEqual(app.before, left)
        }
    }

    /// iOS took the keyboard away without a word.
    func testNothingIsMadeWithoutAKeyboard() async throws {
        willChange()
        field.insert("a")
        turn()
        field.insert("b")
        app.edits = []
        didChange()
        field.canEdit = { false }
        turn()
        XCTAssertEqual(app.edits, ["insert a"])
        XCTAssertEqual(drops, 1)
    }

    /// Dictated words and a letter, all at once: iOS gives the app marked text last, so `unmarkText` and an insert would lose the words.
    func testDictatedWordsSurviveLeaving() {
        app.givesMarkedTextLast = true
        field.setMarked("live words")
        app.endTurn()
        willChange()
        field.unmark()
        turn()
        field.insert("!")
        turn()
        field.setMarked("more")
        turn()
        field.unmark()
        didChange()
        field.leave()
        app.endTurn()
        XCTAssertEqual(app.before + app.marked, "live words!more")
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
        XCTAssertFalse(controller.field.canEdit(), "not on screen")
        controller.field.canEdit = { true }
        controller.textWillChange(nil)
        controller.field.insert("a")
        XCTAssertEqual(made, [])
        controller.textDidChange(nil)
        XCTAssertEqual(made, ["I \"a\""])
    }

    /// Letters are dropped because the cursor is in a password field now: the touch log (Debug) ends there, whichever notice says so.
    func testTheTouchLogEndsInAPasswordField() async throws {
        let wasEnabled = AppGroupConfig.touchTelemetryEnabled
        AppGroupConfig.touchTelemetryEnabled = true
        defer {
            AppGroupConfig.touchTelemetryEnabled = wasEnabled
            TouchTelemetry.shared.refreshEnabled(sessionInfo: "")
        }
        for ends in [true, false] {
            app = AppField()
            app.keyboardAppearance = .light
            let controller = KeyboardViewController()
            controller.field = FieldProxy(proxy: { [unowned self] in app }, needsInputModeSwitchKey: { false })
            controller.loadViewIfNeeded()
            controller.beginAppearanceTransition(true, animated: false)
            XCTAssertTrue(TouchTelemetry.shared.isEnabled)
            controller.textWillChange(nil)
            controller.field.insert("a")
            app.document = UUID()
            app.isSecureTextEntry = true
            if ends { controller.textDidChange(nil) } else { try await Task.sleep(nanoseconds: UInt64((FieldProxy.patience + 0.1) * 1_000_000_000)) }
            XCTAssertEqual(app.before, "")
            XCTAssertFalse(TouchTelemetry.shared.isEnabled, ends ? "textDidChange" : "no textDidChange")
            controller.beginAppearanceTransition(false, animated: false)
            controller.endAppearanceTransition()
        }
    }

    private func makeKeyboard() -> KeyboardViewController {
        let controller = KeyboardViewController()
        controller.field = FieldProxy(proxy: { [unowned self] in app }, needsInputModeSwitchKey: { false })
        controller.traitOverrides.userInterfaceStyle = .light // the phone's
        controller.loadViewIfNeeded()
        return controller
    }

    /// iOS gives every appearance another document.
    private func show(_ controller: KeyboardViewController, says appearance: UIKeyboardAppearance) {
        app.document = UUID()
        app.keyboardAppearance = appearance
        controller.beginAppearanceTransition(true, animated: false)
        controller.endAppearanceTransition()
    }

    private func hide(_ controller: KeyboardViewController) {
        controller.beginAppearanceTransition(false, animated: false)
        controller.endAppearanceTransition()
    }

    /// iOS leaves the opposite of the phone's light or dark in a field whose app was away (`applyLightOrDark`).
    func testAFieldThatComesBackWithItsAppKeepsLightOrDark() {
        for hidesFirst in [true, false] {
            let controller = makeKeyboard()
            app.before = "Hello"
            show(controller, says: .light)
            XCTAssertEqual(controller.view.overrideUserInterfaceStyle, .unspecified)
            app.keyboardAppearance = .dark
            controller.textWillChange(nil)
            controller.textDidChange(nil)
            XCTAssertEqual(controller.view.overrideUserInterfaceStyle, .unspecified, "the app is leaving")
            if hidesFirst { hide(controller) }
            controller.hostWentToTheBackground()
            if !hidesFirst { hide(controller) }
            show(controller, says: .dark)
            XCTAssertEqual(controller.view.overrideUserInterfaceStyle, .unspecified, "back in the same field")

            app.document = UUID()
            app.before = "Another field"
            controller.textWillChange(nil)
            controller.textDidChange(nil)
            XCTAssertEqual(controller.view.overrideUserInterfaceStyle, .dark, "it asks for dark")
            controller.hostWentToTheBackground()
            hide(controller)
            show(controller, says: .light)
            XCTAssertEqual(controller.view.overrideUserInterfaceStyle, .dark, "and still does after coming back")
            hide(controller)
        }
    }

    func testAPrivateFieldIsKnownWithoutItsText() {
        let controller = makeKeyboard()
        app.before = "secret"
        app.isSecureTextEntry = true
        show(controller, says: .light)
        controller.hostWentToTheBackground()
        hide(controller)
        XCTAssertNotNil(controller.leftField)
        XCTAssertNil(controller.leftField?.textBefore)
        show(controller, says: .dark)
        XCTAssertEqual(controller.view.overrideUserInterfaceStyle, .unspecified)
        hide(controller)
    }

    /// Without its app going away the field's answer counts, whatever it was before.
    func testAFieldThatIsOpenedAnewSaysLightOrDark() {
        let controller = makeKeyboard()
        for (answer, style) in [(UIKeyboardAppearance.light, UIUserInterfaceStyle.unspecified), (.dark, .dark), (.light, .unspecified)] {
            show(controller, says: answer)
            XCTAssertEqual(controller.view.overrideUserInterfaceStyle, style)
            hide(controller)
        }
    }

    /// Until a field has settings, nothing is settled.
    func testABlankFieldDoesntSettleLightOrDark() {
        let controller = makeKeyboard()
        show(controller, says: .default)
        XCTAssertEqual(controller.view.overrideUserInterfaceStyle, .unspecified)
        app.keyboardAppearance = .dark
        controller.textWillChange(nil)
        controller.textDidChange(nil)
        XCTAssertEqual(controller.view.overrideUserInterfaceStyle, .dark)
        hide(controller)
    }

    /// Code that goes around `FieldProxy` can crash the keyboard again. This reads the keyboard's own sources.
    func testNothingElseUsesTheProxy() throws {
        let sources = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("AereKeyboard")
        let files = try XCTUnwrap(FileManager.default.enumerator(at: sources, includingPropertiesForKeys: nil)).compactMap { $0 as? URL }
            .filter { $0.pathExtension == "swift" && $0.lastPathComponent != "FieldProxy.swift" }
        XCTAssertGreaterThan(files.count, 50, "not run on the Mac that built it?")
        var uses: [String] = [], controllerUses: [String] = []
        for file in files {
            for (index, line) in try String(contentsOf: file, encoding: .utf8).components(separatedBy: "\n").enumerated() {
                let code = line.range(of: "//").map { String(line[..<$0.lowerBound]) } ?? line
                guard code.contains("textDocumentProxy") || code.contains("UITextDocumentProxy") else { continue }
                uses.append("\(file.lastPathComponent):\(index + 1): \(code.trimmingCharacters(in: .whitespaces))")
            }
            guard file.lastPathComponent.hasPrefix("KeyboardViewController") else { continue }
            // The controller's own calls that ask the same state. Tried on Apple's class with the state replaced all the time (240,000
            // times each): `needsInputModeSwitchKey` crashes; `advanceToNextInputMode`, `hasDictationKey` and `handleInputModeList`
            // only write what the keyboard sends, and `requestSupplementaryLexicon` never gets there.
            for line in try String(contentsOf: file, encoding: .utf8).components(separatedBy: "\n") {
                let code = line.range(of: "//").map { String(line[..<$0.lowerBound]) } ?? line
                for name in ["needsInputModeSwitchKey", "dismissKeyboard", "primaryLanguage", "returnToPreviousInputMode"] {
                    var rest = Substring(code)
                    while let found = rest.range(of: name) {
                        let isLabel = rest[found.upperBound...].first == ":", isOther = ["field.", "gridView.", "viewModel."].contains { rest[..<found.lowerBound].hasSuffix($0) }
                        if !isLabel, !isOther { controllerUses.append(code.trimmingCharacters(in: .whitespaces)) }
                        rest = rest[found.upperBound...]
                    }
                }
            }
        }
        XCTAssertEqual(controllerUses.count, 1, controllerUses.joined(separator: "\n"))
        XCTAssertTrue(controllerUses.first?.hasPrefix("needsInputModeSwitchKey: {") == true, "only `field` asks")
        XCTAssertEqual(uses.count, 1, "use `field` instead:\n" + uses.joined(separator: "\n"))
        XCTAssertTrue(uses.first?.contains("FieldProxy(proxy:") == true, uses.first ?? "")
    }
}

/// The view model types through `FieldProxy` into a host that takes a main-loop turn's edits as one change.
@MainActor
final class FieldTypingTests: XCTestCase {
    private var host: VoiceTestHost!
    private var proxy: HostProxy!
    private var field: FieldProxy!
    private var vm: KeyboardViewModel!
    private var drops = 0

    override func setUp() async throws {
        try await super.setUp()
        AppGroupConfig.clearLearnedWords()
        AppGroupConfig.autocorrectEnabled = true
        VoiceLeftWords.forget()
        makeKeyboard()
    }

    private func makeKeyboard() {
        drops = 0
        host = VoiceTestHost()
        proxy = HostProxy(host)
        field = FieldProxy(proxy: { [unowned self] in proxy }, needsInputModeSwitchKey: { false })
        vm = host.makeViewModel()
        // As `KeyboardViewController` wires them.
        vm.insertTextHandler = { [unowned self] in field.insert($0) }
        vm.deleteBackwardHandler = { [unowned self] in field.deleteBackward() }
        vm.adjustTextPositionHandler = { [unowned self] in field.move(by: $0) }
        vm.documentContextBeforeInputProvider = { [unowned self] in field.contextBefore }
        vm.documentContextAfterInputProvider = { [unowned self] in field.contextAfter }
        vm.hasTextProvider = { [unowned self] in field.hasText }
        vm.voice.setMarkedText = { [unowned self] in field.setMarked($0) }
        vm.voice.unmarkText = { [unowned self] in field.unmark() }
        vm.voice.selectedText = { [unowned self] in field.selectedText }
        vm.voice.documentIdentifier = { [unowned self] in field.document }
        vm.hostIsBusy = { [unowned self] in field.isBusy }
        field.onDrop = { [unowned self] in
            drops += 1
            vm.handleTextDidChange(traits: field.traits, editsWereDropped: true)
        }
        vm.refreshState(hasFullAccess: true, needsInputModeSwitchKey: false, traits: field.traits)
    }

    override func tearDown() async throws {
        if vm.isDictationActive { vm.cancelDictation() }
        HeldDictationStore.removeAll()
        AppGroupConfig.clearLearnedWords()
        try await super.tearDown()
    }

    private func willChange() {
        field.willChange()
        proxy.isBeingReplaced = true
    }

    private func didChange() {
        proxy.isBeingReplaced = false
        field.didChange()
        vm.voiceFieldMayHaveChanged()
        vm.voiceCursorMayHaveMoved()
        vm.handleTextDidChange(traits: field.traits)
    }

    private func type(_ text: String) {
        for character in text {
            switch character {
            case " ": vm.handleSpaceTap()
            case "\n": vm.handleReturnTap()
            default: vm.handleCharacterTap(String(character))
            }
        }
    }

    /// Some main-loop turns.
    private func turns(_ count: Int = 6) async {
        for _ in 0..<count { await withCheckedContinuation { done in DispatchQueue.main.async { done.resume() } } }
    }

    /// The word is corrected and return pressed in the middle of a change: the message is sent, not given a second line. Also when the
    /// return is still pending as `textDidChange` comes.
    func testACorrectedWordAndReturnStillSend() async {
        for waits in [0, 1, 4] {
            host.text = ""
            host.sendsOnReturn = false
            vm.refreshState(hasFullAccess: true, needsInputModeSwitchKey: false, traits: field.traits)
            type("i saw teh")
            await turns()
            let earlier = host.changes.count
            willChange()
            type("\n")
            await turns(waits)
            XCTAssertEqual(host.changes.count, earlier)
            didChange()
            await turns()
            XCTAssertEqual(host.changes.last, "\n", "\(waits) turns")
            XCTAssertEqual(host.text.lowercased(), "i saw the\n")
            XCTAssertEqual(drops, 0)
        }
    }

    /// Typed through a change, letter by letter: all there, in order, and the autocorrect sees it.
    func testTypingThroughChanges() async {
        for (index, character) in "i saw teh bird and teh cat ".enumerated() {
            if index % 5 == 1 { willChange() }
            type(String(character))
            await turns(index % 3)
            if index % 5 == 4 { didChange() }
        }
        didChange()
        await turns(40)
        XCTAssertEqual(host.text.lowercased(), "i saw the bird and the cat ")
        XCTAssertEqual(drops, 0)
    }

    /// `unmarkText` in one turn, a letter in the next: together they would lose the words.
    func testALetterAfterUnmarkedWords() async {
        for leaves in [false, true] {
            host.text = ""
            field.enter()
            field.setMarked("Hello there")
            await turns()
            XCTAssertEqual(host.marked, "Hello there")
            willChange()
            field.unmark()
            await turns()
            field.insert("s")
            await turns()
            XCTAssertEqual(host.marked, "Hello there")
            proxy.isBeingReplaced = false
            if leaves {
                field.didChange()
                field.leave()
            } else {
                field.didChange()
            }
            await turns()
            XCTAssertEqual(host.text, "Hello theres")
            XCTAssertEqual(host.marked, "")
        }
    }

    /// In an app that tells no document, or tells one only later, nothing is thrown away.
    func testAnAppWithoutADocument() async {
        proxy.tellsDocument = false
        type("i saw teh")
        willChange()
        type(" ")
        proxy.tellsDocument = true
        didChange()
        await turns()
        XCTAssertEqual(host.text.lowercased(), "i saw the ")
        XCTAssertEqual(drops, 0)
    }

    /// The keyboard closes with a corrected word and a return waiting.
    func testClosingWithEditsWaiting() async {
        for changeIsOver in [true, false] {
            host.text = ""
            field.enter()
            vm.refreshState(hasFullAccess: true, needsInputModeSwitchKey: false, traits: field.traits)
            type("i saw teh")
            await turns()
            willChange()
            type("\n")
            await turns()
            if changeIsOver { didChange() }
            vm.flushPendingEdits()
            field.leave()
            field.canEdit = { false }
            proxy.isBeingReplaced = false
            if !changeIsOver { field.didChange() }
            await turns()
            XCTAssertEqual(host.text.lowercased(), changeIsOver ? "i saw the\n" : "i saw the")
            field.canEdit = { true }
        }
    }

    /// The field changes with letters waiting: the next autocorrect must not reckon with them.
    func testAfterDroppedEditsTheKeyboardKnowsTheFieldsText() async {
        type("i saw teh")
        await turns()
        willChange()
        type("x")
        host.moveToOtherField()
        host.text = "see teh"
        didChange()
        await turns()
        XCTAssertEqual(drops, 1)
        XCTAssertEqual(vm.activeWordPrefix, "teh")
        type(" ")
        await turns()
        XCTAssertEqual(host.text, "see the ")
    }

    /// The app cleared the field as the correction waited: no stray word is left in it, but the space that was typed.
    func testTheAppClearsTheFieldUnderACorrection() async {
        host.text = "Some earlier text. "
        vm.refreshState(hasFullAccess: true, needsInputModeSwitchKey: false, traits: field.traits)
        type("saw teh")
        await turns()
        willChange()
        type(" ")
        host.text = ""
        didChange()
        await turns()
        XCTAssertEqual(host.text, " ")
        XCTAssertEqual(drops, 1)
        XCTAssertEqual(vm.activeWordPrefix, "")
        type("ok")
        await turns()
        XCTAssertEqual(host.text.lowercased(), " ok")
    }

    /// The same with return, which comes a turn after the word: it doesn't send an empty message or leave an empty line.
    func testTheAppClearsTheFieldUnderACorrectedWordAndReturn() async {
        for waits in [0, 1, 4] {
            host.text = ""
            vm.refreshState(hasFullAccess: true, needsInputModeSwitchKey: false, traits: field.traits)
            type("i saw teh")
            await turns()
            willChange()
            type("\n")
            await turns(waits)
            host.text = ""
            let earlier = host.changes.count
            didChange()
            await turns()
            XCTAssertEqual(host.text, "", "\(waits) turns")
            XCTAssertEqual(host.changes.count, earlier, "\(waits) turns")
            type("ok")
            await turns()
            XCTAssertEqual(host.text.lowercased(), "ok")
        }
    }

    /// Every key that edits what is there, with the app's text shown late, cut or with other quotes right after the change: the same as
    /// without a change.
    func testNoKeyIsLostWhenTheAppShowsTheTextOtherwise() async {
        typealias Case = (name: String, before: String, key: () -> Void)
        let cases: [Case] = [
            ("space", "it's i saw teh", { self.type(" ") }),
            ("period", "it's i saw teh", { self.type(".") }),
            ("double space", "it's i saw it ", { self.type(" ") }),
            ("backspace", "it's i saw teh ", { self.vm.beginDeletePress(); self.vm.endDeletePress() }),
            ("return", "it's i saw teh", { self.type("\n") }),
            ("return in a web page", "it's i saw teh", { self.type("\n") }),
        ]
        let views: [(String, (String) -> String)] = [
            ("late", { String($0.dropLast()) }),
            ("cut", { String($0.suffix(6)) }),
            ("late and cut", { String($0.dropLast().suffix(6)) }),
            ("curly", { $0.replacingOccurrences(of: "'", with: "’") }),
        ]
        for test in cases {
            var plain: String?
            for (view, shown) in [("no change", nil)] + views.map({ ($0.0, Optional($0.1)) }) {
                AppGroupConfig.clearLearnedWords()
                makeKeyboard()
                proxy.autocorrectionType = test.name.hasSuffix("web page") ? .yes : .default
                vm.refreshState(hasFullAccess: true, needsInputModeSwitchKey: false, traits: field.traits)
                type(test.before)
                await turns()
                if let shown {
                    willChange()
                    test.key()
                    let text = host.text
                    proxy.shows = shown(text)
                    didChange()
                } else {
                    test.key()
                }
                type("b")
                await turns()
                if let plain { XCTAssertEqual(host.text, plain, "\(test.name), \(view)") } else { plain = host.text }
                XCTAssertTrue(host.text.hasSuffix("b"))
                XCTAssertEqual(drops, 0, "\(test.name), \(view)")
            }
            print("FIELD \(test.name): \(plain?.debugDescription ?? "")")
        }
    }

    /// The space bar dragged through changes, in an app that shows its text as it was: every step the keyboard counted is made.
    func testTheTrackpadThroughChangesInALateApp() async {
        host.text = "Some words that are long enough"
        vm.refreshState(hasFullAccess: true, needsInputModeSwitchKey: false, traits: field.traits)
        vm.beginTrackpadMode()
        for step in 0..<12 {
            let old = host.text
            if step % 4 == 0 { willChange() }
            vm.moveCursor(by: -1)
            await turns(step % 3)
            if step % 4 == 3 {
                proxy.shows = old
                didChange()
            }
        }
        await turns(30)
        XCTAssertEqual(host.text, "Some words that are")
        XCTAssertEqual(host.after, " long enough")
        XCTAssertEqual(vm.trackpadMap?.contextAroundCursor?.before, host.text)
        XCTAssertEqual(drops, 0)
        vm.endTrackpadMode()
    }

    /// Two thumbs select a word and Delete or Cut takes it: exactly that word, or nothing if the app has put another text there.
    func testDeletingASelectionThroughAChange() async {
        for action in [TextSelection.Action.delete, .cut] {
            for isReplaced in [false, true] {
                for steps in [-5, 5] {
                    makeKeyboard()
                    (host.text, host.after) = steps < 0 ? ("Meet me there", " at nine") : ("Meet me ", "there at nine")
                    vm.refreshState(hasFullAccess: true, needsInputModeSwitchKey: false, traits: field.traits)
                    vm.beginTrackpadMode()
                    vm.beginTextSelection()
                    willChange()
                    for _ in 0..<5 {
                        vm.moveCursor(by: steps.signum())
                        await turns(1)
                    }
                    vm.endTrackpadMode()
                    vm.performTextSelectionAction(action)
                    if isReplaced { (host.text, host.after) = ("Another message", " for you") }
                    didChange()
                    await turns(30)
                    XCTAssertEqual(host.text + "|" + host.after, isReplaced ? "Another message| for you" : "Meet me | at nine", "\(action) \(steps)")
                    XCTAssertEqual(drops, isReplaced ? 1 : 0)
                }
            }
        }
    }

    /// The text is replaced while the thumbs still select: the selection is gone, and Delete has nothing to take.
    func testASelectionEndsWhenItsStepsAreNotMade() async {
        (host.text, host.after) = ("Meet me there", "")
        vm.refreshState(hasFullAccess: true, needsInputModeSwitchKey: false, traits: field.traits)
        vm.beginTrackpadMode()
        vm.beginTextSelection()
        willChange()
        vm.moveCursor(by: -5)
        host.text = "Another message"
        didChange()
        await turns()
        XCTAssertNil(vm.textSelection)
        XCTAssertEqual(vm.trackpadMap?.contextAroundCursor?.before, "Another message")
        vm.moveCursor(by: -2)
        vm.endTrackpadMode()
        vm.performTextSelectionAction(.delete)
        await turns()
        XCTAssertEqual(host.text + "|" + host.after, "Another messa|ge")
    }

    /// The editing panel's cursor and selection too.
    func testTheEditingPanelStartsAfreshWhenItsStepsAreNotMade() async {
        host.text = "Meet me there"
        vm.refreshState(hasFullAccess: true, needsInputModeSwitchKey: false, traits: field.traits)
        vm.keys.openEditingPanel()
        vm.keys.performEditingAction(.select)
        willChange()
        vm.keys.performEditingAction(.wordLeft)
        XCTAssertEqual(vm.keys.editing?.selectedText, "there")
        host.text = "Another message"
        didChange()
        await turns()
        XCTAssertEqual(vm.keys.editing?.before, "Another message")
        XCTAssertEqual(vm.keys.editing?.hasSelection, false)
        vm.keys.closeEditingPanel(notify: false)
    }

    /// A dictation's final text comes during a change: it takes the place of its words afterwards. If the app has emptied the field by
    /// then (the message was sent), the words that were in it don't come back, but the one it never showed isn't lost.
    func testAFinalTextDuringAChange() async throws {
        for isEmptied in [false, true] {
            makeKeyboard()
            HeldDictationStore.removeAll()
            let backend = PieceBackend()
            backend.holdsFinish = true
            var clock: CFTimeInterval = 10
            vm.voice.now = { clock }
            vm.webViewEngine.makeBackend = { _ in backend }
            vm.startDictation()
            backend.hear("see you their")
            backend.finalText = "See you there tomorrow?"
            await turns()
            vm.webViewEngine.makeBackend = { _ in PieceBackend() }
            type(" ok")
            await turns()
            XCTAssertEqual(host.visible.lowercased(), "see you their ok")
            clock += 2
            willChange()
            backend.holdsFinish = false
            for _ in 0..<10 where vm.voice.typing.trail.hasPending { try await Task.sleep(nanoseconds: 3_000_000) }
            if isEmptied { host.text = "" }
            didChange()
            for _ in 0..<800 where !vm.voice.typing.pending.isEmpty { try await Task.sleep(nanoseconds: 5_000_000) }
            await turns()
            if isEmptied {
                XCTAssertEqual((host.visible + (HeldDictationStore.current()?.text ?? "")).lowercased(), "tomorrow?")
            } else {
                XCTAssertEqual(host.visible, "See you there tomorrow ok")
            }
            vm.cancelDictation()
            _ = vm.voiceTakePendingPieces()
        }
    }

    /// The change ends in a password field: the letters for the last field stay out, also when they wait since before the keyboard went.
    func testNothingGoesIntoAPasswordField() async {
        for leaves in [false, true] {
            host.text = ""
            proxy.isSecureTextEntry = false
            proxy.tellsDocument = false
            willChange()
            type("x")
            if leaves {
                field.leave()
                field.enter()
            }
            proxy.isSecureTextEntry = true
            didChange()
            await turns()
            XCTAssertEqual(host.text, "")
            XCTAssertTrue(vm.isPrivacyMode)
        }
    }

    /// How long the longest wait and a long paragraph's deletion take. Prints; the limits are only against a freeze.
    func testCosts() async throws {
        // No end comes, and the fastest typist goes on (a key every 20 ms): `patience`, then a turn for each key.
        let start = CACurrentMediaTime()
        willChange()
        var typed = ""
        for letter in "abcdefghijklmnop" {
            field.insert(String(letter))
            typed.append(letter)
            try await Task.sleep(nanoseconds: 20_000_000)
            if CACurrentMediaTime() - start > FieldProxy.patience * 0.7 { proxy.isBeingReplaced = false }
        }
        while host.text != typed, CACurrentMediaTime() - start < 2 { try await Task.sleep(nanoseconds: 1_000_000) }
        XCTAssertEqual(host.text, typed)

        // How long the turns of ten keys take once a late change is over.
        willChange()
        for letter in "0123456789" {
            field.insert(String(letter))
            await turns(2)
        }
        let over = CACurrentMediaTime()
        didChange()
        while host.text != typed + "0123456789", CACurrentMediaTime() - over < 2 { await turns(1) }
        print(String(format: "FIELD ten waiting keys made in %.2f ms", (CACurrentMediaTime() - over) * 1000))
        XCTAssertEqual(host.text, typed + "0123456789")

        for count in [1_000, 4_000, 16_000] {
            let fake = AppField()
            fake.before = String(String(repeating: "Some words to clear. ", count: count / 21 + 1).prefix(count))
            let field = FieldProxy(proxy: { fake }, needsInputModeSwitchKey: { false })
            vm.deleteBackwardHandler = { field.deleteBackward() }
            vm.documentContextBeforeInputProvider = { field.contextBefore }
            let start = CACurrentMediaTime()
            vm.keysDeleteBackward(count)
            let seconds = CACurrentMediaTime() - start
            print(String(format: "FIELD deletes %d: %.1f ms", count, seconds * 1000))
            XCTAssertEqual(fake.before, "")
            print("FIELD deletes \(count): \(fake.uses) uses of the proxy")
            XCTAssertLessThan(fake.uses, count * 3 + 100)

            // The same in the middle of a change.
            fake.before = String(repeating: "a", count: count)
            field.willChange()
            let waiting = CACurrentMediaTime()
            for _ in 0..<count { field.deleteBackward() }
            let queued = CACurrentMediaTime()
            field.didChange()
            XCTAssertLessThan(queued - waiting, 10)
            print(String(format: "FIELD deletes waiting %d: %.1f ms, made %.1f ms", count, (queued - waiting) * 1000, (CACurrentMediaTime() - queued) * 1000))
            for _ in 0..<50 where !fake.before.isEmpty { try await Task.sleep(nanoseconds: 10_000_000) }
            XCTAssertEqual(fake.before, "")
        }
    }
}

/// `VoiceTestHost` as `textDocumentProxy`.
private final class HostProxy: NSObject, UITextDocumentProxy {
    private let host: VoiceTestHost
    var isBeingReplaced = false
    var tellsDocument = true
    /// What the keyboard is told is there, until its next edit.
    var shows: String?
    var autocorrectionType: UITextAutocorrectionType = .default
    var isSecureTextEntry = false
    init(_ host: VoiceTestHost) { self.host = host }

    private func use<T>(_ name: String = #function, _ action: @MainActor () -> T) -> T {
        if isBeingReplaced { XCTFail("\(name) while iOS replaces the state: the keyboard can crash here") }
        return MainActor.assumeIsolated(action)
    }

    var documentContextBeforeInput: String? { use { shows ?? host.context } }
    var documentContextAfterInput: String? { use { host.contextAfter } }
    var selectedText: String? { use { nil } }
    var documentInputMode: UITextInputMode? { nil }
    /// An app's field: with every setting at its default the keyboard would first ask for them.
    var keyboardAppearance: UIKeyboardAppearance = .light
    @objc var documentIdentifier: UUID { use { host.document } }
    override func perform(_ selector: Selector!) -> Unmanaged<AnyObject>? {
        guard selector == #selector(getter: UITextDocumentProxy.documentIdentifier) else { return super.perform(selector) }
        return tellsDocument ? Unmanaged.passRetained(documentIdentifier as NSUUID).autorelease() : nil
    }
    var hasText: Bool { use { !(host.context + host.contextAfter).isEmpty } }
    func insertText(_ text: String) {
        shows = nil
        use { host.insert(text) }
    }
    func deleteBackward() {
        shows = nil
        use { host.deleteBackward() }
    }
    func adjustTextPosition(byCharacterOffset offset: Int) { use { host.move(by: offset) } }
    func setMarkedText(_ markedText: String, selectedRange: NSRange) { use { host.setMarked(markedText) } }
    func unmarkText() { use { host.unmark() } }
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
    private(set) var uses = 0
    /// As measured (docs/research/voice-commands-and-live-text.md): the app gets a turn's inserts and deletes first, then marked text.
    var givesMarkedTextLast = false
    private var last: [() -> Void] = []

    func endTurn() {
        last.forEach { $0() }
        last = []
    }

    private func mark(_ change: @escaping () -> Void) {
        if givesMarkedTextLast { last.append(change) } else { change() }
    }

    private func use(_ name: String = #function) {
        uses += 1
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
    var keyboardAppearance: UIKeyboardAppearance = .default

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
        mark { [self] in
            marked = markedText
            selected = nil
        }
    }

    func unmarkText() {
        use()
        edits.append("unmark")
        mark { [self] in
            before += marked
            marked = ""
        }
    }
}
