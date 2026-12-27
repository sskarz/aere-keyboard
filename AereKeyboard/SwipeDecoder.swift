import CoreGraphics
import Foundation

/// SHARK2-style swipe ("slide to type") decoder, with the template matching, elastic alignment and corner
/// evidence of Hex's decoder (MIT) and Gboard's published gesture decoders. Comparison and benchmark:
/// docs/research/swipe-typing.md (`SwipeReplayTests`).
///
/// Pipeline:
/// 1. The gesture is converted to pitches (key pitch across, row pitch down, so a slip of half a key costs the
///    same either way), repeated points dropped, and resampled to `samples` equidistant points; its corners
///    (sharp turns) and, when touch times are given, its pauses are found (`evidence`).
/// 2. Candidates come from the language model's (first letter, last letter) index for every key near where
///    the finger went down (up to `maxStartKeys`) and lifted (up to `maxEndKeys`, wider: fingers overshoot).
///    A word survives only if every one of its keys lies within `nearRadius` of the path and its ideal path
///    (the polyline through its key centres, repeated letters collapsed: "good" is g-o-d) is about as long
///    as the gesture.
/// 3. A rough cost ranks all survivors — start/end key costs (a two-Gaussian mixture: a near miss costs much, a
///    far one no more than the shape can make up), the unigram, a rare-name cost, and how near the word's keys
///    lie to the path — and the best `prefilter` get the quick pass: point-by-point location distance, shape
///    distance (both paths centred and scaled to a unit box) and the context language model,
///    -ln P(word | prev2 prev1) (trigram → bigram → unigram backoff).
/// 4. The best `shortlist` are re-scored with dynamic time warping for location (follows a finger that hurries
///    and slows) and the corner/pause evidence: an edit distance where each turn or pause on the path must be
///    explained by a key of the word near it, in order. A straight stroke runs over the letters between its
///    ends, so this is what tells "tired" from "tied"; with times, a pause on r can too.
///
/// With `SwipeNetwork` (trained on people's real swipes) the same search runs with wider limits (`Parameters.withNetwork`),
/// and each word also costs -ln P(its keys | swipe) by the network. The geometry above stays in as a smaller share. Without
/// the network (not bundled, little memory, dictating) decoding is exactly the four steps above.
///
/// Names and the person's own words, which the dictionary lacks, take the same steps from a table beside it (`SwipeExtraWords`),
/// each with a fixed cost in place of the language model's.
///
/// Costs are in nats. Nothing is precomputed or cached between swipes; the mapped model is read in place.
/// Thread-safety: immutable apart from call-local scratch buffers, so `decode` can run on any queue.
final class SwipeDecoder: @unchecked Sendable {
    struct Candidate: Equatable {
        let word: String
        /// Higher is better (negated total cost in nats).
        let score: Float
    }

    /// Tuned on `SwipeReplayTests` dev sentences only (synthetic thumb swipes, 3 seeds); the held-out
    /// sentences are only reported. See docs/research/swipe-typing.md.
    struct Parameters: Equatable {
        var samples = 32
        /// Keys this many pitches from touch-down (lift) may start (end) the word: the nearest few.
        var startRadius: Float = 1.6
        var endRadius: Float = 2.1
        var maxStartKeys = 4
        var maxEndKeys = 7
        /// Every key of a word passes at most this far from the path (pitches).
        var nearRadius: Float = 1.4
        /// How much shorter or longer than the gesture a word's ideal path may be.
        var minLengthRatio: Float = 0.4
        var maxLengthRatio: Float = 1.8
        /// Touch-down / lift distance to the first / last key: a tight spread for most, a stray one for the rest.
        var startSigma: Float = 0.3
        var endSigma: Float = 0.35
        var startStraySigma: Float = 0.8
        var endStraySigma: Float = 0.9
        var stray: Float = 0.25
        /// Nats per mean squared pitch between the paths, and between their unit-box shapes.
        var locationWeight: Float = 20
        var shapeWeight: Float = 60
        /// Weight of -ln P(word | context).
        var lmWeight: Float = 1.15
        /// Extra nats for a rare word the dictionary knows only capitalised (a name or abbreviation: "Brad",
        /// "MMR"), as Hex's `nameCost`: a loose swipe of a common word must not type it. Rare = unigram
        /// ln P below `rareCasedLogProb` (about the 2,500th word); "I", "I'm", "Monday" stay free.
        var rareCasedCost: Float = 4
        var rareCasedLogProb: Float = -10
        /// The words beside the dictionary's (`SwipeExtraWords`) have no context: a cost in place of -ln P(word | context), weighted
        /// like it. One for the person's own, and for the bundled names one for the commonest and nats more for each nat a name
        /// is rarer. High enough that a loose swipe of an ordinary word doesn't type a name.
        var ownWordCost: Float = 14
        var nameCost: Float = 15
        var nameRarityWeight: Float = 1
        /// Nats off for the person's own names that the dictionary has; those don't pay `rareCasedCost` either.
        var knownNameBonus: Float = 0
        /// Nats per letter of the word (a length prior; negative favours longer words).
        var letterCost: Float = 0
        /// Words given the quick pass (the best by start / end, language model and key nearness), and of
        /// those the words re-scored with alignment and evidence.
        var prefilter = 400
        /// With the network, words this many nats behind the best so far are dropped: by the rough cost, and then while the
        /// network's cost adds up. Of the rest, so many get the quick pass, by everything but their shape.
        var roughMargin: Float = .infinity
        var networkMargin: Float = .infinity
        var networkPrefilter = 200
        var shortlist = 48
        /// Dynamic time warping band, as a share of the samples.
        var band: Float = 0.15
        /// Shortest path read as a swipe (pitches).
        var minimumLength: Float = 0.6

        // Corner / pause evidence (after Hex's `SwipeDecoder.Evidence`).
        var evidenceEnabled = true
        /// The path is read for turns and pauses every this many pitches.
        var evidenceStep: Float = 0.1
        /// A turn is the change of direction over this much path each side: none under `turnFrom` degrees,
        /// full from `turnFull`.
        var turnWindow: Float = 0.2
        var turnFrom: Float = 35
        var turnFull: Float = 120
        /// A pause is time per pitch over `dwellWindow` each side against the swipe's median: none under
        /// `dwellFrom` times the median, full from `dwellFull` (only when times are given).
        var dwellWindow: Float = 0.1
        var dwellFrom: Float = 1.3
        var dwellFull: Float = 4.0
        var evidenceFloor: Float = 0.1
        /// Of two turns nearer than this along the path only the stronger counts; none this near either end.
        var evidenceSpacing: Float = 0.8
        var evidenceGuard: Float = 0.7
        /// How far a key may lie from the turn it accounts for (spread, and the farthest).
        var evidenceSigma: Float = 0.35
        var evidenceReach: Float = 1.4
        /// Nats for a full-strength turn no key explains, a key the word goes straight through with no pause
        /// (timed paths only), and a key the word turns at without a turn there.
        var unexplainedCost: Float = 6
        var straightKeyCost: Float = 2.5
        var cornerKeyCost: Float = 1
        var straightAngle: Float = 20

        /// Share of the geometry's costs (start / end keys, location, shape, evidence) in the total, and the weight of the
        /// network's cost, when there is a network.
        var geometryShare: Float = 1
        var networkWeight: Float = 0

        /// For decoding with the network: a wider search, since the network tells the extra words apart. Tuned on the recorded
        /// swipes' dev split (`tools/train_swipe/bench.sh --try`), but for `rareCasedCost`: those sentences are full of names,
        /// and dev would have it at 1. Limits: the word is among the candidates for 99.6% of the dev swipes whose word we have.
        static let withNetwork: Parameters = {
            var p = Parameters()
            p.startRadius = 3
            p.endRadius = 3.4
            p.maxStartKeys = 10
            p.maxEndKeys = 15
            p.nearRadius = 2.4
            p.minLengthRatio = 0.3
            p.maxLengthRatio = 2.4
            p.prefilter = 3000
            p.roughMargin = 20
            p.networkMargin = 20
            p.lmWeight = 0.95
            p.letterCost = -0.6
            p.rareCasedCost = 2
            p.ownWordCost = 12
            p.nameCost = 13
            p.geometryShare = 0.3
            p.networkWeight = 1
            return p
        }()

        /// -ln of a point landing `squared` (pitches²) from a key centre under the two-spread mixture; 0 at
        /// the centre.
        func cost(_ squared: Float, sigma: Float, straySigma: Float) -> Float {
            let near = (1 - stray) / (sigma * sigma)
            let far = stray / (straySigma * straySigma)
            let density = near * exp(-squared / (2 * sigma * sigma)) + far * exp(-squared / (2 * straySigma * straySigma))
            return log((near + far) / max(density, .leastNormalMagnitude))
        }
    }

    /// Decodes are serialised off the main thread on this queue.
    static let queue = DispatchQueue(label: "keyboard.swipe-decoder", qos: .userInteractive)

    let model: LanguageModel
    let parameters: Parameters
    /// Reads the swipe when it can; `networkParameters` then replace `parameters`.
    let network: SwipeNetwork?
    let networkParameters: Parameters

    init(model: LanguageModel, parameters: Parameters = Parameters(), network: SwipeNetwork? = nil,
         networkParameters: Parameters = .withNetwork) {
        self.model = model
        self.parameters = parameters
        self.network = network
        self.networkParameters = networkParameters
    }

    /// Lazily-created decoder backed by the bundled language model.
    static let shared: SwipeDecoder? = LanguageModel.shared.map { SwipeDecoder(model: $0, network: .shared) }

    // MARK: - Tap vs swipe classification

    /// Rules from docs/keyboard-tech-approaches.md §1.3: within 500 ms of touch-down, travel ≥ 1 key width
    /// and average speed ≥ 0.10 pt/ms. Right after fast typing the distance threshold is raised to 3 key
    /// widths, decaying linearly to 1 key width over 450 ms. A slower drag still becomes a swipe once it has
    /// travelled more than `slowSwipeKeys` key widths (a slide-retarget goes to a neighbouring key, not across
    /// the keyboard; Hex has no time limit at all): deliberate, slow swipers otherwise typed the first letter.
    static let slowSwipeKeys: CGFloat = 2.0

    static func isSwipe(displacement: CGFloat, elapsed: TimeInterval, keyWidth: CGFloat,
                        sinceLastTap: TimeInterval = .infinity) -> Bool {
        guard keyWidth > 0, elapsed >= 0 else { return false }
        var thresholdKeys: CGFloat = 1.0
        if sinceLastTap >= 0, sinceLastTap < 0.45 {
            thresholdKeys = 1.0 + 2.0 * CGFloat(1 - sinceLastTap / 0.45)
        }
        // Strictly beyond one key: a slide-retarget onto the adjacent key's centre is still a tap.
        guard displacement > thresholdKeys * keyWidth else { return false }
        if elapsed <= 0.5 {
            let speedPtPerMs = displacement / CGFloat(max(elapsed * 1000, 1))
            if speedPtPerMs >= 0.10 { return true }
        }
        // Slow drags (past 500 ms, or under 0.10 pt/ms) stay taps (slide-retarget, AOSP's MAX_DETECT_TIME)
        // until they travel well beyond the neighbouring keys.
        return displacement > max(thresholdKeys, slowSwipeKeys) * keyWidth
    }

    // MARK: - Decode

    /// Where `decode` gets the network's reading: from its own network, or from `read` for several decoders at once.
    enum ReadingSource {
        case own
        case given(SwipeNetwork.Reading?)
    }

    /// A swipe and its keyboard in pitches: one key across, one row down.
    private struct Gesture {
        var x: [Float] = [], y: [Float] = []
        /// Empty without times.
        var times: [Double] = []
        var length: Float = 0
        /// a...z, NaN for a letter without a key.
        var keyX: [Float], keyY: [Float]

        var isTimed: Bool { times.count == x.count && (times.last ?? 0) - (times.first ?? 0) > 0.02 }
    }

    private static func gesture(path rawPath: [CGPoint], times: [TimeInterval]?, keyCenters: [Character: CGPoint], keyWidth: CGFloat) -> Gesture {
        // One key across and one row down. With q, w and a where QWERTY and QWERTZ have them, a's distance below q is the row
        // pitch and `keyWidth` (q to w) the key's; elsewhere both are measured from neighbouring keys. Elsewhere is AZERTY, and
        // any layout with rows under half a key apart: the landscape iPhone's at key height S (rows 36 pt, half a key 36.1),
        // where a row used to count as a whole key.
        let units: CGSize = {
            if let q = keyCenters["q"], let w = keyCenters["w"], let a = keyCenters["a"], abs(w.y - q.y) < 4, a.y - q.y > keyWidth * 0.5 {
                return CGSize(width: keyWidth, height: a.y - q.y)
            }
            return SwipePlane.pitches(of: keyCenters) ?? CGSize(width: keyWidth, height: keyWidth)
        }()
        let unitX = Float(units.width), unitY = Float(units.height)

        // Key centres in pitches, indexed a=0...z=25.
        var kx = [Float](repeating: .nan, count: 26), ky = [Float](repeating: .nan, count: 26)
        for (ch, pt) in keyCenters {
            guard let a = ch.asciiValue, a >= 97, a <= 122 else { continue }
            kx[Int(a - 97)] = Float(pt.x) / unitX
            ky[Int(a - 97)] = Float(pt.y) / unitY
        }

        // Gesture in pitches, repeated points dropped (a still finger's time goes to the next point).
        let useTimes = times?.count == rawPath.count ? times : nil
        var gx = [Float](), gy = [Float](), gt = [Double]()
        gx.reserveCapacity(rawPath.count); gy.reserveCapacity(rawPath.count)
        var gestureLength: Float = 0
        for (i, pt) in rawPath.enumerated() {
            let x = Float(pt.x) / unitX, y = Float(pt.y) / unitY
            if let lx = gx.last, let ly = gy.last {
                let step = ((x - lx) * (x - lx) + (y - ly) * (y - ly)).squareRoot()
                if step <= 1e-4 { continue }
                gestureLength += step
            }
            gx.append(x); gy.append(y)
            if let useTimes { gt.append(max(useTimes[i], gt.last ?? useTimes[i])) }
        }
        return Gesture(x: gx, y: gy, times: gt, length: gestureLength, keyX: kx, keyY: ky)
    }

    private static func read(_ gesture: Gesture, with network: SwipeNetwork?) -> SwipeNetwork.Reading? {
        network?.read(x: gesture.x, y: gesture.y, times: gesture.isTimed ? gesture.times : nil, keyX: gesture.keyX, keyY: gesture.keyY)
    }

    /// The network's reading of a swipe, nil without one. Two decoders whose scores are compared must both get this one
    /// (`ReadingSource.given`): with and without the network the scores are on different scales.
    func read(path: [CGPoint], times: [TimeInterval]? = nil, keyCenters: [Character: CGPoint], keyWidth: CGFloat) -> SwipeNetwork.Reading? {
        guard network != nil, path.count >= 2, keyWidth > 0 else { return nil }
        return Self.read(Self.gesture(path: path, times: times, keyCenters: keyCenters, keyWidth: keyWidth), with: network)
    }

    /// - Parameters:
    ///   - path: raw touch points in view coordinates.
    ///   - times: optional `UITouch.timestamp` of each point; pauses then count as evidence.
    ///   - keyCenters: centres of letter keys (lowercase a-z) in the same coordinates.
    ///   - keyWidth: letter key pitch in points, from q to w (measured from the centres where a layout has them in different rows).
    ///   - words: names and the person's own words. Without any, only the dictionary's words are read, exactly as before.
    func decode(path rawPath: [CGPoint], times: [TimeInterval]? = nil, keyCenters: [Character: CGPoint],
                keyWidth: CGFloat, prev2: String? = nil, prev1: String? = nil, atSentenceStart: Bool = false,
                limit: Int = 3, reading source: ReadingSource = .own, extra words: SwipeExtraWords? = nil) -> [Candidate] {
        var p = parameters
        guard rawPath.count >= 2, keyWidth > 0, limit > 0, p.samples >= 4 else { return [] }
        let n = p.samples
        let gesture = Self.gesture(path: rawPath, times: times, keyCenters: keyCenters, keyWidth: keyWidth)
        let kx = gesture.keyX, ky = gesture.keyY, gx = gesture.x, gy = gesture.y, gt = gesture.times, gestureLength = gesture.length
        guard gx.count >= 2, gestureLength >= p.minimumLength else { return [] }
        let timed = gesture.isTimed
        let reading: SwipeNetwork.Reading?
        switch source {
        case .own: reading = Self.read(gesture, with: network)
        case .given(let given): reading = given
        }
        if reading != nil { p = networkParameters }
        var sx = [Float](repeating: 0, count: n), sy = [Float](repeating: 0, count: n)
        Self.resample(gx, gy, count: gx.count, length: gestureLength, into: &sx, &sy)
        var shx = sx, shy = sy
        Self.normaliseShape(&shx, &shy)
        let evidence = p.evidenceEnabled
            ? Self.evidence(gx, gy, times: timed ? gt : nil, length: gestureLength, parameters: p) : []

        // How near the path passes each key (pitches), and the start / end key costs.
        // (Against at most 64 evenly spaced points of the path: a dense 120 Hz path adds nothing but time.)
        var nx = gx, ny = gy
        if gx.count > 64 {
            nx = [Float](repeating: 0, count: 64); ny = nx
            Self.resample(gx, gy, count: gx.count, length: gestureLength, into: &nx, &ny)
        }
        var near = [Float](repeating: .infinity, count: 26)
        for k in 0..<26 where !kx[k].isNaN { near[k] = Self.distance(kx[k], ky[k], toPolylineX: nx, ny) }
        var startCost = [Float](repeating: .infinity, count: 26)
        var endCost = [Float](repeating: .infinity, count: 26)
        let starts = Self.nearestKeys(to: (gx[0], gy[0]), kx: kx, ky: ky, radius: p.startRadius, limit: p.maxStartKeys)
        let ends = Self.nearestKeys(to: (gx[gx.count - 1], gy[gy.count - 1]), kx: kx, ky: ky,
                                    radius: p.endRadius, limit: p.maxEndKeys)
        for (k, d2) in starts { startCost[k] = p.cost(d2, sigma: p.startSigma, straySigma: p.startStraySigma) }
        for (k, d2) in ends { endCost[k] = p.cost(d2, sigma: p.endSigma, straySigma: p.endStraySigma) }

        let prev1ID = prev1.flatMap { model.wordID($0.lowercased()) }
        let prev2ID = prev2.flatMap { model.wordID($0.lowercased()) }
        let contextStart = atSentenceStart || prev1 == nil

        // 1. Collect every word that starts / ends on a candidate key, keeps near the path and is about as long,
        //    with a rough cost: start / end keys, language model, and how near its keys lie to the path.
        var ids = [Int](), letterCounts = [Int](), lms = [Float](), rares = [Float](), lengths = [Float](), rough = [Float]()
        var offsets = [Int](), sequence = [Int]()
        ids.reserveCapacity(1024); lms.reserveCapacity(1024); lengths.reserveCapacity(1024)
        rough.reserveCapacity(1024); letterCounts.reserveCapacity(1024); rares.reserveCapacity(1024)
        offsets.reserveCapacity(1025); sequence.reserveCapacity(6144)
        offsets.append(0)
        let minLen = p.minLengthRatio * gestureLength, maxLen = p.maxLengthRatio * gestureLength
        let known = words?.known ?? [:], knownNameBonus = p.knownNameBonus
        let rareCasedCost = p.rareCasedCost, rareCasedLogProb = p.rareCasedLogProb, lmWeight = p.lmWeight
        let unicode = model.keysAreUnicode
        let nearRadius = p.nearRadius, letterCost = p.letterCost
        // The geometry's share is folded into its weights, and the network's terms are added last as zeros without one: the
        // sums then round exactly as they did before there was a network.
        let geometryShare = p.geometryShare, networkWeight = p.networkWeight
        let locationWeight = geometryShare * p.locationWeight, shapeWeight = geometryShare * p.shapeWeight
        // Hot loop over thousands of words: raw buffers and scalar captures keep it cheap even unoptimised.
        let seq = UnsafeMutablePointer<Int>.allocate(capacity: 48)
        let nearP = UnsafeMutablePointer<Float>.allocate(capacity: 26)
        let kxP = UnsafeMutablePointer<Float>.allocate(capacity: 26), kyP = UnsafeMutablePointer<Float>.allocate(capacity: 26)
        // The network's cost of each key at the step that fits it best (0 without a network).
        let bestP = UnsafeMutablePointer<Float>.allocate(capacity: 26)
        defer { seq.deallocate(); nearP.deallocate(); kxP.deallocate(); kyP.deallocate(); bestP.deallocate() }
        for k in 0..<26 { nearP[k] = near[k]; kxP[k] = kx[k]; kyP[k] = ky[k]; bestP[k] = reading?.keyCosts[k] ?? 0 }

        var bestRough = Float.infinity
        let roughMargin = reading == nil ? .infinity : p.roughMargin
        for (f, _) in starts {
            let fc = Character(UnicodeScalar(UInt8(97 + f)))
            for (l, _) in ends {
                let lc = Character(UnicodeScalar(UInt8(97 + l)))
                let fixed = geometryShare * (startCost[f] + endCost[l])
                model.forEachCandidate(first: fc, last: lc, lengthRange: 1...40) { id, letters in
                    // Keys of the word, repeats collapsed; every key near the path.
                    let packed: (count: Int, squares: Float) = model.withKeyBytes(of: id) { bytes in
                        var c = 0, last = -1
                        var squares: Float = 0
                        var index = 0
                        while index < bytes.count {
                            var b = bytes[index]
                            index += 1
                            if b == 39 { continue } // apostrophe: no key
                            if unicode {
                                // Unicode keys: an accented letter is its plain letter's key; a hyphen has none.
                                if b == 45 { continue }
                                if b >= 0xC2, index < bytes.count, let letter = FoldedText.trieLetter(lead: b, cont: bytes[index]) {
                                    b = letter
                                    index += 1
                                }
                            }
                            if b < 97 || b > 122 { return (0, 0) }
                            let k = Int(b &- 97)
                            if k == last { continue }
                            let d = nearP[k]
                            if d > nearRadius || c >= 48 { return (0, 0) }
                            squares += d * d
                            seq[c] = k; c += 1; last = k
                        }
                        return (c, squares)
                    }
                    let count = packed.count
                    guard count >= 1 else { return }
                    var length: Float = 0
                    var keyCost = bestP[seq[0]]
                    var i = 1
                    while i < count {
                        let dx = kxP[seq[i]] - kxP[seq[i - 1]], dy = kyP[seq[i]] - kyP[seq[i - 1]]
                        length += (dx * dx + dy * dy).squareRoot()
                        keyCost += bestP[seq[i]]
                        i += 1
                    }
                    if count >= 2 && (length < minLen || length > maxLen) { return }
                    if count == 1 && gestureLength > 1.5 { return }
                    // Unigram here (one array read); the context model only for the prefiltered few.
                    let unigram = model.logFrequency(id: id)
                    var extra: Float = 0
                    if (rareCasedCost > 0 && unigram < rareCasedLogProb) || knownNameBonus != 0, model.hasCasedDisplayForm(id: id) {
                        if !known.isEmpty, known[id] != nil {
                            extra = -knownNameBonus
                        } else if unigram < rareCasedLogProb {
                            extra = rareCasedCost
                        }
                    }
                    let cost = fixed - lmWeight * unigram + extra + letterCost * Float(letters)
                        + locationWeight * packed.squares / Float(count) + networkWeight * keyCost
                    if cost > bestRough + roughMargin { return }
                    if cost < bestRough { bestRough = cost }
                    ids.append(id); letterCounts.append(letters); lms.append(0); rares.append(extra); lengths.append(length)
                    rough.append(cost)
                    for j in 0..<count { sequence.append(seq[j]) }
                    offsets.append(sequence.count)
                }
            }
        }
        // The words beside the dictionary's, the same way. Their ids go on after its last one: the person's own, then the names.
        let ownID = model.vocabularySize, nameID = ownID + (words?.own?.count ?? 0)
        // Their costs in place of the language model's, in the order they are found.
        var extraCosts: [Float] = []
        let firstExtra = ids.count
        for (table, base, commonest, rarityWeight) in [(words?.own, ownID, p.ownWordCost, 1),
                                                       (words?.names, nameID, p.nameCost, p.nameRarityWeight)] {
            guard let table else { continue }
            for (f, _) in starts {
                for (l, _) in ends {
                    let fixed = geometryShare * (startCost[f] + endCost[l])
                    table.forEach(first: f, last: l) { index, bytes, letters in
                        var count = 0, last = -1, i = 0
                        var squares: Float = 0
                        while i < letters {
                            let k = Int(bytes[i]) - 97
                            i += 1
                            if k == last { continue }
                            let d = nearP[k]
                            if d > nearRadius || count >= 48 { return }
                            squares += d * d
                            seq[count] = k; count += 1; last = k
                        }
                        guard count >= 1 else { return }
                        var length: Float = 0
                        var keyCost = bestP[seq[0]]
                        i = 1
                        while i < count {
                            let dx = kxP[seq[i]] - kxP[seq[i - 1]], dy = kyP[seq[i]] - kyP[seq[i - 1]]
                            length += (dx * dx + dy * dy).squareRoot()
                            keyCost += bestP[seq[i]]
                            i += 1
                        }
                        if count >= 2 ? (length < minLen || length > maxLen) : gestureLength > 1.5 { return }
                        let wordCost = commonest + rarityWeight * table.rarity(index)
                        let cost = fixed + lmWeight * wordCost + letterCost * Float(letters)
                            + locationWeight * squares / Float(count) + networkWeight * keyCost
                        if cost > bestRough + roughMargin { return }
                        if cost < bestRough { bestRough = cost }
                        extraCosts.append(wordCost)
                        ids.append(base + index); letterCounts.append(letters); lms.append(0); rares.append(0); lengths.append(length)
                        rough.append(cost)
                        for j in 0..<count { sequence.append(seq[j]) }
                        offsets.append(sequence.count)
                    }
                }
            }
        }
        guard !ids.isEmpty else { return [] }

        // 2. Quick pass (point-by-point location + shape) over the best `prefilter` by rough cost.
        var pool: [Int]
        if ids.count > p.prefilter {
            pool = Self.bestIndices(rough, count: p.prefilter)
        } else {
            pool = Array(ids.indices)
        }
        // Context language model for the pool: -ln P(word | prev2 prev1).
        for c in pool {
            if c >= firstExtra { lms[c] = extraCosts[c - firstExtra]; continue }
            lms[c] = -model.contextLogProb(prev2ID: prev2ID, prev1ID: prev1ID, atSentenceStart: contextStart,
                                            wordID: ids[c])
        }
        var networkCosts = [Float](repeating: 0, count: reading == nil ? 0 : ids.count)
        // Scratch for the template passes (raw buffers: these loops run ~50k times per swipe).
        let scratch = UnsafeMutablePointer<Float>.allocate(capacity: 6 * n + 96 + 2 * (n + 1))
        defer { scratch.deallocate() }
        let sxP = scratch, syP = scratch + n, shxP = scratch + 2 * n, shyP = scratch + 3 * n
        let ixP = scratch + 4 * n, iyP = scratch + 5 * n, vxP = scratch + 6 * n, vyP = vxP + 48
        let rowA = vyP + 48, rowB = rowA + n + 1
        for i in 0..<n { sxP[i] = sx[i]; syP[i] = sy[i]; shxP[i] = shx[i]; shyP[i] = shy[i] }
        func template(_ c: Int) -> Int {
            let from = offsets[c], to = offsets[c + 1]
            for v in from..<to { vxP[v - from] = kxP[sequence[v]]; vyP[v - from] = kyP[sequence[v]] }
            Self.resample(vxP, vyP, count: to - from, length: lengths[c], into: ixP, iyP, samples: n)
            return to - from
        }
        func fixedCost(_ c: Int) -> Float {
            p.geometryShare * (startCost[sequence[offsets[c]]] + endCost[sequence[offsets[c + 1] - 1]])
                + lmWeight * lms[c] + rares[c] + p.letterCost * Float(letterCounts[c])
                + (networkCosts.isEmpty ? 0 : networkCosts[c])
        }
        // The network's cost of each word in the pool, over every way to spread its keys along the swipe.
        if let reading {
            let states = UnsafeMutablePointer<Double>.allocate(capacity: 2 * 48 + 1)
            defer { states.deallocate() }
            var best = Float.infinity
            reading.probabilities.withUnsafeBufferPointer { probabilities in
                sequence.withUnsafeBufferPointer { keys in
                    // The best by rough cost first: the others are then measured against a good word from the start.
                    if let first = pool.indices.min(by: { rough[pool[$0]] < rough[pool[$1]] }) { pool.swapAt(0, first) }
                    for c in pool {
                        let others = fixedCost(c)
                        let most = p.networkWeight > 0 ? (best + p.networkMargin - others) / p.networkWeight : .infinity
                        let cost = p.networkWeight * SwipeNetwork.Reading.cost(
                            probabilities.baseAddress!, keys: keys.baseAddress! + offsets[c], count: offsets[c + 1] - offsets[c], scratch: states,
                            most: most)
                        networkCosts[c] = cost
                        best = min(best, others + cost)
                    }
                }
            }
            if pool.count > p.networkPrefilter {
                pool = Self.bestIndices(pool.map { fixedCost($0) }, count: p.networkPrefilter).map { pool[$0] }
            }
        }
        var quick: [(c: Int, cost: Float)] = []
        quick.reserveCapacity(pool.count)
        for c in pool {
            _ = template(c)
            let loc = Self.meanSquaredDistance(ixP, iyP, sxP, syP, n)
            quick.append((c, fixedCost(c) + locationWeight * loc + shapeWeight * Self.shapeDistance(shxP, shyP, ixP, iyP, n)))
        }
        quick.sort { $0.cost < $1.cost || ($0.cost == $1.cost && $0.c < $1.c) }

        // 3. Aligned pass: DTW location + corner / pause evidence for the shortlist.
        let bandWidth = max(1, Int(p.band * Float(n)))
        var evA = [Float](repeating: 0, count: evidence.count + 1), evB = evA
        var final: [(id: Int, cost: Float)] = []
        final.reserveCapacity(min(quick.count, max(limit, p.shortlist)))
        for (c, _) in quick.prefix(max(limit, p.shortlist)) {
            let m = template(c)
            let loc = Self.warpedDistance(sxP, syP, ixP, iyP, n, band: bandWidth, rowA: rowA, rowB: rowB)
            let shape = Self.shapeDistance(shxP, shyP, ixP, iyP, n)
            var ev: Float = 0
            if p.evidenceEnabled {
                ev = Self.evidenceCost(vxP, vyP, count: m, evidence: evidence, timed: timed, parameters: p,
                                       rowA: &evA, rowB: &evB)
            }
            final.append((ids[c], fixedCost(c) + locationWeight * loc + shapeWeight * shape + geometryShare * ev))
        }
        final.sort { $0.cost < $1.cost || ($0.cost == $1.cost && $0.id < $1.id) }

        var out: [Candidate] = []
        var seen = Set<String>()
        for entry in final {
            let word: String
            if entry.id >= nameID { word = words?.names?.written(entry.id - nameID) ?? "" }
            else if entry.id >= ownID { word = words?.own?.written(entry.id - ownID) ?? "" }
            else { word = known[entry.id] ?? model.displayForm(of: entry.id) }
            if seen.insert(word.lowercased()).inserted {
                out.append(Candidate(word: word, score: -entry.cost))
                if out.count >= limit { break }
            }
        }
        return out
    }

    /// Indices of the `count` smallest values (ties by index), in index order, without sorting all of them:
    /// a 64-bin histogram finds the threshold bin, and only that bin is sorted.
    static func bestIndices(_ values: [Float], count: Int) -> [Int] {
        guard values.count > count else { return Array(values.indices) }
        var lo = Float.infinity, hi = -Float.infinity
        for v in values where v.isFinite { lo = min(lo, v); hi = max(hi, v) }
        guard lo < hi else { return Array(values.indices.prefix(count)) }
        let bins = 64
        let scale = Float(bins) / (hi - lo) * 0.999_9
        var histogram = [Int](repeating: 0, count: bins + 1)
        for v in values { histogram[v.isFinite ? Int((v - lo) * scale) : bins] += 1 }
        var cut = 0, below = 0
        while cut < bins && below + histogram[cut] < count { below += histogram[cut]; cut += 1 }
        // Everything in bins < cut is in; from bin `cut`, the smallest `count - below`.
        var edge: [(Float, Int)] = []
        var out: [Int] = []
        out.reserveCapacity(count)
        for (i, v) in values.enumerated() {
            let b = v.isFinite ? Int((v - lo) * scale) : bins
            if b < cut { out.append(i) } else if b == cut { edge.append((v, i)) }
        }
        edge.sort { $0.0 < $1.0 || ($0.0 == $1.0 && $0.1 < $1.1) }
        for e in edge.prefix(count - below) { out.append(e.1) }
        out.sort()
        return out
    }

    // MARK: - Evidence (turns and pauses)

    struct Evidence: Equatable {
        var x: Float
        var y: Float
        var strength: Float
    }

    /// The path's turns (and, with times, pauses), in order along it, strongest kept at least
    /// `evidenceSpacing` apart, none within `evidenceGuard` of either end (the first and last keys explain those).
    static func evidence(_ gx: [Float], _ gy: [Float], times: [Double]?, length: Float, parameters p: Parameters) -> [Evidence] {
        let count = Int(length / p.evidenceStep) + 1
        guard count >= 5 else { return [] }
        var px = [Float](repeating: 0, count: count), py = [Float](repeating: 0, count: count)
        resample(gx, gy, count: gx.count, length: length, into: &px, &py)
        let step = length / Float(count - 1)
        var score = [Float](repeating: 0, count: count)
        let k = max(1, Int((p.turnWindow / step).rounded()))
        if count > 2 * k {
            for i in k..<(count - k) {
                let ax = px[i] - px[i - k], ay = py[i] - py[i - k]
                let bx = px[i + k] - px[i], by = py[i + k] - py[i]
                let angle = atan2(abs(ax * by - ay * bx), ax * bx + ay * by) * 180 / .pi
                score[i] = min(1, max(0, (angle - p.turnFrom) / (p.turnFull - p.turnFrom)))
            }
        }
        let guardCount = Int((p.evidenceGuard / step).rounded(.up))
        guard count > 2 * guardCount + 1 else { return [] }
        if let times {
            // Time at each resampled point, interpolated along the raw path.
            var at = [Double](repeating: 0, count: count)
            var segment = 0
            var walked: Float = 0
            var span = hypot(gx[1] - gx[0], gy[1] - gy[0])
            for i in 0..<count {
                let target = step * Float(i)
                while walked + span < target, segment < gx.count - 2 {
                    walked += span
                    segment += 1
                    span = hypot(gx[segment + 1] - gx[segment], gy[segment + 1] - gy[segment])
                }
                let t = span > 0 ? Double(min(1, max(0, (target - walked) / span))) : 0
                at[i] = times[segment] + t * (times[min(segment + 1, gx.count - 1)] - times[segment])
            }
            let w = max(1, Int((p.dwellWindow / step).rounded()))
            var perPitch = [Double](repeating: 0, count: count)
            for i in 0..<count {
                let lo = max(0, i - w), hi = min(count - 1, i + w)
                perPitch[i] = (at[hi] - at[lo]) / Double(step * Float(hi - lo))
            }
            var middle = Array(perPitch[guardCount..<(count - guardCount)])
            middle.sort()
            let median = middle[middle.count / 2]
            if median > 0 {
                let from = log(Double(p.dwellFrom)), full = log(Double(p.dwellFull))
                for i in guardCount..<(count - guardCount) where perPitch[i] > 0 {
                    let dwell = Float(min(1, max(0, (log(perPitch[i] / median) - from) / (full - from))))
                    score[i] = max(score[i], dwell)
                }
            }
        }
        let spacing = max(1, Int((p.evidenceSpacing / step).rounded()))
        var order = Array(guardCount..<(count - guardCount)).filter { score[$0] >= p.evidenceFloor }
        order.sort { score[$0] != score[$1] ? score[$0] > score[$1] : $0 < $1 }
        var taken: [Int] = []
        for i in order where taken.allSatisfy({ abs($0 - i) >= spacing }) { taken.append(i) }
        taken.sort()
        return taken.map { Evidence(x: px[$0], y: py[$0], strength: score[$0]) }
    }

    /// Nats for how well a word's keys (`kx/ky[0..<m]`) account for the path's turns and pauses, in order: an
    /// edit distance where a key explains the evidence near it, unexplained evidence costs by its strength, and
    /// an interior key with none costs `cornerKeyCost` where the word turns (`straightKeyCost` where it goes
    /// straight on, timed paths only).
    static func evidenceCost(_ kx: UnsafePointer<Float>, _ ky: UnsafePointer<Float>, count m: Int, evidence: [Evidence], timed: Bool,
                             parameters p: Parameters, rowA: inout [Float], rowB: inout [Float]) -> Float {
        let n = evidence.count
        guard m >= 2 else { return 0 }
        let reach = p.evidenceReach * p.evidenceReach
        let spread = 2 * p.evidenceSigma * p.evidenceSigma
        let straight = cos(p.straightAngle * .pi / 180)
        func missing(_ i: Int) -> Float {
            guard i > 0, i < m - 1 else { return 0 }
            let ax = kx[i] - kx[i - 1], ay = ky[i] - ky[i - 1]
            let bx = kx[i + 1] - kx[i], by = ky[i + 1] - ky[i]
            let la = (ax * ax + ay * ay).squareRoot(), lb = (bx * bx + by * by).squareRoot()
            guard la > 1e-6, lb > 1e-6 else { return 0 }
            let goesStraight = (ax * bx + ay * by) / (la * lb) >= straight
            return goesStraight ? (timed ? p.straightKeyCost : 0) : p.cornerKeyCost
        }
        func accounts(_ i: Int, _ j: Int) -> Float {
            let dx = kx[i] - evidence[j].x, dy = ky[i] - evidence[j].y
            let d = dx * dx + dy * dy
            return d <= reach ? d / spread : .infinity
        }
        func unexplained(_ j: Int) -> Float { p.unexplainedCost * evidence[j].strength }
        rowA[0] = 0
        for j in 0..<n { rowA[j + 1] = rowA[j] + min(unexplained(j), accounts(0, j)) }
        for i in 1..<m {
            let skip = missing(i)
            rowB[0] = rowA[0] + skip
            for j in 0..<n {
                let nearCost = accounts(i, j)
                var best = rowA[j + 1] + skip
                best = min(best, rowA[j] + nearCost)
                best = min(best, rowB[j] + min(unexplained(j), nearCost))
                rowB[j + 1] = best
            }
            swap(&rowA, &rowB)
        }
        return rowA[n]
    }

    // MARK: - Geometry helpers (pitches)

    /// Keys within `radius` of `p`, nearest first, at most `limit`, with squared distances; the nearest two
    /// however far.
    private static func nearestKeys(to p: (Float, Float), kx: [Float], ky: [Float], radius: Float, limit: Int) -> [(Int, Float)] {
        var d: [(Int, Float)] = []
        for k in 0..<26 where !kx[k].isNaN {
            let dx = kx[k] - p.0, dy = ky[k] - p.1
            d.append((k, dx * dx + dy * dy))
        }
        d.sort { $0.1 < $1.1 }
        var found = Array(d.prefix(limit).filter { $0.1 <= radius * radius })
        if found.count < 2 { found = Array(d.prefix(min(2, limit))) }
        return found
    }

    static func distance(_ x: Float, _ y: Float, toPolylineX xs: [Float], _ ys: [Float]) -> Float {
        var best = Float.infinity
        for i in 1..<xs.count {
            let ax = xs[i - 1], ay = ys[i - 1]
            let dx = xs[i] - ax, dy = ys[i] - ay
            let span = dx * dx + dy * dy
            var t = span > 0 ? ((x - ax) * dx + (y - ay) * dy) / span : 0
            t = min(1, max(0, t))
            let ex = ax + t * dx - x, ey = ay + t * dy - y
            best = min(best, ex * ex + ey * ey)
        }
        return best.squareRoot()
    }

    /// Resamples the first `count` points of a polyline (`length` long) into `samples` points equally spaced
    /// along it, first and last included.
    static func resample(_ xs: UnsafePointer<Float>, _ ys: UnsafePointer<Float>, count: Int, length: Float,
                         into outX: UnsafeMutablePointer<Float>, _ outY: UnsafeMutablePointer<Float>, samples: Int) {
        if count <= 1 || length <= 1e-6 {
            for i in 0..<samples { outX[i] = xs[0]; outY[i] = ys[0] }
            return
        }
        outX[0] = xs[0]; outY[0] = ys[0]
        outX[samples - 1] = xs[count - 1]; outY[samples - 1] = ys[count - 1]
        guard samples > 2 else { return }
        let step = length / Float(samples - 1)
        var segment = 0
        var walked: Float = 0
        var dx = xs[1] - xs[0], dy = ys[1] - ys[0]
        var span = (dx * dx + dy * dy).squareRoot()
        var i = 1
        while i < samples - 1 {
            let target = step * Float(i)
            while walked + span < target, segment < count - 2 {
                walked += span
                segment += 1
                dx = xs[segment + 1] - xs[segment]; dy = ys[segment + 1] - ys[segment]
                span = (dx * dx + dy * dy).squareRoot()
            }
            var t = span > 0 ? (target - walked) / span : 0
            t = t < 0 ? 0 : (t > 1 ? 1 : t)
            outX[i] = xs[segment] + t * dx
            outY[i] = ys[segment] + t * dy
            i += 1
        }
    }

    static func resample(_ xs: [Float], _ ys: [Float], count: Int, length: Float,
                         into outX: inout [Float], _ outY: inout [Float]) {
        let samples = outX.count
        outX.withUnsafeMutableBufferPointer { ox in
            outY.withUnsafeMutableBufferPointer { oy in
                resample(xs, ys, count: count, length: length, into: ox.baseAddress!, oy.baseAddress!, samples: samples)
            }
        }
    }

    /// Centres on the centroid and scales so the bounding box's longest side is 1.
    static func normaliseShape(_ xs: inout [Float], _ ys: inout [Float]) {
        let (cx, cy, scale) = frame(xs, ys, xs.count)
        for i in 0..<xs.count {
            xs[i] = (xs[i] - cx) * scale
            ys[i] = (ys[i] - cy) * scale
        }
    }

    private static func frame(_ xs: UnsafePointer<Float>, _ ys: UnsafePointer<Float>, _ n: Int) -> (Float, Float, Float) {
        var minX = Float.greatestFiniteMagnitude, maxX = -Float.greatestFiniteMagnitude
        var minY = Float.greatestFiniteMagnitude, maxY = -Float.greatestFiniteMagnitude
        var cx: Float = 0, cy: Float = 0
        var i = 0
        while i < n {
            let x = xs[i], y = ys[i]
            if x < minX { minX = x }
            if x > maxX { maxX = x }
            if y < minY { minY = y }
            if y > maxY { maxY = y }
            cx += x; cy += y
            i += 1
        }
        let side = max(maxX - minX, maxY - minY)
        return (cx / Float(n), cy / Float(n), side > 1e-6 ? 1 / side : 1)
    }

    /// Mean squared distance between the gesture's unit-box shape and the template's (normalised here).
    private static func shapeDistance(_ shx: UnsafePointer<Float>, _ shy: UnsafePointer<Float>,
                                      _ tx: UnsafePointer<Float>, _ ty: UnsafePointer<Float>, _ n: Int) -> Float {
        let (cx, cy, scale) = frame(tx, ty, n)
        var total: Float = 0
        var i = 0
        while i < n {
            let dx = shx[i] - (tx[i] - cx) * scale, dy = shy[i] - (ty[i] - cy) * scale
            total += dx * dx + dy * dy
            i += 1
        }
        return total / Float(n)
    }

    private static func meanSquaredDistance(_ ax: UnsafePointer<Float>, _ ay: UnsafePointer<Float>,
                                            _ bx: UnsafePointer<Float>, _ by: UnsafePointer<Float>, _ n: Int) -> Float {
        var total: Float = 0
        var i = 0
        while i < n {
            let dx = ax[i] - bx[i], dy = ay[i] - by[i]
            total += dx * dx + dy * dy
            i += 1
        }
        return total / Float(n)
    }

    /// Dynamic time warping of two equally long point lists within a band, symmetric steps (a diagonal step
    /// counts twice), as a mean squared distance. `rowA`/`rowB` hold `n + 1` floats each.
    private static func warpedDistance(_ ax: UnsafePointer<Float>, _ ay: UnsafePointer<Float>,
                                       _ bx: UnsafePointer<Float>, _ by: UnsafePointer<Float>, _ n: Int, band: Int,
                                       rowA: UnsafeMutablePointer<Float>, rowB: UnsafeMutablePointer<Float>) -> Float {
        var prev = rowA, cur = rowB
        let inf = Float.infinity
        var j = 0
        while j < n { prev[j] = inf; cur[j] = inf; j += 1 }
        var i = 0
        while i < n {
            let lo = max(0, i - band), hi = min(n - 1, i + band)
            if lo > 0 { cur[lo - 1] = inf }
            j = lo
            while j <= hi {
                let dx = ax[i] - bx[j], dy = ay[i] - by[j]
                let c = dx * dx + dy * dy
                var best: Float = i == 0 && j == 0 ? 2 * c : inf
                if i > 0 && j > 0 { let v = prev[j - 1] + 2 * c; if v < best { best = v } }
                if i > 0 { let v = prev[j] + c; if v < best { best = v } }
                if j > 0 { let v = cur[j - 1] + c; if v < best { best = v } }
                cur[j] = best
                j += 1
            }
            if hi + 1 < n { cur[hi + 1] = inf }
            swap(&prev, &cur)
            i += 1
        }
        return prev[n - 1] / Float(2 * n)
    }
}
