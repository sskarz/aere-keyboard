import ActivityKit
import AppIntents
import Foundation

// Dictation outside the keyboard (master list B1/B2): the "Dictate with Aere" intent (Siri, Shortcuts, the Action
// button, Back Tap), the Control Center / Lock Screen control and the Live Activity's Stop and Cancel buttons.
//
// This file is compiled into the app AND the widget extension (AereWidgets), because the system needs the intents and
// the activity's attributes in both: the extension draws the control and the Live Activity, the app records. The
// intents conform to `LiveActivityIntent` (and the dictation one to `AudioRecordingIntent`), so iOS runs their
// `perform()` in the app's process, where `OutsideDictationCommandBus` has a handler; in the extension the bus has
// none and they do nothing. The recording itself is in `Aere/OutsideDictationController.swift`.
//
// After Hex (github.com/anomalyco/hex, MIT, Copyright (c) 2026 Christopher Langton): `ios/HEXActivity/
// HexActivityAttributes.swift`, `HexControlIntents.swift` and `ios/HEXMobile/HexIntents.swift` at origin/dev
// (2026-11-27). See THIRD_PARTY_NOTICES.md.

// MARK: - Live Activity

/// The Live Activity (Lock Screen banner and Dynamic Island) of one dictation made outside the keyboard.
struct AereDictationActivityAttributes: ActivityAttributes {
    enum Stage: String, Codable, Hashable, Sendable {
        case recording
        case transcribing
        /// Done: the text is on the clipboard and held for the keyboard's Paste chip.
        case copied
        case failed
    }

    struct ContentState: Codable, Hashable, Sendable {
        var stage: Stage
        /// When the recording started: the banner's timer counts up from it (no update needed per second).
        var startedAt: Date
        /// The microphone's level, 0…1, as of the last update (updates are throttled; see `OutsideDictationActivityContent`).
        var level: Double = 0
        /// The last words heard (a short tail), while recording.
        var words: String = ""
        /// One line under the stage: "Copied · paste in Aere keyboard", or what went wrong.
        var message: String = ""
    }

    var sessionID: String
}

/// The activity's content for each step of a dictation. Pure, for tests.
enum OutsideDictationActivityContent {
    /// What the finished activity says.
    static let copiedMessage = "Copied · paste in Aere keyboard"
    /// Incognito: the keyboard isn't given it.
    static let copiedOnlyMessage = "Copied"
    /// At most this many characters of live words, ending at the newest word.
    static let wordsTail = 48
    /// The activity is updated at most this often while recording (level and words): ActivityKit throttles
    /// frequent updates, and each one costs the extension a redraw.
    static let updateInterval: TimeInterval = 1

    static func recording(startedAt: Date, level: Double = 0, words: String = "") -> AereDictationActivityAttributes.ContentState {
        .init(stage: .recording, startedAt: startedAt, level: quantized(level), words: tail(of: words), message: "Listening…")
    }

    static func transcribing(startedAt: Date) -> AereDictationActivityAttributes.ContentState {
        .init(stage: .transcribing, startedAt: startedAt, message: "Transcribing on this iPhone…")
    }

    static func copied(startedAt: Date, text: String, isPrivate: Bool = false) -> AereDictationActivityAttributes.ContentState {
        .init(stage: .copied, startedAt: startedAt, words: isPrivate ? "" : tail(of: text),
              message: isPrivate ? copiedOnlyMessage : copiedMessage)
    }

    static func failed(startedAt: Date, message: String) -> AereDictationActivityAttributes.ContentState {
        .init(stage: .failed, startedAt: startedAt, message: message)
    }

    /// The end of `text` (whole words), with "…" in front when it was cut.
    static func tail(of text: String, limit: Int = wordsTail) -> String {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines).replacingOccurrences(of: "\n", with: " ")
        guard trimmed.count > limit else { return trimmed }
        var cut = String(trimmed.suffix(limit))
        if let space = cut.firstIndex(of: " "), cut.distance(from: cut.startIndex, to: space) < limit / 2 {
            cut = String(cut[cut.index(after: space)...])
        }
        return "…" + cut
    }

    /// Levels in tenths, so a steady voice doesn't produce a new state every update.
    static func quantized(_ level: Double) -> Double {
        (min(1, max(0, level)) * 10).rounded() / 10
    }
}

extension AereDictationActivityAttributes {
    /// A recording or transcription whose activity went stale lost its app (killed or out of time): it shows as ended.
    static func shownStage(_ state: ContentState, isStale: Bool) -> Stage {
        isStale && (state.stage == .recording || state.stage == .transcribing) ? .failed : state.stage
    }

    static func shownLine(_ state: ContentState, isStale: Bool) -> String {
        if shownStage(state, isStale: isStale) != state.stage { return "Recording ended. Open Aere to try again." }
        if state.stage == .recording, !state.words.isEmpty { return state.words }
        return state.message
    }
}

// MARK: - Commands

enum OutsideDictationCommand: String, Codable, Sendable {
    /// Start recording, or stop and transcribe when already recording (the Action button pressed twice).
    case toggle
    case stop
    case cancel
}

/// Hands the intents' commands to the app's dictation controller. The app registers its handler at launch
/// (`AereApp.init`), before iOS performs an intent that launched it; in the widget extension nothing registers.
actor OutsideDictationCommandBus {
    static let shared = OutsideDictationCommandBus()

    typealias Handler = @MainActor @Sendable (OutsideDictationCommand) async -> OutsideDictationCommandResult

    private var handler: Handler?

    func register(_ handler: @escaping Handler) {
        self.handler = handler
    }

    /// Nil when no handler is registered (the widget extension), after waiting `patience` for one.
    func dispatch(_ command: OutsideDictationCommand, patience: TimeInterval = 2) async -> OutsideDictationCommandResult? {
        let deadline = Date().addingTimeInterval(patience)
        while handler == nil, Date() < deadline {
            try? await Task.sleep(nanoseconds: 50_000_000)
        }
        guard let handler else { return nil }
        return await handler(command)
    }
}

/// What a command did, for the intent's result (Shortcuts can use the text).
enum OutsideDictationCommandResult: Sendable, Equatable {
    case started
    case finished(text: String)
    case cancelled
    /// Nothing to do (stop or cancel with no dictation running).
    case idle
    case failed(message: String)
    /// The recording couldn't start from the background (iOS refused the microphone there): the intent should
    /// bring Aere to the front and try again.
    case needsForeground
}

// MARK: - Intents

/// "Dictate with Aere": Siri, Shortcuts, Spotlight, the Action button, Back Tap (through a shortcut) and the Control
/// Center / Lock Screen control. Press once to record, again to transcribe on this iPhone; the text goes to the
/// clipboard and to the keyboard's Paste chip (`HeldDictationStore`).
///
/// `AudioRecordingIntent` requires a Live Activity for as long as it records (iOS stops the recording otherwise), so the
/// controller starts one before the microphone opens. `LiveActivityIntent` lets it start that activity from the
/// background and makes iOS perform it in the app's process.
struct DictateWithAereIntent: AudioRecordingIntent, LiveActivityIntent {
    static let title: LocalizedStringResource = "Dictate with Aere"
    static let description = IntentDescription(
        "Press once to record, again to transcribe on your phone. The text is copied, and the Aere keyboard offers it to paste."
    )

    /// Runs in the background (the Action button with the screen locked); comes to the front only when iOS won't
    /// start the microphone there.
    @available(iOS 26.0, *)
    static var supportedModes: IntentModes { [.background, .foreground(.dynamic)] }

    init() {}

    func perform() async throws -> some IntentResult & ReturnsValue<String> {
        var result = await OutsideDictationCommandBus.shared.dispatch(.toggle)
        if result == .needsForeground {
            guard #available(iOS 26.0, *) else { throw OutsideDictationIntentError.failed("Open Aere, then try again.") }
            try await continueInForeground(nil, alwaysConfirm: false)
            result = await OutsideDictationCommandBus.shared.dispatch(.toggle)
        }
        switch result {
        case .finished(let text): return .result(value: text)
        case .failed(let message): throw OutsideDictationIntentError.failed(message)
        case .needsForeground: throw OutsideDictationIntentError.failed("Open Aere, then try again.")
        default: return .result(value: "")
        }
    }
}

/// The Live Activity's ✓ (Stop): transcribes and copies.
struct StopAereDictationIntent: LiveActivityIntent {
    static let title: LocalizedStringResource = "Finish dictation"
    static let description = IntentDescription("Stops recording, transcribes on your phone and copies the text.")
    static let isDiscoverable = false

    init() {}

    func perform() async throws -> some IntentResult {
        _ = await OutsideDictationCommandBus.shared.dispatch(.stop)
        return .result()
    }
}

/// The Live Activity's ✕: drops the recording.
struct CancelAereDictationIntent: LiveActivityIntent {
    static let title: LocalizedStringResource = "Cancel dictation"
    static let description = IntentDescription("Stops recording and discards it.")
    static let isDiscoverable = false

    init() {}

    func perform() async throws -> some IntentResult {
        _ = await OutsideDictationCommandBus.shared.dispatch(.cancel)
        return .result()
    }
}

enum OutsideDictationIntentError: Error, CustomLocalizedStringResourceConvertible {
    case failed(String)

    var localizedStringResource: LocalizedStringResource {
        switch self {
        case .failed(let message): return "\(message)"
        }
    }
}
