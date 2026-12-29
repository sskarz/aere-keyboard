import QuartzCore
import UIKit
import os

// "Save What You Copy" (Smart Suggestions, off by default): while the keyboard is up it keeps the text of each new copy
// in ••• › Clipboard, for an hour, like Aere's own copies. Write-up: docs/research/keyboard-tools-tier-a.md, A7.

/// One look at the clipboard. `changeCount` is asked once and shared by the Paste chip and the capture; the rest only if
/// one of them needs it, once. None of it reads the copy, so iOS never asks.
@MainActor
final class PasteboardLook {
    let changeCount: Int
    private let readHasText: () -> Bool
    private let readTypes: () -> [String]
    private(set) lazy var hasText = readHasText()
    private(set) lazy var isConcealed = ClipboardSafety.isConcealed(types: readTypes())

    init(changeCount: Int, hasText: @escaping () -> Bool, types: @escaping () -> [String]) {
        self.changeCount = changeCount
        readHasText = hasText
        readTypes = types
    }

    convenience init(_ pasteboard: UIPasteboard) {
        self.init(changeCount: pasteboard.changeCount, hasText: { pasteboard.hasStrings }, types: { pasteboard.typesOfAllItems })
    }
}

/// Decides which copies are saved, reads them away from the main thread and hands them to the clip files. One for the
/// keyboard process: iOS makes a new controller for almost every presentation, and a read can outlast one.
@MainActor
final class ClipboardCapture {
    static let shared = ClipboardCapture()

    /// Where the keyboard is now. Known values only: nothing here asks the text field.
    struct Conditions: Equatable {
        /// The setting is on, with Full Access.
        var isOn = true
        var isShown = true
        /// A password, code or card field.
        var isPrivate = false
        var isIncognito = false
        /// iOS hasn't said what the field is for (`FieldTraits.isBlank`): it may be for a password.
        var isBlank = false
        var isDictating = false
    }

    enum Decision: Equatable {
        /// Off, or this copy was handled already.
        case nothing
        /// Never saved, also not from another field.
        case passOver
        /// Not here or not now; the next look decides again.
        case later
        /// Just copied: what iOS says about it isn't certain yet. Another look in `SystemClipboardReader.settleTime` decides.
        case settling
        case read
    }

    /// The size of a copy isn't known before iOS hands it over, and on the way it may pass through this process whole: a
    /// 5 MB copy as much as twice (iOS's transfer, then its temporary file). 20 MB leaves room for that beside what the
    /// keyboard itself still allocates.
    static let memoryFloor = 20 * 1024 * 1024

    /// Set by the controller that is shown.
    var conditions: () -> Conditions? = { nil }
    /// A clip was saved or taken out again: an open Clipboard panel shows it.
    var onChange: (() -> Void)?
    /// Asks for one more look after this long, if the keyboard is still shown then. Set by its controller.
    var lookAgain: ((TimeInterval) -> Void)?

    private let reader: ClipboardReading
    private let files: ClipFiles
    /// `os_proc_available_memory()`: 0 where iOS sets no limit (the simulator).
    private let availableMemory: () -> Int
    private let clock: () -> TimeInterval
    /// The last read asked for. Its answer counts however late it comes; an older one's doesn't.
    private var readNumber = 0
    /// When that read began; nil once it was answered, or once another may start without waiting for it.
    private var readingSince: TimeInterval?
    /// The copy last found ready to read, and when that was first so. It is read only `settleTime` later.
    private var settling: (changeCount: Int, since: TimeInterval)?
    /// Where the keyboard was at the last look, for an answer that comes when its controller is gone.
    private var lastConditions = Conditions()
    /// The copy last seen in a password field or in Incognito.
    private var seenInPrivate: Int?
    /// The last ordinary copy read here, in memory only and only while the keyboard is up in an ordinary field: tapping its
    /// Paste chip then doesn't make iOS ask a second time.
    private var remembered: (changeCount: Int, text: String)?

    /// iOS may never answer a read (the question went away with its app). After this long another copy may be read.
    static let answerTimeout: TimeInterval = 60

    init(reader: ClipboardReading = SystemClipboardReader(), files: ClipFiles = .shared,
         availableMemory: @escaping () -> Int = { Int(os_proc_available_memory()) },
         clock: @escaping () -> TimeInterval = CACurrentMediaTime) {
        self.reader = reader
        self.files = files
        self.availableMemory = availableMemory
        self.clock = clock
    }

    var isOn: Bool { conditions()?.isOn ?? false }

    private var isReading: Bool { readingSince.map { clock() - $0 < Self.answerTimeout } ?? false }

    /// The keyboard appears: a read still open from the last time doesn't hold up the next.
    func keyboardAppears() {
        readingSince = nil
        settling = nil
    }

    func keyboardDisappears() {
        settling = nil
        releaseMemory()
    }

    // MARK: Each look

    /// The rules, in order. `look` is asked for more than its number only at the end.
    static func decide(_ now: Conditions, look: PasteboardLook, handled: Int?, isOwnCopy: Bool, mayRead: Bool = true,
                       isReading: Bool = false, availableMemory: Int = 0, isSettled: Bool = true) -> Decision {
        guard now.isOn, look.changeCount != handled else { return .nothing }
        // The count starts again when the iPhone restarts, so a lower one says nothing about whether this copy was handled
        // (or seen in a password field). It is let go once; from there the count goes up as usual.
        if let handled, look.changeCount < handled { return .passOver }
        // What is on the clipboard while a password field is open is probably the password.
        if now.isPrivate || now.isIncognito { return .passOver }
        if isOwnCopy { return .passOver } // `barNoteOwnCopy` has saved it
        if now.isBlank || now.isDictating || !now.isShown || !mayRead || isReading { return .later }
        if availableMemory > 0, availableMemory < memoryFloor { return .later }
        // Also before "no text" or "secret" lets a copy go for good.
        if !isSettled { return .settling }
        return look.hasText && !look.isConcealed ? .read : .passOver
    }

    /// `mayRead` false: the keyboard is only just coming up.
    func handle(_ look: PasteboardLook, isOwnCopy: Bool, mayRead: Bool = true) {
        guard let now = conditions() else { return }
        lastConditions = now
        guard now.isOn else {
            settling = nil
            releaseMemory()
            return
        }
        let handled = AppGroupConfig.clipboardCaptureHandledChange
        if let handled, look.changeCount < handled { AppGroupConfig.clipboardCaptureLastClip = nil }
        if now.isPrivate || now.isIncognito { takeBack(look.changeCount) }
        let isSettled = settling.map { $0.changeCount == look.changeCount && clock() - $0.since >= SystemClipboardReader.settleTime } ?? false
        switch Self.decide(now, look: look, handled: handled, isOwnCopy: isOwnCopy, mayRead: mayRead,
                           isReading: isReading, availableMemory: availableMemory(), isSettled: isSettled) {
        case .nothing, .later:
            return
        case .settling:
            guard settling?.changeCount != look.changeCount else { return } // its second look is on the way
            settling = (look.changeCount, clock())
            lookAgain?(SystemClipboardReader.settleTime)
        case .passOver:
            AppGroupConfig.clipboardCaptureHandledChange = look.changeCount
        case .read:
            // Handled from here on: whatever happens to the read (or to the keyboard during it), iOS doesn't ask twice for
            // one copy.
            AppGroupConfig.clipboardCaptureHandledChange = look.changeCount
            if let remembered, remembered.changeCount == look.changeCount {
                save(remembered.text, change: look.changeCount)
                return
            }
            read(look.changeCount, handledBefore: handled)
        }
    }

    /// Copy `change` is on the clipboard in a password field or in Incognito. If it was saved from the field before (the
    /// email field of a sign-in page), it was probably the password: its clip goes, unless the user pinned it.
    private func takeBack(_ change: Int) {
        releaseMemory()
        cancelRead()
        seenInPrivate = change
        guard let last = AppGroupConfig.clipboardCaptureLastClip, last.change == change else { return }
        files.run({ store in
            // Asked again right before: the user may have saved this clip on purpose since (`ClipboardSaver`, in the app).
            guard let now = AppGroupConfig.clipboardCaptureLastClip, now == last else { return false }
            AppGroupConfig.clipboardCaptureLastClip = nil
            return store.remove(last.id, onlyIfUnpinned: true)
        }, then: { [weak self] isRemoved in if isRemoved { self?.onChange?() } })
    }

    /// The answer to an open read won't count. Its copy stays handled: iOS has asked for it.
    private func cancelRead() {
        readNumber += 1
        readingSince = nil
    }

    private func read(_ change: Int, handledBefore: Int?) {
        readNumber += 1
        let number = readNumber
        readingSince = clock()
        reader.readText(maxBytes: ClipboardHistoryStore.maxBytes) { result in
            var isSecret = false
            if case .text(let text) = result.outcome { isSecret = ClipboardSafety.looksSecret(text) } // not on the main thread
            // Not weak: the text is saved also when the keyboard went away while iOS was asking.
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    guard number == self.readNumber else { return }
                    self.readingSince = nil
                    self.finish(result, isSecret: isSecret, change: change, handledBefore: handledBefore)
                }
            }
        }
    }

    private func finish(_ result: ClipboardRead, isSecret: Bool, change: Int, handledBefore: Int?) {
        // A newer copy came during the read: this text may be either's. The next look sees the new one.
        guard case .text(let text) = result.outcome, result.changeCount == change, !isSecret else { return }
        var now = conditions() ?? lastConditions
        if conditions() == nil { now.isShown = false }
        // The switches as they are now: the answer can come long after the question, and the keyboard may be gone.
        guard now.isOn, AppGroupConfig.clipboardCaptureEnabled, !now.isPrivate, !now.isIncognito,
              !AppGroupConfig.isIncognitoActive else { return }
        if now.isShown { remembered = (change, text) }
        // Hidden is fine: the person allowed it, and saving doesn't touch the text field. Not after a field iOS never
        // described, though: it may have been for a password.
        if now.isBlank, !now.isShown { return }
        if now.isShown, now.isBlank || now.isDictating {
            if AppGroupConfig.clipboardCaptureHandledChange == change {
                AppGroupConfig.clipboardCaptureHandledChange = handledBefore
            }
            return
        }
        save(text, change: change)
    }

    /// `isChecked` false: nobody has looked yet whether the text is a secret.
    private func save(_ text: String, change: Int, isChecked: Bool = true) {
        files.run({ store -> UUID? in
            // Switched off, or Incognito switched on, while this waited its turn.
            guard isChecked || !ClipboardSafety.looksSecret(text), AppGroupConfig.clipboardCaptureEnabled,
                  let clip = store.recordClip(text) else { return nil }
            // A clip that was there already may have been saved on purpose: a password field doesn't take that out.
            if clip.isNew || AppGroupConfig.clipboardCaptureLastClip?.id == clip.id {
                AppGroupConfig.clipboardCaptureLastClip = (change, clip.id)
            }
            return clip.id
        }, then: { [weak self] id in
            guard let self, id != nil else { return }
            let now = self.conditions()
            if self.seenInPrivate == change || now?.isPrivate == true || now?.isIncognito == true {
                self.takeBack(change) // the password field came while this waited its turn
            } else if let now, now.isOn, now.isShown {
                self.remembered = (change, text)
            }
            self.onChange?()
        })
    }

    // MARK: Pasting through Aere

    /// The text of copy `change`, if it was read here already.
    func rememberedText(for change: Int) -> String? {
        guard let now = conditions(), now.isOn, !now.isPrivate, !now.isIncognito else { return nil }
        return remembered.flatMap { $0.changeCount == change ? $0.text : nil }
    }

    /// The user pasted copy `change` through Aere, which read it for that. In a password field, in Incognito or where iOS
    /// hasn't said what the field is for, it is never saved later. Elsewhere it is saved now, without another read, unless
    /// its app marked it as secret.
    func notePasted(_ text: String?, change: Int, isConcealed: Bool) {
        guard let now = conditions(), now.isOn else { return }
        let handled = AppGroupConfig.clipboardCaptureHandledChange
        if now.isPrivate || now.isIncognito || now.isBlank {
            AppGroupConfig.clipboardCaptureHandledChange = change
            if now.isBlank { cancelRead() } else { takeBack(change) }
        } else if let text, !text.isEmpty, text.utf8.count <= ClipboardHistoryStore.maxBytes, handled != change {
            AppGroupConfig.clipboardCaptureHandledChange = change
            if !isConcealed { save(text, change: change, isChecked: false) }
        }
    }

    /// The keyboard went away, a private field or Incognito began, the setting went off, or iOS wants memory back.
    func releaseMemory() {
        remembered = nil
    }
}
