import UIKit
import XCTest

final class CalculatorChipTests: XCTestCase {
    func testEvaluatesArithmetic() {
        XCTAssertEqual(Calculator.evaluate("12*7.5"), 90)
        XCTAssertEqual(Calculator.evaluate("(3+4)×2"), 14)
        XCTAssertEqual(Calculator.evaluate("10÷4"), 2.5)
        XCTAssertEqual(Calculator.evaluate("2^10"), 1024)
        XCTAssertEqual(Calculator.evaluate("50%*80"), 40)
        XCTAssertEqual(Calculator.evaluate("-3+5"), 2)
        XCTAssertNil(Calculator.evaluate("1/0"))
        XCTAssertNil(Calculator.evaluate("3+"))
        XCTAssertNil(Calculator.evaluate("(3+4"))
        XCTAssertEqual(Calculator.format(90), "90")
        XCTAssertEqual(Calculator.format(2.5), "2.5")
        XCTAssertEqual(Calculator.format(1.0 / 3), "0.333333")
    }

    func testChipAtEndOfText() {
        XCTAssertEqual(SmartChips.calculatorChip("the bill is 12*7.5")?.text, "= 90")
        XCTAssertEqual(SmartChips.calculatorChip("12*7.5")?.kind, .chip(.insert(" = 90", replacing: 0, trailingSpace: false)))
        XCTAssertEqual(SmartChips.calculatorChip("12 * 7.5 =")?.kind, .chip(.insert(" 90", replacing: 0, trailingSpace: false)))
        XCTAssertEqual(SmartChips.calculatorChip("12*7.5= ")?.kind, .chip(.insert("90", replacing: 0, trailingSpace: false)))
        XCTAssertEqual(SmartChips.calculatorChip("3x4")?.text, "= 12")
        XCTAssertEqual(SmartChips.calculatorChip("10 - 3")?.text, "= 7")
    }

    func testNoChipForDatesPhonesAndPlainNumbers() {
        XCTAssertNil(SmartChips.calculatorChip("call 555-1234"))
        XCTAssertNil(SmartChips.calculatorChip("on 2024-11-21"))
        XCTAssertNil(SmartChips.calculatorChip("see you 11/21"))
        XCTAssertNil(SmartChips.calculatorChip("I have 3 cats"))
        XCTAssertNil(SmartChips.calculatorChip("box 12"))
        XCTAssertNil(SmartChips.calculatorChip("12*"))
    }

    func testUnitConversion() {
        XCTAssertEqual(SmartChips.unitChip("it's 5 km")?.text, "≈ 3.1 mi")
        XCTAssertEqual(SmartChips.unitChip("weighs 180 lbs")?.text, "≈ 81.6 kg")
        XCTAssertEqual(SmartChips.unitChip("about 72°F")?.text, "≈ 22.2°C")
        XCTAssertEqual(SmartChips.unitChip("20C")?.text, "≈ 68°F")
        XCTAssertEqual(SmartChips.unitChip("run 10 miles ")?.kind, .chip(.insert("(16.1 km)", replacing: 0, trailingSpace: false)))
        XCTAssertNil(SmartChips.unitChip("see you at 5 in"), "bare 'in' is a word, not inches")
        XCTAssertNil(SmartChips.unitChip("I'm 5 m"), "bare 'm' is skipped")
        XCTAssertNil(SmartChips.unitChip("plan B"))
        XCTAssertNil(SmartChips.unitChip("at 5 c"), "single-letter units need to touch the number")
    }
}

final class SmartChipsDecorateTests: XCTestCase {
    private let preds = [
        TextSuggestion(text: "teh", kind: .literal),
        TextSuggestion(text: "the", kind: .autocorrect),
        TextSuggestion(text: "then", kind: .prediction),
    ]

    private func input(_ context: String, role: FieldRole = .standard, info: MyInfo = MyInfo(),
                       clipboard: ClipboardOffer? = nil) -> SmartChips.Input {
        SmartChips.Input(contextBefore: context, role: role, myInfo: info, clipboard: clipboard,
                         now: Date(timeIntervalSince1970: 1000),
                         emojiLookup: EmojiSuggester(catalog: nil).emoji(for:))
    }

    func testChipTakesLeftSlotAndKeepsAutocorrect() {
        let out = SmartChips.decorate(preds, input("total 2+2"))
        XCTAssertEqual(out.map(\.text), ["= 4", "the", "then"], "the literal makes room; autocorrect stays")
    }

    func testEmailDomainCompletion() {
        var info = MyInfo()
        info.emails = ["me@work.dev"]
        let out = SmartChips.decorate(preds, input("write to sam@g", info: info))
        XCTAssertEqual(out.map(\.text), ["@gmail.com"])
        XCTAssertEqual(out.first?.kind, .chip(.insert("gmail.com", replacing: 1, trailingSpace: false)))
        let own = SmartChips.decorate([], input("sam@", info: info))
        XCTAssertEqual(own.first?.text, "@work.dev", "the user's own domains come first")
        XCTAssertNil(SmartChips.domainCompletions(for: "@everyone", ownDomains: []))
    }

    func testMyInfoChips() {
        var info = MyInfo()
        info.emails = ["sam@example.com", "sam@work.dev"]
        info.phones = ["+1 555 0100"]
        info.address = "1 Infinite Loop, Cupertino"
        XCTAssertEqual(SmartChips.decorate([], input("", role: .email, info: info)).filter(\.isChip).map(\.text),
                       ["Passwords", "sam@example.com", "sam@work.dev"])
        XCTAssertEqual(SmartChips.decorate([], input("My email is ", info: info)).map(\.text),
                       ["sam@example.com", "sam@work.dev"])
        XCTAssertEqual(SmartChips.decorate([], input("my number is", info: info)).map(\.text), ["+1 555 0100"])
        XCTAssertEqual(SmartChips.decorate([], input("My address is ", info: info)).map(\.text), ["1 Infinite Loop, Cupertino"])
        // While typing an email, only matching ones; the chip replaces the partial word.
        let typing = SmartChips.decorate([], input("sam@w", role: .standard, info: info))
        XCTAssertEqual(typing.first?.text, "@work.dev")
        let partial = SmartChips.myInfoChips(input("sam@ex", role: .email, info: info), word: "sam@ex")
        XCTAssertEqual(partial.map(\.text), ["sam@example.com"])
        XCTAssertEqual(partial.first?.kind, .chip(.insert("sam@example.com", replacing: 6, trailingSpace: false)))
    }

    func testClipboardChips() {
        let code = ClipboardOffer(kind: .code, changeCount: 4, detectedAt: Date(timeIntervalSince1970: 990))
        XCTAssertEqual(SmartChips.pasteChip(input("", role: .oneTimeCode, clipboard: code))?.text, "Paste Code")
        XCTAssertEqual(SmartChips.pasteChip(input("my code ", clipboard: code))?.text, "Paste Code", "fresh copy, start of a word")
        XCTAssertNil(SmartChips.pasteChip(input("my co", clipboard: code)), "not mid-word")
        let stale = ClipboardOffer(kind: .code, changeCount: 4, detectedAt: .distantPast)
        XCTAssertNil(SmartChips.pasteChip(input("", clipboard: stale)), "old copies only in code fields")
        XCTAssertNotNil(SmartChips.pasteChip(input("", role: .oneTimeCode, clipboard: stale)))
        XCTAssertNil(SmartChips.pasteChip(input("", role: .password, clipboard: code)), "never in password fields")
        let link = ClipboardOffer(kind: .link, changeCount: 5, detectedAt: .distantPast)
        XCTAssertEqual(SmartChips.pasteChip(input("", role: .url, clipboard: link))?.text, "Paste Link")
    }

    func testExtractsVerificationCodes() {
        XCTAssertEqual(SmartChips.extractCode("Your code is 482913."), "482913")
        XCTAssertEqual(SmartChips.extractCode("G-123 456 is your code"), "123456")
        XCTAssertEqual(SmartChips.extractCode("1234"), "1234")
        XCTAssertEqual(SmartChips.extractCode("Order 12 shipped, code 99887766"), "99887766")
        XCTAssertEqual(SmartChips.extractCode("ABC-XYZ"), "ABC-XYZ", "short non-numeric text pastes as is")
    }

    func testEmojiGoesInTheRightSlot() {
        let typing = [TextSuggestion(text: "pizza", kind: .literal), TextSuggestion(text: "pizzas", kind: .prediction)]
        let out = SmartChips.decorate(typing, input("I want pizza"))
        XCTAssertEqual(out.map(\.text), ["pizza", "pizzas", "🍕"])
        XCTAssertEqual(out.last?.kind, .chip(.insert("🍕", replacing: 5, trailingSpace: true)), "replaces the typed word")
        let after = SmartChips.decorate([TextSuggestion(text: "and", kind: .prediction), TextSuggestion(text: "is", kind: .prediction),
                                         TextSuggestion(text: "for", kind: .prediction)], input("I love "))
        XCTAssertEqual(after.last?.kind, .chip(.insert("❤️", replacing: 0, trailingSpace: true)), "after a space it's added")
        XCTAssertNil(SmartChips.decorate(preds, input("teh")).first(where: { $0.text.unicodeScalars.first?.properties.isEmoji == true && $0.isChip }),
                     "no emoji for words without one")
        let withAuto = [TextSuggestion(text: "lov", kind: .literal), TextSuggestion(text: "love", kind: .prediction),
                        TextSuggestion(text: "love", kind: .autocorrect)]
        XCTAssertEqual(SmartChips.decorate(withAuto, input("lov")).last?.kind, .autocorrect, "never hides the autocorrect")
    }

    func testPasswordsChipInLoginFields() {
        let out = SmartChips.decorate(preds, input("", role: .username))
        XCTAssertEqual(out.first?.kind, .chip(.switchKeyboard))
        XCTAssertEqual(out.count, 3)
    }

    func testEmojiTableFromCatalog() throws {
        let catalog = try XCTUnwrap(EmojiCatalog.bundledResourceURL.flatMap {
            try? EmojiCatalog(contentsOf: $0, maxEmojiVersion: EmojiVersionSupport.current)
        })
        let suggester = EmojiSuggester(catalog: catalog)
        XCTAssertEqual(suggester.emoji(for: "rocket"), "🚀")
        XCTAssertEqual(suggester.emoji(for: "Pizza"), "🍕")
        XCTAssertNil(suggester.emoji(for: "the"))
        XCTAssertNil(suggester.emoji(for: "face"))
        XCTAssertGreaterThan(suggester.count, 200)
    }
}

@MainActor
final class SmartChipsViewModelTests: XCTestCase {
    private var text = ""
    private var vm: KeyboardViewModel!

    override func setUp() async throws {
        try await super.setUp()
        text = ""
        AppGroupConfig.calculatorChipEnabled = true
        AppGroupConfig.emojiSuggestionsEnabled = true
        AppGroupConfig.clipboardChipEnabled = true
        vm = KeyboardViewModel()
        vm.insertTextHandler = { [unowned self] in self.text.append($0) }
        vm.deleteBackwardHandler = { [unowned self] in if !self.text.isEmpty { self.text.removeLast() } }
        vm.documentContextBeforeInputProvider = { [unowned self] in self.text }
        vm.documentContextAfterInputProvider = { "" }
        vm.hasTextProvider = { [unowned self] in !self.text.isEmpty }
        vm.refreshState(hasFullAccess: true, needsInputModeSwitchKey: true, traits: FieldTraits())
    }

    func testTappingCalculatorChipInsertsResult() throws {
        text = "12*7.5"
        vm.refreshSuggestionsImmediate()
        let chip = try XCTUnwrap(vm.suggestions.first(where: { $0.text == "= 90" }))
        vm.applySuggestion(chip)
        XCTAssertEqual(text, "12*7.5 = 90")
    }

    /// Owner, 2026-11-29: a copy's chip stayed in the bar. It's for pasting right after copying: the first input
    /// (typing instead) ends it, also for a later keyboard; the ••• menu's Clipboard still has it.
    func testACopysChipIsForPastingRightAway() {
        let seenBefore = AppGroupConfig.lastSeenPasteboardChange
        defer { AppGroupConfig.lastSeenPasteboardChange = seenBefore }
        func offersPaste() -> Bool { vm.suggestions.contains { $0.kind == .chip(.paste(.text)) } }
        vm.setClipboardOffer(ClipboardOffer(kind: .text, changeCount: 4242, detectedAt: Date()))
        XCTAssertTrue(offersPaste(), "right after the copy")
        vm.handleCharacterTap("h")
        vm.handleCharacterTap("i")
        vm.handleSpaceTap()
        vm.refreshSuggestionsImmediate()
        XCTAssertFalse(offersPaste(), "typed instead: not at the next word either")
        XCTAssertEqual(AppGroupConfig.lastSeenPasteboardChange, 4242, "nor by a later keyboard")
        XCTAssertLessThanOrEqual(ClipboardOffer.freshness, 60)
    }

    func testPasteCodeReadsClipboardOnlyOnTap() throws {
        var reads = 0
        vm.readClipboardHandler = { reads += 1; return "Your Keyfold code is 482913" }
        vm.refreshState(hasFullAccess: true, needsInputModeSwitchKey: true,
                        traits: FieldTraits(keyboardType: .numberPad, textContentType: .oneTimeCode))
        vm.setClipboardOffer(ClipboardOffer(kind: .code, changeCount: 7, detectedAt: Date()))
        XCTAssertEqual(reads, 0, "detecting a code never reads the clipboard")
        let chip = try XCTUnwrap(vm.autoFillCompanionChip, "Paste Code sits beside 🔑 in code fields")
        vm.applySuggestion(chip)
        XCTAssertEqual(reads, 1)
        XCTAssertEqual(text, "482913")
        XCTAssertNil(vm.clipboardOffer, "offered once per copy")
    }

    func testEmojiChipReplacesTypedWord() throws {
        text = "I want pizza"
        vm.refreshSuggestionsImmediate()
        let chip = try XCTUnwrap(vm.suggestions.first(where: { $0.text == "🍕" }))
        vm.applySuggestion(chip)
        XCTAssertEqual(text, "I want 🍕 ")
    }
}
