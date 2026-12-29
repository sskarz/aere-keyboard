import Foundation

/// Read-only English language model backed by one memory-mapped binary (`en_US.kbdict`, built by
/// `tools/build_language_model.py`). The file is mapped with `NSData(.alwaysMapped)`, so its pages are clean,
/// file-backed memory that does not count against the extension's dirty-memory (jetsam) limit, and nothing is
/// decoded into Swift collections at load time.
///
/// Contents: a 60k-word vocabulary (AOSP en_US word list filtered against SCOWL, plus a small chat supplement)
/// with quantised context-free word frequencies, a byte trie with per-subtree best frequencies, an entropy-pruned
/// interpolated modified Kneser-Ney 4-gram model of conversational English in backoff form (stored ln P per kept
/// n-gram, ln backoff weights per context, `<s>` as a real sentence-start context; see
/// tools/LANGUAGE_DATA_SOURCES.md), and a (first letter, last letter) index sorted by length for a swipe decoder.
///
/// Conventions:
/// - Words are looked up by their lowercase key (`[a-z']`, `’` is folded to `'`). `displayForm` restores case
///   ("I", "iPhone", "Monday").
/// - Log-probabilities are natural logs (`ln P`), quantised to 1/`logScale` nats.
/// - Word ids are dense `0..<vocabularySize` and sorted by key bytes, so every prefix is one contiguous id range.
/// - `nil` as a context word means "start of sentence".
///
/// Other languages (`es_ES`, `fr_FR`, `de_DE`, `pt_BR`.kbdict, built by `tools/build_language_model_intl.py`) use the
/// same file layout with UTF-8 keys: lowercase NFC with diacritics ("está", "straße"), internal hyphens
/// ("peut-être") and French elided clitics ending in an apostrophe ("l'", "qu'"). Such a file sets bit 0 of the
/// header's key-flags word (`keysAreUnicode`); en_US.kbdict leaves it 0 and behaves exactly as before. Look words up
/// with the instance `lookupKey(for:)` (the static `key(for:)` is ASCII-only); the trie is over UTF-8 bytes, and the
/// swipe index buckets by the folded first/last letter (é → e, ß → s). See docs/research/language-data.md.
///
/// Thread-safety: immutable after init; every method is safe to call from any thread concurrently.
final class LanguageModel: @unchecked Sendable {
    typealias WordID = Int

    /// A trie node handle (index into the node table). The root is `LanguageModel.root`.
    struct Node: Hashable, Sendable {
        let index: Int32
    }

    struct Completion: Equatable, Sendable {
        let id: WordID
        let word: String          // lowercase key
        let logProbability: Float // unigram ln P
    }

    /// The bundled model, or `nil` if the resource is missing or corrupt.
    static let shared: LanguageModel? = {
        let bundles = [Bundle(for: LanguageModel.self), Bundle.main] + Bundle.allBundles
        for bundle in bundles {
            guard let url = bundle.url(forResource: "en_US", withExtension: "kbdict") else { continue }
            if let model = LanguageModel(url: url) {
                return model
            }
            NSLog("LanguageModel: failed to load %@", url.path)
        }
        NSLog("LanguageModel: en_US.kbdict not found in %@", bundles.map(\.bundlePath).joined(separator: ", "))
        return nil
    }()

    /// The bundled model for a resource name ("en_US", "es_ES", …), loaded afresh (not cached), or `nil`.
    static func bundled(resourceName name: String) -> LanguageModel? {
        let bundles = [Bundle(for: LanguageModel.self), Bundle.main] + Bundle.allBundles
        for bundle in bundles {
            guard let url = bundle.url(forResource: name, withExtension: "kbdict") else { continue }
            if let model = LanguageModel(url: url) { return model }
            NSLog("LanguageModel: failed to load %@", url.path)
        }
        return nil
    }

    /// The kbdict resource name of a typing language, or `nil` when none ships for it.
    static func resourceName(for language: KeyboardLanguage) -> String? {
        switch language {
        case .english: return "en_US"
        case .spanish: return "es_ES"
        case .french: return "fr_FR"
        case .german: return "de_DE"
        case .portuguese: return "pt_BR"
        case .telugu: return "te_Latn"
        default: return nil
        }
    }

    let vocabularySize: Int
    /// Keys are UTF-8 (diacritics, hyphens, trailing apostrophes) rather than ASCII `[a-z']` (header key flags bit 0).
    let keysAreUnicode: Bool
    /// Quantisation scale: stored byte q means ln P = -q / logScale.
    let logScale: Float
    /// A flat ln weight (ln 0.4) for callers that still do their own backoff over `bigramLogProb` /
    /// `trigramLogProb`. The model's own queries (`logProb(_:rows:)`) use the stored backoff weights.
    let backoffLogWeight: Float
    /// Size of the mapped file in bytes.
    let byteCount: Int

    static let root = Node(index: 0)

    private let storage: NSData
    private let base: UnsafeRawPointer
    private let sentenceStartRow: Int
    private let trieNodeCount: Int
    private let trigramContextCount: Int
    private let fourgramContextCount: Int
    private let bowScale: Float

    private let keyOffsets: UnsafePointer<UInt32>
    private let keyBlob: UnsafePointer<UInt8>
    private let unigramQ: UnsafePointer<UInt8>
    private let wordFlags: UnsafePointer<UInt8>
    private let displayIds: UnsafePointer<UInt16>
    private let displayCount: Int
    private let displayOffsets: UnsafePointer<UInt32>
    private let displayBlob: UnsafePointer<UInt8>
    private let trie: UnsafePointer<UInt32>
    private let bigramRowOffsets: UnsafePointer<UInt32>
    private let bigramIds: UnsafePointer<UInt16>
    private let bigramQ: UnsafePointer<UInt8>
    private let topNextOffsets: UnsafePointer<UInt32>
    private let topNextIds: UnsafePointer<UInt16>
    private let trigramContexts: UnsafePointer<UInt32>
    private let trigramRowOffsets: UnsafePointer<UInt32>
    private let trigramIds: UnsafePointer<UInt16>
    private let trigramQ: UnsafePointer<UInt8>
    private let swipeBucketOffsets: UnsafePointer<UInt32>
    private let swipeIds: UnsafePointer<UInt16>
    private let swipeLengths: UnsafePointer<UInt8>
    private let backoffUnigramQ: UnsafePointer<UInt8>
    private let bigramContextBow: UnsafePointer<Int8>
    private let trigramContextBow: UnsafePointer<Int8>
    private let fourgramContexts: UnsafePointer<UInt32>
    private let fourgramRowOffsets: UnsafePointer<UInt32>
    private let fourgramIds: UnsafePointer<UInt16>
    private let fourgramQ: UnsafePointer<UInt8>
    private let fourgramContextBow: UnsafePointer<Int8>

    private static let flagOffensive: UInt8 = 1
    private static let flagCased: UInt8 = 2
    private static let keyFlagUnicode: UInt32 = 1
    private static let headerSize = 48
    private static let sectionCount = 28

    init?(url: URL) {
        // Mapped (clean, file-backed pages); fall back to a plain read if the host sandbox refuses the mapping.
        guard let data = (try? NSData(contentsOf: url, options: .alwaysMapped)) ?? (try? NSData(contentsOf: url)) else {
            return nil
        }
        let length = data.length
        guard length > Self.headerSize + 8 * Self.sectionCount else { return nil }
        let base = data.bytes
        guard base.load(as: UInt32.self) == 0x4D4C_424B,             // "KBLM" little-endian
              base.load(fromByteOffset: 4, as: UInt32.self) == 2,
              base.load(fromByteOffset: 12, as: UInt32.self) == UInt32(Self.sectionCount) else { return nil }
        let vocab = Int(base.load(fromByteOffset: 8, as: UInt32.self))
        guard vocab > 0, vocab < 0xFFFF else { return nil }

        var sections: [(offset: Int, length: Int)] = []
        for i in 0..<Self.sectionCount {
            let off = Int(base.load(fromByteOffset: Self.headerSize + 8 * i, as: UInt32.self))
            let len = Int(base.load(fromByteOffset: Self.headerSize + 8 * i + 4, as: UInt32.self))
            guard off % 8 == 0, off + len <= length else { return nil }
            sections.append((off, len))
        }
        func ptr<T>(_ i: Int, _: T.Type) -> UnsafePointer<T> {
            base.advanced(by: sections[i].offset).assumingMemoryBound(to: T.self)
        }
        // Cheap structural checks so a truncated/corrupt file can never cause out-of-bounds reads.
        guard sections[0].length == 4 * (vocab + 1), sections[2].length == vocab, sections[3].length == vocab,
              sections[8].length == 4 * (vocab + 2), sections[11].length == 4 * (vocab + 2),
              sections[17].length == 4 * (26 * 26 + 1), sections[7].length % 8 == 0,
              sections[20].length == vocab, sections[21].length == vocab + 1,
              sections[14].length == 4 * (sections[13].length / 4 + 1), sections[22].length == sections[13].length / 4,
              sections[24].length == 4 * (sections[23].length / 4 + 1), sections[27].length == sections[23].length / 4,
              sections[9].length == 2 * sections[10].length, sections[15].length == 2 * sections[16].length,
              sections[25].length == 2 * sections[26].length else { return nil }

        self.storage = data
        self.base = base
        self.byteCount = length
        self.vocabularySize = vocab
        self.logScale = base.load(fromByteOffset: 16, as: Float.self)
        self.backoffLogWeight = base.load(fromByteOffset: 20, as: Float.self)
        self.sentenceStartRow = Int(base.load(fromByteOffset: 24, as: UInt32.self))
        self.trieNodeCount = sections[7].length / 8
        self.trigramContextCount = sections[13].length / 4
        self.fourgramContextCount = sections[23].length / 4
        self.bowScale = base.load(fromByteOffset: 40, as: Float.self)
        self.keysAreUnicode = base.load(fromByteOffset: 44, as: UInt32.self) & Self.keyFlagUnicode != 0
        self.keyOffsets = ptr(0, UInt32.self)
        self.keyBlob = ptr(1, UInt8.self)
        self.unigramQ = ptr(2, UInt8.self)
        self.wordFlags = ptr(3, UInt8.self)
        self.displayIds = ptr(4, UInt16.self)
        self.displayCount = sections[4].length / 2
        self.displayOffsets = ptr(5, UInt32.self)
        self.displayBlob = ptr(6, UInt8.self)
        self.trie = ptr(7, UInt32.self)
        self.bigramRowOffsets = ptr(8, UInt32.self)
        self.bigramIds = ptr(9, UInt16.self)
        self.bigramQ = ptr(10, UInt8.self)
        self.topNextOffsets = ptr(11, UInt32.self)
        self.topNextIds = ptr(12, UInt16.self)
        self.trigramContexts = ptr(13, UInt32.self)
        self.trigramRowOffsets = ptr(14, UInt32.self)
        self.trigramIds = ptr(15, UInt16.self)
        self.trigramQ = ptr(16, UInt8.self)
        self.swipeBucketOffsets = ptr(17, UInt32.self)
        self.swipeIds = ptr(18, UInt16.self)
        self.swipeLengths = ptr(19, UInt8.self)
        self.backoffUnigramQ = ptr(20, UInt8.self)
        self.bigramContextBow = ptr(21, Int8.self)
        self.trigramContextBow = ptr(22, Int8.self)
        self.fourgramContexts = ptr(23, UInt32.self)
        self.fourgramRowOffsets = ptr(24, UInt32.self)
        self.fourgramIds = ptr(25, UInt16.self)
        self.fourgramQ = ptr(26, UInt8.self)
        self.fourgramContextBow = ptr(27, Int8.self)
        guard sentenceStartRow == vocab, logScale > 0, bowScale > 0,
              Int(trigramRowOffsets[trigramContextCount]) * 2 == sections[15].length,
              Int(fourgramRowOffsets[fourgramContextCount]) * 2 == sections[25].length,
              trigramContextCount == 0 || Int(trigramContexts[trigramContextCount - 1]) < sections[10].length,
              fourgramContextCount == 0 || Int(fourgramContexts[fourgramContextCount - 1]) < sections[16].length,
              Int(keyOffsets[vocab]) == sections[1].length,
              Int(bigramRowOffsets[vocab + 1]) * 2 == sections[9].length,
              Int(topNextOffsets[vocab + 1]) * 2 == sections[12].length,
              Int(swipeBucketOffsets[26 * 26]) * 2 == sections[18].length else { return nil }
    }

    // MARK: - Words

    /// Lowercase lookup key for `word` (folds case and `’`), or `nil` if it contains characters outside `[a-z']`.
    static func key(for word: String) -> [UInt8]? {
        var out: [UInt8] = []
        out.reserveCapacity(word.utf8.count)
        for scalar in word.unicodeScalars {
            switch scalar.value {
            case 0x61...0x7A: out.append(UInt8(scalar.value))
            case 0x41...0x5A: out.append(UInt8(scalar.value + 32))
            case 0x27, 0x2019: out.append(0x27)
            default: return nil
            }
        }
        return out.isEmpty ? nil : out
    }

    /// Lookup key of `word` for this model: `key(for:)` for an ASCII model (English); for a Unicode model, the word
    /// lowercased and NFC-normalised with `’` folded to `'`, or `nil` if it has characters a key can't contain
    /// (anything but letters, `'` and `-`).
    func lookupKey(for word: String) -> [UInt8]? {
        guard keysAreUnicode else { return Self.key(for: word) }
        let lower = word.replacingOccurrences(of: "\u{2019}", with: "'").lowercased().precomposedStringWithCanonicalMapping
        for scalar in lower.unicodeScalars {
            guard scalar == "'" || scalar == "-" || scalar.properties.isAlphabetic else { return nil }
        }
        let bytes = Array(lower.utf8)
        return bytes.isEmpty ? nil : bytes
    }

    func wordID(_ word: String) -> WordID? {
        guard let key = lookupKey(for: word) else { return nil }
        return wordID(key: key)
    }

    func wordID(key: [UInt8]) -> WordID? {
        let idx = lowerBound(key)
        guard idx < vocabularySize, compareKey(idx, key) == 0 else { return nil }
        return idx
    }

    func contains(_ word: String) -> Bool { wordID(word) != nil }

    /// Unigram ln P(word), or `nil` when the word is not in the vocabulary.
    func logFrequency(_ word: String) -> Float? {
        wordID(word).map { logFrequency(id: $0) }
    }

    func logFrequency(id: WordID) -> Float { -Float(unigramQ[id]) / logScale }

    /// Lowercase key of `id`.
    func key(of id: WordID) -> String {
        let start = Int(keyOffsets[id]), end = Int(keyOffsets[id + 1])
        return String(decoding: UnsafeBufferPointer(start: keyBlob + start, count: end - start), as: UTF8.self)
    }

    /// Lowercase key bytes of `id` without allocating a String (hot loops: swipe decoding).
    @inline(__always)
    func withKeyBytes<R>(of id: WordID, _ body: (UnsafeBufferPointer<UInt8>) -> R) -> R {
        let start = Int(keyOffsets[id]), end = Int(keyOffsets[id + 1])
        return body(UnsafeBufferPointer(start: keyBlob + start, count: end - start))
    }

    /// Preferred written form ("I", "iPhone", "Monday", "don't").
    func displayForm(of id: WordID) -> String {
        guard wordFlags[id] & Self.flagCased != 0 else { return key(of: id) }
        var lo = 0, hi = displayCount
        while lo < hi {
            let mid = (lo + hi) / 2
            if Int(displayIds[mid]) < id { lo = mid + 1 } else { hi = mid }
        }
        guard lo < displayCount, Int(displayIds[lo]) == id else { return key(of: id) }
        let start = Int(displayOffsets[lo]), end = Int(displayOffsets[lo + 1])
        return String(decoding: UnsafeBufferPointer(start: displayBlob + start, count: end - start), as: UTF8.self)
    }

    /// Flagged possibly-offensive: never offered as a suggestion or autocorrect target, but still "known" so a
    /// typed occurrence is never corrected away.
    func isOffensive(id: WordID) -> Bool { wordFlags[id] & Self.flagOffensive != 0 }

    /// True when the preferred written form has capitals (names, brands, "I").
    func hasCasedDisplayForm(id: WordID) -> Bool { wordFlags[id] & Self.flagCased != 0 }

    /// Contiguous id range of every word starting with `prefix` (lowercase key bytes).
    func idRange(prefix: [UInt8]) -> Range<WordID> {
        let lo = lowerBound(prefix)
        var upper = prefix
        upper.append(0xFF)
        let hi = lowerBound(upper)
        return lo..<max(lo, hi)
    }

    // MARK: - Completions (best-first over the trie)

    /// Most frequent non-offensive words starting with `prefix` (the prefix itself included when it is a word),
    /// best first. Visits only the nodes needed, thanks to per-subtree best frequencies.
    func completions(prefix: String, limit: Int) -> [Completion] {
        guard limit > 0, let prefixKey = lookupKey(for: prefix), let start = node(forPrefix: prefixKey) else { return [] }
        // Min-heap of (q, isWord, payload): words pop in frequency order; a node's bound is its subtree best.
        var heap: [(q: Int, word: Int32, node: Int32)] = [(nodeBestQ(start), -1, start.index)]
        var out: [Completion] = []
        func push(_ e: (q: Int, word: Int32, node: Int32)) {
            heap.append(e)
            var i = heap.count - 1
            while i > 0 {
                let p = (i - 1) / 2
                if heap[p].q <= heap[i].q { break }
                heap.swapAt(p, i)
                i = p
            }
        }
        func pop() -> (q: Int, word: Int32, node: Int32) {
            let top = heap[0]
            let last = heap.removeLast()
            if !heap.isEmpty {
                heap[0] = last
                var i = 0
                while true {
                    let l = 2 * i + 1, r = l + 1
                    var m = i
                    if l < heap.count, heap[l].q < heap[m].q { m = l }
                    if r < heap.count, heap[r].q < heap[m].q { m = r }
                    if m == i { break }
                    heap.swapAt(i, m)
                    i = m
                }
            }
            return top
        }
        while !heap.isEmpty, out.count < limit {
            let e = pop()
            if e.word >= 0 {
                let id = Int(e.word)
                out.append(Completion(id: id, word: key(of: id), logProbability: logFrequency(id: id)))
                continue
            }
            let n = Node(index: e.node)
            if e.q >= 255 { continue }
            if let id = wordID(at: n), !isOffensive(id: id) {
                push((Int(unigramQ[id]), Int32(id), -1))
            }
            forEachChild(of: n) { child, _ in
                let q = nodeBestQ(child)
                if q < 255 { push((q, -1, child.index)) }
            }
        }
        return out
    }

    // MARK: - N-gram model (interpolated modified Kneser-Ney 4-gram, backoff form)

    /// Up to three context tokens, oldest first (`h3 h2 h1`); -1 = absent. A token is a word id or
    /// `sentenceStartID` (<s>), which can only be the oldest token present. `h1 == -1` means "no context": scores
    /// are then the context-free word frequency.
    struct NGramContext: Hashable, Sendable {
        var h3: Int32 = -1
        var h2: Int32 = -1
        var h1: Int32 = -1

        static let none = NGramContext()

        /// The context after `id` is appended (the oldest token falls off).
        func appending(_ id: WordID) -> NGramContext {
            NGramContext(h3: h1 >= 0 ? h2 : -1, h2: h1, h1: Int32(id))
        }
    }

    /// The <s> token's id (one past the last word id).
    var sentenceStartID: WordID { sentenceStartRow }

    /// Context from resolved word ids, oldest first. `startsSentence`: the token before the oldest given word (or
    /// before the predicted word when none is given) is a sentence start.
    func ngramContext(prev3: WordID? = nil, prev2: WordID?, prev1: WordID?, startsSentence: Bool) -> NGramContext {
        let s = Int32(sentenceStartRow)
        guard let p1 = prev1 else { return startsSentence ? NGramContext(h1: s) : .none }
        guard let p2 = prev2 else { return NGramContext(h2: startsSentence ? s : -1, h1: Int32(p1)) }
        guard let p3 = prev3 else { return NGramContext(h3: startsSentence ? s : -1, h2: Int32(p2), h1: Int32(p1)) }
        return NGramContext(h3: Int32(p3), h2: Int32(p2), h1: Int32(p1))
    }

    /// The stored rows of a context, found once and reused for every word scored in it.
    struct Rows: Sendable {
        /// One-word context row (word id or <s>), -1 when there is no context.
        let h1: Int
        /// Trigram-table row of `h2 h1`, -1 if not stored.
        let r3: Int
        /// 4-gram-table row of `h3 h2 h1`, -1 if not stored.
        let r4: Int
        /// ln backoff weights of those contexts (0 when not stored).
        let bow1: Float
        let bow3: Float
        let bow4: Float

        static let none = Rows(h1: -1, r3: -1, r4: -1, bow1: 0, bow3: 0, bow4: 0)
    }

    func rows(for c: NGramContext) -> Rows {
        guard c.h1 >= 0 else { return .none }
        let h1 = Int(c.h1)
        var r3 = -1, r4 = -1
        if c.h2 >= 0, let r = trigramRow(h2: Int(c.h2), h1: h1) { r3 = r }
        if c.h3 >= 0, let t = trigramRow(h2: Int(c.h3), h1: Int(c.h2)) {
            let lo = Int(trigramRowOffsets[t]), hi = Int(trigramRowOffsets[t + 1])
            if let e = Self.search(trigramIds, lo, hi, UInt16(h1)), let r = Self.search32(fourgramContexts, 0, fourgramContextCount, UInt32(e)) {
                r4 = r
            }
        }
        return Rows(h1: h1, r3: r3, r4: r4, bow1: Float(bigramContextBow[h1]) / bowScale,
                    bow3: r3 >= 0 ? Float(trigramContextBow[r3]) / bowScale : 0,
                    bow4: r4 >= 0 ? Float(fourgramContextBow[r4]) / bowScale : 0)
    }

    /// ln P(word | context) under the backoff model; the context-free frequency when there is no context.
    func logProb(_ w: WordID, rows r: Rows) -> Float {
        guard r.h1 >= 0 else { return logFrequency(id: w) }
        let key = UInt16(w)
        var bow: Float = 0
        if r.r4 >= 0 {
            let lo = Int(fourgramRowOffsets[r.r4]), hi = Int(fourgramRowOffsets[r.r4 + 1])
            if let j = Self.search(fourgramIds, lo, hi, key) { return -Float(fourgramQ[j]) / logScale }
            bow += r.bow4
        }
        if r.r3 >= 0 {
            let lo = Int(trigramRowOffsets[r.r3]), hi = Int(trigramRowOffsets[r.r3 + 1])
            if let j = Self.search(trigramIds, lo, hi, key) { return bow - Float(trigramQ[j]) / logScale }
            bow += r.bow3
        }
        let lo = Int(bigramRowOffsets[r.h1]), hi = Int(bigramRowOffsets[r.h1 + 1])
        if let j = Self.search(bigramIds, lo, hi, key) { return bow - Float(bigramQ[j]) / logScale }
        return bow + r.bow1 - Float(backoffUnigramQ[w]) / logScale
    }

    func logProb(_ w: WordID, context: NGramContext) -> Float { logProb(w, rows: rows(for: context)) }

    /// Candidate successors of a context: the most likely stored words of each of its rows whose ids fall in `range`
    /// (all words when `nil`), at most `perRow` per row, plus the one-word context's precomputed top list when
    /// `range` is `nil`. Unscored and possibly repeated; score them with `logProb(_:rows:)`.
    func successorCandidates(rows r: Rows, in range: Range<WordID>? = nil, perRow: Int) -> [WordID] {
        guard r.h1 >= 0, perRow > 0 else { return [] }
        var out: [WordID] = []
        func scan(_ ids: UnsafePointer<UInt16>, _ qs: UnsafePointer<UInt8>, _ lo: Int, _ hi: Int) {
            var a = lo, b = hi
            if let range {
                a = Self.lowerBound(ids, lo, hi, UInt16(clamping: range.lowerBound))
                b = Self.lowerBound(ids, a, hi, UInt16(clamping: range.upperBound))
                if range.upperBound > 0xFFFF { b = hi }
            }
            guard a < b else { return }
            if b - a <= perRow {
                for i in a..<b { out.append(Int(ids[i])) }
                return
            }
            // Small best-first selection by stored q (lower is likelier), packed as q << 16 | id.
            var best: [UInt32] = []
            best.reserveCapacity(perRow + 1)
            for i in a..<b {
                let e = UInt32(qs[i]) << 16 | UInt32(ids[i])
                if best.count == perRow, e >= best[perRow - 1] { continue }
                var k = best.count
                best.append(e)
                while k > 0, best[k - 1] > e { best[k] = best[k - 1]; k -= 1 }
                best[k] = e
                if best.count > perRow { best.removeLast() }
            }
            for e in best { out.append(Int(e & 0xFFFF)) }
        }
        if r.r4 >= 0 { scan(fourgramIds, fourgramQ, Int(fourgramRowOffsets[r.r4]), Int(fourgramRowOffsets[r.r4 + 1])) }
        if r.r3 >= 0 { scan(trigramIds, trigramQ, Int(trigramRowOffsets[r.r3]), Int(trigramRowOffsets[r.r3 + 1])) }
        if range == nil {
            let lo = Int(topNextOffsets[r.h1]), hi = Int(topNextOffsets[r.h1 + 1])
            for i in lo..<hi { out.append(Int(topNextIds[i])) }
        } else {
            scan(bigramIds, bigramQ, Int(bigramRowOffsets[r.h1]), Int(bigramRowOffsets[r.h1 + 1]))
        }
        return out
    }

    /// Most likely non-offensive next words in `context`, best first (empty without a context).
    func nextWordIDs(context: NGramContext, limit: Int) -> [WordID] {
        let r = rows(for: context)
        guard r.h1 >= 0, limit > 0 else { return [] }
        var ids: [WordID] = []
        var lps: [Float] = []
        for id in successorCandidates(rows: r, perRow: limit + 4) where !isOffensive(id: id) && !ids.contains(id) {
            ids.append(id)
            lps.append(logProb(id, rows: r))
        }
        let order = ids.indices.sorted { lps[$0] > lps[$1] || (lps[$0] == lps[$1] && ids[$0] < ids[$1]) }
        return order.prefix(limit).map { ids[$0] }
    }

    // MARK: - Compatibility queries (single stored entries)

    /// Stored ln P(word | prev) (prev `nil` = sentence start), or `nil` if that bigram was pruned / unseen.
    func bigramLogProb(prev: String?, word: String) -> Float? {
        guard let w = wordID(word) else { return nil }
        if let prev {
            guard let p = wordID(prev) else { return nil }
            return bigramLogProb(prevID: p, wordID: w)
        }
        return bigramLogProb(prevID: nil, wordID: w)
    }

    func bigramLogProb(prevID: WordID?, wordID w: WordID) -> Float? {
        let row = prevID ?? sentenceStartRow
        let lo = Int(bigramRowOffsets[row]), hi = Int(bigramRowOffsets[row + 1])
        guard let j = Self.search(bigramIds, lo, hi, UInt16(w)) else { return nil }
        return -Float(bigramQ[j]) / logScale
    }

    /// Stored ln P(word | prev2 prev1), or `nil`. `prev2 == nil` means prev1 starts the sentence.
    func trigramLogProb(prev2ID: WordID?, prev1ID: WordID, wordID w: WordID) -> Float? {
        guard let row = trigramRow(h2: prev2ID ?? sentenceStartRow, h1: prev1ID) else { return nil }
        let lo = Int(trigramRowOffsets[row]), hi = Int(trigramRowOffsets[row + 1])
        guard let j = Self.search(trigramIds, lo, hi, UInt16(w)) else { return nil }
        return -Float(trigramQ[j]) / logScale
    }

    /// Backoff ln P(`wordID` | prev2 prev1). `prev1ID == nil` with `atSentenceStart` is the <s> context; `nil`
    /// without it means "no context" (word frequency). With `atSentenceStart`, the oldest given word follows <s>.
    func contextLogProb(prev2ID: WordID?, prev1ID: WordID?, atSentenceStart: Bool = false, wordID w: WordID) -> Float {
        logProb(w, context: ngramContext(prev2: prev1ID == nil ? nil : prev2ID, prev1: prev1ID, startsSentence: atSentenceStart))
    }

    /// Stored bigram successors of `prevID` (nil = sentence start) whose ids fall in `range` (e.g. a prefix range).
    func bigramSuccessors(prevID: WordID?, in range: Range<WordID>) -> [(id: WordID, logProbability: Float)] {
        let row = prevID ?? sentenceStartRow
        let lo = Int(bigramRowOffsets[row]), hi = Int(bigramRowOffsets[row + 1])
        var i = Self.lowerBound(bigramIds, lo, hi, UInt16(clamping: range.lowerBound))
        var out: [(WordID, Float)] = []
        while i < hi, Int(bigramIds[i]) < range.upperBound {
            out.append((Int(bigramIds[i]), -Float(bigramQ[i]) / logScale))
            i += 1
        }
        return out
    }

    /// Most likely next words (display forms) after `after` (`nil` = sentence start), best first.
    func nextWords(after: String?, limit: Int) -> [String] {
        let ctx: NGramContext
        if let after {
            guard let id = wordID(after) else { return [] }
            ctx = ngramContext(prev2: nil, prev1: id, startsSentence: false)
        } else {
            ctx = ngramContext(prev2: nil, prev1: nil, startsSentence: true)
        }
        return nextWordIDs(context: ctx, limit: limit).map { displayForm(of: $0) }
    }

    /// Next-word ids after `prev2 prev1` (`prev1ID == nil` = sentence start). `prev1StartsSentence` with no `prev2ID`
    /// uses the "<s> prev1" context.
    func nextWordIDs(prev2ID: WordID?, prev1ID: WordID?, prev1StartsSentence: Bool = false, limit: Int) -> [WordID] {
        let ctx = prev1ID == nil ? ngramContext(prev2: nil, prev1: nil, startsSentence: true)
            : ngramContext(prev2: prev2ID, prev1: prev1ID, startsSentence: prev2ID == nil && prev1StartsSentence)
        return nextWordIDs(context: ctx, limit: limit)
    }

    // MARK: - Swipe index

    /// Non-offensive word ids whose first and last letters match and whose letter count (apostrophes excluded)
    /// lies in `lengthRange`, ordered by length ascending then frequency. Allocation-free variant below.
    func candidates(first: Character, last: Character, lengthRange: ClosedRange<Int>) -> [WordID] {
        var out: [WordID] = []
        forEachCandidate(first: first, last: last, lengthRange: lengthRange) { id, _ in out.append(id) }
        return out
    }

    func forEachCandidate(first: Character, last: Character, lengthRange: ClosedRange<Int>,
                          _ body: (_ id: WordID, _ letterCount: Int) -> Void) {
        let index = keysAreUnicode ? Self.foldedLetterIndex : Self.letterIndex
        guard let f = index(first), let l = index(last) else { return }
        let bucket = f * 26 + l
        let lo = Int(swipeBucketOffsets[bucket]), hi = Int(swipeBucketOffsets[bucket + 1])
        var a = lo, b = hi
        while a < b {
            let mid = (a + b) / 2
            if Int(swipeLengths[mid]) < lengthRange.lowerBound { a = mid + 1 } else { b = mid }
        }
        var i = a
        while i < hi, Int(swipeLengths[i]) <= lengthRange.upperBound {
            body(Int(swipeIds[i]), Int(swipeLengths[i]))
            i += 1
        }
    }

    // MARK: - Trie access (for incremental decoders)

    /// Node reached by `prefix` bytes, or `nil` when no vocabulary word starts with it.
    func node(forPrefix prefix: [UInt8]) -> Node? {
        var n = Self.root
        for byte in prefix {
            guard let next = child(of: n, byte: byte) else { return nil }
            n = next
        }
        return n
    }

    func child(of node: Node, byte: UInt8) -> Node? {
        let (first, count) = childSpan(node)
        var i = first
        while i < first + count {
            let c = UInt8(truncatingIfNeeded: trie[2 * i + 1])
            if c == byte { return Node(index: Int32(i)) }
            if c > byte { return nil }
            i += 1
        }
        return nil
    }

    /// Calls `body(child, byte)` for each child, in ascending byte order (`'` before `a`...`z`).
    func forEachChild(of node: Node, _ body: (Node, UInt8) -> Void) {
        let (first, count) = childSpan(node)
        for i in first..<(first + count) {
            body(Node(index: Int32(i)), UInt8(truncatingIfNeeded: trie[2 * i + 1]))
        }
    }

    /// Word id ending exactly at `node`, if any.
    func wordID(at node: Node) -> WordID? {
        let w = Int(trie[2 * Int(node.index) + 1] >> 16)
        return w == 0xFFFF ? nil : w
    }

    /// Best (highest) unigram ln P of any non-offensive word in `node`'s subtree, or `nil` if none.
    func bestLogFrequency(below node: Node) -> Float? {
        let q = nodeBestQ(node)
        return q >= 255 ? nil : -Float(q) / logScale
    }

    // Raw-index accessors for hot decoder loops (no closures, no wrappers). Node indices come from
    // `trieChildren(of:)` starting at 0 (the root).

    @inline(__always) func trieChildren(of nodeIndex: Int) -> Range<Int> {
        let w = trie[2 * nodeIndex]
        let first = Int(w & 0x00FF_FFFF)
        return first..<(first + Int(w >> 24))
    }

    @inline(__always) func trieByte(_ nodeIndex: Int) -> UInt8 { UInt8(truncatingIfNeeded: trie[2 * nodeIndex + 1]) }

    /// Word id terminating at the node, or -1.
    @inline(__always) func trieWord(_ nodeIndex: Int) -> Int {
        let w = Int(trie[2 * nodeIndex + 1] >> 16)
        return w == 0xFFFF ? -1 : w
    }

    /// Quantised best unigram in the subtree (255 = no non-offensive word below).
    @inline(__always) func trieBestQ(_ nodeIndex: Int) -> Int { Int((trie[2 * nodeIndex + 1] >> 8) & 0xFF) }

    @inline(__always) func unigramQuantised(id: WordID) -> Int { Int(unigramQ[id]) }

    // MARK: - Internals

    private func nodeBestQ(_ node: Node) -> Int { Int((trie[2 * Int(node.index) + 1] >> 8) & 0xFF) }

    private func childSpan(_ node: Node) -> (Int, Int) {
        let w = trie[2 * Int(node.index)]
        return (Int(w & 0x00FF_FFFF), Int(w >> 24))
    }

    private static func letterIndex(_ ch: Character) -> Int? {
        guard let a = ch.lowercased().unicodeScalars.first?.value, a >= 0x61, a <= 0x7A else { return nil }
        return Int(a - 0x61)
    }

    /// a-z index of a letter with its diacritics removed ("é" → e, "ß" → s), as the Unicode models' swipe buckets.
    private static let foldedSpecialLetters: [String: UInt32] = ["ß": 0x73, "œ": 0x6F, "æ": 0x61, "ø": 0x6F]

    private static func foldedLetterIndex(_ ch: Character) -> Int? {
        let folded = String(ch).lowercased().folding(options: [.diacriticInsensitive, .caseInsensitive], locale: nil)
        let scalar = foldedSpecialLetters[folded] ?? (folded.unicodeScalars.first?.value ?? 0)
        guard scalar >= 0x61, scalar <= 0x7A else { return nil }
        return Int(scalar - 0x61)
    }

    /// Byte-wise comparison of word `id`'s key with `key` (-1, 0, 1).
    private func compareKey(_ id: Int, _ key: [UInt8]) -> Int {
        let start = Int(keyOffsets[id]), end = Int(keyOffsets[id + 1])
        let n = end - start
        return key.withUnsafeBufferPointer { kb -> Int in
            let m = min(n, kb.count)
            for i in 0..<m {
                let a = keyBlob[start + i], b = kb[i]
                if a != b { return a < b ? -1 : 1 }
            }
            return n == kb.count ? 0 : (n < kb.count ? -1 : 1)
        }
    }

    /// First id whose key is >= `key`.
    private func lowerBound(_ key: [UInt8]) -> Int {
        var lo = 0, hi = vocabularySize
        while lo < hi {
            let mid = (lo + hi) / 2
            if compareKey(mid, key) < 0 { lo = mid + 1 } else { hi = mid }
        }
        return lo
    }

    /// Trigram-table row of the context "h2 h1" (h2 may be <s>): the bigram entry h2 → h1 is the context's key.
    private func trigramRow(h2: Int, h1: Int) -> Int? {
        let lo = Int(bigramRowOffsets[h2]), hi = Int(bigramRowOffsets[h2 + 1])
        guard let e = Self.search(bigramIds, lo, hi, UInt16(h1)) else { return nil }
        return Self.search32(trigramContexts, 0, trigramContextCount, UInt32(e))
    }

    private static func search32(_ arr: UnsafePointer<UInt32>, _ lo: Int, _ hi: Int, _ value: UInt32) -> Int? {
        var a = lo, b = hi
        while a < b {
            let mid = (a + b) / 2
            if arr[mid] < value { a = mid + 1 } else { b = mid }
        }
        return a < hi && arr[a] == value ? a : nil
    }

    private static func lowerBound(_ arr: UnsafePointer<UInt16>, _ lo: Int, _ hi: Int, _ value: UInt16) -> Int {
        var a = lo, b = hi
        while a < b {
            let mid = (a + b) / 2
            if arr[mid] < value { a = mid + 1 } else { b = mid }
        }
        return a
    }

    private static func search(_ arr: UnsafePointer<UInt16>, _ lo: Int, _ hi: Int, _ value: UInt16) -> Int? {
        let i = lowerBound(arr, lo, hi, value)
        return i < hi && arr[i] == value ? i : nil
    }
}
