import XCTest

/// My Words and Learn From My Fixes, end to end: the app's pages, and a dictated word the user fixes twice, which
/// the next dictation then spells their way. The dictation part needs the fake recording session that inserts its
/// caption on ✓ (Debug builds; scripts/verify.sh turns it on in the App Group):
/// `debug.syntheticDictationStyle = scribble`, `debug.syntheticCaption = <text>`, `debug.syntheticInsertCaption = 1`.
final class MyWordsUITests: XCTestCase {
    override func setUpWithError() throws {
        continueAfterFailure = false
        DuoPosture.applyRequested()
    }

    private func openPage(_ page: String) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = ["--skip-onboarding", "--open-page", page]
        app.launch()
        return app
    }

    /// Deletes everything Aere learned on this simulator (so each run starts the same).
    private func deleteLearnedFixes() {
        let app = openPage("learned")
        XCTAssertTrue(app.descendants(matching: .any)["toggle.learnFromFixes"].waitForExistence(timeout: 6))
        let deleteAll = app.buttons["learned.deleteAll"]
        if deleteAll.exists {
            deleteAll.tap()
        }
        app.terminate()
    }

    func testMyWordsPageAddsAndDeletesAWord() throws {
        let app = openPage("myWords")
        let field = app.textFields["myWords.newWord"]
        XCTAssertTrue(field.waitForExistence(timeout: 6), "My Words page")
        field.tap()
        let keyboard = LiveKeyboard(app: app, test: self)
        guard keyboard.waitForKeys() else { throw XCTSkip("The Aere keyboard isn't the active keyboard (scripts/prepare-sim.sh)") }
        keyboard.type("zorblat")
        app.buttons["myWords.addWord"].tap()
        let row = app.descendants(matching: .any)["myWords.term.zorblat"]
        XCTAssertTrue(row.waitForExistence(timeout: 3), "The word is listed")
        keyboard.screenshot("my-words-page")
        app.buttons["myWords.term.zorblat.delete"].tap()
        XCTAssertTrue(row.waitForNonExistence(timeout: 3), "Deleted")
    }

    func testHistoryAndLearnedPagesOpen() {
        let history = openPage("history")
        XCTAssertTrue(history.descendants(matching: .any)["toggle.dictationHistory"].waitForExistence(timeout: 6))
        LiveKeyboard(app: history, test: self).screenshot("history-page")
        history.terminate()
        let learned = openPage("learned")
        XCTAssertTrue(learned.descendants(matching: .any)["toggle.learnFromFixes"].waitForExistence(timeout: 6))
        LiveKeyboard(app: learned, test: self).screenshot("learned-page")
    }

    func testAFixMadeTwiceIsAppliedToTheNextDictation() throws {
        deleteLearnedFixes()
        let keyboard = LiveKeyboard.launch(self, prefill: "Go")
        let language = keyboard.element("keyboard.dictation.languageChip").firstMatch
        guard language.waitForExistence(timeout: 4) else {
            throw XCTSkip("Needs the fake dictation session that inserts its caption (scripts/verify.sh)")
        }

        /// ✓ sits right of the language chip.
        func confirm() {
            XCTAssertTrue(language.waitForExistence(timeout: 4), "the fake recording session")
            let chip = language.frame
            let view = KeyboardFrames.read(keyboard.app)?.view ?? chip
            keyboard.tap(CGPoint(x: (chip.maxX + view.maxX) / 2, y: chip.midY), wait: 1)
        }

        /// The mic starts the fake session again (Debug, with debug.syntheticInsertCaption). The keyboard stays up, so
        /// the cursor stays at the end of the text.
        func dictateAgain() {
            let mic = keyboard.element("keyboard.dictation").firstMatch
            XCTAssertTrue(mic.waitForExistence(timeout: 4), "the bar's mic")
            keyboard.tap(CGPoint(x: mic.frame.midX, y: mic.frame.midY), wait: 1)
        }

        // Bring the field up above the keyboard (screenshots and the demo recording): drag the page up from above
        // the keyboard. Dragging up never closes the keyboard.
        let page = keyboard.app.windows.firstMatch
        page.coordinate(withNormalizedOffset: CGVector(dx: 0.04, dy: 0.42))
            .press(forDuration: 0.05, thenDragTo: page.coordinate(withNormalizedOffset: CGVector(dx: 0.04, dy: 0.12)),
                   withVelocity: .slow, thenHoldForDuration: 0.3)
        Thread.sleep(forTimeInterval: 0.5)

        confirm()
        let first = keyboard.value
        guard first.hasPrefix("Go "), let word = first.split(separator: " ").last.map(String.init), word.count > 2 else {
            return XCTFail("✓ must insert the caption (debug.syntheticInsertCaption): \(first)")
        }
        let caption = String(first.dropFirst(3))
        // The fix: TEST_RUNNER_WORDS_FIX=<word> retypes the last word that way (the demo recording: "air" → "Aere"),
        // otherwise an "s" is added to it.
        let fix = ProcessInfo.processInfo.environment["WORDS_FIX"]
        let fixedCaption = fix.map { String(caption.dropLast(word.count)) + $0 } ?? caption + "s"
        func makeTheFix() {
            guard let fix else { return keyboard.type("s") }
            for _ in 0..<word.count { keyboard.tapKey("delete", wait: 0.2) }
            if fix.first?.isUppercase == true { keyboard.tapKey("shift", wait: 0.2) }
            keyboard.type(fix.lowercased())
        }
        // Fix the last dictated word the same way twice.
        for round in 1...2 {
            makeTheFix()
            XCTAssertTrue(keyboard.value.hasSuffix(fixedCaption), "round \(round): the fix is typed: \(keyboard.value)")
            dictateAgain()
            if round == 1 {
                confirm()
                XCTAssertTrue(keyboard.value.hasSuffix(fixedCaption + " " + caption),
                              "round 2: dictated as heard again (seen once is not learned): \(keyboard.value)")
            }
        }
        // Starting the third dictation settles the second: the fix is learned and applied right away.
        confirm()
        keyboard.screenshot("learned-fix-applied")
        XCTAssertEqual(keyboard.value, "Go " + Array(repeating: fixedCaption, count: 3).joined(separator: " "),
                       "the learned fix is applied to the third dictation")

        // The app lists it; delete it again.
        keyboard.dismiss()
        keyboard.app.terminate()
        let app = openPage("learned")
        let row = app.descendants(matching: .any)["learned.\(word.lowercased())"]
        XCTAssertTrue(row.waitForExistence(timeout: 6), "What Aere Learned lists \(word) → \(fixedCaption)")
        LiveKeyboard(app: app, test: self).screenshot("learned-page-with-fix")
        app.buttons["learned.deleteAll"].tap()
        XCTAssertTrue(row.waitForNonExistence(timeout: 3))
    }
}
