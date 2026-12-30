import Darwin
import UIKit
import XCTest

// "Save What You Copy" (AereKeyboard/ClipboardCapture.swift), the clips' files (Shared/ClipboardHistoryStore.swift), the
// clipboard reader and the "Save Clipboard to Aere" shortcut's logic (Aere/ClipboardSaver.swift). No test reads the
// general pasteboard: the reader is a fake, or reads a pasteboard of its own.

// MARK: - Fakes

private final class FakeReader: ClipboardReading {
    /// Answers at once with this, or keeps the question in `pending` when nil.
    var answer: ClipboardRead?
    private(set) var reads = 0
    private(set) var pending: [(ClipboardRead) -> Void] = []

    init(_ answer: ClipboardRead? = nil) { self.answer = answer }

    func readText(maxBytes: Int, completion: @escaping (ClipboardRead) -> Void) {
        reads += 1
        XCTAssertEqual(maxBytes, ClipboardHistoryStore.maxBytes)
        if let answer { completion(answer) } else { pending.append(completion) }
    }

    func finish(_ outcome: ClipboardRead.Outcome, changeCount: Int) {
        pending.removeFirst()(ClipboardRead(outcome: outcome, changeCount: changeCount))
    }
}

private func temporaryClipsURL() -> URL {
    FileManager.default.temporaryDirectory.appendingPathComponent("clips-\(UUID().uuidString).json")
}

/// Puts the clipboard settings back as they were.
private struct SavedSettings {
    private static let keys = ["bar.clipboardHistory", "bar.clipboardCapture", "bar.clipboardCapture.handledChange",
                               "bar.clipboardCapture.lastClip"]
    private let values = Self.keys.map { AppGroupConfig.defaults.object(forKey: $0) }

    func restore() {
        for (key, value) in zip(Self.keys, values) {
            if let value { AppGroupConfig.defaults.set(value, forKey: key) } else { AppGroupConfig.defaults.removeObject(forKey: key) }
        }
    }
}

// MARK: - The rules

@MainActor
final class ClipboardCaptureDecisionTests: XCTestCase {
    private var asked: [String] = []

    private func look(_ change: Int = 7, hasText: Bool = true, types: [String] = ["public.utf8-plain-text"]) -> PasteboardLook {
        PasteboardLook(changeCount: change, hasText: { self.asked.append("text"); return hasText },
                       types: { self.asked.append("types"); return types })
    }

    private func decide(_ conditions: ClipboardCapture.Conditions = .init(), look: PasteboardLook? = nil, handled: Int? = 6,
                        own: Bool = false, mayRead: Bool = true, reading: Bool = false, memory: Int = 0,
                        settled: Bool = true) -> ClipboardCapture.Decision {
        ClipboardCapture.decide(conditions, look: look ?? self.look(), handled: handled, isOwnCopy: own, mayRead: mayRead,
                                isReading: reading, availableMemory: memory, isSettled: settled)
    }

    func testANewCopyIsRead() {
        XCTAssertEqual(decide(), .read)
        XCTAssertEqual(decide(handled: nil), .read, "the first copy ever seen")
    }

    func testOffOrHandledDoesNothingAndAsksNothing() {
        XCTAssertEqual(decide(.init(isOn: false)), .nothing)
        XCTAssertEqual(decide(handled: 7), .nothing)
        XCTAssertEqual(decide(.init(isOn: false, isPrivate: true)), .nothing)
        XCTAssertEqual(asked, [], "only the change count was looked at")
    }

    func testPrivateFieldsAndIncognitoPassACopyOverForGood() {
        XCTAssertEqual(decide(.init(isPrivate: true)), .passOver)
        XCTAssertEqual(decide(.init(isIncognito: true)), .passOver)
        XCTAssertEqual(decide(.init(isPrivate: true), mayRead: false), .passOver, "also while the keyboard comes up")
        XCTAssertEqual(decide(.init(isPrivate: true, isDictating: true), reading: true), .passOver)
        XCTAssertEqual(asked, [])
    }

    /// The change count starts again when the iPhone restarts: the copy there now may be one that was passed over before.
    func testALowerCountLetsThatCopyGoUnread() {
        XCTAssertEqual(decide(handled: 8), .passOver)
        XCTAssertEqual(decide(.init(isBlank: true), handled: 500, mayRead: false), .passOver)
        XCTAssertEqual(asked, [])
        XCTAssertEqual(decide(look: look(8), handled: 7), .read, "then as usual")
    }

    func testABlankFieldWaits() {
        XCTAssertEqual(decide(.init(isBlank: true)), .later)
        XCTAssertEqual(decide(.init(isPrivate: true, isBlank: true)), .passOver)
        XCTAssertEqual(asked, [])
    }

    func testNotNow() {
        XCTAssertEqual(decide(.init(isDictating: true)), .later)
        XCTAssertEqual(decide(.init(isShown: false)), .later)
        XCTAssertEqual(decide(mayRead: false), .later, "not in the keyboard's first frames")
        XCTAssertEqual(decide(reading: true), .later, "one read at a time")
        XCTAssertEqual(asked, [])
    }

    /// Right after a copy iOS may still say that it has no text, or not show its marks.
    func testAJustMadeCopyIsOnlyDecidedWhereItsContentDoesNotMatter() {
        XCTAssertEqual(decide(settled: false), .settling)
        XCTAssertEqual(decide(look: look(hasText: false), settled: false), .settling)
        XCTAssertEqual(decide(look: look(types: ["org.nspasteboard.ConcealedType"]), settled: false), .settling)
        XCTAssertEqual(decide(.init(isOn: false), settled: false), .nothing)
        XCTAssertEqual(decide(handled: 7, settled: false), .nothing)
        XCTAssertEqual(decide(handled: 8, settled: false), .passOver)
        XCTAssertEqual(decide(.init(isPrivate: true), settled: false), .passOver)
        XCTAssertEqual(decide(.init(isIncognito: true), settled: false), .passOver)
        XCTAssertEqual(decide(own: true, settled: false), .passOver)
        XCTAssertEqual(decide(.init(isBlank: true), settled: false), .later)
        XCTAssertEqual(decide(mayRead: false, settled: false), .later)
        XCTAssertEqual(asked, [])
    }

    func testLittleMemoryWaits() {
        XCTAssertEqual(decide(memory: ClipboardCapture.memoryFloor - 1), .later)
        XCTAssertEqual(decide(memory: ClipboardCapture.memoryFloor), .read)
        XCTAssertEqual(decide(memory: 0), .read, "0: no limit (the simulator)")
    }

    func testAeresOwnCopySecretsAndPicturesAreNotRead() {
        XCTAssertEqual(decide(own: true), .passOver)
        XCTAssertEqual(asked, [])
        XCTAssertEqual(decide(look: look(types: ["public.utf8-plain-text", "org.nspasteboard.ConcealedType"])), .passOver)
        XCTAssertEqual(decide(look: look(types: ["org.nspasteboard.TransientType"])), .passOver)
        XCTAssertEqual(decide(look: look(hasText: false)), .passOver)
    }

    func testALookAsksEachThingOnce() {
        let look = look()
        _ = (look.hasText, look.hasText, look.isConcealed, look.isConcealed)
        XCTAssertEqual(asked, ["text", "types"])
    }
}

// MARK: - Reading and saving

@MainActor
final class ClipboardCaptureTests: XCTestCase {
    private var url: URL!
    private var files: ClipFiles!
    private var reader: FakeReader!
    private var capture: ClipboardCapture!
    private var conditions: ClipboardCapture.Conditions? = .init()
    private var settings: SavedSettings!
    private var time: TimeInterval = 0
    /// How often a second look was asked for.
    private var looksAsked = 0

    override func setUp() async throws {
        try await super.setUp()
        settings = SavedSettings()
        AppGroupConfig.clipboardHistoryEnabled = true
        AppGroupConfig.clipboardCaptureEnabled = true
        AppGroupConfig.clipboardCaptureHandledChange = 1
        AppGroupConfig.clipboardCaptureLastClip = nil
        AppGroupConfig.setIncognito(false)
        time = 0
        looksAsked = 0
        let url = temporaryClipsURL()
        self.url = url
        files = ClipFiles { ClipboardHistoryStore(url: url) }
        reader = FakeReader()
        capture = newCapture()
        conditions = .init()
    }

    override func tearDown() async throws {
        AppGroupConfig.setIncognito(false)
        AppGroupConfig.resetIncognitoProcessStateForTesting()
        AppGroupConfig.deleteClips(at: url)
        settings.restore()
        try await super.tearDown()
    }

    private func newCapture() -> ClipboardCapture {
        let capture = ClipboardCapture(reader: reader, files: files, availableMemory: { 0 }, clock: { [unowned self] in self.time })
        capture.conditions = { [unowned self] in self.conditions }
        capture.lookAgain = { [unowned self] delay in
            XCTAssertEqual(delay, SystemClipboardReader.settleTime)
            self.looksAsked += 1
        }
        return capture
    }

    /// One look at copy `change`.
    private func look(_ change: Int, own: Bool = false, mayRead: Bool = true, hasText: Bool = true,
                      types: [String] = ["public.utf8-plain-text"]) {
        capture.handle(PasteboardLook(changeCount: change, hasText: { hasText }, types: { types }), isOwnCopy: own, mayRead: mayRead)
    }

    private func waitForTheSecondLook() { time += SystemClipboardReader.settleTime + 0.01 }

    /// The two looks a new copy gets.
    private func copy(_ change: Int, own: Bool = false, mayRead: Bool = true) {
        look(change, own: own, mayRead: mayRead)
        waitForTheSecondLook()
        look(change, own: own, mayRead: mayRead)
    }

    /// Everything queued so far has run: the read's answer on main, then the files.
    private func settle() async {
        await withCheckedContinuation { done in DispatchQueue.main.async { done.resume() } }
        _ = await files.run { _ in }
        await withCheckedContinuation { done in DispatchQueue.main.async { done.resume() } }
    }

    private func clips() async -> [String] {
        await settle()
        return await files.run { $0.sortedItems.map(\.text) }
    }

    func testACopyIsReadOnceAndSavedUnpinned() async {
        var saves = 0
        capture.onChange = { saves += 1 }
        copy(2)
        copy(2)
        XCTAssertEqual(reader.reads, 1)
        reader.finish(.text("see you at noon"), changeCount: 2)
        let saved = await clips()
        XCTAssertEqual(saved, ["see you at noon"])
        XCTAssertEqual(saves, 1, "an open panel is told")
        let pinned = await files.run { $0.items.contains(where: \.pinned) }
        XCTAssertFalse(pinned)
        copy(2)
        XCTAssertEqual(reader.reads, 1)
    }

    // MARK: Between the two looks

    func testNothingIsReadWhenThePlaceChangesDuringTheWait() {
        let changes: [(String, Bool, (inout ClipboardCapture.Conditions) -> Void)] = [
            ("a password field", true, { $0.isPrivate = true }), ("Incognito", true, { $0.isIncognito = true }),
            ("switched off", false, { $0.isOn = false }), ("hidden", false, { $0.isShown = false }),
            ("not described", false, { $0.isBlank = true }), ("dictating", false, { $0.isDictating = true }),
        ]
        for (index, (what, isHandled, change)) in changes.enumerated() {
            let count = index + 2
            conditions = .init()
            AppGroupConfig.clipboardCaptureHandledChange = 1
            look(count)
            XCTAssertEqual(AppGroupConfig.clipboardCaptureHandledChange, 1, "not marked before it is read")
            var now = ClipboardCapture.Conditions()
            change(&now)
            conditions = now
            waitForTheSecondLook()
            look(count)
            XCTAssertEqual(AppGroupConfig.clipboardCaptureHandledChange, isHandled ? count : 1, what)
        }
        XCTAssertEqual(reader.reads, 0)
    }

    func testOfTwoCopiesDuringTheWaitOnlyTheNewerIsRead() async {
        look(2)
        time = 0.2
        look(3)
        time = 0.35 // the first copy's second look
        look(3)
        XCTAssertEqual(reader.reads, 0, "the newer copy is only 0.15 s old")
        XCTAssertEqual(looksAsked, 2)
        time = 0.55
        look(3)
        XCTAssertEqual(reader.reads, 1)
        reader.finish(.text("the newer copy"), changeCount: 3)
        let saved = await clips()
        XCTAssertEqual(saved, ["the newer copy"])
    }

    func testTextAndSecretMarksCountAsTheSecondLookSeesThem() {
        look(2, hasText: false)
        waitForTheSecondLook()
        look(2)
        XCTAssertEqual(reader.reads, 1, "its text came a moment later")
        capture.keyboardAppears()
        look(3)
        waitForTheSecondLook()
        look(3, types: ["org.nspasteboard.ConcealedType"])
        look(4, hasText: false)
        waitForTheSecondLook()
        look(4, hasText: false)
        XCTAssertEqual(reader.reads, 1)
        XCTAssertEqual(AppGroupConfig.clipboardCaptureHandledChange, 4, "a picture is let go")
    }

    func testOneSecondLookForEachCopy() {
        look(2)
        look(2)
        time = 0.1
        look(2)
        XCTAssertEqual(looksAsked, 1)
        XCTAssertEqual(reader.reads, 0)
        capture.keyboardDisappears()
        capture.keyboardAppears()
        time = 0.4
        look(2)
        XCTAssertEqual(reader.reads, 0, "a keyboard that comes up waits again")
        XCTAssertEqual(looksAsked, 2)
        waitForTheSecondLook()
        look(2)
        XCTAssertEqual(reader.reads, 1)
    }

    // MARK: During the read

    /// Also when the keyboard is gone by the time the answer comes, and the field is an ordinary one again.
    func testAPrivateFieldOrAPasteInABlankOneCancelsTheRead() async {
        let visits: [(String, () -> Void)] = [
            ("a password field", { self.conditions?.isPrivate = true; self.look(self.count) }),
            ("Incognito", { self.conditions?.isIncognito = true; self.look(self.count) }),
            ("a paste in a field iOS hasn't described", {
                self.conditions?.isBlank = true
                self.capture.notePasted("banana", change: self.count, isConcealed: false)
            }),
        ]
        for (what, visit) in visits {
            for isGone in [false, true] {
                count += 1
                conditions = .init()
                copy(count)
                XCTAssertEqual(reader.pending.count, 1, "\(what): the one before doesn't hold this up")
                visit()
                conditions = isGone ? nil : .init()
                reader.finish(.text("banana"), changeCount: count)
                let saved = await clips()
                XCTAssertEqual(saved, [], "\(what), gone: \(isGone)")
                XCTAssertEqual(AppGroupConfig.clipboardCaptureHandledChange, count, "iOS isn't asked again")
                XCTAssertNil(capture.rememberedText(for: count))
            }
        }
        XCTAssertEqual(reader.reads, 6)
    }
    private var count = 1

    func testNothingIsSavedAfterAFieldThatWasNeverDescribed() async {
        copy(2)
        conditions?.isBlank = true
        look(2)
        conditions = nil // closed there
        reader.finish(.text("maybe a password"), changeCount: 2)
        let saved = await clips()
        XCTAssertEqual(saved, [])
        XCTAssertEqual(AppGroupConfig.clipboardCaptureHandledChange, 2)
    }

    /// Answered, and the clip waits for the files; then a password field, and the keyboard goes.
    func testAPasswordFieldJustBeforeTheSaveTakesTheClipOut() async {
        copy(2)
        reader.finish(.text("correct horse"), changeCount: 2)
        await withCheckedContinuation { done in DispatchQueue.main.async { done.resume() } }
        conditions?.isPrivate = true
        look(2)
        conditions = nil
        await settle()
        let saved = await clips()
        XCTAssertEqual(saved, [])
    }

    // MARK: Saved on purpose too

    func testAPasswordFieldDoesNotTakeOutWhatWasSavedOnPurpose() async throws {
        let saver = ClipboardSaver(files: files, reader: FakeReader(ClipboardRead(outcome: .text("both ways"), changeCount: 3)),
                                   isHistoryOn: { true }, hasText: { true }, types: { [] }, changeCount: { 3 }, settleTime: 0)
        // The keyboard saved it first, then the shortcut: with the text, and from the clipboard.
        copy(2)
        reader.finish(.text("captured, then saved"), changeCount: 2)
        await settle()
        try await saver.save(text: "captured, then saved", pinned: false)
        conditions?.isPrivate = true
        look(2)
        var saved = await clips()
        XCTAssertEqual(saved, ["captured, then saved"])

        conditions = .init()
        copy(3)
        reader.finish(.text("both ways"), changeCount: 3)
        await settle()
        try await saver.saveClipboard(pinned: false)
        conditions?.isPrivate = true
        look(3)
        saved = await clips()
        XCTAssertEqual(Set(saved), ["captured, then saved", "both ways"])

        // The shortcut first.
        conditions = .init()
        try await saver.save(text: "saved, then captured", pinned: false)
        copy(4)
        reader.finish(.text("saved, then captured"), changeCount: 4)
        await settle()
        conditions?.isPrivate = true
        look(4)
        saved = await clips()
        XCTAssertEqual(Set(saved), ["captured, then saved", "both ways", "saved, then captured"])
    }

    func testADeletedClipDoesNotComeBackInALaterKeyboard() async {
        reader.answer = ClipboardRead(outcome: .text("see you at noon"), changeCount: 2)
        copy(2)
        _ = await clips()
        await files.run { $0.removeAll() }
        capture = newCapture() // a new process knows only what is stored
        copy(2)
        let saved = await clips()
        XCTAssertEqual(saved, [])
        XCTAssertEqual(reader.reads, 1)
    }

    func testMarkedBeforeTheReadEnds() {
        copy(2)
        XCTAssertEqual(AppGroupConfig.clipboardCaptureHandledChange, 2, "a keyboard that ends during the read doesn't retry")
    }

    func testACopySeenInAPasswordFieldIsNeverSavedLater() async {
        conditions?.isPrivate = true
        copy(2)
        conditions?.isPrivate = false
        copy(2)
        XCTAssertEqual(reader.reads, 0)
        conditions?.isIncognito = true
        copy(3)
        conditions?.isIncognito = false
        copy(3)
        XCTAssertEqual(reader.reads, 0)
    }

    func testABlankFieldIsLookedAtAgain() {
        conditions?.isBlank = true
        copy(2)
        XCTAssertEqual(reader.reads, 0)
        XCTAssertEqual(AppGroupConfig.clipboardCaptureHandledChange, 1)
        conditions?.isBlank = false
        copy(2)
        XCTAssertEqual(reader.reads, 1)
    }

    func testPastedInABlankFieldItIsNeverSaved() {
        conditions?.isBlank = true
        capture.notePasted("maybe a password", change: 2, isConcealed: false)
        conditions?.isBlank = false
        copy(2)
        XCTAssertEqual(reader.reads, 0)
        XCTAssertNil(capture.rememberedText(for: 2))
    }

    func testPastedInAnOrdinaryFieldItIsSavedWithoutAnotherRead() async {
        capture.notePasted("see you at noon", change: 2, isConcealed: false)
        copy(2)
        let saved = await clips()
        XCTAssertEqual(saved, ["see you at noon"])
        XCTAssertEqual(reader.reads, 0)
        XCTAssertEqual(capture.rememberedText(for: 2), "see you at noon", "nor is a second paste")

        capture.notePasted("dubcyz-7mezto-Qohcub", change: 3, isConcealed: false)
        copy(3)
        let after = await clips()
        XCTAssertEqual(after, ["see you at noon"], "a secret isn't saved, or read again")
        XCTAssertEqual(reader.reads, 0)
        XCTAssertNil(capture.rememberedText(for: 3))

        capture.notePasted("banana", change: 4, isConcealed: true)
        copy(4)
        let last = await clips()
        XCTAssertEqual(last, ["see you at noon"], "nor is one its app marked as secret")
        XCTAssertEqual(reader.reads, 0)
    }

    /// The email field of a sign-in page, then its password field.
    func testACopySavedJustBeforeAPasswordFieldIsTakenOutAgain() async {
        for isIncognito in [false, true] {
            let change = isIncognito ? 3 : 2
            conditions = .init()
            var changes = 0
            capture.onChange = { changes += 1 }
            copy(change)
            reader.finish(.text("correct horse"), changeCount: change)
            var saved = await clips()
            XCTAssertEqual(saved, ["correct horse"])
            if isIncognito { conditions?.isIncognito = true } else { conditions?.isPrivate = true }
            copy(change)
            saved = await clips()
            XCTAssertEqual(saved, [])
            XCTAssertEqual(changes, 2, "an open panel is told both times")
            XCTAssertNil(AppGroupConfig.clipboardCaptureLastClip)
            conditions = .init()
            XCTAssertNil(capture.rememberedText(for: change), "forgotten too")
        }
    }

    func testAPinnedClipOrAnotherCopyIsNotTakenOut() async {
        copy(2)
        reader.finish(.text("first"), changeCount: 2)
        await settle()
        conditions?.isPrivate = true
        copy(3) // another copy, never saved
        var saved = await clips()
        XCTAssertEqual(saved, ["first"])
        conditions?.isPrivate = false
        copy(4)
        reader.finish(.text("second"), changeCount: 4)
        await settle()
        _ = await files.run { store in store.items.first { $0.text == "second" }.map { store.setPinned($0, true) } }
        conditions?.isPrivate = true
        copy(4)
        saved = await clips()
        XCTAssertEqual(saved, ["second", "first"])
    }

    func testTheClipIsTakenOutAlsoByALaterKeyboardAndWhenThePasswordFieldCameBeforeTheSave() async {
        copy(2)
        reader.finish(.text("correct horse"), changeCount: 2)
        await settle()
        capture = newCapture()
        conditions?.isPrivate = true
        copy(2)
        var saved = await clips()
        XCTAssertEqual(saved, [])

        conditions = .init()
        copy(3)
        reader.finish(.text("battery staple"), changeCount: 3)
        await withCheckedContinuation { done in DispatchQueue.main.async { done.resume() } } // answered, not saved yet
        conditions?.isPrivate = true
        await settle()
        saved = await clips()
        XCTAssertEqual(saved, [])
    }

    func testAfterARestartTheOldClipIsNotMistakenForThisCopy() async {
        copy(9)
        reader.finish(.text("before the restart"), changeCount: 9)
        await settle()
        copy(3) // the count is lower
        XCTAssertEqual(reader.reads, 1)
        XCTAssertEqual(AppGroupConfig.clipboardCaptureHandledChange, 3)
        XCTAssertNil(AppGroupConfig.clipboardCaptureLastClip)
        copy(4)
        XCTAssertEqual(reader.reads, 2, "then as usual")
    }

    func testAReadThatIsNeverAnsweredDoesNotStopTheNext() async {
        copy(2)
        copy(3)
        XCTAssertEqual(reader.reads, 1, "one at a time")
        time = ClipboardCapture.answerTimeout + 1
        copy(3)
        XCTAssertEqual(reader.reads, 2)
        copy(4)
        XCTAssertEqual(reader.reads, 2)
        capture.keyboardAppears()
        copy(4)
        XCTAssertEqual(reader.reads, 3, "nor after the keyboard went and came")
        reader.finish(.text("answer to the first"), changeCount: 2)
        reader.finish(.text("answer to the second"), changeCount: 3)
        var saved = await clips()
        XCTAssertEqual(saved, [], "late answers of older reads don't count")
        time = 10_000
        reader.finish(.text("answer to the last"), changeCount: 4)
        saved = await clips()
        XCTAssertEqual(saved, ["answer to the last"], "however late")
    }

    func testTheSettingsCountAsTheyAreWhenTheAnswerComes() async {
        conditions = .init()
        copy(2)
        conditions = nil // the keyboard is gone, and with it what it knew
        AppGroupConfig.clipboardCaptureEnabled = false
        reader.finish(.text("switched off in the app"), changeCount: 2)
        var saved = await clips()
        XCTAssertEqual(saved, [])

        AppGroupConfig.clipboardCaptureEnabled = true
        conditions = .init()
        copy(3)
        conditions = nil
        AppGroupConfig.setIncognito(true)
        reader.finish(.text("Incognito since"), changeCount: 3)
        saved = await clips()
        XCTAssertEqual(saved, [])
    }

    func testSwitchingOffForgetsTheLastCopy() async {
        copy(2)
        reader.finish(.text("see you at noon"), changeCount: 2)
        await settle()
        conditions?.isOn = false
        copy(2)
        conditions?.isOn = true
        XCTAssertNil(capture.rememberedText(for: 2))
    }

    func testThePlaceIsCheckedAgainAfterTheRead() async {
        let changes: [(String, (inout ClipboardCapture.Conditions) -> Void)] = [
            ("a password field", { $0.isPrivate = true }), ("Incognito", { $0.isIncognito = true }), ("switched off", { $0.isOn = false }),
        ]
        for (index, (what, change)) in changes.enumerated() {
            conditions = .init()
            copy(index + 2)
            XCTAssertEqual(reader.reads, index + 1)
            var now = ClipboardCapture.Conditions()
            change(&now)
            conditions = now
            reader.finish(.text("copied before: \(what)"), changeCount: index + 2)
            await settle() // the answer is judged while that still holds
            conditions = .init()
            let saved = await clips()
            XCTAssertEqual(saved, [], what)
            XCTAssertNil(capture.rememberedText(for: index + 2), what)
        }
    }

    func testDictationOrABlankFieldAfterTheReadSavesLaterWithoutReadingAgain() async {
        for (change, set) in [(2, \ClipboardCapture.Conditions.isDictating), (3, \.isBlank)] {
            conditions = .init()
            copy(change)
            conditions?[keyPath: set] = true
            reader.finish(.text("copy \(change)"), changeCount: change)
            await settle()
            copy(change)
            var saved = await clips()
            XCTAssertFalse(saved.contains("copy \(change)"))
            conditions = .init()
            copy(change)
            saved = await clips()
            XCTAssertTrue(saved.contains("copy \(change)"))
        }
        XCTAssertEqual(reader.reads, 2)
    }

    func testANewerCopyDuringTheReadIsReadOnItsOwn() async {
        copy(2)
        reader.finish(.text("which copy is this?"), changeCount: 3)
        var saved = await clips()
        XCTAssertEqual(saved, [])
        copy(3)
        reader.finish(.text("the newer copy"), changeCount: 3)
        saved = await clips()
        XCTAssertEqual(saved, ["the newer copy"])
    }

    func testSavedAlsoWhenTheKeyboardWentAwayDuringTheRead() async {
        copy(2)
        conditions = nil // the controller is gone
        reader.finish(.text("allowed after a while"), changeCount: 2)
        let saved = await clips()
        XCTAssertEqual(saved, ["allowed after a while"])
        XCTAssertNil(capture.rememberedText(for: 2), "nothing stays in memory without a keyboard")
    }

    func testARefusedCopyIsNotAskedForAgain() async {
        copy(2)
        reader.finish(.refused, changeCount: 2)
        await settle()
        copy(2)
        XCTAssertEqual(reader.reads, 1, "no second question for the same copy")
        copy(3)
        XCTAssertEqual(reader.reads, 2)
    }

    func testTooLongAndSecretLookingCopiesAreNotKept() async {
        copy(2)
        reader.finish(.tooLong, changeCount: 2)
        await settle()
        copy(3)
        reader.finish(.text(String(repeating: "a ", count: ClipboardHistoryStore.maxLength)), changeCount: 3)
        await settle()
        copy(4)
        reader.finish(.text("dubcyz-7mezto-Qohcub"), changeCount: 4)
        let saved = await clips()
        XCTAssertEqual(saved, [])
        XCTAssertNil(capture.rememberedText(for: 4), "a secret doesn't stay in memory either")
    }

    func testMemoryIsGivenBack() async {
        copy(2)
        reader.finish(.text("see you at noon"), changeCount: 2)
        await settle()
        XCTAssertEqual(capture.rememberedText(for: 2), "see you at noon")
        XCTAssertNil(capture.rememberedText(for: 3))
        capture.releaseMemory()
        XCTAssertNil(capture.rememberedText(for: 2))
    }

    func testOwnCopyAndFirstFrames() {
        copy(2, own: true)
        copy(2)
        XCTAssertEqual(reader.reads, 0)
        copy(3, mayRead: false)
        XCTAssertEqual(reader.reads, 0)
        copy(3)
        XCTAssertEqual(reader.reads, 1)
    }

    func testOffByDefaultAndOffWithTheHistory() {
        AppGroupConfig.defaults.removeObject(forKey: "bar.clipboardCapture")
        XCTAssertFalse(AppGroupConfig.clipboardCaptureEnabled)
        AppGroupConfig.clipboardCaptureEnabled = true
        // Not through the setter, which would delete the clips of the simulator's own keyboard.
        AppGroupConfig.defaults.set(false, forKey: "bar.clipboardHistory")
        XCTAssertFalse(AppGroupConfig.clipboardCaptureEnabled, "only while the history is on")
        AppGroupConfig.defaults.set(true, forKey: "bar.clipboardHistory")
        XCTAssertTrue(AppGroupConfig.clipboardCaptureEnabled)
    }
}

// MARK: - The controller's look

@MainActor
final class ClipboardLookTests: XCTestCase {
    /// The Paste chip off and Save What You Copy on: the copy is still seen and saved, and pasting it reads nothing more.
    func testCaptureWorksWithTheChipOffAndThePasteUsesWhatWasRead() async throws {
        let settings = SavedSettings(), chip = AppGroupConfig.clipboardChipEnabled
        let url = temporaryClipsURL()
        defer {
            settings.restore()
            AppGroupConfig.clipboardChipEnabled = chip
            AppGroupConfig.deleteClips(at: url)
        }
        AppGroupConfig.clipboardHistoryEnabled = true
        AppGroupConfig.clipboardCaptureEnabled = true
        AppGroupConfig.clipboardCaptureHandledChange = 1
        AppGroupConfig.clipboardChipEnabled = false

        let reader = FakeReader(ClipboardRead(outcome: .text("see you at noon"), changeCount: 2))
        let files = ClipFiles { ClipboardHistoryStore(url: url) }
        var time: TimeInterval = 0
        let capture = ClipboardCapture(reader: reader, files: files, availableMemory: { 0 }, clock: { time })
        var looks = 0, directReads = 0, isOn = true
        let controller = KeyboardViewController()
        controller.clipboardSource = .init(hasFullAccess: true, capture: capture, look: {
            looks += 1
            return PasteboardLook(changeCount: 2, hasText: { true }, types: { ["public.utf8-plain-text"] })
        }, text: { directReads += 1; return "read again" })
        controller.loadViewIfNeeded()
        capture.conditions = { .init(isOn: isOn) }

        controller.refreshClipboardOffer()
        XCTAssertEqual(looks, 1, "one look for both")
        XCTAssertEqual(reader.reads, 0)
        time = 1
        controller.refreshClipboardOffer()
        XCTAssertEqual(looks, 2)
        XCTAssertEqual(reader.reads, 1)
        XCTAssertNil(controller.viewModelForTesting.clipboardOffer)
        await withCheckedContinuation { done in DispatchQueue.main.async { done.resume() } }
        let saved = await files.run { $0.items.map(\.text) }
        XCTAssertEqual(saved, ["see you at noon"])

        XCTAssertEqual(controller.viewModelForTesting.readClipboardHandler?(), "see you at noon")
        XCTAssertEqual(directReads, 0, "iOS isn't asked twice")
        isOn = false
        controller.refreshClipboardOffer()
        XCTAssertEqual(controller.viewModelForTesting.readClipboardHandler?(), "read again")
        XCTAssertEqual(reader.reads, 1)
    }
}

// MARK: - What looks secret

final class ClipboardLooksSecretTests: XCTestCase {
    func testSecrets() {
        for text in ["4821", "123456", "12345678", "123 456", "123-456", " 123456\n", "4111 1111 1111 1111",
                     "4111111111111111", "3782-822463-10005", "dubcyz-7mezto-Qohcub", "Xk9mQ2vL", "k8Fj!qLp2x", "Tr0ub4dor&3",
                     "P@ssw0rd", "Summer2026!", "hunter$Xq", "dQw4w9WgXcQ", "A1B2C3D4", "fT7zKq2LwB9x", "qZrTxWvKbNmGdH",
                     "k3v9x2m7q1z8", "9f86d081884c7d659a2feaa0c55ad015", "sk-proj-abcdefghijklmnopqrstuvwx",
                     "csk-abcdefghijklmnopqrstuvwx", "gsk_abcdefghijklmnopqrstuvwx", "sk-or-v1-abcdefghijklmnopqrstuvwx",
                     "Here is the key: csk-abcdefghijklmnopqrstuvwx bye", "Here is the key: gsk_abcdefghijklmnopqrstuvwx bye",
                     "ghp_abcdefghijklmnopqrstuvwxyz0123456789", "AKIAIOSFODNN7EXAMPLE",
                     "eyJhbGciOiJIUzI1NiJ9.eyJzdWIiOiIxMjM0In0.dozjgNryP4J3jVmNHl0w5N",
                     "-----BEGIN OPENSSH PRIVATE KEY-----\nb3BlbnNz\n-----END OPENSSH PRIVATE KEY-----",
                     "legal winner thank year wave sausage worth useful legal winner thank yellow",
                     "legal\nwinner\nthank\nyear\nwave\nsausage\nworth\nuseful\nlegal\nwinner\nthank\nyellow",
                     "Your code is 123456", "1234 5678", "G-482913", "G-482913 is your Google verification code.",
                     "482913 is your Aere verification code", "Use code 482913 to sign in", "sam@example.com\nXk9mQ2vL",
                     "Username: sam\nPassword: banana", "Password\nbanana1", "PIN: 4821", "pin 4821", "Passwort: Sommer",
                     "Mein Passwort ist Sommer", "The password is banana", "password=hunter",
                     "Wi-Fi password: correct horse battery", "cvv 123", "CVC: 123", "API key: abc123def", "token=abcdefghijk",
                     "wifi Xk9mQ2vL", "WLAN Haus Xk9mQ2vL", "postgres://admin:hunter2@db.example.com/main",
                     "https://sam:secret@example.com", "Card 4111 1111 1111 1111 exp 04/29, thanks",
                     "My SSN is 078-05-1120, keep it safe", "078-05-1120", "npm_abcdefghijklmnopqrstuvwxyz0123456789",
                     "Here is the key you asked for: ghp_abcdefghijklmnopqrstuvwxyz0123456789 bye", "a1b2c-3d4e5",
                     "f3a9c-1b2d4\n9c8b7-a6d5e", "1. a1b2c-3d4e5\n2. f3a9c-1b2d4",
                     "Legal Winner Thank Year Wave Sausage Worth Useful Legal Winner Thank Yellow",
                     "1. legal 2. winner 3. thank 4. year 5. wave 6. sausage 7. worth 8. useful 9. legal 10. winner 11. thank 12. yellow",
                     "1 legal\n2 winner\n3 thank\n4 year\n5 wave\n6 sausage\n7 worth\n8 useful\n9 legal\n10 winner\n11 thank\n12 yellow",
                     "/Xk9mQ2vL!x", "#Xk9mQ2vL", "`Xk9mQ2vL`", "**Xk9mQ2vL**", "Xk9mQ2vL.abc",
                     "Clave: abc\ncontraseña: verano"] {
            XCTAssertTrue(ClipboardSafety.looksSecret(text), text)
        }
    }

    func testOrdinaryCopies() {
        for text in ["", "hello", "Congratulations", "JavaScript", "state-of-the-art", "Jean-Luc", "Yahoo!", "don't",
                     "iPhone15Pro", "MacBookPro16", "iPhone17ProMax", "camelCaseVariableName", "NSMutableAttributedString",
                     "int16ToBase64", "Windows11", "550e8400-e29b-41d4-a716-446655440000", "GB29NWBK60161331926819",
                     "WH-1000XM5", "COVID19", "h264encoder", "mp3player", "ORD-2026-00123", "112-3456789-1234567",
                     "1Z999AA10123456784", "Your order number is 48213377", "#Throwback2024", "@sam_smith99",
                     "sam@example.com", "Sam.Smith99@mail.example.co.uk", "example.com", "https://example.com/a?id=Xk9mQ2vL",
                     "www.example.com/Xk9mQ2vL", "maps.example.com/Ab1Cd2Ef3", "/Users/sam/File1a2B.txt",
                     "~/Documents/A1b2C3.md", "IMG_1234.HEIC", "Report2026.pdf", "src/App3.swift", "+1 (415) 555-0199",
                     "415-555-0199", "12:30pm-4:15pm", "2026-12-29", "2026-12-29T17:34:17Z", "v2.10.3-beta1", "1h30m45s",
                     "$19.99", "123", "123456789", "1234 5678 9012 3456", "今日は2026年12月29日です", "Привет2026мир", "🎉🎉🎉🎉",
                     "i think we should go to the park at noon today ok",
                     "one two three four five six seven eight nine ten eleven", "**Important**", "~~done~~",
                     "`refreshSuggestions`", "*Note*", "**iPhone17ProMax**", "Hello!World", "Wow!Great!", "RTX5090Ti",
                     "tvOS18.2", "iOS27.3.1", "SARS-CoV-2",
                     "milk eggs bread butter cheese apples bananas carrots onions garlic pasta rice",
                     "milk, bread, butter, cheese, garlic, pasta, rice, yogurt, honey, coffee, sugar, flour",
                     "what time does the train leave from the main station this evening", "The code is clean now",
                     "dress code: casual", "Zip code: 94110", "Key: C major", "The key is to relax",
                     "The password is wrong, can you check it?", "Forgot your password? Ask Sam",
                     "My password manager stopped working", "Your pass is ready", "Meet me at 415-555-0199 or 415-555-0123",
                     "Call me on (415) 555-0199 after 6, the address is 123 Main Street, San Francisco, CA 94110",
                     "We met in 2019 and again in 2026, see https://example.com/a?id=Xk9mQ2vL for the photos",
                     "The rent is $2,450 a month from 1 February 2027, call 415-555-0199 to see it", "Dinner at 8 at Nopa",
                     "Gate B12, 6:40 pm", "Flight UA1234 at 6:40", "iPhone 17 Pro Max 256 GB", "Room 4821, second floor",
                     "Sam Smith\n123 Main Street\nSan Francisco, CA 94110\n+1 (415) 555-0199", "- milk\n- eggs\n- bread",
                     "1. Open Aere\n2. Tap Typing\n3. Turn on Swipe", "let total = items.count\nreturn total",
                     "Tracking 9400111899223197428490 arrives Friday", "The secret is patience", "My token of thanks"] {
            XCTAssertFalse(ClipboardSafety.looksSecret(text), text)
        }
    }

    func testALongTextIsQuick() {
        let text = String(repeating: "We met in 2019, see https://example.com/a1b2, 415-555-0199. ", count: 270) // 16 KB
        let start = CACurrentMediaTime()
        XCTAssertFalse(ClipboardSafety.looksSecret(text))
        XCTAssertLessThan(CACurrentMediaTime() - start, 1)
    }
}

// MARK: - The files

final class ClipboardFilesTests: XCTestCase {
    private var url: URL!
    private var recentURL: URL { AppGroupConfig.clipboardRecentFolder(for: url).appendingPathComponent("recent.json") }
    private let now = Date(timeIntervalSince1970: 1_000_000)

    override func setUp() {
        super.setUp()
        url = temporaryClipsURL()
    }

    override func tearDown() {
        for file in [url!, recentURL] { try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path) }
        AppGroupConfig.deleteClips(at: url)
        super.tearDown()
    }

    private func texts(at date: Date? = nil) -> [String] {
        ClipboardHistoryStore(url: url, now: date ?? now).sortedItems.map(\.text)
    }

    func testTwoWritersKeepEachOthersClips() {
        let app = ClipboardHistoryStore(url: url, now: now), keyboard = ClipboardHistoryStore(url: url, now: now)
        XCTAssertTrue(keyboard.record("from the keyboard", now: now))
        XCTAssertTrue(app.record("from the app", now: now.addingTimeInterval(1)))
        XCTAssertEqual(texts(), ["from the app", "from the keyboard"])
        let id = app.items.first { $0.text == "from the app" }!.id
        XCTAssertTrue(keyboard.setPinned(ClipItem(id: id, text: "from the app", date: now), true, now: now))
        XCTAssertTrue(app.remove(app.items.first { $0.text == "from the keyboard" }!.id, now: now))
        XCTAssertEqual(texts(), ["from the app"])
        XCTAssertTrue(keyboard.record("a third", now: now), "the removed clip isn't written back")
        XCTAssertEqual(texts(), ["from the app", "a third"])
        XCTAssertTrue(app.removeUnpinned(now: now))
        XCTAssertEqual(texts(), ["from the app"])
    }

    func testAFileThatCannotBeReadIsNeverWrittenOver() throws {
        let store = ClipboardHistoryStore(url: url, now: now)
        store.record("pinned", pinned: true, now: now)
        store.record("recent", now: now)
        for file in [url!, recentURL] {
            let before = try Data(contentsOf: file)
            try FileManager.default.setAttributes([.posixPermissions: 0], ofItemAtPath: file.path)
            try XCTSkipIf((try? Data(contentsOf: file)) != nil, "file permissions don't stop this process")
            let locked = ClipboardHistoryStore(url: url, now: now)
            XCTAssertFalse(locked.isReadable)
            XCTAssertEqual(locked.items, [])
            XCTAssertFalse(locked.record("new", now: now))
            XCTAssertFalse(locked.record("new", pinned: true, now: now))
            XCTAssertFalse(locked.removeUnpinned(now: now))
            try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
            XCTAssertEqual(try Data(contentsOf: file), before)
        }
        XCTAssertEqual(texts(), ["pinned", "recent"])
    }

    func testADamagedFileCountsAsEmpty() throws {
        try Data("not json".utf8).write(to: url)
        let store = ClipboardHistoryStore(url: url, now: now)
        XCTAssertTrue(store.isReadable)
        XCTAssertTrue(store.record("new", pinned: true, now: now))
        XCTAssertEqual(texts(), ["new"])
    }

    func testTheOldSingleFileIsSplitAndOnlyPinnedClipsAreBackedUp() throws {
        let old = [ClipItem(text: "pinned", date: now.addingTimeInterval(-9000), pinned: true), ClipItem(text: "recent", date: now),
                   ClipItem(text: "expired", date: now.addingTimeInterval(-3700))]
        try JSONEncoder().encode(old).write(to: url)
        XCTAssertEqual(texts(), ["pinned", "recent"])
        func stored(_ file: URL) throws -> [String] {
            try JSONDecoder().decode([ClipItem].self, from: Data(contentsOf: file)).map(\.text)
        }
        XCTAssertEqual(try stored(url), ["pinned"])
        XCTAssertEqual(try stored(recentURL), ["recent"])
        let folder = AppGroupConfig.clipboardRecentFolder(for: url)
        XCTAssertEqual(try folder.resourceValues(forKeys: [.isExcludedFromBackupKey]).isExcludedFromBackup, true)
        XCTAssertNotEqual(try url.resourceValues(forKeys: [.isExcludedFromBackupKey]).isExcludedFromBackup, true)
    }

    func testAClipInBothFilesShowsOnce() throws {
        let clip = ClipItem(text: "being pinned", date: now)
        var pinned = clip
        pinned.pinned = true
        let store = ClipboardHistoryStore(url: url, now: now)
        store.record("other", now: now) // makes the folder
        try JSONEncoder().encode([clip]).write(to: recentURL)
        try JSONEncoder().encode([pinned]).write(to: url)
        XCTAssertEqual(ClipboardHistoryStore(url: url, now: now).items, [pinned])
    }

    func testOpeningDeletesExpiredClipsFromTheFile() {
        ClipboardHistoryStore(url: url, now: now).record("old", now: now)
        XCTAssertTrue(FileManager.default.fileExists(atPath: recentURL.path))
        XCTAssertEqual(texts(at: now.addingTimeInterval(3601)), [])
        XCTAssertFalse(FileManager.default.fileExists(atPath: recentURL.path))
    }

    /// The panel shows clips as they were when it opened.
    func testAPinHoldsForAClipThatExpiredOrWentMeanwhile() {
        let store = ClipboardHistoryStore(url: url, now: now)
        store.record("old", now: now)
        store.record("gone", now: now)
        let old = store.items.first { $0.text == "old" }!, gone = store.items.first { $0.text == "gone" }!
        XCTAssertTrue(store.remove(gone.id, now: now))
        let later = now.addingTimeInterval(3601)
        XCTAssertTrue(ClipboardHistoryStore(url: url, now: later).setPinned(old, true, now: later))
        XCTAssertTrue(ClipboardHistoryStore(url: url, now: later).setPinned(gone, true, now: later))
        XCTAssertEqual(Set(texts(at: later.addingTimeInterval(9000))), ["old", "gone"])
        XCTAssertTrue(ClipboardHistoryStore(url: url, now: later).setPinned(old, false, now: later))
        XCTAssertEqual(Set(texts(at: later)), ["old", "gone"], "unpinning starts the hour again")
        XCTAssertEqual(texts(at: later.addingTimeInterval(3601)), ["gone"])
    }

    func testManyPinnedClipsLeaveRoomForNewOnes() {
        let store = ClipboardHistoryStore(url: url, now: now)
        for i in 0..<(ClipboardHistoryStore.maxItems + 5) { XCTAssertTrue(store.record("pin \(i)", pinned: true, now: now)) }
        XCTAssertTrue(store.record("new", now: now))
        XCTAssertTrue(texts().contains("new"))
        for i in 0..<ClipboardHistoryStore.maxItems { store.record("clip \(i)", now: now.addingTimeInterval(Double(i + 1))) }
        let kept = ClipboardHistoryStore(url: url, now: now).items
        XCTAssertEqual(kept.filter(\.pinned).count, ClipboardHistoryStore.maxItems + 5)
        XCTAssertEqual(kept.filter { !$0.pinned }.count, ClipboardHistoryStore.maxItems)
        XCTAssertFalse(kept.contains { $0.text == "new" }, "the oldest went")
        XCTAssertFalse(store.record("older than all of them", now: now.addingTimeInterval(-60)), "true only for a clip that is there")
    }

    /// Switched off while a change waited or ran, by this process or the other.
    func testNothingStaysWhenClipboardIsSwitchedOff() async {
        let url = self.url!, now = self.now
        ClipboardHistoryStore(url: url, now: now).record("pinned", pinned: true, now: now)
        var isOn = true
        let files = ClipFiles(isOn: { isOn }) { ClipboardHistoryStore(url: url, now: now) }
        let during = await files.run { store -> Bool in
            isOn = false
            return store.record("during", now: now)
        }
        XCTAssertTrue(during, "it was kept")
        XCTAssertFalse(FileManager.default.fileExists(atPath: url.path), "and deleted again")
        XCTAssertFalse(FileManager.default.fileExists(atPath: recentURL.path))
        let after = await files.run { $0.record("after", pinned: true, now: now) }
        XCTAssertFalse(after)
        XCTAssertFalse(FileManager.default.fileExists(atPath: url.path))

        ClipboardHistoryStore(url: url, now: now).record("left over", now: now)
        files.deleteExpired()
        _ = await files.run { _ in }
        XCTAssertFalse(FileManager.default.fileExists(atPath: recentURL.path))

        isOn = true
        let again = await files.run { $0.record("on again", now: now) }
        XCTAssertTrue(again)
        files.removeAll()
        _ = await files.run { _ in }
        XCTAssertFalse(FileManager.default.fileExists(atPath: recentURL.path))
    }

    func testIncognitoKeepsOnlyWhatIsSavedOnPurpose() {
        let store = ClipboardHistoryStore(url: url, now: now)
        XCTAssertFalse(store.record("copied", isIncognito: true, now: now))
        XCTAssertTrue(store.record("shortcut", isDeliberate: true, isIncognito: true, now: now))
        XCTAssertTrue(store.record("pinned", pinned: true, isIncognito: true, now: now))
        XCTAssertEqual(texts(), ["pinned", "shortcut"])
    }

    func testClearingDeletesBothFiles() {
        let store = ClipboardHistoryStore(url: url, now: now)
        store.record("pinned", pinned: true, now: now)
        store.record("recent", now: now)
        AppGroupConfig.deleteClips(at: url)
        XCTAssertFalse(FileManager.default.fileExists(atPath: url.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: recentURL.path))
    }

    func testNowhereToKeepAnything() {
        XCTAssertFalse(ClipboardHistoryStore(url: nil, now: now).record("text", now: now))
    }
}

// MARK: - The reader, on a pasteboard of its own

final class SystemClipboardReaderTests: XCTestCase {
    private func read(_ prepare: (UIPasteboard) -> Void) async -> (ClipboardRead, UIPasteboard) {
        let board = UIPasteboard.withUniqueName()
        prepare(board)
        try? await Task.sleep(nanoseconds: UInt64(SystemClipboardReader.settleTime * 1_000_000_000))
        let result = await withCheckedContinuation { done in
            SystemClipboardReader(pasteboard: { board }).readText(maxBytes: ClipboardHistoryStore.maxBytes) { done.resume(returning: $0) }
        }
        return (result, board)
    }

    func testReadsTextLinksInTextAndNothingElse() async {
        var (result, board) = await read { $0.string = "Café at 8 🎉" }
        XCTAssertEqual(result, ClipboardRead(outcome: .text("Café at 8 🎉"), changeCount: board.changeCount))
        UIPasteboard.remove(withName: board.name)
        (result, board) = await read { $0.image = UIGraphicsImageRenderer(size: CGSize(width: 2, height: 2)).image { _ in } }
        XCTAssertEqual(result.outcome, .noText)
        UIPasteboard.remove(withName: board.name)
    }

    func testAHugeCopyIsNotLoaded() async {
        let (result, board) = await read { $0.string = String(repeating: "word ", count: 1_000_000) } // 5 MB
        XCTAssertEqual(result.outcome, .tooLong)
        UIPasteboard.remove(withName: board.name)
    }

    func testTheLimitIsExact() throws {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("read-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: file) }
        try Data(repeating: 97, count: 10).write(to: file)
        XCTAssertEqual(SystemClipboardReader.text(at: file, type: "public.utf8-plain-text", maxBytes: 10), .text("aaaaaaaaaa"))
        XCTAssertEqual(SystemClipboardReader.text(at: file, type: "public.utf8-plain-text", maxBytes: 9), .tooLong)
    }

    /// `types` has the first item's only, and the reader takes the first text of any.
    @MainActor
    func testAMarkOnAnyItemCounts() {
        let board = UIPasteboard.withUniqueName()
        defer { UIPasteboard.remove(withName: board.name) }
        board.setItems([["public.utf8-plain-text": "one"], ["public.utf8-plain-text": "two", "org.nspasteboard.ConcealedType": Data()]])
        XCTAssertTrue(ClipboardSafety.isConcealed(types: board.typesOfAllItems), "\(board.typesOfAllItems)")
        XCTAssertTrue(PasteboardLook(board).isConcealed)
        board.string = "one"
        XCTAssertFalse(PasteboardLook(board).isConcealed)
    }

    /// `deleteLeftovers` looks for this name. If this fails, iOS changed it.
    func testWhereIOSPutsItsTemporaryCopy() async throws {
        let board = UIPasteboard.withUniqueName()
        defer { UIPasteboard.remove(withName: board.name) }
        board.string = "temporary"
        try await Task.sleep(nanoseconds: 300_000_000) // right after a copy it can't be loaded (`SystemClipboardReader.settleTime`)
        let provider = try XCTUnwrap(board.itemProviders.first)
        let path = await withCheckedContinuation { done in
            _ = provider.loadFileRepresentation(forTypeIdentifier: "public.utf8-plain-text") { url, _ in
                done.resume(returning: url?.resolvingSymlinksInPath().path)
            }
        }
        let file = try XCTUnwrap(path)
        let start = SystemClipboardReader.temporaryCopyFolder.resolvingSymlinksInPath().path + "/" + SystemClipboardReader.temporaryCopyPrefix
        XCTAssertTrue(file.hasPrefix(start), "\(file) doesn't start with \(start)")
    }

    func testOnlyOldTemporaryCopiesAreDeleted() async throws {
        let files = FileManager.default
        let folder = files.temporaryDirectory.appendingPathComponent("leftovers-\(UUID().uuidString)")
        defer { try? files.removeItem(at: folder) }
        let old = folder.appendingPathComponent(SystemClipboardReader.temporaryCopyPrefix + ".old")
        let inUse = folder.appendingPathComponent(SystemClipboardReader.temporaryCopyPrefix + ".new")
        let other = folder.appendingPathComponent("dictation")
        for item in [old, inUse, other] {
            try files.createDirectory(at: item, withIntermediateDirectories: true)
            try Data("text".utf8).write(to: item.appendingPathComponent("text.txt"))
        }
        for item in [old, other] { try files.setAttributes([.modificationDate: Date().addingTimeInterval(-600)], ofItemAtPath: item.path) }
        SystemClipboardReader.deleteLeftovers(in: folder)
        for _ in 0..<100 where files.fileExists(atPath: old.path) { try await Task.sleep(nanoseconds: 20_000_000) }
        XCTAssertFalse(files.fileExists(atPath: old.path))
        XCTAssertTrue(files.fileExists(atPath: inUse.path))
        XCTAssertTrue(files.fileExists(atPath: other.path), "nothing of anyone else's")
    }

    /// Prints one MEMORY line for each size. The peak has to fit in `ClipboardCapture.memoryFloor`. Here the copy also comes
    /// from this process, so the real number is an iPhone's.
    @MainActor
    func testMemoryOfReadingBigCopies() async throws {
        for megabytes in [1, 5, 30] {
            let board = UIPasteboard.withUniqueName()
            defer { UIPasteboard.remove(withName: board.name) }
            autoreleasepool { board.string = String(repeating: "word ", count: megabytes * 1_048_576 / 5) }
            try await Task.sleep(nanoseconds: 500_000_000)
            let before = Footprint.now()
            let peak = Footprint.Peak()
            let result = await withCheckedContinuation { done in
                SystemClipboardReader(pasteboard: { board }).readText(maxBytes: ClipboardHistoryStore.maxBytes) { done.resume(returning: $0) }
            }
            let highest = peak.stop()
            try await Task.sleep(nanoseconds: 500_000_000)
            let mb = { (bytes: Int) in String(format: "%+.2f MB", Double(bytes) / 1_048_576) }
            print("MEMORY clipboard read of \(megabytes) MB: kept \(mb(Footprint.now() - before)), peak \(mb(highest - before))")
            XCTAssertEqual(result.outcome, .tooLong)
            XCTAssertLessThan(highest - before, ClipboardCapture.memoryFloor, "\(megabytes) MB")
        }
    }

    /// iOS 27.3's `concealed` option isn't something a reader can see (ClipboardSafety.concealedTypes). If this fails, iOS
    /// started to show it: use it.
    func testIOSDoesNotShowItsConcealedMark() throws {
        guard #available(iOS 27.3, *) else { throw XCTSkip("iOS 27.3") }
        let board = UIPasteboard.withUniqueName()
        defer { UIPasteboard.remove(withName: board.name) }
        board.setItems([["public.utf8-plain-text": "secret"]], options: [.concealed: true])
        add(XCTAttachment(string: board.types.joined(separator: "\n")))
        XCTAssertFalse(ClipboardSafety.isConcealed(types: board.types), "\(board.types)")
    }
}

/// What counts for iOS's memory limit.
private enum Footprint {
    static func now() -> Int {
        var info = task_vm_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<natural_t>.size)
        let result = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count)
            }
        }
        return result == KERN_SUCCESS ? Int(info.phys_footprint) : 0
    }

    /// The highest value until `stop`, looked at every half millisecond.
    final class Peak: @unchecked Sendable {
        private let lock = NSLock()
        private var highest = Footprint.now()
        private var isRunning = true

        init() {
            Thread.detachNewThread { [self] in
                while note() { usleep(500) }
            }
        }

        private func note() -> Bool {
            let value = Footprint.now()
            return lock.withLock {
                highest = max(highest, value)
                return isRunning
            }
        }

        func stop() -> Int {
            lock.withLock {
                isRunning = false
                return highest
            }
        }
    }
}

// MARK: - Save Clipboard to Aere

final class ClipboardSaverTests: XCTestCase {
    private var url: URL!
    private var files: ClipFiles!
    private var settings: SavedSettings!

    override func setUp() {
        super.setUp()
        settings = SavedSettings()
        AppGroupConfig.defaults.set(true, forKey: "bar.clipboardHistory")
        let url = temporaryClipsURL()
        self.url = url
        files = ClipFiles { ClipboardHistoryStore(url: url) }
    }

    override func tearDown() {
        AppGroupConfig.setIncognito(false)
        AppGroupConfig.resetIncognitoProcessStateForTesting()
        AppGroupConfig.deleteClips(at: url)
        settings.restore()
        super.tearDown()
    }

    private func saver(_ outcome: ClipboardRead.Outcome = .text("copied"), on: Bool = true, hasText: Bool = true,
                       types: [String] = ["public.utf8-plain-text"], countBefore: Int = 12) -> ClipboardSaver {
        ClipboardSaver(files: files, reader: FakeReader(ClipboardRead(outcome: outcome, changeCount: 12)),
                       isHistoryOn: { on }, hasText: { hasText }, types: { types }, changeCount: { countBefore },
                       settleTime: 0)
    }

    private func failure(_ work: () async throws -> Void) async -> ClipboardSaver.Failure? {
        do { try await work(); return nil } catch { return error as? ClipboardSaver.Failure }
    }

    private func clips() async -> [ClipItem] { await files.run { $0.sortedItems } }

    func testSavesTheClipboardAndTheKeyboardDoesNotReadItAgain() async throws {
        try await saver().saveClipboard(pinned: false)
        var saved = await clips()
        XCTAssertEqual(saved.map(\.text), ["copied"])
        XCTAssertEqual(saved.map(\.pinned), [false])
        XCTAssertEqual(AppGroupConfig.clipboardCaptureHandledChange, 12)
        try await saver().save(text: "from a shortcut", pinned: true)
        saved = await clips()
        XCTAssertEqual(saved.map(\.text), ["from a shortcut", "copied"])
        XCTAssertEqual(saved.first?.pinned, true)
    }

    func testACopyMadeDuringTheReadIsLeftForTheKeyboard() async throws {
        AppGroupConfig.clipboardCaptureHandledChange = 3
        try await saver(countBefore: 11).saveClipboard(pinned: false)
        XCTAssertEqual(AppGroupConfig.clipboardCaptureHandledChange, 3)
    }

    func testADeliberateSaveGoesInWithCaptureOffInIncognitoAndWhateverItLooksLike() async throws {
        AppGroupConfig.clipboardCaptureEnabled = false
        AppGroupConfig.setIncognito(true)
        try await saver(.text("dubcyz-7mezto-Qohcub")).saveClipboard(pinned: false)
        let saved = await clips()
        XCTAssertEqual(saved.map(\.text), ["dubcyz-7mezto-Qohcub"])
    }

    func testFailuresSayWhy() async {
        let cases: [(ClipboardSaver, ClipboardSaver.Failure)] = [
            (saver(on: false), .historyOff), (saver(hasText: false), .noText), (saver(.noText), .noText),
            (saver(types: ["org.nspasteboard.ConcealedType"]), .concealed), (saver(.refused), .refused),
            (saver(.tooLong), .tooLong), (saver(.text("  \n")), .empty),
        ]
        for (saver, expected) in cases {
            let result = await failure { try await saver.saveClipboard(pinned: false) }
            XCTAssertEqual(result, expected)
        }
        let off = await failure { try await saver(on: false).save(text: "text", pinned: false) }
        XCTAssertEqual(off, .historyOff)
        let long = await failure { try await saver().save(text: String(repeating: "a", count: 4001), pinned: false) }
        XCTAssertEqual(long, .tooLong)
        let nowhere = ClipboardSaver(files: ClipFiles { ClipboardHistoryStore(url: nil) }, isHistoryOn: { true })
        let locked = await failure { try await nowhere.save(text: "text", pinned: false) }
        XCTAssertEqual(locked, .locked)
        let saved = await clips()
        XCTAssertEqual(saved, [])
    }

    /// App Store Connect refuses intent texts that name Apple's products (error 90626).
    func testMessagesDoNotNameApplesProducts() {
        for failure in [ClipboardSaver.Failure.historyOff, .empty, .noText, .tooLong, .concealed, .refused, .locked] {
            XCTAssertNil(failure.message.range(of: "iphone|ios|siri|apple", options: [.regularExpression, .caseInsensitive]), failure.message)
        }
    }
}
