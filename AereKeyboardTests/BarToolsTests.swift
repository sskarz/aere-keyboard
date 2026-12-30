import PhotosUI
import UIKit
import UniformTypeIdentifiers
import XCTest

// Bar tools: clipboard v2, ✨ Fix and the writing tools, Scan Text, the ••• menu (BarTools.swift and friends).

final class SentenceFinderTests: XCTestCase {
    func testEndedSentenceAfterPunctuationOrReturn() {
        XCTAssertEqual(SentenceFinder.endedSentence(in: "Hello there. How are you? "),
                       RewriteTarget(text: "How are you?", trailing: " "))
        XCTAssertEqual(SentenceFinder.endedSentence(in: "I think so."), RewriteTarget(text: "I think so.", trailing: ""))
        XCTAssertEqual(SentenceFinder.endedSentence(in: "Dear Sam,\nsee you soon\n"),
                       RewriteTarget(text: "see you soon", trailing: "\n"))
        XCTAssertEqual(SentenceFinder.endedSentence(in: "He said \"go.\" "), RewriteTarget(text: "He said \"go.\"", trailing: " "))
        XCTAssertNil(SentenceFinder.endedSentence(in: "Hello there"))
        XCTAssertNil(SentenceFinder.endedSentence(in: "Hello there. How are "))
        XCTAssertNil(SentenceFinder.endedSentence(in: "   "))
    }

    func testCurrentSentenceIsTheOneBeingTyped() {
        XCTAssertEqual(SentenceFinder.currentSentence(in: "Done. I am typing this")?.text, "I am typing this")
        XCTAssertEqual(SentenceFinder.currentSentence(in: "Done. I am typing this ")?.trailing, " ")
        XCTAssertEqual(SentenceFinder.currentSentence(in: "First. Second one. ")?.text, "Second one.")
        XCTAssertNil(SentenceFinder.currentSentence(in: ""))
    }
}

final class ProofreadPrecheckTests: XCTestCase {
    private func issues(_ sentence: String, flagged: [String] = [], known: Set<String> = []) -> Int {
        ProofreadPrecheck.issueCount(in: sentence, spellCheck: { _ in flagged }, isKnownWord: { known.contains($0.lowercased()) })
    }

    func testFlagsMisspellingsSlipsAndDoubledWords() {
        XCTAssertEqual(issues("The meating is at noon.", flagged: ["meating"]), 1)
        XCTAssertEqual(issues("We should of left earlier."), 1, "a slip no spell checker flags")
        XCTAssertEqual(issues("I saw the the dog today."), 1, "a doubled word")
        XCTAssertEqual(issues("teh cat sat down."), 1, "a misspelling a chat dictionary might know")
    }

    func testIgnoresNamesKnownWordsAndShortText() {
        XCTAssertEqual(issues("I met Anaya at the park.", flagged: ["Anaya"]), 0, "a capitalised name mid-sentence")
        XCTAssertEqual(issues("We are gonna be late.", flagged: ["gonna"], known: ["gonna"]), 0, "the keyboard knows it")
        XCTAssertEqual(issues("Ok tehn.", flagged: ["tehn"]), 0, "two words: too short to judge")
        XCTAssertEqual(issues("That that is is fine.", flagged: []), 1, "only the doubled 'is' counts")
        XCTAssertEqual(issues("The meeting went well today."), 0)
    }

    func testUITextCheckerFindsAMisspelling() {
        let words = ProofreadPrecheck.misspelledWords("The meating is tommorow at noon.", checker: UITextChecker(),
                                                     language: "en_US")
        XCTAssertTrue(words.contains("meating") || words.contains("tommorow"), "\(words)")
    }
}

final class WritingToolsValidationTests: XCTestCase {
    func testTidiesTheAnswer() {
        XCTAssertEqual(WritingToolsEngine.validate("\"The meeting is tomorrow.\"", input: "teh meeting is tommorow.", tool: .proofread),
                       "The meeting is tomorrow.")
        XCTAssertEqual(WritingToolsEngine.validate("Here is the edited text: Hi there.", input: "hi ther.", tool: .proofread),
                       "Hi there.")
        XCTAssertEqual(WritingToolsEngine.validate("See you soon", input: "see you son.", tool: .proofread), "See you soon.",
                       "keeps the sentence end the user typed")
    }

    func testRejectsRefusalsAndRunaways() {
        XCTAssertNil(WritingToolsEngine.validate("I'm sorry, but I can't help with that.", input: "fix this pls.", tool: .proofread))
        XCTAssertNil(WritingToolsEngine.validate("", input: "hello.", tool: .shorten))
        XCTAssertNil(WritingToolsEngine.validate(String(repeating: "word ", count: 80), input: "short text.", tool: .friendlier))
    }

    /// The real model (skipped where Apple Intelligence isn't available, e.g. most simulators).
    func testLiveProofreadAndTones() async throws {
        try XCTSkipUnless(DictationCleaner.availability == .available, "Apple Intelligence is not available here")
        let input = "teh meeting is tommorow at noon, dont be late."
        let start = Date()
        let fixed = try await runOrSkip(.proofread, on: input)
        print("[LiveWritingTools] proofread \(String(format: "%.2f", Date().timeIntervalSince(start)))s: \(fixed)")
        XCTAssertTrue(fixed.lowercased().contains("tomorrow"), fixed)
        XCTAssertFalse(fixed.contains("teh"), fixed)
        for tool in [WritingTool.shorten, .friendlier, .professional, .emojify] {
            let t0 = Date()
            let out = try await runOrSkip(tool, on: "can you send me the report by friday, i need it for the client call")
            print("[LiveWritingTools] \(tool.rawValue) \(String(format: "%.2f", Date().timeIntervalSince(t0)))s: \(out)")
            XCTAssertFalse(out.isEmpty)
        }
    }

    /// The model reports `.available` on a fresh simulator that hasn't fetched the Foundation Models assets yet, then
    /// fails the request (LanguageModelError -1, "no underlying assets"): that's a missing model, not a failure.
    private func runOrSkip(_ tool: WritingTool, on text: String) async throws -> String {
        do {
            return try await WritingToolsEngine.run(tool, on: text)
        } catch {
            if Self.isMissingModelAssets(error) {
                throw XCTSkip("The Foundation Models assets aren't on this device yet: \(error)")
            }
            throw error
        }
    }

    static func isMissingModelAssets(_ error: Error) -> Bool {
        let ns = error as NSError
        let text = "\(error) \(ns.localizedDescription) \(ns.userInfo)".lowercased()
        return text.contains("underlying assets") || (ns.domain.lowercased().contains("languagemodel") && ns.code == -1)
    }

    func testMissingModelAssetsIsRecognised() {
        let missing = NSError(domain: "FoundationModels.LanguageModelError", code: -1,
                              userInfo: [NSLocalizedDescriptionKey: "There are no underlying assets"])
        XCTAssertTrue(Self.isMissingModelAssets(missing))
        XCTAssertFalse(Self.isMissingModelAssets(WritingToolsError.rejected))
    }

    func testUndoRecordNeedsTheReplacementStillThere() {
        let record = TextReplacementRecord(original: "teh cat.", replacement: "The cat.", trailing: " ", source: .sentence)
        XCTAssertTrue(record.canUndo(contextBefore: "Hi. The cat. "))
        XCTAssertFalse(record.canUndo(contextBefore: "Hi. The cat. And"))
    }
}

final class ClipboardPartsTests: XCTestCase {
    func testExtractsTheTappedPart() {
        let text = "Call Sam on (415) 555-0199 or email sam@example.com, see https://example.com/menu at 1 Infinite Loop, Cupertino, CA 95014"
        XCTAssertEqual(ClipPart.extract(.phone, from: text), "(415) 555-0199")
        XCTAssertEqual(ClipPart.extract(.email, from: text), "sam@example.com")
        XCTAssertEqual(ClipPart.extract(.link, from: text), "https://example.com/menu")
        XCTAssertNotNil(ClipPart.extract(.address, from: text))
        XCTAssertNil(ClipPart.extract(.phone, from: "no numbers here"))
    }

    func testPreferredPartAndLabels() {
        XCTAssertEqual(ClipPart.preferred([.address, .phone]), .phone)
        XCTAssertNil(ClipPart.preferred([]))
        XCTAssertEqual(ClipboardChipLabel.pasteTitle(preview: nil), "Paste")
        XCTAssertEqual(ClipboardChipLabel.pasteTitle(preview: "Meet at the café on Main Street"), "Meet at the café on…")
        XCTAssertEqual(ClipboardChipLabel.short("two\nlines"), "two lines")
    }

    func testConcealedTypesAreSecret() {
        XCTAssertTrue(ClipboardSafety.isConcealed(types: ["public.utf8-plain-text", "org.nspasteboard.ConcealedType"]))
        XCTAssertTrue(ClipboardSafety.isConcealed(types: ["org.nspasteboard.TransientType"]))
        XCTAssertTrue(ClipboardSafety.isConcealed(types: ["com.apple.uikit.pasteboard-concealed"]))
        XCTAssertFalse(ClipboardSafety.isConcealed(types: ["public.utf8-plain-text"]))
    }
}

final class ClipboardHistoryStoreTests: XCTestCase {
    private var url: URL!

    override func setUp() {
        super.setUp()
        url = FileManager.default.temporaryDirectory.appendingPathComponent("clips-\(UUID().uuidString).json")
    }

    override func tearDown() {
        try? FileManager.default.removeItem(at: url)
        super.tearDown()
    }

    func testRecordsPinsAndExpiresUnpinnedAfterAnHour() {
        let start = Date(timeIntervalSince1970: 1_000_000)
        let store = ClipboardHistoryStore(url: url, now: start)
        XCTAssertTrue(store.record("first", now: start))
        XCTAssertTrue(store.record("second", now: start.addingTimeInterval(10)))
        XCTAssertFalse(store.record("   ", now: start), "blank copies aren't kept")
        XCTAssertEqual(store.sortedItems.map(\.text), ["second", "first"])
        store.setPinned(store.items.first { $0.text == "first" }!.id, true, now: start)
        XCTAssertEqual(store.sortedItems.map(\.text), ["first", "second"], "pinned first")

        let later = ClipboardHistoryStore(url: url, now: start.addingTimeInterval(3700))
        XCTAssertEqual(later.sortedItems.map(\.text), ["first"], "the unpinned clip went after an hour; the pin stayed")
    }

    func testSameTextMovesToTheTopAndTheListIsCapped() {
        let now = Date()
        let store = ClipboardHistoryStore(url: url, now: now)
        for i in 0..<(ClipboardHistoryStore.maxItems + 5) { store.record("clip \(i)", now: now.addingTimeInterval(Double(i))) }
        XCTAssertEqual(store.items.count, ClipboardHistoryStore.maxItems)
        store.record("clip 10", now: now.addingTimeInterval(100))
        XCTAssertEqual(store.sortedItems.first?.text, "clip 10")
        XCTAssertEqual(store.items.filter { $0.text == "clip 10" }.count, 1)
        store.removeAll()
        XCTAssertFalse(FileManager.default.fileExists(atPath: url.path), "an empty history leaves no file")
    }
}

final class ClipboardChipTests: XCTestCase {
    private func input(_ context: String, role: FieldRole = .standard, clipboard: ClipboardOffer?) -> SmartChips.Input {
        SmartChips.Input(contextBefore: context, role: role, clipboard: clipboard, now: Date(timeIntervalSince1970: 1000))
    }

    func testFreshTextCopyGetsAPasteChipAndAPartChip() {
        let offer = ClipboardOffer(kind: .text, changeCount: 3, detectedAt: Date(timeIntervalSince1970: 990), parts: [.phone])
        let chips = SmartChips.pasteChips(input("call ", clipboard: offer))
        XCTAssertEqual(chips.map(\.text), ["Paste", "Number"])
        XCTAssertEqual(chips.map(\.kind), [.chip(.paste(.text)), .chip(.paste(.part(.phone)))])
        XCTAssertEqual(SmartChips.pasteChips(input("cal", clipboard: offer)), [], "not mid-word")
        XCTAssertEqual(SmartChips.pasteChips(input("", role: .password, clipboard: offer)), [], "never in password fields")
        let stale = ClipboardOffer(kind: .text, changeCount: 3, detectedAt: Date(timeIntervalSince1970: 0))
        XCTAssertEqual(SmartChips.pasteChips(input("", clipboard: stale)), [], "only for two minutes after the copy")
    }

    func testAereOwnCopyShowsItsStart() {
        let offer = ClipboardOffer(kind: .text, changeCount: 3, detectedAt: Date(timeIntervalSince1970: 995),
                                   preview: "Dinner at 8 at Nopa on Divisadero")
        XCTAssertEqual(SmartChips.pasteChip(input("", clipboard: offer))?.text, "Dinner at 8 at Nopa…")
    }

    func testDecorateKeepsAPredictionNextToTheClipboardChips() {
        let offer = ClipboardOffer(kind: .text, changeCount: 3, detectedAt: Date(timeIntervalSince1970: 990), parts: [.link])
        let preds = [TextSuggestion(text: "I", kind: .prediction), TextSuggestion(text: "the", kind: .prediction),
                     TextSuggestion(text: "we", kind: .prediction)]
        let result = SmartChips.decorate(preds, input("ok ", clipboard: offer))
        XCTAssertEqual(result.map(\.text), ["Paste", "Link", "I"])
    }
}

final class ScannedTextTests: XCTestCase {
    func testLinesAndInsertion() {
        XCTAssertEqual(ScannedText.lines(fromTranscript: "CALL 555 0199\n\n  TODAY  \n"), ["CALL 555 0199", "TODAY"])
        XCTAssertEqual(ScannedText.insertion(["1 Infinite Loop", "Cupertino, CA"]), "1 Infinite Loop Cupertino, CA",
                       "never a return (it would send in a chat field)")
        XCTAssertEqual(ScannedText(lines: ["b"], codes: ["https://a.example"]).all, ["https://a.example", "b"])
    }

    @MainActor
    func testImageAnalyzerReadsARenderedImage() async throws {
        guard PhotoTextScanner.isSupported else { throw XCTSkip("ImageAnalyzer isn't supported here") }
        let size = CGSize(width: 900, height: 300)
        let image = UIGraphicsImageRenderer(size: size).image { ctx in
            UIColor.white.setFill()
            ctx.fill(CGRect(origin: .zero, size: size))
            ("CALL 555 0199 TODAY" as NSString).draw(at: CGPoint(x: 40, y: 110), withAttributes: [
                .font: UIFont.boldSystemFont(ofSize: 64), .foregroundColor: UIColor.black])
        }
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("scan-\(UUID().uuidString).png")
        try image.pngData()!.write(to: url)
        defer { try? FileManager.default.removeItem(at: url) }
        let cg = try XCTUnwrap(PhotoTextScanner.downsampledImage(at: url, maxPixelSize: 600))
        XCTAssertLessThanOrEqual(max(cg.width, cg.height), 600, "shrunk before analysis")
        let result = await PhotoTextScanner.analyze(try XCTUnwrap(PhotoTextScanner.downsampledImage(at: url, maxPixelSize: 2400)))
        guard case .success(let scanned) = result else { return XCTFail("\(result)") }
        XCTAssertTrue(scanned.all.joined(separator: " ").contains("555"), "\(scanned)")
    }
}

/// Which of the picker's answers count. The photos come from providers of our own: `PHPickerResult` can't be made in a test.
@MainActor
final class PhotoTextScannerTests: XCTestCase {
    private var scanner: PhotoTextScanner!
    private var readings = 0
    private var results: [Result<ScannedText, PhotoTextScanError>?] = []
    private var visible: [Bool] = []
    private var photo: URL!

    override func setUp() async throws {
        scanner = PhotoTextScanner()
        scanner.onReading = { [unowned self] in readings += 1 }
        scanner.onResult = { [unowned self] in results.append($0) }
        scanner.onPickerVisible = { [unowned self] in visible.append($0) }
        photo = FileManager.default.temporaryDirectory.appendingPathComponent("pick-\(UUID().uuidString).png")
        let image = UIGraphicsImageRenderer(size: CGSize(width: 60, height: 40)).image { $0.fill(CGRect(x: 0, y: 0, width: 60, height: 40)) }
        try XCTUnwrap(image.pngData()).write(to: photo)
    }

    override func tearDown() async throws { try? FileManager.default.removeItem(at: photo) }

    private func open() throws -> PHPickerViewController {
        scanner.present(from: UIViewController())
        return try XCTUnwrap(scanner.picker)
    }

    private func provider() throws -> NSItemProvider { try XCTUnwrap(NSItemProvider(contentsOf: photo)) }

    /// A photo that arrives only when the test says so (one still coming from iCloud).
    private func pickSlowPhoto() async throws -> () -> Void {
        let provider = NSItemProvider()
        let asked = expectation(description: "the photo is asked for")
        var finish: ((URL?, Bool, Error?) -> Void)?
        provider.registerFileRepresentation(forTypeIdentifier: UTType.png.identifier, visibility: .all) { done in
            DispatchQueue.main.async {
                finish = done
                asked.fulfill()
            }
            return nil
        }
        scanner.picked(provider, in: try open())
        await fulfillment(of: [asked], timeout: 5)
        return { [photo] in finish?(photo, false, nil) }
    }

    private func waitForResults(_ count: Int) async throws {
        for _ in 0..<100 where results.count < count { try await Task.sleep(for: .milliseconds(100)) }
        try await Task.sleep(for: .milliseconds(700)) // and none after it
        XCTAssertEqual(results.count, count)
    }

    func testOnlyTheFirstTapOnAPhotoCounts() async throws {
        let picker = try open()
        for _ in 0..<7 { scanner.picked(try provider(), in: picker) }
        XCTAssertEqual(readings, 1)
        XCTAssertEqual(visible, [true, false])
        try await waitForResults(1)
    }

    func testCancelAnswersOnce() async throws {
        let picker = try open()
        for _ in 0..<2 { scanner.picked(nil, in: picker) }
        XCTAssertEqual(readings, 0)
        try await waitForResults(1)
        XCTAssertNil(try XCTUnwrap(results.first), "cancelled, not a failure")
    }

    func testAPhotoPickedAfterThePickerWasClosedIsIgnoredAndTheNextPickerWorks() async throws {
        let old = try open()
        scanner.dismissPicker()
        scanner.picked(try provider(), in: old)
        XCTAssertEqual(readings, 0)
        let new = try open()
        scanner.picked(try provider(), in: old) // a late tap on the old one
        XCTAssertEqual(readings, 0)
        scanner.picked(try provider(), in: new)
        XCTAssertEqual(readings, 1)
        try await waitForResults(1)
    }

    /// The other half of the two tests below: the slow photo does count while its scan is the current one.
    func testASlowPhotoIsReadWhenItArrives() async throws {
        let arrive = try await pickSlowPhoto()
        XCTAssertEqual(results.count, 0)
        arrive()
        try await waitForResults(1)
    }

    func testANewScanDropsThePhotoStillBeingRead() async throws {
        let arrive = try await pickSlowPhoto()
        let new = try open()
        arrive()
        try await waitForResults(0)
        scanner.picked(try provider(), in: new)
        XCTAssertEqual(readings, 2)
        try await waitForResults(1)
    }

    func testClosingTheKeyboardDropsThePhotoStillBeingRead() async throws {
        let arrive = try await pickSlowPhoto()
        scanner.dismissPicker()
        arrive()
        try await waitForResults(0)
        XCTAssertEqual(visible, [true, false], "the picker was gone already")
    }
}

@MainActor
final class BarToolsViewModelTests: XCTestCase {
    private var text = ""
    private var selected: String?
    private var vm: KeyboardViewModel!

    override func setUp() async throws {
        try await super.setUp()
        text = ""
        selected = nil
        AppGroupConfig.clipboardChipEnabled = true
        AppGroupConfig.proofreadEnabled = true
        AppGroupConfig.defaults.set("{fix}", forKey: WritingToolsEngine.debugFakeResultKey)
        vm = KeyboardViewModel()
        vm.insertTextHandler = { [unowned self] in
            if self.selected != nil { self.selected = nil } // inserting replaces the selection (not in `text`)
            self.text.append($0)
        }
        vm.deleteBackwardHandler = { [unowned self] in if !self.text.isEmpty { self.text.removeLast() } }
        vm.documentContextBeforeInputProvider = { [unowned self] in self.text }
        vm.documentContextAfterInputProvider = { "" }
        vm.hasTextProvider = { [unowned self] in !self.text.isEmpty }
        vm.barTools.selectedTextProvider = { [unowned self] in self.selected }
        vm.refreshState(hasFullAccess: true, needsInputModeSwitchKey: true, traits: FieldTraits())
    }

    override func tearDown() async throws {
        AppGroupConfig.defaults.removeObject(forKey: WritingToolsEngine.debugFakeResultKey)
        vm.closeBarPanel()
        vm = nil
        try await super.tearDown()
    }

    private func waitFor(_ what: String, timeout: TimeInterval = 4, _ condition: () -> Bool) async {
        let deadline = Date().addingTimeInterval(timeout)
        while !condition(), Date() < deadline { try? await Task.sleep(nanoseconds: 30_000_000) }
        XCTAssertTrue(condition(), what)
    }

    private var fixChip: TextSuggestion? {
        vm.suggestions.first { if case .chip(.proofread) = $0.kind { return true } else { return false } }
    }

    func testFixChipAppearsAfterAFlawedSentenceAndReplacesItWithUndo() async throws {
        text = "Hi Sam. teh meeting is tommorow at noon. "
        vm.refreshSuggestionsImmediate()
        await waitFor("✨ Fix shows after the sentence with mistakes") { fixChip != nil }
        XCTAssertEqual(vm.suggestions.first.map { KeyboardView.isFixChip($0) }, true, "in the first slot")
        vm.applySuggestion(try XCTUnwrap(fixChip))
        await waitFor("the sentence is replaced") { text == "Hi Sam. The meeting is tomorrow at noon. " }
        XCTAssertEqual(vm.barNotice?.action, .undoReplacement)
        vm.performBarNoticeAction()
        XCTAssertEqual(text, "Hi Sam. teh meeting is tommorow at noon. ", "Undo puts the original back")
        vm.refreshSuggestionsImmediate()
        try await Task.sleep(nanoseconds: 500_000_000)
        XCTAssertNil(fixChip, "no second offer for the sentence just restored")
    }

    func testNoFixChipForCleanTextPasswordsOrWhenOff() async throws {
        text = "The meeting went well today. "
        vm.refreshSuggestionsImmediate()
        try await Task.sleep(nanoseconds: 600_000_000)
        XCTAssertNil(fixChip, "nothing looks wrong")

        AppGroupConfig.proofreadEnabled = false
        text = "teh meeting is tommorow. "
        vm.refreshSuggestionsImmediate()
        try await Task.sleep(nanoseconds: 600_000_000)
        XCTAssertNil(fixChip, "setting off")
        AppGroupConfig.proofreadEnabled = true

        vm.barTools.grammarCheckingDeclined = true
        text = "teh dog is tommorow. "
        vm.refreshSuggestionsImmediate()
        try await Task.sleep(nanoseconds: 600_000_000)
        XCTAssertNil(fixChip, "the field said grammarCheckingType = .no")
    }

    func testWritingToolReplacesTheSelection() async throws {
        text = "Notes: "
        selected = "teh plan is wierd"
        vm.openWritingTools()
        XCTAssertEqual(vm.barTools.panel, .writingTools)
        XCTAssertEqual(vm.barTools.writingTarget, RewriteTarget(text: "teh plan is wierd", source: .selection))
        vm.runWritingTool(.proofread)
        vm.runWritingTool(.shorten) // tapping another style cancels the first
        await waitFor("the result arrives") { vm.barTools.writingResult != nil }
        XCTAssertEqual(vm.barTools.writingTool, .shorten)
        vm.useWritingResult()
        XCTAssertNil(vm.barTools.panel, "Use this closes the panel")
        XCTAssertEqual(text, "Notes: The plan is weird")
        XCTAssertEqual(vm.barNotice?.actionTitle, "Undo")
    }

    func testPasteChipReadsOnlyOnTapAndPartChipPastesThePart() throws {
        var reads = 0
        vm.readClipboardHandler = { reads += 1; return "Call me on (415) 555-0199 tonight" }
        text = "ok "
        vm.setClipboardOffer(ClipboardOffer(kind: .text, changeCount: 41, detectedAt: Date(), parts: [.phone]))
        XCTAssertEqual(reads, 0, "detecting never reads")
        let part = try XCTUnwrap(vm.suggestions.first { $0.kind == .chip(.paste(.part(.phone))) })
        vm.applySuggestion(part)
        XCTAssertEqual(reads, 1)
        XCTAssertEqual(text, "ok (415) 555-0199")
        XCTAssertEqual(vm.barTools.recentPaste, "Call me on (415) 555-0199 tonight", "offered for pinning, in memory only")
    }

    func testConcealedCopyIsNeverKept() throws {
        vm.readClipboardHandler = { "hunter2-secret" }
        vm.barTools.clipboardConcealed = true
        text = ""
        vm.setClipboardOffer(ClipboardOffer(kind: .text, changeCount: 42, detectedAt: Date()))
        let chip = try XCTUnwrap(vm.suggestions.first { $0.kind == .chip(.paste(.text)) })
        vm.applySuggestion(chip)
        XCTAssertNil(vm.barTools.recentPaste)
    }

    func testMoreMenuEntriesAndPanels() {
        let ids = vm.moreMenuEntries().map(\.id)
        XCTAssertTrue(ids.contains("numberRow"))
        XCTAssertTrue(ids.contains("clipboard"))
        XCTAssertTrue(ids.contains("writingTools"))
        XCTAssertFalse(ids.contains("split"), "Split / Full only on the unfolded keyboard")
        vm.toggleMoreMenu()
        XCTAssertEqual(vm.barTools.panel, .menu)
        XCTAssertTrue(vm.isShowingMoreMenu)
        vm.openClipboardPanel()
        XCTAssertEqual(vm.barTools.panel, .clipboard)
        XCTAssertFalse(vm.isShowingMoreMenu)
        vm.toggleMoreMenu()
        XCTAssertNil(vm.barTools.panel, "••• closes an open panel")

        vm.refreshState(hasFullAccess: true, needsInputModeSwitchKey: true, traits: FieldTraits(textContentType: .password))
        let privateIDs = vm.moreMenuEntries().map(\.id)
        XCTAssertEqual(privateIDs.filter { !$0.hasPrefix("keys.") }, ["numberRow"], "no clipboard / AI / scan in password fields")
        XCTAssertFalse(privateIDs.contains("keys.incognito"), "password fields are private already")
    }

    func testScannedLinesInsertWithASpace() {
        text = "Address:"
        vm.photoScanFinished(.success(ScannedText(lines: ["1 Infinite Loop", "Cupertino, CA"])))
        XCTAssertEqual(vm.barTools.panel, .scanText)
        vm.toggleScanLine(1)
        vm.insertScannedLines(all: false)
        XCTAssertEqual(text, "Address: Cupertino, CA")
        XCTAssertNil(vm.barTools.panel)
    }
}
