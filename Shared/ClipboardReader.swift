import UIKit

/// Reads the text on the clipboard without pulling a huge copy into memory, away from the main thread. Used by "Save
/// What You Copy" (the keyboard) and "Save Clipboard to Aere" (the app).
///
/// Reading is what makes iOS ask "Allow Paste" (unless Settings › Apps › Aere › Paste from Other Apps says otherwise),
/// and the answer can take as long as the person likes. There is no way for an app or a keyboard to read without that:
/// it takes Apple's `com.apple.Pasteboard.paste-unchecked` entitlement.
protocol ClipboardReading {
    /// Reads the first item's text once. `completion` runs on some other thread.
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

struct SystemClipboardReader: ClipboardReading {
    /// `UIPasteboard` isn't tied to the main thread (UIPasteboard.h marks it Sendable).
    private static let queue = DispatchQueue(label: "com.sanskarthapa.aere.clipboard-read", qos: .utility)

    /// Tests read a pasteboard of their own.
    var pasteboard: () -> UIPasteboard = { .general }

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
