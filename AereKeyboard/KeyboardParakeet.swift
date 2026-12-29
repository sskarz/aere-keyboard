import AVFAudio
import CoreML
import Darwin
import FluidAudio
import Foundation

/// Settings › Dictation › Speech Model › Parakeet: the keyboard's final text from Parakeet TDT 0.6B on the Neural
/// Engine, in the keyboard's own process, as Hex does (`ios/HEXKeyboard/KeyboardParakeet.swift`): v2 (English) for
/// English alone, v3 (multilingual) once another language is enabled (`ParakeetModelLineup`, `ParakeetMigration`).
///
/// - Loads from the App Group (`ParakeetModelStore`) after the keyboard's first frame (`warmUp`), off the main thread,
///   and stays loaded while the keyboard's process lives, until a memory warning. The first load compiles the model
///   for the Neural Engine (Hex: 15–17 s on an iPhone 17 Pro); a dictation never waits for it.
/// - Why it fits a keyboard: the Neural Engine's copy of the weights (~470 MB) is accounted as
///   `ledger_tag_neural_nofootprint`, outside the footprint jetsam limits. The load checks it landed there (or, where
///   iOS doesn't report that ledger, that Core ML plans the encoder on the Neural Engine) and lets the model go if
///   not; a CPU copy would not fit.
/// - Whenever it can't run (`KeyboardFinalTextRoute`), the dictation keeps Apple's final text, exactly as with Apple
///   chosen. Apple's engine runs during every dictation anyway, for the live caption.
@MainActor
final class KeyboardParakeet {
    static let shared = KeyboardParakeet()

    private struct Loaded {
        let manager: AsrManager
        let seconds: Double
        let cold: Bool
        /// v2 (English) or v3 (multilingual): `ParakeetModelLineup`.
        let version: ParakeetModelVersion
    }

    private var loaded: Loaded?
    private var loadTask: Task<Void, Never>?
    private var loadStartedAt: Date?
    /// Versions that didn't load, or didn't land on the Neural Engine, in this process: not tried again until it
    /// ends. A v3 set aside during a migration leaves v2 in use (it's only deleted once v3 is ready).
    private var setAsideVersions: Set<ParakeetModelVersion> = []
    private var memoryWarnedAt: Date?
    /// The load in progress, told to stop at its next part by a memory warning.
    private var loadInProgress: LoadInProgress?
    private(set) var isTranscribing = false
    private var releasesAfterTranscription = false
    private var lastNote = ""
    /// Swappable for tests, which have neither the model nor a process to lose.
    var loader: (_ onCPU: Bool, ParakeetModelVersion, _ check: @escaping @Sendable () throws -> Void) async throws -> AsrManager = {
        try await KeyboardParakeet.load(onCPU: $0, version: $1, check: $2)
    }
    var record = KeyboardRunRecord.shared

    /// Past this the keyboard stops saying it's getting ready (iOS ends nothing for a slow load).
    static let loadPatience: TimeInterval = 180
    /// The keyboard's Neural Engine memory rose 468 MB when Hex loaded v2 on an iPhone 17 Pro.
    static let neuralEngineEvidence = 100 * KeyboardParakeetBudget.megabyte
    /// A load this long compiled the model (Hex: 0.3 s warm, 16.5 s compiling).
    static let compilingLoad: TimeInterval = 5

    var isLoaded: Bool { loaded != nil }
    /// v2 or v3, once loaded.
    var loadedVersion: ParakeetModelVersion? { loaded?.version }

    /// Whether the loaded model writes this dictation language (and, with two-language dictation, both).
    func writes(_ choice: DictationLanguageChoice) -> Bool {
        loaded.map { ParakeetLanguageRoute.supports($0.version, choice: choice) } ?? false
    }
    var isLoading: Bool { loadTask != nil }

    /// Whether the dictation should keep a 16 kHz copy of its audio for Parakeet: the model is loaded, or loading and
    /// may be ready by ✓.
    var wantsAudio: Bool {
        KeyboardParakeetPlan.current().keyboardLoads && (loaded != nil || loadTask != nil)
    }

    /// After the keyboard's first frame, with Full Access: notes the keyboard's memory limit for the app, then loads
    /// the model when the plan, the memory and the hardware allow.
    func warmUp(isDictating: Bool = false) {
        // How the last process ended is read off the main thread: nearly always done by now.
        guard record.whenRead({ [weak self] in self?.warmUp(isDictating: isDictating) }) else { return }
        let settings = KeyboardParakeetSettings()
        let memory = Self.memory()
        if memory.available > 0 { settings.recordKeyboardLimit(memory.footprint + memory.available) }
        // Never swapped or dropped under a dictation, or while it still writes the last one. The next appearance looks again.
        guard loaded == nil || !(isTranscribing || isDictating) else { return }
        let plan = KeyboardParakeetPlan.current(settings: settings)
        if !plan.keyboardLoads, loaded != nil, loadTask == nil {
            release(reason: "plan \(plan)")
            return
        }
        // Which model: the person's target when it's in, else the other one while the target downloads.
        let target = ParakeetModelLineup.currentTarget()
        let candidate = ParakeetModelLineup.loadOrder(target: target, complete: ParakeetModelStore.completeVersions)
            .first { !setAsideVersions.contains($0) }
        if let current = loaded, let candidate, current.version != candidate, loadTask == nil {
            release(reason: "switching to \(candidate.rawValue)")
        }
        let decision = KeyboardParakeetLoadDecision.decide(
            plan: plan, alreadyLoaded: loaded != nil, loading: loadTask != nil, setAside: candidate == nil,
            secondsSinceMemoryWarning: memoryWarnedAt.map { Date().timeIntervalSince($0) },
            footprint: memory.footprint, available: memory.available,
            hasNeuralEngine: Self.hasNeuralEngine, allowsCPU: Self.allowsCPU,
            endedInLoad: !record.speechModelMayLoad()
        )
        guard decision == .load else {
            if case .skip(let why) = decision {
                note("not loading: \(why) \(memory)")
                if plan.keyboardLoads, loaded == nil, loadTask == nil,
                   why == "short of memory" || why == "no Neural Engine" || why == "set aside in this process"
                    || why == KeyboardParakeetLoadDecision.endedInLoadReason {
                    settings.setKeyboardState(.unavailable, detail: why)
                }
            }
            return
        }
        guard let version = candidate else { return }
        startLoad(version, settings: settings, memory: memory)
    }

    /// `warmUp` decided to.
    func startLoad(_ version: ParakeetModelVersion, settings: KeyboardParakeetSettings, memory: ProcessMemory) {
        settings.setKeyboardState(.preparing)
        AppGroupConfig.appendLog("Parakeet", "loading \(version.rawValue) \(memory)")
        let started = Date()
        loadStartedAt = started
        let onCPU = !Self.hasNeuralEngine
        let progress = LoadInProgress()
        loadInProgress = progress
        loadTask = Task { [weak self, loader, record] in
            let neuralBefore = Self.memory().neural
            // Should the load end this process, the next one knows (`KeyboardRunRecord`).
            await Task.detached(priority: .utility) { record.willLoad(KeyboardRunRecord.speechModel) }.value
            var succeeded = false
            defer { record.didLoad(KeyboardRunRecord.speechModel, succeeded: succeeded) }
            do {
                let manager = try await loader(onCPU, version, progress.check)
                let after = Self.memory()
                let onEngine: Bool
                if onCPU {
                    onEngine = Self.allowsCPU
                } else if after.neural - neuralBefore >= Self.neuralEngineEvidence {
                    onEngine = true
                } else {
                    // Where iOS doesn't report the Neural Engine's memory, ask Core ML where it plans the encoder.
                    onEngine = after.neural == 0 ? await Self.plansNeuralEngine(version: version) : false
                }
                guard let self else { await manager.cleanup(); return }
                if progress.isWarned { // after the last part
                    await manager.cleanup()
                    throw KeyboardParakeetLoadCheck.Stop.memoryWarning
                }
                self.loadTask = nil
                self.loadInProgress = nil
                let seconds = Date().timeIntervalSince(started)
                guard onEngine else {
                    await manager.cleanup()
                    self.setAsideVersions.insert(version)
                    settings.setKeyboardState(.unavailable, detail: "not on the Neural Engine")
                    AppGroupConfig.appendLog("Parakeet", "not on the Neural Engine: Apple's engine \(Self.memory())")
                    return
                }
                let cold = seconds >= Self.compilingLoad
                succeeded = true
                self.loaded = Loaded(manager: manager, seconds: seconds, cold: cold, version: version)
                settings.setKeyboardState(.ready, detail: onCPU ? "CPU (simulator test)" : "")
                settings.keyboardReadyVersion = version
                AppGroupConfig.appendLog("Parakeet", String(format: "loaded %@ in %.1f s (%@)%@ %@", version.rawValue,
                                                            seconds, cold ? "cold" : "warm", onCPU ? " on CPU" : "",
                                                            after.description))
                // A migration's switch worked: the old model goes now (the app also checks at launch).
                if case .cleanup(let old, let keep) = ParakeetMigration.current(settings: settings), keep == version {
                    ParakeetModelStore.remove(old)
                    AppGroupConfig.appendLog("Parakeet", "removed \(old.rawValue) after switching to \(version.rawValue)")
                }
            } catch {
                guard let self else { return }
                self.loadTask = nil
                self.loadInProgress = nil
                if let stop = error as? KeyboardParakeetLoadCheck.Stop {
                    // Memory, not the model: it may be tried again, but not at once.
                    self.memoryWarnedAt = Date()
                    settings.setKeyboardState(.unavailable, detail: stop.rawValue)
                    AppGroupConfig.appendLog("Parakeet", "stopped loading: \(stop.rawValue) \(Self.memory())")
                    return
                }
                self.setAsideVersions.insert(version)
                settings.setKeyboardState(.unavailable, detail: "load failed")
                AppGroupConfig.appendLog("Parakeet", "didn't load: \(error.localizedDescription) \(Self.memory())")
            }
        }
        Task { [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(Self.loadPatience * 1_000_000_000))
            guard let self, self.loadTask != nil, self.loaded == nil, self.loadStartedAt == started else { return }
            settings.setKeyboardState(.unavailable, detail: "still loading")
            AppGroupConfig.appendLog("Parakeet", "still loading after \(Int(Self.loadPatience)) s")
        }
    }

    /// The route for a dictation of `audioSeconds`, with the reason when it's Apple's.
    func route(audioSeconds: Double) -> KeyboardFinalTextRoute {
        let memory = Self.memory()
        let language = loaded.map { ParakeetLanguageRoute.supports($0.version, choice: DictationLanguageRouter.current()) }
        return KeyboardFinalTextRoute.decide(.init(
            plan: KeyboardParakeetPlan.current(), loaded: loaded != nil, loading: loadTask != nil,
            transcribing: isTranscribing, audioSeconds: audioSeconds,
            footprint: memory.footprint, available: memory.available, languageSupported: language ?? true
        ))
    }

    /// Transcribes 16 kHz mono samples with the loaded model, or returns nil for Apple's final text (the reason is
    /// logged): see `KeyboardFinalTextRoute`, plus nothing heard or an error.
    func transcribe(_ samples: [Float], heardSeconds: Double) async -> String? {
        let audioSeconds = max(heardSeconds, Double(samples.count) / ParakeetAudioBuffer.sampleRate)
        let before = Self.memory()
        let route = route(audioSeconds: audioSeconds)
        guard route == .parakeet, let loaded else {
            if case .apple(let reason) = route, reason != .engineIsApple {
                AppGroupConfig.appendLog("Parakeet", String(format: "final text: Apple (%@), audio %.1f s %@",
                                                            reason.rawValue, audioSeconds, before.description))
            }
            return nil
        }
        isTranscribing = true
        defer {
            isTranscribing = false
            if releasesAfterTranscription {
                releasesAfterTranscription = false
                release(reason: "memory warning")
            }
        }
        let sampler = FootprintPeak()
        sampler.start()
        let started = Date()
        do {
            let manager = loaded.manager
            let layers = await manager.decoderLayerCount
            var state = TdtDecoderState.make(decoderLayers: layers)
            let result = try await manager.transcribe(samples, decoderState: &state)
            let seconds = Date().timeIntervalSince(started)
            let peak = sampler.stop()
            let text = result.text.trimmingCharacters(in: .whitespacesAndNewlines)
            AppGroupConfig.appendLog("Parakeet", String(
                format: "final text: Parakeet, limit %.0f MB, footprint before %.1f MB, peak %.1f MB, load %.1f s (%@), transcribe %.2f s, audio %.1f s, neural %.0f MB%@",
                Self.mb(before.footprint + before.available), Self.mb(before.footprint), Self.mb(peak),
                loaded.seconds, loaded.cold ? "cold" : "warm", seconds, audioSeconds, Self.mb(Self.memory().neural),
                text.isEmpty ? " (heard nothing: Apple)" : ""
            ))
            return text.isEmpty ? nil : text
        } catch {
            _ = sampler.stop()
            AppGroupConfig.appendLog("Parakeet", "final text: Apple (Parakeet failed: \(error.localizedDescription))")
            return nil
        }
    }

    /// iOS warned the keyboard about memory: the model goes, now or once its transcription ends, and no new load
    /// starts in this process for `KeyboardParakeetLoadDecision.reloadAfterWarning`.
    func handleMemoryWarning() {
        memoryWarnedAt = Date()
        loadInProgress?.warn()
        guard loaded != nil else { return }
        if isTranscribing {
            releasesAfterTranscription = true
        } else {
            release(reason: "memory warning")
        }
    }

    private func release(reason: String) {
        guard let current = loaded else { return }
        loaded = nil
        Task { await current.manager.cleanup() }
        KeyboardParakeetSettings().setKeyboardState(nil)
        AppGroupConfig.appendLog("Parakeet", "released (\(reason)) \(Self.memory())")
    }

    private func note(_ message: String) {
        guard message != lastNote else { return }
        lastNote = message
        AppGroupConfig.appendLog("Parakeet", message)
    }

    // MARK: - Loading

    /// One load, as its background thread and a memory warning on the main thread see it.
    private final class LoadInProgress: @unchecked Sendable {
        private let lock = NSLock()
        private var warned = false

        var isWarned: Bool { lock.withLock { warned } }
        func warn() { lock.withLock { warned = true } }

        /// After each part.
        @Sendable func check() throws {
            if let stop = KeyboardParakeetLoadCheck.stop(warned: isWarned, now: .now()) { throw stop }
        }
    }

    /// Whether this process may load on the CPU: only the simulator in Debug builds, with the App Group switch on
    /// (it has no Neural Engine; this exercises the path, it doesn't measure a device).
    nonisolated static var allowsCPU: Bool {
        #if DEBUG && targetEnvironment(simulator)
        return KeyboardParakeetSettings().allowsCPUForTesting
        #else
        return false
        #endif
    }

    /// The four models as Hex loads them: the preprocessor on the CPU, the rest on the CPU and Neural Engine (never the
    /// GPU, which iOS gives a keyboard only in the background role), one chunk at a time, off the main thread. `check` runs after
    /// each model and may throw to stop there.
    nonisolated static func load(onCPU: Bool, version: ParakeetModelVersion = .v2, directory: URL? = nil,
                                 check: @escaping @Sendable () throws -> Void = {}) async throws -> AsrManager {
        let directory = directory ?? ParakeetModelStore.directory(for: version)
        let models = try await Task.detached(priority: .utility) {
            try loadModels(directory: directory, neuralUnits: onCPU ? .cpuOnly : .cpuAndNeuralEngine, version: version, check: check)
        }.value
        let manager = AsrManager(config: ASRConfig(parallelChunkConcurrency: 1))
        try await manager.loadModels(models)
        return manager
    }

    nonisolated private static func loadModels(directory: URL, neuralUnits: MLComputeUnits,
                                               version: ParakeetModelVersion, check: () throws -> Void) throws -> AsrModels {
        func model(_ name: String, _ units: MLComputeUnits) throws -> MLModel {
            let configuration = AsrModels.defaultConfiguration()
            configuration.computeUnits = units
            let model = try MLModel(contentsOf: directory.appendingPathComponent(name), configuration: configuration)
            try check()
            return model
        }
        let preprocessor = try model(ModelNames.ASR.preprocessorFile, .cpuOnly)
        let encoder = try model(ModelNames.ASR.encoderFile, neuralUnits)
        let decoder = try model(ModelNames.ASR.decoderFile, neuralUnits)
        // v3's joint is FluidAudio's `JointDecisionv3` (top-K outputs; the same TDT decision otherwise).
        let joint = try model(version == .v3 ? ModelNames.ASR.jointV3File : ModelNames.ASR.jointFile, neuralUnits)
        let data = try Data(contentsOf: directory.appendingPathComponent(ModelNames.ASR.vocabularyFile))
        var vocabulary: [Int: String] = [:]
        for (key, token) in (try JSONSerialization.jsonObject(with: data) as? [String: String]) ?? [:] {
            if let id = Int(key) { vocabulary[id] = token }
        }
        return AsrModels(encoder: encoder, preprocessor: preprocessor, decoder: decoder, joint: joint,
                         configuration: AsrModels.defaultConfiguration(), vocabulary: vocabulary,
                         version: version == .v3 ? .v3 : .v2)
    }

    nonisolated static var hasNeuralEngine: Bool {
        MLModel.availableComputeDevices.contains { device in
            if case .neuralEngine = device { return true }
            return false
        }
    }

    /// Whether Core ML puts most of the encoder's work (by estimated weight) on the Neural Engine.
    nonisolated private static func plansNeuralEngine(version: ParakeetModelVersion) async -> Bool {
        let configuration = AsrModels.defaultConfiguration()
        configuration.computeUnits = .cpuAndNeuralEngine
        guard let plan = try? await MLComputePlan.load(
            contentsOf: ParakeetModelStore.directory(for: version).appendingPathComponent(ModelNames.ASR.encoderFile),
            configuration: configuration
        ), case .program(let program) = plan.modelStructure else { return false }
        var neural = 0.0
        var total = 0.0
        func walk(_ block: MLModelStructure.Program.Block) {
            for operation in block.operations {
                let weight = plan.estimatedCost(of: operation)?.weight ?? 0
                total += weight
                if case .neuralEngine = plan.deviceUsage(for: operation)?.preferred { neural += weight }
                operation.blocks.forEach(walk)
            }
        }
        program.functions.values.forEach { walk($0.block) }
        return total > 0 && neural / total >= 0.5
    }

    // MARK: - Memory

    nonisolated static func memory() -> ProcessMemory { .now() }

    nonisolated static func mb(_ bytes: Int) -> Double { ProcessMemory.mb(bytes) }
}

// MARK: - Audio for Parakeet

/// The dictation's audio as 16 kHz mono floats, Parakeet's input, kept beside the Apple recognizer's stream while the
/// dictation records. 64 KB a second, capped just past `KeyboardParakeetBudget.longestAudio` (about 5.8 MB): a longer
/// dictation goes to Apple's final text anyway, so the rest isn't kept.
@MainActor
final class ParakeetAudioBuffer {
    static let sampleRate: Double = 16_000
    static var capacitySamples: Int { Int((KeyboardParakeetBudget.longestAudio + 1) * sampleRate) }

    private(set) var samples: [Float] = []
    /// Seconds of audio heard, including any past the cap.
    private(set) var heardSeconds: Double = 0
    private var converter: AVAudioConverter?
    private let output = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: sampleRate, channels: 1,
                                       interleaved: false)!

    var isOverCapacity: Bool { heardSeconds > KeyboardParakeetBudget.longestAudio }

    func append(_ buffer: AVAudioPCMBuffer) {
        guard buffer.frameLength > 0 else { return }
        heardSeconds += Double(buffer.frameLength) / buffer.format.sampleRate
        guard samples.count < Self.capacitySamples else { return }
        if converter == nil || converter?.inputFormat != buffer.format {
            converter = AVAudioConverter(from: buffer.format, to: output)
        }
        guard let converter else { return }
        let ratio = Self.sampleRate / buffer.format.sampleRate
        let capacity = AVAudioFrameCount((Double(buffer.frameLength) * ratio).rounded(.up)) + 32
        guard let converted = AVAudioPCMBuffer(pcmFormat: output, frameCapacity: capacity) else { return }
        var consumed = false
        var error: NSError?
        let status = converter.convert(to: converted, error: &error) { _, outStatus in
            if consumed {
                outStatus.pointee = .noDataNow
                return nil
            }
            consumed = true
            outStatus.pointee = .haveData
            return buffer
        }
        guard status != .error, let channel = converted.floatChannelData?[0] else { return }
        let room = Self.capacitySamples - samples.count
        samples.append(contentsOf: UnsafeBufferPointer(start: channel, count: min(room, Int(converted.frameLength))))
    }

    /// Hands the samples over and empties the buffer.
    func take() -> [Float] {
        defer { samples = [] }
        return samples
    }
}
