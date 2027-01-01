import AVFAudio
import Foundation
import Speech
import UIKit
import WebKit

/// Weak wrapper to prevent WKUserContentController from retaining the engine.
private final class WeakScriptMessageHandler: NSObject, WKScriptMessageHandler {
    weak var target: WKScriptMessageHandler?
    init(target: WKScriptMessageHandler) {
        self.target = target
    }
    func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
        target?.userContentController(userContentController, didReceive: message)
    }
}

/// Maps raw microphone dB to a 0…1 waveform level relative to the mic's own range. WebKit's getUserMedia
/// with noise suppression delivers speech at very different absolute levels per device, so a fixed dB
/// window left the waveform flat on device. The floor follows quiet input quickly down and slowly up; the
/// peak follows loud input quickly up and slowly down; the window is never narrower than 18 dB.
struct MicLevelNormalizer {
    private(set) var floorDB: Float = -65
    private(set) var peakDB: Float = -35
    private var primed = false

    mutating func level(forDecibels rawDB: Float) -> Float {
        let db = rawDB.isFinite ? max(-100, min(0, rawDB)) : -100
        if !primed {
            // Recording starts in (relative) silence: seed the floor from this microphone's first chunk.
            primed = true
            floorDB = db
            peakDB = db + 18
        }
        floorDB = db < floorDB ? floorDB + (db - floorDB) * 0.5 : floorDB + (db - floorDB) * 0.01
        peakDB = db > peakDB ? db : peakDB + (db - peakDB) * 0.03
        let span = max(18, peakDB - floorDB)
        let x = max(0, min(1, (db - floorDB - 3) / span))
        return 0.12 + 0.88 * Float(pow(Double(x), 0.75))
    }
}

/// Decides when a dictation has gone quiet. Speech = a chunk at least `speechMarginDB` above the
/// microphone's adaptive noise floor (`MicLevelNormalizer.floorDB`), and above `minimumSpeechDB`.
struct SilenceWatch {
    static let speechMarginDB: Float = 12
    static let minimumSpeechDB: Float = -60
    private var startedAt: Date?
    private var lastSpeechAt: Date?
    private var fired = false
    var heardSpeech: Bool { lastSpeechAt != nil }

    /// Records one audio chunk's level; returns true exactly once, when the dictation should end.
    mutating func record(decibels: Float, floorDecibels: Float, at now: Date, silenceTimeout: TimeInterval,
                         noSpeechTimeout: TimeInterval) -> Bool {
        if startedAt == nil { startedAt = now }
        if decibels > max(Self.minimumSpeechDB, floorDecibels + Self.speechMarginDB) { lastSpeechAt = now }
        guard !fired else { return false }
        let quiet: Bool
        if let lastSpeechAt {
            quiet = now.timeIntervalSince(lastSpeechAt) >= silenceTimeout
        } else {
            quiet = now.timeIntervalSince(startedAt ?? now) >= noSpeechTimeout
        }
        if quiet { fired = true }
        return quiet
    }
}

/// Notices a capture that stopped delivering audio in the middle of a dictation. While it runs, the capture page posts
/// a chunk about every 43 ms. Sometimes it posts nothing at all: WebKit interrupted or suspended its `AudioContext`, or
/// muted or ended its microphone track (another sound took the audio session, such as a notification, Siri, a call or
/// a route change), or its process stopped answering. Before this, nothing noticed, because `SilenceWatch` only runs
/// when a chunk arrives. The dictation stayed in "recording" with the live caption and the levels frozen and the
/// microphone still on.
///
/// - No audio for `restartAfter`, and the page doesn't say it is interrupted: start the page's capture again with a
///   new getUserMedia and AudioContext. The same dictation goes on, and the gap is missing audio. This is tried
///   `maximumRestarts` times, `restartSpacing` apart.
/// - The page says it's interrupted: it heals itself (resumes the context, reopens the track). Quiet counts again from
///   when it's back.
/// - Give up after `giveUpAfter` with no audio, an interruption longer than `interruptionPatience`, or no first audio
///   within `startupPatience`. The dictation then finishes with what was heard, and the bar says the microphone
///   stopped.
struct CaptureWatch: Equatable {
    static let restartAfter: TimeInterval = 2
    static let restartSpacing: TimeInterval = 3
    static let maximumRestarts = 2
    static let giveUpAfter: TimeInterval = 8
    static let interruptionPatience: TimeInterval = 15
    /// A cold start loads the page and opens the microphone first. Normally that takes well under 2 s.
    static let startupPatience: TimeInterval = 12

    enum Action: Equatable {
        case none
        /// Start the page's capture again.
        case restart
        /// Finish the dictation with what was heard.
        case giveUp
    }

    enum Change: Equatable {
        case interrupted
        case resumed(after: TimeInterval)
    }

    private(set) var startedAt: TimeInterval
    /// When the last chunk arrived; nil before the first one.
    private(set) var lastAudio: TimeInterval?
    /// Since when the page has said its capture is interrupted; nil while it isn't.
    private(set) var interruptedSince: TimeInterval?
    private(set) var restarts = 0
    private var lastRestartAt: TimeInterval?
    private(set) var gaveUp = false

    init(startedAt: TimeInterval) {
        self.startedAt = startedAt
    }

    mutating func heardAudio(at time: TimeInterval) {
        lastAudio = max(lastAudio ?? time, time)
        // Audio is flowing again: a later stall gets its own restarts.
        restarts = 0
        lastRestartAt = nil
    }

    /// The page reported its context and track. Returns what changed, if anything.
    mutating func page(interrupted: Bool, at time: TimeInterval) -> Change? {
        if interrupted {
            guard interruptedSince == nil else { return nil }
            interruptedSince = time
            return .interrupted
        }
        guard let since = interruptedSince else { return nil }
        interruptedSince = nil
        if lastAudio != nil { lastAudio = max(lastAudio ?? time, time) } else { startedAt = max(startedAt, time) }
        return .resumed(after: time - since)
    }

    /// What to do at `now`. `.giveUp` is returned once.
    mutating func check(now: TimeInterval) -> Action {
        guard !gaveUp else { return .none }
        if let since = interruptedSince {
            guard now - since > Self.interruptionPatience else { return .none }
            gaveUp = true
            return .giveUp
        }
        guard let lastAudio else {
            guard now - startedAt > Self.startupPatience else { return .none }
            gaveUp = true
            return .giveUp
        }
        let quiet = now - lastAudio
        if quiet >= Self.giveUpAfter {
            gaveUp = true
            return .giveUp
        }
        if quiet >= Self.restartAfter, restarts < Self.maximumRestarts,
           lastRestartAt.map({ now - $0 >= Self.restartSpacing }) ?? true {
            restarts += 1
            lastRestartAt = now
            return .restart
        }
        return .none
    }

    /// Seconds without audio at `now` (0 before the first chunk).
    func quietSeconds(at now: TimeInterval) -> TimeInterval {
        lastAudio.map { max(0, now - $0) } ?? 0
    }
}

/// While a dictation records, checks from a background queue that the main thread still answers. If it doesn't for
/// `threshold`, that goes in the App Group log, written from the background so it lands even while the main thread
/// is stuck, and so does how long the stall lasted once it ends. This tells a frozen bar caused by a main-thread hang
/// apart from one caused by a capture that stopped (which `CaptureWatch` logs).
final class MainThreadStallWatch: @unchecked Sendable {
    static let threshold: CFTimeInterval = 1
    static let interval: DispatchTimeInterval = .milliseconds(250)

    private let queue = DispatchQueue(label: "com.sanskarthapa.aere.keyboard.stallwatch", qos: .utility)
    // All below: on `queue`.
    private var timer: DispatchSourceTimer?
    private var pingSentAt: CFTimeInterval?
    private var reportedStall = false
    private var session = 0

    func start() {
        queue.async { [self] in
            stopOnQueue()
            session &+= 1
            let timer = DispatchSource.makeTimerSource(queue: queue)
            timer.schedule(deadline: .now() + Self.interval, repeating: Self.interval, leeway: .milliseconds(50))
            timer.setEventHandler { [weak self] in self?.tick() }
            timer.resume()
            self.timer = timer
        }
    }

    func stop() {
        queue.async { [self] in stopOnQueue() }
    }

    private func stopOnQueue() {
        timer?.cancel()
        timer = nil
        pingSentAt = nil
        reportedStall = false
    }

    private func tick() {
        let now = CACurrentMediaTime()
        if let sent = pingSentAt {
            if !reportedStall, now - sent >= Self.threshold {
                reportedStall = true
                AppGroupConfig.appendLog("KeyboardExt", String(format: "Main thread not answering for %.1f s while dictating", now - sent))
            }
            return
        }
        pingSentAt = now
        let session = self.session
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            let answered = CACurrentMediaTime()
            self.queue.async {
                guard session == self.session, let sent = self.pingSentAt else { return }
                if self.reportedStall {
                    AppGroupConfig.appendLog("KeyboardExt", String(format: "Main thread stalled for %.1f s while dictating", answered - sent))
                }
                self.pingSentAt = nil
                self.reportedStall = false
            }
        }
    }
}

/// One dictation start, from the mic press to the first audio, as one log line: how long ago the capture web view
/// and its page were made (negative = before the press, i.e. the warm-up paid off), when the page was asked to
/// start, how long getUserMedia took, and when the first chunk arrived. The first chunk holds the audio recorded
/// before it, so "first audio" is the chunk's arrival minus its length. On a device this shows whether a slow start
/// is WebKit's microphone or the page.
struct CaptureTimeline {
    let pressedAt: CFTimeInterval
    var webViewCreatedAt: CFTimeInterval?
    var pageLoadedAt: CFTimeInterval?
    var scriptAt: CFTimeInterval?
    var startedAt: CFTimeInterval?
    var getUserMediaMs: Double?

    init(pressedAt: CFTimeInterval, webViewCreatedAt: CFTimeInterval?, pageLoadedAt: CFTimeInterval?) {
        self.pressedAt = pressedAt
        self.webViewCreatedAt = webViewCreatedAt
        self.pageLoadedAt = pageLoadedAt
    }

    func firstAudioLine(at arrival: CFTimeInterval, chunkSeconds: Double) -> String {
        func rel(_ t: CFTimeInterval?) -> String {
            guard let t else { return "-" }
            let value = Int(((t - pressedAt) * 1000).rounded())
            return value >= 0 ? "+\(value)" : "\(value)"
        }
        let gum = getUserMediaMs.map { "\(Int($0.rounded()))" } ?? "-"
        return "Capture timeline: first audio \(rel(arrival - chunkSeconds)) ms after mic press (web view \(rel(webViewCreatedAt)), "
            + "page \(rel(pageLoadedAt)), start \(rel(scriptAt)), getUserMedia \(gum) ms, started \(rel(startedAt)), "
            + "first chunk \(rel(arrival)))"
    }
}

enum DictationEngineError: LocalizedError {
    case speechRecognizerUnavailable
    case onDeviceRecognitionUnavailable
    case noTranscript

    var errorDescription: String? {
        switch self {
        case .speechRecognizerUnavailable:
            return "Dictation isn't available right now. Try again in a moment."
        case .onDeviceRecognitionUnavailable:
            return "On-device dictation isn't available for this language"
        case .noTranscript:
            return "No speech detected."
        }
    }
}

enum CaptureState {
    case unloaded, loading(WKWebView), idle(WKWebView)
    var webView: WKWebView? { switch self { case .unloaded: nil; case .loading(let webView), .idle(let webView): webView } }
}
enum DictationPhase: Equatable { case idle, recording(receivedAudio: Bool), stopping }
enum RecoveryRecording {
    case none, active(DictationRecordingFile), failed, taken; var file: DictationRecordingFile? { if case .active(let file) = self { file } else { nil } }
}
private enum HeldCapture { case none, holding(chunks: [(data: Data, sampleRate: Double)], seconds: Double, timer: Timer?) }
private enum MicrophoneRequest {
    case none, asked(at: CFTimeInterval, scriptAt: CFTimeInterval?)
    var askedAt: CFTimeInterval? { if case .asked(let at, _) = self { at } else { nil } }
    var scriptAt: CFTimeInterval? { if case .asked(_, let scriptAt) = self { scriptAt } else { nil } }
}
private struct StopPagePlan: OptionSet {
    let rawValue: UInt8
    static let replace = StopPagePlan(rawValue: 1 << 0), release = StopPagePlan(rawValue: 1 << 1)
}

/// Captures microphone audio directly inside the keyboard extension using a
/// hidden 1x1 WKWebView loaded with an https://*.example secure context and
/// navigator.mediaDevices.getUserMedia({ audio: true }).
///
/// WebKit routes hardware mic capture through its out-of-process WebKit.GPU XPC
/// service, bypassing the keyboard extension's CoreAudio sandbox block even when
/// the containing app is completely force-closed.
///
/// Recognition always runs on device (`requiresOnDeviceRecognition`), so audio and text never leave the
/// iPhone. If the current language has no on-device model, dictation does not start and `onError` says why.
@MainActor
final class WebViewDictationEngine: NSObject, WKUIDelegate, WKNavigationDelegate, WKScriptMessageHandler {
    private(set) var capture: CaptureState = .unloaded
    /// `.stopping`: between ✓ and the page confirming it stopped, the tail audio is still transcribed, nothing else.
    private(set) var phase: DictationPhase = .idle
    private var pendingStart = false
    private var webView: WKWebView? { capture.webView }
    private var isPageLoaded: Bool { if case .idle = capture { true } else { false } }
    private var isRecording: Bool { if case .recording = phase { true } else { false } }
    private var isStopping: Bool { if case .stopping = phase { true } else { false } }
    /// When the mic was pressed and how far the capture got, for one "Capture timeline" log line per start.
    private var timeline: CaptureTimeline?
    private var webViewCreatedAt: CFTimeInterval?
    private var pageLoadedAt: CFTimeInterval?

    private var capturedSampleRate: Double = 48_000

    private var backend: (any SpeechRecognitionBackend)?
    /// A 16 kHz copy of this dictation's audio for Parakeet's final pass (Settings › Dictation › Speech Model), nil
    /// when Parakeet isn't loaded or loading. Apple's recognizer gets the same audio for the live caption either way.
    private var parakeetAudio: ParakeetAudioBuffer?
    /// Which engine wrote the last dictation's final text, for logs and tests.
    private(set) var lastFinalTextEngine: String = ""
    private var latestPartialText: String = ""
    /// The last piece typing ended (`splitDictation`), while its text is being finished.
    private var earlierPiece: Task<String, Never>?
    /// Recording: the microphone is open for a dictation.
    var isListening: Bool { isRecording }
    /// Someone spoke since typing ended the last piece, and no caption has shown it yet.
    var hasUnheardSpeech: Bool { silenceWatch.heardSpeech && latestPartialText.isEmpty }
    /// Names and words to bias recognition toward (contacts, text replacements), set by the view model.
    var contextualStrings: [String] = []
    /// The recognizer the last dictation used, for logs.
    private(set) var lastBackendName: String = ""
    private var receivedFirstChunk: Bool { if case .recording(let received) = phase { received } else { false } }
    private var startToken: KeyboardSignpost.Token?
    private var firstPartialToken: KeyboardSignpost.Token?

    /// A dictation has started, but the capture page is still loading: nothing said now is heard.
    var isWaitingForPage: Bool { isRecording && pendingStart }
    /// Called when a dictation's first audio arrives, before that audio's level. Not for one that goes on with open mic's
    /// held capture, nor for the synthetic speech of Debug builds: neither waits for a page.
    var onFirstAudio: (() -> Void)?
    /// 0…1 level for the waveform, already adapted to this microphone's noise floor and speaking level.
    var onLevel: ((Float) -> Void)?
    private var levelNormalizer = MicLevelNormalizer()
    var onPartialText: ((String) -> Void)?
    var onError: ((String) -> Void)?
    /// Called once when the speaker has been quiet for `silenceTimeout` after speaking (or for
    /// `noSpeechTimeout` without ever speaking). The view model finishes the dictation.
    var onSilenceTimeout: (() -> Void)?
    var silenceTimeout: TimeInterval = 8
    var noSpeechTimeout: TimeInterval = 20
    private var silenceWatch = SilenceWatch()
    /// Called once when the capture stopped delivering audio and didn't come back (`CaptureWatch`). The view model
    /// finishes the dictation with what was heard, and says the microphone stopped.
    var onCaptureStalled: (() -> Void)?
    private var captureWatch: CaptureWatch?
    private var captureWatchTimer: Timer?
    /// After the dictation, replace a stalled capture's page or release it when the keyboard is gone.
    private var stopPlan: StopPagePlan = []
    private let stallWatch = MainThreadStallWatch()
    /// How often `CaptureWatch` is checked while recording.
    static let captureWatchInterval: TimeInterval = 0.5
    /// Longest a ✓ waits for the page to confirm it stopped. A page whose process stopped answering never confirms.
    static let pageStopTimeout: TimeInterval = 1
    /// The clock `CaptureWatch` runs on (tests move it by hand).
    var now: () -> CFTimeInterval = { CACurrentMediaTime() }
    /// Makes each dictation's recognizer (tests put a fake one in).
    var makeBackend: ([String]) throws -> any SpeechRecognitionBackend = { strings in
        #if DEBUG
        // Debug builds: the synthetic speech script, if set (a test's own fake backend replaces this closure).
        if let synthetic = WebViewDictationEngine.syntheticBackend() { return synthetic }
        #endif
        return try OnDeviceSpeechRuntime.makeBackend(contextualStrings: strings)
    }
    #if DEBUG
    /// Debug builds only: plays a clip into the dictation instead of the microphone (see `startInjectedClip`).
    private var injectionTimer: Timer?
    #endif

    /// Where the hidden WKWebView goes once it is created (see `prepareCapture()`).
    private weak var containerView: UIView?

    // MARK: Microphone, voice isolation and the recording kept for a stopped dictation

    /// What the next `start` asks getUserMedia for (Settings › Dictation › Microphone and Voice Isolation), set by the
    /// view model before each dictation. `.standard` is exactly what the page always asked for.
    var captureRequest: CaptureRequest = .standard
    /// Write this dictation's audio to a file (`DictationRecordingFile`), so a keyboard stopped mid-dictation can hold
    /// the recording (`HeldDictation`). Set per dictation by the view model: never in a password field or Incognito.
    var recordsForRecovery = false
    private(set) var recovery: RecoveryRecording = .none
    var recoveryDirectory: () -> URL? = { HeldDictationStore.audioDirectory }

    // MARK: Open mic: the capture held between dictations

    /// Open mic: `stopAndTranscribe` leaves the page capturing, so the next `start` goes on without reopening the
    /// microphone (no gap, no flicker of the mic indicator), and what is said in between goes to it (`heldAudio`).
    var keepsCaptureOpen = false
    private var heldCapture: HeldCapture = .none
    private var isHoldingCapture: Bool { if case .holding = heldCapture { true } else { false } }
    /// A held capture with no new dictation after this long is closed.
    static let heldCaptureLimit: TimeInterval = 8
    /// The most audio kept for the next dictation.
    static let heldAudioLimit: Double = 12

    /// Remembers where the capture view lives. Creating the WKWebView (and its WebContent process) is
    /// deferred off the keyboard's launch path: `prepareCapture()` runs it once the keyboard is on screen,
    /// and `start()` creates it on demand if dictation is tapped first.
    func attach(to containerView: UIView) {
        self.containerView = containerView
    }

    /// Creates the hidden capture WKWebView if it doesn't exist yet. Cheap when it does.
    func prepareCapture() {
        guard case .unloaded = capture, let containerView else { return }
        let signpost = KeyboardSignpost.begin(.webViewSetup)
        defer { KeyboardSignpost.end(.webViewSetup, signpost) }

        let userContent = WKUserContentController()
        userContent.add(WeakScriptMessageHandler(target: self), name: "dictation")

        let config = WKWebViewConfiguration()
        config.userContentController = userContent
        config.allowsInlineMediaPlayback = true
        config.mediaTypesRequiringUserActionForPlayback = []

        // Must remain in the view hierarchy (tiny & nearly transparent, NOT isHidden = true)
        // so WebKit does not suspend audio capture or JS callbacks.
        let wv = WKWebView(frame: CGRect(x: 0, y: 0, width: 1, height: 1), configuration: config)
        wv.alpha = 0.01
        wv.isUserInteractionEnabled = false
        // Invisible plumbing, not content: keep it (and its out-of-process WebContent tree) out of the
        // accessibility tree, so VoiceOver never lands on it and an accessibility snapshot of the host
        // (XCUITest does several per tap) never crosses into WebContent. Accessibility only: never
        // `isHidden`, which suspends capture (GEMINI.md).
        wv.isAccessibilityElement = false
        wv.accessibilityElementsHidden = true
        wv.scrollView.isAccessibilityElement = false
        wv.scrollView.accessibilityElementsHidden = true
        wv.uiDelegate = self
        wv.navigationDelegate = self
        containerView.addSubview(wv)
        capture = .loading(wv)
        webViewCreatedAt = CACurrentMediaTime()
        pageLoadedAt = nil

        // RFC 2606 .example HTTPS origin gives getUserMedia() a valid Secure Context
        // without hitting any real network host.
        wv.loadHTMLString(Self.captureHTML, baseURL: URL(string: "https://keyboard-dictation.example/"))
        AppGroupConfig.appendLog("WebViewMic", "Attached hidden WKWebView (https://keyboard-dictation.example)")
        OnDeviceSpeechRuntime.prepare()
    }

    /// Looks up (and, if needed, starts downloading) Apple's newest on-device model so the next
    /// dictation can use it, and warms it up. Cheap on the main thread; call whenever the keyboard appears.
    /// `warmUp` also loads the model ahead of the first dictation (see `OnDeviceSpeechRuntime.prewarm`).
    func prepareRecognizer(warmUp: Bool) {
        stopPlan.remove(.release) // the keyboard is up (again)
        OnDeviceSpeechRuntime.prepare(warmUp: warmUp)
    }

    /// Lets the warmed-up speech analyzer go (keyboard hidden, memory warning).
    func releaseRecognizer() {
        OnDeviceSpeechRuntime.releasePrewarmed()
    }

    /// The early microphone request (`requestMicrophone`): when the mic press happened and when the page ran its start script.
    private var microphoneRequest: MicrophoneRequest = .none

    /// The first thing a mic press does (`KeyboardViewModel.startDictation`), before the rest of the start: asks the
    /// capture page for the microphone now, so WebKit opens it while the keyboard makes the recognizer, reads the
    /// field's words and draws the recording bar. `start()`, in the same turn, then doesn't ask again. Opening the
    /// microphone is what decides when the first words are kept; nothing else in the start feeds it. Set
    /// `captureRequest` first. Nothing is asked for open mic's held capture, nor (Debug) synthetic speech or an
    /// injected clip: those starts go on as before.
    func requestMicrophone() {
        guard !isRecording, case .none = microphoneRequest, !isHoldingCapture else { return }
        #if DEBUG
        if Self.syntheticBackend() != nil || AppGroupConfig.defaults.string(forKey: Self.injectedClipKey) != nil { return }
        #endif
        let at = CACurrentMediaTime()
        microphoneRequest = .asked(at: at, scriptAt: nil)
        startToken = KeyboardSignpost.begin(.dictationStart)
        prepareCapture()
        if isPageLoaded {
            evaluateStartJS()
            microphoneRequest = .asked(at: at, scriptAt: CACurrentMediaTime())
        } else {
            pendingStart = true
        }
        // A start that never follows in this turn (it can't today) must not leave the microphone open.
        DispatchQueue.main.async { [weak self] in
            guard let self, case .asked = self.microphoneRequest, !self.isRecording else { return }
            self.withdrawMicrophoneRequest()
        }
    }

    /// The early request's start didn't happen or failed: the page lets the microphone go.
    private func withdrawMicrophoneRequest() {
        guard case .asked = microphoneRequest else { return }
        microphoneRequest = .none
        startToken = nil
        pendingStart = false
        if isPageLoaded { webView?.evaluateJavaScript("window.stopCapture(); 0;", completionHandler: nil) }
    }

    func start() {
        guard !isRecording else { return }
        phase = .idle
        stopPlan.remove(.release) // someone dictates, so the keyboard is there
        // A recording nobody took (the last dictation ended without being held) goes now.
        discardRecording()
        recovery = .none
        let pressedAt = microphoneRequest.askedAt ?? CACurrentMediaTime()
        if microphoneRequest.askedAt == nil { startToken = KeyboardSignpost.begin(.dictationStart) }
        firstPartialToken = KeyboardSignpost.begin(.firstPartial)
        prepareCapture()
        latestPartialText = ""
        levelNormalizer = MicLevelNormalizer()
        silenceWatch = SilenceWatch()

        do {
            let backend = try makeBackend(contextualStrings)
            showPartials(of: backend)
            self.backend = backend
            lastBackendName = backend.name
            AppGroupConfig.appendLog("WebViewMic", "Recognizer: \(backend.name)")
        } catch {
            withdrawMicrophoneRequest()
            onError?(error.localizedDescription)
            return
        }

        // Also kept for two-language dictation's second Apple reading (TwoLanguageDictation.swift).
        parakeetAudio = KeyboardParakeet.shared.wantsAudio || TwoLanguageDictation.wantsAudio ? ParakeetAudioBuffer() : nil
        phase = .recording(receivedAudio: false)
        timeline = CaptureTimeline(pressedAt: pressedAt, webViewCreatedAt: webViewCreatedAt, pageLoadedAt: pageLoadedAt)
        let askedAhead = microphoneRequest.askedAt != nil
        timeline?.scriptAt = microphoneRequest.scriptAt
        microphoneRequest = .none
        startCaptureWatch()
        #if DEBUG
        if backend is SyntheticSpeechBackend {
            if askedAhead { webView?.evaluateJavaScript("window.stopCapture(); 0;", completionHandler: nil); pendingStart = false }
            stopCaptureWatch()
            startSyntheticLevels()
            return
        }
        if startInjectedClip() { return }
        #endif
        if resumeHeldCapture() { return }
        // `requestMicrophone` already asked the page (or it asks once the page loads: `pendingStart`).
        if askedAhead {
            if pendingStart { AppGroupConfig.appendLog("WebViewMic", "Waiting for hidden WKWebView page load…") }
            return
        }

        if isPageLoaded {
            evaluateStartJS()
        } else {
            pendingStart = true
            AppGroupConfig.appendLog("WebViewMic", "Waiting for hidden WKWebView page load…")
        }
    }

    private func showPartials(of backend: any SpeechRecognitionBackend) {
        backend.onPartial = { [weak self] text in
            guard let self, self.isRecording || !text.isEmpty else { return }
            if !text.isEmpty, let token = self.firstPartialToken {
                KeyboardSignpost.end(.firstPartial, token)
                self.firstPartialToken = nil
            }
            self.latestPartialText = text
            // The caption shows "?" and 😂 as soon as "question mark" / "laughing emoji" is heard, the same way the
            // final text will (the final pass, `applySpokenCommands`, runs on the raw transcript again).
            self.onPartialText?(SpokenSymbols.apply(text, loadsCatalog: false))
        }
    }

    /// Ends the words heard so far as a piece of their own while the microphone stays open: typing during a dictation
    /// (DictationTyping.swift). Audio from here on goes to a new recognizer, made once this one has finished
    /// (`FollowOnSpeechBackend` keeps it until then), so nothing said is lost and nothing late from the old one shows up
    /// in the new caption. Returns the piece's final text; "" when nothing was heard. Nil when not recording.
    func splitDictation() -> Task<String, Never>? {
        guard isRecording, let old = backend else { return nil }
        old.onPartial = nil
        let caption = latestPartialText
        latestPartialText = ""
        silenceWatch = SilenceWatch()
        // The piece's words are in the field: a recording kept for a stopped keyboard starts again after them.
        discardRecording()
        let kept = parakeetAudio.map { (heard: $0.heardSeconds, samples: $0.take()) }
        if parakeetAudio != nil { parakeetAudio = ParakeetAudioBuffer() }

        let mayWriteFile = recordsForRecovery
        let finishing = Task { @MainActor () -> String in await old.finish(timeout: 2.5) }
        let next = FollowOnSpeechBackend(name: old.name, after: finishing) { [weak self] in
            guard let self else { throw CancellationError() }
            return try self.makeBackend(self.contextualStrings)
        }
        next.onFailure = { [weak self] error in
            guard let self, self.isRecording else { return } // after ✓ it only has nothing to add
            AppGroupConfig.appendLog("WebViewMic", "No recognizer for the words after typing: \(error.localizedDescription)")
            self.cancel()
            self.onError?(error.localizedDescription)
        }
        showPartials(of: next)
        backend = next

        let earlier = earlierPiece
        let piece = Task { @MainActor [weak self] () -> String in
            let recognized = await finishing.value
            // Parakeet transcribes one recording at a time.
            _ = await earlier?.value
            var parakeetText: String?
            if let kept { parakeetText = await KeyboardParakeet.shared.transcribe(kept.samples, heardSeconds: kept.heard) }
            let apple = (recognized.isEmpty ? caption : recognized).trimmingCharacters(in: .whitespacesAndNewlines)
            guard let self else { return apple }
            return await self.finalText(parakeet: parakeetText, apple: apple, samples: mayWriteFile ? kept?.samples : nil)
        }
        earlierPiece = piece
        AppGroupConfig.appendLog("WebViewMic", "Typing ended a piece (\(caption.count) caption chars); still listening")
        return piece
    }

    /// The text a recording ends with: Parakeet's, Apple's, or Apple's two readings merged. Those read `samples` from a
    /// temporary file, so there are none for a dictation that may not be written to one (`recordsForRecovery`).
    private func finalText(parakeet: String?, apple appleText: String, samples: [Float]?) async -> String {
        var (finalText, usedParakeet) = KeyboardFinalTextRoute.finalText(parakeet: parakeet, apple: appleText)
        lastFinalTextEngine = usedParakeet ? "Parakeet" : lastBackendName
        // Two-language dictation without Parakeet: Apple's two readings, merged per phrase.
        if !usedParakeet, !appleText.isEmpty, let samples,
           let merged = await TwoLanguageDictation.finalText(samples: samples, vocabulary: contextualStrings) {
            finalText = merged
            lastFinalTextEngine = "Apple (two languages)"
        }
        AppGroupConfig.appendLog("WebViewMic", "Speech transcript (\(finalText.count) chars, \(usedParakeet ? "Parakeet" : "Apple"))")
        return finalText
    }

    func stopAndTranscribe() async throws -> String {
        guard isRecording else { return latestPartialText }
        resetDictation()

        // The page's messages arrive in order, so every chunk it posted before stopping comes in before this
        // returns: keep feeding those to the recognizer (they hold the last word), then stop listening.
        let transcribeToken = KeyboardSignpost.begin(.transcribe)
        // This dictation's recognizer: a ✕ and a new start while the page stops must not finish the next one's.
        let backend = self.backend
        // This dictation's Parakeet copy and recording too: the tail still goes into them, and a start while the
        // page stops (✕ kept the dictation for Undo, then 🎤) must not take the next dictation's.
        let parakeetAudio = self.parakeetAudio
        let recording = recovery.file
        let mayWriteFile = recordsForRecovery
        phase = .stopping
        #if DEBUG
        stopInjectedClip()
        #endif
        // A page whose process stopped answering never confirms: don't hold ✓ on it, and replace it.
        let pageStopped: Bool
        #if DEBUG
        stopSyntheticLevels()
        #endif
        if keepsCaptureOpen, isPageLoaded, webView != nil, !stopPlan.contains(.replace) {
            // Open mic: the page keeps capturing for the next dictation (voice).
            holdCapture()
            pageStopped = true
        } else {
            pageStopped = await evaluateInPage("window.stopCapture(); 0;", timeout: Self.pageStopTimeout)
        }
        if self.backend === backend { phase = .idle }
        // The tail is in: the recording is complete (the view model deletes it once the text is in, or holds it).
        recording?.close()
        AppGroupConfig.appendLog("WebViewMic", "Stopped capture (sr=\(Int(capturedSampleRate)))"
                                 + (pageStopped ? "" : ": the page didn't answer"))
        let keyboardIsGone = stopPlan.contains(.release)
        if keyboardIsGone, !isRecording {
            // It went away meanwhile: no new page for a keyboard nobody sees.
            stopPlan = []
            releaseHeldCapture()
            discardWebView()
        } else if !pageStopped || stopPlan.contains(.replace), !isRecording {
            stopPlan.remove(.replace)
            discardWebView()
            prepareCapture()
        }

        // Parakeet's pass (when chosen, loaded and within its memory budget) runs beside Apple's finish; Apple's text
        // is the fallback whenever Parakeet doesn't run or hears nothing.
        if self.parakeetAudio === parakeetAudio { self.parakeetAudio = nil }
        // Also kept for two-language dictation's second Apple reading below.
        let kept = parakeetAudio.map { (heard: $0.heardSeconds, samples: $0.take()) }
        let earlier = earlierPiece
        earlierPiece = nil
        let parakeetPass: Task<String?, Never>? = kept.map { kept in
            Task { @MainActor in
                _ = await earlier?.value // a piece typing ended may still be transcribing
                return await KeyboardParakeet.shared.transcribe(kept.samples, heardSeconds: kept.heard)
            }
        }
        let recognized = await backend?.finish(timeout: 2.5) ?? ""
        let parakeetText = await parakeetPass?.value
        KeyboardSignpost.end(.transcribe, transcribeToken)
        if self.backend === backend { self.backend = nil }
        // The keyboard is still up: have a warm analyzer ready for the next dictation.
        if !keyboardIsGone { OnDeviceSpeechRuntime.prewarm() }
        let appleText = (recognized.isEmpty ? latestPartialText : recognized)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let finalText = await self.finalText(parakeet: parakeetText, apple: appleText, samples: mayWriteFile ? kept?.samples : nil)
        guard !finalText.isEmpty else {
            throw DictationEngineError.noTranscript
        }
        return finalText
    }

    func cancel() {
        dropHeldCapture()
        #if DEBUG
        stopSyntheticLevels()
        #endif
        resetDictation()
        #if DEBUG
        stopInjectedClip()
        #endif
        webView?.evaluateJavaScript("window.stopCapture(); 0;", completionHandler: nil)
        if !stopPlan.isEmpty {
            stopPlan = []
            discardWebView()
        }
        backend?.cancel()
        backend = nil
        parakeetAudio = nil
        discardRecording()
        AppGroupConfig.appendLog("WebViewMic", "Cancelled capture")
        OnDeviceSpeechRuntime.prewarm()
    }

    // MARK: - Capture watchdog

    private var lastCheckWall: CFTimeInterval?

    private func startCaptureWatch() {
        captureWatch = CaptureWatch(startedAt: now())
        lastCheckWall = nil
        captureWatchTimer?.invalidate()
        let timer = Timer(timeInterval: Self.captureWatchInterval, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.checkCapture() }
        }
        timer.tolerance = 0.1
        RunLoop.main.add(timer, forMode: .common)
        captureWatchTimer = timer
        stallWatch.start()
    }

    private func stopCaptureWatch() {
        captureWatchTimer?.invalidate()
        captureWatchTimer = nil
        captureWatch = nil
        stallWatch.stop()
    }

    /// One watchdog check (every `captureWatchInterval` while recording; tests call it with their own clock).
    func checkCapture() {
        guard isRecording, var watch = captureWatch else { return }
        // A check that comes late means the main thread was busy, and chunks the page posted meanwhile may still be
        // queued behind it: don't take that for a stalled capture. Judge on the next, on-time check.
        let wall = CACurrentMediaTime()
        defer { lastCheckWall = wall }
        if let last = lastCheckWall, wall - last > Self.captureWatchInterval * 3 { return }
        let time = now()
        let action = watch.check(now: time)
        captureWatch = watch
        let quiet = watch.quietSeconds(at: time)
        // No audio since the last check: show silence rather than the last level held (and keep the bar updating).
        if quiet >= Self.captureWatchInterval { onLevel?(0.12) }
        switch action {
        case .none:
            break
        case .restart:
            AppGroupConfig.appendLog("WebViewMic", String(format: "No audio for %.1f s: restarting the capture (try %d)",
                                                          quiet, watch.restarts))
            restartPageCapture()
        case .giveUp:
            let why: String
            if let since = watch.interruptedSince {
                why = String(format: "interrupted for %.1f s", time - since)
            } else if watch.lastAudio == nil {
                why = String(format: "no audio %.1f s after the start", time - watch.startedAt)
            } else {
                why = String(format: "no audio for %.1f s", quiet)
            }
            captureGaveUp(why)
        }
    }

    /// The capture won't come back: finish the dictation with what was heard (the view model does, via
    /// `onCaptureStalled`), and start the next one from a fresh page.
    private func captureGaveUp(_ why: String) {
        guard isRecording else { return }
        AppGroupConfig.appendLog("WebViewMic", "Capture stopped (\(why)) after \(latestPartialText.count) caption chars: finishing with what was heard")
        stopCaptureWatch()
        stopPlan.insert(.replace)
        onCaptureStalled?()
    }

    private func restartPageCapture() {
        #if DEBUG
        if injectionTimer != nil { return }
        #endif
        guard isPageLoaded else { return }
        webView?.evaluateJavaScript("window.startCapture(); 0;") { _, error in
            if let error {
                AppGroupConfig.appendLog("WebViewMic", "JS restart error: \(error.localizedDescription)")
            }
        }
    }

    /// Runs `script` in the capture page. False if the page didn't answer within `timeout` (its process suspended or
    /// stuck). True without a page.
    private func evaluateInPage(_ script: String, timeout: TimeInterval) async -> Bool {
        guard let webView else { return true }
        let answered = OneShotSignal()
        webView.evaluateJavaScript(script) { _, _ in answered.signal() }
        return await answered.wait(timeout: timeout)
    }

    #if DEBUG
    /// Tests: one chunk of 16-bit PCM as if the capture page posted it.
    func receivePCMForTesting(_ samples: [Int16], sampleRate: Double = 16_000, decibels: Float = -30) {
        handlePCM(samples.withUnsafeBufferPointer { Data(buffer: $0) }, sampleRate: sampleRate, decibels: decibels, rms: nil)
    }

    /// Tests: a level that came without audio.
    func receiveLevelForTesting(decibels: Float) {
        handlePCM(nil, sampleRate: 48_000, decibels: decibels, rms: nil)
    }

    /// Tests: a page state report, as the capture page posts it.
    func receivePageStateForTesting(context: String, muted: Bool = false, ended: Bool = false, cause: String = "test") {
        handlePageState(cause: cause, context: context, muted: muted, ended: ended)
    }

    var isWatchingCaptureForTesting: Bool { captureWatch != nil && captureWatchTimer != nil }

    /// Tests: called when WebKit asks the keyboard for the microphone (each new page's first getUserMedia).
    var onMicrophoneRequestForTesting: (() -> Void)?

    var isPageReadyForTesting: Bool { isPageLoaded }

    /// Tests: the page was asked for the microphone, or will be once it loads.
    var hasAskedForMicrophoneForTesting: Bool { pendingStart || microphoneRequest.scriptAt != nil }
    #endif

    // MARK: - Private Helpers

    private func evaluateStartJS() {
        timeline?.scriptAt = CACurrentMediaTime()
        webView?.evaluateJavaScript("window.startCapture(\(captureRequest.javaScriptArgument)); 0;") { [weak self] _, error in
            if let error {
                let msg = "JS startCapture error: \(error.localizedDescription)"
                AppGroupConfig.appendLog("WebViewMic", msg)
                self?.stopRecording()
                self?.stopCaptureWatch()
                self?.onError?(msg)
            }
        }
        // Logged after the page has been asked, not before.
        AppGroupConfig.appendLog("WebViewMic", "Invoking getUserMedia (microphone \(captureRequest.microphone.rawValue), "
                                 + "voice isolation \(captureRequest.voiceIsolation ? "on" : "off"))")
    }

    // MARK: - WKUIDelegate (Auto-grant mic capture with zero browser prompt)

    func webView(
        _ webView: WKWebView,
        requestMediaCapturePermissionFor origin: WKSecurityOrigin,
        initiatedByFrame frame: WKFrameInfo,
        type: WKMediaCaptureType,
        decisionHandler: @escaping (WKPermissionDecision) -> Void
    ) {
        #if DEBUG
        onMicrophoneRequestForTesting?()
        #endif
        AppGroupConfig.appendLog("WebViewMic", "Auto-granting media capture for \(origin.host)")
        decisionHandler(.grant)
    }

    // MARK: - WKNavigationDelegate

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        guard case .loading(let current) = capture, current === webView else { return }
        capture = .idle(current)
        pageLoadedAt = CACurrentMediaTime()
        timeline?.pageLoadedAt = pageLoadedAt
        AppGroupConfig.appendLog("WebViewMic", "Hidden WKWebView ready")
        if pendingStart {
            pendingStart = false
            evaluateStartJS()
        }
    }

    /// iOS ended the page's WebContent process (memory pressure, or while the keyboard sat in the background).
    /// Without this, the next start would call into a dead page and fail; instead the next start (or the next
    /// warm-up) makes a new web view.
    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        guard webView === self.webView else { return }
        AppGroupConfig.appendLog("WebViewMic", "Capture page's WebContent process ended; it will be recreated")
        discardWebView()
        if isRecording, receivedFirstChunk {
            // Mid-dictation: what was heard so far is still in the recognizer. Insert it rather than dropping it.
            captureGaveUp("the page's process ended")
        } else if isRecording {
            resetDictation()
            backend?.cancel()
            backend = nil
            parakeetAudio = nil
            onError?("Dictation stopped unexpectedly. Try again.")
        }
    }

    private func stopRecording() { if case .recording = phase { phase = .idle } }
    private func resetDictation() {
        phase = .idle
        pendingStart = false
        timeline = nil
        stopCaptureWatch()
    }

    /// Drops the hidden capture web view (keyboard hidden): it, and its WebContent process, must not outlive this
    /// keyboard session. The next `prepareCapture()` / `start()` makes a new one. Does nothing while recording.
    func releaseCapture() {
        releaseHeldCapture()
        guard webView != nil else { return }
        guard !isRecording, !isStopping, !pendingStart else {
            stopPlan.insert(.release)
            return
        }
        discardWebView()
    }

    /// A capture page that nobody is dictating into (open mic's held one counts as in use): what a short memory can take.
    var hasIdleCapture: Bool { webView != nil && !isInUse }
    var isInUse: Bool { isHoldingCapture || pendingStart || phase != .idle }

    private func discardWebView() {
        guard let webView else { return }
        webView.navigationDelegate = nil
        // Never nil: a getUserMedia still in flight would make WebKit fall back to its own permission alert, and a
        // keyboard extension can't present one (UIKit asserts, iOS ends the keyboard). Seen in the integration gate.
        webView.uiDelegate = MediaPermissionRefuser.shared
        webView.stopLoading()
        webView.configuration.userContentController.removeScriptMessageHandler(forName: "dictation")
        webView.removeFromSuperview()
        capture = .unloaded
        webViewCreatedAt = nil
        pageLoadedAt = nil
    }

    // MARK: - WKScriptMessageHandler

    func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
        guard let dict = message.body as? [String: Any],
              let type = dict["type"] as? String else { return }

        switch type {
        case "started":
            let sr = dict["sampleRate"] as? Double ?? 48_000
            capturedSampleRate = sr
            timeline?.startedAt = CACurrentMediaTime()
            if let ms = (dict["micMs"] as? NSNumber)?.doubleValue { timeline?.getUserMediaMs = ms }
            // The kind of input only (iPhone or another), never its name.
            let device = dict["device"] as? String ?? "?"
            let preference = dict["preference"] as? String ?? "system"
            AppGroupConfig.appendLog("WebViewMic", "getUserMedia active (sr=\(Int(sr))Hz, input \(device), asked \(preference))")

        case "pcm":
            let sr = dict["sampleRate"] as? Double ?? capturedSampleRate
            let pcmBytes = (dict["data"] as? String).flatMap { Data(base64Encoded: $0) }
            handlePCM(pcmBytes, sampleRate: sr, decibels: (dict["db"] as? NSNumber)?.floatValue,
                      rms: (dict["rms"] as? NSNumber)?.floatValue)

        case "state":
            handlePageState(cause: dict["cause"] as? String ?? "", context: dict["context"] as? String ?? "?",
                            muted: (dict["muted"] as? Bool) ?? false, ended: (dict["ended"] as? Bool) ?? false)

        case "error":
            let errMsg = dict["message"] as? String ?? "Unknown WebView mic error"
            AppGroupConfig.appendLog("WebViewMic", "JS error: \(errMsg)")
            if isRecording, receivedFirstChunk {
                // A restart that failed mid-dictation: keep what was heard instead of dropping it with an error.
                captureGaveUp("the microphone didn't reopen: \(errMsg)")
                return
            }
            stopRecording()
            stopCaptureWatch()
            onError?(errMsg)

        default:
            break
        }
    }

    /// The page reports its `AudioContext` state and microphone track whenever either changes (see `report` in the
    /// page). Every report goes in the App Group log. While it says the capture is interrupted, `CaptureWatch` waits
    /// for it instead of restarting the capture.
    private func handlePageState(cause: String, context: String, muted: Bool, ended: Bool) {
        let interrupted = context != "running" || muted || ended
        var line = "Capture page \(cause): context \(context), track \(ended ? "ended" : muted ? "muted" : "live")"
        if isRecording, var watch = captureWatch {
            switch watch.page(interrupted: interrupted, at: now()) {
            case .interrupted: line += " (interrupted)"
            case .resumed(let after): line += String(format: " (back after %.1f s)", after)
            case nil: break
            }
            captureWatch = watch
        }
        AppGroupConfig.appendLog("WebViewMic", line)
    }

    /// One chunk of 16-bit mono PCM from the capture page (or, in Debug builds, the injected clip).
    private func handlePCM(_ pcmBytes: Data?, sampleRate sr: Double, decibels: Float?, rms: Float?) {
        if isHoldingCapture, case .idle = phase {
            if let pcmBytes { keepHeldAudio(pcmBytes, sampleRate: sr) }
            return
        }
        guard isRecording || isStopping else { return }
        capturedSampleRate = sr
        if isStopping {
            // The tail posted before ✓ reached the page: transcribe it, nothing else.
            if let pcmBytes { appendPCMToSpeechRequest(pcmBytes, sampleRate: sr) }
            return
        }
        if pcmBytes != nil, !receivedFirstChunk { onFirstAudio?() }
        if let db = decibels {
            onLevel?(levelNormalizer.level(forDecibels: db))
            if silenceWatch.record(decibels: db, floorDecibels: levelNormalizer.floorDB, at: Date(),
                                   silenceTimeout: silenceTimeout,
                                   noSpeechTimeout: noSpeechTimeout) {
                onSilenceTimeout?()
            }
        } else {
            onLevel?(rms ?? 0.1)
        }

        if let pcmBytes {
            if !receivedFirstChunk {
                phase = .recording(receivedAudio: true)
                if let token = startToken {
                    KeyboardSignpost.end(.dictationStart, token)
                    startToken = nil
                }
                AppGroupConfig.appendLog("WebViewMic", "Receiving live mic PCM (\(pcmBytes.count) bytes/chunk)")
                if let line = timeline?.firstAudioLine(at: CACurrentMediaTime(), chunkSeconds: Double(pcmBytes.count / 2) / max(8_000, sr)) {
                    AppGroupConfig.appendLog("WebViewMic", line)
                }
                timeline = nil
            }

            appendPCMToSpeechRequest(pcmBytes, sampleRate: sr)
            captureWatch?.heardAudio(at: now())
        }
    }

    private func appendPCMToSpeechRequest(_ pcmInt16Bytes: Data, sampleRate: Double) {
        let frameCount = pcmInt16Bytes.count / MemoryLayout<Int16>.size
        guard frameCount > 0,
              let format = AVAudioFormat(
                  commonFormat: .pcmFormatInt16,
                  sampleRate: sampleRate,
                  channels: 1,
                  interleaved: true
              ),
              let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(frameCount)),
              let dst = buffer.int16ChannelData?[0] else { return }

        buffer.frameLength = AVAudioFrameCount(frameCount)
        pcmInt16Bytes.withUnsafeBytes { raw in
            if let src = raw.baseAddress {
                memcpy(dst, src, frameCount * MemoryLayout<Int16>.size)
            }
        }
        backend?.append(buffer)
        parakeetAudio?.append(buffer)
        record(pcmInt16Bytes, sampleRate: sampleRate)
    }

    // MARK: - The recording kept for a stopped dictation (HeldDictation)

    /// Appends a chunk to this dictation's recording, opening it on the first chunk. Only while recording: the tail
    /// after ✓ goes in before the file closes, and nothing reopens a recording that was handed over.
    private func record(_ data: Data, sampleRate: Double) {
        guard recordsForRecovery, isRecording || (isStopping && recovery.file != nil) else { return }
        if case .none = recovery {
            guard isRecording, let directory = recoveryDirectory() else { return }
            guard let file = DictationRecordingFile(directory: directory, sampleRate: sampleRate) else {
                recovery = .failed
                return
            }
            recovery = .active(file)
        }
        guard let file = recovery.file, abs(file.sampleRate - sampleRate) < 1 else { return }
        file.append(data)
    }

    /// The recording so far, its header written, while it goes on (the keyboard may be frozen or ended any moment:
    /// the host resigned active, a memory warning). Nil without one.
    func checkpointRecording() -> HeldRecording? {
        guard let recording = recovery.file, recording.appendedBytes > 0 else { return nil }
        recording.checkpoint()
        return HeldRecording(fileName: recording.fileName, duration: recording.duration)
    }

    /// The recording being written now (by file name), if any.
    var activeRecordingFileName: String? { recovery.file?.fileName }

    /// Closes this dictation's recording and hands it over (the engine forgets it; the file stays). Nil without one.
    func takeRecording() -> HeldRecording? {
        guard let recording = recovery.file else { return nil }
        recovery = .taken
        recording.close()
        guard recording.appendedBytes > 0 else {
            recording.delete()
            return nil
        }
        return HeldRecording(fileName: recording.fileName, duration: recording.duration)
    }

    /// Deletes this dictation's recording (its text is in, or it was dropped).
    func discardRecording() {
        recovery.file?.delete()
        if case .active = recovery { recovery = .none }
    }

    /// The keyboard is being stopped mid-dictation (it hid, the host went to the background) or the dictation was
    /// cancelled but may be restored: stop the capture at once, without waiting for the page (WebKit may not answer
    /// once the keyboard is gone), and finish the text from what was heard as fast as the engines can. The recording
    /// is closed and handed over with `keepRecording`, deleted otherwise. Nil when not recording.
    func interrupt(keepRecording: Bool) -> (recording: HeldRecording?, text: Task<String, Never>)? {
        guard isRecording else { return nil }
        resetDictation()
        dropHeldCapture()
        #if DEBUG
        stopSyntheticLevels()
        stopInjectedClip()
        let freezes = syntheticNow?.freezesWhenStopped ?? false
        #endif
        webView?.evaluateJavaScript("window.stopCapture(); 0;", completionHandler: nil)
        if stopPlan.contains(.replace) {
            stopPlan.remove(.replace)
            discardWebView()
        }
        let held = keepRecording ? takeRecording() : nil
        if !keepRecording { discardRecording() }
        let backend = self.backend
        self.backend = nil
        let parakeetAudio = self.parakeetAudio
        self.parakeetAudio = nil
        let latest = latestPartialText
        let earlier = earlierPiece
        earlierPiece = nil
        let backendName = lastBackendName
        AppGroupConfig.appendLog("WebViewMic", "Stopped capture mid-dictation" + (held.map { String(format: " (%.1f s kept)", $0.duration) } ?? ""))
        let text = Task { @MainActor [weak self] () -> String in
            #if DEBUG
            if freezes {
                // Debug: a keyboard frozen before it could finish (the synthetic script's "~"); the recording is held.
                backend?.cancel()
                return ""
            }
            #endif
            let parakeetPass: Task<String?, Never>? = parakeetAudio.map { audio in
                let heard = audio.heardSeconds
                let samples = audio.take()
                return Task { @MainActor in
                    _ = await earlier?.value // a piece typing ended may still be transcribing
                    return await KeyboardParakeet.shared.transcribe(samples, heardSeconds: heard)
                }
            }
            let recognized = await backend?.finish(timeout: 2) ?? ""
            let parakeetText = await parakeetPass?.value
            let apple = (recognized.isEmpty ? latest : recognized).trimmingCharacters(in: .whitespacesAndNewlines)
            let (final, usedParakeet) = KeyboardFinalTextRoute.finalText(parakeet: parakeetText, apple: apple)
            self?.lastFinalTextEngine = usedParakeet ? "Parakeet" : backendName
            return final
        }
        return (held, text)
    }

    // MARK: - Held capture (open mic)

    private func holdCapture() {
        dropHeldCapture()
        let timer = Timer(timeInterval: Self.heldCaptureLimit, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated { self?.releaseHeldCapture() }
        }
        RunLoop.main.add(timer, forMode: .common)
        heldCapture = .holding(chunks: [], seconds: 0, timer: timer)
        AppGroupConfig.appendLog("WebViewMic", "Open mic: capture kept open for the next dictation")
    }

    private func keepHeldAudio(_ data: Data, sampleRate: Double) {
        guard case .holding(var chunks, let seconds, let timer) = heldCapture else { return }
        let chunkSeconds = Double(data.count / 2) / max(8_000, sampleRate)
        guard seconds + chunkSeconds <= Self.heldAudioLimit else { return }
        chunks.append((data, sampleRate))
        heldCapture = .holding(chunks: chunks, seconds: seconds + chunkSeconds, timer: timer)
    }

    /// `start` with the capture still running: hand the audio heard since the last dictation to the new one.
    private func resumeHeldCapture() -> Bool {
        guard case .holding(let audio, _, let timer) = heldCapture, isPageLoaded else {
            dropHeldCapture()
            return false
        }
        timer?.invalidate()
        heldCapture = .none
        phase = .recording(receivedAudio: true)
        timeline = nil
        for chunk in audio { appendPCMToSpeechRequest(chunk.data, sampleRate: chunk.sampleRate) }
        captureWatch?.heardAudio(at: now())
        AppGroupConfig.appendLog("WebViewMic", "Open mic: went on with the open capture (\(audio.count) chunks kept)")
        return true
    }

    /// Closes a held capture (open mic ended): the microphone goes off.
    func releaseHeldCapture() {
        guard case .holding = heldCapture else { return }
        dropHeldCapture()
        guard !isRecording else { return }
        webView?.evaluateJavaScript("window.stopCapture(); 0;", completionHandler: nil)
        AppGroupConfig.appendLog("WebViewMic", "Open mic: capture closed")
    }

    private func dropHeldCapture() {
        if case .holding(_, _, let timer) = heldCapture { timer?.invalidate() }
        heldCapture = .none
    }

    #if DEBUG
    // MARK: - Synthetic speech (Debug builds)

    /// App Group key, Debug builds only: words the dictation "hears" instead of the microphone, so the live path
    /// (caption, words in the field, commands at a pause, open mic) runs in the simulator, where Apple's speech models
    /// don't. A word arrives every `SyntheticSpeechBackend.wordInterval`; "|" is a pause (`pauseLength`); "/" ends what
    /// one dictation hears (the next dictation goes on from there; the script starts over after its end). The final
    /// text is the words heard, each pause a sentence end, as Apple's engine writes them.
    static let syntheticTranscriptKey = "debug.syntheticTranscript"

    static func syntheticBackend() -> SyntheticSpeechBackend? {
        guard let script = AppGroupConfig.defaults.string(forKey: syntheticTranscriptKey), !script.isEmpty else { return nil }
        return SyntheticSpeechBackend(script: script)
    }

    private var syntheticLevelTimer: Timer?
    /// The synthetic recognizer, also behind a piece's follow-on.
    private var syntheticNow: SyntheticSpeechBackend? {
        (backend as? SyntheticSpeechBackend) ?? ((backend as? FollowOnSpeechBackend)?.current as? SyntheticSpeechBackend)
    }

    private func startSyntheticLevels() {
        AppGroupConfig.appendLog("WebViewMic", "Debug: synthetic speech instead of the microphone")
        let start = CACurrentMediaTime()
        syntheticLevelTimer?.invalidate()
        let timer = Timer(timeInterval: 1.0 / 20.0, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, let backend = self.syntheticNow else { return }
                let t = CACurrentMediaTime() - start
                self.onLevel?(backend.isSpeaking ? Float(0.35 + 0.45 * abs(sin(t * 2 * .pi * 2.2))) : 0.12)
                // Quiet audio for the recording kept for a stopped dictation (16 kHz, 50 ms a tick).
                self.record(Data(count: 1_600), sampleRate: 16_000)
            }
        }
        RunLoop.main.add(timer, forMode: .common)
        syntheticLevelTimer = timer
    }

    private func stopSyntheticLevels() {
        syntheticLevelTimer?.invalidate()
        syntheticLevelTimer = nil
    }
    #endif

    #if DEBUG
    /// App Group key, Debug builds only: a path inside the App Group container to a WAV file (any rate, mono or
    /// stereo). While set, a dictation plays that clip in real time through the same path as the capture page's
    /// chunks (levels, silence watch, Apple's recognizer, Parakeet's copy), then silence until ✓. The simulator has
    /// no reliable microphone for a keyboard; this lets it dictate a known clip end to end.
    static let injectedClipKey = "diagnostics.injectAudioClip"
    /// App Group key, Debug builds only, with `injectedClipKey`: after this many seconds the injected audio stops
    /// arriving, the way a capture whose WebKit audio was interrupted stops posting chunks (see `CaptureWatch`).
    static let injectedStallKey = "diagnostics.injectStallAfter"

    private func startInjectedClip() -> Bool {
        guard let path = AppGroupConfig.defaults.string(forKey: Self.injectedClipKey),
              let container = FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: AppGroupConfig.suiteName)
        else { return false }
        let url = container.appendingPathComponent(path)
        guard let file = try? AVAudioFile(forReading: url),
              let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: AVAudioFrameCount(file.length)),
              (try? file.read(into: buffer)) != nil, let channel = buffer.floatChannelData?[0] else {
            AppGroupConfig.appendLog("WebViewMic", "Debug: can't read the injected clip \(path)")
            return false
        }
        let rate = file.processingFormat.sampleRate
        let samples = (0..<Int(buffer.frameLength)).map { Int16(max(-1, min(1, channel[$0])) * 32767) }
        // The page's chunk length (2,048 samples at 48 kHz, 43 ms): the level normalizer and the silence watch adapt
        // per chunk, so longer chunks made a continuous clip read as silence after a few seconds.
        let chunk = max(256, Int((rate * 2_048 / 48_000).rounded()))
        var offset = 0
        let stallAfter = AppGroupConfig.defaults.object(forKey: Self.injectedStallKey) as? Double
        let injectedAt = CACurrentMediaTime()
        AppGroupConfig.appendLog("WebViewMic", String(format: "Debug: injecting %@ (%.1f s at %.0f Hz) instead of the microphone",
                                                      path, Double(samples.count) / rate, rate)
                                 + (stallAfter.map { String(format: ", stalling after %.1f s", $0) } ?? ""))
        injectionTimer = Timer.scheduledTimer(withTimeInterval: Double(chunk) / rate, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                if let stallAfter, CACurrentMediaTime() - injectedAt >= stallAfter { return }
                let piece: [Int16]
                if offset < samples.count {
                    piece = Array(samples[offset..<min(offset + chunk, samples.count)])
                    offset += chunk
                } else {
                    piece = [Int16](repeating: 0, count: chunk)
                }
                let power = piece.reduce(0.0) { $0 + Double($1) * Double($1) } / Double(piece.count)
                let db = Float(20 * log10(max(power.squareRoot() / 32768, 1e-5)))
                let data = piece.withUnsafeBufferPointer { Data(buffer: $0) }
                self.handlePCM(data, sampleRate: rate, decibels: db, rms: nil)
            }
        }
        return true
    }

    private func stopInjectedClip() {
        injectionTimer?.invalidate()
        injectionTimer = nil
    }
    #endif

    // MARK: - Inline Capture HTML/JS

    static let captureHTML = """
    <!DOCTYPE html>
    <html>
    <head><meta charset="utf-8"><title>Keyboard Dictation</title></head>
    <body>
    <script>
      let stream = null;
      let audioCtx = null;
      let sourceNode = null;
      let processorNode = null;
      let zeroGainNode = null;
      let reviveTimer = null;
      // Bumped by every start and stop, so a getUserMedia still pending when the capture stops (or restarts)
      // releases what it opens instead of leaving the microphone on.
      let generation = 0;
      // For reopening the microphone (`heal`): the constraints, when the track went muted, the next try and its
      // back-off, and the state last reported to the keyboard.
      // Today's constraints unless the keyboard asks otherwise (`CaptureRequest`: Voice Isolation, Microphone).
      let request = { audio: { echoCancellation: false, noiseSuppression: true, autoGainControl: true }, microphone: "system" };
      let constraints = { audio: request.audio };
      // The input picked for each preference, by its deviceId (stable for this origin while the page lives).
      const pickedDevice = {};
      // The iPhone's own microphone, as WebKit labels it ("iPhone Microphone").
      const builtInLabel = /iphone|ipad|built-in|internal/i;
      let mutedAt = 0;
      let reopening = false;
      let nextReopen = 0;
      let backoff = 1000;
      let reported = "";

      function post(payload) {
        try {
          window.webkit.messageHandlers.dictation.postMessage(payload);
        } catch (e) {}
      }

      function int16ToBase64(int16Arr) {
        const bytes = new Uint8Array(int16Arr.buffer);
        let binary = "";
        const step = 0x8000;
        for (let i = 0; i < bytes.length; i += step) {
          binary += String.fromCharCode.apply(null, bytes.subarray(i, i + step));
        }
        return btoa(binary);
      }

      function release(s, c) {
        try { if (s) s.getTracks().forEach(t => t.stop()); } catch (e) {}
        try { if (c) c.close().catch(() => {}); } catch (e) {}
      }

      function track() { return stream ? stream.getAudioTracks()[0] : null; }

      // Tells the keyboard the context's and the track's state whenever either changes, so a capture that another
      // sound interrupted is told apart from one that just stopped (and every change is in the diagnostic log).
      function report(cause) {
        if (!audioCtx) return;
        const t = track();
        const state = { context: audioCtx.state, muted: !!(t && t.muted), ended: !t || t.readyState === "ended" };
        const key = state.context + "|" + state.muted + "|" + state.ended;
        if (key === reported && cause === "check") return;
        reported = key;
        post({ type: "state", cause: cause, context: state.context, muted: state.muted, ended: state.ended });
      }

      function listen(t) {
        if (!t) return;
        t.onmute = function() { if (t === track()) mutedAt = Date.now(); report("mute"); };
        t.onunmute = function() { report("unmute"); };
        t.onended = function() { report("ended"); };
      }

      // iOS gives the audio session to other sounds (a notification, Siri, a call, a route change): WebKit then
      // interrupts or suspends the context and mutes the track, may end it, and may leave either so after the sound
      // is over; the page then posts nothing. Every 500 ms: resume a context that isn't running, then open the
      // microphone again for a track that ended or stayed muted for 3 s (again after 1, 2, 4, then every 8 s), into
      // the same context and processor. The dictation goes on; the time away is missing audio.
      function heal() {
        if (!audioCtx) return;
        report("check");
        if (audioCtx.state !== "running") {
          if (audioCtx.state !== "closed") audioCtx.resume().catch(() => {});
          return;
        }
        const t = track();
        const ended = !t || t.readyState === "ended";
        if (!ended && !(t.muted && Date.now() - mutedAt >= 3000)) return;
        if (reopening || Date.now() < nextReopen) return;
        reopen(ended ? "ended" : "muted");
      }

      async function reopen(why) {
        reopening = true;
        const start = generation;
        report("reopening the microphone, track " + why);
        try {
          const s = await navigator.mediaDevices.getUserMedia(constraints);
          if (start !== generation || !audioCtx || !processorNode) { release(s); return; }
          const old = stream;
          try { if (sourceNode) sourceNode.disconnect(); } catch (e) {}
          stream = s;
          sourceNode = audioCtx.createMediaStreamSource(s);
          sourceNode.connect(processorNode);
          listen(track());
          mutedAt = Date.now();
          if (!track().muted) backoff = 1000;
          release(old);
          report("microphone reopened");
        } catch (err) {
          report("reopening the microphone failed: " + ((err && err.name) || String(err)));
        } finally {
          if (start === generation) {
            reopening = false;
            nextReopen = Date.now() + backoff;
            backoff = Math.min(8000, backoff * 2);
          }
        }
      }

      // The input for `preference` ("builtIn" or "external") among those listed; labels are empty until this page has
      // had the microphone once.
      async function chooseDevice(preference) {
        const inputs = (await navigator.mediaDevices.enumerateDevices()).filter(d => d.kind === "audioinput" && d.label);
        const found = preference === "builtIn" ? inputs.find(d => builtInLabel.test(d.label))
          : inputs.find(d => !builtInLabel.test(d.label));
        return found ? found.deviceId : null;
      }

      function kind(label) {
        if (!label) return "unknown";
        return builtInLabel.test(label) ? "builtIn" : "external";
      }

      // `next` (from the keyboard): the constraints and microphone for this dictation; a restart passes nothing and
      // keeps the last ones.
      window.startCapture = async function(next) {
        let s = null, c = null;
        try {
          window.stopCapture();
          const start = generation;
          if (next && next.audio) request = next;

          if (!navigator.mediaDevices || !navigator.mediaDevices.getUserMedia) {
            post({ type: "error", message: "navigator.mediaDevices.getUserMedia unavailable" });
            return;
          }

          const askedAt = performance.now();
          const preference = request.microphone;
          let id = preference === "system" ? null : (pickedDevice[preference] || null);
          constraints = { audio: id ? Object.assign({}, request.audio, { deviceId: { ideal: id } }) : request.audio };
          s = await navigator.mediaDevices.getUserMedia(constraints);
          if (start !== generation) { release(s); return; }
          if (preference !== "system") {
            // Once the page has the microphone the inputs have labels: move to the chosen one if WebKit took another.
            const chosen = await chooseDevice(preference);
            if (start !== generation) { release(s); return; }
            const current = s.getAudioTracks()[0];
            const currentId = current && current.getSettings ? current.getSettings().deviceId : null;
            if (chosen && chosen !== currentId) {
              try {
                const moved = await navigator.mediaDevices.getUserMedia(
                  { audio: Object.assign({}, request.audio, { deviceId: { exact: chosen } }) });
                if (start !== generation) { release(moved); release(s); return; }
                release(s);
                s = moved;
              } catch (err) {
                // That input won't open: keep WebKit's.
                post({ type: "state", cause: "the chosen microphone didn't open: " + ((err && err.name) || String(err)),
                       context: "starting", muted: false, ended: false });
              }
            }
            if (chosen) {
              pickedDevice[preference] = chosen;
              // Reopening (`heal`) asks for the same input, but takes another if it went away.
              constraints = { audio: Object.assign({}, request.audio, { deviceId: { ideal: chosen } }) };
            }
          }

          const AudioCtx = window.AudioContext || window.webkitAudioContext;
          c = new AudioCtx();
          if (c.state === "suspended") {
            await c.resume();
          }
          if (start !== generation) { release(s, c); return; }
          stream = s;
          audioCtx = c;

          sourceNode = audioCtx.createMediaStreamSource(stream);
          processorNode = audioCtx.createScriptProcessor(2048, 1, 1);
          zeroGainNode = audioCtx.createGain();
          zeroGainNode.gain.value = 0;

          processorNode.onaudioprocess = function(e) {
            const input = e.inputBuffer.getChannelData(0);
            const len = input.length;
            let sum = 0;
            const int16 = new Int16Array(len);
            for (let i = 0; i < len; i++) {
              const s = Math.max(-1, Math.min(1, input[i]));
              sum += s * s;
              int16[i] = s < 0 ? s * 0x8000 : s * 0x7FFF;
            }
            const rms = Math.sqrt(sum / len);
            const db = 20 * Math.log10(Math.max(rms, 1e-5));
            const normalized = Math.min(1.0, Math.max(0.08, (db + 50) / 50));

            post({
              type: "pcm",
              sampleRate: audioCtx.sampleRate,
              rms: normalized,
              db: db,
              data: int16ToBase64(int16)
            });
          };

          sourceNode.connect(processorNode);
          processorNode.connect(zeroGainNode);
          zeroGainNode.connect(audioCtx.destination);

          mutedAt = Date.now();
          listen(track());
          audioCtx.onstatechange = function() { report("statechange"); };
          reviveTimer = setInterval(heal, 500);

          const t0 = track();
          post({ type: "started", sampleRate: audioCtx.sampleRate, micMs: performance.now() - askedAt,
                 device: kind(t0 ? t0.label : ""), preference: preference });
        } catch (err) {
          if (s !== stream) release(s, c);
          post({ type: "error", message: (err && err.name ? err.name + ": " : "") + (err && err.message ? err.message : String(err)) });
        }
      };

      window.stopCapture = function() {
        generation++;
        reopening = false;
        nextReopen = 0;
        backoff = 1000;
        reported = "";
        try {
          if (reviveTimer) {
            clearInterval(reviveTimer);
            reviveTimer = null;
          }
          if (processorNode) {
            processorNode.onaudioprocess = null;
            processorNode.disconnect();
            processorNode = null;
          }
          if (sourceNode) {
            sourceNode.disconnect();
            sourceNode = null;
          }
          if (zeroGainNode) {
            zeroGainNode.disconnect();
            zeroGainNode = null;
          }
          if (stream) {
            stream.getTracks().forEach(t => { t.onmute = null; t.onunmute = null; t.onended = null; t.stop(); });
            stream = null;
          }
          if (audioCtx) {
            audioCtx.onstatechange = null;
            audioCtx.close().catch(() => {});
            audioCtx = null;
          }
        } catch (e) {}
      };
    </script>
    </body>
    </html>
    """
}

#if DEBUG
// MARK: - Synthetic speech backend (Debug builds; `WebViewDictationEngine.syntheticTranscriptKey`)

/// Plays a script of words as live results, the way `DictationTranscriber` grows its text, and returns them as the
/// final text. Where one dictation stops, the next one goes on (`cursor`), so open mic can be shown in the simulator.
@MainActor
final class SyntheticSpeechBackend: SpeechRecognitionBackend {
    static let wordInterval: TimeInterval = 0.32
    static let pauseLength: TimeInterval = 1.6
    let name = "Synthetic speech (Debug)"
    var onPartial: ((String) -> Void)?

    private enum Step { case word(String), pause, end }
    /// The script has "~": a keyboard stopped mid-dictation (`interrupt`) can't finish the text, as one that iOS froze
    /// first; the recording is held and the next keyboard transcribes it (`HeldDictationTranscriber`, which then
    /// "hears" the script's words).
    var freezesWhenStopped: Bool { Self.script.contains("~") }
    /// The script's words, as a held recording of it transcribes.
    static func scriptWords(_ script: String) -> String {
        script.replacingOccurrences(of: "~", with: " ").replacingOccurrences(of: "|", with: " ")
            .replacingOccurrences(of: "/", with: " ").split(separator: " ").joined(separator: " ")
    }
    private static var script = ""
    private static var cursor = 0
    private let steps: [Step]
    private var heard: [[String]] = [[]]
    private var timer: Timer?
    private(set) var isSpeaking = false

    init(script: String) {
        if script != Self.script {
            Self.script = script
            Self.cursor = 0
        }
        steps = Self.parse(script)
        if Self.cursor >= steps.count { Self.cursor = 0 }
        scheduleNext(after: 0.45)
    }

    private static func parse(_ script: String) -> [Step] {
        var steps: [Step] = []
        for piece in script.replacingOccurrences(of: "|", with: " | ").replacingOccurrences(of: "/", with: " / ")
            .split(separator: " ") {
            switch piece {
            case "|": steps.append(.pause)
            case "/": steps.append(.end)
            case "~": break
            default: steps.append(.word(String(piece)))
            }
        }
        return steps
    }

    private func scheduleNext(after delay: TimeInterval) {
        timer?.invalidate()
        let timer = Timer(timeInterval: delay, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated { self?.advance() }
        }
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    private func advance() {
        guard Self.cursor < steps.count else {
            isSpeaking = false
            return
        }
        let step = steps[Self.cursor]
        Self.cursor += 1
        switch step {
        case .word(let word):
            isSpeaking = true
            heard[heard.count - 1].append(word)
            onPartial?(text(final: false))
            scheduleNext(after: Self.wordInterval)
        case .pause:
            isSpeaking = false
            if !(heard.last?.isEmpty ?? true) { heard.append([]) }
            // The engine's "final" result at a pause: the sentence gets its period (the words don't change).
            onPartial?(text(final: false))
            scheduleNext(after: Self.pauseLength)
        case .end:
            isSpeaking = false
        }
    }

    /// Each pause a sentence end, the way Apple's engine punctuates: "Remind me to call Sam. Send."
    private func text(final: Bool) -> String {
        let sentences = heard.filter { !$0.isEmpty }.map { words -> String in
            let joined = words.joined(separator: " ")
            return joined.prefix(1).uppercased() + joined.dropFirst()
        }
        guard !sentences.isEmpty else { return "" }
        let closed = heard.last?.isEmpty == true || final
        return sentences.enumerated().map { index, sentence in
            index < sentences.count - 1 || closed ? sentence + "." : sentence
        }.joined(separator: " ")
    }

    func append(_ buffer: AVAudioPCMBuffer) {}

    func finish(timeout: TimeInterval) async -> String {
        timer?.invalidate()
        isSpeaking = false
        // A dictation stopped mid-script: the next one goes on after the words already heard.
        return text(final: true)
    }

    func cancel() {
        timer?.invalidate()
        isSpeaking = false
    }
}
#endif

/// The capture web view's delegate after it's discarded: refuses any late camera or microphone request, so WebKit never
/// falls back to its own permission alert (which crashes a keyboard extension). Lives for the whole process, because
/// `WKWebView.uiDelegate` is weak.
final class MediaPermissionRefuser: NSObject, WKUIDelegate {
    static let shared = MediaPermissionRefuser()

    func webView(_ webView: WKWebView, requestMediaCapturePermissionFor origin: WKSecurityOrigin,
                 initiatedByFrame frame: WKFrameInfo, type: WKMediaCaptureType,
                 decisionHandler: @escaping (WKPermissionDecision) -> Void) {
        decisionHandler(.deny)
    }
}
