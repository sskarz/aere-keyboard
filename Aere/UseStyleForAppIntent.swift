import AppIntents

/// "Use Style for App" in the Shortcuts app: a personal automation that runs when apps open and close hands it the current
/// app's name, and the keyboard uses that app's cleanup style (docs/research/style-per-app.md). Not in
/// `AereShortcutsProvider`: said aloud or tapped, it has no app to name.
struct UseStyleForAppIntent: AppIntent {
    static let title: LocalizedStringResource = "Use Style for App"
    static let description = IntentDescription(
        "Tells the Aere keyboard which app is open, so dictation gets the style you chose for it. For an automation that runs when apps open or close. The name stays on your phone."
    )
    static let openAppWhenRun = false

    /// Text, so that the current app fits in; Shortcuts puts the action before it in by itself. Empty: no app is open.
    @Parameter(title: "App", description: "The current app, or its name.", inputConnectionBehavior: .connectToPreviousIntentResult)
    var app: String?

    static var parameterSummary: some ParameterSummary {
        Summary("Use the dictation style for \(\.$app)")
    }

    func perform() async throws -> some IntentResult {
        let store = AppStyleStore()
        store.noteCurrentApp(app, isIncognito: AppGroupConfig.isIncognitoActive)
        // Waits for the setup's window to close, if it is up (a few seconds at most).
        if store.noteRun(app: app) { await AppStylesGuideWindow.shared.actionRan() }
        return .result()
    }
}
