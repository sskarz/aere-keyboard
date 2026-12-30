import Accelerate
import CoreML
import Foundation
import os

/// Neural next-word model for the suggestion bar (predictions only; autocorrect never reads it).
///
/// A word-level LSTM with a recurrent projection (Gboard-style; `tools/train_nwp/`), 16,384 words, int8 weights,
/// run with Core ML on the Neural Engine where there is one. One call is one word: the model takes a word and the
/// recurrent state and returns the next word's logits and the new state.
///
/// How the keyboard uses it:
/// - **One forward pass per word boundary.** After a space (or at a sentence start) the engine asks for the
///   distribution after the current sentence's words. `request` runs one step on a background queue (the state
///   after every earlier word of the sentence is cached), log-softmaxes the logits and caches the result.
/// - **No inference per letter.** While a word is typed its left context doesn't change, so every keystroke only
///   reads the cached log-probabilities in the typed prefix's id range. Model ids are ordered like kbdict ids, so a
///   prefix is one contiguous range of both.
/// - **Memory.** Loading is gated on `os_proc_available_memory()` (like Parakeet's budget): it needs
///   `loadHeadroom` free, and the model is dropped again when headroom falls under `keepHeadroom`, on a memory
///   warning, or when the flag is turned off. Parakeet stays preloaded and wins. Nothing loads while dictating.
///
/// Thread-safety: the model, the state cache and the load run on `queue`; the published distributions are guarded
/// by `lock` and readable from any thread.
final class NeuralPredictor: @unchecked Sendable {
    static let shared = NeuralPredictor()

    static let unk: Int32 = 0, bos: Int32 = 1, eos: Int32 = 2, comma: Int32 = 3
    static let specials = 4
    /// Tokens of left context the model sees (the sentence so far, most recent last).
    static let maxContext = 24

    /// Headroom needed to load (model + its working set ≈ 12 MB on the CPU, with margin for Parakeet's
    /// transcription reserve) and the floor under which a loaded model is dropped. 0 (no limit) counts as enough.
    static let loadHeadroom = 80 * 1_048_576
    static let keepHeadroom = 40 * 1_048_576
    /// When dictation starts with less than this free, the model is dropped so Parakeet's transcription budget
    /// (24 MB + 0.5 MB per second of audio, `KeyboardParakeetBudget`) never has to fall back because of it.
    static let dictationHeadroom = 72 * 1_048_576

    /// The A/B switch: the App Group flag `diagnostics.neuralPredictor` (unset = on). Unit tests run with the
    /// n-gram only unless they opt in (`TextPredictionEngine.neuralOverride`, or `NEURAL_PREDICTOR=1` in the test
    /// environment), so their expectations don't depend on the model.
    static var isEnabled: Bool {
        if let environmentOverride { return environmentOverride }
        if isRunningTests { return false }
        return AppGroupConfig.neuralPredictorEnabled
    }

    /// `NEURAL_PREDICTOR` from the launch environment, read once. `isEnabled` is read several times per keystroke and
    /// per space on the main thread, and every `ProcessInfo.environment` read copies the whole environment into a
    /// new dictionary (37 µs with the test host's 77 variables).
    private static let environmentOverride: Bool? = ProcessInfo.processInfo.environment["NEURAL_PREDICTOR"].map { $0 == "1" }
    private static let isRunningTests = NSClassFromString("XCTestCase") != nil

    /// The next-word distribution after one left context.
    struct Distribution: @unchecked Sendable {
        let context: [Int32]
        /// ln P(model word | context), index = model id (specials included).
        let logProbs: [Float]
        /// The most likely real words (model ids), best first.
        let top: [Int32]
        /// Entropy of the distribution (nats).
        var entropy: Float = 0
        func logProb(_ modelID: Int) -> Float { logProbs[modelID] }
    }

    enum LoadState: Equatable { case notLoaded, loading, loaded, failed, backedOff }

    // MARK: Vocabulary (immutable)

    let vocabularySize: Int
    let layers: Int
    let embedding: Int
    let hidden: Int
    /// kbdict id of model word `specials + i`, ascending.
    private let kbdictIDs: [UInt16]
    private let modelURL: URL?
    let isAvailable: Bool

    // MARK: Mutable state

    private let queue = DispatchQueue(label: "com.sanskarthapa.aere.neural", qos: .userInitiated)
    private let lock = NSLock()
    private var _loadState: LoadState = .notLoaded
    private var _isDictating = false
    private var distributions: [[Int32]: Distribution] = [:]
    private var distributionOrder: [[Int32]] = []
    // Queue-only:
    private var model: MLModel?
    /// Recurrent state after each prefix of the current sentence ([] = after <s>).
    private var states: [[Int32]: (h: MLMultiArray, c: MLMultiArray)] = [:]
    private var pending: [[Int32]: [@Sendable (Distribution?) -> Void]] = [:]

    /// Timings and memory, for the [Perf] line and the benchmarks. Under `lock`: the [Perf] line is written while the keyboard
    /// hides, and the queue may be in the middle of a load that takes seconds.
    private var lastLoadMilliseconds: Double = 0
    private var lastLoadFootprintDelta: Int = 0
    private var inferenceMilliseconds: [Double] = []

    /// Compute units: the Neural Engine where there is one (its memory sits outside the jetsam footprint).
    var computeUnits: MLComputeUnits = .cpuAndNeuralEngine

    init(bundle: Bundle? = nil) {
        let bundles = [bundle, Bundle(for: NeuralPredictor.self), Bundle.main].compactMap { $0 } + Bundle.allBundles
        var vocabURL: URL?
        var modelURL: URL?
        for b in bundles {
            if let v = b.url(forResource: "nextword_vocab", withExtension: "bin"),
               let m = b.url(forResource: "NextWord", withExtension: "mlmodelc") {
                vocabURL = v
                modelURL = m
                break
            }
        }
        self.modelURL = modelURL
        guard let vocabURL, let data = try? Data(contentsOf: vocabURL), data.count >= 32,
              data.prefix(4) == Data("NWPV".utf8) else {
            vocabularySize = 0; layers = 0; embedding = 0; hidden = 0; kbdictIDs = []; isAvailable = false
            return
        }
        func u32(_ off: Int) -> Int { Int(data.withUnsafeBytes { $0.loadUnaligned(fromByteOffset: off, as: UInt32.self) }) }
        let v = u32(8), sp = u32(12)
        let count = v - sp
        guard u32(4) == 1, sp == Self.specials, data.count >= 32 + 2 * count else {
            vocabularySize = 0; layers = 0; embedding = 0; hidden = 0; kbdictIDs = []; isAvailable = false
            return
        }
        vocabularySize = v
        layers = u32(16); embedding = u32(20); hidden = u32(24)
        kbdictIDs = data.withUnsafeBytes { raw in
            (0..<count).map { raw.loadUnaligned(fromByteOffset: 32 + 2 * $0, as: UInt16.self) }
        }
        isAvailable = true
    }

    // MARK: Vocabulary mapping

    /// Model id of a kbdict word, or nil when the model doesn't know it.
    func modelID(kbdictID: Int) -> Int? {
        guard kbdictID >= 0, kbdictID <= Int(UInt16.max) else { return nil }
        let i = lowerBound(UInt16(kbdictID))
        return i < kbdictIDs.count && Int(kbdictIDs[i]) == kbdictID ? i + Self.specials : nil
    }

    func kbdictID(modelID: Int) -> Int { Int(kbdictIDs[modelID - Self.specials]) }

    /// Model ids whose kbdict ids fall in `range` (a typed prefix's id range): contiguous.
    func modelRange(kbdictRange range: Range<Int>) -> Range<Int> {
        guard !range.isEmpty else { return Self.specials..<Self.specials }
        let lo = lowerBound(UInt16(clamping: range.lowerBound))
        let hi = range.upperBound > Int(UInt16.max) ? kbdictIDs.count : lowerBound(UInt16(range.upperBound))
        return (lo + Self.specials)..<(hi + Self.specials)
    }

    private func lowerBound(_ value: UInt16) -> Int {
        var lo = 0, hi = kbdictIDs.count
        while lo < hi {
            let mid = (lo + hi) / 2
            if kbdictIDs[mid] < value { lo = mid + 1 } else { hi = mid }
        }
        return lo
    }

    // MARK: State

    var loadState: LoadState { lock.withLock { _loadState } }

    /// While dictating nothing loads or runs (the speech models get the memory and the Neural Engine).
    var isDictating: Bool {
        get { lock.withLock { _isDictating } }
        set {
            let started = lock.withLock { () -> Bool in
                let started = newValue && !_isDictating
                _isDictating = newValue
                return started
            }
            SwipeNetwork.shared.setDictating(newValue) // the swipe network makes room by the same rule
            let available = Self.availableMemory()
            if started, loadState == .loaded, available != 0, available < Self.dictationHeadroom {
                AppGroupConfig.appendLog("Keyboard", String(format: "[Neural] unloaded for dictation: %.0f MB free",
                                                           Double(available) / 1_048_576))
                unload()
            }
        }
    }

    /// For the [Perf] line, e.g. "Neural loaded load=38ms +9.6MB step n=40 p50=0.4ms p95=0.9ms".
    func summary() -> String {
        guard isAvailable else { return "Neural unavailable" }
        let (load, delta, times) = lock.withLock { (lastLoadMilliseconds, lastLoadFootprintDelta, inferenceMilliseconds) }
        var line = String(format: "Neural %@ load=%.0fms %+.1fMB", "\(loadState)", load, Double(delta) / 1_048_576)
        if !times.isEmpty {
            let sorted = times.sorted()
            func pct(_ p: Double) -> Double { sorted[min(sorted.count - 1, Int(Double(sorted.count - 1) * p + 0.5))] }
            line += String(format: " step n=%d p50=%.2fms p95=%.2fms", sorted.count, pct(0.5), pct(0.95))
        }
        return line
    }

    /// Per-boundary inference times so far (ms), for benchmarks.
    func inferenceSamples() -> [Double] { queue.sync { lock.withLock { inferenceMilliseconds } } }
    func loadMetrics() -> (milliseconds: Double, footprintDelta: Int) { queue.sync { lock.withLock { (lastLoadMilliseconds, lastLoadFootprintDelta) } } }

    /// The cached distribution for `context` (model tokens of the sentence so far), if one has been computed.
    func cachedDistribution(for context: [Int32]) -> Distribution? {
        lock.withLock { distributions[context] }
    }

    /// Whether `request` can produce a distribution soon (loaded, or loadable right now).
    var canRun: Bool {
        guard isAvailable, !isDictating else { return false }
        switch loadState {
        case .loaded, .notLoaded, .loading: return true
        case .failed, .backedOff: return false
        }
    }

    // MARK: Loading

    /// Loads the model off the main thread if memory allows (no-op when loaded, loading, or dictating).
    func prewarm() {
        guard isAvailable, !isDictating else { return }
        queue.async { [self] in _ = loadIfNeeded() }
    }

    /// Drops the model and every cached state (memory warning, flag off, low headroom).
    func unload(backOff: Bool = false) {
        queue.async { [self] in
            model = nil
            states.removeAll()
            lock.withLock {
                distributions.removeAll()
                distributionOrder.removeAll()
                _loadState = backOff ? .backedOff : .notLoaded
            }
        }
    }

    /// Forgets cached states and distributions but keeps the model (benchmarks: the no-cache worst case).
    func dropCachedStates() {
        queue.sync {
            states.removeAll()
            lock.withLock { distributions.removeAll(); distributionOrder.removeAll() }
        }
    }

    /// Lets a backed-off predictor try again (the keyboard reappeared with more memory).
    func resetBackOff() {
        lock.withLock { if _loadState == .backedOff { _loadState = .notLoaded } }
    }

    /// Swappable for tests.
    static var availableMemory: () -> Int = { Int(os_proc_available_memory()) }

    /// Queue only.
    private func loadIfNeeded() -> Bool {
        if model != nil { return true }
        guard let modelURL, !isDictating else { return false }
        let state = loadState
        guard state == .notLoaded || state == .loading else { return false }
        let available = Self.availableMemory()
        if available != 0 && available < Self.loadHeadroom {
            lock.withLock { _loadState = .backedOff }
            AppGroupConfig.appendLog("Keyboard", String(format: "[Neural] not loaded: %.0f MB free (needs %.0f)",
                                                       Double(available) / 1_048_576, Double(Self.loadHeadroom) / 1_048_576))
            return false
        }
        lock.withLock { _loadState = .loading }
        let before = KeyboardParakeet.memory().footprint
        let start = DispatchTime.now().uptimeNanoseconds
        let config = MLModelConfiguration()
        config.computeUnits = computeUnits
        do {
            model = try MLModel(contentsOf: modelURL, configuration: config)
        } catch {
            lock.withLock { _loadState = .failed }
            AppGroupConfig.appendLog("Keyboard", "[Neural] load failed: \(error.localizedDescription)")
            return false
        }
        let milliseconds = Double(DispatchTime.now().uptimeNanoseconds - start) / 1_000_000
        let delta = KeyboardParakeet.memory().footprint - before
        lock.withLock {
            lastLoadMilliseconds = milliseconds
            lastLoadFootprintDelta = delta
            _loadState = .loaded
        }
        AppGroupConfig.appendLog("Keyboard", String(format: "[Neural] loaded in %.0f ms, footprint %+.1f MB",
                                                   milliseconds, Double(delta) / 1_048_576))
        return true
    }

    // MARK: Inference

    /// Computes the distribution after `context` on the background queue and calls `completion` (on that queue)
    /// with it, or with nil when the model can't run. Concurrent requests for one context share one pass.
    func request(_ context: [Int32], completion: @escaping @Sendable (Distribution?) -> Void) {
        if let hit = cachedDistribution(for: context) {
            completion(hit)
            return
        }
        guard canRun else {
            completion(nil)
            return
        }
        queue.async { [self] in
            if var waiting = pending[context] {
                waiting.append(completion)
                pending[context] = waiting
                return
            }
            pending[context] = [completion]
            let result = compute(context)
            let callbacks = pending.removeValue(forKey: context) ?? []
            callbacks.forEach { $0(result) }
        }
    }

    /// Tests: blocks until every pass already queued has finished (their completions have been called).
    func waitUntilIdle() { queue.sync {} }

    /// Synchronous variant (tests, benchmarks): blocks until the distribution is computed.
    func computeNow(_ context: [Int32]) -> Distribution? {
        if let hit = cachedDistribution(for: context) { return hit }
        guard canRun else { return nil }
        return queue.sync { compute(context) }
    }

    /// Queue only.
    private func compute(_ context: [Int32]) -> Distribution? {
        if let hit = cachedDistribution(for: context) { return hit }
        guard loadIfNeeded(), let model else { return nil }
        let available = Self.availableMemory()
        if available != 0 && available < Self.keepHeadroom {
            self.model = nil
            states.removeAll()
            lock.withLock { distributions.removeAll(); distributionOrder.removeAll(); _loadState = .backedOff }
            AppGroupConfig.appendLog("Keyboard", String(format: "[Neural] unloaded: %.0f MB free", Double(available) / 1_048_576))
            return nil
        }
        let start = DispatchTime.now().uptimeNanoseconds
        // The cache follows one sentence: keep only states of prefixes of this context.
        if states.count > 0 { states = states.filter { context.starts(with: $0.key) } }
        // Resume from the longest cached prefix shorter than the context (normally all but the word just typed),
        // so a boundary costs one step. `consumed == nil`: <s> not fed yet.
        var state: (h: MLMultiArray, c: MLMultiArray)
        var consumed: [Int32]?
        if let k = stride(from: context.count - 1, through: 0, by: -1).first(where: { states[Array(context.prefix($0))] != nil }),
           let cached = states[Array(context.prefix(k))] {
            state = cached
            consumed = Array(context.prefix(k))
        } else {
            guard let zero = zeroState() else { return nil }
            state = zero
        }
        var logits: MLMultiArray?
        if consumed == nil {
            guard let out = step(model, token: Self.bos, state: state) else { return nil }
            state = (out.h, out.c)
            consumed = []
            states[[]] = state
            logits = out.logits
        }
        while var done = consumed, done.count < context.count {
            let token = context[done.count]
            guard let out = step(model, token: token, state: state) else { return nil }
            state = (out.h, out.c)
            done.append(token)
            consumed = done
            states[done] = state
            logits = out.logits
        }
        guard let logits else { return nil }
        let dist = makeDistribution(context: context, logits: logits)
        let ms = Double(DispatchTime.now().uptimeNanoseconds - start) / 1_000_000
        lock.withLock {
            distributions[context] = dist
            distributionOrder.append(context)
            if distributionOrder.count > 16 {
                distributions.removeValue(forKey: distributionOrder.removeFirst())
            }
            if inferenceMilliseconds.count >= 256 { inferenceMilliseconds.removeFirst(128) }
            inferenceMilliseconds.append(ms)
        }
        return dist
    }

    private func zeroState() -> (h: MLMultiArray, c: MLMultiArray)? {
        guard let h = try? MLMultiArray(shape: [NSNumber(value: layers), 1, NSNumber(value: embedding)], dataType: .float32),
              let c = try? MLMultiArray(shape: [NSNumber(value: layers), 1, NSNumber(value: hidden)], dataType: .float32) else { return nil }
        memset(h.dataPointer, 0, layers * embedding * 4)
        memset(c.dataPointer, 0, layers * hidden * 4)
        return (h, c)
    }

    private func step(_ model: MLModel, token: Int32, state: (h: MLMultiArray, c: MLMultiArray))
        -> (logits: MLMultiArray, h: MLMultiArray, c: MLMultiArray)? {
        guard let tokenArray = try? MLMultiArray(shape: [1], dataType: .int32) else { return nil }
        tokenArray[0] = NSNumber(value: token)
        guard let input = try? MLDictionaryFeatureProvider(dictionary: [
            "token": MLFeatureValue(multiArray: tokenArray),
            "h": MLFeatureValue(multiArray: state.h),
            "c": MLFeatureValue(multiArray: state.c),
        ]), let out = try? model.prediction(from: input),
              let logits = out.featureValue(for: "logits")?.multiArrayValue,
              let h = out.featureValue(for: "h_out")?.multiArrayValue,
              let c = out.featureValue(for: "c_out")?.multiArrayValue else { return nil }
        return (logits, h, c)
    }

    private func makeDistribution(context: [Int32], logits: MLMultiArray) -> Distribution {
        let v = vocabularySize
        var values = [Float](repeating: 0, count: v)
        var entropy: Float = 0
        values.withUnsafeMutableBufferPointer { out in
            let dst = out.baseAddress!
            switch logits.dataType {
            case .float32:
                memcpy(dst, logits.dataPointer, v * MemoryLayout<Float>.size)
            case .float16:
                var src = vImage_Buffer(data: logits.dataPointer, height: 1, width: vImagePixelCount(v), rowBytes: v * 2)
                var dstBuf = vImage_Buffer(data: dst, height: 1, width: vImagePixelCount(v), rowBytes: v * 4)
                vImageConvert_Planar16FtoPlanarF(&src, &dstBuf, 0)
            default:
                for i in 0..<v { dst[i] = logits[i].floatValue }
            }
            // log-softmax with Accelerate (no per-element Swift loop, so Debug builds stay fast too).
            var maxV: Float = 0
            vDSP_maxv(dst, 1, &maxV, vDSP_Length(v))
            var negMax = -maxV
            var scratch = [Float](repeating: 0, count: v)
            scratch.withUnsafeMutableBufferPointer { tmp in
                vDSP_vsadd(dst, 1, &negMax, tmp.baseAddress!, 1, vDSP_Length(v))
                var n = Int32(v)
                vvexpf(tmp.baseAddress!, tmp.baseAddress!, &n)
                var sum: Float = 0
                vDSP_sve(tmp.baseAddress!, 1, &sum, vDSP_Length(v))
                var shift = -(maxV + logf(sum))
                vDSP_vsadd(dst, 1, &shift, dst, 1, vDSP_Length(v))
                // H = −Σ p·ln p, with p = exp(lp) = tmp / sum.
                var dot: Float = 0
                vDSP_dotpr(tmp.baseAddress!, 1, dst, 1, &dot, vDSP_Length(v))
                entropy = -dot / sum
            }
        }
        // Top real words (no specials), best first: a threshold pass, then a sort of the survivors.
        let k = 48
        var top: [Int32] = []
        values.withUnsafeBufferPointer { lp in
            var threshold: Float = -8
            var picked: [Int32] = []
            while true {
                picked.removeAll(keepingCapacity: true)
                for i in Self.specials..<v where lp[i] >= threshold { picked.append(Int32(i)) }
                if picked.count >= k || threshold < -30 { break }
                threshold -= 4
            }
            picked.sort { lp[Int($0)] > lp[Int($1)] }
            top = Array(picked.prefix(k))
        }
        return Distribution(context: context, logProbs: values, top: top, entropy: entropy)
    }
}

private extension NSLock {
    func withLock<T>(_ body: () -> T) -> T {
        lock(); defer { unlock() }
        return body()
    }
}
