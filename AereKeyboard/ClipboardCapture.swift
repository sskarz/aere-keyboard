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
        self.init(changeCount: pasteboard.changeCount, hasText: { pasteboard.hasStrings }, types: { pasteboard.types })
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
        case read
    }

    /// The size of a copy isn't known before iOS hands it over, and on the way it may pass through this process whole: a
    /// 5 MB copy as much as twice (iOS's transfer, then its temporary file). 20 MB leaves room for that beside what the
    /// keyboard itself still allocates.
    static let memoryFloor = 20 * 1024 * 1024

    /// Set by the controller that is shown.
    var conditions: () -> Conditions? = { nil }
    /// A clip was saved: an open Clipboard panel shows it.
    var onSaved: (() -> Void)?

    private let reader: ClipboardReading
    private let files: ClipFiles
    /// `os_proc_available_memory()`: 0 where iOS sets no limit (the simulator).
    private let availableMemory: () -> Int
    private var isReading = false
    /// The last copy read here, in memory only and only while the keyboard is up: tapping its Paste chip then doesn't make
    /// iOS ask a second time.
    private var remembered: (changeCount: Int, text: String)?

    init(reader: ClipboardReading = SystemClipboardReader(), files: ClipFiles = .shared,
         availableMemory: @escaping () -> Int = { Int(os_proc_available_memory()) }) {
        self.reader = reader
        self.files = files
        self.availableMemory = availableMemory
    }

    var isOn: Bool { conditions()?.isOn ?? false }

    // MARK: Each look

    /// The rules, in order. `look` is asked for more than its number only at the end.
    static func decide(_ now: Conditions, look: PasteboardLook, handled: Int?, isOwnCopy: Bool, mayRead: Bool = true,
                       isReading: Bool = false, availableMemory: Int = 0) -> Decision {
        guard now.isOn, look.changeCount != handled else { return .nothing }
        // What is on the clipboard while a password field is open is probably the password.
        if now.isPrivate || now.isIncognito { return .passOver }
        if isOwnCopy { return .passOver } // `barNoteOwnCopy` has saved it
        if now.isBlank || now.isDictating || !now.isShown || !mayRead || isReading { return .later }
        if availableMemory > 0, availableMemory < memoryFloor { return .later }
        return look.hasText && !look.isConcealed ? .read : .passOver
    }

    /// `mayRead` false: the keyboard is only just coming up.
    func handle(_ look: PasteboardLook, isOwnCopy: Bool, mayRead: Bool = true) {
        guard let now = conditions() else { return }
        let handled = AppGroupConfig.clipboardCaptureHandledChange
        switch Self.decide(now, look: look, handled: handled, isOwnCopy: isOwnCopy, mayRead: mayRead,
                           isReading: isReading, availableMemory: availableMemory()) {
        case .nothing, .later:
            return
        case .passOver:
            AppGroupConfig.clipboardCaptureHandledChange = look.changeCount
        case .read:
            // Handled from here on: whatever happens to the read (or to the keyboard during it), iOS doesn't ask twice for
            // one copy.
            AppGroupConfig.clipboardCaptureHandledChange = look.changeCount
            if let remembered, remembered.changeCount == look.changeCount {
                save(remembered.text)
                return
            }
            read(look.changeCount, startedIn: now, handledBefore: handled)
        }
    }

    private func read(_ change: Int, startedIn: Conditions, handledBefore: Int?) {
        isReading = true
        reader.readText(maxBytes: ClipboardHistoryStore.maxBytes) { result in
            // Not weak: the text is saved also when the keyboard went away while iOS was asking.
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    self.finish(result, change: change, startedIn: startedIn, handledBefore: handledBefore)
                }
            }
        }
    }

    private func finish(_ result: ClipboardRead, change: Int, startedIn: Conditions, handledBefore: Int?) {
        isReading = false
        AppGroupConfig.clipboardCaptureWasRefused = result.outcome == .refused
        // A newer copy came during the read: this text may be either's. The next look sees the new one.
        guard case .text(let text) = result.outcome, result.changeCount == change else { return }
        var now = conditions() ?? startedIn
        if conditions() == nil { now.isShown = false }
        guard now.isOn, !now.isPrivate, !now.isIncognito else { return }
        if now.isShown { remembered = (change, text) }
        // Hidden is fine: the person allowed it, and saving doesn't touch the text field.
        if now.isShown, now.isBlank || now.isDictating {
            if AppGroupConfig.clipboardCaptureHandledChange == change {
                AppGroupConfig.clipboardCaptureHandledChange = handledBefore
            }
            return
        }
        save(text)
    }

    private func save(_ text: String) {
        guard !ClipboardSafety.looksSecret(text) else { return }
        files.run({ $0.record(text, isIncognito: false) }, then: { [weak self] saved in // Incognito was checked just now
            if saved { self?.onSaved?() }
        })
    }

    // MARK: Pasting through Aere

    /// The text of copy `change`, if it was read here already.
    func rememberedText(for change: Int) -> String? {
        remembered.flatMap { $0.changeCount == change ? $0.text : nil }
    }

    /// The user pasted copy `change` through Aere, which read it for that. In a password field, in Incognito or where iOS
    /// hasn't said what the field is for, it is never saved later. Elsewhere the next look saves it without another read.
    func notePasted(_ text: String?, change: Int) {
        guard let now = conditions(), now.isOn else { return }
        if now.isPrivate || now.isIncognito || now.isBlank {
            AppGroupConfig.clipboardCaptureHandledChange = change
        } else if let text, !text.isEmpty, text.utf8.count <= ClipboardHistoryStore.maxBytes {
            remembered = (change, text)
        }
    }

    /// The keyboard went away, or iOS wants memory back.
    func releaseMemory() {
        remembered = nil
    }
}
