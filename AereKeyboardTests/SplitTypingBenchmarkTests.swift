import UIKit
import XCTest

/// How well the split keyboard types, under several thumbs rather than one (`SplitThumb`; the headline is `real-right`),
/// and what being clever about the space bar costs the keys beside it. Three tests, each about a minute, skipped unless `SPLIT_BENCH` is set:
///
///     TEST_RUNNER_SPLIT_BENCH=1 xcodebuild test-without-building ... -only-testing:AereKeyboardTests/SplitTypingBenchmark
///
/// - `testSplitLayouts`, `testOtherLayouts`: wrong words, where taps meant for space went, and taps that typed nothing.
/// - `testBottomRows`: the same on every row of `BottomRowCase`, on every keyboard, with the thumbs of `onRows`.
/// - `testDeliberateKeyTaps`: taps that really were for emoji, globe, 123, return, shift, delete, "," and "." (on the rows
///   of `SPLIT_ROWS`, or the built-in one).
///
/// Every row starts with `SPLIT `. Switches, each with `TEST_RUNNER_` in front:
/// - `SPLIT_SEEDS=23,24,25` (default 23), `SPLIT_DEV=100` (how many dev400 sentences), `SPLIT_LAYOUTS=duo-open-landscape`
///   and `SPLIT_THUMBS=real` (name prefixes, separated by commas).
/// - `SPLIT_TYPES_ON=1`: thumbs that never pause, so an emoji tap that was a space is always caught (`emojiWait`). Without
///   it none is. Real typing lies between.
/// - `SPLIT_KEY_SET=test`: the deliberate taps after held-out sentences instead of dev400's.
/// - `SPLIT_SAVE=<file>` stores every sentence's wrong words. `SPLIT_BASE=<file>` compares with a stored run, sentence by
///   sentence: the same thumbs come down at the same points in both, so the difference is known far better than either
///   number. Use one file per test, with the same seeds and sentences.
///
/// `set=test` is held out: report it, never tune on it.
@MainActor
final class SplitTypingBenchmark: XCTestCase {
    private let environment = ProcessInfo.processInfo.environment

    override func setUp() async throws {
        try await super.setUp()
        prepareSplitTyping()
    }

    override func tearDown() async throws {
        TextPredictionEngine.boundaryPrefetch = true
        AppGroupConfig.doubleSpacePeriodEnabled = true
        try await super.tearDown()
    }

    func testSplitLayouts() throws {
        try requireOptIn()
        try compareThumbs(on: [.duoOpenLandscapeSplit, .duoOpenPortraitSplit], thumbs: SplitThumb.onSplit)
    }

    func testOtherLayouts() throws {
        try requireOptIn()
        try compareThumbs(on: [.duoClosed, .duoOpenLandscapeFull, .duoOpenPortraitFull], thumbs: SplitThumb.onOneSpaceBar)
    }

    /// `SPLIT_ROWS=all,bare` picks rows by name, `SPLIT_HEIGHT=S` (or L, XL) the key height, `SPLIT_NUMBER_ROW=1` adds the
    /// number row. `stray` in the output: spaces that hit a key which stops the typing.
    func testBottomRows() throws {
        try requireOptIn()
        let layouts = chosen(KeyboardTestLayout.all, by: "SPLIT_LAYOUTS", \.name)
        for row in BottomRowCase.all where environment["SPLIT_ROWS"].map({ $0.split(separator: ",").contains(Substring(row.name)) }) ?? true {
            for layout in layouts {
                let height = environment["SPLIT_HEIGHT"].flatMap(KeyHeightPreset.init(rawValue:)) ?? .medium
                try compareThumbs(on: [layout.with(row, height: height, numberRow: environment["SPLIT_NUMBER_ROW"] != nil)], thumbs: layout.isSplit ? SplitThumb.onRows : [.real, .realLeft])
            }
        }
    }

    func testDeliberateKeyTaps() throws {
        try requireOptIn()
        let taps = 1000
        let sentences = environment["SPLIT_KEY_SET"] == "test" ? TypingReplayCorpus.test : SplitCorpus.dev(100)
        let layouts = chosen([KeyboardTestLayout.duoOpenLandscapeSplit, .duoOpenPortraitSplit, .duoClosed,
                              .duoOpenLandscapeFull, .duoOpenPortraitFull], by: "SPLIT_LAYOUTS", \.name)
        let rows = environment["SPLIT_ROWS"].map { names in
            BottomRowCase.all.filter { names.split(separator: ",").contains(Substring($0.name)) }
        }
        for layout in rows.map({ rows in layouts.flatMap { layout in rows.map { layout.with($0) } } }) ?? layouts {
            let bench = DeliberateTaps(layout, sentences: sentences)
            for thumb in chosen([SplitThumb.real, .sloppy, .todayInPoints], by: "SPLIT_THUMBS", \.name) {
                for key in DeliberateTaps.Key.allCases where bench.has(key) {
                    let row = DeliberateTaps.State.allCases.map { state in
                        let r = bench.run(key, state, thumb: thumb, taps: taps, seed: seeds[0])
                        func share(_ n: Int) -> String { String(format: "%.1f", 100 * Double(n) / Double(taps)) }
                        return "\(state.rawValue): ok=\(share(r.meant)) space=\(share(r.space)) letter=\(share(r.letter)) "
                            + "other=\(share(r.otherKey)) none=\(share(r.nothing))"
                    }
                    print("SPLIT keys layout=\(layout) thumb=\(thumb.name) key=\(key.rawValue) n=\(taps) | " + row.joined(separator: " | "))
                }
            }
        }
    }

    // MARK: - Wrong words, spaces and lost taps

    private var seeds: [UInt64] { (environment["SPLIT_SEEDS"] ?? "23").split(separator: ",").compactMap { UInt64($0) } }

    private var typesOn: Bool { environment["SPLIT_TYPES_ON"] != nil }

    private func requireOptIn() throws {
        guard environment["SPLIT_BENCH"] != nil else { throw XCTSkip("set TEST_RUNNER_SPLIT_BENCH=1") }
    }

    private func chosen<T>(_ all: [T], by variable: String, _ name: (T) -> String) -> [T] {
        guard let prefixes = environment[variable]?.split(separator: ",") else { return all }
        return all.filter { item in prefixes.contains { name(item).hasPrefix($0) } }
    }

    private func compareThumbs(on layouts: [KeyboardTestLayout], thumbs: [SplitThumb]) throws {
        let sets = [("dev", SplitCorpus.dev(environment["SPLIT_DEV"].flatMap(Int.init) ?? 100)), ("test", TypingReplayCorpus.test)]
        let base = try environment["SPLIT_BASE"].map {
            try JSONDecoder().decode([String: SentenceScores].self, from: Data(contentsOf: URL(fileURLWithPath: $0)))
        }
        var saved: [String: SentenceScores] = [:]
        for layout in chosen(layouts, by: "SPLIT_LAYOUTS", \.name) {
            func report(_ scores: SentenceScores, thumb: String, set: String, extra: String) {
                let key = "\(layout.name)/\(thumb)/\(set)/\(seeds)"
                saved[key] = scores
                var row = "SPLIT words layout=\(layout) thumb=\(thumb) set=\(set) n=\(scores.words.reduce(0, +)) wrong=\(scores.summary)" + extra
                if let old = base?[key] {
                    row += old.words == scores.words ? " | change=\(scores.change(from: old))" : " | change=? (other sentences)"
                }
                print(row)
            }
            for thumb in chosen(thumbs, by: "SPLIT_THUMBS", \.name) {
                for (set, sentences) in sets {
                    var scores = SentenceScores(count: sentences.count), landed = Landings(), cut = Set<[Int]>()
                    for (round, seed) in seeds.enumerated() {
                        for (i, s) in try type(sentences, thumb: thumb, layout: layout, seed: seed, landed: &landed).enumerated() {
                            scores.words[i] += s.words
                            scores.errors[i] += s.errors
                            if s.cutShort { cut.insert([round, i]) } else { scores.uncutWords += s.words; scores.uncutErrors += s.errors }
                        }
                    }
                    report(scores, thumb: thumb.name, set: set, extra: String(format: " emoji-opened=%d without-those-sentences=%.2f",
                        cut.count, 100 * Double(scores.uncutErrors) / Double(max(1, scores.uncutWords))))
                    print("SPLIT taps layout=\(layout) thumb=\(thumb.name) set=\(set) \(landed)")
                }
            }
        }
        if let path = environment["SPLIT_SAVE"] { try JSONEncoder().encode(saved).write(to: URL(fileURLWithPath: path)) }
    }

    private func type(_ sentences: [String], thumb: SplitThumb, layout: KeyboardTestLayout, seed: UInt64,
                      landed: inout Landings) throws -> [(words: Int, errors: Int, cutShort: Bool)] {
        var out: [(words: Int, errors: Int, cutShort: Bool)] = []
        var tally = landed, derailed = false
        let channel = layout.channel, share = (sentences.count + thumb.people - 1) / thumb.people
        for person in 0..<thumb.people {
            let theirs = Array(sentences.dropFirst(person * share).prefix(share))
            _ = try TypingReplayTests().replayLive(theirs, seed: seed &+ UInt64(person * 1000), layout: layout, records: { record in
                let reference = TypingReplayTests.words(record["ref"] as? String ?? "")
                let typed = TypingReplayTests.words(record["out"] as? String ?? "")
                out.append((reference.count, TypingReplayTests.editDistance(typed, reference), derailed))
                derailed = false
            }, placeTap: thumb.placement(on: layout, person: person, seed: seed), typesOn: typesOn, onTap: { tap in
                if tap.derailed { derailed = true }
                tally.add(tap, channel: channel)
            })
        }
        landed = tally
        return out
    }
}

/// What must always hold, fast enough for every run of the unit tests.
@MainActor
final class SplitTypingHarnessTests: XCTestCase {
    override func setUp() async throws {
        try await super.setUp()
        prepareSplitTyping()
    }

    override func tearDown() async throws {
        TextPredictionEngine.boundaryPrefetch = true
        AppGroupConfig.doubleSpacePeriodEnabled = true
        try await super.tearDown()
    }

    /// Thumbs that hit every key in the middle: each tap types its key on every layout, and all the text comes out right
    /// but for the few words autocorrect changes on any keyboard.
    func testExactThumbsTypeEverythingRight() throws {
        let sentences = Array(SplitCorpus.dev(100).prefix(40) + TypingReplayCorpus.test.prefix(40))
        for layout in KeyboardTestLayout.all {
            var wrong: [String] = []
            _ = try TypingReplayTests().replayLive(sentences, seed: 23, layout: layout, records: { record in
                let reference = TypingReplayTests.words(record["ref"] as? String ?? "")
                let typed = TypingReplayTests.words(record["out"] as? String ?? "")
                guard reference != typed else { return }
                if reference.count != typed.count { wrong.append("\(reference) -> \(typed)") }
                else { wrong += zip(reference, typed).filter { $0 != $1 }.map { "\($0) -> \($1)" } }
            }, placeTap: SplitThumb.exact.placement(on: layout), onTap: { tap in
                var typed = tap.kind?.letter
                if case .space? = tap.kind { typed = " " }
                XCTAssertEqual(typed, tap.aimedAt, "\(layout) at \(tap.point)")
            })
            XCTAssertEqual(wrong.filter { !SplitCorpus.knownAutocorrectMisses.contains($0) }, [], layout.name)
        }
    }

    /// The `today` thumbs are `replayLive`'s own, tap for tap: the benchmark's numbers continue the ones measured before it.
    func testTodaysThumbsAreTheOnesMeasuredBefore() throws {
        let closed = KeyboardTestLayout.duoClosed.metrics
        for layout in [KeyboardTestLayout.duoOpenLandscapeSplit, .duoOpenPortraitSplit, .duoClosed] {
            var thumb = TypingReplayTests.ThumbModel()
            thumb.sigmaX *= Double(closed.keyPitch / layout.metrics.keyPitch)
            thumb.sigmaY *= Double(closed.rowPitch / layout.metrics.rowPitch)
            thumb.offsetY *= Double(closed.rowPitch / layout.metrics.rowPitch)
            for (aim, mine) in [(SpaceAim.leftHalf, SplitThumb.todayLeft), (.nearestHalf, .today)] {
                var before: [CGPoint] = [], now: [CGPoint] = []
                let sentences = Array(TypingReplayCorpus.test.prefix(15))
                _ = try TypingReplayTests().replayLive(sentences, seed: 23, thumb: thumb, layout: layout, spaceAim: aim,
                                                       onTap: { before.append($0.point) })
                _ = try TypingReplayTests().replayLive(sentences, seed: 23, layout: layout, placeTap: mine.placement(on: layout),
                                                       onTap: { now.append($0.point) })
                XCTAssertEqual(before.count, now.count)
                for (a, b) in zip(before, now) where hypot(a.x - b.x, a.y - b.y) > 0.01 {
                    XCTFail("\(layout) \(aim): \(a) before, \(b) now"); break
                }
            }
        }
    }

    /// A tap in the middle of a key is that key, whatever was typed before it: no cleverness about spaces may take it.
    func testATapInTheMiddleOfAKeyIsAlwaysThatKey() {
        for layout in KeyboardTestLayout.all {
            let bench = DeliberateTaps(layout, sentences: SplitCorpus.dev(100), contexts: 8)
            for key in DeliberateTaps.Key.allCases where bench.has(key) {
                for state in DeliberateTaps.State.allCases {
                    let r = bench.run(key, state, thumb: .exact, taps: 8, seed: 23)
                    XCTAssertEqual(r.meant, 8, "\(layout) \(key) \(state): \(r)")
                }
            }
        }
    }

    /// Mid-word, a tap on the inner end of the key beside a space half is a space, the further in the surer the word is
    /// over. The rest of that key is itself, and so is all of it with no word in progress.
    func testASpaceThatFellOnTheKeyBesideIt() throws {
        // A row of the user's own with keys beside both halves.
        let ownRow = BottomRowLayout(keys: [.init(kind: .pageToggle, units: 1.5), .init(kind: .space, units: 5),
                                            .init(kind: .globe, units: 1), .init(kind: .returnKey, units: 2.5)])
        for layout in [KeyboardTestLayout.duoOpenLandscapeSplit, .duoOpenPortraitSplit] {
            for (key, isRightHalf, row) in [(NativeKeyKind.emoji, false, nil), (.pageToggle, false, ownRow), (.globe, true, ownRow)] {
                let grid = layout.makeGrid {
                    $0.bottomRowLayout = row
                    $0.showEmojiKey = true
                    $0.needsInputModeSwitchKey = true
                }
                var endProbability = 0.9
                grid.wordEndProbabilityProvider = { _ in endProbability }
                let face = try XCTUnwrap(grid.renderedKeyFrames.first { $0.kind == key }?.visualFrame, "\(layout) \(key)")
                func tap(_ share: CGFloat) -> NativeKeyKind? {
                    grid.resolvedKeyKind(at: CGPoint(x: isRightHalf ? face.minX + share * face.width : face.maxX - share * face.width, y: face.midY))
                }
                let space = NativeKeyKind.space(isRightHalf: isRightHalf)
                let context = "\(layout) \(key)"
                XCTAssertEqual(tap(0.05), key, "\(context): nothing typed yet")
                grid.activeWordPrefix = "great"
                XCTAssertEqual(tap(0.05), space, context)
                XCTAssertEqual(tap(0.15), space, context)
                XCTAssertEqual(tap(0.22), key, context)
                XCTAssertEqual(tap(0.5), key, context)
                grid.activeWordPrefix = "th"
                endProbability = 0
                XCTAssertEqual(tap(0.02), space, "\(context): even an unlikely end")
                XCTAssertEqual(tap(0.1), key, context)
            }
        }
        // Not split: the keys beside the one space bar keep all of themselves.
        for layout in KeyboardTestLayout.all where !layout.isSplit {
            let grid = layout.makeGrid { $0.showEmojiKey = true }
            guard let emoji = grid.renderedKeyFrames.first(where: { $0.kind == .emoji })?.visualFrame else { continue }
            grid.wordEndProbabilityProvider = { _ in 0.9 }
            grid.activeWordPrefix = "great"
            for x in [emoji.minX + 1, emoji.maxX - 1] {
                XCTAssertEqual(grid.resolvedKeyKind(at: CGPoint(x: x, y: emoji.midY)), .emoji, layout.name)
            }
        }
    }

    /// Every row the editor can make (8,742 of them), split in both orientations: in order, inside the view, touching without
    /// overlap, and no half of the space bar so narrow that thumbs miss it.
    func testEveryRowTheEditorAllowsHasASpaceBarToHit() {
        func rows(_ keys: [BottomRowKey]) -> [[BottomRowKey]] {
            keys.isEmpty ? [[]] : keys.flatMap { first in rows(keys.filter { $0 != first }).map { [first] + $0 } }
        }
        var count = 0, narrowest = CGFloat.greatestFiniteMagnitude
        for needsGlobe in [true, false] {
            for optional in [[], [.emoji], [.comma], [.period], [.emoji, .comma], [.emoji, .period], [.comma, .period],
                             [.emoji, .comma, .period]] as [[BottomRowKey]] {
                for kinds in rows([.pageToggle, .space, .returnKey] + (needsGlobe ? [.globe] : []) + optional) {
                    count += 1
                    let row = BottomRowLayout(keys: kinds.map { .init(kind: $0, units: $0.minimumUnits) }).validated(needsGlobe: needsGlobe)
                    for layout in [KeyboardTestLayout.duoOpenLandscapeSplit, .duoOpenPortraitSplit] {
                        let m = layout.metrics
                        let frames = BottomRowSolver.split(row, metrics: m, width: layout.width, y: 100, bottomHit: 150)
                        let inOrder = zip(frames, frames.dropFirst()).allSatisfy { a, b in
                            // The channel is between the halves.
                            let meets = b.isRightHalf ? a.hitFrame.maxX <= b.hitFrame.minX + 0.01 : abs(a.hitFrame.maxX - b.hitFrame.minX) < 0.01
                            return meets && a.visualFrame.maxX < b.visualFrame.minX
                        }
                        let isInside = frames[0].visualFrame.minX >= m.sideMargin - 0.01
                            && frames[frames.count - 1].visualFrame.maxX <= layout.width - m.sideMargin + 0.01
                        narrowest = min(narrowest, frames.filter { $0.key == .space }.map(\.visualFrame.width).min() ?? 0)
                        if !inOrder || !isInside || frames.count != kinds.count + 1 {
                            return XCTFail("\(layout) \(kinds.map(\.rawValue)): \(frames)")
                        }
                    }
                }
            }
        }
        XCTAssertEqual(count, 8742)
        XCTAssertGreaterThanOrEqual(narrowest, 99.9)
    }

    /// The middle of every key is that key, a word in progress or not, on every layout with edited rows, every key height,
    /// the number row and every typing language's letters.
    func testTheMiddleOfEveryKeyIsThatKeyOnEditedRows() {
        let languages: [TypingLanguageLayout] = [.english] + [.spanish, .french, .german, .portuguese].map(TypingLanguageLayout.forLanguage)
        for row in BottomRowCase.all {
            for (i, base) in KeyboardTestLayout.all.enumerated() {
                for (j, height) in KeyHeightPreset.allCases.enumerated() {
                    let layout = base.with(row, height: height, numberRow: (i + j) % 2 == 0)
                    for letters in height == .medium ? languages : [.english] {
                        let grid = layout.makeGrid { $0.letterLayout = letters }
                        grid.wordEndProbabilityProvider = { _ in 0.95 }
                        for word in ["", "great"] {
                            grid.activeWordPrefix = word
                            for key in grid.renderedKeyFrames {
                                let middle = CGPoint(x: key.visualFrame.midX, y: key.visualFrame.midY)
                                let hit = grid.resolvedKeyKind(at: middle)
                                if hit != key.kind {
                                    XCTFail("\(layout) \(letters.language) \"\(word)\": \(key.kind) typed \(String(describing: hit))")
                                }
                            }
                        }
                    }
                }
            }
        }
    }

    /// With many keys on one side the space half there is narrow: return and "." beside it give up their inner end too.
    /// Beside a wide half they are whole.
    func testReturnAndPeriodBesideANarrowSpaceHalf() throws {
        let period = NativeKeyKind.character(raw: ".", isTopRowLetter: false)
        let crowded: [BottomRowKey] = [.pageToggle, .globe, .emoji]
        for layout in [KeyboardTestLayout.duoOpenLandscapeSplit, .duoOpenPortraitSplit] {
            for (key, kind) in [(BottomRowKey.returnKey, NativeKeyKind.returnKey), (.period, period)] {
                let other: BottomRowKey = key == .period ? .returnKey : .period
                for (row, isNarrow) in [(BottomRowCase("narrow", crowded + [key, .space, other]), true),
                                        (BottomRowCase("wide", [.pageToggle, .space, key] + (key == .period ? [.returnKey] : [])), false)] {
                    let grid = layout.with(row).makeGrid()
                    grid.wordEndProbabilityProvider = { _ in 0.9 }
                    let face = try XCTUnwrap(grid.renderedKeyFrames.first { $0.kind == kind }?.visualFrame)
                    let edge = CGPoint(x: isNarrow ? face.maxX - 3 : face.minX + 3, y: face.midY)
                    let context = "\(layout) \(key) \(row.name)"
                    XCTAssertEqual(grid.resolvedKeyKind(at: edge), kind, "\(context): nothing typed yet")
                    grid.activeWordPrefix = "great"
                    XCTAssertEqual(grid.resolvedKeyKind(at: edge), isNarrow ? .space(isRightHalf: false) : kind, context)
                }
            }
        }
    }

    /// Space at the end of the row, under delete or shift: unfolded, where the gap is the upper key's, its lower half is a
    /// space while a word is in progress.
    func testASpaceThatLandedHighUnderDeleteOrShift() throws {
        for layout in KeyboardTestLayout.duoUnfolded {
            for (name, upper) in [("space-last", NativeKeyKind.delete), ("space-first", .shift)] {
                let row = try XCTUnwrap(BottomRowCase.all.first { $0.name == name })
                let grid = layout.with(row).makeGrid()
                grid.wordEndProbabilityProvider = { _ in 0.9 }
                let face = try XCTUnwrap(grid.renderedKeyFrames.first { $0.kind == upper }?.visualFrame)
                func tap(_ share: CGFloat) -> NativeKeyKind? {
                    grid.resolvedKeyKind(at: CGPoint(x: face.midX, y: face.maxY + share * grid.metrics.rowGap))
                }
                XCTAssertEqual(tap(0.7), upper, "\(layout) \(name): nothing typed yet")
                grid.activeWordPrefix = "great"
                if case .space? = tap(0.7) {} else { XCTFail("\(layout) \(name)") }
                XCTAssertEqual(tap(0.3), upper, "\(layout) \(name)")
                grid.fieldTakesWords = false
                XCTAssertEqual(tap(0.7), upper, "\(layout) \(name): a password")
                grid.fieldTakesWords = true
                guard upper == .delete else { continue }
                // Several letters deleted in a row.
                let finger = StillTouch(at: CGPoint(x: face.midX, y: face.midY))
                grid.touchesBegan([finger], with: nil)
                finger.lifted = true
                grid.touchesEnded([finger], with: nil)
                XCTAssertEqual(tap(0.7), upper, "\(layout) \(name): after a delete")
            }
            // On the built-in row space is beside what is under delete and shift, not under them.
            let grid = layout.makeGrid()
            grid.activeWordPrefix = "great"
            for upper in [NativeKeyKind.delete, .shift] {
                let face = try XCTUnwrap(grid.renderedKeyFrames.first { $0.kind == upper }?.visualFrame)
                for x in stride(from: face.minX - 10, through: face.maxX + 10, by: 2) {
                    let space = grid.renderedKeyFrames.contains {
                        guard case .space = $0.kind else { return false }
                        return $0.visualFrame.minX <= x && x <= $0.visualFrame.maxX
                    }
                    let point = CGPoint(x: x, y: face.maxY + 0.7 * grid.metrics.rowGap)
                    if !space, case .space? = grid.resolvedKeyKind(at: point) { XCTFail("\(layout) \(upper) at \(point)") }
                }
            }
        }
    }

    /// A comma on the space bar's side of its key and then a letter: it was a space. Any other comma stays.
    func testACommaThatWasASpace() throws {
        let row = try XCTUnwrap(BottomRowCase.all.first { $0.name == "all" })
        for layout in KeyboardTestLayout.all {
            let grid = layout.with(row).makeGrid()
            let comma = try XCTUnwrap(grid.renderedKeyFrames.first { $0.kind == .character(raw: ",", isTopRowLetter: false) }?.visualFrame)
            let near = CGPoint(x: comma.maxX - 4, y: comma.midY), far = CGPoint(x: comma.minX + 4, y: comma.midY)
            XCTAssertFalse(grid.commaMayBeSpace(at: near), "\(layout): nothing typed yet")
            grid.activeWordPrefix = "great"
            XCTAssertTrue(grid.commaMayBeSpace(at: near), layout.name)
            XCTAssertFalse(grid.commaMayBeSpace(at: far), layout.name)
            var told: [String] = []
            grid.onCommaBesideSpace = { told.append("beside") }
            grid.onCharacterCommit = { text, _ in told.append(text) }
            for point in [near, far] {
                let finger = StillTouch(at: point)
                grid.touchesBegan([finger], with: nil)
                finger.lifted = true
                grid.touchesEnded([finger], with: nil)
            }
            XCTAssertEqual(told, ["beside", ",", ","], layout.name)
        }

        func typed(_ traits: FieldTraits = FieldTraits(), _ steps: (KeyboardViewModel) -> Void) -> String {
            var text = ""
            let model = KeyboardViewModel()
            model.nextTurn = { $0() }
            model.insertTextHandler = { text.append($0) }
            model.deleteBackwardHandler = { if !text.isEmpty { text.removeLast() } }
            model.documentContextBeforeInputProvider = { text }
            model.documentContextAfterInputProvider = { "" }
            model.hasTextProvider = { !text.isEmpty }
            model.postProcessorProvider = { nil }
            model.usePersonalLanguage(PersonalLanguage(defaults: nil))
            model.refreshState(hasFullAccess: true, needsInputModeSwitchKey: true, traits: traits)
            for c in "great" { model.handleCharacterTap(String(c)) }
            steps(model)
            return text
        }
        func comma(_ model: KeyboardViewModel) {
            model.recordCommaBesideSpace()
            model.handleCharacterTap(",")
        }
        XCTAssertEqual(typed { comma($0); $0.handleCharacterTap("h") }, "great h")
        XCTAssertEqual(typed { $0.handleCharacterTap(","); $0.handleCharacterTap("h") }, "great,h", "not beside the space bar")
        XCTAssertEqual(typed { comma($0); $0.handleSpaceTap(); $0.handleCharacterTap("h") }, "great, h")
        XCTAssertEqual(typed { comma($0); $0.handleCharacterTap("5") }, "great,5")
        XCTAssertEqual(typed { comma($0); $0.beginDeletePress(); $0.endDeletePress(); $0.handleCharacterTap("h") }, "greath")
        XCTAssertEqual(typed { comma($0); $0.handleCharacterTap("h"); $0.handleCharacterTap("i") }, "great hi")
        var names = FieldTraits()
        names.autocapitalizationType = .words
        XCTAssertEqual(typed(names) { comma($0); $0.handleCharacterTap("h"); $0.handleCharacterTap("i") }, "great Hi")
        var email = FieldTraits()
        email.keyboardType = .emailAddress
        XCTAssertEqual(typed(email) { comma($0); $0.handleCharacterTap("h") }, "great,h", "a list of addresses")
        XCTAssertEqual(typed { comma($0); Thread.sleep(forTimeInterval: 1.1); $0.handleCharacterTap("h") }, "great,h", "after a pause")
    }

    /// Shift's top edge types the "a" above it inside a word; at a word's start, where a capital belongs, it is shift.
    func testALowAOnTheSplitShiftKey() throws {
        for layout in [KeyboardTestLayout.duoOpenLandscapeSplit, .duoOpenPortraitSplit] {
            let grid = layout.makeGrid()
            let shift = try XCTUnwrap(grid.renderedKeyFrames.first { $0.kind == .shift }?.visualFrame)
            let a = try XCTUnwrap(grid.renderedKeyFrames.first { $0.kind.letter == "a" }?.visualFrame)
            let edge = CGPoint(x: min(a.midX, shift.maxX - 2), y: shift.minY + 2)
            XCTAssertEqual(grid.resolvedKeyKind(at: edge), .shift, layout.name)
            grid.activeWordPrefix = "th"
            grid.letterPriorProvider = { _ in ["a": 0.5, "e": 0.5] }
            XCTAssertEqual(grid.resolvedKeyKind(at: edge)?.letter, "a", layout.name)
            XCTAssertEqual(grid.resolvedKeyKind(at: CGPoint(x: edge.x, y: shift.midY)), .shift, layout.name)
        }
    }

    /// The split's own rules leave the letters' correction alone: a tap on the edge of an unlikely letter still types the
    /// likely one next to it (a rule that returned early once turned this off, and only the replay showed it).
    func testUnlikelyLettersAreStillCorrectedOnSplit() throws {
        for layout in KeyboardTestLayout.all {
            let grid = layout.makeGrid()
            let f = try XCTUnwrap(grid.renderedKeyFrames.first { $0.kind.letter == "f" }?.visualFrame)
            grid.activeWordPrefix = "testin"
            grid.letterPriorProvider = { _ in ["g": 0.99] }
            XCTAssertEqual(grid.resolvedKeyKind(at: CGPoint(x: f.maxX - 2, y: f.midY))?.letter, "g", layout.name)
        }
    }

    /// Past the inner letters, and past the end of a space half, a tap still types them; beside the space bar it never
    /// types a letter instead. The middle types nothing.
    func testReachingIntoTheMiddle() throws {
        for layout in [KeyboardTestLayout.duoOpenLandscapeSplit, .duoOpenPortraitSplit] {
            let grid = layout.makeGrid()
            let keys = grid.renderedKeyFrames.map { (kind: $0.kind, face: $0.visualFrame) }
            let v = keys.filter { $0.kind.letter == "v" }.map(\.face).sorted { $0.minX < $1.minX }
            let space = try XCTUnwrap(keys.first { $0.kind == .space(isRightHalf: false) }?.face)
            for (x, right) in [(v[0].maxX + 14, false), (v[1].minX - 14, true)] {
                XCTAssertEqual(grid.resolvedKeyKind(at: CGPoint(x: x, y: v[0].midY))?.letter, "v", layout.name)
                for y in [space.minY + 1, space.midY, space.maxY] {
                    XCTAssertEqual(grid.resolvedKeyKind(at: CGPoint(x: x, y: y)), .space(isRightHalf: right), "\(layout) y \(y)")
                }
            }
            for y in [v[0].midY, space.midY] {
                XCTAssertNil(grid.resolvedKeyKind(at: CGPoint(x: layout.width / 2, y: y)), layout.name)
            }
        }
    }

    /// A finger that came down on ABC or shift and moved a hair stays there: the split's rules are for taps that missed.
    func testATapOnABCOrShiftDoesNotSlideOff() throws {
        for layout in [KeyboardTestLayout.duoOpenLandscapeSplit, .duoOpenPortraitSplit] {
            for key in [NativeKeyKind.pageToggle, .shift] {
                let grid = layout.makeGrid {
                    $0.showEmojiKey = false
                    $0.showGlobeKey = false // 123 right beside the space bar
                    $0.needsInputModeSwitchKey = false
                }
                grid.activeWordPrefix = "great"
                grid.wordEndProbabilityProvider = { _ in 0.9 }
                grid.letterPriorProvider = { _ in ["a": 0.5, "e": 0.5] }
                var did: [String] = []
                grid.onCharacterCommit = { text, _ in did.append(text) }
                grid.onSpaceTap = { did.append("space") }
                grid.onToggleNumberPage = { [unowned grid] in
                    did.append("page")
                    grid.page = grid.page == .letters ? .numbers : .letters
                }
                grid.onShiftTap = { did.append("shift") }
                if key == .pageToggle { grid.page = .numbers }
                grid.layoutIfNeeded()
                let face = try XCTUnwrap(grid.renderedKeyFrames.first { $0.kind == key }?.visualFrame)
                let band = grid.metrics.rowPitch * CGFloat(NativeKeyboardGridView.shiftEdgeBand)
                let start = key == .shift ? CGPoint(x: face.maxX - 4, y: face.minY + band + 1) : CGPoint(x: face.maxX - 2, y: face.midY)
                let finger = StillTouch(at: start)
                grid.touchesBegan([finger], with: nil)
                finger.point.y -= key == .shift ? 1.5 : 0.5
                grid.touchesMoved([finger], with: nil)
                finger.lifted = true
                grid.touchesEnded([finger], with: nil)
                XCTAssertEqual(did, [key == .shift ? "shift" : "page"], "\(layout) \(key)")
            }
        }
    }

    /// Split, mid-word: emoji waits a moment. Typing that goes on makes the tap the space it was meant to be, whether the
    /// thumb had lifted or not; a pause or a second tap opens emoji; a correction drops it.
    func testAnEmojiTapMidWordWaitsForTypingToGoOn() async throws {
        let split = [KeyboardTestLayout.duoOpenLandscapeSplit, .duoOpenPortraitSplit]
        let emojiOnTheRight = split.map { $0.with(BottomRowCase("emoji-right", [.pageToggle, .space, .emoji, .returnKey])) }
        for layout in split + emojiOnTheRight + [.duoOpenLandscapeFull, .duoClosed] {
            let grid = layout.makeGrid { $0.showEmojiKey = true }
            var did: [String] = []
            grid.onCharacterCommit = { text, _ in did.append(text.lowercased()) }
            grid.onSpaceTap = { [unowned grid] in
                did.append("space")
                grid.activeWordPrefix = ""
            }
            grid.onDeletePressBegan = { did.append("delete") }
            grid.onReturnTap = { did.append("return") }
            grid.onShiftTap = { did.append("shift") }
            grid.wordEndProbabilityProvider = { _ in 0.95 }
            grid.onEmojiKeyTap = { did.append("emoji") }
            func middle(_ kind: NativeKeyKind) throws -> CGPoint {
                let face = try XCTUnwrap(grid.renderedKeyFrames.first { $0.kind == kind }?.visualFrame, "\(layout) \(kind)")
                return CGPoint(x: face.midX, y: face.midY)
            }
            let emoji = try middle(.emoji), delete = try middle(.delete)
            let h = try XCTUnwrap(grid.renderedKeyFrames.first { $0.kind.letter == "h" }?.visualFrame)
            func tap(_ point: CGPoint) {
                let finger = StillTouch(at: point)
                grid.touchesBegan([finger], with: nil)
                finger.lifted = true
                grid.touchesEnded([finger], with: nil)
            }
            func roll(_ first: CGPoint, _ second: CGPoint) {
                let thumb = StillTouch(at: first), other = StillTouch(at: second)
                grid.touchesBegan([thumb], with: nil)
                grid.touchesBegan([other], with: nil)
                thumb.lifted = true
                other.lifted = true
                grid.touchesEnded([thumb], with: nil)
                grid.touchesEnded([other], with: nil)
            }
            func result(_ body: () -> Void) -> [String] {
                did = []
                grid.activeWordPrefix = "great"
                body()
                return did
            }
            let letter = CGPoint(x: h.midX, y: h.midY)

            tap(emoji)
            XCTAssertEqual(did, ["emoji"], "\(layout): nothing typed yet")
            guard layout.isSplit else {
                XCTAssertEqual(result { tap(emoji) }, ["emoji"], "\(layout): only split waits")
                continue
            }
            // Low under "c": the space itself while "great" is the word, "c" once it is typed.
            let c = try XCTUnwrap(grid.renderedKeyFrames.first { $0.kind.letter == "c" }?.visualFrame)
            let goesOn = [(letter, "h"), (CGPoint(x: c.midX, y: c.maxY + 3), "c"), (try middle(.shift), "shift")]
            let corrects = [(try middle(.space(isRightHalf: true)), "space"), (try middle(.returnKey), "return"), (delete, "delete")]
            for (point, name) in goesOn {
                XCTAssertEqual(result { tap(emoji); tap(point) }, ["space", name], layout.name)
                XCTAssertEqual(result { roll(emoji, point) }, ["space", name], "\(layout): both down at once")
            }
            for (point, name) in corrects {
                XCTAssertEqual(result { tap(emoji); tap(point) }, [name], layout.name)
                XCTAssertEqual(result { roll(emoji, point) }, [name], "\(layout): both down at once")
            }
            XCTAssertEqual(result { tap(emoji); tap(emoji) }, ["emoji"], layout.name)
            let after = NativeKeyboardGridView.emojiWait + 0.3
            for ends in [{ grid.cancelAllTouches() }, { grid.activeWordPrefix = "" }] { // the keyboard goes, a suggestion goes in
                XCTAssertEqual(result { tap(emoji); ends() }, [], layout.name)
                try await Task.sleep(for: .seconds(after))
                XCTAssertEqual(did, [], layout.name)
            }
            grid.activeWordPrefix = "great"
            tap(emoji)
            XCTAssertEqual(did, [], layout.name)
            try await Task.sleep(for: .seconds(after))
            XCTAssertEqual(did, ["emoji"], "\(layout): a pause opens emoji, once")
        }
    }

    /// The benchmark asks the grid which key a point is (`resolvedKeyKind`). A real touch there must do the same.
    func testATouchDoesWhatTheGridSays() {
        // An emoji tap that waits for typing to go on has its own test below.
        let wait = NativeKeyboardGridView.emojiWait
        NativeKeyboardGridView.emojiWait = 0
        defer { NativeKeyboardGridView.emojiWait = wait }
        for layout in [KeyboardTestLayout.duoOpenLandscapeSplit, .duoOpenPortraitSplit] {
            let bench = DeliberateTaps(layout, sentences: SplitCorpus.dev(100), contexts: 8)
            for state in DeliberateTaps.State.allCases {
                for key in DeliberateTaps.Key.allCases {
                    bench.forEachTap(key, state, thumb: .sloppy, taps: 20, seed: 5) { grid, point in
                        let said = grid.resolvedKeyKind(at: point)
                        XCTAssertEqual(Self.touch(grid, at: point), said.map(Self.action) ?? "nothing", "\(layout) \(key) \(state) \(point)")
                    }
                }
            }
        }
    }

    private static func action(_ kind: NativeKeyKind) -> String {
        switch kind {
        case .character(let raw, _): raw.lowercased()
        case .space: "space"
        default: "\(kind)"
        }
    }

    /// Puts a finger down at `point` and lifts it: what the grid then asked the keyboard to do.
    private static func touch(_ grid: NativeKeyboardGridView, at point: CGPoint) -> String {
        var did: [String] = []
        grid.onCharacterCommit = { text, _ in did.append(text.lowercased()) }
        grid.onSpaceTap = { did.append("space") }
        grid.onReturnTap = { did.append("returnKey") }
        grid.onDeletePressBegan = { did.append("delete") }
        grid.onShiftTap = { did.append("shift") }
        grid.onToggleNumberPage = { did.append("pageToggle") }
        grid.onGlobeTap = { did.append("globe") }
        grid.onEmojiKeyTap = { did.append("emoji") }
        let finger = StillTouch(at: point)
        grid.touchesBegan([finger], with: nil)
        finger.lifted = true
        grid.touchesEnded([finger], with: nil)
        return did.isEmpty ? "nothing" : did.joined(separator: "+")
    }
}

private final class StillTouch: UITouch {
    var point: CGPoint
    private let start = CACurrentMediaTime()
    var lifted = false

    init(at point: CGPoint) {
        self.point = point
        super.init()
    }

    override var timestamp: TimeInterval { start + (lifted ? 0.06 : 0) }
    override var phase: UITouch.Phase { lifted ? .ended : .began }
    override var majorRadius: CGFloat { 20 }
    override func location(in view: UIView?) -> CGPoint { point }
}

@MainActor
private func prepareSplitTyping() {
    AppGroupConfig.autocorrectEnabled = true
    AppGroupConfig.autoCapitalizationEnabled = true
    AppGroupConfig.showNumberRow = false
    AppGroupConfig.doubleSpacePeriodEnabled = false
    TextPredictionEngine.boundaryPrefetch = false // see TypingReplayTests.setUp
}

// MARK: - The sentences

enum SplitCorpus {
    /// `count` sentences spread evenly over dev400, as letters and spaces: the split keyboard has no "." key, and a trip to
    /// the 123 page isn't what is measured. Sentences with digits or other symbols inside a word are left out.
    static func dev(_ count: Int) -> [String] {
        let letters = EvalCorpus.dev400.compactMap { sentence -> String? in
            let words = sentence.lowercased().split(separator: " ").map { $0.trimmingCharacters(in: .init(charactersIn: ".,!?;:\"()")) }
            guard words.allSatisfy({ !$0.isEmpty && $0.allSatisfy { ("a"..."z").contains($0) || $0 == "'" } }) else { return nil }
            return words.joined(separator: " ")
        }
        guard count < letters.count else { return letters }
        return (0..<count).map { letters[$0 * letters.count / count] }
    }

    /// Words autocorrect gets wrong on every keyboard however exactly they are typed.
    static let knownAutocorrectMisses: Set<String> = ["it's -> its"]
}

// MARK: - The thumbs

/// A pair of thumbs. Sizes are points on the glass (6 to a mm), the same on every layout: wider keys don't make a thumb
/// less exact.
///
/// The headline is `real`: published touches of two-thumb typists on unsplit phones in portrait (letters and spaces from
/// Google's UIST 2024 study and Bi & Zhai 2013, the drop from Henze 2012, who types space from UIST 2024 and arXiv
/// 1504.02134). Nobody has published space taps on a split keyboard, so the left thumb's aim, the inner keys, the left
/// hand, the slips and the size of a person's own offset are guesses.
///
/// `today` is `replayLive`'s thumb, assumed before anyone looked: letters spread a quarter to a half more than the
/// published ones, and spaces twice as much, growing with the keys. It is there so old numbers carry on. A gain that shows
/// only with it is a gain on taps people hardly make.
struct SplitThumb {
    enum Aim { case nearest, left, right }

    /// One standard deviation of the scatter, and how far off the middle of a key they aim, in points.
    struct Hand {
        var letterX, letterY, letterDrop, spaceX, spaceY, spaceLift: Double
        /// Letters land this much towards the middle of the keyboard.
        var inward = 0.0
        /// More scatter on the keys nearest the channel (t g v y b), and with the left thumb.
        var innerKeys = 1.0, leftThumb = 1.0
        /// Share of taps that go wide, with double the scatter.
        var slips = 0.0
        /// Every person misses their own way: how much people differ, on each axis.
        var people = 0.0

        static let published = Hand(letterX: 9.5, letterY: 10, letterDrop: 5, spaceX: 14, spaceY: 11, spaceLift: 5,
                                    innerKeys: 1.15, leftThumb: 1.1, slips: 0.02, people: 4)
        /// `TypingReplayTests.ThumbModel` on the closed Duo: 11.7 and 14.6 pt, spaces 21.8.
        static let assumed: Hand = {
            let closed = KeyboardTestLayout.duoClosed.metrics
            let pitch = Double(closed.keyPitch), row = Double(closed.rowPitch)
            return Hand(letterX: 0.27 * pitch, letterY: 0.26 * row, letterDrop: 0.10 * row, spaceX: 0.5 * pitch,
                        spaceY: 0.26 * row, spaceLift: 0, inward: 0.05 * pitch)
        }()
    }

    let name: String
    var hand = Hand.published
    /// The half of a split space bar they go for. Nearest: the side of the tap before, so the same thumb types both.
    var aim = Aim.right
    /// The left thumb stops this far short of the middle of its half, on the emoji key's side.
    var leftFallsShort = 10.0
    /// The same for the right thumb, on the side of return.
    var rightFallsShort = 0.0
    /// All scatter, times this.
    var scatter = 1.0
    /// Spaces scatter half a key pitch across, however wide the keys are, as `replayLive` has always had it: 28.5 pt on
    /// the split keyboard, 39.6 on the full one.
    var spaceScatterGrowsWithKeys = false
    /// Thumbs that rest near the outer lower corners: the further they reach, the more they scatter and the shorter they
    /// fall, spaces too. The amounts are a guess.
    var reaches = false

    /// Different people in a run, each with their own offset, sharing out the sentences.
    var people: Int { hand.people > 0 ? 5 : 1 }

    static let real = SplitThumb(name: "real-right")
    static let realLeft = SplitThumb(name: "real-left-10short", aim: .left)
    static let realLeftShort = SplitThumb(name: "real-left-30short", aim: .left, leftFallsShort: 30)
    static let realRightShort = SplitThumb(name: "real-right-30short", rightFallsShort: 30)
    static let realNearest = SplitThumb(name: "real-nearest", aim: .nearest)
    static let sloppy = SplitThumb(name: "sloppy-right", scatter: 1.25)
    static let careful = SplitThumb(name: "careful-right", scatter: 0.8)
    static let today = SplitThumb(name: "today-nearest", hand: .assumed, aim: .nearest, leftFallsShort: 0, spaceScatterGrowsWithKeys: true)
    static let todayLeft = SplitThumb(name: "today-left", hand: .assumed, aim: .left, leftFallsShort: 0, spaceScatterGrowsWithKeys: true)
    /// Today's, with spaces that scatter as on the closed Duo.
    static let todayInPoints = SplitThumb(name: "today-in-points", hand: .assumed, aim: .nearest, leftFallsShort: 0)
    static let todayReaching = SplitThumb(name: "today-reaching", hand: .assumed, aim: .nearest, leftFallsShort: 0, reaches: true)
    static let exact = SplitThumb(name: "exact", scatter: 0)

    static let onSplit = [real, realLeft, realLeftShort, realNearest, sloppy, careful, today, todayLeft, todayInPoints, todayReaching]
    /// Both thumbs, stopping near the middle of their half and well short of it, for the runs over every bottom row.
    static let onRows = [real, realRightShort, realLeft, realLeftShort]
    static let onOneSpaceBar = [real, sloppy, careful, today, todayInPoints, todayReaching]

    /// Scatter at the resting place and what each 100 pt of reach adds, as shares of the even thumb's; the share of the way
    /// a reach falls short. 100 pt away they are as exact as the others.
    private static let atRest = 0.85, perHundredPoints = 0.15, fallsShort = 0.04

    /// Where person number `person` of run `seed` comes down on `layout`. Three random numbers per tap, always; two without
    /// slips. The people are the same for every thumb and layout.
    @MainActor
    func placement(on layout: KeyboardTestLayout, person: Int = 0, seed: UInt64 = 0) -> TapPlacement {
        let pitch = Double(layout.metrics.keyPitch), middle = layout.width / 2
        let shiftRow = reaches ? TypingReplayTests.makeLiveGrid(layout).renderedKeyFrames.first { $0.kind == .shift }?.visualFrame.midY ?? 0 : 0
        var own = SeededRandom(seed: (seed &+ 1) &* 7919 &+ UInt64(person))
        let ownX = own.gaussian() * hand.people, ownY = own.gaussian() * hand.people
        return { [self] key, faces, last, rng in
            let slip = hand.slips > 0 && rng.uniform() < hand.slips ? 2.0 : 1
            let first = rng.gaussian() * scatter * slip, second = rng.gaussian() * scatter * slip
            let isSpace = key == " "
            let lastWasLeft = last.map { $0.x < middle } ?? true
            // The thumb. g and v have a key on both halves: `replayLive` always took the right one, real people either
            // (Applied Sciences 2023), so here it is the thumb that typed the letter before.
            var left = lastWasLeft
            var face = faces[faces.count - 1]
            if isSpace {
                left = aim == .nearest ? lastWasLeft : aim == .left
                if faces.count > 1 { face = (left ? faces.min { $0.midX < $1.midX } : faces.max { $0.midX < $1.midX })! }
            } else {
                if faces.count > 1, reaches || hand.people > 0 {
                    face = (left ? faces.min { $0.midX < $1.midX } : faces.max { $0.midX < $1.midX })!
                }
                left = face.midX < middle
            }
            guard scatter > 0 else { return CGPoint(x: face.midX, y: face.midY) }

            var x = Double(face.midX), y = Double(face.midY)
            var spreadX = hand.letterX, spreadY = hand.letterY
            if isSpace {
                spreadX = spaceScatterGrowsWithKeys ? 0.5 * pitch : hand.spaceX
                spreadY = hand.spaceY
                y -= hand.spaceLift
                if faces.count > 1 {
                    x += left ? -leftFallsShort : rightFallsShort
                } else if hand.people > 0 {
                    x = Double(face.minX + face.width * (left ? 0.23 : 0.77)) // the right thumb's place on a phone's bar
                }
            } else {
                y += hand.letterDrop
                if "tgvyb".contains(key) { spreadX *= hand.innerKeys; spreadY *= hand.innerKeys }
            }
            if left { spreadX *= hand.leftThumb; spreadY *= hand.leftThumb }
            if reaches {
                let rest = CGPoint(x: left ? 60 : layout.width - 60, y: shiftRow)
                let dx = Double(rest.x - face.midX), dy = Double(rest.y - face.midY)
                let more = Self.atRest + Self.perHundredPoints * hypot(dx, dy) / 100
                spreadX *= more; spreadY *= more
                x += dx * Self.fallsShort; y += dy * Self.fallsShort
            } else if !isSpace {
                x += (left ? 1 : -1) * (spaceScatterGrowsWithKeys ? 0.05 * pitch : hand.inward)
            }
            return CGPoint(x: x + ownX + first * spreadX, y: y + ownY + second * spreadY)
        }
    }
}

// MARK: - Counting

/// Wrong words by sentence, and how sure the total is.
private struct SentenceScores: Codable {
    var words: [Int], errors: [Int]
    var uncutWords = 0, uncutErrors = 0

    init(count: Int) { words = Array(repeating: 0, count: count); errors = words }

    private static func percent(_ errors: Int, _ words: Int) -> Double { 100 * Double(errors) / Double(max(1, words)) }

    /// The middle 95% of `value` over 1000 draws of as many sentences, with replacement.
    private func interval(_ value: (_ errors: Int, _ words: Int) -> Double, errors: [Int]) -> (Double, Double) {
        var rng = SeededRandom(seed: 1)
        let draws = (0..<1000).map { _ -> Double in
            var e = 0, w = 0
            for _ in words.indices {
                let i = Int(rng.next() % UInt64(words.count))
                e += errors[i]; w += words[i]
            }
            return value(e, w)
        }.sorted()
        return (draws[25], draws[974])
    }

    var summary: String {
        let (low, high) = interval(Self.percent, errors: errors)
        return String(format: "%.2f [%.1f, %.1f]", Self.percent(errors.reduce(0, +), words.reduce(0, +)), low, high)
    }

    /// The change in points of a percent, resampling the sentences' own differences.
    func change(from old: SentenceScores) -> String {
        let difference = zip(errors, old.errors).map { $0 - $1 }
        let (low, high) = interval(Self.percent, errors: difference)
        return String(format: "%+.2f [%+.2f, %+.2f]", Self.percent(difference.reduce(0, +), words.reduce(0, +)), low, high)
    }
}

/// What the taps of a replay hit, leaving out those made after the emoji keyboard had opened.
private struct Landings: CustomStringConvertible {
    var taps = 0, spaces = 0, spaceOn: [String: Int] = [:]
    /// Taps for the keys along the channel (t and y, and g and v on either half).
    var innerLetters = 0
    /// Typed nothing: in the channel between the halves, or off the top or bottom of the keys.
    var channelLetters = 0, channelSpaces = 0, offTheEdge = 0

    /// Spaces that hit a key which stops the typing: another page or keyboard, or a message sent.
    var stray: Int { ["emoji", "globe", "pageToggle", "returnKey"].reduce(0) { $0 + (spaceOn[$1] ?? 0) } }

    mutating func add(_ tap: ReplayedTap, channel: ClosedRange<CGFloat>?) {
        guard !tap.derailed else { return }
        taps += 1
        let isSpace = tap.aimedAt == " "
        if isSpace {
            spaces += 1
            let what = switch tap.kind {
            case .space?: "space"
            case .character(let raw, _)?: raw.first?.isLetter == true ? "letter" : raw == "," ? "comma" : "period"
            case let kind?: "\(kind)"
            case nil: "nothing"
            }
            spaceOn[what, default: 0] += 1
        } else if "tgvy".contains(tap.aimedAt) {
            innerLetters += 1
        }
        guard tap.kind == nil else { return }
        if let channel, channel.contains(tap.point.x) {
            if isSpace { channelSpaces += 1 } else { channelLetters += 1 }
        } else {
            offTheEdge += 1
        }
    }

    var description: String {
        func share(_ n: Int, _ of: Int) -> String { String(format: "%.2f", 100 * Double(n) / Double(max(1, of))) }
        return "n=\(taps) lost-in-channel=\(share(channelLetters + channelSpaces, taps))% "
            + "(letters \(channelLetters), \(share(channelLetters, innerLetters))% of \(innerLetters) for inner letters; "
            + "spaces \(channelSpaces)) lost-off-edge=\(share(offTheEdge, taps))% | \(spaces) spaces: "
            + "stray=\(share(stray, spaces)) " + spaceOn.sorted { ($1.value, $0.key) < ($0.value, $1.key) }.map { "\($0.key)=\(share($0.value, spaces))" }.joined(separator: " ")
    }
}

@MainActor
private extension KeyboardTestLayout {
    /// Between the halves: from the innermost key on the left (g) to the innermost on the right.
    var channel: ClosedRange<CGFloat>? {
        guard isSplit else { return nil }
        let faces = TypingReplayTests.makeLiveGrid(self).renderedKeyFrames.map(\.visualFrame)
        // t and y stand half a key further out than g, so the empty part starts at t and ends at y.
        let left = faces.filter { $0.midX < width / 2 && $0.minY < 20 }.map(\.maxX).max() ?? 0
        let right = faces.filter { $0.midX > width / 2 && $0.minY < 20 }.map(\.minX).min() ?? 0
        return left...right
    }
}

// MARK: - Taps on purpose

/// Taps really meant for the keys around the letters, made with the letters' scatter, after different texts.
@MainActor
private final class DeliberateTaps {
    enum Key: String, CaseIterable {
        case emoji, globe, numbers = "123", returnKey = "return", shift, delete, comma, period

        var kind: NativeKeyKind {
            switch self {
            case .emoji: .emoji
            case .globe: .globe
            case .numbers: .pageToggle
            case .returnKey: .returnKey
            case .shift: .shift
            case .delete: .delete
            case .comma: .character(raw: ",", isTopRowLetter: false)
            case .period: .character(raw: ".", isTopRowLetter: false)
            }
        }
    }

    /// What was typed before the tap: nothing; half of a word; a whole word and no space ("great"); a word and its space.
    enum State: String, CaseIterable { case empty, midWord = "mid-word", word, space }

    struct Outcome { var meant = 0, space = 0, letter = 0, otherKey = 0, nothing = 0 }

    let layout: KeyboardTestLayout
    private let grid: NativeKeyboardGridView
    private var keyboards: [State: [(model: KeyboardViewModel, text: Text)]] = [:]

    private final class Text { var value = "" }

    /// `contexts`: texts per state. Taps go round them.
    init(_ layout: KeyboardTestLayout, sentences: [String], contexts: Int = 40) {
        self.layout = layout
        grid = TypingReplayTests.makeLiveGrid(layout)
        grid.touchModel = TouchModelStore(defaults: nil)
        let learned = AppGroupConfig.learnedWords
        AppGroupConfig.learnedWords = []
        defer { AppGroupConfig.learnedWords = learned }
        // The same sentence ends, cut at a word of four letters or more, for all states.
        let texts = sentences.enumerated().compactMap { i, sentence -> (before: String, word: String)? in
            let words = sentence.split(separator: " ").map { $0.filter(\.isLetter) }
            let long = words.indices.filter { words[$0].count >= 4 }
            guard !long.isEmpty else { return nil }
            let at = long[i % long.count]
            return (words[..<at].map { $0 + " " }.joined(), words[at])
        }
        precondition(texts.count >= contexts)
        for state in State.allCases {
            keyboards[state] = (0..<contexts).map { i in
                let (before, word) = texts[i * texts.count / contexts]
                switch state {
                case .empty: return Self.keyboard(after: "")
                case .midWord: return Self.keyboard(after: before + word.prefix((word.count + 1) / 2))
                case .word: return Self.keyboard(after: before + word)
                case .space: return Self.keyboard(after: before + word + " ")
                }
            }
        }
    }

    private static func keyboard(after typed: String) -> (model: KeyboardViewModel, text: Text) {
        let text = Text(), model = KeyboardViewModel()
        model.nextTurn = { $0() }
        model.insertTextHandler = { text.value.append($0) }
        model.deleteBackwardHandler = { if !text.value.isEmpty { text.value.removeLast() } }
        model.documentContextBeforeInputProvider = { text.value }
        model.documentContextAfterInputProvider = { "" }
        model.hasTextProvider = { !text.value.isEmpty }
        model.postProcessorProvider = { nil }
        model.usePersonalLanguage(PersonalLanguage(defaults: nil))
        model.refreshState(hasFullAccess: true, needsInputModeSwitchKey: true, traits: FieldTraits())
        for c in typed {
            if c == " " { model.handleSpaceTap() } else {
                model.handleCharacterTap(model.shiftState.isUppercased ? c.uppercased() : String(c))
            }
        }
        return (model, text)
    }

    private func face(_ key: Key) -> CGRect? { grid.renderedKeyFrames.first { $0.kind == key.kind }?.visualFrame }

    func has(_ key: Key) -> Bool { face(key) != nil }

    /// The points are the same for every state and every version of the code.
    func forEachTap(_ key: Key, _ state: State, thumb: SplitThumb, taps: Int, seed: UInt64,
                    _ body: (NativeKeyboardGridView, CGPoint) -> Void) {
        guard let face = face(key), let keyboards = keyboards[state] else { return }
        let places = (0..<thumb.people).map { thumb.placement(on: layout, person: $0, seed: seed) }
        var rng = SeededRandom(seed: seed)
        for i in 0..<taps {
            let point = places[(i / keyboards.count) % places.count]("*", [face], nil, &rng)
            let model = keyboards[i % keyboards.count].model
            grid.page = model.page
            grid.shiftState = model.shiftState
            grid.activeWordPrefix = model.activeWordPrefix
            grid.letterPriorProvider = { model.nextLetterPrior(forPrefix: $0) }
            grid.wordEndProbabilityProvider = { model.wordEndProbability(forPrefix: $0) }
            grid.periodEndProbabilityProvider = { model.periodEndProbability(forPrefix: $0) }
            body(grid, point)
        }
    }

    func run(_ key: Key, _ state: State, thumb: SplitThumb, taps: Int, seed: UInt64) -> Outcome {
        var out = Outcome()
        forEachTap(key, state, thumb: thumb, taps: taps, seed: seed) { grid, point in
            switch grid.resolvedKeyKind(at: point) {
            case nil: out.nothing += 1
            case key.kind?: out.meant += 1
            case .space?: out.space += 1
            case .character?: out.letter += 1
            default: out.otherKey += 1
            }
        }
        return out
    }
}
