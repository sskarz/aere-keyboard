import AVFAudio
import Foundation
import Observation
import UIKit

// Dictation outside the keyboard (master list B1): the state machine behind "Dictate with Aere", the Control Center
// control, the Live Activity's buttons and Home's "Try it" button. It records in the app, transcribes with the
// keyboard's engines, runs the person's cleanup style and spoken formatting, copies the text and holds it for the
// keyboard's Paste chip.
//
//   idle ──start──▶ recording ──stop / max length / interruption──▶ transcribing ──▶ done (copied + held)
//     ▲                 │                                               │
//     └────cancel───────┴──────────── failure (no mic, no model, nothing heard) ────▶ failed
//
// Everything that touches the system sits behind a protocol (microphone, recognizer, cleanup, Live Activity,
// clipboard and store), so the flow is unit tested with fakes (`OutsideDictationTests`). The real pieces are in
// `OutsideDictationEngine.swift` and `OutsideDictationLiveActivity.swift`.

// MARK: - State

enum OutsideDictationFailure: Error, Equatable, Sendable {
    /// The microphone isn't allowed (or was never asked, and Aere is in the background so it can't ask).
    case microphoneDenied
    /// iOS wouldn't start the microphone (another app holds it, a call, no input).
    case microphoneUnavailable
    /// Neither Apple's speech model nor Parakeet is on this iPhone yet.
    case speechModelMissing
    case nothingHeard

    var message: String {
        switch self {
        case .microphoneDenied: return "Allow the microphone for Aere in Settings."
        case .microphoneUnavailable: return "The microphone is busy. Try again."
        case .speechModelMissing: return "Open Aere to finish downloading the speech model."
        case .nothingHeard: return "No speech heard."
        }
    }
}

enum OutsideDictationPhase: Equatable {
    case idle
    case recording(startedAt: Date)
    case transcribing(startedAt: Date)
    /// Copied to the clipboard and held for the keyboard.
    case done(HeldDictation)
    case failed(OutsideDictationFailure)

    var isBusy: Bool {
        switch self {
        case .recording, .transcribing: return true
        default: return false
        }
    }
}

enum OutsideDictationMicPermission: Equatable {
    case granted, denied, undetermined
}

// MARK: - Seams

/// The microphone: an audio session plus an input tap. Buffers and levels arrive on the main actor.
@MainActor
protocol OutsideDictationAudioSource: AnyObject {
    var permission: OutsideDictationMicPermission { get }
    func requestPermission() async -> Bool
    /// Opens the session and starts the input. `onInterruption`: a call or Siri took the microphone.
    func start(onBuffer: @escaping @MainActor (AVAudioPCMBuffer) -> Void,
               onLevel: @escaping @MainActor (Float) -> Void,
               onInterruption: @escaping @MainActor () -> Void) async throws
    func stop() async
}

/// The speech engine for one dictation: the keyboard's Apple and Parakeet engines.
@MainActor
protocol OutsideDictationRecognizer: AnyObject {
    /// Readies an engine, or throws `OutsideDictationFailure.speechModelMissing`.
    func begin(onPartial: @escaping @MainActor (String) -> Void) async throws
    func append(_ buffer: AVAudioPCMBuffer)
    /// The final transcript (may be empty).
    func finish(heardSeconds: Double) async -> String
    func cancel()
}

/// Spoken symbols, My Words, spoken formatting and the cleanup style, as the keyboard applies them.
@MainActor
protocol OutsideDictationPolishing: AnyObject {
    /// `staysOnPhone`: Incognito was on at some time, so the person's own cleanup provider doesn't get it.
    func polish(_ transcript: String, staysOnPhone: Bool) async -> String
}

/// The Live Activity. The controller decides what it says; this only shows it.
@MainActor
protocol OutsideDictationActivityPresenting: AnyObject {
    func start(_ state: AereDictationActivityAttributes.ContentState)
    func update(_ state: AereDictationActivityAttributes.ContentState)
    /// Shows `state` for `dismissAfter` seconds, then the activity goes (nil: it goes now).
    func end(_ state: AereDictationActivityAttributes.ContentState?, dismissAfter: TimeInterval)
}

/// Where a finished dictation goes: the clipboard, `HeldDictationStore` and Home's "last dictation".
@MainActor
protocol OutsideDictationDelivering: AnyObject {
    /// Allocates a monotonic delivery ticket from this output's backing store.
    func nextSequence() -> Int
    /// `isPrivate`: Incognito was on at some time. The text is copied and nothing of it is kept.
    func deliver(_ dictation: HeldDictation, isPrivate: Bool)
}

// MARK: - Controller

@MainActor
@Observable
final class OutsideDictationController {
    // The app's one controller, `OutsideDictationController.shared`, is built in `OutsideDictationEngine.swift`.

    /// A dictation stops itself after this long (the Live Activity is also marked stale then).
    static let maxDuration: TimeInterval = 5 * 60
    /// How long the finished Live Activity stays up ("Copied · paste in Aere keyboard").
    static let doneDismissal: TimeInterval = 4
    static let failedDismissal: TimeInterval = 6

    private(set) var phase: OutsideDictationPhase = .idle
    /// The words heard so far, while recording.
    private(set) var liveText = ""
    private(set) var level: Float = 0

    @ObservationIgnored private let audio: any OutsideDictationAudioSource
    @ObservationIgnored private let makeRecognizer: @MainActor () -> any OutsideDictationRecognizer
    @ObservationIgnored private let polisher: any OutsideDictationPolishing
    @ObservationIgnored private let activity: any OutsideDictationActivityPresenting
    @ObservationIgnored private let output: any OutsideDictationDelivering
    @ObservationIgnored private let now: () -> Date
    @ObservationIgnored private let isInBackground: @MainActor () -> Bool
    @ObservationIgnored private let isIncognito: @MainActor () -> Bool

    @ObservationIgnored private var recognizer: (any OutsideDictationRecognizer)?
    @ObservationIgnored private var heardSeconds: Double = 0
    /// Incognito was on at some time during this dictation (the switch is in the keyboard, another process).
    @ObservationIgnored private var wasPrivate = false
    @ObservationIgnored private var lastActivityUpdate: Date?
    @ObservationIgnored private var lastActivityState: AereDictationActivityAttributes.ContentState?
    @ObservationIgnored private var maxDurationTask: Task<Void, Never>?
    /// Bumped by every start and cancel, so a stop or a late callback from an earlier dictation does nothing.
    @ObservationIgnored private var generation = 0
    @ObservationIgnored private var stopTask: Task<OutsideDictationCommandResult, Never>?
    @ObservationIgnored private var maxDurationOverride: TimeInterval?

    init(audio: any OutsideDictationAudioSource,
         recognizer: @escaping @MainActor () -> any OutsideDictationRecognizer,
         polisher: any OutsideDictationPolishing,
         activity: any OutsideDictationActivityPresenting,
         output: any OutsideDictationDelivering,
         now: @escaping () -> Date = Date.init,
         isInBackground: @escaping @MainActor () -> Bool = { UIApplication.shared.applicationState == .background },
         isIncognito: @escaping @MainActor () -> Bool = { AppGroupConfig.isIncognitoStillOn() },
         maxDuration: TimeInterval? = nil) {
        self.audio = audio
        self.makeRecognizer = recognizer
        self.polisher = polisher
        self.activity = activity
        self.output = output
        self.now = now
        self.isInBackground = isInBackground
        self.isIncognito = isIncognito
        self.maxDurationOverride = maxDuration
    }

    // MARK: Commands

    func handle(_ command: OutsideDictationCommand) async -> OutsideDictationCommandResult {
        switch command {
        case .toggle:
            switch phase {
            case .recording: return await stop()
            // A second press while it transcribes waits for the same result.
            case .transcribing: return await stopTask?.value ?? .idle
            default: return await start()
            }
        case .stop:
            return await stop()
        case .cancel:
            return cancel()
        }
    }

    /// Opens the microphone and the Live Activity. Returns once recording (or why it couldn't).
    @discardableResult
    func start() async -> OutsideDictationCommandResult {
        guard !phase.isBusy else { return .idle }
        generation &+= 1
        let current = generation
        liveText = ""
        level = 0
        heardSeconds = 0
        wasPrivate = isIncognito()

        // 1. The microphone permission. In the background iOS can't show the prompt: Aere has to come forward.
        switch audio.permission {
        case .granted: break
        case .denied: return fail(.microphoneDenied, activityShown: false)
        case .undetermined:
            if isInBackground() { return .needsForeground }
            guard await audio.requestPermission() else { return fail(.microphoneDenied, activityShown: false) }
            guard current == generation else { return .cancelled }
        }

        // 2. A speech engine (no Live Activity yet: nothing records if there's none).
        let recognizer = makeRecognizer()
        do {
            try await recognizer.begin { [weak self] text in
                guard let self, current == self.generation, case .recording = self.phase else { return }
                self.liveText = text
                self.pushRecordingActivity()
            }
        } catch {
            recognizer.cancel()
            return fail(error as? OutsideDictationFailure ?? .speechModelMissing, activityShown: false)
        }
        guard current == generation else { recognizer.cancel(); return .cancelled }
        self.recognizer = recognizer

        // 3. The Live Activity, before the microphone opens: an AudioRecordingIntent must show one while it records.
        let startedAt = now()
        phase = .recording(startedAt: startedAt)
        let initial = OutsideDictationActivityContent.recording(startedAt: startedAt)
        activity.start(initial)
        lastActivityState = initial
        lastActivityUpdate = startedAt

        // 4. The microphone.
        do {
            try await audio.start(onBuffer: { [weak self] buffer in
                guard let self, current == self.generation, case .recording = self.phase else { return }
                self.notePrivacy()
                self.heardSeconds += Double(buffer.frameLength) / max(1, buffer.format.sampleRate)
                self.recognizer?.append(buffer)
            }, onLevel: { [weak self] level in
                guard let self, current == self.generation, case .recording = self.phase else { return }
                self.level = level
                self.pushRecordingActivity()
            }, onInterruption: { [weak self] in
                guard let self, current == self.generation, case .recording = self.phase else { return }
                AppGroupConfig.appendLog("Outside", "Interrupted: keeping what was heard")
                Task { await self.stop() }
            })
        } catch {
            recognizer.cancel()
            self.recognizer = nil
            AppGroupConfig.appendLog("Outside", "Microphone didn't start: \(error.localizedDescription)")
            // From the background iOS may refuse to start recording: the intent brings Aere forward and retries.
            if isInBackground() {
                phase = .idle
                activity.end(nil, dismissAfter: 0)
                return .needsForeground
            }
            return fail(.microphoneUnavailable, activityShown: true)
        }
        guard current == generation else { return .cancelled }

        let limit = maxDurationOverride ?? Self.maxDuration
        maxDurationTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(limit * 1_000_000_000))
            guard !Task.isCancelled, let self, current == self.generation, case .recording = self.phase else { return }
            AppGroupConfig.appendLog("Outside", "Stopped at the \(Int(limit)) s limit")
            await self.stop()
        }
        AppGroupConfig.appendLog("Outside", "Recording")
        return .started
    }

    /// Stops the microphone, transcribes, polishes, copies and holds. Returns the text.
    @discardableResult
    func stop() async -> OutsideDictationCommandResult {
        if case .transcribing = phase { return await stopTask?.value ?? .idle }
        guard case .recording(let startedAt) = phase, let recognizer else { return .idle }
        let current = generation
        maxDurationTask?.cancel()
        maxDurationTask = nil
        phase = .transcribing(startedAt: startedAt)
        let sequence = output.nextSequence()
        notePrivacy()
        activity.update(OutsideDictationActivityContent.transcribing(startedAt: startedAt))
        let task = Task { @MainActor [weak self] () -> OutsideDictationCommandResult in
            guard let self else { return .idle }
            await self.audio.stop()
            let raw = await recognizer.finish(heardSeconds: self.heardSeconds)
            guard current == self.generation else { return .cancelled }
            let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else {
                self.recognizer = nil
                return self.fail(.nothingHeard, activityShown: true, startedAt: startedAt)
            }
            self.notePrivacy()
            let polished = await self.polisher.polish(trimmed, staysOnPhone: self.wasPrivate)
            guard current == self.generation else { return .cancelled }
            let text = polished.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? trimmed : polished
            let duration = self.now().timeIntervalSince(startedAt)
            let held = HeldDictation(source: .app, text: text, duration: duration, createdAt: self.now(), sequence: sequence)
            self.notePrivacy()
            self.output.deliver(held, isPrivate: self.wasPrivate)
            self.recognizer = nil
            self.phase = .done(held)
            self.liveText = ""
            self.activity.end(OutsideDictationActivityContent.copied(startedAt: startedAt, text: text, isPrivate: self.wasPrivate),
                              dismissAfter: Self.doneDismissal)
            AppGroupConfig.appendLog("Outside", "Copied\(self.wasPrivate ? "" : " and held") (\(text.count) chars, \(Int(duration)) s)")
            return .finished(text: text)
        }
        stopTask = task
        let result = await task.value
        stopTask = nil
        return result
    }

    /// Drops the recording (or the transcription in flight). Nothing is copied or held.
    @discardableResult
    func cancel() -> OutsideDictationCommandResult {
        guard phase.isBusy else { return .idle }
        generation &+= 1
        maxDurationTask?.cancel()
        maxDurationTask = nil
        recognizer?.cancel()
        recognizer = nil
        stopTask?.cancel() // with a cleanup under way and its request
        let audio = self.audio
        Task { await audio.stop() }
        phase = .idle
        liveText = ""
        level = 0
        activity.end(nil, dismissAfter: 0)
        AppGroupConfig.appendLog("Outside", "Cancelled")
        return .cancelled
    }

    /// Back to idle once Home has shown the result (it stays in Home's "last dictation" and the store).
    func acknowledge() {
        if !phase.isBusy { phase = .idle }
    }

    // MARK: Private

    private func notePrivacy() {
        if !wasPrivate, isIncognito() { wasPrivate = true }
    }

    private func fail(_ failure: OutsideDictationFailure, activityShown: Bool,
                      startedAt: Date? = nil) -> OutsideDictationCommandResult {
        maxDurationTask?.cancel()
        maxDurationTask = nil
        phase = .failed(failure)
        liveText = ""
        if activityShown {
            activity.end(OutsideDictationActivityContent.failed(startedAt: startedAt ?? now(), message: failure.message),
                         dismissAfter: Self.failedDismissal)
        }
        AppGroupConfig.appendLog("Outside", "Failed: \(failure)")
        return .failed(message: failure.message)
    }

    /// The activity's level and words, at most once per `OutsideDictationActivityContent.updateInterval`, and only
    /// when what it shows changed.
    private func pushRecordingActivity() {
        guard case .recording(let startedAt) = phase else { return }
        let time = now()
        if let last = lastActivityUpdate, time.timeIntervalSince(last) < OutsideDictationActivityContent.updateInterval {
            return
        }
        let state = OutsideDictationActivityContent.recording(startedAt: startedAt, level: Double(level), words: liveText)
        guard state != lastActivityState else { return }
        lastActivityState = state
        lastActivityUpdate = time
        activity.update(state)
    }
}

// MARK: - Delivery

/// The real delivery: the clipboard, the keyboard's Paste chip (`HeldDictationStore`) and Home's last dictation.
@MainActor
final class OutsideDictationOutput: OutsideDictationDelivering {
    private let defaults: UserDefaults
    private let pasteboard: () -> UIPasteboard?
    /// Tells Save What You Copy that this copy is not to be kept, also once Incognito has ended.
    private let passOverCopy: (Int) -> Void

    init(defaults: UserDefaults = AppGroupConfig.defaults, pasteboard: @escaping () -> UIPasteboard? = { .general },
         passOverCopy: @escaping (Int) -> Void = { AppGroupConfig.clipboardCaptureHandledChange = $0 }) {
        self.defaults = defaults
        self.pasteboard = pasteboard
        self.passOverCopy = passOverCopy
    }

    func nextSequence() -> Int {
        HeldDictationStore.nextSequence(defaults: defaults)
    }

    func deliver(_ dictation: HeldDictation, isPrivate: Bool) {
        if HeldDictationStore.isStale(dictation, defaults: defaults) {
            return
        }
        let pasteboard = self.pasteboard()
        pasteboard?.string = dictation.text
        guard !isPrivate else {
            if let pasteboard { passOverCopy(pasteboard.changeCount) }
            // An older one still waiting would be pasted in place of this one.
            if let old = HeldDictationStore.current(defaults: defaults), old.source == .app {
                HeldDictationStore.clear(id: old.id, defaults: defaults)
            }
            HeldDictationStore.noteSequence(dictation.sequence, defaults: defaults)
            return
        }
        if HeldDictationStore.hold(dictation, defaults: defaults) {
            OutsideDictationHistory.record(dictation, defaults: defaults)
        }
    }
}

/// Home's "Last dictation" (kept after the held copy expires), in the App Group. It is part of the dictation history: as
/// old as that at most, and gone when the person clears the history or turns it off (`clearDictationHistory`).
enum OutsideDictationHistory {
    private static let key = AppGroupConfig.lastOutsideDictationKey

    static func record(_ dictation: HeldDictation, defaults: UserDefaults = AppGroupConfig.defaults,
                       isHistoryOn: Bool = AppGroupConfig.dictationHistoryEnabled) {
        guard isHistoryOn, let data = try? JSONEncoder().encode(dictation) else { return }
        defaults.set(data, forKey: key)
    }

    static func last(defaults: UserDefaults = AppGroupConfig.defaults, now: Date = Date(),
                     isHistoryOn: Bool = AppGroupConfig.dictationHistoryEnabled) -> HeldDictation? {
        guard let item = defaults.data(forKey: key).flatMap({ try? JSONDecoder().decode(HeldDictation.self, from: $0) })
        else { return nil }
        // Off or too old: versions before 1.1 kept it for good.
        guard isHistoryOn, now.timeIntervalSince(item.createdAt) < DictationHistory.maxAge else {
            clear(defaults: defaults)
            return nil
        }
        return item
    }

    static func clear(defaults: UserDefaults = AppGroupConfig.defaults) {
        defaults.removeObject(forKey: key)
    }
}
