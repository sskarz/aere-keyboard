import UIKit
import XCTest

/// The user-customisable bottom row and key height (Shared/KeyboardBottomRowLayout.swift, BottomRowSolver,
/// NativeKeyboardGridView, KeyboardViewModel, the app's KeyboardSettings).
@MainActor
final class BottomRowLayoutTests: XCTestCase {
    private typealias Slot = BottomRowLayout.Slot

    override func setUp() async throws {
        try await super.setUp()
        AppGroupConfig.bottomRowLayout = nil
        AppGroupConfig.showNumberRow = false
        AppGroupConfig.splitKeyboardLandscape = true
        AppGroupConfig.splitKeyboardPortrait = true
    }

    override func tearDown() async throws {
        // Shared with every other test on this simulator: never leave a custom row behind.
        AppGroupConfig.bottomRowLayout = nil
        AppGroupConfig.showEmojiKey = true
        AppGroupConfig.showGlobeKey = true
        try await super.tearDown()
    }

    // MARK: - Model

    func testCodableRoundTripAndLossyDecoding() throws {
        var layout = BottomRowLayout.defaults(hasGlobe: true)
        layout.add(.comma)
        layout.heightPreset = .extraLarge
        let data = try XCTUnwrap(layout.encoded())
        XCTAssertEqual(BottomRowLayout.decode(data), layout)

        // A key or height a newer version added is skipped, never fatal.
        let future = #"{"version":2,"keys":[{"kind":"123","units":1},{"kind":"hologram","units":2},{"kind":"space","units":6.5},{"kind":"return","units":2.5}],"heightPreset":"XXL"}"#
        let decoded = try XCTUnwrap(BottomRowLayout.decode(Data(future.utf8)))
        XCTAssertEqual(decoded.kinds, [.pageToggle, .space, .returnKey])
        XCTAssertEqual(decoded.heightPreset, .medium)
        XCTAssertEqual(decoded.version, 2)
        XCTAssertNil(BottomRowLayout.decode(Data("not json".utf8)))

        // Through the App Group, as the app saves it and the keyboard reads it.
        AppGroupConfig.bottomRowLayout = layout
        XCTAssertEqual(AppGroupConfig.bottomRowLayout, layout)
        AppGroupConfig.bottomRowLayout = nil
        XCTAssertNil(AppGroupConfig.bottomRowLayoutData)
    }

    func testDefaultsMatchTheBuiltInRow() {
        func units(_ l: BottomRowLayout) -> [String] { l.keys.map { "\($0.kind.rawValue):\($0.units)" } }
        XCTAssertEqual(units(.defaults(hasGlobe: true)), ["123:1.0", "globe:1.0", "emoji:1.0", "space:3.5", "period:1.0", "return:2.5"])
        XCTAssertEqual(units(.defaults(hasGlobe: true, showEmojiKey: false)), ["123:1.0", "globe:1.0", "space:4.5", "period:1.0", "return:2.5"])
        XCTAssertEqual(units(.defaults(hasGlobe: false)), ["123:1.5", "emoji:1.0", "space:5.0", "return:2.5"])
        XCTAssertEqual(units(.defaults(hasGlobe: false, showEmojiKey: false)), ["123:2.5", "space:5.0", "return:2.5"])
        for globe in [true, false] {
            for emoji in [true, false] {
                let layout = BottomRowLayout.defaults(hasGlobe: globe, showEmojiKey: emoji)
                XCTAssertTrue(layout.isBalanced)
                XCTAssertEqual(layout.validated(needsGlobe: globe), layout, "defaults are already valid")
            }
        }
    }

    func testMigrationSeedsFromTheExistingToggles() {
        AppGroupConfig.lastNeedsInputModeSwitchKey = false
        AppGroupConfig.showEmojiKey = false
        AppGroupConfig.showGlobeKey = false
        let settings = KeyboardSettings()
        XCTAssertNil(settings.bottomRowLayout, "nothing is saved until the row is edited")
        XCTAssertEqual(settings.effectiveBottomRow, .defaults(hasGlobe: false, showEmojiKey: false))

        // Where iOS needs the keyboard's own globe, the seed has it even though the old Globe Key toggle was off.
        AppGroupConfig.lastNeedsInputModeSwitchKey = true
        AppGroupConfig.showEmojiKey = true
        let globeSettings = KeyboardSettings()
        XCTAssertEqual(globeSettings.effectiveBottomRow, .defaults(hasGlobe: true, showEmojiKey: true))

        // Once the row is customised, the Emoji Key toggle edits it (and the row keeps the toggle in step).
        var custom = globeSettings.effectiveBottomRow
        custom.add(.comma)
        globeSettings.bottomRowLayout = custom
        XCTAssertEqual(AppGroupConfig.bottomRowLayout, custom)
        globeSettings.showEmojiKey = false
        XCTAssertEqual(globeSettings.bottomRowLayout?.contains(.emoji), false)
        XCTAssertEqual(AppGroupConfig.bottomRowLayout?.contains(.emoji), false)
        XCTAssertTrue(globeSettings.bottomRowLayout?.isBalanced ?? false)
        var withEmoji = globeSettings.bottomRowLayout ?? custom
        withEmoji.add(.emoji)
        globeSettings.bottomRowLayout = withEmoji
        XCTAssertTrue(globeSettings.showEmojiKey)
        XCTAssertTrue(AppGroupConfig.showEmojiKey)
        globeSettings.bottomRowLayout = nil
        AppGroupConfig.lastNeedsInputModeSwitchKey = nil
    }

    func testValidationDropsDuplicatesAddsRequiredKeysClampsAndBalances() {
        let messy = BottomRowLayout(keys: [
            Slot(kind: .emoji, units: 0.3),
            Slot(kind: .space, units: 1),
            Slot(kind: .emoji, units: 2),
            Slot(kind: .comma, units: .nan),
            Slot(kind: .period, units: 1.26),
        ])
        let valid = messy.validated(needsGlobe: true)
        XCTAssertEqual(valid.kinds, [.pageToggle, .globe, .emoji, .space, .comma, .period, .returnKey])
        XCTAssertTrue(valid.isBalanced)
        for slot in valid.keys {
            XCTAssertGreaterThanOrEqual(slot.units, slot.kind.minimumUnits, "\(slot.kind)")
            XCTAssertEqual(slot.units.truncatingRemainder(dividingBy: 0.5), 0, "\(slot.kind) snaps to 0.5 units")
        }
        XCTAssertGreaterThanOrEqual(valid.units(of: .space) ?? 0, 3)
        XCTAssertGreaterThanOrEqual(valid.units(of: .returnKey) ?? 0, 1.5)

        // Too wide: space gives first, then the widest keys.
        let wide = BottomRowLayout(keys: [Slot(kind: .pageToggle, units: 4), Slot(kind: .space, units: 6),
                                          Slot(kind: .returnKey, units: 5)]).validated(needsGlobe: false)
        XCTAssertTrue(wide.isBalanced)
        XCTAssertEqual(wide.units(of: .space), 3)
        // Every key at its minimum still fits (minimums add up to 9.5).
        let all = BottomRowLayout(keys: BottomRowKey.allCases.map { Slot(kind: $0, units: 0) }).validated(needsGlobe: true)
        XCTAssertEqual(all.keys.count, BottomRowKey.allCases.count)
        XCTAssertTrue(all.isBalanced)
        // Validation is idempotent.
        XCTAssertEqual(valid.validated(needsGlobe: true), valid)
    }

    func testGlobeIsPutBackWheneverIOSNeedsIt() {
        let noGlobe = BottomRowLayout(keys: [Slot(kind: .pageToggle, units: 2), Slot(kind: .space, units: 6),
                                             Slot(kind: .returnKey, units: 2)])
        XCTAssertEqual(noGlobe.validated(needsGlobe: true).kinds, [.pageToggle, .globe, .space, .returnKey])
        XCTAssertFalse(noGlobe.validated(needsGlobe: false).contains(.globe))
        // ...and only then: where iOS draws its own, a saved globe isn't shown (its width goes to space).
        let withGlobe = BottomRowLayout.defaults(hasGlobe: true)
        let stripped = withGlobe.validated(needsGlobe: false)
        XCTAssertFalse(stripped.contains(.globe))
        XCTAssertEqual(stripped.units(of: .space), 4.5)
        XCTAssertTrue(stripped.isBalanced)
        XCTAssertFalse(BottomRowLayout.isRemovable(.globe))
        var layout = withGlobe
        XCTAssertFalse(layout.remove(.globe))
        XCTAssertFalse(layout.remove(.space))
        var plain = BottomRowLayout.defaults(hasGlobe: false)
        XCTAssertFalse(plain.add(.globe), "the globe isn't the user's to add")

        // The grid enforces it at layout time too, whatever it is handed.
        let grid = makeGrid(width: 402, layout: noGlobe, needsGlobe: true)
        XCTAssertEqual(grid.renderedKeyFrames.filter { $0.kind == .globe }.count, 1)
        grid.needsInputModeSwitchKey = false
        XCTAssertEqual(grid.renderedKeyFrames.filter { $0.kind == .globe }.count, 0)

        // The old Globe Key toggle can no longer hide the globe where iOS needs it (guideline 4.4.1).
        AppGroupConfig.showGlobeKey = false
        let vm = KeyboardViewModel()
        vm.refreshState(hasFullAccess: false, needsInputModeSwitchKey: true, traits: FieldTraits())
        XCTAssertTrue(vm.showGlobeKey)
        XCTAssertEqual(AppGroupConfig.lastNeedsInputModeSwitchKey, true, "recorded for the app's editor")
        vm.refreshState(hasFullAccess: false, needsInputModeSwitchKey: false, traits: FieldTraits())
        XCTAssertFalse(vm.showGlobeKey)
        XCTAssertEqual(AppGroupConfig.lastNeedsInputModeSwitchKey, false)
    }

    func testEditingOperations() {
        var layout = BottomRowLayout.defaults(hasGlobe: false) // 123 1.5 · emoji 1 · space 5 · return 2.5
        XCTAssertTrue(layout.add(.comma))
        XCTAssertEqual(layout.kinds, [.pageToggle, .emoji, .comma, .space, .returnKey])
        XCTAssertEqual(layout.units(of: .space), 4)
        XCTAssertTrue(layout.add(.period))
        XCTAssertEqual(layout.kinds, [.pageToggle, .emoji, .comma, .space, .period, .returnKey])
        XCTAssertFalse(layout.add(.period), "no duplicates")
        XCTAssertTrue(layout.isBalanced)
        // The globe comes back after 123 where iOS needs it, taking room from the widest keys.
        let needed = layout.validated(needsGlobe: true)
        XCTAssertEqual(needed.kinds.prefix(2), [.pageToggle, .globe])
        XCTAssertTrue(needed.isBalanced)

        layout.move(from: 0, to: 5)
        XCTAssertEqual(layout.kinds[5], .pageToggle)
        XCTAssertTrue(layout.isBalanced)

        // The edge between two keys moves in half units, never past a minimum.
        var edges = BottomRowLayout.defaults(hasGlobe: true) // … "." 1 · return 2.5
        let period = edges.kinds.firstIndex(of: .period)!
        XCTAssertEqual(edges.moveEdge(after: period, by: 0.4), 0.5)
        XCTAssertEqual(edges.units(of: .period), 1.5)
        XCTAssertEqual(edges.units(of: .returnKey), 2)
        XCTAssertEqual(edges.moveEdge(after: period, by: 0.2), 0, "under a quarter unit does nothing")
        XCTAssertEqual(edges.moveEdge(after: period, by: 20), 0.5, "return stops at its minimum")
        XCTAssertEqual(edges.units(of: .returnKey), 1.5)
        XCTAssertEqual(edges.moveEdge(after: period - 1, by: -20), -0.5, "space stops at its minimum")
        XCTAssertEqual(edges.units(of: .space), 3)
        XCTAssertTrue(edges.isBalanced)

        // Resizing trades with the space bar; removing gives the width to it.
        var simple = BottomRowLayout.defaults(hasGlobe: true)
        XCTAssertTrue(simple.resize(.returnKey, steps: 1))
        XCTAssertEqual(simple.units(of: .returnKey), 3)
        XCTAssertEqual(simple.units(of: .space), 3)
        XCTAssertFalse(simple.resize(.returnKey, steps: 1), "every other key is at its minimum")
        XCTAssertFalse(simple.resize(.period, steps: -1), "already at its minimum")
        var plain = BottomRowLayout.defaults(hasGlobe: false, showEmojiKey: false) // 123 2.5 · space 5 · return 2.5
        XCTAssertTrue(plain.resize(.returnKey, steps: 4))
        XCTAssertEqual(plain.units(of: .space), 3)
        XCTAssertTrue(plain.resize(.returnKey, steps: 1), "space at its minimum: the widest other key gives")
        XCTAssertEqual(plain.units(of: .pageToggle), 2)
        XCTAssertTrue(plain.isBalanced)
        XCTAssertTrue(simple.remove(.emoji))
        XCTAssertEqual(simple.units(of: .space), 4)
        XCTAssertTrue(simple.isBalanced)

        // On the numbers and symbols pages the comma's width goes to the space bar.
        var withComma = BottomRowLayout.defaults(hasGlobe: true)
        withComma.add(.comma)
        let other = withComma.forNonLetterPages()
        XCTAssertFalse(other.contains(.comma))
        XCTAssertEqual(other.units(of: .space), (withComma.units(of: .space) ?? 0) + 1)
        XCTAssertTrue(other.isBalanced)
    }

    // MARK: - Grid geometry

    /// The defaults drawn through the custom path are the built-in row exactly (frames and hit frames), on
    /// every page and phone width class.
    func testDefaultsThroughTheCustomPathReproduceTheBuiltInRowExactly() throws {
        for width in [CGFloat(375), 402, 440, 452, 800] {
            for globe in [true, false] {
                for emoji in [true, false] {
                    for page in [KeyboardPage.letters, .numbers, .symbols] {
                        let split = width >= KeyboardLayoutMetrics.wideThreshold
                        let legacy = makeGrid(width: width, layout: nil, needsGlobe: globe, showGlobe: globe, showEmoji: emoji, page: page)
                        var layout = BottomRowLayout.defaults(hasGlobe: globe, showEmojiKey: emoji)
                        // The built-in split row has no "." key.
                        if split { layout.keys.removeAll { $0.kind == .period } }
                        let custom = makeGrid(width: width, layout: layout, needsGlobe: globe, page: page)
                        let label = "width \(width) globe \(globe) emoji \(emoji) page \(page)"
                        // Same keys and frames (the built-in row lists "." before space; order doesn't matter,
                        // hit frames never overlap).
                        func sorted(_ grid: NativeKeyboardGridView) -> [(kind: NativeKeyKind, visual: CGRect, hit: CGRect)] {
                            zip(grid.renderedKeyFrames, grid.renderedHitFrames)
                                .map { (kind: $0.0.kind, visual: $0.0.visualFrame, hit: $0.1.hitFrame) }
                                .sorted { ($0.visual.minY, $0.visual.minX) < ($1.visual.minY, $1.visual.minX) }
                        }
                        let a = sorted(legacy), b = sorted(custom)
                        XCTAssertEqual(a.count, b.count, label)
                        for (lhs, rhs) in zip(a, b) {
                            XCTAssertEqual(lhs.kind, rhs.kind, label)
                            assertEqual(lhs.visual, rhs.visual, "\(label) \(lhs.kind)")
                            assertEqual(lhs.hit, rhs.hit, "\(label) \(lhs.kind) hit")
                        }
                        XCTAssertEqual(legacy.metrics, custom.metrics, label)
                    }
                }
            }
        }
    }

    /// Random valid rows tile the bottom row with no gaps (standard) or two gap-free clusters (split), reach the
    /// view edges and bottom, and route every tap along the row to a bottom-row key.
    func testRandomLayoutsTileTheRowWithoutGapsInEveryWidthClass() throws {
        var rng = SeededGenerator(seed: 42)
        let cases: [(CGFloat, Bool)] = [(375, true), (402, true), (430, true), (452, true), (800, false), (800, true)]
        for _ in 0..<40 {
            let layout = randomLayout(&rng)
            for (width, split) in cases {
                for preset in [KeyHeightPreset.small, .extraLarge] {
                    var l = layout
                    l.heightPreset = preset
                    let needsGlobe = Bool.random(using: &rng)
                    let grid = makeGrid(width: width, layout: l, needsGlobe: needsGlobe, split: split)
                    let label = "\(l.kinds.map(\.rawValue)) width \(width) split \(split) \(preset)"
                    let rowTop = try XCTUnwrap(grid.renderedKeyFrames.first { $0.kind == .pageToggle }?.visualFrame.minY)
                    let bottom = grid.renderedHitFrames.enumerated()
                        .filter { grid.renderedKeyFrames[$0.offset].visualFrame.minY >= rowTop - 0.5 }
                        .map(\.element)
                        .sorted { $0.hitFrame.minX < $1.hitFrame.minX }
                    let expected = l.validated(needsGlobe: needsGlobe).keys.count + (grid.metrics.isSplit ? 1 : 0)
                    XCTAssertEqual(bottom.count, expected, label)
                    XCTAssertEqual(bottom.first?.hitFrame.minX ?? -1, 0, accuracy: 0.01, label)
                    XCTAssertEqual(bottom.last?.hitFrame.maxX ?? -1, width, accuracy: 0.01, label)
                    XCTAssertGreaterThanOrEqual(bottom.map(\.hitFrame.maxY).min() ?? 0, grid.bounds.height - 0.01, label)
                    let pairs = Array(zip(bottom, bottom.dropFirst()))
                    if grid.metrics.isSplit {
                        // One channel between the space halves; everything else meets mid-gap.
                        let gaps = pairs.filter { abs($0.0.hitFrame.maxX - $0.1.hitFrame.minX) > 0.01 }
                        XCTAssertLessThanOrEqual(gaps.count, 1, label)
                        for (lhs, rhs) in pairs { XCTAssertLessThanOrEqual(lhs.hitFrame.maxX, rhs.hitFrame.minX + 0.01, label) }
                    } else {
                        for (lhs, rhs) in pairs {
                            XCTAssertEqual(lhs.hitFrame.maxX, rhs.hitFrame.minX, accuracy: 0.01, label)
                        }
                        let y = rowTop + grid.metrics.keyHeight / 2
                        var x: CGFloat = 0.5
                        while x < width {
                            let kind = grid.keyKind(at: CGPoint(x: x, y: y))
                            XCTAssertTrue(kind.map(Self.isBottomRowKind) ?? false, "\(label) x=\(x) -> \(String(describing: kind))")
                            x += 3
                        }
                    }
                    // Faces stay inside the margins and never overlap.
                    let faces = grid.renderedKeyFrames.filter { $0.visualFrame.minY >= rowTop - 0.5 }.map(\.visualFrame)
                        .sorted { $0.minX < $1.minX }
                    for (lhs, rhs) in zip(faces, faces.dropFirst()) {
                        XCTAssertLessThanOrEqual(lhs.maxX, rhs.minX + 0.01, label)
                    }
                    XCTAssertGreaterThanOrEqual(faces.first?.minX ?? -1, grid.metrics.sideMargin - 0.01, label)
                    XCTAssertLessThanOrEqual(faces.last?.maxX ?? .infinity, width - grid.metrics.sideMargin + 0.01, label)
                }
            }
        }
    }

    func testSplitKeepsTheOrderWithNativeWidths() throws {
        let layout = BottomRowLayout(keys: [Slot(kind: .emoji, units: 1), Slot(kind: .pageToggle, units: 3),
                                            Slot(kind: .space, units: 3), Slot(kind: .period, units: 1),
                                            Slot(kind: .returnKey, units: 2)])
        let grid = makeGrid(width: 800, layout: layout, needsGlobe: false)
        XCTAssertTrue(grid.metrics.isSplit)
        let kinds = grid.renderedKeyFrames.suffix(6).map(\.kind)
        XCTAssertEqual(kinds, [.emoji, .pageToggle, .space(isRightHalf: false), .space(isRightHalf: true),
                               .character(raw: ".", isTopRowLetter: false), .returnKey])
        let page = try XCTUnwrap(grid.renderedKeyFrames.first { $0.kind == .pageToggle }?.visualFrame)
        let emoji = try XCTUnwrap(grid.renderedKeyFrames.first { $0.kind == .emoji }?.visualFrame)
        XCTAssertEqual(page.width, grid.metrics.splitPageKeyWidth, accuracy: 0.01, "sizes are ignored when split")
        XCTAssertEqual(emoji.width, grid.metrics.splitUtilityKeyWidth, accuracy: 0.01)
        XCTAssertEqual(emoji.minX, grid.metrics.sideMargin, accuracy: 0.01)
    }

    /// A customised row (comma added, space narrower, emoji moved past space, XL keys) on iPhone Duo, in SCREEN
    /// points: closed (452pt view at x=7, view bottom at 646) and unfolded split (800pt view at x=75.5, bottom 653).
    func testDuoClosedAndUnfoldedFramesForACustomRow() throws {
        let custom = BottomRowLayout(keys: [Slot(kind: .pageToggle, units: 1), Slot(kind: .globe, units: 1),
                                            Slot(kind: .comma, units: 1), Slot(kind: .space, units: 3),
                                            Slot(kind: .emoji, units: 1), Slot(kind: .period, units: 1),
                                            Slot(kind: .returnKey, units: 2)], heightPreset: .extraLarge)
        XCTAssertEqual(custom.validated(needsGlobe: true), custom)
        func frame(_ grid: NativeKeyboardGridView, _ kind: NativeKeyKind) throws -> CGRect {
            try XCTUnwrap(grid.renderedKeyFrames.first { $0.kind == kind }?.visualFrame, "\(kind)")
        }
        let comma = NativeKeyKind.character(raw: ",", isTopRowLetter: false)
        let period = NativeKeyKind.character(raw: ".", isTopRowLetter: false)

        // Closed: the 10-unit grid of the cover keyboard (pitch 43.5, margin 18.5 on screen).
        let closed = makeGrid(width: 452, layout: custom, needsGlobe: true)
        let m = closed.metrics
        XCTAssertEqual(m.widthClass, .foldClosed)
        XCTAssertEqual(m.keyHeight, 55, accuracy: 0.01, "XL: 45 + 10")
        let dx: CGFloat = 7
        let dy = 646 - closed.bounds.height // the view's bottom edge is fixed by the system
        let units: [(NativeKeyKind, CGFloat, CGFloat)] = [(.pageToggle, 0, 1), (.globe, 1, 1), (comma, 2, 1),
                                                         (.space(isRightHalf: false), 3, 3), (.emoji, 6, 1),
                                                         (period, 7, 1), (.returnKey, 8, 2)]
        for (kind, start, width) in units {
            let f = try frame(closed, kind)
            XCTAssertEqual(f.minX + dx, 18.5 + start * m.keyPitch, accuracy: 0.5, "\(kind)")
            XCTAssertEqual(f.width, width * m.keyPitch - m.keyGap, accuracy: 0.01, "\(kind)")
            XCTAssertEqual(f.maxY + dy, 639, accuracy: 0.5, "the bottom row keeps Apple's distance to the bottom")
            XCTAssertEqual(closed.keyKind(at: CGPoint(x: f.midX, y: f.midY)), kind)
        }
        XCTAssertEqual(try frame(closed, .returnKey).maxX + dx, 447.67, accuracy: 0.5)
        // The visible keyboard (with the Duo's 12pt platter strip) grows upward by 4 × 10pt; the bar stays native.
        let native = KeyboardLayoutMetrics.resolve(width: 452, showNumberRow: false, splitEnabled: true)
        let xl = KeyboardLayoutMetrics.resolve(width: 452, showNumberRow: false, splitEnabled: true, keyHeightOffset: 10)
        XCTAssertEqual(xl.platterTopPadding, 12)
        XCTAssertEqual(xl.topToFirstRow, native.topToFirstRow, accuracy: 0.01)
        XCTAssertEqual(646 - xl.visibleKeyboardHeight, 374 - 40, accuracy: 0.5)

        // Unfolded split: the user's order, Apple's split widths, two clusters around a centre channel.
        let open = makeGrid(width: 800, layout: custom, needsGlobe: true)
        let o = open.metrics
        XCTAssertTrue(o.isSplit)
        XCTAssertEqual(o.keyHeight, 48.67, accuracy: 0.01, "XL: 38.67 + 10")
        let ox: CGFloat = 75.5
        let oy = 653 - open.bounds.height
        let order = open.renderedKeyFrames.suffix(8).map(\.kind)
        XCTAssertEqual(order, [.pageToggle, .globe, comma, .space(isRightHalf: false), .space(isRightHalf: true),
                               .emoji, period, .returnKey])
        XCTAssertEqual(try frame(open, .pageToggle).minX + ox, 85, accuracy: 0.5)
        XCTAssertEqual(try frame(open, .globe).minX + ox, 136.67, accuracy: 0.5, "Apple's globe position with three keys there")
        XCTAssertEqual(try frame(open, comma).width, o.splitUtilityKeyWidth, accuracy: 0.01)
        XCTAssertEqual(try frame(open, .space(isRightHalf: false)).maxX, o.splitLeftRow1MaxX, accuracy: 0.01,
                       "left half ends under T")
        XCTAssertEqual(try frame(open, .space(isRightHalf: true)).width, o.splitSpaceMinWidth, accuracy: 0.01,
                       "three keys on the right: its half goes on into the channel, a little past Y")
        XCTAssertEqual(try frame(open, .space(isRightHalf: true)).minX, o.splitRightRow1MinX, accuracy: 10)
        XCTAssertEqual(try frame(open, .returnKey).maxX + ox, 866, accuracy: 0.5)
        XCTAssertEqual(try frame(open, .emoji).maxX + o.keyGap, try frame(open, period).minX, accuracy: 0.01)
        for item in open.renderedKeyFrames.suffix(8) {
            XCTAssertEqual(item.visualFrame.maxY + oy, 653 - o.gridBottomInset, accuracy: 0.5)
            XCTAssertEqual(open.keyKind(at: CGPoint(x: item.visualFrame.midX, y: item.visualFrame.midY)), item.kind)
        }
        let rowY = try frame(open, .pageToggle).midY
        XCTAssertNil(open.keyKind(at: CGPoint(x: 400, y: rowY)), "the centre channel types nothing")
        // A re-presentation of the XL keyboard at its own (compensated) height is recognised (the compensation holds).
        let cached = KeyboardLayoutMetrics.resolve(width: 800, showNumberRow: false, splitEnabled: true,
                                                   hostPresentation: .cachedHeight, keyHeightOffset: 10)
        XCTAssertEqual(KeyboardLayoutMetrics.classifyPresentation(
            viewSize: CGSize(width: 800, height: cached.totalHeight), showNumberRow: false, splitEnabled: true,
            keyHeightOffset: 10, firstInProcess: false), .cachedHeight)
        XCTAssertEqual(cached.topToFirstRow, o.topToFirstRow, accuracy: 0.01)
    }

    func testCommaOnlyOnTheLettersPage() throws {
        var layout = BottomRowLayout.defaults(hasGlobe: true)
        layout.add(.comma)
        let grid = makeGrid(width: 402, layout: layout, needsGlobe: true)
        func bottomKinds() -> [NativeKeyKind] {
            let top = grid.renderedKeyFrames.first { $0.kind == .pageToggle }!.visualFrame.minY
            return grid.renderedKeyFrames.filter { $0.visualFrame.minY >= top - 0.5 }.map(\.kind)
        }
        XCTAssertTrue(bottomKinds().contains(.character(raw: ",", isTopRowLetter: false)))
        let lettersSpace = try XCTUnwrap(grid.renderedKeyFrames.first { $0.kind == .space(isRightHalf: false) }?.visualFrame)
        for page in [KeyboardPage.numbers, .symbols] {
            grid.page = page
            grid.layoutIfNeeded()
            XCTAssertFalse(bottomKinds().contains(.character(raw: ",", isTopRowLetter: false)), "\(page)")
            let space = try XCTUnwrap(grid.renderedKeyFrames.first { $0.kind == .space(isRightHalf: false) }?.visualFrame)
            XCTAssertEqual(space.width, lettersSpace.width + grid.metrics.keyPitch, accuracy: 0.01, "the comma's width goes to space")
        }
    }

    /// Function keys don't own the gap under the letters, in any user bottom row: a tap in the gap above return,
    /// ".", ",", globe or emoji types the letter above (or a space, if the word is done); the keycap itself still
    /// types the key.
    func testGapAboveFunctionKeysGoesToTheLetterAbove() throws {
        var rng = SeededGenerator(seed: 7)
        var layouts: [BottomRowLayout?] = [nil]
        for _ in 0..<20 { layouts.append(randomLayout(&rng)) }
        var checked = 0
        for layout in layouts {
            let grid = makeGrid(width: 452, layout: layout, needsGlobe: true)
            grid.letterPriorProvider = { _ in [:] }
            grid.wordEndProbabilityProvider = { _ in 0.05 }
            grid.activeWordPrefix = "th"
            let frames = grid.renderedKeyFrames
            for key in frames where Self.isBottomRowKind(key.kind) && !{ if case .space = key.kind { return true }; return false }() {
                for letter in frames where letter.kind.letter != nil {
                    let f = letter.visualFrame
                    guard f.maxY < key.visualFrame.minY, key.visualFrame.minY - f.maxY < 20,
                          f.midX > key.visualFrame.minX + 2, f.midX < key.visualFrame.maxX - 2 else { continue }
                    let gap = CGPoint(x: f.midX, y: key.visualFrame.minY - 1)
                    XCTAssertEqual(grid.resolvedKeyKind(at: gap), letter.kind, "gap above \(key.kind) under \(letter.kind)")
                    XCTAssertEqual(grid.resolvedKeyKind(at: CGPoint(x: f.midX, y: key.visualFrame.midY)), key.kind)
                    checked += 1
                }
            }
        }
        XCTAssertGreaterThan(checked, 20)
    }

    /// A bottom-row letter's lower part competes with the space bar below it once the word is likely done, from the
    /// laid-out frames (so a user row with a wide or narrow space bar works); its centre never does, and the tap
    /// reports a " " likelihood that the decoder prices as a space.
    func testLowerPartOfALetterAboveTheSpaceBarCompetesWithSpace() throws {
        let layout = BottomRowLayout(keys: [Slot(kind: .pageToggle, units: 1), Slot(kind: .globe, units: 1),
                                            Slot(kind: .space, units: 6), Slot(kind: .returnKey, units: 2)])
        for row in [nil, layout] {
            let grid = makeGrid(width: 452, layout: row, needsGlobe: true)
            let frames = grid.renderedKeyFrames
            let space = try XCTUnwrap(frames.first { if case .space = $0.kind { return true }; return false }?.visualFrame)
            let v = try XCTUnwrap(frames.first { $0.kind.letter == "v" }?.visualFrame)
            XCTAssertTrue(space.minX < v.midX && v.midX < space.maxX)
            grid.letterPriorProvider = { _ in ["e": 0.5, "s": 0.5] }
            grid.activeWordPrefix = "photos"
            let low = CGPoint(x: v.midX, y: v.maxY - 1)
            grid.wordEndProbabilityProvider = { _ in 0.9 }
            XCTAssertEqual(grid.resolvedKeyKind(at: low), .space(isRightHalf: false), "a done word + low v -> space")
            XCTAssertEqual(grid.resolvedKeyKind(at: CGPoint(x: v.midX, y: v.midY)), .character(raw: "v", isTopRowLetter: false))
            grid.wordEndProbabilityProvider = { _ in 0.1 }
            XCTAssertEqual(grid.resolvedKeyKind(at: low), .character(raw: "v", isTopRowLetter: false), "a word that goes on")

            let near = grid.letterLogLikelihoods(at: low)
            let centre = grid.letterLogLikelihoods(at: CGPoint(x: v.midX, y: v.midY))
            let top = try XCTUnwrap(frames.first { $0.kind.letter == "t" }?.visualFrame)
            XCTAssertNotNil(near[" "])
            XCTAssertGreaterThan(near[" "]!, centre[" "] ?? -.infinity)
            XCTAssertNil(grid.letterLogLikelihoods(at: CGPoint(x: top.midX, y: top.midY))[" "], "no space near the top row")
        }
    }

    /// A comma or period key under the letters: its top edge mid-word types the letter above, its centre the
    /// punctuation (the same edge handling Apple's "." gets).
    func testCommaAndPeriodTopEdgesMidWordTypeTheLetterAbove() throws {
        // 123 1 · globe 1 · space 4.5 (2–6.5) · "," 1 (6.5–7.5, under n) · "." 1 (7.5–8.5, under m) · return 1.5
        let layout = BottomRowLayout(keys: [Slot(kind: .pageToggle, units: 1), Slot(kind: .globe, units: 1),
                                            Slot(kind: .space, units: 4.5), Slot(kind: .comma, units: 1),
                                            Slot(kind: .period, units: 1), Slot(kind: .returnKey, units: 1.5)])
        let grid = makeGrid(width: 452, layout: layout, needsGlobe: true)
        grid.touchModel = TouchModelStore(defaults: nil)
        for (raw, letter) in [(",", "n"), (".", "m")] {
            let kind = NativeKeyKind.character(raw: raw, isTopRowLetter: false)
            let key = try XCTUnwrap(grid.renderedKeyFrames.first { $0.kind == kind }?.visualFrame)
            let above = try XCTUnwrap(grid.renderedKeyFrames.first { $0.kind.letter == Character(letter) }?.visualFrame)
            XCTAssertEqual(key.midX, above.midX, accuracy: 0.5, "\(raw) sits under \(letter)")
            grid.letterPriorProvider = { _ in [Character(letter): 0.9] }
            grid.wordEndProbabilityProvider = { _ in 0.05 }
            grid.activeWordPrefix = "di"
            XCTAssertEqual(grid.resolvedKeyKind(at: CGPoint(x: key.midX, y: key.minY + 2)),
                           .character(raw: letter, isTopRowLetter: false), "top edge of \(raw) mid-word")
            XCTAssertEqual(grid.resolvedKeyKind(at: CGPoint(x: key.midX, y: key.midY)), kind, "centre of \(raw)")
            grid.activeWordPrefix = ""
            XCTAssertEqual(grid.resolvedKeyKind(at: CGPoint(x: key.midX, y: key.midY)), kind)
        }
    }

    // MARK: - Key height

    func testHeightPresetSetsTotalHeightPlatterProbeAndBottomHitFrames() throws {
        for width in [CGFloat(402), 452, 800] {
            let native = KeyboardLayoutMetrics.resolve(width: width, showNumberRow: false, splitEnabled: true)
            for preset in KeyHeightPreset.allCases {
                let offset = CGFloat(preset.keyHeightOffset)
                let m = KeyboardLayoutMetrics.resolve(width: width, showNumberRow: false, splitEnabled: true, keyHeightOffset: offset)
                XCTAssertEqual(m.keyHeight, native.keyHeight + offset, accuracy: 0.001)
                XCTAssertEqual(m.totalHeight, native.totalHeight + 4 * offset, accuracy: 0.001, "\(width) \(preset)")
                XCTAssertEqual(m.suggestionBarHeight, native.suggestionBarHeight, "the bar stays native")
                let withRow = KeyboardLayoutMetrics.resolve(width: width, showNumberRow: true, splitEnabled: true, keyHeightOffset: offset)
                XCTAssertEqual(withRow.totalHeight - m.totalHeight, m.numberRowKeyHeight + m.rowGap, accuracy: 0.001)

                // A re-presentation at our own (taller or shorter) height is recognised: nominal stays nominal, a
                // compensated height stays compensated.
                for presentation in [KeyboardLayoutMetrics.HostPresentation.fresh, .cachedHeight] {
                    let height = KeyboardLayoutMetrics.resolve(width: width, showNumberRow: false, splitEnabled: true,
                                                               hostPresentation: presentation, keyHeightOffset: offset).totalHeight
                    // Regular iPhones lay out the same under every presentation (never compensated).
                    let expected: KeyboardLayoutMetrics.HostPresentation = width < KeyboardLayoutMetrics.foldClosedMinWidth ? .fresh : presentation
                    XCTAssertEqual(KeyboardLayoutMetrics.classifyPresentation(
                        viewSize: CGSize(width: width, height: height), showNumberRow: false, splitEnabled: true,
                        keyHeightOffset: offset, firstInProcess: false), expected, "\(width) \(preset)")
                }
                if preset != .medium {
                    // Without the offset, the probe would misread it as a resize (the Duo strip fix misfiring).
                    XCTAssertEqual(KeyboardLayoutMetrics.classifyPresentation(
                        viewSize: CGSize(width: width, height: m.totalHeight), showNumberRow: false, splitEnabled: true,
                        keyHeightOffset: 0, firstInProcess: false), .resized)
                }

                // The grid draws the taller keys and the bottom row still reaches the view bottom.
                var layout = BottomRowLayout.defaults(hasGlobe: true)
                layout.heightPreset = preset
                let grid = makeGrid(width: width, layout: layout, needsGlobe: true, height: m.gridHeight)
                XCTAssertEqual(grid.metrics.keyHeight, m.keyHeight, accuracy: 0.001)
                XCTAssertEqual(grid.preferredGridHeight, m.gridHeight, accuracy: 0.001)
                let ret = try XCTUnwrap(grid.renderedHitFrames.first { $0.kind == .returnKey }?.hitFrame)
                XCTAssertGreaterThanOrEqual(ret.maxY, m.gridHeight - 0.01)
                let q = try XCTUnwrap(grid.renderedKeyFrames.first { $0.kind.letter == "q" }?.visualFrame)
                XCTAssertEqual(q.height, m.keyHeight, accuracy: 0.001, "letter rows grow too")
                XCTAssertEqual(q.minY, m.gridTopInset, accuracy: 0.01)
            }
        }
    }

    func testViewModelReadsTheLayoutOnceAndReloadsOnNotice() {
        var layout = BottomRowLayout.defaults(hasGlobe: true)
        layout.heightPreset = .extraLarge
        AppGroupConfig.bottomRowLayout = layout
        let vm = KeyboardViewModel()
        vm.updateLayoutWidth(452)
        vm.refreshState(hasFullAccess: false, needsInputModeSwitchKey: true, traits: FieldTraits())
        XCTAssertEqual(vm.bottomRowLayout, layout)
        XCTAssertEqual(vm.keyHeightOffset, 10)
        XCTAssertEqual(vm.preferredKeyboardHeight,
                       KeyboardLayoutMetrics.resolve(width: 452, showNumberRow: false, splitEnabled: true, keyHeightOffset: 10).totalHeight,
                       accuracy: 0.01)

        var heights: [CGFloat] = []
        var syncs = 0
        vm.onHeightChange = { heights.append($0) }
        vm.onGridStateChanged = { syncs += 1 }
        XCTAssertFalse(vm.reloadBottomRowLayout(), "nothing changed")
        XCTAssertEqual(syncs, 0)
        AppGroupConfig.bottomRowLayout = nil
        XCTAssertTrue(vm.reloadBottomRowLayout())
        XCTAssertNil(vm.bottomRowLayout)
        XCTAssertEqual(heights.last ?? 0,
                       KeyboardLayoutMetrics.resolve(width: 452, showNumberRow: false, splitEnabled: true).totalHeight, accuracy: 0.01)
        XCTAssertGreaterThan(syncs, 0)
    }

    // MARK: - Editor gestures (drop slot, resize edge)

    /// The row as the app's preview lays it out (standard layout, since sizes are edited there) at the keyboard
    /// widths of the closed Duo, the unfolded Duo with Split Keyboard off, and iPhone 17 Pro.
    private func previewFrames(_ layout: BottomRowLayout, width: CGFloat) -> (frames: [BottomRowFrame], pitch: CGFloat) {
        let m = KeyboardLayoutMetrics.resolve(width: width, showNumberRow: false, splitEnabled: false)
        return (BottomRowSolver.standard(layout, metrics: m, width: width, y: 0, bottomHit: m.keyHeight), m.keyPitch)
    }

    private static let gestureWidths: [(String, CGFloat)] = [("closed Duo", 452), ("unfolded Duo", 800), ("iPhone 17 Pro", 402)]

    func testDropLandsInTheSlotUnderTheLiftPoint() {
        let base = BottomRowLayout.defaults(hasGlobe: true) // 123 · globe · emoji · space · . · return
        for (name, width) in Self.gestureWidths {
            let frames = previewFrames(base, width: width).frames
            for scale in [CGFloat(1), 0.85, 0.5] {
                // The finger, in on-screen points of the scaled preview.
                func lift(_ keyboardX: CGFloat) -> CGFloat { BottomRowSolver.keyboardX(previewX: keyboardX * scale, scale: scale) }
                func drop(_ kind: BottomRowKey, at keyboardX: CGFloat) -> [BottomRowKey] {
                    BottomRowSolver.reordered(base, moving: kind, dropX: lift(keyboardX), frames: frames).kinds
                }
                let label = "\(name) scale \(scale)"
                for (j, target) in frames.enumerated() where target.key != .pageToggle {
                    // Past a key's centre: 123 goes after it. Short of it: before it.
                    XCTAssertEqual(drop(.pageToggle, at: target.visualFrame.midX + 2).firstIndex(of: .pageToggle), j, "\(label) over \(target.key)")
                    XCTAssertEqual(drop(.pageToggle, at: target.visualFrame.midX - 2).firstIndex(of: .pageToggle), j - 1, "\(label) before \(target.key)")
                }
                // Over the gap between two keys: between them.
                for (j, pair) in zip(frames, frames.dropFirst()).enumerated() where j > 0 {
                    let gap = (pair.0.visualFrame.maxX + pair.1.visualFrame.minX) / 2
                    XCTAssertEqual(drop(.pageToggle, at: gap).firstIndex(of: .pageToggle), j, "\(label) gap after \(pair.0.key)")
                }
                // Past either end.
                XCTAssertEqual(drop(.pageToggle, at: width + 60).last, .pageToggle, label)
                XCTAssertEqual(drop(.returnKey, at: -60).first, .returnKey, label)
                XCTAssertEqual(drop(.pageToggle, at: -60), base.kinds, "\(label): dropped where it was")
                // A key from the middle, both ways.
                let globeFrame = frames[1].visualFrame, returnFrame = frames[5].visualFrame
                XCTAssertEqual(drop(.space, at: globeFrame.minX + 1), [.pageToggle, .space, .globe, .emoji, .period, .returnKey], label)
                XCTAssertEqual(drop(.space, at: returnFrame.maxX - 1), [.pageToggle, .globe, .emoji, .period, .returnKey, .space], label)
                // Every drop keeps the widths with their keys and the row balanced.
                let moved = BottomRowSolver.reordered(base, moving: .space, dropX: lift(globeFrame.minX + 1), frames: frames)
                XCTAssertEqual(moved.units(of: .space), base.units(of: .space))
                XCTAssertTrue(moved.isBalanced)
            }
        }
        // The split preview draws the space bar twice; it still counts as one key.
        let m = KeyboardLayoutMetrics.resolve(width: 800, showNumberRow: false, splitEnabled: true)
        let split = BottomRowSolver.split(base, metrics: m, width: 800, y: 0, bottomHit: m.keyHeight)
        XCTAssertEqual(split.filter { $0.key == .space }.count, 2)
        XCTAssertEqual(BottomRowSolver.dropIndex(moving: .pageToggle, atX: 900, frames: split), base.keys.count - 1)
    }

    func testEdgeResizeSnapsToHalfUnits() {
        let base = BottomRowLayout.defaults(hasGlobe: true) // … "." 1 · return 2.5
        let edge = base.kinds.firstIndex(of: .period)!
        for (name, width) in Self.gestureWidths {
            let pitch = previewFrames(base, width: width).pitch
            for scale in [CGFloat(1), 0.85, 0.5] {
                func drag(_ units: CGFloat) -> BottomRowLayout {
                    BottomRowSolver.resized(base, edgeAfter: edge, previewDistance: units * pitch * scale, scale: scale, pitch: pitch)
                }
                let label = "\(name) scale \(scale)"
                // Rounded to the nearest half unit; under a quarter does nothing.
                for (units, expected) in [(0.2, 1.0), (0.3, 1.5), (0.74, 1.5), (0.76, 2.0), (-0.2, 1.0)] as [(CGFloat, Double)] {
                    let result = drag(units)
                    XCTAssertEqual(result.units(of: .period), expected, "\(label) drag \(units)")
                    XCTAssertEqual(result.units(of: .returnKey), 3.5 - expected, "\(label) drag \(units)")
                    XCTAssertTrue(result.isBalanced, label)
                }
                for slot in drag(0.6).keys {
                    XCTAssertEqual(slot.units.truncatingRemainder(dividingBy: 0.5), 0, "\(label) \(slot.kind)")
                }
                // Never past a minimum: "." stays ≥ 1, return ≥ 1.5.
                XCTAssertEqual(drag(-3).units(of: .period), 1, label)
                XCTAssertEqual(drag(5).units(of: .returnKey), 1.5, label)
            }
        }
    }

    // MARK: - Helpers

    private static func isBottomRowKind(_ kind: NativeKeyKind) -> Bool {
        switch kind {
        case .pageToggle, .globe, .emoji, .space, .returnKey: return true
        case .character(let raw, _): return raw == "." || raw == ","
        default: return false
        }
    }

    private func makeGrid(width: CGFloat, layout: BottomRowLayout?, needsGlobe: Bool, showGlobe: Bool = true,
                          showEmoji: Bool = false, page: KeyboardPage = .letters, split: Bool = true,
                          height: CGFloat? = nil) -> NativeKeyboardGridView {
        let offset = CGFloat(layout?.heightPreset.keyHeightOffset ?? 0)
        let m = KeyboardLayoutMetrics.resolve(width: width, showNumberRow: false, splitEnabled: split, keyHeightOffset: offset)
        let grid = NativeKeyboardGridView(frame: CGRect(x: 0, y: 0, width: width, height: height ?? m.gridHeight))
        grid.touchModel = TouchModelStore(defaults: nil) // no learned offsets from other tests
        grid.showNumberRow = false
        grid.splitKeyboardEnabled = split
        grid.showGlobeKey = showGlobe
        grid.showEmojiKey = showEmoji
        grid.needsInputModeSwitchKey = needsGlobe
        grid.bottomRowLayout = layout
        grid.page = page
        grid.layoutIfNeeded()
        return grid
    }

    private func randomLayout(_ rng: inout SeededGenerator) -> BottomRowLayout {
        var kinds: [BottomRowKey] = [.pageToggle, .space, .returnKey]
        for optional in [BottomRowKey.globe, .emoji, .comma, .period] where Bool.random(using: &rng) {
            kinds.append(optional)
        }
        kinds.shuffle(using: &rng)
        let slots = kinds.map { Slot(kind: $0, units: Double(Int.random(in: 2...8, using: &rng)) * 0.5) }
        return BottomRowLayout(keys: slots).validated(needsGlobe: false)
    }

    private func assertEqual(_ a: CGRect, _ b: CGRect, _ message: String, file: StaticString = #filePath, line: UInt = #line) {
        let tolerance: CGFloat = 0.000_1
        XCTAssertTrue(abs(a.minX - b.minX) < tolerance && abs(a.minY - b.minY) < tolerance &&
                      abs(a.width - b.width) < tolerance && abs(a.height - b.height) < tolerance,
                      "\(message): \(a) != \(b)", file: file, line: line)
    }
}

/// Deterministic random numbers for reproducible layout fuzzing (SplitMix64).
struct SeededGenerator: RandomNumberGenerator {
    private var state: UInt64
    init(seed: UInt64) { state = seed }
    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }
}
