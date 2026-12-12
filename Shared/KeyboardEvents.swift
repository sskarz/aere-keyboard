import Foundation

// MARK: - Keyboard events (keyboard → app), for the "Try it" lessons
//
// A small, generic channel that tells the Aere app "the keyboard just did X" while a lesson is open, so a lesson can
// tell that the person really used a feature (a voice command ran, the trackpad moved up a line, a word was swiped).
// The full write-up is docs/research/onboarding-lessons.md.
//
// - Events carry no text: only a name (`KeyboardEvent`) and an optional short detail ("delete", "vertical").
// - The keyboard posts only while the app is listening. The app says so with a Darwin notification
//   (`KeyboardEventChannel.listeningName`) when a lesson opens, again every `renewInterval` and whenever the keyboard
//   appears; the keyboard listens for `listeningWindow` seconds after the last one, and stops at once on
//   `stoppedName` (the lesson closed or the app went to the background). Outside lessons nothing is posted or stored.
// - Each event goes out as a Darwin notification named `KeyboardEvent.darwinName` (no payload, so it works without
//   Full Access), and, with Full Access, is also appended to `keyboard.events` in the App Group with its detail (the
//   last `recordLimit`).
// - The keyboard answers every "listening" with `KeyboardEvent.channelReady`, so the app knows the channel works.
//   A lesson that sees no answer falls back to checking the text alone.
//
// Posting from a new feature is one line on the main thread: `KeyboardEventChannel.post(.voiceCommandRan, detail: "delete")`.
//
// Debug hooks (simulator): fake an event from the Mac with
//   xcrun simctl spawn <udid> notifyutil -p com.sanskarthapa.aere.keyboard.event.<name>
// (e.g. `…event.voice.command`), or check what the keyboard sent with
//   xcrun simctl spawn <udid> defaults read <App Group plist> keyboard.events

/// One kind of thing the keyboard did. Names are stable strings (they are Darwin notification names); add new ones to
/// `known` so the app listens for them.
public struct KeyboardEvent: RawRepresentable, Hashable, Codable, Sendable {
    public let rawValue: String
    public init(rawValue: String) { self.rawValue = rawValue }

    /// The keyboard heard the app's "listening" (the handshake answer).
    public static let channelReady = KeyboardEvent(rawValue: "channel.ready")

    // Features that exist today
    /// A finished dictation was inserted (any engine, after spoken symbols and cleanup).
    public static let dictationInserted = KeyboardEvent(rawValue: "dictation.inserted")
    /// "Undo Cleanup" / "Undo Translation" put the raw dictation back.
    public static let cleanupUndone = KeyboardEvent(rawValue: "cleanup.undone")
    /// A space-bar trackpad drag moved the cursor (sideways only).
    public static let trackpadMoved = KeyboardEvent(rawValue: "trackpad.moved")
    /// A space-bar trackpad drag moved the cursor up or down a line (it may have moved sideways too).
    public static let trackpadMovedVertically = KeyboardEvent(rawValue: "trackpad.vertical")
    /// A swiped word was inserted.
    public static let swipeTyped = KeyboardEvent(rawValue: "swipe.typed")

    // Tier A features (docs/research/capabilities/00-master-list.md). Names reserved here so the lessons can listen;
    // each feature posts its own once it lands.
    /// A1: live words were shown in the field while speaking.
    public static let liveWordsShown = KeyboardEvent(rawValue: "dictation.liveWords")
    /// A2: a voice command ran (detail: the command, e.g. "delete").
    public static let voiceCommandRan = KeyboardEvent(rawValue: "voice.command")
    /// A3: an edit by voice was applied (detail: "replace", "shorter", …).
    public static let voiceEditApplied = KeyboardEvent(rawValue: "voice.edit")
    /// A4: a word from My Words was used in a dictation.
    public static let vocabularyWordUsed = KeyboardEvent(rawValue: "words.vocabulary")
    /// A5: a fix learned from the person's edits was applied (or newly learned).
    public static let learnedFixApplied = KeyboardEvent(rawValue: "words.learnedFix")
    /// A6: "Paste last" inserted a dictation from history.
    public static let pastedLastDictation = KeyboardEvent(rawValue: "history.pasteLast")
    /// A7: a clipboard chip was tapped (detail: "text", "phone", "link", …).
    public static let clipboardChipUsed = KeyboardEvent(rawValue: "clipboard.chip")
    /// A8: "Fix it" (or a writing tool) replaced text.
    public static let proofreadApplied = KeyboardEvent(rawValue: "proofread.applied")
    /// A9: text scanned from a photo was inserted.
    public static let photoTextInserted = KeyboardEvent(rawValue: "scan.inserted")
    /// A10: a slide left from delete removed words.
    public static let deleteSwipeUsed = KeyboardEvent(rawValue: "delete.swipe")
    /// A12: the text-editing panel was used.
    public static let editingPanelUsed = KeyboardEvent(rawValue: "editing.panel")
    /// A12: one-handed mode was turned on.
    public static let oneHandedOn = KeyboardEvent(rawValue: "layout.oneHanded")
    /// A12: an `:emoji` shortcode was turned into an emoji.
    public static let shortcodeUsed = KeyboardEvent(rawValue: "emoji.shortcode")
    /// A12: incognito was turned on.
    public static let incognitoOn = KeyboardEvent(rawValue: "privacy.incognito")
    /// A11: spoken numbers, lists or an email address were formatted.
    public static let spokenFormattingApplied = KeyboardEvent(rawValue: "voice.formatting")
    /// Open mic (double-tap 🎤) started.
    public static let openMicOn = KeyboardEvent(rawValue: "voice.openMic")

    // Hex parity (release 3 lessons)
    /// A letter key was pulled down for the number or symbol above it (key flicks).
    public static let keyFlickTyped = KeyboardEvent(rawValue: "keys.flick")
    /// Undo after ✕ on a long dictation ("Discarded 0:42 · Undo") was tapped.
    public static let cancelledDictationRestored = KeyboardEvent(rawValue: "dictation.undoCancel")
    /// The Paste chip put back a dictation the keyboard was stopped in (the iPhone locked, the app changed).
    public static let heldDictationPasted = KeyboardEvent(rawValue: "dictation.heldPaste")
    /// The Paste chip put in a dictation made outside the keyboard (Dictate Anywhere).
    public static let appDictationPasted = KeyboardEvent(rawValue: "dictation.appPaste")

    /// Every event the app listens for.
    public static let known: [KeyboardEvent] = [
        .channelReady, .dictationInserted, .cleanupUndone, .trackpadMoved, .trackpadMovedVertically, .swipeTyped,
        .liveWordsShown, .voiceCommandRan, .voiceEditApplied, .vocabularyWordUsed, .learnedFixApplied,
        .pastedLastDictation, .clipboardChipUsed, .proofreadApplied, .photoTextInserted, .deleteSwipeUsed,
        .editingPanelUsed, .oneHandedOn, .shortcodeUsed, .incognitoOn, .spokenFormattingApplied, .openMicOn,
        .keyFlickTyped, .cancelledDictationRestored, .heldDictationPasted, .appDictationPasted,
    ]

    public static let darwinPrefix = "com.sanskarthapa.aere.keyboard.event."
    public var darwinName: String { Self.darwinPrefix + rawValue }

    public init?(darwinName: String) {
        guard darwinName.hasPrefix(Self.darwinPrefix) else { return nil }
        self.init(rawValue: String(darwinName.dropFirst(Self.darwinPrefix.count)))
    }
}

/// An event as stored in the App Group (with Full Access).
public struct KeyboardEventRecord: Codable, Equatable, Sendable {
    public var event: KeyboardEvent
    public var detail: String?
    public var at: TimeInterval

    public init(event: KeyboardEvent, detail: String? = nil, at: TimeInterval = Date().timeIntervalSince1970) {
        self.event = event
        self.detail = detail
        self.at = at
    }
}

public enum KeyboardEventChannel {
    /// App → keyboard: a lesson is open; post events for the next `listeningWindow` seconds.
    public static let listeningName = "com.sanskarthapa.aere.app.lessons.listening"
    /// App → keyboard: the lesson closed; stop posting now.
    public static let stoppedName = "com.sanskarthapa.aere.app.lessons.stopped"
    /// How long one "listening" lasts in the keyboard.
    public static let listeningWindow: TimeInterval = 90
    /// How often the app repeats "listening" while a lesson is open.
    public static let renewInterval: TimeInterval = 40
    public static let recordsKey = "keyboard.events"
    public static let recordLimit = 20

    // MARK: Keyboard side

    @MainActor private static var listeningUntil: TimeInterval = 0
    @MainActor private static var observer: DarwinNotificationObserver?
    @MainActor private static var trackpadMoved = false
    @MainActor private static var trackpadMovedVertically = false

    /// Starts hearing the app's listening / stopped notices (once per keyboard process; call from `viewDidLoad`).
    @MainActor
    public static func startListening() {
        guard observer == nil else { return }
        observer = DarwinNotificationObserver(names: [listeningName, stoppedName]) { name in
            MainActor.assumeIsolated {
                if name == listeningName {
                    listeningUntil = Date().timeIntervalSince1970 + listeningWindow
                    // Answer every announcement, not only the first: a new lesson session (a relaunched app) talks to a
                    // keyboard process that may still be listening for the previous one, and waits for this answer.
                    post(.channelReady)
                } else {
                    listeningUntil = 0
                }
            }
        }
    }

    /// Whether a lesson is listening right now.
    @MainActor public static var isListening: Bool { Date().timeIntervalSince1970 < listeningUntil }

    /// Tells the app the keyboard did `event`. Does nothing unless a lesson is listening.
    @MainActor
    public static func post(_ event: KeyboardEvent, detail: String? = nil) {
        guard isListening else { return }
        CFNotificationCenterPostNotification(CFNotificationCenterGetDarwinNotifyCenter(),
                                             CFNotificationName(event.darwinName as CFString), nil, nil, true)
        appendRecord(KeyboardEventRecord(event: event, detail: detail))
    }

    /// One trackpad step (call for each cursor move during a space-bar drag); `endTrackpadGesture` posts the result.
    @MainActor
    public static func noteTrackpadStep(vertical: Bool) {
        guard isListening else { return }
        if vertical { trackpadMovedVertically = true } else { trackpadMoved = true }
    }

    /// The space-bar drag ended: posts `trackpadMovedVertically` or `trackpadMoved` if the cursor moved.
    @MainActor
    public static func endTrackpadGesture() {
        defer { trackpadMoved = false; trackpadMovedVertically = false }
        if trackpadMovedVertically {
            post(.trackpadMovedVertically, detail: "vertical")
        } else if trackpadMoved {
            post(.trackpadMoved, detail: "horizontal")
        }
    }

    // MARK: App side

    /// "A lesson is open" (repeat every `renewInterval`, and when the keyboard appears).
    public static func announceListening() { postDarwin(listeningName) }

    /// "The lesson closed."
    public static func announceStopped() { postDarwin(stoppedName) }

    /// Events stored in the App Group (Full Access only), oldest first.
    public static func records(since date: Date? = nil, defaults: UserDefaults = AppGroupConfig.defaults) -> [KeyboardEventRecord] {
        guard let data = defaults.data(forKey: recordsKey),
              let all = try? JSONDecoder().decode([KeyboardEventRecord].self, from: data) else { return [] }
        guard let date else { return all }
        return all.filter { $0.at >= date.timeIntervalSince1970 }
    }

    public static func clearRecords(defaults: UserDefaults = AppGroupConfig.defaults) {
        defaults.removeObject(forKey: recordsKey)
    }

    /// Adds a record, keeping the last `recordLimit`.
    public static func appendRecord(_ record: KeyboardEventRecord, defaults: UserDefaults = AppGroupConfig.defaults) {
        var all = records(defaults: defaults)
        all.append(record)
        if all.count > recordLimit { all.removeFirst(all.count - recordLimit) }
        if let data = try? JSONEncoder().encode(all) { defaults.set(data, forKey: recordsKey) }
    }

    private static func postDarwin(_ name: String) {
        CFNotificationCenterPostNotification(CFNotificationCenterGetDarwinNotifyCenter(),
                                             CFNotificationName(name as CFString), nil, nil, true)
    }

    /// App side: calls `handler` on the main queue for every known event the keyboard posts, until deallocated.
    public final class Observer {
        private let observer: DarwinNotificationObserver

        public init(events: [KeyboardEvent] = KeyboardEvent.known, handler: @escaping (KeyboardEvent) -> Void) {
            observer = DarwinNotificationObserver(names: events.map(\.darwinName)) { name in
                if let event = KeyboardEvent(darwinName: name) { handler(event) }
            }
        }
    }
}
