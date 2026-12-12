import UIKit
import XCTest

/// Hex's autocorrect benchmark types "githbu" and "opneai" and expects the brand; the language model holds neither as a
/// word, so there was no reading to decode to. `TextPredictionEngine.brandTypoFixes` covers a swap inside such a name.
@MainActor
final class BrandTypoTests: XCTestCase {
    private var doc: MockDocument!
    private var vm: KeyboardViewModel!

    override func setUp() async throws {
        try await super.setUp()
        AppGroupConfig.clearLearnedWords()
        AppGroupConfig.autocorrectEnabled = true
        doc = MockDocument()
        vm = KeyboardViewModel()
        vm.insertTextHandler = { [weak doc] in doc?.insert($0) }
        vm.deleteBackwardHandler = { [weak doc] in doc?.deleteBackward() }
        vm.documentContextBeforeInputProvider = { [weak doc] in doc?.before }
        vm.documentContextAfterInputProvider = { [weak doc] in doc?.after }
        vm.hasTextProvider = { [weak doc] in !(doc?.fullText.isEmpty ?? true) }
        vm.refreshState(hasFullAccess: true, needsInputModeSwitchKey: false, traits: FieldTraits(autocapitalizationType: .none))
    }

    override func tearDown() async throws {
        AppGroupConfig.clearLearnedWords()
        vm = nil; doc = nil
        try await super.tearDown()
    }

    private func typeAndSpace(_ word: String) {
        for ch in word { vm.handleCharacterTap(String(ch)) }
        vm.refreshSuggestionsImmediate()
        vm.handleSpaceTap()
    }

    func testSwappedLettersInABrandAreFixed() {
        for (typed, brand) in [("githbu", "GitHub"), ("opneai", "OpenAI"), ("yotuube", "YouTube"), ("linkedni", "LinkedIn"),
                               ("whatspap", "WhatsApp")] {
            doc.reset()
            typeAndSpace(typed)
            XCTAssertEqual(doc.before, brand + " ", "\(typed)")
        }
    }

    func testTheBrandsThemselvesAreStillCapitalisedAndLeftAlone() {
        typeAndSpace("github")
        XCTAssertEqual(doc.before, "GitHub ")
        doc.reset()
        typeAndSpace("GitHub")
        XCTAssertEqual(doc.before, "GitHub ")
    }

    /// A swap that spells a real word must never be in the table: it would rewrite what the person meant.
    func testNoBrandTypoIsARealWord() {
        let engine = TextPredictionEngine()
        for (typo, proper) in TextPredictionEngine.brandTypoFixes {
            XCTAssertFalse(engine.isKnownWord(typo), "\(typo) -> \(proper) is a word")
        }
        XCTAssertFalse(TextPredictionEngine.brandTypoFixes.isEmpty)
    }

    /// Review finding: ALL CAPS typed on purpose is left alone, like every other correction.
    func testAllCapsBrandTypoIsNotRewritten() {
        typeAndSpace("GITHBU")
        XCTAssertEqual(doc.before, "GITHBU ")
    }
}
