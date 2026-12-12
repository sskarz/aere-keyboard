import AVFoundation
import Foundation
import os
import Speech

/// One dictation's speech recognizer. The engine feeds it 16-bit mono PCM from the hidden WKWebView
/// capture and reads live partial text back. Everything runs on device.
@MainActor
protocol SpeechRecognitionBackend: AnyObject {
    /// For logs and the app's status line, e.g. "SpeechAnalyzer (SpeechTranscriber en_US)".
    var name: String { get }
    /// Called on the main actor with the whole transcript so far (finalized + volatile text).
    var onPartial: ((String) -> Void)? { get set }
    func append(_ buffer: AVAudioPCMBuffer)
    /// Ends the audio and returns the final transcript (best effort within `timeout`).
    func finish(timeout: TimeInterval) async -> String
    func cancel()
}

// MARK: - One-shot wait

/// A signal that fires once, and a wait for it that gives up after a timeout. The classic recognizer uses it to
/// stop waiting as soon as its final result arrives instead of always sleeping the whole allowance.
@MainActor
final class OneShotSignal {
    private(set) var isSignalled = false
    private var waiters: [Int: CheckedContinuation<Bool, Never>] = [:]
    private var nextWaiter = 0

    func signal() {
        guard !isSignalled else { return }
        isSignalled = true
        let pending = waiters.values
        waiters.removeAll()
        pending.forEach { $0.resume(returning: true) }
    }

    /// True if `signal()` came (before or during the wait), false if `timeout` passed first.
    func wait(timeout: TimeInterval) async -> Bool {
        if isSignalled { return true }
        guard timeout > 0 else { return false }
        let id = nextWaiter
        nextWaiter += 1
        return await withCheckedContinuation { continuation in
            waiters[id] = continuation
            // Holds the signal until the timeout, so a waiter is always resumed.
            Task { @MainActor in
                try? await Task.sleep(nanoseconds: UInt64(timeout * 1_000_000_000))
                self.waiters.removeValue(forKey: id)?.resume(returning: false)
            }
        }
    }

    /// True if `task` finished within `timeout`. Returns at the timeout even if the task never finishes (it isn't
    /// cancelled here), so a call into a service that stopped answering can't hold the caller.
    static func wait(for task: Task<Void, Never>, timeout: TimeInterval) async -> Bool {
        let done = OneShotSignal()
        Task { @MainActor in
            await task.value
            done.signal()
        }
        return await done.wait(timeout: timeout)
    }
}

// MARK: - Classic SFSpeechRecognizer (iOS 18–25, and the fallback while the new model downloads)

@MainActor
final class ClassicSpeechBackend: SpeechRecognitionBackend {
    /// Longest `finish` waits for the final result after the audio ends. It used to always sleep this long;
    /// now it returns as soon as the recognizer says the result is final.
    static let finalResultWait: TimeInterval = 0.45

    let name: String
    var onPartial: ((String) -> Void)?
    private let request: SFSpeechAudioBufferRecognitionRequest
    private var task: SFSpeechRecognitionTask?
    private var latest = ""
    private let finalResult = OneShotSignal()

    /// Starts an on-device recognition task, or throws why it can't. Nothing is ever sent to a server.
    /// `fallsBackToEnglish`: English alone (the iPhone's locale) may fall back to US English, as before; a language
    /// the person enabled never silently becomes English.
    init(locale: Locale, fallsBackToEnglish: Bool = true) throws {
        let recognizer = SFSpeechRecognizer(locale: locale)
            ?? (fallsBackToEnglish ? SFSpeechRecognizer(locale: Locale(identifier: "en-US")) : nil)
        guard let recognizer else {
            AppGroupConfig.appendLog("WebViewMic", "SFSpeechRecognizer unavailable for \(locale.identifier)")
            throw DictationEngineError.onDeviceRecognitionUnavailable
        }
        guard recognizer.supportsOnDeviceRecognition else {
            AppGroupConfig.appendLog("WebViewMic", "No on-device recognition for \(recognizer.locale.identifier)")
            throw DictationEngineError.onDeviceRecognitionUnavailable
        }
        guard recognizer.isAvailable else {
            AppGroupConfig.appendLog("WebViewMic", "SFSpeechRecognizer not available right now")
            throw DictationEngineError.speechRecognizerUnavailable
        }
        name = "SFSpeechRecognizer (\(recognizer.locale.identifier))"
        request = SFSpeechAudioBufferRecognitionRequest()
        request.shouldReportPartialResults = true
        request.addsPunctuation = true
        request.requiresOnDeviceRecognition = true
        task = recognizer.recognitionTask(with: request) { [weak self] result, error in
            let text = result?.bestTranscription.formattedString
            let isFinal = result?.isFinal ?? false
            if let error {
                AppGroupConfig.appendLog("WebViewMic", "Speech task notice: \(error.localizedDescription)")
            }
            guard text != nil || isFinal || error != nil else { return }
            Task { @MainActor [weak self] in
                guard let self else { return }
                if let text {
                    self.latest = text
                    self.onPartial?(text)
                }
                // A final result, or an error that ended the task: nothing more is coming.
                if isFinal || error != nil { self.finalResult.signal() }
            }
        }
    }

    func append(_ buffer: AVAudioPCMBuffer) {
        request.append(buffer)
    }

    func finish(timeout: TimeInterval) async -> String {
        request.endAudio()
        // Wait for the recognizer's final tokens, but no longer than it takes them to arrive.
        _ = await finalResult.wait(timeout: min(timeout, Self.finalResultWait))
        task?.cancel()
        task = nil
        return latest
    }

    func cancel() {
        request.endAudio()
        task?.cancel()
        task = nil
    }
}

// MARK: - SpeechAnalyzer (iOS 26+)

/// An analyzer whose model is already loaded (`prepareToAnalyze`), made while the keyboard is on screen so the
/// next dictation's first words and its final text don't wait for the model. One analyzer serves one dictation.
@available(iOS 26.0, *)
@MainActor
final class PreparedSpeechAnalyzer {
    let choice: OnDeviceSpeechModel.Choice
    let module: any SpeechModule
    /// The live-caption companion running next to `module` (see `OnDeviceSpeechModel.liveCompanion`), if any.
    let live: OnDeviceSpeechModel.Choice?
    let liveModule: (any SpeechModule)?
    let analyzer: SpeechAnalyzer
    /// The audio format the analyzer asked for, so the dictation can convert its first chunk at once.
    let format: AVAudioFormat

    init(choice: OnDeviceSpeechModel.Choice, module: any SpeechModule, live: OnDeviceSpeechModel.Choice? = nil,
         liveModule: (any SpeechModule)? = nil, analyzer: SpeechAnalyzer, format: AVAudioFormat) {
        self.choice = choice
        self.module = module
        self.live = liveModule == nil ? nil : live
        self.liveModule = live == nil ? nil : liveModule
        self.analyzer = analyzer
        self.format = format
    }
}

/// Streams the capture into `SpeechAnalyzer` with `SpeechTranscriber` (or `DictationTranscriber`).
/// The model runs out of process, so it costs the keyboard only a few MB. Audio that arrives before
/// the analyzer has picked its input format is queued, so the first words are never lost.
///
/// With a live companion (`OnDeviceSpeechModel.liveCompanion`), the same analyzer also runs `DictationTranscriber`
/// on the same audio: its quicker, steadier results are what `onPartial` shows while recording, and
/// `SpeechTranscriber`'s results are still the text `finish` returns. If the companion produces nothing (or fails),
/// the live text falls back to `SpeechTranscriber`'s.
@available(iOS 26.0, *)
@MainActor
final class AnalyzerSpeechBackend: SpeechRecognitionBackend {
    let name: String
    var onPartial: ((String) -> Void)?

    private let module: any SpeechModule
    private let liveModule: (any SpeechModule)?
    private let analyzer: SpeechAnalyzer
    private let input: AsyncStream<AnalyzerInput>.Continuation
    private var analyzerFormat: AVAudioFormat?
    private var converter: AVAudioConverter?
    private var queued: [AVAudioPCMBuffer] = []
    private var finalized = ""
    private var volatile = ""
    private var liveFinalized = ""
    private var liveVolatile = ""
    private var liveFailed = false
    private var failed = false
    private var startTask: Task<Void, Never>?
    private var resultsTask: Task<Void, Never>?
    private var liveResultsTask: Task<Void, Never>?

    /// `prepared` is a warmed-up analyzer for `choice` and `live` (see `OnDeviceSpeechRuntime.prewarm`); nil makes a
    /// fresh one. `live` is the live-caption companion to run alongside (nil: `choice` alone).
    /// `knownFormat` is the analyzer's audio format when it is already known, so no audio waits for it.
    init(choice: OnDeviceSpeechModel.Choice, live: OnDeviceSpeechModel.Choice? = nil, contextualStrings: [String],
         prepared: PreparedSpeechAnalyzer? = nil, knownFormat: AVAudioFormat? = nil) {
        let prepared = prepared?.choice == choice && prepared?.live == live ? prepared : nil
        let module = prepared?.module ?? OnDeviceSpeechModel.makeModule(choice)
        let liveModule = prepared?.liveModule ?? live.map(OnDeviceSpeechModel.makeModule)
        let modules = [module] + (liveModule.map { [$0] } ?? [])
        let analyzer = prepared?.analyzer ?? OnDeviceSpeechRuntime.makeAnalyzer(modules)
        self.module = module
        self.liveModule = liveModule
        self.analyzer = analyzer
        let liveName = live.map { " + live \($0.module.rawValue)" } ?? ""
        name = "SpeechAnalyzer (\(choice.module.rawValue) \(choice.locale.identifier)\(liveName)\(prepared == nil ? "" : ", prewarmed"))"
        // With the format known, audio is converted and handed to the stream (which buffers it until the
        // analyzer reads) from the first chunk on, instead of queueing until `start` returns.
        analyzerFormat = prepared?.format ?? knownFormat
        let (stream, continuation) = AsyncStream<AnalyzerInput>.makeStream()
        input = continuation

        resultsTask = Self.readResults(of: module) { [weak self] text, isFinal in
            self?.receive(text, isFinal: isFinal, live: false)
        } ended: { error in
            AppGroupConfig.appendLog("WebViewMic", "SpeechAnalyzer results ended: \(error.localizedDescription)")
        }
        if let liveModule {
            liveResultsTask = Self.readResults(of: liveModule) { [weak self] text, isFinal in
                self?.receive(text, isFinal: isFinal, live: true)
            } ended: { [weak self] error in
                AppGroupConfig.appendLog("WebViewMic", "Live companion results ended: \(error.localizedDescription)")
                self?.liveFailed = true
            }
        }

        let startFormat = analyzerFormat
        let formatKey = OnDeviceSpeechRuntime.formatKey(choice, live: live)
        startTask = Task { [weak self, analyzer, modules] in
            var format = startFormat
            if format == nil {
                format = await SpeechAnalyzer.bestAvailableAudioFormat(compatibleWith: modules)
                if let format { OnDeviceSpeechRuntime.rememberFormat(format, forKey: formatKey) }
            }
            if !contextualStrings.isEmpty {
                let context = AnalysisContext()
                context.contextualStrings[.general] = Array(contextualStrings.prefix(100))
                try? await analyzer.setContext(context)
            }
            do {
                try await analyzer.start(inputSequence: stream)
                self?.analyzerReady(format: format)
            } catch {
                AppGroupConfig.appendLog("WebViewMic", "SpeechAnalyzer failed to start: \(error.localizedDescription)")
                self?.failed = true
                if live != nil {
                    // Possibly the companion's doing: later dictations run the main model alone.
                    OnDeviceSpeechRuntime.dropLiveCompanion()
                } else {
                    OnDeviceSpeechRuntime.markFailed()
                }
            }
        }
    }

    func append(_ buffer: AVAudioPCMBuffer) {
        guard !failed else { return }
        if analyzerFormat == nil {
            queued.append(buffer)
        } else {
            yield(buffer)
        }
    }

    func finish(timeout: TimeInterval) async -> String {
        let analyzer = self.analyzer
        let input = self.input
        let start = startTask
        let results = resultsTask
        // The start (it flushes queued audio), the end of the input, the finalize and the last results, all within
        // `timeout`. The results sequence ends once the analyzer has finalized everything. The wait is a race, not a
        // cancel-then-await, so a speech service that stops answering (a start or a finalize that never returns, even
        // cancelled) can't hold ✓ at "Transcribing…": the text so far is returned.
        let work = Task { @MainActor in
            await start?.value
            input.finish()
            try? await analyzer.finalizeAndFinishThroughEndOfInput()
            await results?.value
        }
        if !(await OneShotSignal.wait(for: work, timeout: timeout)) {
            AppGroupConfig.appendLog("WebViewMic", String(format: "SpeechAnalyzer didn't finish within %.1f s: keeping the text so far", timeout))
            input.finish()
            work.cancel()
            results?.cancel()
            start?.cancel()
        }
        // Only the main model's text is inserted: the companion's last words are not waited for.
        liveResultsTask?.cancel()
        return transcript
    }

    func cancel() {
        input.finish()
        resultsTask?.cancel()
        liveResultsTask?.cancel()
        startTask?.cancel()
        let analyzer = self.analyzer
        Task { await analyzer.cancelAndFinishNow() }
    }

    // MARK: Private

    /// Reads one module's results on the main actor until they end.
    private static func readResults(of module: any SpeechModule, _ handle: @escaping @MainActor (String, Bool) -> Void,
                                    ended: @escaping @MainActor (Error) -> Void) -> Task<Void, Never> {
        Task { @MainActor in
            do {
                if let transcriber = module as? SpeechTranscriber {
                    for try await result in transcriber.results { handle(String(result.text.characters), result.isFinal) }
                } else if let transcriber = module as? DictationTranscriber {
                    for try await result in transcriber.results { handle(String(result.text.characters), result.isFinal) }
                }
            } catch {
                ended(error)
            }
        }
    }

    private var transcript: String {
        (finalized + volatile).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var liveTranscript: String {
        (liveFinalized + liveVolatile).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// What the bar shows while recording: the companion's text once it has any, else the main model's.
    var displayedTranscript: String {
        LiveTranscriptChoice.displayed(main: transcript, live: liveTranscript, liveFailed: liveFailed)
    }

    private func receive(_ text: String, isFinal: Bool, live: Bool) {
        if live {
            if isFinal {
                liveFinalized += text
                liveVolatile = ""
            } else {
                liveVolatile = text
            }
        } else if isFinal {
            finalized += text
            volatile = ""
        } else {
            volatile = text
        }
        let shown = displayedTranscript
        // The main model's results don't change the caption while the companion is driving it.
        guard shown != lastShown else { return }
        lastShown = shown
        onPartial?(shown)
    }

    private var lastShown = ""

    private func analyzerReady(format: AVAudioFormat?) {
        if analyzerFormat == nil {
            analyzerFormat = format ?? AVAudioFormat(commonFormat: .pcmFormatInt16, sampleRate: 16_000, channels: 1, interleaved: true)
        }
        let pending = queued
        queued.removeAll()
        pending.forEach(yield)
    }

    private func yield(_ buffer: AVAudioPCMBuffer) {
        guard let target = analyzerFormat else { return }
        guard let converted = convert(buffer, to: target) else { return }
        input.yield(AnalyzerInput(buffer: converted))
    }

    private func convert(_ buffer: AVAudioPCMBuffer, to format: AVAudioFormat) -> AVAudioPCMBuffer? {
        if buffer.format == format { return buffer }
        if converter == nil || converter?.inputFormat != buffer.format {
            converter = AVAudioConverter(from: buffer.format, to: format)
            converter?.primeMethod = .none
        }
        guard let converter else { return nil }
        let ratio = format.sampleRate / buffer.format.sampleRate
        let capacity = AVAudioFrameCount((Double(buffer.frameLength) * ratio).rounded(.up)) + 16
        guard let output = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: capacity) else { return nil }
        var consumed = false
        var error: NSError?
        let status = converter.convert(to: output, error: &error) { _, outStatus in
            if consumed {
                outStatus.pointee = .noDataNow
                return nil
            }
            consumed = true
            outStatus.pointee = .haveData
            return buffer
        }
        if status == .error {
            AppGroupConfig.appendLog("WebViewMic", "Audio conversion failed: \(error?.localizedDescription ?? "?")")
            return nil
        }
        return output.frameLength > 0 ? output : nil
    }
}

/// Which transcript the live caption shows when a companion model runs next to the main one. Pure, for tests.
enum LiveTranscriptChoice {
    /// The companion's text once it has any (it is the quicker one); the main model's before that, or once the
    /// companion has failed and the main model has caught up with what it showed.
    static func displayed(main: String, live: String, liveFailed: Bool) -> String {
        if live.isEmpty { return main }
        if liveFailed, main.count >= live.count { return main }
        return live
    }
}

// MARK: - Engine choice

/// Picks the recognizer for each dictation. `prepare()` runs when the keyboard appears so `start()`
/// can choose synchronously: SpeechAnalyzer when its model is installed and memory allows, else the
/// classic recognizer (and the model download is started for next time). It also keeps one analyzer
/// warmed up (`prewarm`) while the keyboard is on screen, so a dictation never waits for the model to load.
@MainActor
enum OnDeviceSpeechRuntime {
    /// Installed SpeechAnalyzer model for the iPhone's language, once `prepare()` has found it.
    private(set) static var readyChoice: OnDeviceSpeechModel.Choice?
    /// The installed live-caption companion that runs next to `readyChoice` (see `OnDeviceSpeechModel.liveCompanion`).
    private(set) static var liveChoice: OnDeviceSpeechModel.Choice?
    /// Off: the live text comes from the main model alone (one model per dictation, as before).
    static var usesLiveCompanion = true
    private static var preparing = false
    private static var installRequested = false
    /// The dictation locale `readyChoice` was found for: a change of language (Settings › Languages, the globe key)
    /// looks the model up again.
    private static var preparedLocale: String?
    /// The dictation language has no Apple model on this iPhone (neither module): set by `prepare`.
    private(set) static var unavailableLanguage: KeyboardLanguage?
    private static var liveInstallRequested = false

    /// Below this much free memory the keyboard stays on the classic recognizer (Hex measured the
    /// first SpeechAnalyzer dictation adding ~13 MB to a keyboard extension).
    nonisolated static let minimumHeadroomBytes = 32 * 1_048_576

    /// How long after `prepare()` the analyzer is warmed up: after the keyboard's first frame.
    nonisolated static let prewarmDelay: TimeInterval = 0.3

    /// The analyzer's audio format per model, learned once (asking costs a round trip to the speech service).
    private static var formats: [String: AVAudioFormat] = [:]
    /// The warmed-up analyzer (a `PreparedSpeechAnalyzer`; `AnyObject` so this type stays available on iOS 18).
    private static var prewarmed: AnyObject?
    private static var prewarmTask: Task<Void, Never>?
    /// Bumped whenever the warm analyzer is dropped, so a warm-up still in flight is dropped too.
    private static var prewarmGeneration = 0
    /// Whether the keyboard wants a warm analyzer: set when it appears (with Full Access, outside password fields),
    /// cleared when it hides or memory runs short. A dictation that ends after the keyboard hid doesn't warm one.
    private static var keepWarm = false

    /// `warmUp`: whether to keep the model loaded for the next dictation (true only where dictation can run: Full
    /// Access, not a password field); nil leaves that as the keyboard last said.
    static func prepare(warmUp: Bool? = nil) {
        if let warmUp {
            keepWarm = warmUp
            if !warmUp { dropPrewarmed() }
        }
        guard #available(iOS 26.0, *), AppGroupConfig.dictationEngine != .classic else { return }
        let language = DictationLanguageRouter.current()
        if preparedLocale != language.locale.identifier {
            // Another language now: its own model (installed, or downloaded now for next time).
            if preparedLocale != nil, readyChoice != nil {
                AppGroupConfig.appendLog("WebViewMic", "Dictation language is now \(language.locale.identifier)")
                readyChoice = nil
                liveChoice = nil
                installRequested = false
                liveInstallRequested = false
                dropPrewarmed()
            }
            preparedLocale = language.locale.identifier
            unavailableLanguage = nil
        }
        TwoLanguageDictation.prepare(language)
        if readyChoice != nil {
            prewarm()
            return
        }
        guard !preparing else { return }
        preparing = true
        Task { @MainActor in
            defer { preparing = false }
            guard let choice = await OnDeviceSpeechModel.choose(for: language.locale) else {
                AppGroupConfig.appendLog("WebViewMic", "SpeechAnalyzer: no model for \(language.locale.identifier)")
                if !language.followsDevice {
                    unavailableLanguage = language.language
                    DictationLanguageAvailability.markUnavailable(language.language)
                }
                return
            }
            DictationLanguageAvailability.markAvailable(language.language)
            let status = await OnDeviceSpeechModel.status(of: choice)
            AppGroupConfig.appendLog("WebViewMic", "SpeechAnalyzer \(choice.module.rawValue) \(choice.locale.identifier): \(status)")
            if status == .installed {
                liveChoice = await installedLiveCompanion(for: choice)
                readyChoice = choice
                prewarm()
            } else if status == .downloadable, !installRequested {
                installRequested = true
                Task.detached { try? await OnDeviceSpeechModel.install(choice) }
            }
        }
    }

    static func markFailed() {
        readyChoice = nil
        liveChoice = nil
        dropPrewarmed()
    }

    /// The analyzer with the live companion failed to start: the rest of this keyboard process dictates with the
    /// main model alone.
    static func dropLiveCompanion() {
        guard liveChoice != nil else { return }
        AppGroupConfig.appendLog("WebViewMic", "Live companion dropped after a failed start")
        liveChoice = nil
        dropPrewarmed()
        prewarm()
    }

    /// The live companion for `choice` if its model is on the iPhone. If it can be downloaded, the download is
    /// started (once per process) for next time, as for the main model; until then the main model drives the live text.
    @available(iOS 26.0, *)
    private static func installedLiveCompanion(for choice: OnDeviceSpeechModel.Choice) async -> OnDeviceSpeechModel.Choice? {
        guard usesLiveCompanion, let live = await OnDeviceSpeechModel.liveCompanion(for: choice) else { return nil }
        let status = await OnDeviceSpeechModel.status(of: live)
        AppGroupConfig.appendLog("WebViewMic", "Live companion \(live.module.rawValue) \(live.locale.identifier): \(status)")
        if status == .installed { return live }
        if status == .downloadable, !liveInstallRequested {
            liveInstallRequested = true
            OnDeviceSpeechModel.installLiveCompanionInBackground(for: choice)
        }
        return nil
    }

    /// The companion to run with `choice` in the next dictation (nil: the main model alone).
    private static func liveCompanion(for choice: OnDeviceSpeechModel.Choice) -> OnDeviceSpeechModel.Choice? {
        usesLiveCompanion && readyChoice == choice ? liveChoice : nil
    }

    /// Whether to warm up an analyzer now. Pure, for tests.
    nonisolated static func shouldPrewarm(engine: DictationEngineChoice, hasReadyModel: Bool, alreadyWarm: Bool,
                                          warming: Bool, headroomBytes: Int) -> Bool {
        engine != .classic && hasReadyModel && !alreadyWarm && !warming && hasHeadroom(headroomBytes)
    }

    /// `os_proc_available_memory()` is 0 where iOS sets no limit (the simulator): that counts as enough.
    nonisolated static func hasHeadroom(_ bytes: Int) -> Bool {
        bytes == 0 || bytes >= minimumHeadroomBytes
    }

    /// Loads the speech model into a fresh analyzer ahead of the next dictation (`prepareToAnalyze`). The model
    /// runs in Apple's speech service, so this costs the keyboard only the analyzer object; `releasePrewarmed()`
    /// lets it go when the keyboard hides or memory runs short.
    static func prewarm(after delay: TimeInterval = prewarmDelay) {
        guard #available(iOS 26.0, *), keepWarm, let choice = readyChoice else { return }
        guard shouldPrewarm(engine: AppGroupConfig.dictationEngine, hasReadyModel: true, alreadyWarm: prewarmed != nil,
                            warming: prewarmTask != nil, headroomBytes: Int(os_proc_available_memory())) else { return }
        prewarmGeneration &+= 1
        let generation = prewarmGeneration
        prewarmTask = Task { @MainActor in
            defer { if generation == prewarmGeneration { prewarmTask = nil } }
            if delay > 0 { try? await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000)) }
            guard generation == prewarmGeneration, !Task.isCancelled else { return }
            let started = Date()
            let live = liveCompanion(for: choice)
            let module = OnDeviceSpeechModel.makeModule(choice)
            let liveModule = live.map(OnDeviceSpeechModel.makeModule)
            let modules = [module] + (liveModule.map { [$0] } ?? [])
            let analyzer = makeAnalyzer(modules)
            let format = await audioFormat(forKey: formatKey(choice, live: live), modules: modules)
            do {
                try await analyzer.prepareToAnalyze(in: format)
            } catch {
                AppGroupConfig.appendLog("WebViewMic", "SpeechAnalyzer prewarm failed: \(error.localizedDescription)")
                return
            }
            guard generation == prewarmGeneration, readyChoice == choice else { return }
            prewarmed = PreparedSpeechAnalyzer(choice: choice, module: module, live: live, liveModule: liveModule,
                                               analyzer: analyzer, format: format)
            AppGroupConfig.appendLog("WebViewMic", "SpeechAnalyzer\(live == nil ? "" : " + live companion") prewarmed in "
                                     + "\(Int(Date().timeIntervalSince(started) * 1000)) ms")
        }
    }

    /// Drops the warmed-up analyzer and stops warming new ones until the keyboard appears again (keyboard hidden,
    /// memory warning). The model lingers briefly in the speech service, then unloads.
    static func releasePrewarmed() {
        keepWarm = false
        dropPrewarmed()
    }

    private static func dropPrewarmed() {
        prewarmGeneration &+= 1
        prewarmTask?.cancel()
        prewarmTask = nil
        prewarmed = nil
    }

    /// Every analyzer the keyboard makes. `.lingering` keeps the model loaded for a short while after a
    /// dictation, so the next one (or the next warm-up) doesn't load it again.
    @available(iOS 26.0, *)
    static func makeAnalyzer(_ modules: [any SpeechModule]) -> SpeechAnalyzer {
        SpeechAnalyzer(modules: modules, options: SpeechAnalyzer.Options(priority: .userInitiated, modelRetention: .lingering))
    }

    @available(iOS 26.0, *)
    static func makeAnalyzer(_ module: any SpeechModule) -> SpeechAnalyzer {
        makeAnalyzer([module])
    }

    @available(iOS 26.0, *)
    static func rememberFormat(_ format: AVAudioFormat, forKey key: String) {
        formats[key] = format
    }

    nonisolated static func formatKey(_ choice: OnDeviceSpeechModel.Choice) -> String {
        "\(choice.module.rawValue)|\(choice.locale.identifier)"
    }

    /// The format key for an analyzer running `choice` and, optionally, a live companion (the analyzer's format
    /// suits all its modules, so it can differ from `choice` alone).
    nonisolated static func formatKey(_ choice: OnDeviceSpeechModel.Choice, live: OnDeviceSpeechModel.Choice?) -> String {
        guard let live else { return formatKey(choice) }
        return formatKey(choice) + "+" + formatKey(live)
    }

    @available(iOS 26.0, *)
    private static func audioFormat(forKey key: String, modules: [any SpeechModule]) async -> AVAudioFormat {
        if let known = formats[key] { return known }
        let format = await SpeechAnalyzer.bestAvailableAudioFormat(compatibleWith: modules)
            ?? AVAudioFormat(commonFormat: .pcmFormatInt16, sampleRate: 16_000, channels: 1, interleaved: true)!
        formats[key] = format
        return format
    }

    /// The warmed-up analyzer for `choice` (and `live`), handed to one dictation (or nil). A warm-up still in flight
    /// is dropped instead: the dictation makes its own analyzer, and the model that warm-up started loading helps it.
    @available(iOS 26.0, *)
    private static func takePrewarmed(for choice: OnDeviceSpeechModel.Choice,
                                      live: OnDeviceSpeechModel.Choice?) -> PreparedSpeechAnalyzer? {
        let ready = (prewarmed as? PreparedSpeechAnalyzer).flatMap { $0.choice == choice && $0.live == live ? $0 : nil }
        dropPrewarmed()
        return ready
    }

    static func makeBackend(contextualStrings lexicon: [String]) throws -> any SpeechRecognitionBackend {
        // words: My Words and learned spellings first, then the lexicon's names and phrases (at most 100 in all).
        let contextualStrings = DictationVocabulary.current.hints(appendingLexicon: lexicon)
        if #available(iOS 26.0, *), let choice = readyChoice, AppGroupConfig.dictationEngine != .classic {
            let headroom = os_proc_available_memory()
            if hasHeadroom(Int(headroom)) {
                let live = liveCompanion(for: choice)
                let prepared = takePrewarmed(for: choice, live: live)
                return AnalyzerSpeechBackend(choice: choice, live: live, contextualStrings: contextualStrings,
                                             prepared: prepared, knownFormat: formats[formatKey(choice, live: live)])
            }
            AppGroupConfig.appendLog("WebViewMic", "Low memory (\(headroom / 1_048_576) MB): classic recognizer")
        }
        let language = DictationLanguageRouter.current()
        do {
            return try ClassicSpeechBackend(locale: language.locale, fallsBackToEnglish: language.followsDevice)
        } catch {
            // Apple has no model for an enabled language here: the multilingual Parakeet still writes it (no live
            // caption), else the dictation says so.
            guard !language.followsDevice else { throw error }
            if KeyboardParakeet.shared.writes(language) {
                AppGroupConfig.appendLog("WebViewMic", "No Apple model for \(language.locale.identifier): Parakeet only")
                return ParakeetOnlySpeechBackend(language: language.language)
            }
            throw DictationLanguageError.notOnThisIPhone(language.language)
        }
    }
}
