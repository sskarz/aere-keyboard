import UIKit

/// What "Save Clipboard to Aere" does (SaveClipboardIntent.swift), apart from Shortcuts itself, so it can be tested. The
/// person asked for exactly this copy to be saved: it goes in with "Save What You Copy" off, in Incognito, and whatever
/// the text looks like. Only a copy its app marked as secret is left out.
struct ClipboardSaver {
    enum Failure: Error, Equatable {
        case historyOff, empty, noText, tooLong, concealed, refused, locked

        var message: String {
            switch self {
            case .historyOff: return "Clipboard is off. Turn it on in Aere, in Smart Suggestions."
            case .empty: return "There's no text to save."
            case .noText: return "There's no text on the clipboard."
            case .tooLong: return "That's too long to save. Aere keeps up to 4,000 characters."
            case .concealed: return "The app you copied from marked this as secret, so Aere didn't save it."
            case .refused: return "Aere wasn't allowed to paste. Allow it in Settings, in Apps, Aere, Paste from Other Apps."
            case .locked: return "Aere couldn't save it. Unlock your phone, then try again."
            }
        }
    }

    var files = ClipFiles.shared
    var reader: ClipboardReading = SystemClipboardReader()
    var isHistoryOn: () -> Bool = { AppGroupConfig.clipboardHistoryEnabled }
    /// The clipboard's own marks, seen without reading it.
    var hasText: () -> Bool = { UIPasteboard.general.hasStrings }
    var types: () -> [String] = { UIPasteboard.general.typesOfAllItems }
    var changeCount: () -> Int = { UIPasteboard.general.changeCount }
    /// Right after a copy iOS doesn't say everything about it yet.
    var settleTime = SystemClipboardReader.settleTime

    func checkHistoryIsOn() throws {
        guard isHistoryOn() else { throw Failure.historyOff }
    }

    /// Text handed over by a shortcut. It comes without the copy's own marks, so a secret one can't be told apart.
    func save(text: String, pinned: Bool) async throws {
        try checkHistoryIsOn()
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { throw Failure.empty }
        guard text.count <= ClipboardHistoryStore.maxLength else { throw Failure.tooLong }
        let isSaved = await files.run { store -> Bool in
            guard let clip = store.recordClip(text, pinned: pinned, isDeliberate: true) else { return false }
            // The keyboard may have saved the same copy. From now on a password field doesn't take it out again.
            if AppGroupConfig.clipboardCaptureLastClip?.id == clip.id { AppGroupConfig.clipboardCaptureLastClip = nil }
            return true
        }
        guard isSaved else { throw Failure.locked }
    }

    /// What is on the clipboard now. Aere must be in front: iOS lets no app read it from the background.
    func saveClipboard(pinned: Bool) async throws {
        try checkHistoryIsOn()
        try await Task.sleep(nanoseconds: UInt64(settleTime * 1_000_000_000))
        guard hasText() else { throw Failure.noText }
        guard !ClipboardSafety.isConcealed(types: types()) else { throw Failure.concealed }
        let change = changeCount()
        let read = await withCheckedContinuation { continuation in
            reader.readText(maxBytes: ClipboardHistoryStore.maxBytes) { continuation.resume(returning: $0) }
        }
        switch read.outcome {
        case .refused: throw Failure.refused
        case .noText: throw Failure.noText
        case .tooLong: throw Failure.tooLong
        case .text(let text):
            try await save(text: text, pinned: pinned)
            // The keyboard doesn't read (and ask for) the same copy again. A copy made during the read is another one.
            if read.changeCount == change { AppGroupConfig.clipboardCaptureHandledChange = change }
        }
    }
}
