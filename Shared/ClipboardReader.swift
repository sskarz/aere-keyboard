import UIKit

/// Reads the text on the clipboard without pulling a huge copy into memory, away from the main thread. Used by "Save
/// What You Copy" (the keyboard) and "Save Clipboard to Aere" (the app).
///
/// Reading is what makes iOS ask "Allow Paste" (unless Settings › Apps › Aere › Paste from Other Apps says otherwise),
/// and the answer can take as long as the person likes. There is no way for an app or a keyboard to read without that:
/// it takes Apple's `com.apple.Pasteboard.paste-unchecked` entitlement.
protocol ClipboardReading {
    /// Reads the first item's text once, now: not in the first `settleTime` after a copy. `completion` runs on some other
    /// thread.
    func readText(maxBytes: Int, completion: @escaping (ClipboardRead) -> Void)
}

struct ClipboardRead: Equatable {
    enum Outcome: Equatable {
        case text(String)
        /// More than `maxBytes`: its content was never loaded as text.
        case tooLong
        /// No plain text in it.
        case noText
        /// iOS didn't allow it, or the copy is gone (another device's, out of reach).
        case refused
    }

    var outcome: Outcome
    /// The clipboard's `changeCount` after the read: another one than before means a newer copy took its place.
    var changeCount: Int
}

extension UIPasteboard {
    /// The types of everything in the copy. `types` has the first item's only, and a mark may be on another.
    var typesOfAllItems: [String] { types(forItemSet: nil)?.flatMap { $0 } ?? types }
}

struct SystemClipboardReader: ClipboardReading {
    /// `UIPasteboard` isn't tied to the main thread (UIPasteboard.h marks it Sendable). Concurrent: a read iOS never answers
    /// doesn't hold up the next.
    private static let queue = DispatchQueue(label: "com.sanskarthapa.aere.clipboard-read", qos: .utility, attributes: .concurrent)

    /// Tests read a pasteboard of their own.
    var pasteboard: () -> UIPasteboard = { .general }

    /// In the first milliseconds after a copy its change count is new, but its text can't be loaded yet, and the same item
    /// provider keeps failing (measured, iOS 27.3 simulator). Whoever reads waits this long first, then looks at the copy
    /// again: waiting once is better than reading twice, since iOS may ask at each.
    static let settleTime: TimeInterval = 0.3

    func readText(maxBytes: Int, completion: @escaping (ClipboardRead) -> Void) {
        Self.queue.async { [pasteboard] in
            let board = pasteboard()
            guard let (provider, type) = Self.firstText(in: board.itemProviders) else {
                completion(ClipboardRead(outcome: .noText, changeCount: board.changeCount))
                return
            }
            // As a file, so its size is known before any of it is read. iOS deletes the file when this block returns.
            _ = provider.loadFileRepresentation(forTypeIdentifier: type) { url, _ in
                let outcome = withExtendedLifetime(provider) {
                    url.map { Self.text(at: $0, type: type, maxBytes: maxBytes) } ?? .refused
                }
                completion(ClipboardRead(outcome: outcome, changeCount: board.changeCount))
            }
        }
    }

    /// The start of the folder name iOS gives its temporary copy, in `TemporaryItems` in this process's own temporary
    /// folder. It isn't documented; `testWhereIOSPutsItsTemporaryCopy` checks it. Under another name nothing is found, so
    /// nothing is deleted.
    static let temporaryCopyPrefix = ".com.apple.Foundation.NSItemProvider"
    static var temporaryCopyFolder: URL { FileManager.default.temporaryDirectory.appendingPathComponent("TemporaryItems") }

    /// iOS deletes its temporary copy once it is read. When it ended this process during the read, the copy is still
    /// there: deletes those, once they are too old to be in use.
    static func deleteLeftovers(in folder: URL = temporaryCopyFolder, olderThan age: TimeInterval = 300) {
        queue.async {
            let files = FileManager.default
            let found = (try? files.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.contentModificationDateKey])) ?? []
            for item in found where item.lastPathComponent.hasPrefix(temporaryCopyPrefix) {
                guard let changed = try? item.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate,
                      Date().timeIntervalSince(changed) > age else { continue }
                try? files.removeItem(at: item)
            }
        }
    }

    /// The plain-text forms a copy can have, best first.
    private static let textTypes = ["public.utf8-plain-text", "public.utf16-plain-text", "public.plain-text", "public.text"]

    private static func firstText(in providers: [NSItemProvider]) -> (NSItemProvider, String)? {
        for provider in providers {
            let registered = provider.registeredTypeIdentifiers
            if let type = textTypes.first(where: registered.contains) { return (provider, type) }
        }
        return nil
    }

    static func text(at url: URL, type: String, maxBytes: Int) -> ClipboardRead.Outcome {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return .refused }
        defer { try? handle.close() }
        // One byte more than the limit is enough to know that it is over it.
        guard let data = try? handle.read(upToCount: maxBytes + 1), !data.isEmpty else { return .noText }
        guard data.count <= maxBytes else { return .tooLong }
        let encoding: String.Encoding = type == "public.utf16-plain-text" ? .utf16 : .utf8
        return String(data: data, encoding: encoding).map { .text($0) } ?? .noText
    }
}
