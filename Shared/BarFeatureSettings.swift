import Foundation

/// Settings of the suggestion-bar tools (Clipboard, ✨ Fix It and writing tools, Scan Text), shared by the app and
/// the keyboard.
extension AppGroupConfig {
    private static let clipboardHistoryKey = "bar.clipboardHistory"
    private static let proofreadKey = "bar.proofread"
    private static let scanTextKey = "bar.scanText"

    /// The clipboard panel (••• › Clipboard, or touch and hold the 📋 chip): keeps what Aere copies and what you pin,
    /// unpinned items for an hour. Needs Full Access.
    static var clipboardHistoryEnabled: Bool {
        get { defaults.object(forKey: clipboardHistoryKey) as? Bool ?? true }
        set {
            defaults.set(newValue, forKey: clipboardHistoryKey)
            if !newValue { clearClipboardHistory() }
        }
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

    /// The clipboard panel's file in the App Group container.
    static var clipboardHistoryURL: URL? {
        FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: suiteName)?
            .appendingPathComponent("clipboard-history.json")
    }

    /// Deletes everything in the clipboard panel (the app's Clear button, or turning the panel off).
    static func clearClipboardHistory() {
        guard let url = clipboardHistoryURL else { return }
        try? FileManager.default.removeItem(at: url)
    }
}
