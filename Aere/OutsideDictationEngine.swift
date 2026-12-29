import AVFAudio
import Darwin
import FluidAudio
import Foundation
import Speech
import UIKit

// The real pieces behind `OutsideDictationController` (app only): the microphone (AVAudioSession + AVAudioEngine),
// the keyboard's speech engines (Apple SpeechAnalyzer from `SpeechRecognitionBackends.swift`, Parakeet through
// `KeyboardParakeet.load`), and the keyboard's text pipeline (spoken symbols, My Words, spoken formatting, cleanup
// style). The keyboard's files are compiled into the app target unchanged; see
// docs/research/dictate-outside-the-keyboard.md.

extension OutsideDictationController {
    /// The app's controller: the system microphone, or, in Debug builds with `debug.outsideDictationScript` set, a
    /// scripted stand-in that "hears" that text (the simulator has no speech model).
    static let shared: OutsideDictationController = {
        #if DEBUG
        if let script = OutsideDictationSynthetic.script {
            return OutsideDictationController(audio: OutsideDictationSynthetic.Audio(),
                                              recognizer: { OutsideDictationSynthetic.Recognizer(script: script) },
                                              polisher: KeyboardPipelinePolisher(),
                                              activity: OutsideDictationLiveActivity(),
                                              output: OutsideDictationOutput())
        }
        #endif
        return OutsideDictationController(audio: SystemOutsideDictationAudio(),
                                          recognizer: { KeyboardEnginesRecognizer() },
                                          polisher: KeyboardPipelinePolisher(),
                                          activity: OutsideDictationLiveActivity(),
                                          output: OutsideDictationOutput())
    }()

    /// Called at launch (`AereApp.init`), before iOS performs an intent that launched Aere in the background.
    static func registerCommands() {
        #if DEBUG
        OutsideDictationSynthetic.applyLaunchArguments()
        #endif
        Task {
            await OutsideDictationCommandBus.shared.register { command in
                await OutsideDictationController.shared.handle(command)
            }
        }
        OutsideDictationLiveActivity.endLeftovers()
        NotificationCenter.default.addObserver(forName: UIApplication.didReceiveMemoryWarningNotification, object: nil,
                                               queue: .main) { _ in
            MainActor.assumeIsolated { AppParakeet.shared.release(reason: "memory warning") }
        }
        NotificationCenter.default.addObserver(forName: UIApplication.didEnterBackgroundNotification, object: nil,
                                               queue: .main) { _ in
            MainActor.assumeIsolated {
                // Parakeet's weights count against a background app: let them go unless a dictation needs them.
                if !OutsideDictationController.shared.phase.isBusy { AppParakeet.shared.release(reason: "background") }
            }
        }
    }
}

// MARK: - Microphone settings

/// Which microphone and mode the app records with: Settings › Dictation › Microphone and Voice Isolation
/// (`Shared/DictationInputSettings.swift`, shared with the keyboard), routed by `MicrophoneRoute`.
struct OutsideDictationAudioSettings: Equatable {
    var microphone: MicrophoneChoice = .automatic
    var voiceIsolation = false

    static func current() -> OutsideDictationAudioSettings {
        OutsideDictationAudioSettings(microphone: AppGroupConfig.microphoneChoice,
                                      voiceIsolation: AppGroupConfig.voiceIsolationEnabled)
    }

    var categoryOptions: AVAudioSession.CategoryOptions {
        MicrophoneRoute.categoryOptions(allowingBluetooth: microphone.allowsBluetooth)
    }

    var mode: AVAudioSession.Mode { MicrophoneRoute.mode(voiceIsolation: voiceIsolation) }
}

// MARK: - Microphone

/// AVAudioSession + AVAudioEngine input tap. Session and engine calls run on their own queue (GEMINI.md: main-thread
/// responsiveness warnings); buffers and levels hop to the main actor in order.
@MainActor
final class SystemOutsideDictationAudio: OutsideDictationAudioSource {
    /// Every change to the app's audio session happens here, in order (also AppStylesGuidePlayer.swift's).
    nonisolated static let sessionQueue = DispatchQueue(label: "com.sanskarthapa.aere.outside-dictation.audio")
    private let queue = SystemOutsideDictationAudio.sessionQueue
    private nonisolated(unsafe) var engine: AVAudioEngine?
    private var interruptionObserver: NSObjectProtocol?

    var permission: OutsideDictationMicPermission {
        switch AVAudioApplication.shared.recordPermission {
        case .granted: return .granted
        case .denied: return .denied
        default: return .undetermined
        }
    }

    func requestPermission() async -> Bool {
        await AVAudioApplication.requestRecordPermission()
    }

    func start(onBuffer: @escaping @MainActor (AVAudioPCMBuffer) -> Void,
               onLevel: @escaping @MainActor (Float) -> Void,
               onInterruption: @escaping @MainActor () -> Void) async throws {
        let settings = OutsideDictationAudioSettings.current()
        // The setup's floating window gives up the audio session: from here on it is the recording's.
        AppStylesGuideWindow.shared.endForRecording()
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            queue.async { [self] in
                do {
                    try Self.configureSession(settings)
                    let engine = AVAudioEngine()
                    let input = engine.inputNode
                    if settings.voiceIsolation { try? input.setVoiceProcessingEnabled(true) }
                    let format = input.outputFormat(forBus: 0)
                    guard format.sampleRate > 0, format.channelCount > 0 else {
                        throw OutsideDictationFailure.microphoneUnavailable
                    }
                    input.installTap(onBus: 0, bufferSize: 4_096, format: format) { buffer, _ in
                        guard let copy = Self.copy(buffer) else { return }
                        let level = Self.level(of: copy)
                        DispatchQueue.main.async {
                            MainActor.assumeIsolated {
                                onBuffer(copy)
                                onLevel(level)
                            }
                        }
                    }
                    engine.prepare()
                    try engine.start()
                    self.engine = engine
                    continuation.resume()
                } catch {
                    Self.deactivate()
                    continuation.resume(throwing: error)
                }
            }
        }
        interruptionObserver = NotificationCenter.default.addObserver(
            forName: AVAudioSession.interruptionNotification, object: AVAudioSession.sharedInstance(), queue: .main
        ) { notification in
            let raw = notification.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt
            guard raw.flatMap(AVAudioSession.InterruptionType.init(rawValue:)) == .began else { return }
            MainActor.assumeIsolated { onInterruption() }
        }
    }

    func stop() async {
        if let interruptionObserver { NotificationCenter.default.removeObserver(interruptionObserver) }
        interruptionObserver = nil
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            queue.async { [self] in
                if let engine {
                    engine.inputNode.removeTap(onBus: 0)
                    engine.stop()
                    self.engine = nil
                }
                Self.deactivate()
                continuation.resume()
            }
        }
    }

    /// The category only when it changes: on iOS 27 setting it again from the background, even unchanged, asks to
    /// interrupt others and fails with cannotInterruptOthers (Hex TestFlight 129).
    private nonisolated static func configureSession(_ settings: OutsideDictationAudioSettings) throws {
        let session = AVAudioSession.sharedInstance()
        let implicit: AVAudioSession.CategoryOptions = settings.mode == .voiceChat ? [.allowBluetoothHFP] : []
        if session.category != .playAndRecord || session.mode != settings.mode
            || session.categoryOptions.subtracting(implicit) != settings.categoryOptions.subtracting(implicit) {
            try session.setCategory(.playAndRecord, mode: settings.mode, options: settings.categoryOptions)
        }
        try session.setActive(true, options: [])
        let inputs = session.availableInputs ?? []
        if let chosen = MicrophoneRoute.capture(settings.microphone, from: inputs.map(Microphone.init)),
           let input = inputs.first(where: { $0.uid == chosen.uid }) {
            try? session.setPreferredInput(input)
        }
    }

    private nonisolated static func deactivate() {
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
    }

    private nonisolated static func copy(_ buffer: AVAudioPCMBuffer) -> AVAudioPCMBuffer? {
        guard buffer.frameLength > 0,
              let copy = AVAudioPCMBuffer(pcmFormat: buffer.format, frameCapacity: buffer.frameLength) else { return nil }
        copy.frameLength = buffer.frameLength
        let source = UnsafeMutableAudioBufferListPointer(UnsafeMutablePointer(mutating: buffer.audioBufferList))
        let target = UnsafeMutableAudioBufferListPointer(copy.mutableAudioBufferList)
        for (from, to) in zip(source, target) {
            guard let src = from.mData, let dst = to.mData else { continue }
            memcpy(dst, src, Int(min(from.mDataByteSize, to.mDataByteSize)))
        }
        return copy
    }

    /// 0…1 from the first channel's RMS: -50 dB and below is 0, 0 dB is 1.
    nonisolated static func level(of buffer: AVAudioPCMBuffer) -> Float {
        guard let channel = buffer.floatChannelData?[0], buffer.frameLength > 0 else { return 0 }
        var sum: Float = 0
        for i in 0..<Int(buffer.frameLength) { sum += channel[i] * channel[i] }
        let rms = (sum / Float(buffer.frameLength)).squareRoot()
        let decibels = 20 * log10(max(rms, 0.000_01))
        return max(0, min(1, (decibels + 50) / 50))
    }
}

// MARK: - Speech

/// The keyboard's engines in the app: Apple's SpeechAnalyzer (or the classic recognizer) for the live words and the
/// fallback text, Parakeet for the final text when the person uses it and the model is downloaded, as in the keyboard
/// (`KeyboardFinalTextRoute`).
@MainActor
final class KeyboardEnginesRecognizer: OutsideDictationRecognizer {
    /// Longest the Apple engine may take to finish after the audio ends.
    static let appleFinishTimeout: TimeInterval = 3

    private var backend: (any SpeechRecognitionBackend)?
    private let parakeetAudio = ParakeetAudioBuffer()
    private var usesParakeet = false

    func begin(onPartial: @escaping @MainActor (String) -> Void) async throws {
        let hints = DictationVocabulary.load().hints(appendingLexicon: [])
        // The language the keyboard would dictate in (English alone: the iPhone's locale, as before).
        let language = DictationLanguageRouter.current()
        usesParakeet = AppParakeet.shared.canRun(for: language)
        if usesParakeet { AppParakeet.shared.prepare() }

        var backend: (any SpeechRecognitionBackend)?
        if #available(iOS 26.0, *), AppGroupConfig.dictationEngine != .classic,
           let choice = await OnDeviceSpeechModel.choose(for: language.locale) {
            switch await OnDeviceSpeechModel.status(of: choice) {
            case .installed:
                var live = await OnDeviceSpeechModel.liveCompanion(for: choice)
                if let companion = live, await OnDeviceSpeechModel.status(of: companion) != .installed { live = nil }
                backend = AnalyzerSpeechBackend(choice: choice, live: live, contextualStrings: hints)
            case .downloadable:
                Task.detached { try? await OnDeviceSpeechModel.install(choice) }
            default:
                break
            }
        }
        if backend == nil, SFSpeechRecognizer.authorizationStatus() == .authorized {
            backend = try? ClassicSpeechBackend(locale: language.locale)
        }
        guard backend != nil || usesParakeet else { throw OutsideDictationFailure.speechModelMissing }
        backend?.onPartial = onPartial
        self.backend = backend
        AppGroupConfig.appendLog("Outside", "Speech (\(language.locale.identifier)): \(backend?.name ?? "none")" +
                                 (usesParakeet ? " + Parakeet \(AppParakeet.shared.version?.rawValue ?? "?")" : ""))
    }

    func append(_ buffer: AVAudioPCMBuffer) {
        backend?.append(buffer)
        if usesParakeet { parakeetAudio.append(buffer) }
    }

    func finish(heardSeconds: Double) async -> String {
        let apple = await backend?.finish(timeout: Self.appleFinishTimeout) ?? ""
        backend = nil
        guard usesParakeet else { return apple }
        let parakeet = await AppParakeet.shared.transcribe(parakeetAudio.take(), heardSeconds: heardSeconds)
        return KeyboardFinalTextRoute.finalText(parakeet: parakeet, apple: apple).text
    }

    func cancel() {
        backend?.cancel()
        backend = nil
        _ = parakeetAudio.take()
    }
}

/// Parakeet in the app's process: the keyboard's loader (`KeyboardParakeet.load`) and budget, without the keyboard's
/// own state (it writes the keyboard's status for Settings, which the app mustn't overwrite).
@MainActor
final class AppParakeet {
    static let shared = AppParakeet()

    /// How long a dictation's final text waits for a load still in flight (the first load compiles for the Neural
    /// Engine, 15–17 s); after that it is Apple's.
    static let loadWait: TimeInterval = 8

    private var manager: AsrManager?
    private var loadTask: Task<AsrManager?, Never>?
    private var setAside = false
    /// The version `manager` (or `loadTask`) holds.
    private var loadingVersion: ParakeetModelVersion?

    /// The model to use, as the keyboard picks it: the person's target (v2 for English alone, v3 once another
    /// language is on) when it's downloaded, else the other one while the target downloads.
    var version: ParakeetModelVersion? {
        ParakeetModelLineup.loadOrder(target: ParakeetModelLineup.currentTarget(),
                                      complete: ParakeetModelStore.completeVersions).first
    }

    /// The person uses Parakeet (or never chose), this iPhone can run it, a model is downloaded and it writes
    /// `language` (v2 only English). The keyboard's memory limit doesn't apply in the app.
    func canRun(for language: DictationLanguageChoice) -> Bool {
        let plan = KeyboardParakeetPlan.current(ignoringKeyboardLimit: true)
        guard !setAside, plan.keyboardLoads, KeyboardParakeet.hasNeuralEngine || KeyboardParakeet.allowsCPU,
              let version else { return false }
        return ParakeetLanguageRoute.supports(version, choice: language)
    }

    /// Starts loading (off the main thread) if it isn't loaded and memory allows.
    func prepare() {
        guard let version else { return }
        if loadingVersion != version, manager != nil || loadTask != nil { release(reason: "switching to \(version.rawValue)") }
        guard manager == nil, loadTask == nil else { return }
        let memory = KeyboardParakeet.memory()
        guard KeyboardParakeetBudget.allowsLoad(footprint: memory.footprint, available: memory.available) else {
            AppGroupConfig.appendLog("Outside", "Parakeet: not loading, short of memory \(memory)")
            return
        }
        let started = Date()
        let onCPU = !KeyboardParakeet.hasNeuralEngine
        loadingVersion = version
        loadTask = Task {
            do {
                let manager = try await KeyboardParakeet.load(onCPU: onCPU, version: version)
                AppGroupConfig.appendLog("Outside", String(format: "Parakeet loaded in %.1f s %@",
                                                           Date().timeIntervalSince(started), KeyboardParakeet.memory().description))
                return manager
            } catch {
                AppGroupConfig.appendLog("Outside", "Parakeet didn't load: \(error.localizedDescription)")
                return nil
            }
        }
    }

    /// Parakeet's text for 16 kHz `samples`, or nil for Apple's (not loaded in time, too long, short of memory).
    func transcribe(_ samples: [Float], heardSeconds: Double) async -> String? {
        let audioSeconds = max(heardSeconds, Double(samples.count) / ParakeetAudioBuffer.sampleRate)
        guard !samples.isEmpty, audioSeconds <= KeyboardParakeetBudget.longestAudio else { return nil }
        if manager == nil, let loadTask {
            let waiter = Task { @MainActor [weak self] in
                let loaded = await loadTask.value
                guard let self else { return }
                if self.manager == nil { self.manager = loaded }
                if loaded == nil { self.setAside = true }
                self.loadTask = nil
            }
            guard await OneShotSignal.wait(for: waiter, timeout: Self.loadWait) else {
                AppGroupConfig.appendLog("Outside", "Parakeet still loading: Apple's text")
                return nil
            }
        }
        guard let manager else { return nil }
        let memory = KeyboardParakeet.memory()
        guard KeyboardParakeetBudget.allowsTranscription(footprint: memory.footprint, available: memory.available,
                                                         audioSeconds: audioSeconds) else {
            AppGroupConfig.appendLog("Outside", "Parakeet: short of memory \(memory): Apple's text")
            return nil
        }
        do {
            let layers = await manager.decoderLayerCount
            var state = TdtDecoderState.make(decoderLayers: layers)
            let result = try await manager.transcribe(samples, decoderState: &state)
            let text = result.text.trimmingCharacters(in: .whitespacesAndNewlines)
            return text.isEmpty ? nil : text
        } catch {
            AppGroupConfig.appendLog("Outside", "Parakeet failed: \(error.localizedDescription)")
            return nil
        }
    }

    func release(reason: String) {
        loadTask?.cancel()
        loadTask = nil
        loadingVersion = nil
        guard let manager else { return }
        self.manager = nil
        Task { await manager.cleanup() }
        AppGroupConfig.appendLog("Outside", "Parakeet released (\(reason))")
    }
}

// MARK: - Debug: scripted dictation

#if DEBUG
/// Debug builds: `debug.outsideDictationScript` in the App Group (or `--outside-dictation-script <text>`) replaces the
/// microphone and the speech engine with a script, so the simulator (no speech model) runs the whole flow: Live
/// Activity, polish, clipboard and store. Each word is "heard" every 0.15 s.
enum OutsideDictationSynthetic {
    static let scriptKey = "debug.outsideDictationScript"

    static let launchArgument = "--outside-dictation-script"

    /// `--outside-dictation-script <text>` sets the script for this launch; a launch without it clears it.
    static func applyLaunchArguments(_ arguments: [String] = ProcessInfo.processInfo.arguments) {
        if let index = arguments.firstIndex(of: launchArgument), arguments.indices.contains(index + 1) {
            AppGroupConfig.defaults.set(arguments[index + 1], forKey: scriptKey)
        } else {
            AppGroupConfig.defaults.removeObject(forKey: scriptKey)
        }
    }

    static var script: String? {
        AppGroupConfig.defaults.string(forKey: scriptKey).flatMap { $0.isEmpty ? nil : $0 }
    }

    @MainActor
    final class Audio: OutsideDictationAudioSource {
        private var timer: Timer?
        var permission: OutsideDictationMicPermission { .granted }
        func requestPermission() async -> Bool { true }

        func start(onBuffer: @escaping @MainActor (AVAudioPCMBuffer) -> Void,
                   onLevel: @escaping @MainActor (Float) -> Void,
                   onInterruption: @escaping @MainActor () -> Void) async throws {
            AppStylesGuideWindow.shared.endForRecording()
            let format = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 16_000, channels: 1, interleaved: false)!
            var phase: Float = 0
            timer = Timer.scheduledTimer(withTimeInterval: 0.1, repeats: true) { _ in
                MainActor.assumeIsolated {
                    guard let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 1_600) else { return }
                    buffer.frameLength = 1_600
                    phase += 0.7
                    onBuffer(buffer)
                    onLevel(0.4 + 0.3 * sin(phase))
                }
            }
        }

        func stop() async {
            timer?.invalidate()
            timer = nil
        }
    }

    @MainActor
    final class Recognizer: OutsideDictationRecognizer {
        private let words: [String]
        private var heard = 0
        private var timer: Timer?

        init(script: String) {
            words = script.split(separator: " ").map(String.init)
        }

        func begin(onPartial: @escaping @MainActor (String) -> Void) async throws {
            timer = Timer.scheduledTimer(withTimeInterval: 0.15, repeats: true) { [weak self] _ in
                MainActor.assumeIsolated {
                    guard let self, self.heard < self.words.count else { return }
                    self.heard += 1
                    onPartial(self.words.prefix(self.heard).joined(separator: " "))
                }
            }
        }

        func append(_ buffer: AVAudioPCMBuffer) {}

        func finish(heardSeconds: Double) async -> String {
            timer?.invalidate()
            timer = nil
            return words.joined(separator: " ")
        }

        func cancel() {
            timer?.invalidate()
            timer = nil
        }
    }
}
#endif
