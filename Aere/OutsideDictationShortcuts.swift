import AppIntents

/// "Dictate with Aere" and "Save Clipboard to Aere" (SaveClipboardIntent.swift) in Siri, Spotlight and the Shortcuts app,
/// ready to put on the Action button or Back Tap (Settings › Accessibility › Touch › Back Tap › the shortcut). App only: the provider must live in the app's target.
struct AereShortcutsProvider: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(
            intent: DictateWithAereIntent(),
            phrases: [
                "Dictate with \(.applicationName)",
                "Start \(.applicationName) dictation",
                "\(.applicationName) dictation",
            ],
            shortTitle: "Dictate",
            systemImageName: "mic"
        )
        AppShortcut(
            intent: SaveClipboardToAereIntent(),
            phrases: [
                "Save clipboard to \(.applicationName)",
                "Save my clipboard in \(.applicationName)",
                "\(.applicationName) clipboard",
            ],
            shortTitle: "Save Clipboard",
            systemImageName: "doc.on.clipboard"
        )
    }

    static var shortcutTileColor: ShortcutTileColor { .red }
}
