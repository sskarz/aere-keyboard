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

    /// The layout's own geometry with the native key height and no number row.
    var metrics: KeyboardLayoutMetrics {
        KeyboardLayoutMetrics.resolve(width: width, showNumberRow: false, splitEnabled: isSplit,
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
        grid.frame.size = gridSize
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
