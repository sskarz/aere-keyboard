import AVFAudio
import UIKit
import XCTest

/// Hot-path benchmarks for the keyboard. Each case reports median / p95 wall time and asserts a generous
/// budget (simulator numbers; a device is usually 1–3× slower than an M-series Mac simulator).
/// Results are printed as `PERF <name> median=… p95=… n=…` and appended to `perf-results.txt` in the
/// test's tmp dir so before/after runs can be compared.
@MainActor
final class PerformanceBenchmarks: XCTestCase {
    struct Result { let name: String; let median: Double; let p95: Double; let n: Int }

    override func setUp() async throws {
        try await super.setUp()
        AppGroupConfig.autocorrectEnabled = true
        AppGroupConfig.autoCapitalizationEnabled = true
        AppGroupConfig.showNumberRow = false
    }

    /// Runs `body` `iterations` times (after `warmup` untimed runs) and returns per-run milliseconds.
    @discardableResult
    private func bench(_ name: String, iterations: Int, warmup: Int = 2, budgetMedianMs: Double,
                       _ body: () -> Void) -> Result {
        for _ in 0..<warmup { body() }
        var samples: [Double] = []
        samples.reserveCapacity(iterations)
        for _ in 0..<iterations {
            let start = DispatchTime.now().uptimeNanoseconds
            body()
            samples.append(Double(DispatchTime.now().uptimeNanoseconds - start) / 1_000_000)
        }
        return report(name, samples: samples, budgetMedianMs: budgetMedianMs)
    }

    private func report(_ name: String, samples unsorted: [Double], budgetMedianMs: Double) -> Result {
        let samples = unsorted.sorted()
        let iterations = samples.count
        let result = Result(name: name, median: samples[samples.count / 2],
                            p95: samples[min(samples.count - 1, Int(Double(samples.count) * 0.95))], n: iterations)
        let line = String(format: "PERF %@ median=%.3fms p95=%.3fms n=%d", name, result.median, result.p95, iterations)
        print(line)
        if let url = FileManager.default.temporaryDirectory.appendingPathComponent("perf-results.txt") as URL?,
           let data = (line + "\n").data(using: .utf8) {
            if let handle = try? FileHandle(forWritingTo: url) {
                handle.seekToEndOfFile(); handle.write(data); try? handle.close()
            } else {
                try? data.write(to: url)
            }
        }
        XCTAssertLessThan(result.median, budgetMedianMs, "\(name) median over budget")
        return result
    }

    private static let sentences = [
        "I was going to the store yesterday but it was closed",
        "Thanks so much for the help with the project this week",
        "Can we meet tomorrow afternoon to talk about the plan",
        "The quick brown fox jumps over the lazy dog again",
    ]

    // MARK: Language model + prediction

    func testPerfLanguageModelOpen() throws {
        let url = try XCTUnwrap(Bundle(for: LanguageModel.self).url(forResource: "en_US", withExtension: "kbdict"))
        bench("lm.open", iterations: 20, budgetMedianMs: 30) {
            _ = LanguageModel(url: url)
        }
    }

    /// Suggestions after every keystroke of real sentences (what the bar does on each tap).
    func testPerfSuggestionsPerKeystroke() throws {
        _ = try XCTUnwrap(LanguageModel.shared)
        var contexts: [String] = []
        for sentence in Self.sentences {
            var typed = ""
            for ch in sentence { typed.append(ch); contexts.append(typed) }
        }
        let engine = TextPredictionEngine()
        var i = 0
        bench("engine.suggestions/keystroke", iterations: contexts.count * 2, budgetMedianMs: 8) {
            _ = engine.suggestions(forContextBeforeInput: contexts[i % contexts.count] + (i >= contexts.count ? " " : ""),
                                   enabled: true)
            i += 1
        }
    }

    /// The autocorrect decision taken on every space.
    func testPerfAutocorrectOnSpace() throws {
        _ = try XCTUnwrap(LanguageModel.shared)
        let typos = ["I was goign", "to teh", "beacuse it", "somthing", "realy good", "tomorow we", "definately", "thier house"]
        let engine = TextPredictionEngine()
        var i = 0
        bench("engine.pendingAutocorrect/space", iterations: 160, budgetMedianMs: 8) {
            engine.invalidateCache()
            _ = engine.pendingAutocorrect(forContextBeforeInput: typos[i % typos.count], enabled: true)
            i += 1
        }
    }

    /// The two-word search (one restart from the root, typos allowed in each half) on glued tokens, typo'd words and
    /// gibberish, cold: it runs inside the space bar's analysis of every non-word.
    func testPerfSplitSearch() throws {
        let lm = try XCTUnwrap(LanguageModel.shared)
        let decoder = AutocorrectDecoder(lm: lm)
        let tokens = ["tehcat", "photosvfrom", "goingtp", "wantto", "willbevthere", "somthing", "definately", "xoctkr",
                      "asdfghjk", "thnakyou", "becausevit", "tomorow"]
        var i = 0
        bench("decoder.splits/token", iterations: tokens.count * 8, budgetMedianMs: 4) {
            _ = decoder.splits(typed: tokens[i % tokens.count], context: .none, limit: 3)
            i += 1
        }
    }

    /// Per-tap probabilistic hit-testing inputs (next-letter prior + word-end probability).
    func testPerfKeyResolutionPriors() throws {
        _ = try XCTUnwrap(LanguageModel.shared)
        let engine = TextPredictionEngine()
        let prefixes = ["", "t", "th", "the", "q", "qu", "qui", "quic", "b", "be", "bec", "beca", "becau", "becaus", "s", "so", "som", "some"]
        var i = 0
        bench("engine.nextLetterPrior+wordEnd/tap", iterations: 360, budgetMedianMs: 2) {
            let p = prefixes[i % prefixes.count]
            _ = engine.nextLetterPrior(forPrefix: p)
            _ = engine.wordEndProbability(forPrefix: p)
            i += 1
        }
        // As the keyboard calls it: with the text before the cursor, so the first letters weigh the previous word.
        let contexts = ["", "I'm going to ", "Can you send me ", "and then ", "Thanks. "]
        var j = 0
        bench("engine.nextLetterPrior+wordEnd/tap(context)", iterations: 360, budgetMedianMs: 2) {
            let p = prefixes[j % prefixes.count]
            let before = contexts[(j / prefixes.count) % contexts.count] + p
            _ = engine.nextLetterPrior(forPrefix: p, contextBefore: before)
            _ = engine.wordEndProbability(forPrefix: p, contextBefore: before)
            j += 1
        }
    }

    // MARK: Swipe

    func testPerfSwipeDecode() throws {
        let decoder = try XCTUnwrap(SwipeDecoder.shared)
        let grid = NativeKeyboardGridView(frame: CGRect(x: 0, y: 0, width: 452, height: 220))
        grid.showNumberRow = false
        grid.page = .letters
        grid.layoutIfNeeded()
        let centers = grid.letterKeyCenters
        let width = grid.letterKeyWidth
        let words = ["hello", "keyboard", "because", "thanks", "people", "really", "would", "about"]
        let paths: [[CGPoint]] = words.map { word in
            var anchors: [CGPoint] = []
            for ch in word { if let p = centers[ch], anchors.last != p { anchors.append(p) } }
            var path: [CGPoint] = []
            for k in 0..<max(anchors.count - 1, 0) {
                for s in 0..<8 {
                    let t = CGFloat(s) / 8
                    path.append(CGPoint(x: anchors[k].x + (anchors[k + 1].x - anchors[k].x) * t,
                                        y: anchors[k].y + (anchors[k + 1].y - anchors[k].y) * t))
                }
            }
            path.append(anchors.last!)
            return path
        }
        var i = 0
        bench("swipe.decode", iterations: 64, budgetMedianMs: 40) {
            _ = decoder.decode(path: paths[i % paths.count], keyCenters: centers, keyWidth: width)
            i += 1
        }
    }

    // MARK: View model keystroke (end to end, minus the host)

    func testPerfViewModelKeystroke() throws {
        _ = try XCTUnwrap(LanguageModel.shared)
        let vm = KeyboardViewModel()
        var text = ""
        vm.insertTextHandler = { text.append($0) }
        vm.deleteBackwardHandler = { if !text.isEmpty { text.removeLast() } }
        vm.documentContextBeforeInputProvider = { text }
        vm.documentContextAfterInputProvider = { "" }
        vm.hasTextProvider = { !text.isEmpty }
        let chars = Array(Self.sentences.joined(separator: " "))
        var i = 0
        bench("viewModel.characterTap", iterations: chars.count, budgetMedianMs: 6) {
            let ch = chars[i % chars.count]
            if ch == " " { vm.handleSpaceTap() } else { vm.handleCharacterTap(String(ch)) }
            i += 1
        }
    }

    // MARK: Views / resources

    func testPerfGridBuildAndLayout() {
        bench("grid.build+layout", iterations: 20, budgetMedianMs: 40) {
            let grid = NativeKeyboardGridView(frame: CGRect(x: 0, y: 0, width: 452, height: 220))
            grid.showNumberRow = false
            grid.page = .letters
            grid.layoutIfNeeded()
        }
    }

    /// 123 / ABC / #+= switching (also on every 123 press-and-slide).
    func testPerfGridPageSwitch() {
        let grid = NativeKeyboardGridView(frame: CGRect(x: 0, y: 0, width: 452, height: 220))
        grid.page = .letters
        grid.layoutIfNeeded()
        let pages: [KeyboardPage] = [.numbers, .letters, .symbols, .numbers, .letters]
        var i = 0
        bench("grid.pageSwitch", iterations: 40, budgetMedianMs: 20) {
            grid.page = pages[i % pages.count]
            grid.layoutIfNeeded()
            i += 1
        }
    }

    /// A new bottom row from the app (Darwin notification while Try It is up): the grid rebuilds once. Also the
    /// page switch with a custom row, which re-validates the row on every rebuild.
    func testPerfGridRebuildWithCustomBottomRow() {
        let grid = NativeKeyboardGridView(frame: CGRect(x: 0, y: 0, width: 452, height: 220))
        grid.page = .letters
        grid.layoutIfNeeded()
        var custom = BottomRowLayout.defaults(hasGlobe: true)
        custom.add(.comma)
        custom.heightPreset = .large
        let layouts: [BottomRowLayout?] = [custom, nil, BottomRowLayout.defaults(hasGlobe: true), custom]
        var i = 0
        bench("grid.rebuild(bottomRowLayout)", iterations: 40, budgetMedianMs: 20) {
            grid.bottomRowLayout = layouts[i % layouts.count]
            grid.layoutIfNeeded()
            i += 1
        }
        grid.bottomRowLayout = custom
        let pages: [KeyboardPage] = [.numbers, .letters, .symbols, .letters]
        bench("grid.pageSwitch(customBottomRow)", iterations: 40, budgetMedianMs: 20) {
            grid.page = pages[i % pages.count]
            grid.layoutIfNeeded()
            i += 1
        }
    }

    func testPerfShiftToggle() {
        let grid = NativeKeyboardGridView(frame: CGRect(x: 0, y: 0, width: 452, height: 220))
        grid.page = .letters
        grid.layoutIfNeeded()
        var on = false
        bench("grid.shiftToggle", iterations: 40, budgetMedianMs: 10) {
            on.toggle()
            grid.shiftState = on ? .shifted : .lowercase
            grid.layoutIfNeeded()
        }
    }

    func testMemoryEmojiCatalog() throws {
        let url = try XCTUnwrap(EmojiCatalog.bundledResourceURL)
        let before = Self.physFootprintMB()
        let catalog = try EmojiCatalog(contentsOf: url, maxEmojiVersion: EmojiVersionSupport.current)
        let after = Self.physFootprintMB()
        print(String(format: "PERF memory.emojiCatalog=%.1fMB items=%d", after - before, catalog.allItems.count))
    }

    func testPerfGridRelayoutOnFold() {
        let grid = NativeKeyboardGridView(frame: CGRect(x: 0, y: 0, width: 452, height: 220))
        grid.page = .letters
        grid.layoutIfNeeded()
        var wide = false
        bench("grid.relayout(fold/unfold)", iterations: 20, budgetMedianMs: 40) {
            wide.toggle()
            grid.frame = CGRect(x: 0, y: 0, width: wide ? 800 : 452, height: wide ? 202 : 220)
            grid.layoutIfNeeded()
        }
    }

    /// Turning the unfolded display with the full-size keyboard (split off): portrait 655pt <-> landscape 801pt.
    func testPerfGridRelayoutOnRotation() {
        let grid = NativeKeyboardGridView(frame: CGRect(x: 0, y: 0, width: 801, height: 232))
        grid.splitKeyboardEnabled = false
        grid.page = .letters
        grid.layoutIfNeeded()
        var portrait = false
        bench("grid.relayout(rotate unfolded full)", iterations: 20, budgetMedianMs: 40) {
            portrait.toggle()
            grid.frame = CGRect(x: 0, y: 0, width: portrait ? 655 : 801, height: portrait ? 265 : 232)
            grid.layoutIfNeeded()
        }
    }

    func testPerfKeyboardViewControllerLoad() {
        bench("controller.loadView+viewDidLoad", iterations: 10, warmup: 1, budgetMedianMs: 120) {
            let vc = KeyboardViewController(nibName: nil, bundle: nil)
            vc.loadViewIfNeeded()
            vc.view.frame = CGRect(x: 0, y: 0, width: 452, height: 260)
            vc.view.layoutIfNeeded()
        }
    }

    func testPerfEmojiCatalogParse() throws {
        let url = try XCTUnwrap(EmojiCatalog.bundledResourceURL)
        bench("emoji.catalogParse", iterations: 10, budgetMedianMs: 80) {
            _ = try? EmojiCatalog(contentsOf: url, maxEmojiVersion: EmojiVersionSupport.current)
        }
    }

    func testPerfEmojiSearch() throws {
        let catalog = try XCTUnwrap(EmojiCatalog.shared())
        let queries = ["s", "sm", "smi", "smil", "smile", "h", "he", "hea", "heart", "cat", "thumbs", "fire"]
        var i = 0
        bench("emoji.search/keystroke", iterations: 120, budgetMedianMs: 8) {
            _ = catalog.search(queries[i % queries.count])
            i += 1
        }
    }

    func testPerfDictationFormatting() {
        let text = String(repeating: "so the plan is comma we meet at noon new line bring the slides period ", count: 10)
        bench("dictation.format", iterations: 50, budgetMedianMs: 5) {
            _ = DictationTextFormatter.applySpokenCommands(text)
        }
    }

    // MARK: Features added after the first perf pass (audited Nov 2026)

    /// Like `bench`, but `setup` runs untimed before each timed `body` (e.g. type a word, then time the space).
    @discardableResult
    private func bench(_ name: String, iterations: Int, warmup: Int = 2, budgetMedianMs: Double,
                       setup: () -> Void, _ body: () -> Void) -> Result {
        for _ in 0..<warmup { setup(); body() }
        var samples: [Double] = []
        samples.reserveCapacity(iterations)
        for _ in 0..<iterations {
            setup()
            let start = DispatchTime.now().uptimeNanoseconds
            body()
            samples.append(Double(DispatchTime.now().uptimeNanoseconds - start) / 1_000_000)
        }
        return report(name, samples: samples, budgetMedianMs: budgetMedianMs)
    }

    /// A personal model filled to the 4,000-pair cap (every pair seen twice, so all are suggestible), plus some
    /// rejections and fixes, like a long-time user's.
    static func filledPersonalLanguage(defaults: UserDefaults? = nil) -> PersonalLanguage {
        let personal = PersonalLanguage(defaults: defaults)
        let prevs = Self.syntheticWords(100, seed: 1) + ["the", "see", "on", "my", "thanks", "going", "to", "i", "was"]
        let nexts = Self.syntheticWords(40, seed: 7)
        var n = 0
        outer: for p in prevs {
            for w in nexts {
                personal.notePair(p, w); personal.notePair(p, w)
                n += 1
                if n >= PersonalLanguage.maxPairs - 1 { break outer }
            }
        }
        for (i, w) in Self.syntheticWords(300, seed: 3).enumerated() {
            _ = personal.noteRejection(of: w)
            personal.noteFix(typed: w, fixed: "fix\(i % 26)")
        }
        return personal
    }

    /// Distinct letter-only words ("bacd", …), deterministic.
    static func syntheticWords(_ count: Int, seed: Int) -> [String] {
        let letters = Array("abcdefghijklmnopqrstuvwxyz")
        return (0..<count).map { i in
            var v = i * 7919 + seed * 104729 + 17_576
            var s = ""
            while v > 0 { s.append(letters[v % 26]); v /= 26 }
            return s
        }
    }

    /// Next-word lookup in a full personal model (runs in every between-word suggestion refresh, i.e. on space).
    func testPerfPersonalFrequentNext() {
        let personal = Self.filledPersonalLanguage()
        // Same answers as the full scan it replaced: count desc, then word asc; pairs seen once never shown.
        let check = PersonalLanguage(defaults: nil)
        check.notePair("zq", "e"); check.notePair("zq", "e")
        XCTAssertEqual(check.frequentNext(after: "zq"), ["e"]) // index built here, then kept up to date
        for (next, times) in [("b", 3), ("a", 2), ("c", 2), ("d", 1)] {
            for _ in 0..<times { check.notePair("Zq", next) }
        }
        XCTAssertEqual(check.frequentNext(after: "zq", limit: 3), ["b", "a", "c"])
        XCTAssertEqual(check.frequentNext(after: "ZQ", limit: 6), ["b", "a", "c", "e"])
        check.notePair("zq", "d")
        XCTAssertEqual(check.frequentNext(after: "zq", limit: 6), ["b", "a", "c", "d", "e"])
        let prevs = ["the", "see", "on", "my", "thanks", "going", "to", "i", "was", "nothere"]
        var i = 0
        bench("personal.frequentNext(4000 pairs)", iterations: 200, budgetMedianMs: 2) {
            _ = personal.frequentNext(after: prevs[i % prevs.count], limit: 2)
            i += 1
        }
    }

    /// Recording a pair once the model is at its 4,000-pair cap (each new pair can trigger the prune).
    func testPerfPersonalNotePairAtCap() {
        let personal = Self.filledPersonalLanguage()
        let fresh = Self.syntheticWords(200, seed: 11)
        var i = 0
        bench("personal.notePair(at cap)", iterations: 200, budgetMedianMs: 2) {
            personal.notePair("zzprev", fresh[i % fresh.count])
            i += 1
        }
    }

    /// Persisting / loading a full personal model (save runs on main every 20 changes and on hide; load on
    /// keyboard launch).
    func testPerfPersonalSaveAndLoad() throws {
        let suite = "perf.personal.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let personal = Self.filledPersonalLanguage(defaults: defaults)
        var i = 0
        // On hide: encoded and written before returning.
        bench("personal.save(full, on hide)", iterations: 20, budgetMedianMs: 15) {
            _ = personal.noteRejection(of: "zz\(i)") // one change, so save() has work to do
            personal.save()
            i += 1
        }
        // Every 20 changes while typing (a space usually): the main thread's share.
        bench("personal.save(full, while typing)", iterations: 20, budgetMedianMs: 15) {
            _ = personal.noteRejection(of: "zz\(i)")
            personal.save(synchronously: false)
            i += 1
        }
        personal.save()
        let bytes = defaults.data(forKey: "personal.language.v1")?.count ?? 0
        print(String(format: "PERF personal.storedBytes=%.1fKB", Double(bytes) / 1024))
        bench("personal.load(full)", iterations: 20, budgetMedianMs: 15) {
            _ = PersonalLanguage(defaults: defaults)
        }
        bench("personal.load+firstFrequentNext(full)", iterations: 20, budgetMedianMs: 15) {
            _ = PersonalLanguage(defaults: defaults).frequentNext(after: "the")
        }
    }

    /// Between-word suggestions (what the bar computes right after a space) with a full personal model.
    func testPerfSuggestionsAfterSpaceWithPersonalPairs() throws {
        _ = try XCTUnwrap(LanguageModel.shared)
        let engine = TextPredictionEngine()
        engine.personal = Self.filledPersonalLanguage()
        var contexts: [String] = []
        for sentence in Self.sentences {
            var typed = ""
            for word in sentence.split(separator: " ") { typed += word + " "; contexts.append(typed) }
        }
        contexts += ["I want to see ", "I am on ", "That is my ", "We are going "]
        var i = 0
        bench("engine.suggestions/afterSpace(personal 4000)", iterations: contexts.count * 4, budgetMedianMs: 4) {
            engine.invalidateCache()
            _ = engine.suggestions(forContextBeforeInput: contexts[i % contexts.count], enabled: true)
            i += 1
        }
    }

    /// The smart-chip decoration applied to every suggestion refresh (calculator, units, emoji, My Info).
    func testPerfSmartChipsPerKeystroke() throws {
        _ = try XCTUnwrap(LanguageModel.shared)
        _ = EmojiCatalog.shared()
        AppGroupConfig.emojiSuggestionsEnabled = true
        AppGroupConfig.calculatorChipEnabled = true
        let vm = KeyboardViewModel()
        vm.refreshState(hasFullAccess: true, needsInputModeSwitchKey: true, traits: FieldTraits())
        let engine = TextPredictionEngine()
        var contexts: [String] = []
        let texts = Self.sentences + ["I ran 5 km today and ate a pizza", "That costs 12*7.5 = ", "It was 72°F outside lol"]
        for sentence in texts {
            var typed = ""
            for ch in sentence { typed.append(ch); contexts.append(typed) }
        }
        let predictions = contexts.map { engine.suggestions(forContextBeforeInput: $0, enabled: true) }
        var i = 0
        bench("viewModel.withSmartChips/keystroke", iterations: contexts.count, budgetMedianMs: 1) {
            let k = i % contexts.count
            _ = vm.withSmartChips(predictions[k], contextBefore: contexts[k])
            i += 1
        }
        // A long document before the cursor (the regexes and token scans see the whole context).
        let long = String(repeating: "Some earlier paragraph text that goes on for a while, ", count: 12)
        i = 0
        bench("viewModel.withSmartChips/keystroke(600-char context)", iterations: contexts.count, budgetMedianMs: 1) {
            let k = i % contexts.count
            _ = vm.withSmartChips(predictions[k], contextBefore: long + contexts[k])
            i += 1
        }
    }

    /// One letter tap through the grid with a learned touch model (learned hit point, seam bias, spatial
    /// likelihoods for the decoder, noting the tap for labelling).
    func testPerfGridTapWithLearnedOffsets() {
        AppGroupConfig.learnTouchOffsetsEnabled = true
        let grid = NativeKeyboardGridView(frame: CGRect(x: 0, y: 0, width: 452, height: 220))
        grid.showNumberRow = false
        grid.page = .letters
        grid.layoutIfNeeded()
        let store = TouchModelStore(defaults: nil)
        grid.touchModel = store
        let frames = grid.letterAndSpaceFrames
        // Teach every key a small offset (all keys past the 20-tap minimum).
        for ch in "abcdefghijklmnopqrstuvwxyz" {
            for _ in 0..<40 { grid.noteLetterTap(ch, at: CGPoint(x: frames.letters[ch]!.midX + 3, y: frames.letters[ch]!.midY + 4)) }
            grid.labelPendingTaps(word: String(repeating: String(ch), count: 40), stood: true)
        }
        let engine = TextPredictionEngine()
        grid.letterPriorProvider = { engine.nextLetterPrior(forPrefix: $0) }
        grid.wordEndProbabilityProvider = { engine.wordEndProbability(forPrefix: $0) }
        let word = Array("because")
        var i = 0
        bench("grid.tap(learned offsets)", iterations: 280, budgetMedianMs: 1) {
            let ch = word[i % word.count]
            grid.activeWordPrefix = String(word.prefix(i % word.count))
            // Off-centre (seam) taps, so the probabilistic path runs.
            let p = CGPoint(x: frames.letters[ch]!.midX + 11, y: frames.letters[ch]!.midY + 9)
            _ = grid.resolvedKeyKind(at: p)
            _ = grid.letterLogLikelihoods(at: p)
            grid.noteLetterTap(ch, at: p)
            if i % word.count == word.count - 1 { grid.discardPendingTaps() }
            i += 1
        }
        // The same taps with nothing learned (the path before "Learn How I Type").
        grid.touchModel = TouchModelStore(defaults: nil)
        i = 0
        bench("grid.tap(no learned offsets)", iterations: 280, budgetMedianMs: 1) {
            let ch = word[i % word.count]
            grid.activeWordPrefix = String(word.prefix(i % word.count))
            let p = CGPoint(x: frames.letters[ch]!.midX + 11, y: frames.letters[ch]!.midY + 9)
            _ = grid.resolvedKeyKind(at: p)
            _ = grid.letterLogLikelihoods(at: p)
            grid.noteLetterTap(ch, at: p)
            if i % word.count == word.count - 1 { grid.discardPendingTaps() }
            i += 1
        }
        grid.touchModel = store
        // A tap on the top edge of the space bar (space-edge resolution).
        let space = frames.space!
        bench("grid.tap(space edge)", iterations: 200, budgetMedianMs: 1) {
            grid.activeWordPrefix = "becaus"
            _ = grid.resolvedKeyKind(at: CGPoint(x: space.midX - 40, y: space.minY + 2))
        }
    }

    /// A letter tap's touch-down and lift, and a rebuild (a fold or a rotation), on every keyboard of the matrix.
    func testPerfTapAndRebuildOnEveryLayout() {
        for layout in KeyboardTestLayout.all {
            let grid = layout.makeGrid()
            grid.onCharacterCommit = { _, _ in }
            let frames = grid.letterAndSpaceFrames, word = Array("because")
            var clock: TimeInterval = 100, i = 0
            bench("grid.tapDownUp[\(layout)]", iterations: 200, budgetMedianMs: 1) {
                let rect = frames.letters[word[i % word.count]]!
                clock += 0.1
                let t = HapticTestTouch(CGPoint(x: rect.midX, y: rect.midY), at: clock)
                grid.touchesBegan([t], with: nil)
                t.fakePhase = .ended
                t.time += 0.05
                grid.touchesEnded([t], with: nil)
                i += 1
            }
            bench("grid.rebuild[\(layout)]", iterations: 20, budgetMedianMs: 20) { grid.rebuildKeys() }
        }
    }

    /// Haptics on the touch path: a key's touch-down and lift through the grid with the haptic wired to a real
    /// `KeyboardFeedbackEngine`, and the engine's key tap and trackpad / delete tick on their own. Taps are spaced
    /// 11 ms apart (untimed), past the engine's 10 ms double-tap guard, so every one reaches the generator. (The
    /// simulator's UIKit generators are switched off, so this times the keyboard's own work around them.)
    func testPerfHapticsPerTap() {
        let grid = NativeKeyboardGridView(frame: CGRect(x: 0, y: 0, width: 452, height: 220))
        grid.showNumberRow = false
        grid.page = .letters
        grid.layoutIfNeeded()
        // As the keyboard does on every appearance: read the settings and prepare.
        let savedIntensity = AppGroupConfig.hapticIntensity, savedSound = AppGroupConfig.keyClickSound
        defer { AppGroupConfig.hapticIntensity = savedIntensity; AppGroupConfig.keyClickSound = savedSound }
        AppGroupConfig.hapticIntensity = .medium
        AppGroupConfig.keyClickSound = false
        let feedback = KeyboardFeedbackEngine()
        feedback.refreshSettings()
        grid.onKeyTouchDownHaptic = { isModifier in
            if isModifier { feedback.playModifierTap() } else { feedback.playKeyTap() }
        }
        grid.onCharacterCommit = { _, _ in }
        let frames = grid.letterAndSpaceFrames
        let word = Array("because")
        var clock: TimeInterval = 100
        func spaced(_ name: String, _ iterations: Int, budget: Double, _ body: (Int) -> Void) {
            var samples: [Double] = []
            for i in 0..<(iterations + 4) {
                Thread.sleep(forTimeInterval: 0.011)
                let start = DispatchTime.now().uptimeNanoseconds
                body(i)
                if i >= 4 { samples.append(Double(DispatchTime.now().uptimeNanoseconds - start) / 1_000_000) }
            }
            report(name, samples: samples, budgetMedianMs: budget)
        }
        spaced("grid.tapDownUp(haptics)", 200, budget: 1) { i in
            let rect = frames.letters[word[i % word.count]]!
            clock += 0.1
            let t = HapticTestTouch(CGPoint(x: rect.midX, y: rect.midY), at: clock)
            grid.touchesBegan([t], with: nil)
            t.fakePhase = .ended
            t.time += 0.05
            grid.touchesEnded([t], with: nil)
        }
        spaced("feedback.keyTap", 200, budget: 0.2) { _ in feedback.playKeyTap() }
        // Mostly UIKit's `selectionChanged()` + `prepare()`: main's engine measured 0.213-0.224 ms here on the iOS
        // 27.3 simulator (perf review of 3f6adba), so 0.2 failed at random; the generator handover adds ~0.015 ms.
        spaced("feedback.selectionTick", 200, budget: 0.4) { _ in feedback.playSelectionTick() }

        // The device path: the keyboard's own Core Haptics engine on a real serial queue (a no-op engine here: the
        // simulator has none). The touch path only enqueues, so this is the main thread's whole cost.
        let queue = DispatchQueue(label: "bench.haptics", qos: .userInteractive)
        let coreHaptics = CoreHapticsOutput(makeDriver: { BenchHapticDriver() }, perform: { queue.async(execute: $0) })
        let onCoreHaptics = KeyboardFeedbackEngine(coreHaptics: coreHaptics)
        onCoreHaptics.refreshSettings()
        queue.sync {}
        grid.onKeyTouchDownHaptic = { isModifier in
            if isModifier { onCoreHaptics.playModifierTap() } else { onCoreHaptics.playKeyTap() }
        }
        spaced("grid.tapDownUp(coreHaptics)", 200, budget: 1) { i in
            let rect = frames.letters[word[i % word.count]]!
            clock += 0.1
            let t = HapticTestTouch(CGPoint(x: rect.midX, y: rect.midY), at: clock)
            grid.touchesBegan([t], with: nil)
            t.fakePhase = .ended
            t.time += 0.05
            grid.touchesEnded([t], with: nil)
        }
        spaced("feedback.keyTap(coreHaptics)", 200, budget: 0.2) { _ in onCoreHaptics.playKeyTap() }
        spaced("feedback.selectionTick(coreHaptics)", 200, budget: 0.2) { _ in onCoreHaptics.playSelectionTick() }
        queue.sync {}
        XCTAssertEqual(coreHaptics.stats.played, onCoreHaptics.stats.played, "every haptic played on the queue")
    }

    /// A keyboard appearance (`refreshState`, from `viewWillAppear`) with English + Spanish bilingual typing and a
    /// full Spanish personal model. iOS makes a new controller, so a new view model, for almost every presentation:
    /// each one is timed on a fresh view model, as the keyboard sees it.
    func testPerfViewModelAppearanceBilingual() throws {
        TypingLanguageResources.overrides = [:]
        _ = try XCTUnwrap(TypingLanguageResources.load(.spanish))
        let savedLanguages = AppGroupConfig.keyboardLanguages
        let spanishKey = "personal.language.v1.\(KeyboardLanguage.spanish.rawValue)"
        let savedSpanish = AppGroupConfig.defaults.data(forKey: spanishKey)
        defer {
            AppGroupConfig.keyboardLanguages = savedLanguages
            AppGroupConfig.activeTypingLanguage = nil
            AppGroupConfig.defaults.set(savedSpanish, forKey: spanishKey)
        }
        // A long-time user's Spanish model, as full as the English benchmarks' (4,000 pairs).
        let filled = PersonalLanguage(defaults: AppGroupConfig.defaults, storageKey: spanishKey)
        filled.reset()
        let prevs = Self.syntheticWords(100, seed: 1), nexts = Self.syntheticWords(40, seed: 7)
        var n = 0
        outer: for p in prevs {
            for w in nexts {
                filled.notePair(p, w); filled.notePair(p, w)
                n += 1
                if n >= PersonalLanguage.maxPairs - 1 { break outer }
            }
        }
        filled.save()
        AppGroupConfig.keyboardLanguages = KeyboardLanguageSettings(enabled: [.english, .spanish], bilingualTyping: true)
        AppGroupConfig.activeTypingLanguage = nil
        var samples: [Double] = []
        for i in 0..<16 {
            let vm = KeyboardViewModel()
            vm.documentContextBeforeInputProvider = { "Hola amigo, " }
            vm.documentContextAfterInputProvider = { "" }
            vm.hasTextProvider = { true }
            vm.postProcessorProvider = { nil }
            let start = DispatchTime.now().uptimeNanoseconds
            vm.refreshState(hasFullAccess: true, needsInputModeSwitchKey: true, traits: FieldTraits())
            if i >= 2 { samples.append(Double(DispatchTime.now().uptimeNanoseconds - start) / 1_000_000) }
            RunLoop.main.run(until: Date().addingTimeInterval(0.02))
        }
        report("viewModel.appearance(bilingual en+es, full es model)", samples: samples, budgetMedianMs: 2)
    }

    /// End-to-end space tap after a typed word (autocorrect, real-word check, pair learning, next-word bar) with
    /// a full personal model. The word's letters are typed untimed.
    func testPerfViewModelSpaceWithPersonal() throws {
        _ = try XCTUnwrap(LanguageModel.shared)
        let vm = KeyboardViewModel()
        vm.usePersonalLanguage(Self.filledPersonalLanguage())
        vm.postProcessorProvider = { nil }
        var text = ""
        vm.insertTextHandler = { text.append($0) }
        vm.deleteBackwardHandler = { if !text.isEmpty { text.removeLast() } }
        vm.documentContextBeforeInputProvider = { text }
        vm.documentContextAfterInputProvider = { "" }
        vm.hasTextProvider = { !text.isEmpty }
        vm.refreshState(hasFullAccess: true, needsInputModeSwitchKey: true, traits: FieldTraits())
        let words = Self.sentences.joined(separator: " ").split(separator: " ").map(String.init) + ["teh", "realy", "goign"]
        var w = 0
        // Cold: nothing ran off-main before the space (as in the replay benchmark, which never yields to the
        // run loop), so the space pays for every search on main.
        bench("viewModel.spaceTap(personal 4000, cold)", iterations: words.count * 2, budgetMedianMs: 4, setup: {
            if text.count > 400 { text = "" }
            for ch in words[w % words.count] { vm.handleCharacterTap(String(ch)) }
            w += 1
        }) {
            vm.handleSpaceTap()
        }
        // Warm: the run loop idles 30 ms while the word is typed (people take ≥150 ms per word), so the coalesced
        // refresh and other off-main work finish before the space, as on a device.
        bench("viewModel.spaceTap(personal 4000, warm)", iterations: words.count * 2, budgetMedianMs: 4, setup: {
            if text.count > 400 { text = "" }
            for ch in words[w % words.count] { vm.handleCharacterTap(String(ch)) }
            RunLoop.main.run(until: Date().addingTimeInterval(0.03))
            vm.refreshSuggestionsImmediate()
            w += 1
        }) {
            vm.handleSpaceTap()
        }
    }

    /// What `refreshClipboardOffer` pays on every `textDidChange` (often once per keystroke) before it bails out
    /// on an unchanged clipboard.
    func testPerfPasteboardChangeCount() {
        bench("pasteboard.changeCount/textDidChange", iterations: 100, budgetMedianMs: 2) {
            _ = UIPasteboard.general.changeCount
            _ = AppGroupConfig.clipboardChipEnabled
        }
    }

    /// One read of an App Group setting (several run per keystroke / per tap).
    func testPerfAppGroupSettingRead() {
        bench("config.read(appGroup bool) x100", iterations: 50, budgetMedianMs: 5) {
            for _ in 0..<100 { _ = AppGroupConfig.learnTouchOffsetsEnabled }
        }
    }

    /// The neural model's switch, which `TextPredictionEngine.activeNeural` reads several times in every suggestion
    /// refresh and space tap on the main thread. It used to copy the process environment on every read (3.7 ms per
    /// 100 reads in this test host); the budget catches that coming back.
    func testPerfNeuralSwitchRead() {
        bench("neural.isEnabled x100", iterations: 50, budgetMedianMs: 0.5) {
            for _ in 0..<100 { _ = NeuralPredictor.isEnabled }
        }
    }

    // MARK: Multi-word autocorrect (docs/research/multi-word-autocorrect.md)

    /// Previous-word / current-word pairs with typos in both (and a few clean pairs, which still get scored).
    private static let jointPairs: [(String, String, String)] = [
        ("wnet", "ot", "to"), ("teh", "sotre", "store"), ("yuo", "sned", "send"), ("pleasr", "senf", "send"),
        ("hsve", "teh", "the"), ("meetign", "got", "got"), ("thnaks", "for", "for"), ("bw", "witjing", "waiting"),
        ("sistr", "hsd", "had"), ("going", "home", "home"), ("the", "store", "store"), ("graet", "paln", "plan"),
    ]

    /// The joint decision of the previous word and this one, on its own: pair scoring over the previous word's
    /// candidates (≤ 8 + what is shown) × the current word's readings (≤ 10), with the previous word's candidate
    /// search done off-main first (as `prefetchRetroactiveCandidates` does after each space), and with it done on
    /// the main thread (the cold case: the next space came before the prefetch landed).
    func testPerfJointPairDecision() throws {
        _ = try XCTUnwrap(LanguageModel.shared)
        let engine = TextPredictionEngine()
        engine.personal = PersonalLanguage(defaults: nil)
        var i = 0
        func prepare(prefetch: Bool) {
            let (w1, w2, _) = Self.jointPairs[i % Self.jointPairs.count]
            engine.clearCommittedWords()
            engine.noteCommittedWord(typed: w1, inserted: w1, taps: nil, locked: false, trigger: " ")
            if prefetch {
                engine.prefetchRetroactiveCandidates(contextBefore: w1 + " ")
                RunLoop.main.run(until: Date().addingTimeInterval(0.02))
            }
            // The space bar's own decision for the current word runs first (and caches its analysis).
            _ = engine.pendingAutocorrect(forContextBeforeInput: w1 + " " + w2, enabled: true)
        }
        func decide() {
            let (w1, w2, final2) = Self.jointPairs[i % Self.jointPairs.count]
            _ = engine.retroactiveCorrection(contextBefore: w1 + " " + w2, currentTyped: w2, currentFinal: final2)
            i += 1
        }
        let n = Self.jointPairs.count * 8
        bench("joint.pairDecision(prefetched)", iterations: n, budgetMedianMs: 1, setup: { prepare(prefetch: true) }, decide)
        bench("joint.pairDecision(cold)", iterations: n, budgetMedianMs: 4, setup: { prepare(prefetch: false) }, decide)
    }

    /// Words split by a space tap that was a bottom-row letter ("a out", "fi e"): (earlier piece, this piece, this
    /// piece's own decision, the letter under the tap).
    private static let mergePairs: [(String, String, String, Character)] = [
        ("a", "out", "out", "b"), ("fi", "e", "e", "v"), ("be", "ause", "a use", "c"), ("ti", "kets", "kets", "c"),
        ("wat", "hed", "he'd", "c"), ("ml", "ie", "ie", "v"), ("sle", "ttic", "attic", "c"), ("sat", "hrd", "her", "c"),
        ("to", "be", "be", "n"), ("the", "store", "store", "m"),
    ]

    /// The space-merge check on its own (`retroactiveCorrection` with a merge-capable space before the current
    /// word): the merged token's decoder search prefetched off-main while the word was typed, and done on main.
    func testPerfSpaceMergeDecision() throws {
        _ = try XCTUnwrap(LanguageModel.shared)
        let engine = TextPredictionEngine()
        engine.personal = PersonalLanguage(defaults: nil)
        var i = 0
        func prepare(prefetch: Bool) {
            let (w1, w2, _, letter) = Self.mergePairs[i % Self.mergePairs.count]
            engine.clearCommittedWords()
            engine.noteCommittedWord(typed: w1, inserted: w1, taps: nil, locked: false, trigger: " ")
            // A tap on the space bar's top edge right under `letter`.
            engine.noteSpaceTapAfterLastWord([letter: -0.2, "x": -2.5, "z": -4, " ": 0.1])
            if prefetch {
                engine.prefetchSpaceMerge(contextBefore: w1 + " " + w2)
                RunLoop.main.run(until: Date().addingTimeInterval(0.02))
            }
            _ = engine.pendingAutocorrect(forContextBeforeInput: w1 + " " + w2, enabled: true)
        }
        func decide() {
            let (w1, w2, final2, _) = Self.mergePairs[i % Self.mergePairs.count]
            _ = engine.retroactiveCorrection(contextBefore: w1 + " " + w2, currentTyped: w2, currentFinal: final2)
            i += 1
        }
        let n = Self.mergePairs.count * 8
        bench("spaceMerge.decision(prefetched)", iterations: n, budgetMedianMs: 1, setup: { prepare(prefetch: true) }, decide)
        bench("spaceMerge.decision(cold)", iterations: n, budgetMedianMs: 4, setup: { prepare(prefetch: false) }, decide)
    }

    /// End to end: a space that commits a typo right after another typo (the joint fix and its edit included).
    func testPerfViewModelSpaceWithAdjacentTypos() throws {
        _ = try XCTUnwrap(LanguageModel.shared)
        let vm = KeyboardViewModel()
        vm.usePersonalLanguage(PersonalLanguage(defaults: nil))
        vm.postProcessorProvider = { nil }
        var text = ""
        vm.insertTextHandler = { text.append($0) }
        vm.deleteBackwardHandler = { if !text.isEmpty { text.removeLast() } }
        vm.documentContextBeforeInputProvider = { text }
        vm.documentContextAfterInputProvider = { "" }
        vm.hasTextProvider = { !text.isEmpty }
        vm.refreshState(hasFullAccess: true, needsInputModeSwitchKey: true, traits: FieldTraits())
        let words = "i wnet ot teh sotre yesterdya pleasr senf me teh fiel thnaks for lettign me konw".split(separator: " ")
        var w = 0
        bench("viewModel.spaceTap(adjacent typos, warm)", iterations: words.count * 4, budgetMedianMs: 4, setup: {
            if text.count > 300 { text = "" }
            for ch in words[w % words.count] { vm.handleCharacterTap(String(ch)) }
            RunLoop.main.run(until: Date().addingTimeInterval(0.03))
            w += 1
        }) {
            vm.handleSpaceTap()
        }
    }

    // MARK: Neural next-word model

    /// What a keystroke costs with the neural model on: the bar reads the distribution cached at the last word
    /// boundary and filters it by the typed prefix (the boundary pass itself runs off main, timed separately below).
    func testPerfSuggestionsPerKeystrokeNeural() throws {
        _ = try XCTUnwrap(LanguageModel.shared)
        try XCTSkipUnless(NeuralPredictor.shared.isAvailable, "neural model not bundled")
        TextPredictionEngine.neuralOverride = true
        defer { TextPredictionEngine.neuralOverride = nil }
        var contexts: [String] = []
        for sentence in Self.sentences {
            var typed = ""
            for ch in sentence { typed.append(ch); contexts.append(typed) }
            contexts.append(typed + " ")
        }
        let engine = TextPredictionEngine()
        var i = 0
        bench("engine.suggestions/keystroke(neural)", iterations: contexts.count * 2, budgetMedianMs: 8, setup: {
            let context = contexts[i % contexts.count]
            if let tokens = engine.neuralContext(before: context, activeWord: engine.currentWord(before: context)) {
                _ = NeuralPredictor.shared.computeNow(tokens)
            }
            engine.invalidateCache()
        }) {
            _ = engine.suggestions(forContextBeforeInput: contexts[i % contexts.count], enabled: true)
            i += 1
        }
    }

    /// One boundary: the model step for the word just typed (state for the rest of the sentence cached), plus the
    /// log-softmax and top-k over 16k words. Runs on the predictor's queue after a space; CPU in the simulator.
    func testPerfNeuralBoundaryStep() throws {
        try XCTSkipUnless(NeuralPredictor.shared.isAvailable, "neural model not bundled")
        let neural = NeuralPredictor.shared
        let span = neural.vocabularySize - NeuralPredictor.specials
        let ids: [Int32] = (0..<400).map { Int32(NeuralPredictor.specials + ($0 * 37) % span) }
        var sentence: [Int32] = []
        var i = 0
        _ = neural.computeNow([])
        bench("neural.step/boundary", iterations: 200, budgetMedianMs: 20) {
            if sentence.count >= 12 { sentence = [] }
            sentence.append(ids[i % ids.count])
            i += 1
            _ = neural.computeNow(sentence)
        }
        // A whole 12-word sentence with no cached state (the worst case, e.g. after a cursor jump).
        var j = 0
        bench("neural.sentence12/noCachedState", iterations: 20, budgetMedianMs: 200, setup: {
            j += 1
            neural.dropCachedStates()
        }) {
            let lo = (j * 12) % 380
            _ = neural.computeNow(Array(ids[lo..<(lo + 12)]))
        }
    }

    /// Model load (compiled mlmodelc, CPU in the simulator) and the footprint it adds.
    func testMemoryNeuralLoad() throws {
        try XCTSkipUnless(NeuralPredictor.shared.isAvailable, "neural model not bundled")
        let predictor = NeuralPredictor(bundle: Bundle(for: NeuralPredictor.self))
        let before = Self.physFootprintMB()
        let start = DispatchTime.now().uptimeNanoseconds
        let first = predictor.computeNow([])
        let loadAndFirst = Double(DispatchTime.now().uptimeNanoseconds - start) / 1_000_000
        XCTAssertNotNil(first)
        var context: [Int32] = []
        for k in 0..<30 {
            context.append(Int32(NeuralPredictor.specials + k * 101))
            if context.count > 10 { context = [] }
            _ = predictor.computeNow(context)
        }
        let after = Self.physFootprintMB()
        let load = predictor.loadMetrics()
        print(String(format: "PERF neural.load=%.1fms loadAndFirstStep=%.1fms footprintDelta(load)=%.1fMB " +
                     "footprintDelta(load+30 steps)=%.1fMB process=%.1fMB",
                     load.milliseconds, loadAndFirst, Double(load.footprintDelta) / 1_048_576, after - before, after))
        print("PERF \(predictor.summary())")
        withExtendedLifetime(predictor) {}
    }

    // MARK: Memory

    /// Footprint added by creating the keyboard (controller + grid + language model + suggestion bar).
    func testMemoryKeyboardFootprint() throws {
        let before = Self.physFootprintMB()
        let vc = KeyboardViewController(nibName: nil, bundle: nil)
        vc.loadViewIfNeeded()
        vc.view.frame = CGRect(x: 0, y: 0, width: 452, height: 260)
        vc.view.layoutIfNeeded()
        _ = TextPredictionEngine().suggestions(forContextBeforeInput: "Hello there how are", enabled: true)
        let after = Self.physFootprintMB()
        print(String(format: "PERF memory.keyboardDelta=%.1fMB process=%.1fMB", after - before, after))
        withExtendedLifetime(vc) {}
    }

    /// Memory probe for the judge (scripts/perf-judge.sh), run ALONE in a fresh test process (TEST_RUNNER_MEMORY_PROBE=1;
    /// skipped otherwise). `testMemoryKeyboardFootprint` above runs inside a long test process, so its numbers depend on
    /// whatever ran before it. Prints one `MEMPROBE` line, in MB:
    /// Each reading waits for the footprint to settle (two readings 0.5 s apart within 0.5 MB).
    /// - `start_*`: the fresh process before the keyboard exists;
    /// - `created_*`: right after the keyboard controller is created, laid out and has made one suggestion;
    /// - `typed_*`: after typing the first 100 dev400 sentences through that controller's view model (every character
    ///   and space, the bar refreshed after each keystroke as the keyboard does).
    /// `footprint` is phys_footprint (what jetsam counts), `dirty` the internal (anonymous, dirty) pages, `compressed`
    /// the compressed ones, `file` the external, file-backed (clean) pages, such as the mapped language model.
    func testMemoryFootprintProbe() throws {
        guard ProcessInfo.processInfo.environment["MEMORY_PROBE"] == "1" else {
            throw XCTSkip("run alone in a fresh process: TEST_RUNNER_MEMORY_PROBE=1 (scripts/perf-judge.sh)")
        }
        // The host app is still settling from its launch when the test starts (its footprint moves by tens of MB):
        // wait until two readings 0.5 s apart agree within 0.5 MB (at most 15 s) before each measurement.
        func settled() -> (footprint: Double, dirty: Double, compressed: Double, file: Double) {
            var last = Self.vmInfoMB()
            let deadline = Date().addingTimeInterval(15)
            while Date() < deadline {
                RunLoop.main.run(until: Date().addingTimeInterval(0.5))
                let now = Self.vmInfoMB()
                if abs(now.footprint - last.footprint) < 0.5 { return now }
                last = now
            }
            return last
        }
        RunLoop.main.run(until: Date().addingTimeInterval(2))
        let start = settled()
        let vc = KeyboardViewController(nibName: nil, bundle: nil)
        vc.loadViewIfNeeded()
        vc.view.frame = CGRect(x: 0, y: 0, width: 452, height: 260)
        vc.view.layoutIfNeeded()
        _ = TextPredictionEngine().suggestions(forContextBeforeInput: "Hello there how are", enabled: true)
        let created = settled()

        let vm = vc.viewModelForTesting
        var text = ""
        vm.insertTextHandler = { text.append($0) }
        vm.deleteBackwardHandler = { if !text.isEmpty { text.removeLast() } }
        vm.documentContextBeforeInputProvider = { text }
        vm.documentContextAfterInputProvider = { "" }
        vm.hasTextProvider = { !text.isEmpty }
        vm.refreshState(hasFullAccess: true, needsInputModeSwitchKey: true, traits: FieldTraits())
        for sentence in EvalCorpus.dev400.prefix(100) {
            text = ""
            for ch in sentence {
                if ch == " " { vm.handleSpaceTap() } else { vm.handleCharacterTap(String(ch)) }
                vm.refreshSuggestionsImmediate()
            }
            vm.handleSpaceTap()
            RunLoop.main.run(until: Date().addingTimeInterval(0.002))
        }
        let typed = settled()
        func fields(_ p: String, _ m: (footprint: Double, dirty: Double, compressed: Double, file: Double)) -> String {
            String(format: "%@_footprint=%.2f %@_dirty=%.2f %@_compressed=%.2f %@_file=%.2f",
                   p, m.footprint, p, m.dirty, p, m.compressed, p, m.file)
        }
        print("MEMPROBE " + [fields("start", start), fields("created", created), fields("typed", typed)].joined(separator: " "))
        withExtendedLifetime(vc) {}
    }

    /// phys_footprint, internal, compressed and external (file-backed) memory of this process, in MB.
    static func vmInfoMB() -> (footprint: Double, dirty: Double, compressed: Double, file: Double) {
        var info = task_vm_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<natural_t>.size)
        let kr = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count)
            }
        }
        guard kr == KERN_SUCCESS else { return (-1, -1, -1, -1) }
        let mb = 1_048_576.0
        return (Double(info.phys_footprint) / mb, Double(info.internal) / mb, Double(info.compressed) / mb,
                Double(info.external) / mb)
    }

    static func physFootprintMB() -> Double {
        var info = task_vm_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<natural_t>.size)
        let kr = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count)
            }
        }
        return kr == KERN_SUCCESS ? Double(info.phys_footprint) / 1_048_576 : -1
    }
}

// MARK: - Dictation start: mic press → microphone asked for

/// A stand-in recognizer (the simulator can't run Apple's speech models).
@MainActor
private final class StartTimingBackend: SpeechRecognitionBackend {
    let name = "StartTiming"
    var onPartial: ((String) -> Void)?
    func append(_ buffer: AVAudioPCMBuffer) {}
    func finish(timeout: TimeInterval) async -> String { "" }
    func cancel() {}
}

/// The dictation start path (docs/performance.md, "Dictation start"): the main thread's share of a mic press, and how
/// soon WebKit gets to ask the keyboard for the microphone. The simulator's test host has no microphone and Apple's
/// speech models don't run there, so these time the keyboard's own work up to getUserMedia, not WebKit's capture or
/// the speech service.
@MainActor
final class DictationStartBenchmarks: XCTestCase {
    /// A field with names and terms in it, so the start reads field words as it would in a real message.
    private static let fieldText = String(repeating: "Hey Priya, the Vercel deploy for kubectl and GPT4 is on the iOS "
        + "board at 5:30, ask @sskarz about Qdrant before lunch. ", count: 18)

    private func makeViewModel(_ backend: StartTimingBackend) -> KeyboardViewModel {
        let vm = KeyboardViewModel()
        vm.hasFullAccess = true
        vm.postProcessorProvider = { nil }
        vm.documentContextBeforeInputProvider = { Self.fieldText }
        vm.documentContextAfterInputProvider = { "" }
        vm.hasTextProvider = { true }
        vm.webViewEngine.makeBackend = { _ in backend }
        return vm
    }

    private static func line(_ name: String, _ unsorted: [Double]) -> String {
        let samples = unsorted.sorted()
        return String(format: "PERF %@ median=%.3fms p95=%.3fms min=%.3fms n=%d", name, samples[samples.count / 2],
                      samples[min(samples.count - 1, Int(Double(samples.count) * 0.95))], samples[0], samples.count)
    }

    /// Everything a mic press runs on the main thread before the capture page is asked to start (no web view here,
    /// so the start waits for a page that never loads).
    func testPerfDictationStartMainThread() {
        var samples: [Double] = []
        for i in 0..<42 {
            let backend = StartTimingBackend()
            let vm = makeViewModel(backend)
            let start = DispatchTime.now().uptimeNanoseconds
            vm.micPressBegan()
            let ms = Double(DispatchTime.now().uptimeNanoseconds - start) / 1_000_000
            XCTAssertEqual(vm.state, .recording)
            vm.cancelDictation()
            if i >= 2 { samples.append(ms) }
        }
        print(Self.line("dictation.micPress(main thread)", samples))
        XCTAssertLessThan(samples.sorted()[samples.count / 2], 25)
    }

    /// Mic press → WebKit asking the keyboard for the microphone (`requestMediaCapturePermissionFor`), through the
    /// whole keyboard controller in a window, so the bar's switch to the recording look is drawn as on a phone. That
    /// question is answered on the main thread, so everything the press keeps the main thread busy with delays
    /// getUserMedia. The simulator's capture itself then fails in the test host (no microphone), so this stops at the
    /// question.
    func testPerfDictationStartToMicrophoneRequest() async throws {
        guard let scene = UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene }).first else {
            throw XCTSkip("needs the test host's window scene")
        }
        let window = UIWindow(windowScene: scene)
        window.frame = CGRect(x: 0, y: 500, width: 402, height: 300)
        let controller = KeyboardViewController()
        window.rootViewController = controller
        window.isHidden = false
        defer { window.isHidden = true }
        try? await Task.sleep(nanoseconds: 800_000_000)
        let vm = controller.viewModelForTesting
        var samples: [Double] = []
        var pressSamples: [Double] = []
        var freeSamples: [Double] = []
        for i in 0..<16 {
            let backend = StartTimingBackend()
            vm.hasFullAccess = true
            vm.postProcessorProvider = { nil }
            vm.documentContextBeforeInputProvider = { Self.fieldText }
            vm.documentContextAfterInputProvider = { "" }
            vm.webViewEngine.makeBackend = { _ in backend }
            vm.webViewEngine.releaseCapture()
            vm.webViewEngine.prepareCapture()
            try? await Task.sleep(nanoseconds: 1_500_000_000)
            var askedAt: CFTimeInterval?
            vm.webViewEngine.onMicrophoneRequestForTesting = { if askedAt == nil { askedAt = CACurrentMediaTime() } }
            let pressed = CACurrentMediaTime()
            var freeAt: CFTimeInterval?
            DispatchQueue.main.async { freeAt = CACurrentMediaTime() }
            vm.micPressBegan()
            let pressMs = (CACurrentMediaTime() - pressed) * 1000
            while askedAt == nil, CACurrentMediaTime() < pressed + 3 {
                try? await Task.sleep(nanoseconds: 20_000_000)
            }
            let granted = askedAt.map { ($0 - pressed) * 1000 }
            vm.webViewEngine.onMicrophoneRequestForTesting = nil
            vm.cancelDictation()
            try? await Task.sleep(nanoseconds: 400_000_000)
            if let granted, i > 0 {
                samples.append(granted)
                pressSamples.append(pressMs)
                if let freeAt { freeSamples.append((freeAt - pressed) * 1000) }
            }
        }
        guard !samples.isEmpty else { throw XCTSkip("WebKit never asked for the microphone here") }
        print(Self.line("dictation.pressToMicrophoneRequest(controller)", samples))
        print(Self.line("dictation.pressTurn(controller)", pressSamples))
        if !freeSamples.isEmpty { print(Self.line("dictation.pressToMainQueueFree(controller)", freeSamples)) }
    }

    /// The field's words at a mic press (`fieldWordsWillStartDictation`): 1,500 characters before the cursor, with the
    /// real dictionary, and without lookups (the tokenizer's share).
    func testPerfFieldWordsAtMicPress() throws {
        _ = try XCTUnwrap(LanguageModel.shared)
        let chat = String(EvalCorpus.dev400.joined(separator: " ").prefix(1_500))
        for (textName, text) in [("names", Self.fieldText), ("chat", chat)] {
            for (name, lookup) in [("dictionary", DictationVocabulary.isDictionaryWord),
                                   ("no lookups", { (_: String) in true })] as [(String, (String) -> Bool)] {
                var samples: [Double] = []
                var terms: [String] = []
                for i in 0..<45 {
                    let start = DispatchTime.now().uptimeNanoseconds
                    terms = FieldVocabulary.extract(before: text, after: "", isDictionaryWord: lookup)
                    if i >= 5 { samples.append(Double(DispatchTime.now().uptimeNanoseconds - start) / 1_000_000) }
                }
                print(Self.line("fieldWords.extract(\(textName), \(name), \(terms.count) terms)", samples))
            }
        }
    }

    /// Whether a dictation keeps a 16 kHz copy for Parakeet / the second language, asked at every mic press.
    func testPerfParakeetAudioCheckAtMicPress() {
        var samples: [Double] = []
        for i in 0..<60 {
            let start = DispatchTime.now().uptimeNanoseconds
            _ = KeyboardParakeet.shared.wantsAudio || TwoLanguageDictation.wantsAudio
            if i >= 10 { samples.append(Double(DispatchTime.now().uptimeNanoseconds - start) / 1_000_000) }
        }
        print(Self.line("dictation.parakeetAudioCheck", samples))
        var plan: [Double] = []
        for i in 0..<60 {
            let start = DispatchTime.now().uptimeNanoseconds
            _ = ParakeetModelStore.completeVersions
            if i >= 10 { plan.append(Double(DispatchTime.now().uptimeNanoseconds - start) / 1_000_000) }
        }
        print(Self.line("parakeet.completeVersions", plan))
    }

    /// One App Group log line (a mic press writes several on the main thread).
    func testPerfAppendLog() {
        var samples: [Double] = []
        for i in 0..<120 {
            let start = DispatchTime.now().uptimeNanoseconds
            AppGroupConfig.appendLog("Bench", "Recognizer: SpeechAnalyzer (speechTranscriber en_US + live, prewarmed) \(i)")
            if i >= 20 { samples.append(Double(DispatchTime.now().uptimeNanoseconds - start) / 1_000_000) }
        }
        print(Self.line("appGroup.appendLog", samples))
    }

    /// The real recognizer's creation at a mic press (main thread): SpeechAnalyzer when the simulator reports a model
    /// (it can't run one), else the classic recognizer.
    func testPerfDictationStartRecognizer() async throws {
        OnDeviceSpeechRuntime.prepare(warmUp: false)
        try? await Task.sleep(nanoseconds: 1_500_000_000)
        let hints = (0..<100).map { "Term\($0)x" }
        for strings in [[String](), hints] {
            var samples: [Double] = []
            var name = "?"
            for i in 0..<22 {
                let start = DispatchTime.now().uptimeNanoseconds
                let backend = try? OnDeviceSpeechRuntime.makeBackend(contextualStrings: strings)
                let ms = Double(DispatchTime.now().uptimeNanoseconds - start) / 1_000_000
                name = backend?.name ?? "none"
                backend?.cancel()
                if i >= 2 { samples.append(ms) }
                try? await Task.sleep(nanoseconds: 20_000_000)
            }
            print(Self.line("dictation.makeBackend(\(strings.count) strings, \(name))", samples))
        }
    }
}

/// A Core Haptics engine that does nothing (the benchmarks time the keyboard's side of it).
private final class BenchHapticDriver: HapticEngineDriver {
    var stoppedHandler: ((Int) -> Void)?
    var resetHandler: (() -> Void)?
    func start(_ completion: @escaping (Error?) -> Void) { completion(nil) }
    func stop(_ completion: @escaping () -> Void) { completion() }
    func makePlayer(_ taps: [HapticTap]) throws -> HapticPatternPlaying { BenchHapticPlayer() }
}

private final class BenchHapticPlayer: HapticPatternPlaying {
    func play() throws {}
}
