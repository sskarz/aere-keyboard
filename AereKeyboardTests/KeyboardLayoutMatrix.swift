import UIKit
import XCTest

/// Every keyboard layout the app draws: an iPhone upright and held sideways, and the iPhone Duo open and closed, each
/// in both orientations.
///
/// Touch handling, typing and swipe tests run over all of these: until December 2026 the offline benchmarks laid the
/// keys out at 452pt (the closed Duo) only, so nothing noticed when the unfolded keyboard behaved differently.
///
///     for layout in KeyboardTestLayout.all {
///         let grid = layout.makeGrid()
///         ...
///         XCTAssertEqual(typed, "m", layout.name)
///     }
struct KeyboardTestLayout: CustomStringConvertible {
    /// Short, stable and free of spaces: used in assertion messages and in benchmark output rows.
    let name: String
    /// Width of the keyboard extension's view, in points.
    let width: CGFloat
    /// The Split Keyboard setting. Only the unfolded widths read it.
    let isSplit: Bool
    let widthClass: KeyboardWidthClass
    /// The bottom row and key height made in the app's editor; nil is the built-in row with a globe and emoji.
    var bottomRow: BottomRowLayout?
    /// Whether iOS leaves the globe to the keyboard. Only an edited row reads it here.
    var needsGlobe = true
    var showsNumberRow = false

    /// This layout with `row` as its bottom row, keys of `height`, and the number row or not.
    func with(_ row: BottomRowCase, height: KeyHeightPreset = .medium, numberRow: Bool = false) -> KeyboardTestLayout {
        let extras = (height == .medium ? "" : "-\(height.rawValue)") + (numberRow ? "-numbers" : "")
        var copy = KeyboardTestLayout(name: "\(name)+\(row.name)\(extras)", width: width, isSplit: isSplit, widthClass: widthClass)
        copy.bottomRow = row.layout
        copy.bottomRow?.heightPreset = height
        copy.needsGlobe = row.needsGlobe
        copy.showsNumberRow = numberRow
        return copy
    }

    /// A regular iPhone held sideways: as wide as an unfolded Duo, so the keyboard is told which of the two it is.
    var isPhoneLandscape: Bool { widthClass == .phoneLandscape }

    var description: String { name }

    static let phone = KeyboardTestLayout(name: "iphone-402", width: 402, isSplit: false, widthClass: .compactPhone)
    static let phoneLarge = KeyboardTestLayout(name: "iphone-440", width: 440, isSplit: false, widthClass: .largePhone)
    static let phoneLandscape = KeyboardTestLayout(name: "iphone-landscape", width: 724, isSplit: false,
                                                   widthClass: .phoneLandscape)
    static let duoClosed = KeyboardTestLayout(name: "duo-closed", width: 452, isSplit: false, widthClass: .foldClosed)
    static let duoClosedLandscape = KeyboardTestLayout(name: "duo-closed-landscape", width: 528, isSplit: false,
                                                       widthClass: .foldClosedLandscape)
    static let duoOpenLandscapeSplit = KeyboardTestLayout(name: "duo-open-landscape-split", width: 801, isSplit: true,
                                                          widthClass: .wideSplit)
    static let duoOpenLandscapeFull = KeyboardTestLayout(name: "duo-open-landscape-full", width: 801, isSplit: false,
                                                         widthClass: .wideMerged)
    static let duoOpenPortraitSplit = KeyboardTestLayout(name: "duo-open-portrait-split", width: 655, isSplit: true,
                                                         widthClass: .wideSplit)
    static let duoOpenPortraitFull = KeyboardTestLayout(name: "duo-open-portrait-full", width: 655, isSplit: false,
                                                        widthClass: .wideMerged)

    static let duoUnfolded = [duoOpenLandscapeSplit, duoOpenLandscapeFull, duoOpenPortraitSplit, duoOpenPortraitFull]
    static let all = [phone, phoneLarge, phoneLandscape, duoClosed, duoClosedLandscape] + duoUnfolded

    /// The layout's own geometry.
    var metrics: KeyboardLayoutMetrics {
        KeyboardLayoutMetrics.resolve(width: width, showNumberRow: showsNumberRow, splitEnabled: isSplit,
                                      keyHeightOffset: CGFloat(bottomRow?.heightPreset.keyHeightOffset ?? 0),
                                      phoneLandscape: isPhoneLandscape)
    }

    /// The key grid's size at the height the keyboard asks the system for.
    var gridSize: CGSize { CGSize(width: width, height: metrics.gridHeight) }

    /// A laid-out letters page with nothing learned from earlier tests. `configure` runs before the first layout.
    @MainActor
    func makeGrid(configure: (NativeKeyboardGridView) -> Void = { _ in }) -> NativeKeyboardGridView {
        let grid = NativeKeyboardGridView(frame: CGRect(origin: .zero, size: gridSize))
        grid.touchModel = TouchModelStore(defaults: nil)
        apply(to: grid)
        configure(grid)
        grid.layoutIfNeeded()
        return grid
    }

    /// Gives an existing grid this layout, as a fold, an unfold or a rotation does. The caller lays it out.
    @MainActor
    func apply(to grid: NativeKeyboardGridView) {
        grid.phoneLandscapeOverride = isPhoneLandscape
        grid.splitKeyboardEnabled = isSplit
        grid.showNumberRow = showsNumberRow
        grid.bottomRowLayout = bottomRow
        if bottomRow != nil { grid.needsInputModeSwitchKey = needsGlobe }
        grid.frame.size = gridSize
    }
}

/// Bottom rows people can make in the app's editor (Layout › Bottom Row): keys added, taken out, moved, and the space bar
/// as narrow as it goes. Typing has to hold up on all of them, not only on the built-in one.
struct BottomRowCase {
    let name: String
    let layout: BottomRowLayout
    let needsGlobe: Bool

    /// `keys` in order, each as wide as the editor makes it unless `units` says otherwise; space takes the rest.
    init(_ name: String, _ keys: [BottomRowKey], units: [BottomRowKey: Double] = [:]) {
        self.name = name
        needsGlobe = keys.contains(.globe)
        layout = BottomRowLayout(keys: keys.map { .init(kind: $0, units: units[$0] ?? ($0 == .returnKey ? 2.5 : $0.minimumUnits)) })
            .validated(needsGlobe: needsGlobe)
    }

    /// The rows people are likely to have.
    static let common = [
        BottomRowCase("emoji", [.pageToggle, .emoji, .space, .returnKey]),
        BottomRowCase("bare", [.pageToggle, .space, .returnKey]),
        BottomRowCase("globe", [.pageToggle, .globe, .space, .returnKey]),
        BottomRowCase("emoji-period", [.pageToggle, .emoji, .space, .period, .returnKey]),
        BottomRowCase("comma-period", [.pageToggle, .comma, .space, .period, .returnKey]),
        BottomRowCase("emoji-comma-period", [.pageToggle, .emoji, .comma, .space, .period, .returnKey]),
        BottomRowCase("emoji-right", [.pageToggle, .space, .emoji, .returnKey]),
    ]

    /// The hardest ones: every key, everything on one side, return or 123 on the wrong one.
    static let crowded = [
        BottomRowCase("all", [.pageToggle, .globe, .emoji, .comma, .space, .period, .returnKey]),
        BottomRowCase("all-left", [.pageToggle, .globe, .emoji, .comma, .period, .space, .returnKey]),
        BottomRowCase("all-right", [.pageToggle, .space, .comma, .period, .emoji, .globe, .returnKey]),
        BottomRowCase("space-first", [.space, .pageToggle, .globe, .emoji, .comma, .period, .returnKey]),
        BottomRowCase("space-last", [.pageToggle, .globe, .emoji, .comma, .period, .returnKey, .space]),
        BottomRowCase("return-left", [.pageToggle, .emoji, .returnKey, .space]),
        BottomRowCase("return-by-space", [.pageToggle, .globe, .emoji, .returnKey, .space, .comma, .period]),
        BottomRowCase("page-right", [.returnKey, .space, .pageToggle]),
    ]

    static let all = common + crowded
}

extension XCTestCase {
    /// The Split Keyboard setting, both orientations, for the keyboards made from here on; what was stored comes back after
    /// the test. A test about the split keyboard asks for it: the app opens the full one.
    func useSplitKeyboard(_ split: Bool) {
        let keys = ["keyboard.splitKeyboardLandscape", "keyboard.splitKeyboardPortrait"]
        let stored = keys.map { AppGroupConfig.defaults.object(forKey: $0) }
        for orientation in WideKeyboardOrientation.allCases { AppGroupConfig.setSplitKeyboard(split, for: orientation) }
        addTeardownBlock {
            for (key, value) in zip(keys, stored) {
                if let value {
                    AppGroupConfig.defaults.set(value, forKey: key)
                } else {
                    AppGroupConfig.defaults.removeObject(forKey: key)
                }
            }
        }
    }
}

@MainActor
final class KeyboardLayoutMatrixTests: XCTestCase {
    /// Each entry really is the layout its name says, so a test over the matrix covers what it claims to.
    func testEachEntryLaysOutItsOwnWidthClass() {
        for layout in KeyboardTestLayout.all {
            let grid = layout.makeGrid()
            XCTAssertEqual(grid.metrics.widthClass, layout.widthClass, layout.name)
            XCTAssertEqual(grid.metrics, layout.metrics, layout.name)
            XCTAssertEqual(grid.bounds.height, grid.preferredGridHeight, accuracy: 0.01, layout.name)
            XCTAssertEqual(grid.letterKeyCenters.count, 26, layout.name)
        }
    }

    func testNamesAreUnique() {
        XCTAssertEqual(Set(KeyboardTestLayout.all.map(\.name)).count, KeyboardTestLayout.all.count)
    }

    /// Apple's split keyboard in landscape with the emoji keyboard added (iOS 27.3 simulator, 2026-12-23), in the view's
    /// own points: 123, globe and emoji 41.7 wide, the space halves ending under t and starting under y.
    func testSplitBottomRowMatchesApples() {
        let grid = KeyboardTestLayout.duoOpenLandscapeSplit.makeGrid {
            $0.showGlobeKey = true
            $0.showEmojiKey = true
            $0.needsInputModeSwitchKey = true
        }
        func frame(_ kind: NativeKeyKind) -> CGRect { grid.renderedKeyFrames.first { $0.kind == kind }?.visualFrame ?? .zero }
        func letter(_ raw: String) -> CGRect { grid.renderedKeyFrames.first { $0.kind.letter == Character(raw) }?.visualFrame ?? .zero }
        XCTAssertEqual(frame(.pageToggle).width, 41.67, accuracy: 0.5)
        XCTAssertEqual(frame(.globe).minX, 61.5, accuracy: 0.7)
        XCTAssertEqual(frame(.emoji).minX, 113.3, accuracy: 0.7)
        XCTAssertEqual(frame(.space(isRightHalf: false)).minX, 165, accuracy: 0.7)
        XCTAssertEqual(frame(.space(isRightHalf: false)).maxX, letter("t").maxX, accuracy: 0.5)
        XCTAssertEqual(frame(.space(isRightHalf: true)).minX, letter("y").minX, accuracy: 0.5)
        // Under the inner ends of g and v a tap is still a space.
        for x in [letter("v").maxX - 2, letter("t").maxX + 12] {
            XCTAssertEqual(grid.resolvedKeyKind(at: CGPoint(x: x, y: frame(.pageToggle).midY)), .space(isRightHalf: false))
        }
    }

    /// Where one key's touches end and the next one's begin: unfolded just above the lower key and just left of the
    /// right one, as on Apple's keyboard; closed and on iPhones in the middle of the gap.
    func testKeysMeetWhereApplesDo() throws {
        for layout in KeyboardTestLayout.all {
            let grid = layout.makeGrid()
            for (upper, lower) in [("t", "g"), ("g", "v")] {
                let above = try XCTUnwrap(grid.renderedKeyFrames.first { $0.kind.letter == Character(upper) }?.visualFrame)
                let below = try XCTUnwrap(grid.renderedKeyFrames.first { $0.kind.letter == Character(lower) }?.visualFrame)
                let x = max(above.minX, below.minX) + 4
                let border = grid.metrics.isWide ? below.minY - 1 : (above.maxY + below.minY) / 2
                XCTAssertEqual(grid.resolvedKeyKind(at: CGPoint(x: x, y: border - 1))?.letter, Character(upper), "\(layout) \(upper) \(lower)")
                XCTAssertEqual(grid.resolvedKeyKind(at: CGPoint(x: x, y: border + 1))?.letter, Character(lower), "\(layout) \(upper) \(lower)")
            }
            let d = try XCTUnwrap(grid.renderedKeyFrames.first { $0.kind.letter == "d" }?.visualFrame)
            let f = try XCTUnwrap(grid.renderedKeyFrames.first { $0.kind.letter == "f" }?.visualFrame)
            let border = grid.metrics.isWide ? f.minX - 1.65 : (d.maxX + f.minX) / 2
            XCTAssertEqual(grid.resolvedKeyKind(at: CGPoint(x: border - 1, y: d.midY))?.letter, "d", "\(layout)")
            XCTAssertEqual(grid.resolvedKeyKind(at: CGPoint(x: border + 1, y: d.midY))?.letter, "f", "\(layout)")
        }
    }

    /// Unfolded a pressed letter shows as a tile above its key; elsewhere as the iPhone's callout that includes the key.
    func testPressedLetterIsATileOnlyWhenUnfolded() throws {
        for layout in KeyboardTestLayout.all {
            let grid = layout.makeGrid()
            let popup = try XCTUnwrap(grid.subviews.compactMap { $0 as? KeyPopupView }.first)
            let m = try XCTUnwrap(grid.renderedKeyFrames.first { $0.kind.letter == "m" }?.visualFrame)
            popup.showSingle(text: "m", above: m, containerWidth: grid.bounds.width, minY: -60, fontSize: 32, keyRadius: 8,
                             isDarkMode: false)
            let shape = try XCTUnwrap(popup.layer.sublayers?.compactMap { $0 as? CAShapeLayer }.first?.path)
            let bottom = popup.frame.minY + shape.boundingBoxOfPath.maxY
            XCTAssertEqual(bottom, grid.metrics.isWide ? m.minY - 3 : m.maxY, accuracy: 0.5, layout.name)
        }
    }

    /// The keyboard's top edge leaves less room over the top row: the tile's letter fits the tile it gets, in every row.
    func testAPressedLetterFitsItsTile() throws {
        for layout in KeyboardTestLayout.duoUnfolded {
            let grid = layout.makeGrid()
            let popup = try XCTUnwrap(grid.subviews.compactMap { $0 as? KeyPopupView }.first)
            var sizes: [Character: CGFloat] = [:]
            for letter: Character in ["q", "t", "p", "a", "g", "l", "z", "m"] {
                let key = try XCTUnwrap(grid.renderedKeyFrames.first { $0.kind.letter == letter }?.visualFrame)
                popup.showSingle(text: String(letter).uppercased(), above: key, containerWidth: grid.bounds.width,
                                 minY: grid.popupMinY, fontSize: (grid.metrics.letterFontSize * 1.7).rounded(),
                                 keyRadius: grid.metrics.keyCornerRadius, isDarkMode: false)
                let label = try XCTUnwrap(popup.subviews.compactMap { $0 as? UILabel }.first { !$0.isHidden })
                let shape = try XCTUnwrap(popup.layer.sublayers?.compactMap { $0 as? CAShapeLayer }.first?.path)
                let context = "\(layout) \(letter)"
                XCTAssertLessThanOrEqual(label.font.lineHeight, label.frame.height, context)
                XCTAssertGreaterThanOrEqual(popup.frame.minY + shape.boundingBoxOfPath.minY, grid.popupMinY - 0.5, context)
                XCTAssertGreaterThanOrEqual(label.font.pointSize, grid.metrics.letterFontSize, "\(context): no smaller than on the key")
                sizes[letter] = label.font.pointSize
            }
            XCTAssertEqual(sizes["a"], sizes["m"], "\(layout): below the top row every tile has the full size")
        }
    }

    /// One grid taken through every layout in turn ends each time with the keys a new grid would have.
    func testAGridMovedBetweenLayoutsMatchesANewOne() {
        let grid = KeyboardTestLayout.duoClosed.makeGrid()
        for layout in KeyboardTestLayout.all + KeyboardTestLayout.all.reversed() {
            layout.apply(to: grid)
            grid.layoutIfNeeded()
            let fresh = layout.makeGrid()
            XCTAssertEqual(grid.renderedKeyFrames.map(\.kind), fresh.renderedKeyFrames.map(\.kind), layout.name)
            XCTAssertEqual(grid.renderedKeyFrames.map(\.visualFrame), fresh.renderedKeyFrames.map(\.visualFrame), layout.name)
        }
    }
}
