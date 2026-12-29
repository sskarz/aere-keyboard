import Foundation

/// Noisy-channel word decoder over the `LanguageModel`: score = channel cost (tap-geometry-aware weighted
/// Damerau-Levenshtein, the same costs as `TextPredictionEngine.qwertyEditCost`) + λ · (−ln P(word | context)).
///
/// Pure and `Sendable`: it reads only the immutable memory-mapped model, so it runs on any thread (the engine runs it
/// on its background worker and again synchronously on a cache miss).
struct AutocorrectDecoder: Sendable {
    let lm: LanguageModel
    /// Completions kept per word (`analyze`). Telugu asks for more: several of them are one word's spellings.
    var completionLimit = 6

    /// Channel-cost units per nat of language-model probability (λ). A var only so the dev-set tuning tests can sweep it.
    nonisolated(unsafe) static var lmWeight = 0.12
    /// How far past the length gate the candidate search reaches (the decision is made by the margin rule).
    nonisolated(unsafe) static var candidateSlack = 0.4
    /// Cost of a dropped space between two words ("thecat") and of a bottom-row key hit instead of space ("thisbis")
    /// when that tap's position is unknown. With a tap, the space substitution is priced by where it landed
    /// (`spaceTapCost`). AOSP LatinIME's scoring_params.cpp (Apache-2.0) prices a space omission at about a quarter
    /// of a letter omission and a space substitution like a letter substitution; these are the same ratios on this
    /// channel's scale, tuned on the replay dev set.
    nonisolated(unsafe) static var missedSpaceCost = 0.45
    nonisolated(unsafe) static var spaceSubstitutionCost = 0.60
    /// A letter tap read as space: base + slope × (best letter − space) tap log-likelihood, capped.
    nonisolated(unsafe) static var spaceTapBaseCost = 0.20
    nonisolated(unsafe) static var spaceTapSlope = 0.35
    nonisolated(unsafe) static var spaceTapMaxCost = 2.5
    /// Each half of a two-word reading may carry typos up to this share of the one-word length gate for its length.
    nonisolated(unsafe) static var splitHalfEditShare = 1.0
    /// Words a glued token may be read as: 2 restarts the search once from the root, 3 twice.
    nonisolated(unsafe) static var splitMaxWords = 3
    /// …and never more than this (channel units): the search grows steeply with its budget.
    nonisolated(unsafe) static var splitHalfMaxCost = 1.0
    /// A two-word reading pays the language model for one more word than a one-word reading, whose own next word is
    /// still to come; this (in nats) evens that out.
    nonisolated(unsafe) static var splitBonusNats = 2.5
    /// How far a two-word reading's whole edit may exceed the one-word length gate (the engine's own cap slack).
    nonisolated(unsafe) static var splitTotalSlack = 0.5
    /// Halves rarer than this (ln unigram) are never proposed ("testinf" → "testi nf").
    nonisolated(unsafe) static var splitHalfMinLogFrequency = -14.5

    /// Cost of a key the user missed (an insertion into what was typed): apostrophes and doubled letters are
    /// dropped most often, then vowels ("happend", "befor"), then anything else.
    static func insertionCost(_ byte: UInt8, previous: UInt8?) -> Double {
        if byte == 0x27 { return 0.25 }
        if byte == previous { return 0.45 }
        switch byte {
        case 0x61, 0x65, 0x69, 0x6F, 0x75: return 0.60
        default: return 0.90
        }
    }

    /// Lowercase keys of up to three preceding words. `startsSentence` marks that the token before `prev2` (or
    /// `prev1` when there is no `prev2`, or the typed word when there is no context) is a sentence start; `prev3`,
    /// when known, is the word before `prev2` (so `startsSentence` is then false).
    struct Context: Hashable, Sendable {
        var prev2: String?
        var prev1: String?
        var startsSentence: Bool
        var prev3: String? = nil

        static let none = Context(prev2: nil, prev1: nil, startsSentence: false)
    }

    struct Candidate: Equatable, Sendable {
        /// Lowercase key; "left right" for a split.
        let word: String
        /// Preferred written form ("I'm", "Monday", "the cat").
        let display: String
        let channelCost: Double
        let logProb: Double
        let score: Double
        let isSplit: Bool
    }

    // MARK: - Context probabilities

    /// A context resolved against the model: the n-gram context and its stored rows (looked up once).
    private struct ContextIDs {
        let ngram: LanguageModel.NGramContext
        let rows: LanguageModel.Rows
    }

    private func ids(_ c: LanguageModel.NGramContext) -> ContextIDs {
        ContextIDs(ngram: c, rows: lm.rows(for: c))
    }

    /// Words the model doesn't know break the context: only the in-vocabulary words right before the typed word
    /// count, and <s> only when nothing unknown sits between it and them.
    private func resolve(_ ctx: Context) -> ContextIDs {
        let p1 = ctx.prev1.flatMap { lm.wordID($0) }
        let p2 = p1 == nil ? nil : ctx.prev2.flatMap { lm.wordID($0) }
        let p3 = p2 == nil ? nil : ctx.prev3.flatMap { lm.wordID($0) }
        // An unknown word between the known ones and the sentence start hides the start.
        let start = ctx.startsSentence && ctx.prev3 == nil &&
            (ctx.prev1 == nil || p1 != nil) && (ctx.prev2 == nil || p2 != nil)
        return ids(lm.ngramContext(prev3: p3, prev2: p2, prev1: p1, startsSentence: start))
    }

    /// ln P(id | context) under the language model's Kneser-Ney backoff (the word frequency without a context).
    private func logProb(_ id: Int, _ c: ContextIDs) -> Double {
        Double(lm.logProb(id, rows: c.rows))
    }

    /// True for all-caps display forms ("TV", "NASA"): never an autocorrect target for different letters.
    private func isAcronym(_ id: Int) -> Bool {
        guard lm.hasCasedDisplayForm(id: id) else { return false }
        let d = lm.displayForm(of: id)
        return d.count >= 2 && d == d.uppercased() && d.contains(where: { $0.isLetter })
    }

    /// Backoff ln P(word | context), or `nil` when `word` is not in the vocabulary.
    func contextLogProb(_ word: String, context: Context) -> Double? {
        guard let id = lm.wordID(word) else { return nil }
        return logProb(id, resolve(context))
    }

    // MARK: - Corrections

    /// Vocabulary words within `maxCost` channel cost of `typed` (the literal itself included when it is a word),
    /// ranked by score, best first. Offensive words are never returned.
    func corrections(typed: String, taps: [[Character: Double]]?, context: Context,
                     maxCost: Double, limit: Int) -> [Candidate] {
        if lm.keysAreUnicode {
            return unicodeCorrections(typed: typed, taps: taps, context: context, maxCost: maxCost, limit: limit)
        }
        guard let s = LanguageModel.key(for: typed), s.count <= 24 else { return [] }
        let m = s.count
        let alignedTaps = (taps?.count == m) ? taps : nil
        let ctx = resolve(context)
        let lambda = Self.lmWeight
        let scale = Double(lm.logScale)

        // Substitution costs [i][symbol], symbol 0-25 = a-z, 26 = apostrophe.
        var sub = [Double](repeating: 0, count: m * 27)
        for i in 0..<m {
            let tap = alignedTaps?[i]
            let tapBest = tap.flatMap(AutocorrectDecoder.bestLetterLogLikelihood)
            for sym in 0..<27 {
                let tc: UInt8 = sym == 26 ? 0x27 : UInt8(0x61 + sym)
                sub[i * 27 + sym] = Self.substitutionCost(typed: s[i], target: tc, tap: tap, tapBest: tapBest)
            }
        }
        // Deletion (extra typed key) costs, 1-based like the DP.
        var del = [Double](repeating: 1.05, count: m + 1)
        for i in 1...m {
            if i >= 2 && s[i - 1] == s[i - 2] {
                del[i] = 0.35
            } else if (i >= 2 && Self.adjacent(s[i - 1], s[i - 2])) || (i < m && Self.adjacent(s[i - 1], s[i])) {
                del[i] = 0.65
            }
        }

        let maxDepth = min(30, m + 5)
        let width = m + 1
        var rows = [Double](repeating: 0, count: (maxDepth + 1) * width)
        for i in 0...m { rows[i] = Double(i) }
        var path = [UInt8](repeating: 0, count: maxDepth + 1)
        var found: [(id: Int, cost: Double)] = []
        // Small sorted list of the best unigram-only scores, for best-first pruning.
        let keep = 10
        var bestScores: [Double] = []
        let slack = 1.0

        rows.withUnsafeMutableBufferPointer { rb in
            sub.withUnsafeBufferPointer { sb in
                del.withUnsafeBufferPointer { db in
                    path.withUnsafeMutableBufferPointer { pb in
                        s.withUnsafeBufferPointer { tb in
                            let r = rb.baseAddress!, subp = sb.baseAddress!, delp = db.baseAddress!
                            let pathp = pb.baseAddress!, typedp = tb.baseAddress!

                            func visit(_ node: Int, _ depth: Int) {
                                let j = depth + 1
                                if j > maxDepth { return }
                                let cur = r + j * width
                                let prev = r + depth * width
                                let prev2: UnsafeMutablePointer<Double>? = j >= 2 ? r + (j - 2) * width : nil
                                for child in lm.trieChildren(of: node) {
                                    let bestQ = lm.trieBestQ(child)
                                    if bestQ >= 255 { continue }
                                    let byte = lm.trieByte(child)
                                    let sym = byte == 0x27 ? 26 : Int(byte) - 0x61
                                    if sym < 0 || sym > 26 { continue }
                                    pathp[j] = byte
                                    let ins = Self.insertionCost(byte, previous: j >= 2 ? pathp[j - 1] : nil)
                                    cur[0] = prev[0] + ins
                                    var rowMin = cur[0]
                                    var i = 1
                                    while i <= m {
                                        var v = prev[i - 1] + subp[(i - 1) * 27 + sym]
                                        let d = cur[i - 1] + delp[i]
                                        if d < v { v = d }
                                        let n = prev[i] + ins
                                        if n < v { v = n }
                                        if let p2 = prev2, i >= 2, typedp[i - 1] == pathp[j - 1], typedp[i - 2] == byte,
                                           typedp[i - 1] != typedp[i - 2] {
                                            let t = p2[i - 2] + 0.55
                                            if t < v { v = t }
                                        }
                                        cur[i] = v
                                        if v < rowMin { rowMin = v }
                                        i += 1
                                    }
                                    if rowMin > maxCost { continue }
                                    let bound = rowMin + lambda * Double(bestQ) / scale
                                    if bestScores.count >= keep, bound > bestScores[keep - 1] + slack { continue }
                                    let w = lm.trieWord(child)
                                    if w >= 0, cur[m] <= maxCost, !lm.isOffensive(id: w), cur[m] == 0 || !isAcronym(w) {
                                        let cost = cur[m]
                                        found.append((w, cost))
                                        let sc = cost + lambda * Double(lm.unigramQuantised(id: w)) / scale
                                        if bestScores.count < keep || sc < bestScores[keep - 1] {
                                            var k = bestScores.count
                                            bestScores.append(sc)
                                            while k > 0, bestScores[k - 1] > sc {
                                                bestScores[k] = bestScores[k - 1]
                                                k -= 1
                                            }
                                            bestScores[k] = sc
                                            if bestScores.count > keep { bestScores.removeLast() }
                                        }
                                    }
                                    visit(child, j)
                                }
                            }
                            visit(0, 0)
                        }
                    }
                }
            }
        }

        var out: [Candidate] = found.map { f in
            let lp = logProb(f.id, ctx)
            return Candidate(word: lm.key(of: f.id), display: lm.displayForm(of: f.id), channelCost: f.cost, logProb: lp,
                             score: f.cost + lambda * -lp, isSplit: false)
        }
        out.sort { $0.score < $1.score || ($0.score == $1.score && $0.word < $1.word) }
        if out.count > limit { out.removeLast(out.count - limit) }
        return out
    }

    /// Accent cost of a trie letter whose plain letter matches the typed one but whose accent doesn't: a word typed
    /// without its accents ("cafe" → "café", "manana" → "mañana") is cheap; a different accent than the one typed
    /// costs more ("està" → "está").
    nonisolated(unsafe) static var accentRestoreCost = 0.12
    nonisolated(unsafe) static var accentChangeCost = 0.35

    /// `corrections` over a Unicode-keyed model (Spanish, French, German, Portuguese): the same search on the typed
    /// word's plain letters (`FoldedText.decoderKey`), where an accented trie letter (two UTF-8 bytes) is one step,
    /// read as its plain letter plus an accent cost against what was typed in that place.
    private func unicodeCorrections(typed: String, taps: [[Character: Double]]?, context: Context,
                                    maxCost: Double, limit: Int) -> [Candidate] {
        guard let s = FoldedText.decoderKey(typed), s.count <= 24 else { return [] }
        // What was typed in each place, as a Unicode scalar (accents kept), to price accent changes.
        let typedScalars: [UInt32] = typed.precomposedStringWithCanonicalMapping.lowercased().map {
            $0 == "’" ? 0x27 : ($0.unicodeScalars.first?.value ?? 0)
        }
        guard typedScalars.count == s.count else { return [] }
        let m = s.count
        let alignedTaps = (taps?.count == m) ? taps : nil
        let ctx = resolve(context)
        let lambda = Self.lmWeight
        let scale = Double(lm.logScale)

        // Substitution costs [i][symbol], symbol 0-25 = a-z, 26 = apostrophe.
        var sub = [Double](repeating: 0, count: m * 27)
        for i in 0..<m {
            let tap = alignedTaps?[i]
            let tapBest = tap.flatMap(AutocorrectDecoder.bestLetterLogLikelihood)
            for sym in 0..<27 {
                let tc: UInt8 = sym == 26 ? 0x27 : UInt8(0x61 + sym)
                sub[i * 27 + sym] = Self.substitutionCost(typed: s[i], target: tc, tap: tap, tapBest: tapBest)
            }
        }
        // Deletion (extra typed key) costs, 1-based like the DP.
        var del = [Double](repeating: 1.05, count: m + 1)
        for i in 1...m {
            if i >= 2 && s[i - 1] == s[i - 2] {
                del[i] = 0.35
            } else if (i >= 2 && Self.adjacent(s[i - 1], s[i - 2])) || (i < m && Self.adjacent(s[i - 1], s[i])) {
                del[i] = 0.65
            }
        }

        let maxDepth = min(30, m + 5)
        let width = m + 1
        var rows = [Double](repeating: 0, count: (maxDepth + 1) * width)
        for i in 0...m { rows[i] = Double(i) }
        var path = [UInt8](repeating: 0, count: maxDepth + 1)
        var found: [(id: Int, cost: Double)] = []
        // Small sorted list of the best unigram-only scores, for best-first pruning.
        let keep = 10
        var bestScores: [Double] = []
        let slack = 1.0

        rows.withUnsafeMutableBufferPointer { rb in
            sub.withUnsafeBufferPointer { sb in
                del.withUnsafeBufferPointer { db in
                    path.withUnsafeMutableBufferPointer { pb in
                        s.withUnsafeBufferPointer { tb in
                            let r = rb.baseAddress!, subp = sb.baseAddress!, delp = db.baseAddress!
                            let pathp = pb.baseAddress!, typedp = tb.baseAddress!

                            func visit(_ node: Int, _ depth: Int) {
                                let j = depth + 1
                                if j > maxDepth { return }
                                let cur = r + j * width
                                let prev = r + depth * width
                                let prev2: UnsafeMutablePointer<Double>? = j >= 2 ? r + (j - 2) * width : nil
                                // Each step is an ASCII child or a two-byte letter (its lead byte's children).
                                var steps: [(node: Int, byte: UInt8, scalar: UInt32)] = []
                                for child in lm.trieChildren(of: node) {
                                    let b = lm.trieByte(child)
                                    if b < 0x80 {
                                        steps.append((child, b, UInt32(b)))
                                    } else if b >= 0xC2 && b <= 0xDF {
                                        for g in lm.trieChildren(of: child) {
                                            let c = lm.trieByte(g)
                                            guard let letter = FoldedText.trieLetter(lead: b, cont: c) else { continue }
                                            steps.append((g, letter, (UInt32(b & 0x1F) << 6) | UInt32(c & 0x3F)))
                                        }
                                    }
                                }
                                for (child, byte, scalar) in steps {
                                    let bestQ = lm.trieBestQ(child)
                                    if bestQ >= 255 { continue }
                                    let sym = byte == 0x27 ? 26 : Int(byte) - 0x61
                                    if sym < 0 || sym > 26 { continue }
                                    pathp[j] = byte
                                    let ins = Self.insertionCost(byte, previous: j >= 2 ? pathp[j - 1] : nil)
                                    cur[0] = prev[0] + ins
                                    var rowMin = cur[0]
                                    var i = 1
                                    while i <= m {
                                        var v = prev[i - 1] + subp[(i - 1) * 27 + sym]
                                        let ts = typedScalars[i - 1]
                                        if ts != scalar && typedp[i - 1] == byte {
                                            v += ts < 0x80 ? Self.accentRestoreCost : Self.accentChangeCost
                                        }
                                        let d = cur[i - 1] + delp[i]
                                        if d < v { v = d }
                                        let n = prev[i] + ins
                                        if n < v { v = n }
                                        if let p2 = prev2, i >= 2, typedp[i - 1] == pathp[j - 1], typedp[i - 2] == byte,
                                           typedp[i - 1] != typedp[i - 2] {
                                            let t = p2[i - 2] + 0.55
                                            if t < v { v = t }
                                        }
                                        cur[i] = v
                                        if v < rowMin { rowMin = v }
                                        i += 1
                                    }
                                    if rowMin > maxCost { continue }
                                    let bound = rowMin + lambda * Double(bestQ) / scale
                                    if bestScores.count >= keep, bound > bestScores[keep - 1] + slack { continue }
                                    let w = lm.trieWord(child)
                                    if w >= 0, cur[m] <= maxCost, !lm.isOffensive(id: w), cur[m] == 0 || !isAcronym(w) {
                                        let cost = cur[m]
                                        found.append((w, cost))
                                        let sc = cost + lambda * Double(lm.unigramQuantised(id: w)) / scale
                                        if bestScores.count < keep || sc < bestScores[keep - 1] {
                                            var k = bestScores.count
                                            bestScores.append(sc)
                                            while k > 0, bestScores[k - 1] > sc {
                                                bestScores[k] = bestScores[k - 1]
                                                k -= 1
                                            }
                                            bestScores[k] = sc
                                            if bestScores.count > keep { bestScores.removeLast() }
                                        }
                                    }
                                    visit(child, j)
                                }
                            }
                            visit(0, 0)
                        }
                    }
                }
            }
        }

        var out: [Candidate] = found.map { f in
            let lp = logProb(f.id, ctx)
            return Candidate(word: lm.key(of: f.id), display: lm.displayForm(of: f.id), channelCost: f.cost, logProb: lp,
                             score: f.cost + lambda * -lp, isSplit: false)
        }
        out.sort { $0.score < $1.score || ($0.score == $1.score && $0.word < $1.word) }
        if out.count > limit { out.removeLast(out.count - limit) }
        return out
    }

    /// Two-word readings of a token typed without a space ("thecat" → "the cat", "wantto" → "want to") or with a
    /// letter tapped instead of space ("thisbis" → "this is"), where each half may have its own typos ("teh cat"
    /// typed as "tehcat" → "the cat").
    ///
    /// Space-aware decoding after AOSP LatinIME (Apache-2.0, DicTraverseSession / scoring_params.cpp): when the
    /// trie search reaches the end of a word it may restart once from the root, either at a space-omission cost
    /// (no tap was the space) or at the space-substitution cost of the next tap (that tap was the space, priced by
    /// its " " likelihood from the grid). Here the restart is split in two passes over the same channel: one trie
    /// walk over the typed key finds every first word with its cost for each length of typed prefix it covers;
    /// then each place the second word can start gets one ordinary correction search over the rest. Pairs are
    /// scored with the language model: channel + λ · (−ln P(first | context) − ln P(second | first)).
    func splits(typed: String, taps: [[Character: Double]]? = nil, context: Context, limit: Int) -> [Candidate] {
        guard let s = lm.keysAreUnicode ? FoldedText.decoderKey(typed) : LanguageModel.key(for: typed),
              s.count >= 3, s.count <= 24 else { return [] }
        let m = s.count
        let alignedTaps = (taps?.count == m) ? taps : nil
        let ctx = resolve(context)
        let lambda = Self.lmWeight
        let scale = Double(lm.logScale)

        func halfCap(_ length: Int) -> Double {
            min(Self.splitHalfMaxCost, Self.splitHalfEditShare * Self.maxAutocorrectCost(forLength: length))
        }

        // Cost of reading typed key `i` as the space (nil: not a plausible space tap).
        var spaceAt = [Double?](repeating: nil, count: m)
        for i in 1..<(m - 1) {
            if let tap = alignedTaps?[i], !tap.isEmpty {
                guard let sp = tap[" "] else { continue }
                let best = Self.bestLetterLogLikelihood(tap) ?? sp
                spaceAt[i] = min(Self.spaceTapMaxCost, Self.spaceTapBaseCost + Self.spaceTapSlope * max(0, best - sp))
            } else if Self.spaceNeighbours.contains(s[i]) {
                spaceAt[i] = Self.spaceSubstitutionCost
            }
        }

        // Pass 1: first words. lefts[b] = words matching typed[0..<b], with their channel cost.
        let perBoundary = 4
        var lefts = [[(id: Int, cost: Double)]](repeating: [], count: m)
        var leftCap = [Double](repeating: 0, count: m)
        // Nothing over the space bar's own cap for the whole token could be applied, so no half may cost more.
        let totalCap = Self.maxAutocorrectCost(forLength: m) + Self.splitTotalSlack
        for b in 1..<m { leftCap[b] = min(halfCap(b), totalCap) }
        var sub = [Double](repeating: 0, count: m * 27)
        for i in 0..<m {
            let tap = alignedTaps?[i]
            let tapBest = tap.flatMap(Self.bestLetterLogLikelihood)
            for sym in 0..<27 {
                let tc: UInt8 = sym == 26 ? 0x27 : UInt8(0x61 + sym)
                sub[i * 27 + sym] = Self.substitutionCost(typed: s[i], target: tc, tap: tap, tapBest: tapBest)
            }
        }
        var del = [Double](repeating: 1.05, count: m + 1)
        for i in 1...m {
            if i >= 2 && s[i - 1] == s[i - 2] {
                del[i] = 0.35
            } else if (i >= 2 && Self.adjacent(s[i - 1], s[i - 2])) || (i < m && Self.adjacent(s[i - 1], s[i])) {
                del[i] = 0.65
            }
        }
        let maxDepth = min(30, m + 2)
        let width = m + 1
        var rows = [Double](repeating: 0, count: (maxDepth + 1) * width)
        for i in 0...m { rows[i] = Double(i) }
        var path = [UInt8](repeating: 0, count: maxDepth + 1)

        // The best first-word scores (channel + unigram) so far, for best-first pruning.
        let keepFirst = 16, firstSlack = 1.0
        var bestFirst: [Double] = []
        func noteFirst(_ score: Double) {
            guard bestFirst.count < keepFirst || score < bestFirst[keepFirst - 1] else { return }
            var k = bestFirst.count
            bestFirst.append(score)
            while k > 0, bestFirst[k - 1] > score {
                bestFirst[k] = bestFirst[k - 1]
                k -= 1
            }
            bestFirst[k] = score
            if bestFirst.count > keepFirst { bestFirst.removeLast() }
        }
        func rowMinAll(_ row: UnsafeMutablePointer<Double>) -> Double {
            var v = row[0]
            for i in 1..<m where row[i] < v { v = row[i] }
            return v
        }

        func keep(_ b: Int, _ id: Int, _ cost: Double) {
            let rank = cost + lambda * Double(lm.unigramQuantised(id: id)) / scale
            var list = lefts[b]
            if list.count >= perBoundary,
               let worst = list.last, rank >= worst.cost + lambda * Double(lm.unigramQuantised(id: worst.id)) / scale {
                return
            }
            list.append((id, cost))
            list.sort { $0.cost + lambda * Double(lm.unigramQuantised(id: $0.id)) / scale <
                        $1.cost + lambda * Double(lm.unigramQuantised(id: $1.id)) / scale }
            if list.count > perBoundary { list.removeLast() }
            lefts[b] = list
        }

        // A branch is dead once, for every boundary b, the cheapest cell at or before b is over b's cap: deeper
        // rows never get cheaper at a column than the previous row was at or before it.
        rows.withUnsafeMutableBufferPointer { rb in
            sub.withUnsafeBufferPointer { sb in
                del.withUnsafeBufferPointer { db in
                    path.withUnsafeMutableBufferPointer { pb in
                        s.withUnsafeBufferPointer { tb in
                            leftCap.withUnsafeBufferPointer { cb in
                                let r = rb.baseAddress!, subp = sb.baseAddress!, delp = db.baseAddress!
                                let pathp = pb.baseAddress!, typedp = tb.baseAddress!, capp = cb.baseAddress!

                                func visit(_ node: Int, _ depth: Int) {
                                    let j = depth + 1
                                    if j > maxDepth { return }
                                    let cur = r + j * width, prev = r + depth * width
                                    for child in lm.trieChildren(of: node) {
                                        if lm.trieBestQ(child) >= 255 { continue }
                                        let byte = lm.trieByte(child)
                                        let sym = byte == 0x27 ? 26 : Int(byte) - 0x61
                                        if sym < 0 || sym > 26 { continue }
                                        pathp[j] = byte
                                        let ins = Self.insertionCost(byte, previous: j >= 2 ? pathp[j - 1] : nil)
                                        cur[0] = prev[0] + ins
                                        var prefixMin = cur[0]
                                        var alive = false
                                        var i = 1
                                        while i < m {
                                            var v = prev[i - 1] + subp[(i - 1) * 27 + sym]
                                            let d = cur[i - 1] + delp[i]
                                            if d < v { v = d }
                                            let n = prev[i] + ins
                                            if n < v { v = n }
                                            if j >= 2, i >= 2, typedp[i - 1] == pathp[j - 1], typedp[i - 2] == byte,
                                               typedp[i - 1] != typedp[i - 2] {
                                                let t = r[(j - 2) * width + i - 2] + 0.55
                                                if t < v { v = t }
                                            }
                                            cur[i] = v
                                            if v < prefixMin { prefixMin = v }
                                            if prefixMin <= capp[i] { alive = true }
                                            i += 1
                                        }
                                        if !alive { continue }
                                        // Best-first (as in `corrections`): a branch whose cheapest cell plus its best
                                        // word's unigram can't come near the best first words found so far is dropped.
                                        if bestFirst.count >= keepFirst,
                                           rowMinAll(cur) + lambda * Double(lm.trieBestQ(child)) / scale >
                                            bestFirst[keepFirst - 1] + firstSlack { continue }
                                        let w = lm.trieWord(child)
                                        if w >= 0, byte != 0x27, pathp[1] != 0x27, j > 1 || byte == 0x61 || byte == 0x69,
                                           !lm.isOffensive(id: w), lm.logFrequency(id: w) >= Float(Self.splitHalfMinLogFrequency),
                                           !isAcronym(w) {
                                            var cheapest = Double.infinity
                                            for b in 1..<m where cur[b] <= capp[b] {
                                                keep(b, w, cur[b])
                                                cheapest = min(cheapest, cur[b])
                                            }
                                            if cheapest < .infinity {
                                                noteFirst(cheapest + lambda * Double(lm.unigramQuantised(id: w)) / scale)
                                            }
                                        }
                                        visit(child, j)
                                    }
                                }
                                visit(0, 0)
                            }
                        }
                    }
                }
            }
        }

        // Restart points: where the second word starts, with the first word's cost and the space's.
        var starts = [[(id: Int, cost: Double)]](repeating: [], count: m + 1)
        var startCost = [Double](repeating: .infinity, count: m + 1)
        for b in 1..<m {
            for l in lefts[b] {
                starts[b].append((l.id, l.cost + Self.missedSpaceCost))
                if b + 1 < m, let sp = spaceAt[b] {
                    starts[b + 1].append((l.id, l.cost + sp))
                }
            }
        }
        for j in 1..<m { startCost[j] = starts[j].map(\.cost).min() ?? .infinity }
        var rightCapAt = [Double](repeating: 0, count: m + 1)
        for j in 1..<m { rightCapAt[j] = halfCap(m - j) }
        guard startCost.contains(where: { $0 <= totalCap }) else { return [] }

        // Pass 2: one trie walk for the second word, restarting from the root at every restart point at once: column
        // i of the first row holds the cheapest way to have covered typed[0..<i] with the words before and a space,
        // and each cell remembers which restart point it came from. With `inner`, words that end before the last
        // typed key are kept too (per end column), as the middle word of a three-word reading.
        typealias Found = (id: Int, cost: Double, origin: Int)
        func walk(_ startCost: [Double], inner: Bool) -> (finals: [Found], cutoff: Double, inners: [[Found]]) {
            var finals: [Found] = []
            var inners = [[Found]](repeating: [], count: m + 1)
            var scores: [Double] = []
            let keepRight = 12, rightSlack = 1.0
            var origin = [Int32](repeating: -1, count: (maxDepth + 1) * width)
            rows[0] = .infinity
            for i in 1...m {
                let carried = rows[i - 1] + del[i]
                if startCost[i] <= carried {
                    rows[i] = startCost[i]
                    origin[i] = Int32(i)
                } else {
                    rows[i] = carried
                    origin[i] = origin[i - 1]
                }
            }
            func keepInner(_ c: Int, _ f: Found) {
                var list = inners[c]
                let rank = { (x: Found) in x.cost + startCost[x.origin] + lambda * Double(lm.unigramQuantised(id: x.id)) / scale }
                if list.count >= perBoundary, let worst = list.last, rank(f) >= rank(worst) { return }
                list.append(f)
                list.sort { rank($0) < rank($1) }
                if list.count > perBoundary { list.removeLast() }
                inners[c] = list
            }
            rows.withUnsafeMutableBufferPointer { rb in
                origin.withUnsafeMutableBufferPointer { ob in
                    sub.withUnsafeBufferPointer { sb in
                        del.withUnsafeBufferPointer { db in
                            path.withUnsafeMutableBufferPointer { pb in
                                s.withUnsafeBufferPointer { tb in
                                    let r = rb.baseAddress!, o = ob.baseAddress!, subp = sb.baseAddress!, delp = db.baseAddress!
                                    let pathp = pb.baseAddress!, typedp = tb.baseAddress!

                                    func visit(_ node: Int, _ depth: Int) {
                                        let j = depth + 1
                                        if j > maxDepth { return }
                                        let cur = r + j * width, prev = r + depth * width
                                        let curO = o + j * width, prevO = o + depth * width
                                        for child in lm.trieChildren(of: node) {
                                            let bestQ = lm.trieBestQ(child)
                                            if bestQ >= 255 { continue }
                                            let byte = lm.trieByte(child)
                                            let sym = byte == 0x27 ? 26 : Int(byte) - 0x61
                                            if sym < 0 || sym > 26 { continue }
                                            pathp[j] = byte
                                            let ins = Self.insertionCost(byte, previous: j >= 2 ? pathp[j - 1] : nil)
                                            cur[0] = .infinity
                                            curO[0] = -1
                                            var rowMin = Double.infinity
                                            var i = 1
                                            while i <= m {
                                                var v = prev[i - 1] + subp[(i - 1) * 27 + sym]
                                                var from = prevO[i - 1]
                                                let d = cur[i - 1] + delp[i]
                                                if d < v { v = d; from = curO[i - 1] }
                                                let n = prev[i] + ins
                                                if n < v { v = n; from = prevO[i] }
                                                if j >= 2, i >= 2, typedp[i - 1] == pathp[j - 1], typedp[i - 2] == byte,
                                                   typedp[i - 1] != typedp[i - 2] {
                                                    let t = r[(j - 2) * width + i - 2] + 0.55
                                                    if t < v { v = t; from = o[(j - 2) * width + i - 2] }
                                                }
                                                cur[i] = v
                                                curO[i] = from
                                                // Only cells still within their own word's budget keep the branch alive.
                                                if from > 0, v < rowMin, v <= totalCap,
                                                   v - startCost[Int(from)] <= rightCapAt[Int(from)] {
                                                    rowMin = v
                                                }
                                                i += 1
                                            }
                                            if rowMin > totalCap { continue }
                                            if !inner, scores.count >= keepRight,
                                               rowMin + lambda * Double(bestQ) / scale > scores[keepRight - 1] + rightSlack { continue }
                                            let w = lm.trieWord(child)
                                            if w >= 0, byte != 0x27, pathp[1] != 0x27, j > 1 || byte == 0x61 || byte == 0x69,
                                               !lm.isOffensive(id: w), lm.logFrequency(id: w) >= Float(Self.splitHalfMinLogFrequency),
                                               !isAcronym(w) {
                                                let start = Int(curO[m])
                                                if start > 0, cur[m] <= totalCap, cur[m] - startCost[start] <= rightCapAt[start] {
                                                    finals.append((w, cur[m] - startCost[start], start))
                                                    let sc = cur[m] + lambda * Double(lm.unigramQuantised(id: w)) / scale
                                                    if scores.count < keepRight || sc < scores[keepRight - 1] {
                                                        var k = scores.count
                                                        scores.append(sc)
                                                        while k > 0, scores[k - 1] > sc {
                                                            scores[k] = scores[k - 1]
                                                            k -= 1
                                                        }
                                                        scores[k] = sc
                                                        if scores.count > keepRight { scores.removeLast() }
                                                    }
                                                }
                                                if inner {
                                                    for c in 2..<(m - 1) {
                                                        let st = Int(curO[c])
                                                        guard st > 0, st < c, cur[c] - startCost[st] <= halfCap(c - st) else { continue }
                                                        keepInner(c, (w, cur[c] - startCost[st], st))
                                                    }
                                                }
                                            }
                                            visit(child, j)
                                        }
                                    }
                                    visit(0, 0)
                                }
                            }
                        }
                    }
                }
            }
            return (finals, scores.count >= keepRight ? scores[keepRight - 1] + rightSlack : .infinity, inners)
        }

        let threeWords = Self.splitMaxWords >= 3 && m >= 6
        let pass2 = walk(startCost, inner: threeWords)

        // Pair scores: every first word at a right word's restart point.
        // Each word is scored by the 4-gram model in the context of the words before it (the left context, then the
        // earlier words of the reading); a context's stored rows are looked up once. Readings are kept by word ids
        // and only the returned ones get their strings.
        var best: [[Int]: (channel: Double, logProb: Double, score: Double)] = [:]
        var rowsAfter: [LanguageModel.NGramContext: ContextIDs] = [:]
        func add(_ words: [Int], channel: Double) {
            var lp = 0.0
            var c = ctx
            for (k, id) in words.enumerated() {
                lp += logProb(id, c)
                guard k + 1 < words.count else { break }
                let next = c.ngram.appending(id)
                if let cached = rowsAfter[next] {
                    c = cached
                } else {
                    c = ids(next)
                    rowsAfter[next] = c
                }
            }
            lp += Self.splitBonusNats * Double(words.count - 1)
            let score = channel + lambda * -lp
            if let old = best[words], old.score <= score { return }
            best[words] = (channel, lp, score)
        }
        for r in pass2.finals
        where r.cost + startCost[r.origin] + lambda * Double(lm.unigramQuantised(id: r.id)) / scale <= pass2.cutoff {
            for l in starts[r.origin] where l.cost + r.cost <= totalCap {
                add([l.id, r.id], channel: l.cost + r.cost)
            }
        }

        // Pass 3 (three words glued by two missed spaces, "willbevthere"): restart once more after a middle word.
        if threeWords {
            var starts3 = [[(mid: Found, cost: Double)]](repeating: [], count: m + 1)
            var startCost3 = [Double](repeating: .infinity, count: m + 1)
            for c in 2..<(m - 1) {
                for mid in pass2.inners[c] {
                    let base = startCost[mid.origin] + mid.cost
                    starts3[c].append((mid, base + Self.missedSpaceCost))
                    if c + 1 < m, let sp = spaceAt[c] { starts3[c + 1].append((mid, base + sp)) }
                }
            }
            for j in 1..<m { startCost3[j] = starts3[j].map(\.cost).min() ?? .infinity }
            if startCost3.contains(where: { $0 <= totalCap }) {
                let pass3 = walk(startCost3, inner: false)
                for r in pass3.finals
                where r.cost + startCost3[r.origin] + lambda * Double(lm.unigramQuantised(id: r.id)) / scale <= pass3.cutoff {
                    for m3 in starts3[r.origin] {
                        let spaceAndMid = m3.cost - startCost[m3.mid.origin]
                        for l in starts[m3.mid.origin] where l.cost + spaceAndMid + r.cost <= totalCap {
                            add([l.id, m3.mid.id, r.id], channel: l.cost + spaceAndMid + r.cost)
                        }
                    }
                }
            }
        }
        // The best few by score (a margin past `limit` for exact ties, which the string order then breaks).
        let shortlist = best.sorted { $0.value.score < $1.value.score }.prefix(limit + 4)
        var out = shortlist.map { ids, v in
            Candidate(word: ids.map { lm.key(of: $0) }.joined(separator: " "),
                      display: ids.map { lm.displayForm(of: $0) }.joined(separator: " "),
                      channelCost: v.channel, logProb: v.logProb, score: v.score, isSplit: true)
        }
        out.sort { $0.score < $1.score || ($0.score == $1.score && $0.word < $1.word) }
        return Array(out.prefix(limit))
    }

    /// The best letter log-likelihood of a tap (its " " entry, the space bar's, is not a letter).
    static func bestLetterLogLikelihood(_ tap: [Character: Double]) -> Double? {
        var best: Double?
        for (ch, v) in tap where ch != " " {
            if best == nil || v > best! { best = v }
        }
        return best
    }

    // MARK: - Completions & predictions

    struct Completion: Equatable, Sendable {
        let word: String
        let display: String
        let logProb: Double
    }

    /// Everything the engine needs about one typed word, computed in one pass (on the background worker).
    struct WordAnalysis: Sendable {
        let literalInVocabulary: Bool
        /// Single-word corrections (empty when the literal is a vocabulary word), best first.
        let corrections: [Candidate]
        /// Missed-space / space-substitution readings (empty when the literal is a vocabulary word).
        let splits: [Candidate]
        let completions: [Completion]
        /// A vocabulary word's spatially close vocabulary neighbours, the literal included (`RealWordRescorer`);
        /// empty for a non-word.
        var alternatives: [Candidate] = []

        /// Corrections and splits merged by score.
        var ranked: [Candidate] {
            (corrections + splits).sorted { $0.score < $1.score || ($0.score == $1.score && $0.word < $1.word) }
        }
    }

    /// Length-calibrated confidence gate on the channel cost: realistic typos autocorrect, gibberish and invented
    /// names do not.
    static func maxAutocorrectCost(forLength length: Int) -> Double {
        switch length {
        case 0...2: return 0.65
        case 3: return 0.95
        case 4: return 1.25
        case 5: return 1.55
        case 6: return 1.75
        default: return 2.15
        }
    }

    /// `realWordAlternatives`: also search a vocabulary word's close neighbours (`WordAnalysis.alternatives`). Only
    /// the rescorer's left-context path reads them, and only with the neural model on, so callers ask for them then.
    func analyze(typed: String, taps: [[Character: Double]]?, context: Context, completionLimit: Int? = nil,
                 realWordAlternatives: Bool = false) -> WordAnalysis {
        let inVocab = lm.contains(typed)
        let n = typed.count
        var corrections: [Candidate] = []
        var splits: [Candidate] = []
        if !inVocab && n >= 2 {
            corrections = self.corrections(typed: typed, taps: taps, context: context,
                                           maxCost: Self.maxAutocorrectCost(forLength: n) + Self.candidateSlack, limit: 8)
            splits = self.splits(typed: typed, taps: taps, context: context, limit: 3)
        }
        var alternatives: [Candidate] = []
        if inVocab && n >= 2 && realWordAlternatives {
            alternatives = self.corrections(typed: typed, taps: taps, context: context,
                                            maxCost: RealWordRescorer.maxChannel, limit: RealWordRescorer.candidateLimit)
        }
        return WordAnalysis(literalInVocabulary: inVocab, corrections: corrections, splits: splits,
                            completions: completions(prefix: typed, context: context, limit: completionLimit ?? self.completionLimit),
                            alternatives: alternatives)
    }

    /// `analysis` (made for `typed` in another left context) re-scored for `context` without a new trie search: the
    /// same correction and split candidates with their channel costs, re-ranked by the new context's probabilities,
    /// plus fresh completions (cheap). Used when a joint fix changes the word to the left of `typed`.
    func rescored(_ analysis: WordAnalysis, typed: String, context: Context, completionLimit: Int? = nil) -> WordAnalysis {
        let ctx = resolve(context)
        var corrections = analysis.corrections.compactMap { c -> Candidate? in
            guard let id = lm.wordID(c.word) else { return nil }
            let lp = logProb(id, ctx)
            return Candidate(word: c.word, display: c.display, channelCost: c.channelCost, logProb: lp,
                             score: c.channelCost + Self.lmWeight * -lp, isSplit: false)
        }
        corrections.sort { $0.score < $1.score || ($0.score == $1.score && $0.word < $1.word) }
        // The split search is a trie walk (milliseconds), so the old readings are re-scored instead, like the
        // corrections, keeping their tap-aware channel costs.
        var splits = analysis.splits.compactMap { c -> Candidate? in
            let ids = c.word.split(separator: " ").compactMap { lm.wordID(String($0)) }
            guard ids.count >= 2 else { return nil }
            var lp = 0.0
            var cur = ctx
            for (k, id) in ids.enumerated() {
                lp += logProb(id, cur)
                if k + 1 < ids.count { cur = self.ids(cur.ngram.appending(id)) }
            }
            lp += Self.splitBonusNats * Double(ids.count - 1)
            return Candidate(word: c.word, display: c.display, channelCost: c.channelCost, logProb: lp,
                             score: c.channelCost + Self.lmWeight * -lp, isSplit: true)
        }
        splits.sort { $0.score < $1.score || ($0.score == $1.score && $0.word < $1.word) }
        var alternatives = analysis.alternatives.compactMap { c -> Candidate? in
            guard let id = lm.wordID(c.word) else { return nil }
            let lp = logProb(id, ctx)
            return Candidate(word: c.word, display: c.display, channelCost: c.channelCost, logProb: lp,
                             score: c.channelCost + Self.lmWeight * -lp, isSplit: false)
        }
        alternatives.sort { $0.score < $1.score || ($0.score == $1.score && $0.word < $1.word) }
        return WordAnalysis(literalInVocabulary: analysis.literalInVocabulary, corrections: corrections, splits: splits,
                            completions: completions(prefix: typed, context: context, limit: completionLimit ?? self.completionLimit),
                            alternatives: alternatives)
    }

    /// Backoff ln P(id | context).
    func contextLogProb(id: LanguageModel.WordID, context: Context) -> Double {
        logProb(id, resolve(context))
    }

    /// The model's n-gram context for `context` (unknown words break it, as everywhere in the decoder). Callers that
    /// score many words in derived contexts (the joint two-word decision) resolve once and use the model directly.
    func ngramContext(_ context: Context) -> LanguageModel.NGramContext {
        resolve(context).ngram
    }

    /// Context-ranked completions of `prefix` (including `prefix` itself when it is a word): the most frequent words
    /// with that prefix plus the likeliest stored successors of the context (4-gram, trigram and bigram rows) in the
    /// prefix's id range, all scored by the full model.
    func completions(prefix: String, context: Context, limit: Int) -> [Completion] {
        guard limit > 0, let key = lm.lookupKey(for: prefix) else { return [] }
        let ctx = resolve(context)
        var pool: [Int: Double] = [:]
        for c in lm.completions(prefix: prefix, limit: max(12, limit * 3)) {
            pool[c.id] = logProb(c.id, ctx)
        }
        if ctx.rows.h1 >= 0 {
            let range = lm.idRange(prefix: key)
            for id in lm.successorCandidates(rows: ctx.rows, in: range, perRow: max(16, limit * 3))
            where pool[id] == nil && !lm.isOffensive(id: id) {
                pool[id] = logProb(id, ctx)
            }
        }
        return pool.sorted { $0.value > $1.value || ($0.value == $1.value && $0.key < $1.key) }
            .prefix(limit)
            .map { Completion(word: lm.key(of: $0.key), display: lm.displayForm(of: $0.key), logProb: $0.value) }
    }

    /// Next-word predictions (display forms), best first. A sentence start predicts from the model's <s> context;
    /// no context (after a comma, an unknown word) predicts nothing.
    func nextWords(context: Context, limit: Int) -> [String] {
        let ctx = resolve(context)
        guard ctx.rows.h1 >= 0 else { return [] }
        return lm.nextWordIDs(context: ctx.ngram, limit: limit).map { lm.displayForm(of: $0) }
    }

    // MARK: - Channel model

    private static let spaceNeighbours: Set<UInt8> = [0x63, 0x76, 0x62, 0x6E, 0x6D] // c v b n m

    /// Key centres in key-pitch units (row 1 indented 0.5, row 2 indented 1.5), matching the rendered layout.
    private static let keyCoords: [(Double, Double)] = {
        let rows: [(String, Double)] = [("qwertyuiop", 0), ("asdfghjkl", 0.5), ("zxcvbnm", 1.5)]
        var coords = [(Double, Double)](repeating: (0, 0), count: 26)
        for (r, (letters, indent)) in rows.enumerated() {
            for (c, ch) in letters.unicodeScalars.enumerated() {
                coords[Int(ch.value) - 0x61] = (indent + Double(c), Double(r))
            }
        }
        return coords
    }()

    static func keyDistance(_ a: UInt8, _ b: UInt8) -> Double? {
        guard a >= 0x61, a <= 0x7A, b >= 0x61, b <= 0x7A else { return nil }
        let p = keyCoords[Int(a) - 0x61], q = keyCoords[Int(b) - 0x61]
        return hypot(p.0 - q.0, p.1 - q.1)
    }

    static func adjacent(_ a: UInt8, _ b: UInt8) -> Bool {
        guard let d = keyDistance(a, b) else { return false }
        return d <= 1.45
    }

    /// Cost of reading typed key `typed` as `target`. With a real tap, the cost follows where the finger landed:
    /// a seam tap makes the neighbour nearly free, a dead-centre tap makes any substitution expensive.
    static func substitutionCost(typed: UInt8, target: UInt8, tap: [Character: Double]?, tapBest: Double?) -> Double {
        if let tap, let best = tapBest, !tap.isEmpty, target != 0x27 {
            let tc = Character(UnicodeScalar(target))
            let diff = max(0, best - (tap[tc] ?? (best - 12)))
            return typed == target ? min(0.30, 0.10 * diff) : min(1.65, 0.12 + 0.35 * diff)
        }
        if typed == target { return 0 }
        guard let dist = keyDistance(typed, target) else { return 1.40 }
        if dist <= 1.45 { return 0.40 + 0.15 * dist }
        if dist <= 2.35 { return 1.25 }
        return 1.65
    }
}
