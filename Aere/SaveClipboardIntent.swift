import AppIntents
import UIKit

/// "Save Clipboard to Aere": Siri, Shortcuts, Spotlight, the Action button and Back Tap put what was copied in the
/// keyboard's ••• › Clipboard. iOS lets no app watch the clipboard in the background, so this is the way to keep a copy
/// made while the Aere keyboard wasn't open.
///
/// With `text` (from Shortcuts' own Get Clipboard action) it saves without opening Aere. Without it Aere has to come to
/// the front for a moment, because only an app in front may read the clipboard.
///
/// App target only: `ForegroundContinuableIntent` (the way to the front before iOS 26) doesn't exist in extensions.
struct SaveClipboardToAereIntent: AppIntent, ForegroundContinuableIntent {
    static let title: LocalizedStringResource = "Save Clipboard to Aere"
    static let description = IntentDescription(
        "Saves the text you copied in the Aere keyboard's Clipboard, for an hour or pinned. Give it the result of Get Clipboard to save without opening Aere."
    )
    /// The clips' files are encrypted while the phone is locked.
    static let authenticationPolicy: IntentAuthenticationPolicy = .requiresAuthentication

    @available(iOS 26.0, *)
    static var supportedModes: IntentModes { [.background, .foreground(.dynamic)] }

    @Parameter(title: "Text", description: "The text to save. Leave it empty to save what's on the clipboard.")
    var text: String?

    @Parameter(title: "Keep It Pinned", description: "A pinned clip stays until you delete it.", default: false)
    var pin: Bool

    static var parameterSummary: some ParameterSummary {
        Summary("Save \(\.$text) to Aere") {
            \.$pin
        }
    }

    init() {}

    func perform() async throws -> some IntentResult & ProvidesDialog {
        let saver = ClipboardSaver()
        do {
            if let text {
                try await saver.save(text: text, pinned: pin)
            } else {
                try saver.checkHistoryIsOn() // said without opening Aere
                try await comeToTheFront()
                try await saver.saveClipboard(pinned: pin)
            }
        } catch let failure as ClipboardSaver.Failure {
            throw SaveClipboardIntentError.failed(failure.message)
        }
        return .result(dialog: pin ? "Saved and pinned in Aere." : "Saved in Aere for an hour.")
    }

    private func comeToTheFront() async throws {
        if await Self.isActive() { return }
        if #available(iOS 26.0, *) {
            try await continueInForeground(nil, alwaysConfirm: false)
        } else {
            try await requestToContinueInForeground()
        }
        // The app is still on its way: reading before it is active is refused.
        for _ in 0..<60 {
            if await Self.isActive() { return }
            try await Task.sleep(nanoseconds: 50_000_000)
        }
        throw SaveClipboardIntentError.failed("Open Aere, then try again.")
    }

    @MainActor private static func isActive() -> Bool { UIApplication.shared.applicationState == .active }
}

enum SaveClipboardIntentError: Error, CustomLocalizedStringResourceConvertible {
    case failed(String)

    var localizedStringResource: LocalizedStringResource {
        switch self {
        case .failed(let message): return "\(message)"
        }
    }
}
