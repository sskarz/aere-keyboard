import UIKit
import XCTest

/// Typing replay benchmark (methodology after Hex's TypingReplayTests, MIT): synthetic thumb taps for every
/// letter of real sentences, driven through the REAL path a touch takes — grid hit-testing with the
/// probabilistic seam bias → per-tap spatial likelihoods → `KeyboardViewModel` (autocorrect on space,
/// retroactive fixes) — and scored against the intended text.
///
/// Thumb model (documented assumption, no measured data yet): each tap lands at the key centre shifted
/// `offsetY` row pitches down and `inward` pitches toward the keyboard's middle, plus Gaussian noise of
/// `sigmaX`/`sigmaY` (key pitch / row pitch). 2% of spaces are missed. Seeds are fixed, so runs are repeatable.
///
/// Metrics: word error rate after autocorrect (WER), the raw-key WER (nearest key, no correction) as the
/// floor, false corrections (a word whose taps already spelled it right, changed into something else), and
/// the average decode time of a space tap.
@MainActor
final class TypingReplayTests: XCTestCase {
    struct ThumbModel {
        var sigmaX = 0.27
        var sigmaY = 0.26
        var offsetY = 0.10
        var inward = 0.05
        var missedSpace = 0.02
        /// Extra systematic offset applied to every tap (for the learned-offsets experiment), in pitches.
        var userBiasX = 0.0
        var userBiasY = 0.0
        /// For finding where errors come from (`testWhereErrorsComeFrom`): 0 makes every letter, or every space, land where
        /// it was aimed. The random draws stay the same.
        var letterScatter = 1.0
        var spaceScatter = 1.0
        /// Edit noise on top of the substitution-only thumb (off by default, so the gated sets are unchanged).
        var edits = EditNoise()
    }

    /// Per-character edit noise applied to the intended letters before they are tapped, plus a "burst" mode that
    /// forces 2–3 adjacent typo words in a sentence (fast typing, where people make several typos in a row).
    /// Rates are rough per-character figures for thumb typing; they are not calibrated against typing37k yet.
    struct EditNoise {
        var omission = 0.0
        var insertion = 0.0
        var transposition = 0.0
        var doubled = 0.0
        /// Probability per sentence of forcing a run of 2–3 adjacent typo words.
        var burst = 0.0
        var isActive: Bool { omission + insertion + transposition + doubled + burst > 0 }

        static let realistic = EditNoise(omission: 0.015, insertion: 0.01, transposition: 0.007, doubled: 0.005, burst: 0.5)
    }

    /// Multi-word metrics over sentences whose word count survived (no missed or extra spaces), aligned
    /// word by word: reference / raw keys / output.
    struct MultiWordStats: CustomStringConvertible {
        var alignedSentences = 0
        /// Typo words by the length of the run of adjacent typo words they belong to: 1, 2, 3+.
        var runTotal = [0, 0, 0]
        var runFixed = [0, 0, 0]
        /// Typos that spell another real word ("food" for "good") vs non-words ("teh").
        var realWordTotal = 0
        var realWordFixed = 0
        var nonWordTotal = 0
        var nonWordFixed = 0
        /// Words whose taps already spelled them right, changed into something else.
        var falseCorrections = 0
        var cleanWords = 0

        mutating func add(_ o: MultiWordStats) {
            alignedSentences += o.alignedSentences
            for i in 0..<3 { runTotal[i] += o.runTotal[i]; runFixed[i] += o.runFixed[i] }
            realWordTotal += o.realWordTotal; realWordFixed += o.realWordFixed
            nonWordTotal += o.nonWordTotal; nonWordFixed += o.nonWordFixed
            falseCorrections += o.falseCorrections; cleanWords += o.cleanWords
        }

        func rate(_ fixed: Int, _ total: Int) -> Double { Double(fixed) / Double(max(1, total)) }
        var run1Rate: Double { rate(runFixed[0], runTotal[0]) }
        var run2PlusRate: Double { rate(runFixed[1] + runFixed[2], runTotal[1] + runTotal[2]) }

        var description: String {
            String(format: "aligned=%d run1=%.1f%%(%d/%d) run2=%.1f%%(%d/%d) run3+=%.1f%%(%d/%d) run2+=%.1f%% " +
                   "realWord=%.1f%%(%d/%d) nonWord=%.1f%%(%d/%d) falseCorrections=%d/%d",
                   alignedSentences,
                   rate(runFixed[0], runTotal[0]) * 100, runFixed[0], runTotal[0],
                   rate(runFixed[1], runTotal[1]) * 100, runFixed[1], runTotal[1],
                   rate(runFixed[2], runTotal[2]) * 100, runFixed[2], runTotal[2],
                   run2PlusRate * 100,
                   rate(realWordFixed, realWordTotal) * 100, realWordFixed, realWordTotal,
                   rate(nonWordFixed, nonWordTotal) * 100, nonWordFixed, nonWordTotal,
                   falseCorrections, cleanWords)
        }
    }

    struct Result: CustomStringConvertible {
        var words = 0
        var errors = 0
        var rawErrors = 0
        var falseCorrections = 0
        var spaceDecodeMs: [Double] = []
        var multi = MultiWordStats()
        /// Realistic live mode only (`replayLive`): what happened to taps that didn't type a letter or a space.
        var live = LiveTapStats()
        /// Space taps that the grid resolved to a letter, the sentences they happened in, and those sentences' errors.
        var spaceOnLetterTaps = 0
        var spaceOnLetterSentences = 0
        var spaceOnLetterErrors = 0
        /// Spaces the thumb skipped, and how many of those word pairs still came out as two right words.
        var missedSpaces = 0
        var missedSpacesSplit = 0
        /// `replayLive` only: spaces tapped, those aimed at the right half of a split space bar, and those that came down
        /// outside every space key's touch area.
        var spaceTaps = 0
        var rightSpaceTaps = 0
        var spaceTapsOutside = 0
        var wer: Double { Double(errors) / Double(max(1, words)) }
        var rawWER: Double { Double(rawErrors) / Double(max(1, words)) }
        var p95: Double {
            let s = spaceDecodeMs.sorted()
            return s.isEmpty ? 0 : s[min(s.count - 1, Int(Double(s.count) * 0.95))]
        }
        var description: String {
            String(format: "words=%d wer=%.2f%% raw=%.2f%% falseCorrections=%d spaceDecodeP95=%.2fms " +
                   "spaceOnLetter=%d taps/%d sentences/%d errors missedSpaceSplit=%d/%d",
                   words, wer * 100, rawWER * 100, falseCorrections, p95,
                   spaceOnLetterTaps, spaceOnLetterSentences, spaceOnLetterErrors, missedSpacesSplit, missedSpaces)
        }

        mutating func add(_ r: Result) {
            words += r.words; errors += r.errors; rawErrors += r.rawErrors
            falseCorrections += r.falseCorrections; spaceDecodeMs += r.spaceDecodeMs
            multi.add(r.multi)
            spaceOnLetterTaps += r.spaceOnLetterTaps; spaceOnLetterSentences += r.spaceOnLetterSentences
            spaceOnLetterErrors += r.spaceOnLetterErrors
            missedSpaces += r.missedSpaces; missedSpacesSplit += r.missedSpacesSplit
            live.add(r.live)
        }
    }

    override func setUp() async throws {
        try await super.setUp()
        AppGroupConfig.autocorrectEnabled = true
        AppGroupConfig.autoCapitalizationEnabled = true
        AppGroupConfig.showNumberRow = false
        AppGroupConfig.doubleSpacePeriodEnabled = false
        // The replay types with no time between taps and never runs the main run loop, so a boundary pass started off
        // main (`TextPredictionEngine.boundaryPrefetch`) would land at a random tap and make the rescorer's input a
        // race. On a phone the pass is cached by the next space either way (it used to start at the next word's first
        // letter). REPLAY_BOUNDARY_PREFETCH=1 keeps it on, to look at the race.
        TextPredictionEngine.boundaryPrefetch = ProcessInfo.processInfo.environment["REPLAY_BOUNDARY_PREFETCH"] == "1"
    }

    override func tearDown() async throws {
        TextPredictionEngine.boundaryPrefetch = true
        AppGroupConfig.doubleSpacePeriodEnabled = true
        try await super.tearDown()
    }

    // MARK: Benchmarks

    /// Head-to-head with Hex: Aere types the held-out set (typical thumb, seeds 23-25), writes every tap as the
    /// recording Hex's `TypingReplayTests` reads (`HEX_TAP_REPLAY`), and writes what Aere typed for each sentence, so
    /// one script scores both keyboards the same way. `TAP_EXPORT=<dir>` writes `taps.json` and `aere-typed.json`.
    func testExportCommonTapRecording() throws {
        guard let dir = ProcessInfo.processInfo.environment["TAP_EXPORT"] else { throw XCTSkip("set TAP_EXPORT=<dir>") }
        let export = TapExport()
        tapExport = export
        var result = Result()
        for seed: UInt64 in [23, 24, 25] { result.add(try replay(TypingReplayCorpus.test, seed: seed)) }
        tapExport = nil
        try JSONSerialization.data(withJSONObject: ["sentences": export.sentences])
            .write(to: URL(fileURLWithPath: dir + "/taps.json"))
        try JSONSerialization.data(withJSONObject: ["sentences": export.typed])
            .write(to: URL(fileURLWithPath: dir + "/aere-typed.json"))
        print("TAP-COMMON aere \(result)")
    }

    /// The other half of the Hex head-to-head: replays a recording in Hex's tap schema (`TAP_REPLAY=<taps.json>`, x / y
    /// in Hex's unit grid, y above 1 the space bar) through Aere's keyboard and writes what it typed
    /// (`TAP_REPLAY_OUT=<file>`, `{"sentences":[{"intended","typed"}]}`) for the shared scorer. Opt-in.
    func testReplaysAHexTapRecording() throws {
        let env = ProcessInfo.processInfo.environment
        guard let path = env["TAP_REPLAY"], let out = env["TAP_REPLAY_OUT"] else { throw XCTSkip("set TAP_REPLAY and TAP_REPLAY_OUT") }
        let file = try JSONSerialization.jsonObject(with: Data(contentsOf: URL(fileURLWithPath: path))) as! [String: Any]
        let recorded = file["sentences"] as! [[String: Any]]
        let grid = makeGrid()
        let personal = PersonalLanguage(defaults: nil)
        let frames = grid.letterAndSpaceFrames
        let space = try XCTUnwrap(frames.space)
        let q = frames.letters["q"]!, pKey = frames.letters["p"]!, z = frames.letters["z"]!
        grid.touchModel = TouchModelStore(defaults: nil)
        var typedOut: [[String: Any]] = []
        var words = 0, errors = 0
        for sentence in recorded {
            let doc = Document()
            let vm = KeyboardViewModel()
            vm.insertTextHandler = { doc.text.append($0) }
            vm.deleteBackwardHandler = { if !doc.text.isEmpty { doc.text.removeLast() } }
            vm.documentContextBeforeInputProvider = { doc.hostText }
            vm.documentContextAfterInputProvider = { "" }
            vm.hasTextProvider = { !doc.text.isEmpty }
            vm.postProcessorProvider = { nil }
            vm.usePersonalLanguage(personal)
            vm.refreshState(hasFullAccess: true, needsInputModeSwitchKey: true, traits: FieldTraits())
            grid.letterPriorProvider = { vm.nextLetterPrior(forPrefix: $0) }
            grid.wordEndProbabilityProvider = { vm.wordEndProbability(forPrefix: $0) }
            grid.periodEndProbabilityProvider = { vm.periodEndProbability(forPrefix: $0) }
            for tap in sentence["taps"] as! [[String: Any]] {
                let ux = (tap["x"] as! [Double])[0], uy = (tap["y"] as! [Double])[0]
                let point: CGPoint
                if uy > 1 {
                    point = CGPoint(x: space.minX + CGFloat((ux - 0.25) / 0.5) * space.width, y: space.midY)
                } else {
                    point = CGPoint(x: q.midX + CGFloat((ux - 0.05) / 0.9) * (pKey.midX - q.midX),
                                    y: q.midY + CGFloat((uy - 1.0 / 6) / (2.0 / 3)) * (z.midY - q.midY))
                }
                grid.activeWordPrefix = vm.activeWordPrefix
                switch grid.resolvedKeyKind(at: point) {
                case .character(let raw, _)?:
                    if raw.count == 1, let letter = raw.lowercased().first, letter.isLetter {
                        vm.recordLetterTapGeometry(grid.letterLogLikelihoods(at: point))
                        grid.noteLetterTap(letter, at: point)
                    }
                    vm.handleCharacterTap(raw.lowercased())
                case .space?:
                    vm.recordSpaceTapGeometry(grid.letterLogLikelihoods(at: point))
                    vm.handleSpaceTap()
                default: break
                }
                doc.keystrokeDone()
            }
            let intended = (sentence["words"] as! [String]).map { $0.lowercased() }
            let typed = Self.words(doc.text)
            typedOut.append(["intended": intended, "typed": typed])
            words += intended.count
            errors += Self.editDistance(typed, intended)
        }
        try JSONSerialization.data(withJSONObject: ["sentences": typedOut]).write(to: URL(fileURLWithPath: out))
        print("TAP-HEX-RECORDING aere sentences=\(recorded.count) words=\(words) wer=\(String(format: "%.2f", 100 * Double(errors) / Double(max(1, words))))%")
    }

    func testReplayDevSet() throws {
        verbose = ProcessInfo.processInfo.environment["REPLAY_VERBOSE"] != nil
        var result = Result()
        for seed: UInt64 in [11, 12, 13] {
            result.add(try replay(TypingReplayCorpus.dev, seed: seed))
        }
        print("TYPING-REPLAY set=dev \(result) | \(result.multi)")
    }

    /// Held-out test set: reported, and gated so autocorrect changes can't silently regress.
    func testReplayTestSet() throws {
        var result = Result()
        for seed: UInt64 in [23, 24, 25] {
            result.add(try replay(TypingReplayCorpus.test, seed: seed))
        }
        print("TYPING-REPLAY set=test \(result) | \(result.multi)")
        XCTAssertLessThan(result.wer, result.rawWER, "autocorrect must beat raw keys")
        XCTAssertLessThan(result.wer, Self.testWERBudget, "WER regressed: \(result)")
        XCTAssertLessThanOrEqual(result.falseCorrections, Self.falseCorrectionBudget, "false corrections regressed: \(result)")
    }

    // MARK: Multi-word typos (docs/research/multi-word-autocorrect.md §6.2)

    private func multiWordRun(_ sentences: [String], seeds: [UInt64], hostLag: Int = 0) throws -> Result {
        var thumb = ThumbModel()
        thumb.edits = .realistic
        var total = Result()
        for seed in seeds {
            total.add(try replay(sentences, seed: seed, thumb: thumb, hostLag: hostLag))
        }
        return total
    }

    /// Held-out set with omissions, insertions, transpositions, doubled letters and bursts of 2–3 adjacent typo
    /// words, typed into a host that keeps up and one whose text is two keystrokes behind. Reports the fix rate by
    /// run length and word kind; gates on false corrections and on runs of 2+ adjacent typos.
    func testReplayMultiWordTypos() throws {
        let seeds: [UInt64] = [41, 42, 43]
        let synced = try multiWordRun(TypingReplayCorpus.test, seeds: seeds)
        print("MULTIWORD set=test host=synced \(synced) | \(synced.multi)")
        let lagged = try multiWordRun(TypingReplayCorpus.test, seeds: seeds, hostLag: 2)
        print("MULTIWORD set=test host=lag2 \(lagged) | \(lagged.multi)")

        XCTAssertLessThanOrEqual(synced.falseCorrections, Self.multiWordFalseCorrectionBudget, "false corrections regressed: \(synced)")
        XCTAssertGreaterThanOrEqual(synced.multi.run2PlusRate, Self.multiWordRun2PlusFloor, "runs of 2+ typos regressed: \(synced.multi)")
        XCTAssertLessThanOrEqual(lagged.falseCorrections, Self.multiWordFalseCorrectionBudget, "false corrections with a lagging host: \(lagged)")
        XCTAssertGreaterThanOrEqual(lagged.multi.run2PlusRate, Self.multiWordLaggedRun2PlusFloor, "lagging host: \(lagged.multi)")
    }

    /// More seeds for comparing two builds (run on demand: REPLAY_EVAL=1). Hit-testing feeds back on the keyboard's
    /// state (seam bias, word-end gap), so one sentence can flip either way between builds; ten seeds average that out.
    func testEvalTestSetTenSeeds() throws {
        guard ProcessInfo.processInfo.environment["REPLAY_EVAL"] != nil else { throw XCTSkip("set REPLAY_EVAL=1") }
        var total = Result()
        for seed: UInt64 in 101...110 {
            total.add(try replay(TypingReplayCorpus.test, seed: seed))
        }
        print("EVAL set=test seeds=10 \(total) | \(total.multi)")
    }

    func testEvalMultiWordTenSeeds() throws {
        guard ProcessInfo.processInfo.environment["REPLAY_EVAL"] != nil else { throw XCTSkip("set REPLAY_EVAL=1") }
        let r = try multiWordRun(TypingReplayCorpus.all, seeds: Array(201...205))
        print("EVAL set=all-multiword seeds=5 \(r) | \(r.multi)")
    }

    func testEvalDevMultiWord() throws {
        guard ProcessInfo.processInfo.environment["REPLAY_EVAL"] != nil else { throw XCTSkip("set REPLAY_EVAL=1") }
        let r = try multiWordRun(TypingReplayCorpus.dev, seeds: Array(301...306))
        print("EVAL set=dev-multiword seeds=6 \(r) | \(r.multi)")
        var dev = Result()
        for seed: UInt64 in 311...316 {
            dev.add(try replay(TypingReplayCorpus.dev, seed: seed))
        }
        print("EVAL set=dev seeds=6 \(dev) | \(dev.multi)")
    }

    /// Grid search over the joint (previous word + this word) decision on the DEV set only (REPLAY_TUNE_JOINT=1).
    func testTuneJointDecision() throws {
        guard ProcessInfo.processInfo.environment["REPLAY_TUNE_JOINT"] != nil else { throw XCTSkip("set REPLAY_TUNE_JOINT=1") }
        let saved = (TextPredictionEngine.jointCandidateSlack, TextPredictionEngine.jointRealWordMarginNats,
                     TextPredictionEngine.jointAgePenaltyNats, TextPredictionEngine.jointNonWordMarginNats)
        defer {
            (TextPredictionEngine.jointCandidateSlack, TextPredictionEngine.jointRealWordMarginNats,
             TextPredictionEngine.jointAgePenaltyNats, TextPredictionEngine.jointNonWordMarginNats) = saved
        }
        func dev() throws -> (Result, Result) {
            let multi = try multiWordRun(TypingReplayCorpus.dev, seeds: [61, 62, 63])
            var plain = Result()
            for seed: UInt64 in [11, 12, 13] {
                let r = try replay(TypingReplayCorpus.dev, seed: seed)
                plain.words += r.words; plain.errors += r.errors; plain.falseCorrections += r.falseCorrections
                plain.multi.add(r.multi)
            }
            return (multi, plain)
        }
        // (candidate slack, real-word margin, age penalty, non-word margin); REPLAY_TUNE_JOINT="s,r,a,n;s,r,a,n" overrides.
        var configs: [(Double, Double, Double, Double)] = [(0.35, 7, 2, 2), (0.8, 7, 2, 2), (0.8, 5, 0, 2), (0.8, 7, 0, 2)]
        if let spec = ProcessInfo.processInfo.environment["REPLAY_TUNE_JOINT"], spec.contains(",") {
            configs = spec.split(separator: ";").compactMap { item in
                let v = item.split(separator: ",").compactMap { Double($0) }
                return v.count == 4 ? (v[0], v[1], v[2], v[3]) : nil
            }
        }
        let savedCap = TextPredictionEngine.jointMaxSearchCost
        defer { TextPredictionEngine.jointMaxSearchCost = savedCap }
        if let cap = ProcessInfo.processInfo.environment["REPLAY_JOINT_CAP"].flatMap(Double.init) {
            TextPredictionEngine.jointMaxSearchCost = cap
        }
        for (slack, real, age, non) in configs {
            TextPredictionEngine.jointCandidateSlack = slack
            TextPredictionEngine.jointRealWordMarginNats = real
            TextPredictionEngine.jointAgePenaltyNats = age
            TextPredictionEngine.jointNonWordMarginNats = non
            let (multi, plain) = try dev()
            print(String(format: "TUNE-JOINT cap=%.2f slack=%.2f real=%.0f age=%.0f non=%.0f p95=%.2fms | ",
                         TextPredictionEngine.jointMaxSearchCost, slack, real, age, non, multi.p95) +
                  String(format: "multi wer=%.2f%% fc=%d run2+=%.1f%% real=%.1f%% | plain wer=%.2f%% fc=%d run2+=%.1f%% real=%.1f%%",
                         multi.wer * 100, multi.falseCorrections, multi.multi.run2PlusRate * 100,
                         multi.multi.rate(multi.multi.realWordFixed, multi.multi.realWordTotal) * 100,
                         plain.wer * 100, plain.falseCorrections, plain.multi.run2PlusRate * 100,
                         plain.multi.rate(plain.multi.realWordFixed, plain.multi.realWordTotal) * 100))
        }
    }

    /// The space-aware decoding constants (grid space competition, word-end floors, split costs), by name.
    private static let spaceKnobs: [String: (get: () -> Double, set: (Double) -> Void)] = [
        "retband": ({ NativeKeyboardGridView.returnEdgeBand }, { NativeKeyboardGridView.returnEdgeBand = $0 }),
        "retend": ({ NativeKeyboardGridView.returnEdgeEndScale }, { NativeKeyboardGridView.returnEdgeEndScale = $0 }),
        "retempty": ({ NativeKeyboardGridView.returnEdgeEmptyPrefixEnd }, { NativeKeyboardGridView.returnEdgeEmptyPrefixEnd = $0 }),
        "periodend": ({ NativeKeyboardGridView.periodEdgeEndScale }, { NativeKeyboardGridView.periodEdgeEndScale = $0 }),
        "periodmis": ({ TextPredictionEngine.periodEndMisspelled }, { TextPredictionEngine.periodEndMisspelled = $0 }),
        "periodword": ({ NativeKeyboardGridView.periodEdgeWordEndScale }, { NativeKeyboardGridView.periodEdgeWordEndScale = $0 }),
        "compete": ({ NativeKeyboardGridView.spaceCompeteMinDy }, { NativeKeyboardGridView.spaceCompeteMinDy = $0 }),
        "sigma": ({ NativeKeyboardGridView.spaceSigmaY }, { NativeKeyboardGridView.spaceSigmaY = $0 }),
        "drop": ({ NativeKeyboardGridView.letterTapDrop }, { NativeKeyboardGridView.letterTapDrop = $0 }),
        "power": ({ NativeKeyboardGridView.spaceLetterPriorPower }, { NativeKeyboardGridView.spaceLetterPriorPower = $0 }),
        "gapend": ({ NativeKeyboardGridView.gapFullPriorMinEnd }, { NativeKeyboardGridView.gapFullPriorMinEnd = $0 }),
        "bias": ({ NativeKeyboardGridView.spaceLetterBiasNats }, { NativeKeyboardGridView.spaceLetterBiasNats = $0 }),
        "floor2": ({ TextPredictionEngine.wordEndFloorTwoLetters }, { TextPredictionEngine.wordEndFloorTwoLetters = $0 }),
        "floor": ({ TextPredictionEngine.wordEndFloorMisspelled }, { TextPredictionEngine.wordEndFloorMisspelled = $0 }),
        "ctxw": ({ TextPredictionEngine.wordEndContextWeight }, { TextPredictionEngine.wordEndContextWeight = $0 }),
        "omit": ({ AutocorrectDecoder.missedSpaceCost }, { AutocorrectDecoder.missedSpaceCost = $0 }),
        "subflat": ({ AutocorrectDecoder.spaceSubstitutionCost }, { AutocorrectDecoder.spaceSubstitutionCost = $0 }),
        "subbase": ({ AutocorrectDecoder.spaceTapBaseCost }, { AutocorrectDecoder.spaceTapBaseCost = $0 }),
        "subslope": ({ AutocorrectDecoder.spaceTapSlope }, { AutocorrectDecoder.spaceTapSlope = $0 }),
        "submax": ({ AutocorrectDecoder.spaceTapMaxCost }, { AutocorrectDecoder.spaceTapMaxCost = $0 }),
        "half": ({ AutocorrectDecoder.splitHalfEditShare }, { AutocorrectDecoder.splitHalfEditShare = $0 }),
        "words": ({ Double(AutocorrectDecoder.splitMaxWords) }, { AutocorrectDecoder.splitMaxWords = Int($0) }),
        "halfmax": ({ AutocorrectDecoder.splitHalfMaxCost }, { AutocorrectDecoder.splitHalfMaxCost = $0 }),
        "bonus": ({ AutocorrectDecoder.splitBonusNats }, { AutocorrectDecoder.splitBonusNats = $0 }),
        "minfreq": ({ AutocorrectDecoder.splitHalfMinLogFrequency }, { AutocorrectDecoder.splitHalfMinLogFrequency = $0 }),
        "edge": ({ NativeKeyboardGridView.spaceEdgeBand }, { NativeKeyboardGridView.spaceEdgeBand = $0 }),
        "edgeu": ({ NativeKeyboardGridView.spaceEdgeBandUnrepaired }, { NativeKeyboardGridView.spaceEdgeBandUnrepaired = $0 }),
        "edgep": ({ NativeKeyboardGridView.periodEdgeBand }, { NativeKeyboardGridView.periodEdgeBand = $0 }),
        "edgefloor": ({ NativeKeyboardGridView.spaceEdgeFloorLong }, { NativeKeyboardGridView.spaceEdgeFloorLong = $0 }),
        "edgefloor2": ({ NativeKeyboardGridView.spaceEdgeFloorShort }, { NativeKeyboardGridView.spaceEdgeFloorShort = $0 }),
        // A space tap read as a letter (docs/research/space-merge-decoding.md).
        "merge": ({ TextPredictionEngine.spaceMergeEnabled ? 1 : 0 }, { TextPredictionEngine.spaceMergeEnabled = $0 != 0 }),
        "mbase": ({ TextPredictionEngine.spaceMergeTapBaseCost }, { TextPredictionEngine.spaceMergeTapBaseCost = $0 }),
        "mslope": ({ TextPredictionEngine.spaceMergeTapSlope }, { TextPredictionEngine.spaceMergeTapSlope = $0 }),
        "mmax": ({ TextPredictionEngine.spaceMergeMaxTapCost }, { TextPredictionEngine.spaceMergeMaxTapCost = $0 }),
        "mmargin": ({ TextPredictionEngine.spaceMergeMarginNats }, { TextPredictionEngine.spaceMergeMarginNats = $0 }),
        "mreal": ({ TextPredictionEngine.spaceMergeRealWordsMarginNats }, { TextPredictionEngine.spaceMergeRealWordsMarginNats = $0 }),
        "mslack": ({ TextPredictionEngine.spaceMergeChannelSlack }, { TextPredictionEngine.spaceMergeChannelSlack = $0 }),
        "mch": ({ TextPredictionEngine.spaceMergeMaxChannel }, { TextPredictionEngine.spaceMergeMaxChannel = $0 }),
        "mshort": ({ Double(TextPredictionEngine.spaceMergeMaxShortfall) }, { TextPredictionEngine.spaceMergeMaxShortfall = Int($0) }),
    ]

    /// Grid search over the space-aware decoding constants on the DEV set only (REPLAY_TUNE=space:<configs>, where
    /// configs are "knob=v,knob=v;knob=v" and each config is applied on top of the defaults).
    func testTuneSpaceDecoding() throws {
        guard let spec = ProcessInfo.processInfo.environment["REPLAY_TUNE"], spec.hasPrefix("space") else {
            throw XCTSkip("set REPLAY_TUNE=space:<configs>")
        }
        let defaults = Self.spaceKnobs.mapValues { $0.get() }
        defer { for (k, v) in defaults { Self.spaceKnobs[k]!.set(v) } }
        let body = spec.dropFirst("space".count).drop(while: { $0 == ":" })
        let configs = body.isEmpty ? [""] : body.split(separator: ";", omittingEmptySubsequences: false).map(String.init)
        for config in configs {
            for (k, v) in defaults { Self.spaceKnobs[k]!.set(v) }
            for item in config.split(separator: ",") {
                let kv = item.split(separator: "=")
                guard kv.count == 2, let knob = Self.spaceKnobs[String(kv[0])], let v = Double(kv[1]) else {
                    XCTFail("bad knob \(item)"); continue
                }
                knob.set(v)
            }
            var plain = Result()
            for seed: UInt64 in 11...16 { plain.add(try replay(TypingReplayCorpus.dev, seed: seed)) }
            let multi = try multiWordRun(TypingReplayCorpus.dev, seeds: [61, 62, 63])
            print("TUNE-SPACE [\(config)] plain \(plain) | multi wer=" + String(format: "%.2f%% fc=%d split=%d/%d",
                  multi.wer * 100, multi.falseCorrections, multi.missedSpacesSplit, multi.missedSpaces))
        }
    }

    /// The decision constants that interact with the space-aware ones (the language-model weight, the one-word and
    /// real-word decisions and the joint decision), by name, for `testTuneDev400`.
    private static let decisionKnobs: [String: (get: () -> Double, set: (Double) -> Void)] = [
        "lambda": ({ AutocorrectDecoder.lmWeight }, { AutocorrectDecoder.lmWeight = $0 }),
        "slack": ({ AutocorrectDecoder.candidateSlack }, { AutocorrectDecoder.candidateSlack = $0 }),
        "oov": ({ TextPredictionEngine.literalOOVCost }, { TextPredictionEngine.literalOOVCost = $0 }),
        "margin": ({ TextPredictionEngine.correctionMargin }, { TextPredictionEngine.correctionMargin = $0 }),
        "capslack": ({ TextPredictionEngine.channelCapSlack }, { TextPredictionEngine.channelCapSlack = $0 }),
        "rwmargin": ({ TextPredictionEngine.realWordMargin }, { TextPredictionEngine.realWordMargin = $0 }),
        "rwchannel": ({ TextPredictionEngine.realWordMaxChannel }, { TextPredictionEngine.realWordMaxChannel = $0 }),
        "rwlit": ({ TextPredictionEngine.realWordLiteralMaxLogProb }, { TextPredictionEngine.realWordLiteralMaxLogProb = $0 }),
        "jnon": ({ TextPredictionEngine.jointNonWordMarginNats }, { TextPredictionEngine.jointNonWordMarginNats = $0 }),
        "jreal": ({ TextPredictionEngine.jointRealWordMarginNats }, { TextPredictionEngine.jointRealWordMarginNats = $0 }),
        "jage": ({ TextPredictionEngine.jointAgePenaltyNats }, { TextPredictionEngine.jointAgePenaltyNats = $0 }),
        "jrwch": ({ TextPredictionEngine.jointRealWordMaxChannel }, { TextPredictionEngine.jointRealWordMaxChannel = $0 }),
        "jslack": ({ TextPredictionEngine.jointCandidateSlack }, { TextPredictionEngine.jointCandidateSlack = $0 }),
        // Lone letters (docs/research/short-word-correction.md); "sl1" 0 turns the rule off.
        "sl1": ({ TextPredictionEngine.singleLetterCorrectionEnabled ? 1 : 0 },
                { TextPredictionEngine.singleLetterCorrectionEnabled = $0 != 0 }),
        "sllit": ({ TextPredictionEngine.singleLetterLiteralCost }, { TextPredictionEngine.singleLetterLiteralCost = $0 }),
        "slmargin": ({ TextPredictionEngine.singleLetterMargin }, { TextPredictionEngine.singleLetterMargin = $0 }),
        "slch": ({ TextPredictionEngine.singleLetterMaxChannel }, { TextPredictionEngine.singleLetterMaxChannel = $0 }),
        "slslang": ({ TextPredictionEngine.shorthandPenaltyNats }, { TextPredictionEngine.shorthandPenaltyNats = $0 }),
        "ctxlp": ({ TextPredictionEngine.contextLetterPriorWeight }, { TextPredictionEngine.contextLetterPriorWeight = $0 }),
        "ctxlpn": ({ Double(TextPredictionEngine.contextLetterPriorMaxPrefix) },
                   { TextPredictionEngine.contextLetterPriorMaxPrefix = Int($0) }),
        "apos": ({ TextPredictionEngine.apostropheSkippingPrior ? 1 : 0 },
                 { TextPredictionEngine.apostropheSkippingPrior = $0 != 0 }),
        // The real-word rescorer (docs/research/real-word-correction.md); rwon=0 turns it off.
        "rwon": ({ RealWordRescorer.enabled ? 1 : 0 }, { RealWordRescorer.enabled = $0 != 0 }),
        "rwchw": ({ RealWordRescorer.channelWeight }, { RealWordRescorer.channelWeight = $0 }),
        "rwmax": ({ RealWordRescorer.maxChannel }, { RealWordRescorer.maxChannel = $0 }),
        "rwleft": ({ RealWordRescorer.leftMarginNats }, { RealWordRescorer.leftMarginNats = $0 }),
        "rwshort": ({ RealWordRescorer.shortWordExtraNats }, { RealWordRescorer.shortWordExtraNats = $0 }),
        "rwjoint": ({ RealWordRescorer.jointMarginNats }, { RealWordRescorer.jointMarginNats = $0 }),
        "rwbl": ({ RealWordRescorer.jointNeedsLeftBigram ? 1 : 0 }, { RealWordRescorer.jointNeedsLeftBigram = $0 != 0 }),
    ]

    /// Grid search on dev400 in realistic live mode, seeds 23–25 (REPLAY_TUNE_DEV400="knob=v,knob=v;knob=v"; knobs
    /// from `spaceKnobs` and `decisionKnobs`, each config applied on top of the defaults). Dev data only.
    func testTuneDev400() throws {
        guard let spec = ProcessInfo.processInfo.environment["REPLAY_TUNE_DEV400"] else {
            throw XCTSkip("set REPLAY_TUNE_DEV400=<configs>")
        }
        let knobs = Self.spaceKnobs.merging(Self.decisionKnobs) { a, _ in a }
        let defaults = knobs.mapValues { $0.get() }
        defer { for (k, v) in defaults { knobs[k]!.set(v) } }
        // REPLAY_MERGE_DEBUG=1: print every space-merge decision (dev data only).
        if ProcessInfo.processInfo.environment["REPLAY_MERGE_DEBUG"] != nil {
            TextPredictionEngine.jointDebug = { if $0.hasPrefix("MERGE") { print($0) } }
        }
        defer { TextPredictionEngine.jointDebug = nil }
        for config in spec.split(separator: ";", omittingEmptySubsequences: false).map(String.init) {
            for (k, v) in defaults { knobs[k]!.set(v) }
            for item in config.split(separator: ",") {
                let kv = item.split(separator: "=")
                guard kv.count == 2, let knob = knobs[String(kv[0])], let v = Double(kv[1]) else {
                    XCTFail("bad knob \(item)"); continue
                }
                knob.set(v)
            }
            print("TUNE-DEV400 [\(config)]")
            // REPLAY_TUNE_SEEDS="23" for a quicker look (the slow REPLAY_NEURAL_PAUSE=1 runs).
            let seeds = ProcessInfo.processInfo.environment["REPLAY_TUNE_SEEDS"].map {
                $0.split(separator: ",").compactMap { UInt64($0) } } ?? [23, 24, 25]
            try liveRun(EvalCorpus.dev400, set: "dev400", seeds: seeds)
            // The clean-text gate is a constraint on every config (0 errors), not something to tune toward.
            if ProcessInfo.processInfo.environment["REPLAY_TUNE_CLEAN"] != nil {
                var thumb = ThumbModel()
                thumb.sigmaX = 0; thumb.sigmaY = 0; thumb.offsetY = 0; thumb.inward = 0; thumb.missedSpace = 0
                print("TUNE-CLEAN errors=\(try replay(TypingReplayCorpus.all, seed: 51, thumb: thumb).errors)")
            }
        }
    }

    /// Analysis only (REPLAY_RW_DUMP=<file.jsonl>): dev400 in realistic live mode, seeds 23–25, and for every word the
    /// view model held as a vocabulary word, its spatially close vocabulary alternatives with their channel cost and
    /// language-model scores on both sides (docs/research/real-word-correction.md). Dev data only.
    func testDumpRealWordFeaturesDev400() throws {
        guard let path = ProcessInfo.processInfo.environment["REPLAY_RW_DUMP"] else { throw XCTSkip("set REPLAY_RW_DUMP=<file>") }
        let lm = try XCTUnwrap(LanguageModel.shared)
        let decoder = AutocorrectDecoder(lm: lm)
        let engine = TextPredictionEngine()
        let neural = engine.activeNeural
        FileManager.default.createFile(atPath: path, contents: nil)
        let handle = try XCTUnwrap(FileHandle(forWritingAtPath: path))
        defer { try? handle.close() }
        var typedWords: [Int: [Int: (String, [[Character: Double]])]] = [:]
        func key(_ w: String) -> String { w.lowercased().replacingOccurrences(of: "’", with: "'") }
        for seed: UInt64 in [23, 24, 25] {
            typedWords = [:]
            _ = try replayLive(EvalCorpus.dev400, seed: seed, set: "dev400", records: { rec in
                guard let id = rec["id"] as? String, let si = Int(id.suffix(3)), let refText = rec["ref"] as? String,
                      let outText = rec["out"] as? String else { return }
                let ref = Self.words(refText), out = Self.words(outText)
                let outTokens = outText.split(whereSeparator: { $0 == " " || $0 == "\n" }).map(String.init)
                let typed = typedWords[si] ?? [:]
                guard ref.count == out.count, outTokens.count == out.count else { return }
                for i in ref.indices {
                    guard let (t, taps) = typed[i] else { continue }
                    let tk = key(t)
                    guard lm.contains(tk) else { continue }
                    let leftText = outTokens[..<i].joined(separator: " ") + (i > 0 ? " " : "")
                    let ctx = engine.decodeContext(before: leftText + t, activeWord: t)
                    let base = decoder.ngramContext(ctx)
                    let endsHere = outTokens[i].last.map { ".,!?;:".contains($0) } ?? false
                    let next: [String] = endsHere ? [] : Array(out[(i + 1)...].prefix(2))
                    var nextIDs: [Int] = []
                    for (k, w) in next.enumerated() {
                        if k == 1, outTokens[i + 1].last.map({ ".,!?;:".contains($0) }) == true { break }
                        guard let nid = lm.wordID(w) else { break }
                        nextIDs.append(nid)
                    }
                    let aligned = taps.count == t.count ? taps : nil
                    var cands = decoder.corrections(typed: tk, taps: aligned, context: ctx, maxCost: 1.0, limit: 14).map { ($0.word, $0.channelCost) }
                    if !cands.contains(where: { $0.0 == tk }) { cands.append((tk, engine.qwertyEditCost(from: tk, to: tk, taps: aligned))) }
                    let rk = key(ref[i])
                    if rk != tk, lm.contains(rk), !cands.contains(where: { $0.0 == rk }) {
                        cands.append((rk, engine.qwertyEditCost(from: tk, to: rk, taps: aligned)))
                    }
                    var dist: NeuralPredictor.Distribution?
                    if let neural, let tokens = engine.neuralContext(before: leftText, activeWord: "") { dist = neural.computeNow(tokens) }
                    let prevID = ctx.prev1.flatMap { lm.wordID($0) }
                    let rows: [[String: Any]] = cands.compactMap { w, ch in
                        guard let cid = lm.wordID(w) else { return nil }
                        var r: [String: Any] = ["w": w, "ch": ch, "l": Double(lm.logProb(cid, context: base)),
                                                "u": Double(lm.logFrequency(id: cid)), "off": lm.isOffensive(id: cid),
                                                "bl": prevID.map { lm.bigramLogProb(prevID: $0, wordID: cid) != nil } ?? true]
                        var c = base.appending(cid)
                        var rs: [Double] = []
                        for (k, nid) in nextIDs.enumerated() {
                            rs.append(Double(lm.logProb(nid, context: c)))
                            if k == 0 { r["br"] = lm.bigramLogProb(prevID: cid, wordID: nid) != nil }
                            c = c.appending(nid)
                        }
                        r["r"] = rs
                        if let dist, let neural, let m = neural.modelID(kbdictID: cid) { r["n"] = Double(dist.logProb(m)) }
                        return r
                    }
                    let line: [String: Any] = ["seed": seed, "si": si, "i": i, "ref": ref[i], "typed": t, "out": out[i],
                                               "prev": Array(out[..<i].suffix(3)), "next": next, "start": ctx.prev1 == nil && ctx.startsSentence,
                                               "cands": rows]
                    if let data = try? JSONSerialization.data(withJSONObject: line, options: [.sortedKeys]) {
                        handle.write(data); handle.write(Data("\n".utf8))
                    }
                }
            }, wordHook: { si, wi, t, taps in typedWords[si, default: [:]][wi] = (t, taps) })
        }
    }

    /// Every sentence of the corpus typed at exact key centres: autocorrect must leave all of it alone.
    func testReplayCleanTextIsUnchanged() throws {
        verbose = ProcessInfo.processInfo.environment["REPLAY_VERBOSE"] != nil
        var thumb = ThumbModel()
        thumb.sigmaX = 0; thumb.sigmaY = 0; thumb.offsetY = 0; thumb.inward = 0; thumb.missedSpace = 0
        let r = try replay(TypingReplayCorpus.all, seed: 51, thumb: thumb)
        print("MULTIWORD set=clean \(r) | \(r.multi)")
        XCTAssertLessThanOrEqual(r.errors, Self.cleanTextErrorBudget, "clean text was changed: \(r)")
    }

    /// Grid search over the autocorrect decision on the DEV set only (run on demand: REPLAY_TUNE=1).
    func testTuneAutocorrectDecision() throws {
        guard ProcessInfo.processInfo.environment["REPLAY_TUNE"] != nil else { throw XCTSkip("set REPLAY_TUNE=1") }
        let saved = (TextPredictionEngine.literalOOVCost, TextPredictionEngine.correctionMargin, TextPredictionEngine.channelCapSlack)
        defer { (TextPredictionEngine.literalOOVCost, TextPredictionEngine.correctionMargin, TextPredictionEngine.channelCapSlack) = saved }
        let savedRW = (TextPredictionEngine.realWordMargin, TextPredictionEngine.realWordMaxChannel,
                       TextPredictionEngine.realWordCorrectionEnabled)
        defer {
            (TextPredictionEngine.realWordMargin, TextPredictionEngine.realWordMaxChannel,
             TextPredictionEngine.realWordCorrectionEnabled) = savedRW
        }
        func dev3() throws -> Result {
            var total = Result()
            for seed: UInt64 in [11, 12, 13] {
                total.add(try replay(TypingReplayCorpus.dev, seed: seed))
            }
            return total
        }
        // REPLAY_TUNE="λ,oov,margin,rwMargin,rwChannel;..." sweeps the decision constants together instead.
        if let spec = ProcessInfo.processInfo.environment["REPLAY_TUNE"], spec.contains(",") {
            let savedLambda = AutocorrectDecoder.lmWeight
            defer { AutocorrectDecoder.lmWeight = savedLambda }
            for item in spec.split(separator: ";") {
                let v = item.split(separator: ",").compactMap { Double($0) }
                guard v.count == 5 else { continue }
                (AutocorrectDecoder.lmWeight, TextPredictionEngine.literalOOVCost, TextPredictionEngine.correctionMargin,
                 TextPredictionEngine.realWordMargin, TextPredictionEngine.realWordMaxChannel) = (v[0], v[1], v[2], v[3], v[4])
                print(String(format: "TUNE lambda=%.3f oov=%.2f margin=%.2f rwMargin=%.2f rwChannel=%.2f -> ",
                             v[0], v[1], v[2], v[3], v[4]) + (try dev3()).description)
            }
            return
        }
        TextPredictionEngine.realWordCorrectionEnabled = false
        print("TUNE realword=off -> \(try dev3())")
        TextPredictionEngine.realWordCorrectionEnabled = true
        for margin in [0.6, 0.84, 1.1] {
            for maxChannel in [0.45, 0.6, 0.8] {
                TextPredictionEngine.realWordMargin = margin
                TextPredictionEngine.realWordMaxChannel = maxChannel
                print(String(format: "TUNE margin=%.2f channel=%.2f -> ", margin, maxChannel) + (try dev3()).description)
            }
        }
    }

    /// A thumb that lands consistently low and to the right: learning its offsets on the dev set must make
    /// the held-out set better than not learning.
    func testLearnedTouchOffsetsHelpABiasedThumb() throws {
        AppGroupConfig.learnTouchOffsetsEnabled = true
        var biased = ThumbModel()
        biased.userBiasX = 0.15
        biased.userBiasY = 0.16
        let baseline = try replay(TypingReplayCorpus.test, seed: 31, thumb: biased)
        let store = TouchModelStore(defaults: nil)
        _ = try replay(TypingReplayCorpus.dev + TypingReplayCorpus.dev, seed: 32, thumb: biased, touchModel: store, learn: true)
        XCTAssertGreaterThan(store.learnedKeyCount, 10, "most keys learned from 120 sentences")
        let learned = try replay(TypingReplayCorpus.test, seed: 31, thumb: biased, touchModel: store, learn: true)
        print("TYPING-REPLAY biased-thumb baseline \(baseline)")
        print("TYPING-REPLAY biased-thumb learned  \(learned)")
        XCTAssertLessThan(learned.wer, baseline.wer, "learned offsets must help a biased thumb")
    }

    func testTouchModelNeedsEnoughTapsAndCapsOffsets() {
        AppGroupConfig.learnTouchOffsetsEnabled = true
        let store = TouchModelStore(defaults: nil)
        for _ in 0..<10 { store.add(letter: "a", layout: "x", dx: 0.5, dy: 0.5) }
        XCTAssertEqual(store.offset(letter: "a", layout: "x").dx, 0, "no offset before 20 taps")
        for _ in 0..<200 { store.add(letter: "a", layout: "x", dx: 0.9, dy: -0.2) }
        let o = store.offset(letter: "a", layout: "x")
        XCTAssertEqual(o.dx, TouchModelStore.maxOffset, accuracy: 1e-9, "capped")
        XCTAssertLessThan(o.dy, 0)
        store.add(letter: "b", layout: "x", dx: 3, dy: 0)
        XCTAssertNil(store.stats["x|b"], "a tap a whole key away isn't learned")
        AppGroupConfig.learnTouchOffsetsEnabled = false
        XCTAssertEqual(store.offset(letter: "a", layout: "x").dx, 0, "off in settings: stock centres")
        AppGroupConfig.learnTouchOffsetsEnabled = true
    }

    /// Budgets for the held-out set (set from the measured numbers plus a little slack).
    /// Measured 2026-11-21 (3 seeds, 2,616 words): WER 12.35% (was 14.26% before the Hex-inspired changes),
    /// 56 false corrections (was 75). Budgets leave ~0.5 points / 10% headroom for noise.
    static let testWERBudget = 0.13
    static let falseCorrectionBudget = 62
    /// Multi-word budgets (docs/research/multi-word-autocorrect.md §7). Measured 2026-11-23 on seeds 41–43
    /// (297 aligned sentences, 752 typo words in runs of 2+): before the joint decision 34 false corrections and
    /// 70.1% of runs-of-2+ typo words fixed with a host that keeps up, 16.8% with a host two keystrokes behind; after,
    /// 34 and 73.7% with either host. Gates: no more false corrections than before, and runs of 2+ stay above
    /// 72.5% (a clear gain over 70.1%) with both hosts.
    static let multiWordFalseCorrectionBudget = 34
    static let multiWordRun2PlusFloor = 0.725
    static let multiWordLaggedRun2PlusFloor = 0.725
    /// Clean text (every sentence typed at key centres) must come out exactly as typed.
    static let cleanTextErrorBudget = 0

    // MARK: Harness

    /// The host's text. With `lag` > 0, what the keyboard reads (`hostText`) is the text as it was `lag`
    /// keystrokes ago, while edits apply to the real text in order, as `UITextDocumentProxy` does with a slow host.
    private final class Document {
        var text = ""
        var lag = 0
        private var history: [String] = [""]
        func keystrokeDone() {
            guard lag > 0 else { return }
            history.append(text)
            if history.count > lag + 1 { history.removeFirst(history.count - lag - 1) }
        }
        var hostText: String { lag == 0 ? text : history[max(0, history.count - 1 - lag)] }
    }

    /// Keys within about one key pitch (the letters a slipping thumb inserts).
    private func neighbours(_ frames: [Character: CGRect], pitch: CGFloat) -> [Character: [Character]] {
        var out: [Character: [Character]] = [:]
        for (a, fa) in frames {
            out[a] = frames.filter { $0.key != a && hypot($0.value.midX - fa.midX, $0.value.midY - fa.midY) < pitch * 1.25 }
                .map(\.key).sorted()
        }
        return out
    }

    /// The letters the user actually aims at for `word` after edit noise (unchanged when the noise is off).
    private func plannedLetters(_ word: String, noise: EditNoise, forced: Bool, neighbours: [Character: [Character]],
                                rng: inout SeededRandom) -> [Character] {
        let c = Array(word.filter(\.isLetter))
        guard noise.isActive, !c.isEmpty else { return c }
        var out: [Character] = []
        var i = 0
        while i < c.count {
            if i + 1 < c.count, c[i] != c[i + 1], rng.uniform() < noise.transposition {
                out += [c[i + 1], c[i]]; i += 2; continue
            }
            if c.count > 1, rng.uniform() < noise.omission { i += 1; continue }
            out.append(c[i])
            if rng.uniform() < noise.doubled { out.append(c[i]) }
            if rng.uniform() < noise.insertion, let n = neighbours[c[i]], !n.isEmpty {
                out.append(n[Int(rng.next() % UInt64(n.count))])
            }
            i += 1
        }
        if forced && out == c {
            let pos = Int(rng.next() % UInt64(c.count))
            let near = neighbours[c[pos]] ?? []
            switch rng.next() % 5 {
            case 0 where c.count >= 3 && pos + 1 < c.count && c[pos] != c[pos + 1]:
                out.swapAt(pos, pos + 1)
            case 1 where c.count >= 3:
                out.remove(at: pos)
            case 2:
                out.insert(c[pos], at: pos)
            case 3 where !near.isEmpty:
                out.insert(near[Int(rng.next() % UInt64(near.count))], at: pos + 1)
            default:
                if !near.isEmpty { out[pos] = near[Int(rng.next() % UInt64(near.count))] }
            }
        }
        return out
    }

    /// One tap into the export, in Hex's unit grid: x 0...1 from q's left edge to p's right edge, y 0...1 over the three
    /// letter rows; a tap that lands on the space bar is y 1.25 with x along 0.25...0.75 of the bar.
    private func exportTap(_ point: CGPoint, grid: NativeKeyboardGridView, frames: (letters: [Character: CGRect], space: CGRect?)) {
        guard let export = tapExport, let space = frames.space else { return }
        let q = frames.letters["q"]!, pKey = frames.letters["p"]!, z = frames.letters["z"]!
        let x: Double, y: Double
        if case .space? = grid.resolvedKeyKind(at: point) {
            x = 0.25 + 0.5 * min(max(Double((point.x - space.minX) / space.width), 0), 1)
            y = 1.25
        } else {
            x = 0.05 + 0.9 * Double((point.x - q.midX) / (pKey.midX - q.midX))
            y = 1.0 / 6 + Double((point.y - q.midY) / (z.midY - q.midY)) * (2.0 / 3)
        }
        export.clockMs += 180
        export.taps.append(["x": [x], "y": [y], "t": [export.clockMs]])
    }

    private func makeGrid() -> NativeKeyboardGridView {
        let grid = NativeKeyboardGridView(frame: CGRect(x: 0, y: 0, width: 452, height: 220))
        grid.showNumberRow = false
        grid.page = .letters
        grid.layoutIfNeeded()
        return grid
    }

    var verbose = ProcessInfo.processInfo.environment["REPLAY_VERBOSE"] != nil

    /// Opt-in recording of every tap `replay` makes in Hex's tap-replay schema (see `testExportCommonTapRecording`).
    var tapExport: TapExport?
    final class TapExport {
        var sentences: [[String: Any]] = []
        var typed: [[String: Any]] = []
        var taps: [[String: Any]] = []
        var clockMs = 0.0
    }

    func replay(_ sentences: [String], seed: UInt64, thumb: ThumbModel = ThumbModel(),
                touchModel: TouchModelStore? = nil, learn: Bool = false, hostLag: Int = 0,
                configure: ((KeyboardViewModel, NativeKeyboardGridView) -> Void)? = nil) throws -> Result {
        let grid = makeGrid()
        grid.touchModel = touchModel ?? TouchModelStore(defaults: nil)
        let personal = PersonalLanguage(defaults: nil)
        let frames = grid.letterAndSpaceFrames
        let space = try XCTUnwrap(frames.space)
        let pitchX = frames.letters["w"]!.midX - frames.letters["q"]!.midX
        let pitchY = frames.letters["a"]!.midY - frames.letters["q"]!.midY
        let midX = grid.bounds.midX
        let near = neighbours(frames.letters, pitch: pitchX)
        TextPredictionEngine.jointDebug = ProcessInfo.processInfo.environment["REPLAY_JOINT_DEBUG"] != nil ? { print($0) } : nil
        defer { TextPredictionEngine.jointDebug = nil }
        let lexicon = LanguageModel.shared
        var rng = SeededRandom(seed: seed)
        var result = Result()

        for sentence in sentences {
            let doc = Document()
            doc.lag = hostLag
            let vm = KeyboardViewModel()
            vm.insertTextHandler = { doc.text.append($0) }
            vm.deleteBackwardHandler = { if !doc.text.isEmpty { doc.text.removeLast() } }
            vm.documentContextBeforeInputProvider = { doc.hostText }
            vm.documentContextAfterInputProvider = { "" }
            vm.hasTextProvider = { !doc.text.isEmpty }
            vm.postProcessorProvider = { nil }
            vm.usePersonalLanguage(personal)
            vm.refreshState(hasFullAccess: true, needsInputModeSwitchKey: true, traits: FieldTraits())
            grid.letterPriorProvider = { vm.nextLetterPrior(forPrefix: $0) }
            grid.wordEndProbabilityProvider = { vm.wordEndProbability(forPrefix: $0) }
            grid.periodEndProbabilityProvider = { vm.periodEndProbability(forPrefix: $0) }
            if learn {
                vm.onWordCommitted = { grid.labelPendingTaps(word: $0, stood: $1) }
                vm.onEarlierWordRevised = { grid.discardHeldWord() }
            }
            configure?(vm, grid)

            let refWords = sentence.split(separator: " ").map(String.init)
            tapExport?.taps = []; tapExport?.clockMs = 0
            var forced = Set<Int>()
            if thumb.edits.burst > 0, refWords.count >= 3, rng.uniform() < thumb.edits.burst {
                let len = rng.uniform() < 0.5 ? 2 : 3
                let start = Int(rng.next() % UInt64(refWords.count - len + 1))
                forced = Set(start..<(start + len))
            }
            var rawTyped = ""
            var sentenceSpaceOnLetter = 0
            var skippedAfter: [Int] = []
            let trace = ProcessInfo.processInfo.environment["REPLAY_TRACE"].map { sentence.hasPrefix($0) } ?? false
            for (wi, word) in refWords.enumerated() {
                for ch in plannedLetters(word, noise: thumb.edits, forced: forced.contains(wi), neighbours: near, rng: &rng) {
                    guard let frame = frames.letters[ch] else { continue }
                    let inward = (frame.midX < midX ? 1.0 : -1.0) * thumb.inward
                    let x = frame.midX + CGFloat((inward + thumb.userBiasX + rng.gaussian() * thumb.sigmaX) * Double(pitchX))
                    let y = frame.midY + CGFloat((thumb.offsetY + thumb.userBiasY + rng.gaussian() * thumb.sigmaY) * Double(pitchY))
                    let point = CGPoint(x: x, y: y)
                    rawTyped.append(nearestLetter(point, frames.letters))
                    grid.activeWordPrefix = vm.activeWordPrefix
                    exportTap(point, grid: grid, frames: frames)
                    if trace { print("TRACE ch=\(ch) prefix=\(vm.activeWordPrefix) kind=\(String(describing: grid.resolvedKeyKind(at: point))) doc=\(doc.text)") }
                    switch grid.resolvedKeyKind(at: point) {
                    case .character(let raw, _)?:
                        if raw.count == 1, let letter = raw.lowercased().first, letter.isLetter {
                            vm.recordLetterTapGeometry(grid.letterLogLikelihoods(at: point))
                            grid.noteLetterTap(letter, at: point)
                        }
                        vm.handleCharacterTap(raw.lowercased())
                    case .space?:
                        if verbose {
                            print(String(format: "REPLAY-SPACE letter=%@ prefix=%@ dyFromLetter=%.2f dyFromSpaceTop=%.2f",
                                         String(ch), vm.activeWordPrefix, Double(point.y - frame.midY) / Double(pitchY),
                                         Double(point.y - space.minY) / Double(pitchY)))
                        }
                        vm.recordSpaceTapGeometry(grid.letterLogLikelihoods(at: point))
                        vm.handleSpaceTap()
                    default:
                        break // a tap that hit shift / delete / 123 is lost, as it would be for a person
                    }
                    doc.keystrokeDone()
                }
                rawTyped.append(" ")
                let isLast = wi == refWords.count - 1
                if !isLast && rng.uniform() < thumb.missedSpace { skippedAfter.append(wi); continue }
                let p = CGPoint(x: space.midX + CGFloat(rng.gaussian() * 0.25 * Double(pitchX)) * 2,
                                y: space.midY + CGFloat(rng.gaussian() * thumb.sigmaY * Double(pitchY)))
                grid.activeWordPrefix = vm.activeWordPrefix
                exportTap(p, grid: grid, frames: frames)
                let start = DispatchTime.now().uptimeNanoseconds
                switch grid.resolvedKeyKind(at: p) {
                case .character(let raw, _)?:
                    sentenceSpaceOnLetter += 1
                    vm.recordLetterTapGeometry(grid.letterLogLikelihoods(at: p))
                    vm.handleCharacterTap(raw.lowercased())
                default:
                    vm.recordSpaceTapGeometry(grid.letterLogLikelihoods(at: p))
                    vm.handleSpaceTap()
                }
                result.spaceDecodeMs.append(Double(DispatchTime.now().uptimeNanoseconds - start) / 1_000_000)
                doc.keystrokeDone()
            }

            let out = Self.words(doc.text)
            let ref = refWords.map { $0.lowercased() }
            let raw = Self.words(rawTyped)
            if let export = tapExport {
                export.sentences.append(["source": "aere-synthetic", "session": "seed\(seed)-\(export.sentences.count)",
                                         "words": refWords, "taps": export.taps])
                export.typed.append(["intended": ref, "typed": out])
            }
            if verbose {
                print("REPLAY-ERR ref=\(ref.joined(separator: " ")) | raw=\(raw.joined(separator: " ")) | out=\(out.joined(separator: " "))")
            }
            result.words += ref.count
            let sentenceErrors = Self.editDistance(out, ref)
            result.errors += sentenceErrors
            if sentenceSpaceOnLetter > 0 {
                result.spaceOnLetterTaps += sentenceSpaceOnLetter
                result.spaceOnLetterSentences += 1
                result.spaceOnLetterErrors += sentenceErrors
            }
            for wi in skippedAfter {
                result.missedSpaces += 1
                if zip(out, out.dropFirst()).contains(where: { $0 == ref[wi] && $1 == ref[wi + 1] }) {
                    result.missedSpacesSplit += 1
                }
            }
            result.rawErrors += Self.editDistance(raw, ref.map { $0.replacingOccurrences(of: "'", with: "") })
            if out.count == ref.count && raw.count == ref.count {
                for i in ref.indices where raw[i] == ref[i].replacingOccurrences(of: "'", with: "") && raw[i] == ref[i] && out[i] != ref[i] {
                    result.falseCorrections += 1
                }
                result.multi.add(Self.multiWordStats(ref: ref, raw: raw, out: out, lexicon: lexicon))
            }
        }
        return result
    }

    /// Aligned per-word metrics for one sentence (all three lists have the same length).
    static func multiWordStats(ref: [String], raw: [String], out: [String], lexicon: LanguageModel?) -> MultiWordStats {
        var m = MultiWordStats()
        m.alignedSentences = 1
        let refPlain = ref.map { $0.replacingOccurrences(of: "'", with: "") }
        let isTypo = ref.indices.map { raw[$0] != refPlain[$0] }
        var i = 0
        while i < ref.count {
            guard isTypo[i] else {
                m.cleanWords += 1
                if raw[i] == ref[i] && out[i] != ref[i] { m.falseCorrections += 1 }
                i += 1
                continue
            }
            var j = i
            while j < ref.count, isTypo[j] { j += 1 }
            let bucket = min(j - i, 3) - 1
            for k in i..<j {
                let fixed = out[k] == ref[k]
                m.runTotal[bucket] += 1
                if fixed { m.runFixed[bucket] += 1 }
                if lexicon?.contains(raw[k]) == true {
                    m.realWordTotal += 1
                    if fixed { m.realWordFixed += 1 }
                } else {
                    m.nonWordTotal += 1
                    if fixed { m.nonWordFixed += 1 }
                }
            }
            i = j
        }
        return m
    }

    private func nearestLetter(_ p: CGPoint, _ letters: [Character: CGRect]) -> Character {
        letters.min { a, b in
            hypot(a.value.midX - p.x, a.value.midY - p.y) < hypot(b.value.midX - p.x, b.value.midY - p.y)
        }!.key
    }

    static func words(_ text: String) -> [String] {
        text.lowercased()
            .replacingOccurrences(of: "’", with: "'")
            .split(whereSeparator: { $0 == " " || $0 == "\n" })
            .map { $0.trimmingCharacters(in: CharacterSet(charactersIn: ".,!?;:")) }
            .filter { !$0.isEmpty }
    }

    static func editDistance(_ a: [String], _ b: [String]) -> Int {
        if a.isEmpty { return b.count }
        if b.isEmpty { return a.count }
        var prev = Array(0...b.count)
        for i in 1...a.count {
            var cur = [i] + Array(repeating: 0, count: b.count)
            for j in 1...b.count {
                cur[j] = min(prev[j] + 1, cur[j - 1] + 1, prev[j - 1] + (a[i - 1] == b[j - 1] ? 0 : 1))
            }
            prev = cur
        }
        return prev[b.count]
    }
}

/// SplitMix64 + Box-Muller: deterministic across runs and platforms.
struct SeededRandom {
    private var state: UInt64
    private var spare: Double?

    init(seed: UInt64) { state = seed &+ 0x9E3779B97F4A7C15 }

    mutating func next() -> UInt64 {
        state &+= 0x9E3779B97F4A7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58476D1CE4E5B9
        z = (z ^ (z >> 27)) &* 0x94D049BB133111EB
        return z ^ (z >> 31)
    }

    mutating func uniform() -> Double { Double(next() >> 11) / Double(1 << 53) }

    mutating func gaussian() -> Double {
        if let s = spare { spare = nil; return s }
        let u1 = max(uniform(), 1e-12), u2 = uniform()
        let r = (-2 * log(u1)).squareRoot()
        spare = r * sin(2 * .pi * u2)
        return r * cos(2 * .pi * u2)
    }
}

// MARK: - Realistic live mode (docs/benchmarks/eval-protocol.md)

/// What happened to the taps of a realistic replay that didn't simply type a letter or a space.
struct LiveTapStats: CustomStringConvertible {
    /// Taps outside the keys' band, or on the globe / mic: lost, as the live harness drops them.
    var lostTaps = 0
    /// Taps on the emoji key. The emoji keyboard comes up, so the rest of that sentence's taps are lost.
    var derails = 0
    var returns = 0
    var deletes = 0
    var pageSwitches = 0
    var shifts = 0

    mutating func add(_ o: LiveTapStats) {
        lostTaps += o.lostTaps; derails += o.derails; returns += o.returns
        deletes += o.deletes; pageSwitches += o.pageSwitches; shifts += o.shifts
    }

    var description: String {
        "lost=\(lostTaps) derails=\(derails) returns=\(returns) deletes=\(deletes) pages=\(pageSwitches) shifts=\(shifts)"
    }
}

/// Where the simulated thumbs go for space on a keyboard with a half of it on each side.
enum SpaceAim: String {
    /// Always the left half, as every number before December 24, 2026 was measured.
    case leftHalf = "left"
    /// The half nearest the tap before it (by the half's touch area): the thumb that typed the word's last letter also
    /// types the space. Real people may use one thumb for every space, or the other one than for the letter, so the two
    /// aims are reported side by side rather than one replacing the other.
    case nearestHalf = "nearest"
}

/// A tap of `replayLive` and what the grid made of it.
struct ReplayedTap {
    /// The letter, "." or " " the thumb went for.
    let aimedAt: Character
    let point: CGPoint
    /// The key it resolved to; nil where there is none, or outside the keys' band.
    let kind: NativeKeyKind?
    /// The emoji keyboard was already up, so the tap never reached the keys.
    let derailed: Bool
}

/// Where a simulated thumb comes down for a key: the key (" " for space), its faces (two for g, v and space on a split
/// keyboard) and the tap before it. Has to draw the same number of randoms for every tap, so runs stay comparable.
typealias TapPlacement = (_ key: Character, _ faces: [CGRect], _ last: CGPoint?, _ rng: inout SeededRandom) -> CGPoint

extension TypingReplayTests {
    /// Realistic live mode: the keyboard the live harness (benchmarks/, AereBench `testTyping`) taps on the closed
    /// iPhone Duo, with the same rules for taps that miss the letters. The default `replay` stays as it was (its gates
    /// and budgets depend on it). Differences from `replay`:
    /// - The grid is the live one: 452 pt wide at its own preferred height, with 123 · globe · emoji · space · "." ·
    ///   return in the bottom row (the default settings).
    /// - A tap outside the keys' band (half a row pitch above the top row's centre to half a row pitch below the space
    ///   bar's centre, `Keymap.keyBand` in the harness) is lost, never sent to space. So is a tap on the globe or mic.
    /// - A tap on "." types ".", on return types a return, on delete deletes, on shift / 123 / #+= changes the
    ///   keyboard's state (and the following taps land on the page that is up). A tap on the emoji key brings up the
    ///   emoji keyboard: the rest of that sentence is lost (the live run once lost 8 sentences to one such tap).
    /// - Letters are sent with the keyboard's shift state, touch offsets are learned as in the app (fresh store), and
    ///   the App Group's learned words are emptied for the run and restored after it.
    /// - Sentences may hold punctuation and digits: "." is tapped with the same thumb noise on the "." key; other
    ///   symbols and digits are typed exactly on the 123 page, which stays up until the next space (so that space is
    ///   resolved on the 123 page, as a person's would be); apostrophes are left to autocorrect, as in the live
    ///   plans. A sentence that ends in . , ! or ? gets no final space (it is sent as it is); one of letters ends with
    ///   a space, as in the live plans. Scoring uses `words()` on the reference too (case and edge punctuation
    ///   ignored).
    /// For sentences of letters and spaces the random draws are the same as `replay`'s, so seed 23 is plan
    /// `taps-test-s23` of the live harness.
    ///
    /// `layout`: any other keyboard of the matrix. The split ones have no "." key, so their sentences need to be letters.
    /// `spaceAim`: which half of a split space bar the thumbs go for (`SpaceAim`). It changes no random draw, so runs with
    /// either aim have the same scatter on every tap.
    /// `typesOn`: the next tap always comes within `NativeKeyboardGridView.emojiWait`, so an emoji key that waits becomes
    /// a space. Without it every pause is longer than that. Real typing lies between.
    /// `placeTap` replaces `thumb`'s and `spaceAim`'s idea of where letters and spaces land (`SplitTypingBenchmark`); `onTap`
    /// sees every tap with the key it resolved to.
    func replayLive(_ sentences: [String], seed: UInt64, thumb: ThumbModel = ThumbModel(), set: String = "",
                    layout: KeyboardTestLayout = .duoClosed, spaceAim: SpaceAim = .leftHalf, hostLag: Int = 0, records: (([String: Any]) -> Void)? = nil,
                    placeTap: TapPlacement? = nil, typesOn: Bool = false, onTap: ((ReplayedTap) -> Void)? = nil,
                    wordHook: ((_ sentence: Int, _ word: Int, _ typed: String, _ taps: [[Character: Double]]) -> Void)? = nil) throws -> Result {
        let savedLearned = AppGroupConfig.learnedWords
        let savedLearn = AppGroupConfig.learnTouchOffsetsEnabled
        AppGroupConfig.learnedWords = []
        AppGroupConfig.learnTouchOffsetsEnabled = true
        defer {
            AppGroupConfig.learnedWords = savedLearned
            AppGroupConfig.learnTouchOffsetsEnabled = savedLearn
        }
        let grid = Self.makeLiveGrid(layout)
        grid.touchModel = TouchModelStore(defaults: nil)
        let personal = PersonalLanguage(defaults: nil)
        let frames = grid.letterAndSpaceFrames
        let space = try XCTUnwrap(frames.space)
        // Each half of the space bar: the face the thumb goes for, and the area that takes its touch.
        var spaceHalves: [(face: CGRect, touch: CGRect)] = []
        for (drawn, touch) in zip(grid.renderedKeyFrames, grid.renderedHitFrames) {
            if case .space = drawn.kind { spaceHalves.append((drawn.visualFrame, touch.hitFrame)) }
        }
        var letterFaces: [Character: [CGRect]] = [:]
        for key in grid.renderedKeyFrames {
            if let letter = key.kind.letter { letterFaces[letter, default: []].append(key.visualFrame) }
        }
        /// The space the thumb goes for after a tap at `last`.
        func spaceTarget(after last: CGPoint?) -> CGRect {
            guard spaceAim == .nearestHalf, let last else { return space }
            func distance(_ r: CGRect) -> CGFloat {
                hypot(max(r.minX - last.x, 0, last.x - r.maxX), max(r.minY - last.y, 0, last.y - r.maxY))
            }
            return spaceHalves.min { distance($0.touch) < distance($1.touch) }?.face ?? space
        }
        // Where the live row has no "." (landscape closed, the split) it is typed on the 123 page, like the other symbols.
        let period = grid.renderedKeyFrames.first { $0.kind == .character(raw: ".", isTopRowLetter: false) }?.visualFrame
        let pitchX = frames.letters["w"]!.midX - frames.letters["q"]!.midX
        let pitchY = frames.letters["a"]!.midY - frames.letters["q"]!.midY
        let band = (frames.letters["q"]!.midY - pitchY / 2)...(space.midY + pitchY / 2)
        let midX = grid.bounds.midX
        let lexicon = LanguageModel.shared
        if ProcessInfo.processInfo.environment["REPLAY_TRACE"] != nil {
            for item in grid.renderedKeyFrames { print("TRACE-KEY \(item.kind) \(item.visualFrame)") }
        }
        var rng = SeededRandom(seed: seed)
        var result = Result()
        // With the neural next-word model on, the keyboard runs its forward pass at each word boundary while the
        // person types the next word, so on a phone its distribution is usually cached by the next space. The replay
        // types with no time in between. REPLAY_NEURAL_PAUSE=1 gives it that pause (outside the timed taps). It is
        // opt-in: in the simulator the forward pass runs on the CPU and the pause makes dev400 take ~40 min, not
        // ~40 s, and the judge's baseline was measured without it.
        let neuralPause = ProcessInfo.processInfo.environment["REPLAY_NEURAL_PAUSE"] == "1" ? TextPredictionEngine() : nil
        func boundaryPause(_ text: String) {
            guard let engine = neuralPause, let neural = engine.activeNeural,
                  let tokens = engine.neuralContext(before: text, activeWord: "") else { return }
            _ = neural.computeNow(tokens)
        }

        for (si, sentence) in sentences.enumerated() {
            let doc = Document()
            doc.lag = hostLag
            let vm = KeyboardViewModel()
            vm.nextTurn = { $0() } // the replay never lets the main loop run
            vm.insertTextHandler = { doc.text.append($0) }
            vm.deleteBackwardHandler = { if !doc.text.isEmpty { doc.text.removeLast() } }
            vm.documentContextBeforeInputProvider = { doc.hostText }
            vm.documentContextAfterInputProvider = { "" }
            vm.hasTextProvider = { !doc.text.isEmpty }
            vm.postProcessorProvider = { nil }
            vm.usePersonalLanguage(personal)
            vm.refreshState(hasFullAccess: true, needsInputModeSwitchKey: true, traits: FieldTraits())
            grid.letterPriorProvider = { vm.nextLetterPrior(forPrefix: $0) }
            grid.wordEndProbabilityProvider = { vm.wordEndProbability(forPrefix: $0) }
            grid.periodEndProbabilityProvider = { vm.periodEndProbability(forPrefix: $0) }
            vm.onWordCommitted = { grid.labelPendingTaps(word: $0, stood: $1) }
            vm.onEarlierWordRevised = { grid.discardHeldWord() }

            let trace = ProcessInfo.processInfo.environment["REPLAY_TRACE"].map { sentence.hasPrefix($0) } ?? false
            var derailed = false
            var stats = LiveTapStats()
            var tapCount = 0
            var lastTap: CGPoint?
            var lost: [Int] = []
            // `wordHook` (analysis only): the letters the view model holds when each word is committed, and their taps.
            var wordTaps: [[Character: Double]] = []
            var capturedWord = -1
            func capture(_ wi: Int) {
                guard let wordHook, capturedWord != wi, !vm.activeWordPrefix.isEmpty else { return }
                wordHook(si, wi, vm.activeWordPrefix, wordTaps)
                capturedWord = wi
            }
            func sync() {
                grid.page = vm.page
                grid.shiftState = vm.shiftState
                grid.activeWordPrefix = vm.activeWordPrefix
            }
            /// One tap at `p`, as the live keyboard would take it.
            func tap(_ p: CGPoint, for key: Character) {
                defer { tapCount += 1; lastTap = p }
                sync()
                guard !derailed, band.contains(p.y) else {
                    onTap?(ReplayedTap(aimedAt: key, point: p, kind: nil, derailed: derailed))
                    stats.lostTaps += 1; lost.append(tapCount); return
                }
                if trace { print("TRACE-LIVE prefix=\(vm.activeWordPrefix) kind=\(String(describing: grid.resolvedKeyKind(at: p))) at=(\(Int(p.x)),\(Int(p.y))) doc=\(doc.text.debugDescription)") }
                let kind = grid.resolvedKeyKind(at: p)
                onTap?(ReplayedTap(aimedAt: key, point: p, kind: kind, derailed: false))
                switch kind {
                case .character(let raw, _)?:
                    if grid.page == .letters, raw.count == 1, let letter = raw.lowercased().first, letter.isLetter {
                        let geometry = grid.letterLogLikelihoods(at: p)
                        if wordHook != nil { wordTaps.append(geometry) }
                        vm.recordLetterTapGeometry(geometry)
                        grid.noteLetterTap(letter, at: p)
                        vm.handleCharacterTap(vm.shiftState.isUppercased ? raw.uppercased() : raw.lowercased())
                    } else {
                        if raw == ",", grid.commaMayBeSpace(at: p) { vm.recordCommaBesideSpace() }
                        vm.handleCharacterTap(raw)
                    }
                case .space?:
                    // As the grid does before it commits a space (`commitSpace`): where it landed among the letters.
                    if grid.page == .letters { vm.recordSpaceTapGeometry(grid.letterLogLikelihoods(at: p)) }
                    vm.handleSpaceTap(); wordTaps.removeAll()
                case .returnKey?: vm.handleReturnTap(); stats.returns += 1
                case .delete?: vm.beginDeletePress(); vm.endDeletePress(); stats.deletes += 1
                case .shift?: vm.handleShiftTap(); stats.shifts += 1
                case .pageToggle?: vm.toggleNumberPage(); stats.pageSwitches += 1
                case .symbolToggle?: vm.toggleSymbolPage(); stats.pageSwitches += 1
                case .emoji? where typesOn && grid.emojiMayBeSpace(at: p):
                    vm.recordSpaceTapGeometry(grid.letterLogLikelihoods(at: p))
                    vm.handleSpaceTap(); wordTaps.removeAll()
                case .emoji?: derailed = true; stats.derails += 1; lost.append(tapCount)
                default: stats.lostTaps += 1; lost.append(tapCount) // globe, mic, or nothing there
                }
                doc.keystrokeDone()
            }
            func aimed(at frame: CGRect) -> CGPoint {
                let inward = (frame.midX < midX ? 1.0 : -1.0) * thumb.inward
                return CGPoint(x: frame.midX + CGFloat((inward + thumb.userBiasX + rng.gaussian() * thumb.sigmaX * thumb.letterScatter) * Double(pitchX)),
                               y: frame.midY + CGFloat((thumb.offsetY + thumb.userBiasY + rng.gaussian() * thumb.sigmaY * thumb.letterScatter) * Double(pitchY)))
            }

            let tokens = sentence.split(separator: " ").map(String.init)
            var rawTyped = ""
            boundaryPause(doc.text)
            for (wi, token) in tokens.enumerated() {
                for ch in token {
                    if ch.isLetter, let frame = frames.letters[Character(ch.lowercased())] {
                        // Back to the letters (an exact ABC tap) after digits or symbols inside a word ("1st").
                        if vm.page != .letters && !derailed { vm.toggleNumberPage() }
                        let letter = Character(ch.lowercased())
                        let p = placeTap?(letter, letterFaces[letter] ?? [frame], lastTap, &rng) ?? aimed(at: frame)
                        rawTyped.append(nearestLetter(p, frames.letters))
                        tap(p, for: letter)
                    } else if ch == ".", vm.page == .letters, let period {
                        capture(wi)
                        rawTyped.append(".")
                        tap(aimed(at: period), for: ".")
                    } else if ch == "'" || ch == "\u{2019}" {
                        continue
                    } else {
                        // Digits and other symbols: an exact trip to the 123 page, which stays up until the next
                        // space (so that space lands on the 123 page's keys, as it does for a person).
                        if !ch.isNumber { capture(wi) }
                        rawTyped.append(ch)
                        if !derailed {
                            if vm.page == .letters { vm.toggleNumberPage() }
                            sync()
                            vm.handleCharacterTap(String(ch))
                            doc.keystrokeDone()
                        }
                        tapCount += 1
                    }
                }
                rawTyped.append(" ")
                let isLast = wi == tokens.count - 1
                // A message that ends in punctuation is sent as it is: no space after its last mark (the mark has
                // already committed the last word). A sentence of letters ends with a space, as in the live plans.
                if isLast, let mark = token.last, ".,!?".contains(mark) { continue }
                if !isLast && rng.uniform() < thumb.missedSpace { continue }
                let target = spaceTarget(after: lastTap)
                let p: CGPoint
                if let placeTap {
                    p = placeTap(" ", spaceHalves.map(\.face), lastTap, &rng)
                } else {
                    let sideways = rng.gaussian() * (thumb.sigmaX == 0 ? 0 : 0.25) * thumb.spaceScatter
                    p = CGPoint(x: target.midX + CGFloat(sideways * Double(pitchX)) * 2,
                                y: target.midY + CGFloat(rng.gaussian() * thumb.sigmaY * thumb.spaceScatter * Double(pitchY)))
                }
                capture(wi)
                result.spaceTaps += 1
                if target.midX > midX { result.rightSpaceTaps += 1 }
                if !spaceHalves.contains(where: { $0.touch.contains(p) }) { result.spaceTapsOutside += 1 }
                let start = DispatchTime.now().uptimeNanoseconds
                tap(p, for: " ")
                result.spaceDecodeMs.append(Double(DispatchTime.now().uptimeNanoseconds - start) / 1_000_000)
                boundaryPause(doc.text)
            }

            let out = Self.words(doc.text)
            let ref = Self.words(sentence)
            let raw = Self.words(rawTyped)
            if verbose {
                print("REPLAY-LIVE ref=\(ref.joined(separator: " ")) | raw=\(raw.joined(separator: " ")) | out=\(out.joined(separator: " ")) | \(stats)")
            }
            result.words += ref.count
            result.errors += Self.editDistance(out, ref)
            result.rawErrors += Self.editDistance(raw, ref.map { $0.replacingOccurrences(of: "'", with: "") })
            if out.count == ref.count && raw.count == ref.count {
                for i in ref.indices where raw[i] == ref[i] && out[i] != ref[i] { result.falseCorrections += 1 }
                result.multi.add(Self.multiWordStats(ref: ref, raw: raw, out: out, lexicon: lexicon))
            }
            result.live.add(stats)
            records?([
                "type": "typing", "plan": "\(set)-s\(seed)", "id": String(format: "%@-%03d", set, si), "ref": sentence,
                "raw": raw.joined(separator: " "), "out": doc.text, "taps": tapCount, "lost": lost, "retried": false,
                "lat_ms": [Any](), "dur_s": 0,
            ])
        }
        return result
    }

    /// The keyboard grid the live harness taps on the closed iPhone Duo (452 pt view, default bottom row), or the same
    /// on another keyboard of the matrix.
    static func makeLiveGrid(_ layout: KeyboardTestLayout = .duoClosed) -> NativeKeyboardGridView {
        let grid = NativeKeyboardGridView(frame: CGRect(x: 0, y: 0, width: layout.width, height: 220))
        grid.phoneLandscapeOverride = layout.isPhoneLandscape
        grid.showNumberRow = layout.showsNumberRow
        grid.showGlobeKey = true
        grid.showEmojiKey = true
        grid.needsInputModeSwitchKey = layout.bottomRow == nil || layout.needsGlobe
        grid.splitKeyboardEnabled = layout.isSplit
        grid.bottomRowLayout = layout.bottomRow
        grid.page = .letters
        grid.layoutIfNeeded()
        grid.frame = CGRect(x: 0, y: 0, width: layout.width, height: grid.preferredGridHeight)
        grid.setNeedsLayout()
        grid.layoutIfNeeded()
        return grid
    }

    /// The same misspelled word, each key hit at the same place, is corrected to the same word on every keyboard: how wide
    /// the keys are or where the split runs says nothing about which word was meant. Where on the key does: "worlf" is
    /// "world" (d is next to f) until the taps land right of the middle, away from d; then it is "wolf".
    func testATypoIsCorrectedTheSameInEveryLayout() throws {
        var thumb = ThumbModel()
        thumb.sigmaX = 0; thumb.sigmaY = 0; thumb.offsetY = 0; thumb.inward = 0; thumb.missedSpace = 0
        for typed in ["the worlf", "my freinds", "it is wprking", "see you tomorroe", "that was graet", "on the wau", "thats helo"] {
            for bias in [-0.2, -0.1, 0, 0.05, 0.1, 0.15, 0.2] {
                thumb.userBiasX = bias
                var results: [String: String] = [:]
                for layout in KeyboardTestLayout.all {
                    _ = try replayLive([typed], seed: 23, thumb: thumb, layout: layout,
                                       records: { results[layout.name] = $0["out"] as? String })
                }
                print("TYPO \(typed) \(bias): \(Set(results.values).sorted())")
                XCTAssertEqual(Set(results.values).count, 1, "\(typed), \(bias) keys right of the middle: \(results)")
            }
        }
    }

    /// Seeds 23–25 of a sentence set in realistic live mode, summed (the live harness's three rounds).
    @discardableResult
    func liveRun(_ sentences: [String], set: String, seeds: [UInt64] = [23, 24, 25]) throws -> Result {
        var total = Result()
        let writer = EvalRecordWriter(name: "typing-\(set)", kb: "aere-replay")
        let sink: (([String: Any]) -> Void)? = writer.map { w in { record in w.write(record) } }
        // Calibration experiments only (the judge never sets it): a host whose text lags N keystrokes behind.
        let lag = ProcessInfo.processInfo.environment["REPLAY_LIVE_HOST_LAG"].flatMap(Int.init) ?? 0
        for seed in seeds {
            let r = try replayLive(sentences, seed: seed, set: set, hostLag: lag, records: sink)
            total.words += r.words; total.errors += r.errors; total.rawErrors += r.rawErrors
            total.falseCorrections += r.falseCorrections; total.spaceDecodeMs += r.spaceDecodeMs
            total.multi.add(r.multi); total.live.add(r.live)
        }
        let fc100 = 100.0 * Double(total.multi.falseCorrections) / Double(max(1, total.multi.cleanWords))
        print(String(format: "JUDGE typing mode=realistic set=%@ seeds=%@ words=%d wer=%.2f raw=%.2f fc=%d clean=%d fc100=%.2f ",
                     set, seeds.map(String.init).joined(separator: ","), total.words, total.wer * 100, total.rawWER * 100,
                     total.multi.falseCorrections, total.multi.cleanWords, fc100) + total.live.description)
        if let path = writer?.path { print("JUDGE records \(path)") }
        return total
    }

    /// Calibration: realistic mode on the live harness's own sentences and seeds (live Aere: 15.5% WER).
    func testRealisticLiveHeldOutSeeds23to25() throws {
        let r = try liveRun(TypingReplayCorpus.test, set: "test")
        XCTAssertLessThan(r.wer, r.rawWER, "autocorrect must beat raw keys")
    }

    /// The held-out sentences typed by the same thumbs on every keyboard, one row each. The thumbs' scatter is the closed
    /// Duo's in points, not in keys: wider keys don't make a thumb less exact. The closed Duo's row is seed 23 of
    /// `testRealisticLiveHeldOutSeeds23to25`, whose gates are unchanged. The others are reported; gates come once there
    /// are a few runs to set them by.
    /// A split keyboard gets a second row, `layout-typing-space`: the same taps with the spaces typed on the nearest half.
    /// `TEST_RUNNER_LAYOUT_SEEDS=23,24,25` sums more rounds (the judge and the tests use seed 23 alone), and
    /// `TEST_RUNNER_LAYOUT_NAMES=duo-open` keeps the layouts whose name starts so.
    func testRealisticLiveEveryLayout() throws {
        let environment = ProcessInfo.processInfo.environment
        let seeds = (environment["LAYOUT_SEEDS"] ?? "23").split(separator: ",").compactMap { UInt64($0) }
        let closed = KeyboardTestLayout.duoClosed.metrics
        for layout in KeyboardTestLayout.all where layout.name.hasPrefix(environment["LAYOUT_NAMES"] ?? "") {
            let m = layout.metrics
            var thumb = ThumbModel()
            thumb.sigmaX *= Double(closed.keyPitch / m.keyPitch)
            thumb.sigmaY *= Double(closed.rowPitch / m.rowPitch)
            thumb.offsetY *= Double(closed.rowPitch / m.rowPitch)
            func typed(_ aim: SpaceAim) throws -> Result {
                var total = Result()
                for seed in seeds {
                    let r = try replayLive(TypingReplayCorpus.test, seed: seed, thumb: thumb, set: "test", layout: layout, spaceAim: aim)
                    total.words += r.words; total.errors += r.errors; total.rawErrors += r.rawErrors
                    total.multi.add(r.multi); total.live.add(r.live)
                    total.spaceTaps += r.spaceTaps; total.rightSpaceTaps += r.rightSpaceTaps
                    total.spaceTapsOutside += r.spaceTapsOutside
                }
                return total
            }
            func numbers(_ r: Result) -> String {
                String(format: "words=%d wer=%.2f raw=%.2f fc100=%.2f ", r.words, r.wer * 100, r.rawWER * 100,
                       100.0 * Double(r.multi.falseCorrections) / Double(max(1, r.multi.cleanWords)))
            }
            let r = try typed(.leftHalf)
            print("JUDGE layout-typing layout=\(layout.name) " + numbers(r) + r.live.description)
            XCTAssertLessThanOrEqual(r.wer, r.rawWER, "\(layout): autocorrect must not make typing worse")

            guard layout.isSplit, m.isWide else { continue }
            let near = try typed(.nearestHalf)
            print("JUDGE layout-typing-space layout=\(layout.name) aim=\(SpaceAim.nearestHalf.rawValue) " + numbers(near)
                + "spaces=\(near.spaceTaps) right=\(near.rightSpaceTaps) outside=\(near.spaceTapsOutside) "
                + "left-aim-outside=\(r.spaceTapsOutside) " + near.live.description)
            XCTAssertGreaterThan(near.rightSpaceTaps, 0, "\(layout): some words end on the right half")
            XCTAssertLessThan(near.rightSpaceTaps, near.spaceTaps, "\(layout): and some on the left")
            XCTAssertLessThanOrEqual(near.wer, near.rawWER, "\(layout): autocorrect must not make typing worse")
        }
    }

    /// Where a layout's wrong words come from: the same thumbs, then with exact spaces, exact letters, and the sentences
    /// a tap on the emoji key cut short left out. `TEST_RUNNER_WHERE_ERRORS=<layout name prefix, or all>`.
    func testWhereErrorsComeFrom() throws {
        guard let names = ProcessInfo.processInfo.environment["WHERE_ERRORS"] else { throw XCTSkip("set WHERE_ERRORS") }
        let closed = KeyboardTestLayout.duoClosed.metrics
        for layout in KeyboardTestLayout.all where names == "all" || layout.name.hasPrefix(names) {
            let m = layout.metrics
            var thumb = ThumbModel()
            thumb.sigmaX *= Double(closed.keyPitch / m.keyPitch)
            thumb.sigmaY *= Double(closed.rowPitch / m.rowPitch)
            thumb.offsetY *= Double(closed.rowPitch / m.rowPitch)
            print(String(format: "WHERE %@ pitch=%.1f row=%.1f", layout.name, m.keyPitch, m.rowPitch))
            for (what, letters, spaces) in [("as is", 1.0, 1.0), ("exact spaces", 1.0, 0.0), ("exact letters", 0.0, 1.0)] {
                for aim in layout.isSplit ? [SpaceAim.leftHalf, .nearestHalf] : [.leftHalf] {
                    var t = thumb
                    t.letterScatter = letters; t.spaceScatter = spaces
                    var kept = (words: 0, errors: 0), cut = (sentences: 0, words: 0, errors: 0)
                    let r = try replayLive(TypingReplayCorpus.test, seed: 23, thumb: t, set: "test", layout: layout, spaceAim: aim,
                                           records: { record in
                        let ref = Self.words(record["ref"] as? String ?? ""), out = Self.words(record["out"] as? String ?? "")
                        let e = Self.editDistance(out, ref)
                        if (record["lost"] as? [Int] ?? []).count > 3 { cut.sentences += 1; cut.words += ref.count; cut.errors += e }
                        else { kept.words += ref.count; kept.errors += e }
                    })
                    print(String(format: "WHERE %@ | %@ | %@ | wer=%.2f without-cut-sentences=%.2f cut: %d sentences, %d of %d words | ",
                                 layout.name, aim.rawValue, what, r.wer * 100, 100 * Double(kept.errors) / Double(max(1, kept.words)),
                                 cut.sentences, cut.errors, cut.words) + r.live.description)
                }
            }
        }
    }

    func testRealisticLiveDev400() throws {
        let r = try liveRun(EvalCorpus.dev400, set: "dev400")
        XCTAssertLessThan(r.wer, r.rawWER, "autocorrect must beat raw keys")
    }

    /// The locked set: final judging only (TEST_RUNNER_EVAL_LOCKED=1). Never tune on its output.
    func testRealisticLiveLocked300() throws {
        guard EvalCorpus.lockedRunAllowed else { throw XCTSkip("locked set: set TEST_RUNNER_EVAL_LOCKED=1 (judging only)") }
        try liveRun(EvalCorpus.locked300, set: "locked300")
    }

    /// The realistic grid has the live keymap's geometry (closed Duo: 43.5 pt key pitch, rows 56 pt apart, and
    /// 123 · globe · emoji · space · "." · return in the bottom row).
    func testRealisticLiveGridMatchesLiveKeymap() throws {
        let grid = Self.makeLiveGrid()
        let frames = grid.letterAndSpaceFrames
        let q = try XCTUnwrap(frames.letters["q"]), w = try XCTUnwrap(frames.letters["w"]), a = try XCTUnwrap(frames.letters["a"])
        let space = try XCTUnwrap(frames.space)
        XCTAssertEqual(w.midX - q.midX, 43.5, accuracy: 0.5, "key pitch")
        XCTAssertEqual(a.midY - q.midY, 56, accuracy: 0.5, "row pitch")
        XCTAssertEqual(space.midY - q.midY, 168, accuracy: 0.5, "space bar three rows below q")
        let kinds = grid.renderedKeyFrames.map(\.kind)
        XCTAssertTrue(kinds.contains(.character(raw: ".", isTopRowLetter: false)))
        XCTAssertTrue(kinds.contains(.returnKey))
        XCTAssertTrue(kinds.contains(.emoji))
        XCTAssertTrue(kinds.contains(.globe))
        let bottom = grid.renderedKeyFrames.filter { $0.visualFrame.minY >= space.minY - 1 }
            .map { "\($0.kind)@\(Int($0.visualFrame.minX))-\(Int($0.visualFrame.maxX))" }
        print("JUDGE grid size=\(grid.bounds.size) q=\(q) space=\(space) " + bottom.joined(separator: " "))
    }
}
