import Foundation

/// Settings of the suggestion-bar tools (Clipboard, ✨ Fix It and writing tools, Scan Text), shared by the app and
/// the keyboard.
extension AppGroupConfig {
    private static let clipboardHistoryKey = "bar.clipboardHistory"
    private static let clipboardCaptureKey = "bar.clipboardCapture"
    private static let clipboardCaptureHandledKey = "bar.clipboardCapture.handledChange"
    private static let clipboardCaptureLastClipKey = "bar.clipboardCapture.lastClip"
    private static let proofreadKey = "bar.proofread"
    private static let scanTextKey = "bar.scanText"

    /// The clipboard panel (••• › Clipboard, or touch and hold the 📋 chip): keeps what Aere copies, what you save and
    /// what you pin, unpinned items for an hour. Needs Full Access.
    static var clipboardHistoryEnabled: Bool {
        get { defaults.object(forKey: clipboardHistoryKey) as? Bool ?? true }
        set {
            defaults.set(newValue, forKey: clipboardHistoryKey)
            if !newValue {
                clipboardCaptureEnabled = false
                ClipFiles.shared.removeAll()
            }
        }
    }

    /// "Save What You Copy": the keyboard reads each new copy while it is up and keeps its text like Aere's own copies
    /// (`ClipboardCapture`). Off unless the user turns it on, and only while the clipboard panel is on.
    static var clipboardCaptureEnabled: Bool {
        get { defaults.bool(forKey: clipboardCaptureKey) && clipboardHistoryEnabled }
        set { defaults.set(newValue, forKey: clipboardCaptureKey) }
    }

    /// `UIPasteboard.changeCount` of the last copy that was saved, or passed over for good (nil: none yet). Each copy is
    /// handled once, also by later keyboards, so a clip the user deleted doesn't come back.
    static var clipboardCaptureHandledChange: Int? {
        get { defaults.object(forKey: clipboardCaptureHandledKey) as? Int }
        set { defaults.set(newValue, forKey: clipboardCaptureHandledKey) }
    }

    /// The last copy Save What You Copy kept: which one it was, and its clip. Seen again in a password field or in
    /// Incognito, that clip goes (`ClipboardCapture`).
    static var clipboardCaptureLastClip: (change: Int, id: UUID)? {
        get {
            guard let parts = defaults.string(forKey: clipboardCaptureLastClipKey)?.split(separator: " "), parts.count == 2,
                  let change = Int(parts[0]), let id = UUID(uuidString: String(parts[1])) else { return nil }
            return (change, id)
        }
        set { defaults.set(newValue.map { "\($0.change) \($0.id.uuidString)" }, forKey: clipboardCaptureLastClipKey) }
    }

    /// "✨ Fix" after a sentence that looks wrong, and ••• › Writing Tools (Apple Intelligence, on this iPhone).
    static var proofreadEnabled: Bool {
        get { defaults.object(forKey: proofreadKey) as? Bool ?? true }
        set { defaults.set(newValue, forKey: proofreadKey) }
    }

    /// ••• › Scan Text: pick a photo, then tap the lines to type.
    static var scanTextEnabled: Bool {
        get { defaults.object(forKey: scanTextKey) as? Bool ?? true }
        set { defaults.set(newValue, forKey: scanTextKey) }
    }

    /// The clipboard panel's pinned clips, in the App Group container (`ClipboardHistoryStore`).
    static var clipboardHistoryURL: URL? {
        FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: suiteName)?
            .appendingPathComponent("clipboard-history.json")
    }

    /// The folder of the unpinned clips that go with `url`, left out of iPhone backups.
    static func clipboardRecentFolder(for url: URL) -> URL {
        let name = url.deletingPathExtension().lastPathComponent + "-recent"
        return url.deletingLastPathComponent().appendingPathComponent(name, isDirectory: true)
    }

    static func deleteClips(at url: URL) {
        try? FileManager.default.removeItem(at: url)
        try? FileManager.default.removeItem(at: clipboardRecentFolder(for: url))
    }
}
