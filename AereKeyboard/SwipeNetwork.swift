import Accelerate
import Foundation
import os

/// Reads a swipe with a small neural network: 32 times along the path, how likely the finger is aiming at each key.
/// `SwipeDecoder` turns that into words. Trained by this project on people's recorded swipes (`tools/train_swipe/`, which
/// also documents the file's layout); design and results: docs/research/swipe-typing.md.
///
/// - **For English's letters where English has them, for now** (`knows`): the recordings are all of QWERTY. Other layouts
///   are decoded by geometry until the network has been measured on them.
/// - **No keyboard is built in.** The path and the key centres come in the plane `SwipeDecoder` works in (one key pitch
///   across, one row down). At each step the network draws a smooth pattern over the plane around the finger, and each key's
///   score is that pattern at the key's centre. So one network serves every size, and other layouts need no other network.
/// - **No frameworks to load.** The weights are one flat file of 16-bit floats, unpacked to about 2.3 MB, multiplied with
///   Accelerate on the calling thread.
/// - **Memory.** Like `NeuralPredictor`: it loads only with `loadHeadroom` free, never while dictating, and goes at a memory
///   warning. `read` then returns nil and swipes are decoded by geometry alone, as before there was a network.
///
/// Thread-safety: everything mutable is behind `lock`; `read` holds it for the whole pass.
final class SwipeNetwork: @unchecked Sendable {
    static let points = 64
    static let steps = 32
    static let features = 10
    /// A step's classes: a...z, then "no letter here".
    static let classes = 27

    /// The bundled network; unavailable (never loads) if the file is missing.
    static let shared = SwipeNetwork(url: Bundle(for: SwipeNetwork.self).url(forResource: "Swipe", withExtension: "kbswipe"))

    static let loadHeadroom = 40 * 1_048_576
    static let keepHeadroom = 24 * 1_048_576
    /// Dictation starting with less than this free drops the weights (`NeuralPredictor.dictationHeadroom`).
    static let dictationHeadroom = 72 * 1_048_576

    enum LoadState: Equatable { case notLoaded, loaded, failed, backedOff }

    /// What the network made of one swipe.
    struct Reading {
        /// P(class | step), `steps` rows of `classes`; 0 for a letter the keyboard doesn't have.
        var probabilities: [Double]
        /// Nats for each key at the step that fits it best: a quick estimate of its share of a word's cost, not a bound.
        var keyCosts: [Float]
        /// The input, kept for the parity test.
        var features: [Float]

        /// -ln P(keys | swipe), summed over every way to spread the keys over the steps (CTC's forward pass). `keys` are
        /// 0...25 with no key twice in a row; `scratch` holds `2 * count + 1` values.
        ///
        /// Plain probabilities in `Double` need no rescaling: only words that fit nowhere run out of range, and they cost
        /// `hopeless`. So does a word as soon as it is sure to cost more than `most`: what is spread over the states never grows
        /// from step to step (from each state the next ones are different classes, whose probabilities add up to 1 at most).
        static func cost(_ p: UnsafePointer<Double>, keys: UnsafePointer<Int>, count: Int, scratch a: UnsafeMutablePointer<Double>,
                         most: Float = .infinity) -> Float {
            guard count > 0, count <= steps else { return hopeless }
            let states = 2 * count + 1, blank = classes - 1
            var s = 0
            while s < states { a[s] = 0; s += 1 }
            a[0] = p[blank]
            a[1] = p[keys[0]]
            let least = most < hopeless ? exp(-Double(most)) : 0
            var row = p
            var step = 1
            while step < steps {
                row += classes
                // Only states that can be reached by now, and from which the end can still be reached.
                let low = max(0, states - 2 - 2 * (steps - 1 - step))
                s = min(states - 1, 2 * step + 1)
                while s >= low {
                    var sum = a[s]
                    if s >= 1 { sum += a[s - 1] }
                    if s & 1 == 1 {
                        if s >= 2 { sum += a[s - 2] }
                        a[s] = sum * row[keys[s >> 1]]
                    } else {
                        a[s] = sum * row[blank]
                    }
                    s -= 1
                }
                if least > 0, step & 3 == 3 {
                    var left = 0.0
                    s = max(0, low - 2)
                    while s < states { left += a[s]; s += 1 }
                    if left < least { return hopeless }
                }
                step += 1
            }
            let total = a[states - 1] + a[states - 2]
            return total > 1e-200 ? Float(-log(total)) : hopeless
        }

        static let hopeless: Float = 460
    }

    // MARK: Weights

    /// One dense layer, `inputs` x `outputs` row by row, as offsets into `weights`.
    private struct Dense {
        var inputs: Int
        var outputs: Int
        var weight: Int
        var bias: Int
    }

    private struct Block {
        var dilation: Int
        var isLate: Bool
        var wide: Dense
        var mix: Dense
    }

    private struct Network {
        var channels: Int
        var basis: Int
        var reader: Int
        var enter: Dense
        var blocks: [Block]
        var halve: Dense
        var pattern: Dense
        var blank: Dense
        var readerIn: Dense
        var readerOut: Dense
        var weights: [Float]
    }

    private let url: URL?
    /// Held for a whole load or pass: never taken on the main thread.
    private let work = NSLock()
    /// Held for a moment, for what is below. Taken inside `work`, never the other way round.
    private let lock = NSLock()
    private var network: Network?
    private var state: LoadState = .notLoaded
    private var dictating = false
    private var milliseconds: [Double] = []

    /// `SWIPE_NETWORK=0` in the launch environment turns the network off (to compare on the same build).
    private static let isTurnedOff = ProcessInfo.processInfo.environment["SWIPE_NETWORK"] == "0"

    init(url: URL?) {
        self.url = Self.isTurnedOff ? nil : url
    }

    var loadState: LoadState { lock.withLock { state } }

    /// Swappable for tests.
    static var availableMemory: () -> Int = {
        #if os(iOS)
        return Int(os_proc_available_memory())
        #else
        return 0
        #endif
    }

    /// Loads the weights if memory allows, so that the first swipe doesn't wait for them. Any thread.
    func prewarm() {
        work.withLock {
            lock.withLock { if state == .backedOff { state = .notLoaded } }
            _ = loadedNetwork()
        }
    }

    /// Drops the weights. `backOff`: don't load again until `prewarm` (the keyboard's next appearance).
    func unload(backOff: Bool = false) {
        lock.withLock { drop(backOff ? .backedOff : .notLoaded) }
    }

    /// While dictating nothing loads: the speech models get the memory.
    func setDictating(_ isDictating: Bool) {
        lock.withLock {
            let started = isDictating && !dictating
            dictating = isDictating
            let available = Self.availableMemory()
            if started, state == .loaded, available != 0, available < Self.dictationHeadroom { drop(.notLoaded) }
        }
    }

    /// For the [Perf] line.
    func summary() -> String {
        lock.withLock {
            guard url != nil else { return "Swipe network unavailable" }
            guard !milliseconds.isEmpty else { return "Swipe network \(state)" }
            let sorted = milliseconds.sorted()
            return String(format: "Swipe network %@ n=%d p50=%.2fms p95=%.2fms", "\(state)", sorted.count,
                          sorted[sorted.count / 2], sorted[Int(Double(sorted.count - 1) * 0.95)])
        }
    }

    /// Lock held.
    private func drop(_ newState: LoadState) {
        guard state != .failed else { return }
        network = nil
        state = newState
    }

    /// The network, loaded first when it isn't and may be. `work` held, `lock` not.
    private func loadedNetwork() -> Network? {
        let available = Self.availableMemory()
        let (loaded, mayLoad) = lock.withLock { () -> (Network?, Bool) in
            if network != nil, available != 0, available < Self.keepHeadroom { drop(.backedOff) }
            return (network, !dictating && state == .notLoaded)
        }
        if let loaded { return loaded }
        guard let url, mayLoad else { return nil }
        if available != 0, available < Self.loadHeadroom {
            lock.withLock { state = .backedOff }
            AppGroupConfig.appendLog("Keyboard", String(format: "[Swipe] network not loaded: %.0f MB free (needs %.0f)",
                                                       Double(available) / 1_048_576, Double(Self.loadHeadroom) / 1_048_576))
            return nil
        }
        guard let data = try? Data(contentsOf: url, options: .alwaysMapped), let parsed = Self.parse(data) else {
            lock.withLock { state = .failed }
            NSLog("SwipeNetwork: %@ can't be read", url.lastPathComponent)
            return nil
        }
        return lock.withLock {
            // Let go of, or a dictation started, while it was loading.
            guard state == .notLoaded, !dictating else { return nil }
            network = parsed
            state = .loaded
            return parsed
        }
    }

    /// The file `tools/train_swipe/export.py` writes, or nil if anything about it is off.
    private static func parse(_ data: Data) -> Network? {
        func word(_ index: Int) -> Int {
            data.withUnsafeBytes { Int(UInt32(littleEndian: $0.loadUnaligned(fromByteOffset: 4 * index, as: UInt32.self))) }
        }
        guard data.count > 32, data.prefix(4) == Data("KBSW".utf8), word(1) == 1, word(2) == features, word(3) == points else { return nil }
        let channels = word(4), basis = word(5), reader = word(6), blockCount = word(7)
        guard (1...1024).contains(channels), (1...1024).contains(basis), (1...1024).contains(reader), (1...32).contains(blockCount),
              data.count > 32 + 8 * blockCount else { return nil }
        let dilations = (0..<blockCount).map { (word(8 + 2 * $0), word(9 + 2 * $0) == 1) }
        guard dilations.allSatisfy({ $0.0 >= 1 && $0.0 < steps }), zip(dilations, dilations.dropFirst()).allSatisfy({ !$0.1 || $1.1 }) else { return nil }

        var used = 0
        func dense(_ inputs: Int, _ outputs: Int) -> Dense {
            defer { used += (inputs + 1) * outputs }
            return Dense(inputs: inputs, outputs: outputs, weight: used, bias: used + inputs * outputs)
        }
        func block(_ d: (Int, Bool)) -> Block {
            let wide = dense(3 * channels, channels)
            return Block(dilation: d.0, isLate: d.1, wide: wide, mix: dense(channels, channels))
        }
        let enter = dense(features, channels)
        var blocks = dilations.filter { !$0.1 }.map(block)
        let halve = dense(2 * channels, channels)
        blocks += dilations.filter { $0.1 }.map(block)
        let pattern = dense(channels, basis), blank = dense(channels, 1)
        let readerIn = dense(2, reader), readerOut = dense(reader, basis)

        let header = 32 + 8 * blockCount
        guard data.count == header + 2 * used else { return nil }
        var weights = [Float](repeating: 0, count: used)
        let error = data.withUnsafeBytes { source in
            weights.withUnsafeMutableBytes { target in
                var from = vImage_Buffer(data: UnsafeMutableRawPointer(mutating: source.baseAddress! + header), height: 1,
                                         width: vImagePixelCount(used), rowBytes: 2 * used)
                var to = vImage_Buffer(data: target.baseAddress!, height: 1, width: vImagePixelCount(used), rowBytes: 4 * used)
                return vImageConvert_Planar16FtoPlanarF(&from, &to, vImage_Flags(kvImageNoFlags))
            }
        }
        guard error == kvImageNoError else { return nil }
        return Network(channels: channels, basis: basis, reader: reader, enter: enter, blocks: blocks, halve: halve, pattern: pattern,
                       blank: blank, readerIn: readerIn, readerOut: readerOut, weights: weights)
    }

    // MARK: Reading a swipe

    /// - Parameters:
    ///   - x, y: the path in pitches, no point repeated (`SwipeDecoder.decode`).
    ///   - times: seconds at each point, or nil when they mean nothing.
    ///   - keyX, keyY: the centres of a...z in the same plane, NaN for a letter without a key.
    /// Nil when the network isn't there (not bundled, too little memory, dictating) or doesn't know the layout.
    func read(x: [Float], y: [Float], times: [Double]?, keyX: [Float], keyY: [Float]) -> Reading? {
        guard url != nil, x.count >= 2, x.count == y.count, keyX.count == 26, keyY.count == 26 else { return nil }
        var minX = Float.infinity, maxX = -Float.infinity, minY = Float.infinity, maxY = -Float.infinity
        for k in 0..<26 where !keyX[k].isNaN {
            minX = min(minX, keyX[k]); maxX = max(maxX, keyX[k])
            minY = min(minY, keyY[k]); maxY = max(maxY, keyY[k])
        }
        guard minX <= maxX, Self.knows(keyX: keyX, keyY: keyY, middleX: (minX + maxX) / 2, middleY: (minY + maxY) / 2) else { return nil }
        let middleX = (minX + maxX) / 2, middleY = (minY + maxY) / 2
        guard let (points, length) = Self.resample(x: x, y: y, times: times, middleX: middleX, middleY: middleY) else { return nil }
        var centres = [Float](repeating: .nan, count: 52)
        for k in 0..<26 where !keyX[k].isNaN {
            centres[2 * k] = keyX[k] - middleX
            centres[2 * k + 1] = keyY[k] - middleY
        }
        return work.withLock {
            guard let network = loadedNetwork() else { return nil }
            let start = DispatchTime.now().uptimeNanoseconds
            let features = Self.features(points, length: length, timed: times != nil)
            let reading = Self.run(network, features: features, points: points, centres: centres)
            let took = Double(DispatchTime.now().uptimeNanoseconds - start) / 1_000_000
            lock.withLock {
                if milliseconds.count >= 256 { milliseconds.removeFirst(128) }
                milliseconds.append(took)
            }
            return reading
        }
    }

    /// Whether every letter is where QWERTY has it, give or take 0.3 of a key: English and Portuguese, not Spanish (its
    /// home row starts under q), French or German.
    private static func knows(keyX: [Float], keyY: [Float], middleX: Float, middleY: Float) -> Bool {
        for (row, (letters, offset)) in [("qwertyuiop", Float(0)), ("asdfghjkl", 0.5), ("zxcvbnm", 1.5)].enumerated() {
            for (column, letter) in letters.utf8.enumerated() {
                let k = Int(letter) - 97
                // From the middle of the box around the keys, which on QWERTY is 4.5 keys right of q and a row down.
                guard abs(keyX[k] - middleX - (offset + Float(column) - 4.5)) <= 0.3, abs(keyY[k] - middleY - Float(row - 1)) <= 0.3 else { return false }
            }
        }
        return true
    }

    /// `points` places equally spaced along the path as x, y (from the keyboard's middle) and seconds, and its length.
    private static func resample(x: [Float], y: [Float], times: [Double]?, middleX: Float, middleY: Float) -> ([Float], Float)? {
        var along = [Double](repeating: 0, count: x.count)
        for i in 1..<x.count {
            let dx = Double(x[i]) - Double(x[i - 1]), dy = Double(y[i]) - Double(y[i - 1])
            along[i] = along[i - 1] + (dx * dx + dy * dy).squareRoot()
        }
        let length = along[x.count - 1]
        guard length > 0 else { return nil }
        let start = times?.first ?? 0
        var out = [Float](repeating: 0, count: 3 * points)
        var segment = 0
        for i in 0..<points {
            let target = length * Double(i) / Double(points - 1)
            while segment < x.count - 2, along[segment + 1] <= target { segment += 1 }
            let span = along[segment + 1] - along[segment]
            let part = span > 0 ? min(1, max(0, (target - along[segment]) / span)) : 0
            out[3 * i] = Float(Double(x[segment]) + (Double(x[segment + 1]) - Double(x[segment])) * part) - middleX
            out[3 * i + 1] = Float(Double(y[segment]) + (Double(y[segment + 1]) - Double(y[segment])) * part) - middleY
            if let times { out[3 * i + 2] = Float(times[segment] - start + (times[segment + 1] - times[segment]) * part) }
        }
        return (out, Float(length))
    }

    /// `common.features` in tools/train_swipe, where each is explained: `points` rows of `features`.
    private static func features(_ p: [Float], length: Float, timed: Bool) -> [Float] {
        var out = [Float](repeating: 0, count: points * features)
        var taken = [Float](repeating: 0, count: points)
        for i in 0..<points {
            let a = max(0, i - 1), b = min(points - 1, i + 1)
            taken[i] = (p[3 * b + 2] - p[3 * a + 2]) / Float(b - a)
        }
        let middle = taken.sorted()[points / 2]
        let begin = p[2], whole = max(1e-3, p[3 * (points - 1) + 2] - begin)
        let size = log1p(length) / 3
        for i in 0..<points {
            let a = max(0, i - 1), b = min(points - 1, i + 1)
            let x = p[3 * i], y = p[3 * i + 1]
            let dx = p[3 * b] - p[3 * a], dy = p[3 * b + 1] - p[3 * a + 1]
            let step = max(1e-6, (dx * dx + dy * dy).squareRoot())
            var turn: Float = 0
            if i > 0, i < points - 1 {
                let ax = x - p[3 * a], ay = y - p[3 * a + 1], bx = p[3 * b] - x, by = p[3 * b + 1] - y
                turn = atan2(ax * by - ay * bx, ax * bx + ay * by) / .pi
            }
            let f = i * features
            out[f] = x * 0.2
            out[f + 1] = y * 0.5
            out[f + 2] = dx / step
            out[f + 3] = dy / step
            out[f + 4] = turn
            if timed {
                out[f + 5] = min(1, max(-1, log((taken[i] + 1e-3) / (middle + 1e-3)) / 3))
                out[f + 6] = (p[3 * i + 2] - begin) / whole * 2 - 1
                out[f + 9] = 1
            }
            out[f + 7] = Float(2 * i) / Float(points - 1) - 1
            out[f + 8] = size
        }
        return out
    }

    /// `x * weight + bias` for `rows` rows.
    private static func apply(_ layer: Dense, _ w: UnsafePointer<Float>, _ x: UnsafePointer<Float>, rows: Int, into out: UnsafeMutablePointer<Float>) {
        vDSP_mmul(x, 1, w + layer.weight, 1, out, 1, vDSP_Length(rows), vDSP_Length(layer.outputs), vDSP_Length(layer.inputs))
        for row in 0..<rows {
            let line = out + row * layer.outputs
            vDSP_vadd(line, 1, w + layer.bias, 1, line, 1, vDSP_Length(layer.outputs))
        }
    }

    private static func clipNegatives(_ x: UnsafeMutablePointer<Float>, _ count: Int) {
        var zero: Float = 0
        vDSP_vthres(x, 1, &zero, x, 1, vDSP_Length(count))
    }

    private static func run(_ n: Network, features input: [Float], points p: [Float], centres: [Float]) -> Reading {
        let c = n.channels
        let present = (0..<26).filter { !centres[2 * $0].isNaN }
        let pairs = steps * present.count
        // One allocation for the pass: the signal, the three taps side by side, a layer's output, and the reader's rows.
        let sizes = [points * c, points * 3 * c, points * c, points * c, steps * n.basis, steps, pairs * 2, pairs * n.reader, pairs * n.basis]
        let memory = UnsafeMutablePointer<Float>.allocate(capacity: sizes.reduce(0, +))
        defer { memory.deallocate() }
        var offset = 0
        func take(_ i: Int) -> UnsafeMutablePointer<Float> { defer { offset += sizes[i] }; return memory + offset }
        let x = take(0), taps = take(1), wide = take(2), mixed = take(3), pattern = take(4), blank = take(5)
        let offsets = take(6), read = take(7), basis = take(8)

        var probabilities = [Double](repeating: 0, count: steps * classes)
        var keyCosts = [Float](repeating: Reading.hopeless, count: 26)
        n.weights.withUnsafeBufferPointer { buffer in
            let w = buffer.baseAddress!
            func block(_ b: Block, rows: Int) {
                let bytes = c * MemoryLayout<Float>.size
                for row in 0..<rows {
                    for tap in 0..<3 {
                        let from = row + (tap - 1) * b.dilation, to = taps + (3 * row + tap) * c
                        if from >= 0, from < rows { memcpy(to, x + from * c, bytes) } else { memset(to, 0, bytes) }
                    }
                }
                apply(b.wide, w, taps, rows: rows, into: wide)
                clipNegatives(wide, rows * c)
                apply(b.mix, w, wide, rows: rows, into: mixed)
                vDSP_vadd(x, 1, mixed, 1, x, 1, vDSP_Length(rows * c))
            }
            input.withUnsafeBufferPointer { apply(n.enter, w, $0.baseAddress!, rows: points, into: x) }
            clipNegatives(x, points * c)
            for b in n.blocks where !b.isLate { block(b, rows: points) }
            // Rows 2i and 2i + 1 already lie side by side: they are one row of twice the width.
            apply(n.halve, w, x, rows: steps, into: wide)
            clipNegatives(wide, steps * c)
            memcpy(x, wide, steps * c * MemoryLayout<Float>.size)
            for b in n.blocks where b.isLate { block(b, rows: steps) }
            clipNegatives(x, steps * c)
            apply(n.pattern, w, x, rows: steps, into: pattern)
            apply(n.blank, w, x, rows: steps, into: blank)

            var pair = 0
            for step in 0..<steps {
                let fingerX = (p[6 * step] + p[6 * step + 3]) / 2, fingerY = (p[6 * step + 1] + p[6 * step + 4]) / 2
                for k in present {
                    offsets[2 * pair] = centres[2 * k] - fingerX
                    offsets[2 * pair + 1] = centres[2 * k + 1] - fingerY
                    pair += 1
                }
            }
            apply(n.readerIn, w, offsets, rows: pairs, into: read)
            var count = Int32(pairs * n.reader)
            vvtanhf(read, read, &count)
            apply(n.readerOut, w, read, rows: pairs, into: basis)

            var scores = [Float](repeating: 0, count: present.count + 1)
            for step in 0..<steps {
                for i in present.indices {
                    vDSP_dotpr(basis + (step * present.count + i) * n.basis, 1, pattern + step * n.basis, 1, &scores[i], vDSP_Length(n.basis))
                }
                scores[present.count] = blank[step]
                let top = scores.max()!
                var total = 0.0
                for i in scores.indices { total += exp(Double(scores[i] - top)) }
                for (i, k) in present.enumerated() {
                    let share = exp(Double(scores[i] - top)) / total
                    probabilities[step * classes + k] = share
                    if share > 0 { keyCosts[k] = min(keyCosts[k], Float(-log(share))) }
                }
                probabilities[step * classes + classes - 1] = exp(Double(scores[present.count] - top)) / total
            }
        }
        return Reading(probabilities: probabilities, keyCosts: keyCosts, features: input)
    }
}
