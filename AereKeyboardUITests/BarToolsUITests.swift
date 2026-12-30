import XCTest
import UIKit
#if canImport(FoundationModels)
import FoundationModels
#endif

/// The suggestion bar's tools on the live keyboard: the ••• menu, the fresh-copy chip, ✨ Fix and Scan Text. Positions
/// come from the keyboard itself (`KeyboardFrames`), so these run on the iPhone and the Duo, closed and unfolded.
final class BarToolsUITests: XCTestCase {
    override func setUpWithError() throws {
        continueAfterFailure = true
        DuoPosture.applyRequested()
    }

    /// `LiveKeyboard.launch`, but when the keyboard doesn't come up (right after the setUp folded or unfolded the
    /// Duo, the host's layout change can close it) the field is focused again first.
    private func launchKeyboard(prefill: String) -> LiveKeyboard {
        let app = XCUIApplication()
        app.launchArguments = ["--focus-test-field", "--skip-onboarding", "--prefill-text", prefill]
        app.launch()
        let keyboard = LiveKeyboard(app: app, test: self)
        XCTAssertTrue(keyboard.field.waitForExistence(timeout: 6), "Live Test Field must appear")
        keyboard.reshowIfClosedByTheApp("launch")
        keyboard.requireAere()
        return keyboard
    }

    /// Recording a demo (`TEST_RUNNER_BAR_DEMO=1`): hold still for a moment so a viewer can see what happened.
    private func demoPause(_ seconds: TimeInterval = 1.5) {
        if ProcessInfo.processInfo.environment["BAR_DEMO"] != nil { Thread.sleep(forTimeInterval: seconds) }
    }

    /// Scrolls Aere's page so the Try It field sits above the keyboard (it starts under it on a phone), by dragging
    /// along the page's left margin (not over the field, which would select text).
    private func bringFieldAboveKeyboard(_ keyboard: LiveKeyboard) {
        guard let top = KeyboardFrames.read(keyboard.app)?.view.minY, keyboard.field.frame.maxY > top else { return }
        let page = keyboard.app.scrollViews.containing(.any, identifier: "liveTestField").firstMatch
        let target = page.exists ? page : keyboard.app
        let start = target.coordinate(withNormalizedOffset: CGVector(dx: 0.03, dy: 0.3))
        start.press(forDuration: 0.05, thenDragTo: target.coordinate(withNormalizedOffset: CGVector(dx: 0.03, dy: 0.05)),
                    withVelocity: .slow, thenHoldForDuration: 0.2)
        Thread.sleep(forTimeInterval: 0.6)
    }

    /// Where a keyboard element is on screen, waiting up to `timeout` for it.
    private func frame(_ keyboard: LiveKeyboard, _ identifier: String, timeout: TimeInterval = 4) -> CGRect? {
        let deadline = Date().addingTimeInterval(timeout)
        repeat {
            if let frame = KeyboardFrames.read(keyboard.app)?.elements[identifier] { return frame }
            Thread.sleep(forTimeInterval: 0.25)
        } while Date() < deadline
        return nil
    }

    @discardableResult
    private func tapElement(_ keyboard: LiveKeyboard, _ identifier: String, wait: TimeInterval = 0.8,
                            file: StaticString = #filePath, line: UInt = #line) -> Bool {
        guard let frame = frame(keyboard, identifier) else {
            keyboard.screenshot("missing-\(identifier)")
            XCTFail("\(identifier) must be on screen", file: file, line: line)
            return false
        }
        keyboard.tap(CGPoint(x: frame.midX, y: frame.midY), wait: wait)
        return true
    }

    /// The suggestion slot whose label is `label` (chips are in the slots: `keyboard.suggestion.N`).
    private func slot(_ keyboard: LiveKeyboard, labelled label: String, timeout: TimeInterval) -> String? {
        let deadline = Date().addingTimeInterval(timeout)
        repeat {
            for i in 0..<3 {
                let element = keyboard.element("keyboard.suggestion.\(i)")
                if element.exists, element.label == label { return "keyboard.suggestion.\(i)" }
            }
            Thread.sleep(forTimeInterval: 0.3)
        } while Date() < deadline
        return nil
    }

    /// Settings › Apps › Aere › Paste from Other Apps › Allow. The simulator can't show iOS's "Allow Paste" prompt
    /// (SpringBoard refuses the paste daemon's alert there), so a keyboard's read of another app's copy is refused
    /// until this is set. On an iPhone the prompt shows instead (or this setting, once chosen).
    static func allowPasteFromOtherApps(_ test: XCTestCase) -> Bool {
        let settings = XCUIApplication(bundleIdentifier: "com.apple.Preferences")
        settings.terminate()
        settings.launch()
        func open(_ label: String) -> Bool {
            let cell = settings.cells.containing(NSPredicate(format: "label BEGINSWITH %@", label)).firstMatch
            let button = settings.buttons.containing(NSPredicate(format: "label BEGINSWITH %@", label)).firstMatch
            let target = cell.waitForExistence(timeout: 3) ? cell : button
            for _ in 0..<8 where !target.isHittable { settings.swipeUp() }
            guard target.exists else { return false }
            target.tap()
            return true
        }
        defer { settings.terminate() }
        guard open("Apps"), open("Aere"), open("Paste from Other Apps") else {
            test.add(XCTAttachment(screenshot: settings.screenshot()))
            return false
        }
        let allow = settings.cells.containing(NSPredicate(format: "label BEGINSWITH 'Allow'")).firstMatch
        let allowButton = allow.exists ? allow : settings.buttons["Allow"].firstMatch
        guard allowButton.waitForExistence(timeout: 3) else { return false }
        allowButton.tap()
        sleep(1)
        return true
    }

    /// iOS asks before a keyboard reads what another app copied: allow it.
    private func allowPasteIfAsked(_ keyboard: LiveKeyboard) {
        let springboard = XCUIApplication(bundleIdentifier: "com.apple.springboard")
        for target in [keyboard.app, springboard] {
            let allow = target.buttons["Allow Paste"]
            if allow.waitForExistence(timeout: 1.5) { allow.tap(); Thread.sleep(forTimeInterval: 0.6); return }
        }
    }

    /// ••• opens the menu in place of the keys (with the bar tools, and Split / Full when unfolded); ••• again, or a
    /// tool's ✕, brings the keys back.
    func testLiveMoreMenuOpensToolsAndCloses() throws {
        let keyboard = launchKeyboard(prefill: "Hi")
        bringFieldAboveKeyboard(keyboard)
        tapElement(keyboard, "keyboard.more")
        XCTAssertNotNil(frame(keyboard, "keyboard.panel"), "the menu replaces the keys")
        for id in ["numberRow", "clipboard", "writingTools", "scanText"] {
            XCTAssertNotNil(frame(keyboard, "keyboard.more.\(id)", timeout: 1), "the \(id) tile")
        }
        if keyboard.configuration == .duoUnfolded {
            XCTAssertNotNil(frame(keyboard, "keyboard.more.split", timeout: 1), "Split when unfolded")
        }
        keyboard.screenshot("more-menu")
        demoPause()
        tapElement(keyboard, "keyboard.more")
        XCTAssertTrue(keyboard.waitForKeys(), "••• again brings the keys back")

        // Clipboard from the menu, closed with its ✕.
        tapElement(keyboard, "keyboard.more")
        tapElement(keyboard, "keyboard.more.clipboard")
        XCTAssertNotNil(frame(keyboard, "keyboard.panel.close"), "the clipboard panel")
        keyboard.screenshot("clipboard-panel")
        demoPause()
        tapElement(keyboard, "keyboard.panel.close")
        XCTAssertTrue(keyboard.waitForKeys(), "✕ brings the keys back")
        XCTAssertEqual(keyboard.value, "Hi", "opening tools types nothing")
        keyboard.assertFullyDrawn("after the ••• menu", screenshot: "after-more-menu")
    }

    /// A fresh copy gets "📋 Paste" and a chip for the phone number inside it; that chip types just the number.
    /// The simulator can't show iOS's Allow Paste prompt, so the keyboard's read is refused there until Settings ›
    /// Apps › Aere › Paste from Other Apps is Allow (`testZZAllowPasteFromOtherAppsHelper`). Refused, the bar says so.
    func testLiveFreshCopyChipPastesJustThePhoneNumber() throws {
        let keyboard = launchKeyboard(prefill: "Call ")
        bringFieldAboveKeyboard(keyboard)
        Thread.sleep(forTimeInterval: 1) // the keyboard notes what's on the clipboard now (not fresh)
        UIPasteboard.general.string = "Sam's new number is (415) 555-0199, call after 6"
        // The keyboard checks the clipboard every 2 s while it's up.
        guard let number = slot(keyboard, labelled: "Number", timeout: 6) else {
            keyboard.screenshot("no-number-chip")
            return XCTFail("a Number chip after copying text with a phone number")
        }
        XCTAssertNotNil(slot(keyboard, labelled: "Paste", timeout: 1), "and the Paste chip for the whole copy")
        keyboard.screenshot("fresh-copy-chips")
        demoPause()
        tapElement(keyboard, number)
        allowPasteIfAsked(keyboard)
        let deadline = Date().addingTimeInterval(4)
        while !keyboard.value.contains("555"), Date() < deadline { Thread.sleep(forTimeInterval: 0.3) }
        if keyboard.value == "Call " {
            XCTAssertNotNil(frame(keyboard, "keyboard.notice", timeout: 1), "a refused paste says where to allow it")
            add(XCTAttachment(string: "iOS refused the paste (simulator: run testZZAllowPasteFromOtherAppsHelper)"))
            return
        }
        XCTAssertEqual(keyboard.value, "Call (415) 555-0199")
        keyboard.screenshot("pasted-number")
        demoPause()
    }

    /// Save What You Copy: text that was on the clipboard before the keyboard opened, and a copy made while it is up, are
    /// both in ••• › Clipboard. On a simulator allow pasting first (`testZZAllowPasteFromOtherAppsHelper`). It turns the
    /// setting on in Smart Suggestions and off again.
    func testLiveSaveWhatYouCopyKeepsACopyOnOpen() throws {
        XCTAssertTrue(setSaveWhatYouCopy(true), "the toggle in Smart Suggestions")
        defer { _ = setSaveWhatYouCopy(false) }
        let first = "Lunch with Sam \(Int.random(in: 100...999)) at the harbour"
        let second = "Bring the blue folder \(Int.random(in: 100...999)) please"
        UIPasteboard.general.string = first
        let keyboard = launchKeyboard(prefill: "Hi")
        bringFieldAboveKeyboard(keyboard)
        allowPasteIfAsked(keyboard)
        Thread.sleep(forTimeInterval: 1.5)
        UIPasteboard.general.string = second
        Thread.sleep(forTimeInterval: 3) // the keyboard looks every 2 s
        allowPasteIfAsked(keyboard)
        tapElement(keyboard, "keyboard.more")
        tapElement(keyboard, "keyboard.more.clipboard")
        XCTAssertNotNil(frame(keyboard, "keyboard.panel.close"), "the clipboard panel")
        keyboard.screenshot("clipboard-saved-copies")
        for text in [first, second] {
            let row = keyboard.app.descendants(matching: .any)
                .matching(NSPredicate(format: "identifier == 'keyboard.clipboard.item' AND label == %@", "Paste " + text)).firstMatch
            XCTAssertTrue(row.waitForExistence(timeout: 4), "\(text) (simulator: run testZZAllowPasteFromOtherAppsHelper first)")
        }
        tapElement(keyboard, "keyboard.panel.close")
        XCTAssertEqual(keyboard.value, "Hi", "saving types nothing")
    }

    /// Smart Suggestions › Save What You Copy.
    private func setSaveWhatYouCopy(_ on: Bool) -> Bool {
        let app = XCUIApplication()
        app.launchArguments = ["--skip-onboarding", "--open-page", "smart"]
        app.launch()
        defer { app.terminate() }
        let toggle = app.switches["toggle.clipboardCapture"].firstMatch
        for _ in 0..<8 where !toggle.isHittable { app.swipeUp() }
        guard toggle.waitForExistence(timeout: 3) else { return false }
        // A toggle reads "1" / "0" (or "On" / "Off").
        func isOn() -> Bool { ["1", "On"].contains((toggle.value as? String) ?? "") }
        guard isOn() != on else { return true }
        toggle.tap()
        guard on else { return !isOn() }
        // It asks first: Cancel leaves it off.
        let question = app.alerts["Save What You Copy?"]
        guard question.waitForExistence(timeout: 3) else { return false }
        question.buttons["Cancel"].tap()
        XCTAssertFalse(isOn(), "Cancel leaves it off")
        toggle.tap()
        guard question.waitForExistence(timeout: 3) else { return false }
        question.buttons["Turn On"].tap()
        return isOn()
    }

    /// Settings › Apps › Aere › Paste from Other Apps › Allow, for the paste chips on a simulator. Opt-in
    /// (`TEST_RUNNER_AERE_ALLOW_PASTE=1`); the row appears once the keyboard has tried to paste once.
    func testZZAllowPasteFromOtherAppsHelper() throws {
        guard ProcessInfo.processInfo.environment["AERE_ALLOW_PASTE"] != nil else {
            throw XCTSkip("set TEST_RUNNER_AERE_ALLOW_PASTE=1 to allow pasting from other apps in the simulator")
        }
        XCTAssertTrue(Self.allowPasteFromOtherApps(self), "Paste from Other Apps in Settings")
    }

    /// After a sentence with typos, "✨ Fix" shows; a tap rewrites the sentence with Apple Intelligence, and Undo puts
    /// it back. Needs Apple Intelligence on this Mac (the simulator uses the Mac's model).
    func testLiveFixItRewritesATypoSentenceWithUndo() throws {
        #if canImport(FoundationModels)
        guard #available(iOS 26.0, *), case .available = SystemLanguageModel.default.availability else {
            throw XCTSkip("Apple Intelligence isn't available on this Mac")
        }
        #endif
        let original = "Hi Sam, teh meeting is tommorow at noon. "
        let keyboard = launchKeyboard(prefill: original)
        bringFieldAboveKeyboard(keyboard)
        guard let fix = slot(keyboard, labelled: "Fix", timeout: 5) else {
            keyboard.screenshot("no-fix-chip")
            return XCTFail("✨ Fix after a sentence with typos")
        }
        XCTAssertEqual(fix, "keyboard.suggestion.0", "in the first slot")
        keyboard.screenshot("fix-chip")
        demoPause()
        tapElement(keyboard, fix, wait: 0.3)
        let deadline = Date().addingTimeInterval(12)
        while keyboard.value == original, Date() < deadline { Thread.sleep(forTimeInterval: 0.3) }
        let fixed = keyboard.value
        XCTAssertTrue(fixed.contains("tomorrow") && !fixed.contains("teh "), "fixed: \(fixed)")
        XCTAssertTrue(fixed.hasSuffix(". "), "the space after the sentence stays: '\(fixed)'")
        keyboard.screenshot("fixed")
        demoPause()
        tapElement(keyboard, "keyboard.notice") // "Fixed · Undo"
        demoPause(2)
        XCTAssertEqual(keyboard.value, original, "Undo puts the sentence back")
    }

    /// ••• › Writing Tools on the sentence being typed: Professional, then Use this replaces it; Undo puts it back.
    func testLiveWritingToolsRewriteTheSentence() throws {
        #if canImport(FoundationModels)
        guard #available(iOS 26.0, *), case .available = SystemLanguageModel.default.availability else {
            throw XCTSkip("Apple Intelligence isn't available on this Mac")
        }
        #endif
        let original = "can you send me the report by friday, i need it for the client call"
        let keyboard = launchKeyboard(prefill: original)
        bringFieldAboveKeyboard(keyboard)
        tapElement(keyboard, "keyboard.more")
        demoPause(1)
        tapElement(keyboard, "keyboard.more.writingTools")
        XCTAssertNotNil(frame(keyboard, "keyboard.writing.target"), "the sentence to rewrite")
        tapElement(keyboard, "keyboard.writing.professional", wait: 0.3)
        let deadline = Date().addingTimeInterval(12)
        while !keyboard.element("keyboard.writing.result").exists, Date() < deadline { Thread.sleep(forTimeInterval: 0.3) }
        keyboard.screenshot("writing-tools-result")
        demoPause(2)
        XCTAssertEqual(keyboard.value, original, "nothing changes until Use this")
        tapElement(keyboard, "keyboard.writing.use")
        XCTAssertNotEqual(keyboard.value, original, "Use this replaced the sentence")
        XCTAssertTrue(keyboard.waitForKeys(), "the keys come back")
        keyboard.screenshot("writing-tools-used")
        demoPause(2)
        tapElement(keyboard, "keyboard.notice") // "Replaced · Undo"
        XCTAssertEqual(keyboard.value, original, "Undo puts the sentence back")
        demoPause(1)
    }

    /// ••• › Scan Text opens the photo picker inside the keyboard; a picked photo's lines show to tap and insert
    /// (or "No text found" for a photo without text). The simulator's library may be empty: then it is skipped.
    func testLiveScanTextOpensThePickerAndReadsAPhoto() throws {
        let keyboard = launchKeyboard(prefill: "Note: ")
        bringFieldAboveKeyboard(keyboard)
        tapElement(keyboard, "keyboard.more")
        tapElement(keyboard, "keyboard.more.scanText", wait: 4)
        keyboard.screenshot("photo-picker")
        demoPause()
        // The picker's photos (its own process, shown in the keyboard).
        // A grid cell ("Photo, <date>"), not the sidebar's "Photos" (the unfolded Duo's picker has a sidebar).
        let photo = keyboard.app.descendants(matching: .image)
            .matching(NSPredicate(format: "identifier == 'PXGGridLayout-Info' AND label BEGINSWITH 'Photo,'")).firstMatch
        let cell = photo.exists ? photo : keyboard.app.cells.firstMatch
        guard cell.waitForExistence(timeout: 5) else {
            keyboard.app.buttons["Cancel"].firstMatch.tap()
            throw XCTSkip("no photo to pick in this simulator's library")
        }
        // The closed Duo reports the picker's cells in the picker's own coordinates, with no point XCUITest can tap
        // (the picker itself shows and works there): the picking step is skipped on it.
        if keyboard.configuration == .duoClosed {
            throw XCTSkip("the photo picker opened, but XCUITest can't tap inside it on the closed Duo")
        }
        cell.tap()
        let results = Date().addingTimeInterval(10)
        var lineFrame: CGRect?
        var message = false
        while Date() < results, lineFrame == nil, !message {
            lineFrame = KeyboardFrames.read(keyboard.app)?.elements["keyboard.scan.line.0"]
            message = keyboard.element("keyboard.panel.message").exists
            Thread.sleep(forTimeInterval: 0.4)
        }
        keyboard.screenshot("scan-results")
        demoPause()
        XCTAssertTrue(lineFrame != nil || message, "the lines found, or why there are none")
        guard lineFrame != nil else {
            tapElement(keyboard, "keyboard.panel.close")
            return
        }
        // Two lines when there are (the demo note's street and city), else the one.
        if KeyboardFrames.read(keyboard.app)?.elements["keyboard.scan.line.2"] != nil {
            tapElement(keyboard, "keyboard.scan.line.1")
            tapElement(keyboard, "keyboard.scan.line.2")
        } else {
            tapElement(keyboard, "keyboard.scan.line.0")
        }
        keyboard.screenshot("scan-selected")
        demoPause()
        tapElement(keyboard, "keyboard.scan.insert")
        demoPause(2)
        XCTAssertGreaterThan(keyboard.value.count, "Note: ".count, "the chosen line was typed: '\(keyboard.value)'")
        XCTAssertTrue(keyboard.waitForKeys(), "the keys come back")
    }
}
