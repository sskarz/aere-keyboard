import UIKit
import XCTest

/// Aere's key grid against Apple's own keyboard, measured on the iOS 27.3 simulators
/// (docs/research/apple-keyboard-geometry.md). All values are in the keyboard view's own points.
@MainActor
final class AppleKeyboardGeometryTests: XCTestCase {
    typealias Metrics = KeyboardLayoutMetrics

    private func grid(width: CGFloat, height: CGFloat, split: Bool = false, phoneLandscape: Bool? = nil,
                      globe: Bool = true, emoji: Bool = true) -> NativeKeyboardGridView {
        let grid = NativeKeyboardGridView(frame: CGRect(x: 0, y: 0, width: width, height: height))
        grid.phoneLandscapeOverride = phoneLandscape
        grid.splitKeyboardEnabled = split
        grid.showGlobeKey = globe
        grid.showEmojiKey = emoji
        grid.needsInputModeSwitchKey = globe
        grid.page = .letters
        grid.layoutIfNeeded()
        return grid
    }

    private func face(_ grid: NativeKeyboardGridView, _ kind: NativeKeyKind, file: StaticString = #filePath,
                      line: UInt = #line) -> CGRect {
        guard let frame = grid.renderedKeyFrames.first(where: { $0.kind == kind })?.visualFrame else {
            XCTFail("no \(kind) key", file: file, line: line)
            return .zero
        }
        return frame
    }

    private func letter(_ raw: String) -> NativeKeyKind { .character(raw: raw, isTopRowLetter: "qwertyuiop".contains(raw)) }

    private func assertRect(_ rect: CGRect, x: CGFloat, y: CGFloat? = nil, width: CGFloat, height: CGFloat? = nil,
                            _ message: String, file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertEqual(rect.minX, x, accuracy: 0.5, "\(message) x", file: file, line: line)
        XCTAssertEqual(rect.width, width, accuracy: 0.5, "\(message) width", file: file, line: line)
        if let y { XCTAssertEqual(rect.minY, y, accuracy: 0.5, "\(message) y", file: file, line: line) }
        if let height { XCTAssertEqual(rect.height, height, accuracy: 0.5, "\(message) height", file: file, line: line) }
    }

    // MARK: Which layout a width gets

    func testPhoneLandscapeIsOnlyARegularIPhoneInLandscape() {
        let phone = CGSize(width: 874, height: 402), proMax = CGSize(width: 956, height: 440)
        XCTAssertTrue(Metrics.isPhoneLandscape(keyboardWidth: 724, screenSize: phone, verticalSizeClass: .compact))
        XCTAssertTrue(Metrics.isPhoneLandscape(keyboardWidth: 722, screenSize: proMax, verticalSizeClass: .compact))
        XCTAssertFalse(Metrics.isPhoneLandscape(keyboardWidth: 724, screenSize: phone, verticalSizeClass: .regular),
                       "a portrait window keeps the unfolded layouts")
        XCTAssertFalse(Metrics.isPhoneLandscape(keyboardWidth: 724, screenSize: phone, verticalSizeClass: .unspecified),
                       "a window without a scene (unit tests) keeps the unfolded layouts")
        XCTAssertFalse(Metrics.isPhoneLandscape(keyboardWidth: 402, screenSize: CGSize(width: 402, height: 874),
                                                verticalSizeClass: .regular), "portrait iPhone")
        // iPhone Duo: never, whatever the size class says.
        XCTAssertFalse(Metrics.isPhoneLandscape(keyboardWidth: 801, screenSize: CGSize(width: 951, height: 669),
                                                verticalSizeClass: .compact))
        XCTAssertFalse(Metrics.isPhoneLandscape(keyboardWidth: 655, screenSize: CGSize(width: 669, height: 951),
                                                verticalSizeClass: .compact))
        XCTAssertFalse(Metrics.isPhoneLandscape(keyboardWidth: 801, screenSize: CGSize(width: 466, height: 678),
                                                verticalSizeClass: .compact), "unfolded while the window still reports the cover")
        XCTAssertFalse(Metrics.isPhoneLandscape(keyboardWidth: 724, screenSize: nil, verticalSizeClass: .compact))
    }

    func testPhoneLandscapeIsNeverSplit() {
        for split in [true, false] {
            let m = Metrics.resolve(width: 724, showNumberRow: false, splitEnabled: split, phoneLandscape: true)
            XCTAssertEqual(m.widthClass, .phoneLandscape)
            XCTAssertFalse(m.isSplit)
            XCTAssertFalse(m.isWide, "the phone's bar, flicks and one-handed rules")
        }
        XCTAssertEqual(Metrics.widthClass(for: 724, splitEnabled: true, phoneLandscape: true), .phoneLandscape)
        XCTAssertEqual(Metrics.widthClass(for: 402, splitEnabled: true, phoneLandscape: true), .compactPhone,
                       "narrow keyboards keep their class")
    }

    // MARK: Metrics per device and orientation

    /// iPhone 17 / 17 Pro landscape (724pt view) and 17 Pro Max landscape (722pt view).
    func testPhoneLandscapeMetrics() {
        for (width, keyWidth, shift) in [(CGFloat(724), CGFloat(66.2), CGFloat(88.0)), (722, 66.0, 87.67)] {
            let m = Metrics.resolve(width: width, showNumberRow: false, splitEnabled: true, phoneLandscape: true)
            XCTAssertEqual(m.sideMargin, 4, accuracy: 0.01)
            XCTAssertEqual(m.keyGap, 6, accuracy: 0.01)
            XCTAssertEqual(m.keyWidth, keyWidth, accuracy: 0.05, "\(width)")
            XCTAssertEqual(m.keyHeight, 32, accuracy: 0.01)
            XCTAssertEqual(m.rowPitch, 40, accuracy: 0.01)
            XCTAssertEqual(m.shiftWidth, shift, accuracy: 0.34)
            XCTAssertEqual(m.gridBottomInset, 2, accuracy: 0.01)
            XCTAssertEqual(m.platterTopPadding, 0)
            XCTAssertEqual(m.topToFirstRow, 50, accuracy: 0.01)
            XCTAssertEqual(m.totalHeight, 204, accuracy: 0.01, "50 + 4 rows (152) + 2")
        }
    }

    /// iPhone Duo unfolded, Split Keyboard off, portrait (655pt view inside the 669pt display).
    func testUnfoldedFullPortraitMetrics() {
        let m = Metrics.resolve(width: 655, showNumberRow: false, splitEnabled: false)
        XCTAssertEqual(m.widthClass, .wideMerged)
        XCTAssertEqual(m.sideMargin, 11, accuracy: 0.01, "Q at 18pt on screen")
        XCTAssertEqual(m.keyGap, 9, accuracy: 0.01)
        XCTAssertEqual(m.keyPitch, 64.2, accuracy: 0.01)
        XCTAssertEqual(m.keyWidth, 55.2, accuracy: 0.01)
        XCTAssertEqual(m.keyHeight, 45.67, accuracy: 0.01)
        XCTAssertEqual(m.rowPitch, 59.78, accuracy: 0.01)
        XCTAssertEqual(m.shiftWidth, 74.33, accuracy: 0.01)
        XCTAssertEqual(m.splitPageKeyWidth, 81, accuracy: 0.01)
        XCTAssertEqual(m.splitUtilityKeyWidth, 51, accuracy: 0.01)
        XCTAssertEqual(m.gridBottomInset, 3, accuracy: 0.01)
        XCTAssertEqual(m.topToFirstRow, 52, accuracy: 0.01)
        XCTAssertEqual(m.visibleKeyboardHeight, 280, accuracy: 0.1, "platter top 601 -> view bottom 881")
    }

    /// iPhone Duo unfolded, Split Keyboard off, landscape (801pt view inside the 951pt display).
    func testUnfoldedFullLandscapeMetrics() {
        let m = Metrics.resolve(width: 801, showNumberRow: false, splitEnabled: false)
        XCTAssertEqual(m.widthClass, .wideMerged)
        XCTAssertEqual(m.sideMargin, 10, accuracy: 0.01)
        XCTAssertEqual(m.keyGap, 10, accuracy: 0.01)
        XCTAssertEqual(m.keyPitch, 79.1, accuracy: 0.01)
        XCTAssertEqual(m.keyWidth, 69.1, accuracy: 0.01)
        XCTAssertEqual(m.keyHeight, 38.67, accuracy: 0.01)
        XCTAssertEqual(m.rowPitch, 51.78, accuracy: 0.01)
        XCTAssertEqual(m.shiftWidth, 92.67, accuracy: 0.01)
        XCTAssertEqual(m.splitPageKeyWidth, 101, accuracy: 0.01)
        XCTAssertEqual(m.splitUtilityKeyWidth, 63.83, accuracy: 0.01)
        XCTAssertEqual(m.gridBottomInset, 4, accuracy: 0.01)
        XCTAssertEqual(m.topToFirstRow, 50, accuracy: 0.01)
    }

    /// The landscape split, the closed Duo and portrait iPhones keep their numbers.
    func testOtherLayoutsUnchanged() {
        let split = Metrics.resolve(width: 801, showNumberRow: false, splitEnabled: true)
        XCTAssertEqual(split.widthClass, .wideSplit)
        XCTAssertEqual(split.keyPitch, 57, accuracy: 0.01)
        XCTAssertEqual(split.keyWidth, 47, accuracy: 0.01)
        XCTAssertEqual(split.keyHeight, 38.67, accuracy: 0.01)
        XCTAssertEqual(split.sideMargin, 9.5, accuracy: 0.01)
        XCTAssertEqual(split.totalHeight, 236.01, accuracy: 0.05)
        let splitPortrait = Metrics.resolve(width: 655, showNumberRow: false, splitEnabled: true)
        XCTAssertEqual(splitPortrait.widthClass, .wideSplit)
        // Portrait, where Apple never splits: exactly as tall as the full keyboard there, row for row.
        for numberRow in [false, true] {
            let ours = Metrics.resolve(width: 655, showNumberRow: numberRow, splitEnabled: true)
            let full = Metrics.resolve(width: 655, showNumberRow: numberRow, splitEnabled: false)
            XCTAssertEqual(ours.keyHeight, full.keyHeight, accuracy: 0.01)
            XCTAssertEqual(ours.rowPitch, full.rowPitch, accuracy: 0.01)
            XCTAssertEqual(ours.topToFirstRow, full.topToFirstRow, accuracy: 0.01)
            XCTAssertEqual(ours.totalHeight, full.totalHeight, accuracy: 0.01)
        }

        let closed = Metrics.resolve(width: 452, showNumberRow: false, splitEnabled: true)
        XCTAssertEqual(closed.widthClass, .foldClosed)
        XCTAssertEqual(closed.keyPitch, 43.5, accuracy: 0.01)
        XCTAssertEqual(closed.keyHeight, 45, accuracy: 0.01)
        XCTAssertEqual(closed.totalHeight, 260, accuracy: 0.01)

        for phoneLandscape in [false, true] { // a portrait iPhone is narrow: the flag changes nothing
            let iPhone = Metrics.resolve(width: 402, showNumberRow: false, splitEnabled: true, phoneLandscape: phoneLandscape)
            XCTAssertEqual(iPhone.widthClass, .compactPhone)
            XCTAssertEqual(iPhone.keyPitch, 39.5, accuracy: 0.01)
            XCTAssertEqual(iPhone.keyHeight, 43, accuracy: 0.01)
            XCTAssertEqual(iPhone.rowPitch, 54, accuracy: 0.01)
            XCTAssertEqual(iPhone.sideMargin, 6.5, accuracy: 0.01)
            let proMax = Metrics.resolve(width: 440, showNumberRow: false, splitEnabled: true, phoneLandscape: phoneLandscape)
            XCTAssertEqual(proMax.widthClass, .largePhone)
            XCTAssertEqual(proMax.keyHeight, 45, accuracy: 0.01)
        }
    }

    /// The portrait inner display's host frame is 655x239 before it grows (landscape: 801x207): a presentation there
    /// draws the full platter strip, so the bar isn't made taller for a strip that is there.
    func testPortraitUnfoldedHostDefaultFrameIsAFreshPresentation() {
        for split in [true, false] {
            XCTAssertEqual(Metrics.classifyPresentation(viewSize: CGSize(width: 655, height: 239), showNumberRow: false,
                                                        splitEnabled: split, keyHeightOffset: 0, firstInProcess: false),
                           .fresh, "split \(split)")
            XCTAssertEqual(Metrics.classifyPresentation(viewSize: CGSize(width: 801, height: 207), showNumberRow: false,
                                                        splitEnabled: split, keyHeightOffset: 0, firstInProcess: false),
                           .fresh, "split \(split)")
        }
    }

    // MARK: Key frames (Apple's faces, in view points)

    /// Unfolded portrait, full size: Apple's faces minus the view's 7pt inset.
    func testUnfoldedFullPortraitKeyFrames() {
        let m = Metrics.resolve(width: 655, showNumberRow: false, splitEnabled: false)
        let g = grid(width: 655, height: m.totalHeight)
        let row1 = g.bounds.height - 3 - 225.0 // 4 rows of 45.67 on a 59.78 pitch, 3pt above the view bottom
        assertRect(face(g, letter("q")), x: 11, y: row1, width: 55.2, height: 45.67, "q")
        assertRect(face(g, letter("p")), x: 588.8, y: row1, width: 55.2, "p")
        assertRect(face(g, letter("a")), x: 43.1, y: row1 + 59.78, width: 55.2, "a")
        assertRect(face(g, letter("l")), x: 556.7, width: 55.2, "l")
        assertRect(face(g, .shift), x: 11, y: row1 + 2 * 59.78, width: 74.33, "shift")
        assertRect(face(g, letter("z")), x: 107.3, width: 55.2, "z")
        assertRect(face(g, .delete), x: 569.67, width: 74.33, "delete")
        // Apple with the emoji keyboard installed: 123 51 | globe 51 | emoji 51 | space | mic 51 | return 81.
        let bottom = row1 + 3 * 59.78
        assertRect(face(g, .pageToggle), x: 11, y: bottom, width: 51, height: 45.67, "123")
        assertRect(face(g, .globe), x: 71, width: 51, "globe")
        assertRect(face(g, .emoji), x: 131, width: 51, "emoji")
        assertRect(face(g, .space(isRightHalf: false)), x: 191, width: 303, "space")
        assertRect(face(g, .character(raw: ".", isTopRowLetter: false)), x: 503, width: 51, "\".\" in the mic's place")
        assertRect(face(g, .returnKey), x: 563, width: 81, "return")
        XCTAssertEqual(face(g, .returnKey).maxY, g.bounds.height - 3, accuracy: 0.5)
        // Without the emoji key Apple's 123 is as wide as return.
        let noEmoji = grid(width: 655, height: m.totalHeight, emoji: false)
        assertRect(face(noEmoji, .pageToggle), x: 11, width: 81, "123 without emoji")
        assertRect(face(noEmoji, .globe), x: 101, width: 51, "globe without emoji")
        assertRect(face(noEmoji, .space(isRightHalf: false)), x: 161, width: 333, "space without emoji")
    }

    /// Unfolded landscape, full size: Apple's faces minus the view's 75pt inset.
    func testUnfoldedFullLandscapeKeyFrames() {
        let m = Metrics.resolve(width: 801, showNumberRow: false, splitEnabled: false)
        let g = grid(width: 801, height: m.totalHeight)
        let row1 = g.bounds.height - 4 - (4 * 38.67 + 3 * 13.11)
        assertRect(face(g, letter("q")), x: 9.67, y: row1, width: 69.1, height: 38.67, "q") // Apple 84.67 - 75
        assertRect(face(g, letter("p")), x: 721.67, width: 69.1, "p")
        assertRect(face(g, letter("a")), x: 49.33, width: 69.1, "a")
        assertRect(face(g, .shift), x: 9.67, width: 92.67, "shift")
        assertRect(face(g, letter("z")), x: 128.33, width: 69.1, "z")
        assertRect(face(g, .delete), x: 698, width: 92.67, "delete")
        assertRect(face(g, .pageToggle), x: 9.67, width: 64, "123")
        assertRect(face(g, .globe), x: 83.67, width: 64, "globe")
        assertRect(face(g, .emoji), x: 157.67, width: 63.67, "emoji")
        assertRect(face(g, .space(isRightHalf: false)), x: 231.33, width: 374.67, "space")
        assertRect(face(g, .character(raw: ".", isTopRowLetter: false)), x: 616, width: 63.67, "\".\"")
        assertRect(face(g, .returnKey), x: 689.67, width: 101, "return")
    }

    /// Regular iPhone landscape: Apple's faces minus the view's inset (75pt on the iPhone 17, 117 on the Pro Max).
    func testPhoneLandscapeKeyFrames() {
        let m = Metrics.resolve(width: 724, showNumberRow: false, splitEnabled: true, phoneLandscape: true)
        // The system draws the globe beside the keyboard: Aere's row has 123 and emoji.
        let g = grid(width: 724, height: m.totalHeight, phoneLandscape: true, globe: false)
        XCTAssertFalse(g.isWideLayout)
        XCTAssertNil(g.renderedKeyFrames.first { $0.kind == .space(isRightHalf: true) }, "no split space bar")
        XCTAssertEqual(g.renderedKeyFrames.filter { $0.kind == letter("g") }.count, 1, "no duplicated G")
        let row1 = g.bounds.height - 2 - 152
        XCTAssertEqual(row1, 50, accuracy: 0.01)
        assertRect(face(g, letter("q")), x: 4, y: row1, width: 66.2, height: 32, "q")
        assertRect(face(g, letter("p")), x: 653.8, width: 66.2, "p")
        assertRect(face(g, letter("a")), x: 40, y: row1 + 40, width: 66.2, "a")
        assertRect(face(g, .shift), x: 4, y: row1 + 80, width: 88, "shift")
        assertRect(face(g, letter("z")), x: 112.3, width: 66.2, "z")
        assertRect(face(g, .delete), x: 632, width: 88, "delete")
        assertRect(face(g, .pageToggle), x: 4, y: row1 + 120, width: 66.2, height: 32, "123")
        assertRect(face(g, .emoji), x: 76.2, width: 66.2, "emoji")
        assertRect(face(g, .space(isRightHalf: false)), x: 148.4, width: 427.4, "space")
        assertRect(face(g, .returnKey), x: 581.6, width: 138.4, "return")
        // Pro Max: 722pt view.
        let pm = grid(width: 722, height: m.totalHeight, phoneLandscape: true, globe: false)
        assertRect(face(pm, letter("q")), x: 4, width: 66, "Pro Max q")
        assertRect(face(pm, .returnKey), x: 580, width: 138, "Pro Max return")
    }

    /// A globe Aere has to draw (several typing languages) goes after 123 and narrows the space bar; with no emoji
    /// either, 123 spans two columns.
    func testPhoneLandscapeBottomRowVariants() {
        let height = Metrics.resolve(width: 724, showNumberRow: false, splitEnabled: true, phoneLandscape: true).totalHeight
        let globe = grid(width: 724, height: height, phoneLandscape: true, globe: true, emoji: true)
        assertRect(face(globe, .globe), x: 76.2, width: 66.2, "globe")
        assertRect(face(globe, .emoji), x: 148.4, width: 66.2, "emoji")
        assertRect(face(globe, .space(isRightHalf: false)), x: 220.6, width: 355.2, "space")
        let bare = grid(width: 724, height: height, phoneLandscape: true, globe: false, emoji: false)
        assertRect(face(bare, .pageToggle), x: 4, width: 138.4, "123")
        assertRect(face(bare, .space(isRightHalf: false)), x: 148.4, width: 427.4, "space")
    }

    /// iPhone Duo closed in landscape (528pt view at x 75): Apple's one-piece keyboard, never split, whatever the
    /// split setting; its faces minus the view's 75pt inset.
    func testClosedDuoLandscapeIsApplesOnePieceKeyboard() {
        for split in [true, false] {
            let m = Metrics.resolve(width: 528, showNumberRow: false, splitEnabled: split)
            XCTAssertEqual(m.widthClass, .foldClosedLandscape)
            XCTAssertFalse(m.isSplit)
            XCTAssertFalse(m.isWide, "the phone's bar, flicks and one-handed rules")
        }
        XCTAssertFalse(Metrics.isUnfoldedWidth(528, phoneLandscape: false))
        XCTAssertTrue(Metrics.isUnfoldedWidth(655, phoneLandscape: false))
        XCTAssertTrue(Metrics.isUnfoldedWidth(801, phoneLandscape: false))
        XCTAssertFalse(Metrics.isUnfoldedWidth(724, phoneLandscape: true))
        let m = Metrics.resolve(width: 528, showNumberRow: false, splitEnabled: true)
        XCTAssertEqual(m.keyPitch, 52.5, accuracy: 0.01)
        XCTAssertEqual(m.keyWidth, 45.5, accuracy: 0.01)
        XCTAssertEqual(m.rowPitch, 42.22, accuracy: 0.01)
        XCTAssertEqual(m.platterTopPadding, 12)
        XCTAssertEqual(m.topToFirstRow, 50, accuracy: 0.01, "38 in the view + the host's strip")
        // Apple: platter top 236.67 -> last row bottom 446 + 4 (the view bottom, 450).
        XCTAssertEqual(m.totalHeight + 11.33, 450 - 236.67, accuracy: 0.5)

        let g = grid(width: 528, height: m.totalHeight, split: true)
        XCTAssertFalse(g.isWideLayout)
        XCTAssertEqual(g.renderedKeyFrames.filter { $0.kind == letter("g") }.count, 1, "no duplicated G")
        XCTAssertNil(g.renderedKeyFrames.first { $0.kind == .space(isRightHalf: true) }, "no split space bar")
        let row1 = g.bounds.height - 4 - (4 * 33.33 + 3 * 8.89)
        assertRect(face(g, letter("q")), x: 5, y: row1, width: 45.5, height: 33.33, "q") // Apple 80 - 75
        assertRect(face(g, letter("p")), x: 477.5, width: 45.5, "p")
        assertRect(face(g, letter("a")), x: 31.25, width: 45.5, "a") // Apple 106.33
        assertRect(face(g, .shift), x: 5, width: 61.33, "shift")
        assertRect(face(g, letter("z")), x: 83.75, width: 45.5, "z") // Apple 158.67
        assertRect(face(g, .delete), x: 461.67, width: 61.33, "delete") // Apple 536.67
        assertRect(face(g, .pageToggle), x: 5, width: 71.75, "123") // Apple 80 - 151.67
        assertRect(face(g, .globe), x: 83.75, width: 45.5, "globe") // Apple 158.67
        assertRect(face(g, .space(isRightHalf: false)), x: 136.25, width: 255.5, "space") // Apple 211.33 - 466.67
        assertRect(face(g, .emoji), x: 398.75, width: 45.5, "emoji in Apple's mic place") // Apple 473.67
        assertRect(face(g, .returnKey), x: 451.25, width: 71.75, "return") // Apple 526.33 - 598
        let bare = grid(width: 528, height: m.totalHeight, globe: false, emoji: false)
        assertRect(face(bare, .space(isRightHalf: false)), x: 83.75, width: 360.5, "space without globe or emoji")
    }

    /// Split stays the user's choice on the unfolded Duo, in both orientations.
    func testUnfoldedSplitKeys() {
        // Landscape: Apple's split (47pt keys); portrait: narrower keys, to keep a centre channel, on taller rows.
        for (width, keyWidth, keyHeight) in [(CGFloat(801), CGFloat(47), CGFloat(38.67)), (655, 43.8, 45.67)] {
            let height = Metrics.resolve(width: width, showNumberRow: false, splitEnabled: true).totalHeight
            let g = grid(width: width, height: height, split: true)
            XCTAssertTrue(g.isWideLayout)
            XCTAssertEqual(g.renderedKeyFrames.filter { $0.kind == letter("g") }.count, 2, "duplicated G at \(width)")
            XCTAssertEqual(face(g, letter("q")).width, keyWidth, accuracy: 0.05)
            XCTAssertEqual(face(g, letter("q")).height, keyHeight, accuracy: 0.01)
        }
    }

    /// German QWERTZ (11-key rows) and French AZERTY fit Apple's full-size and landscape grids.
    func testLanguageLayoutsFitTheNewGrids() {
        let cases: [(CGFloat, Bool?)] = [(655, nil), (801, nil), (724, true)]
        for (width, phone) in cases {
            for language in [KeyboardLanguage.german, .french] {
                let layout = TypingLanguageLayout.forLanguage(language)
                let m = Metrics.resolve(width: width, showNumberRow: false, splitEnabled: false, phoneLandscape: phone ?? false)
                let g = grid(width: width, height: m.totalHeight, phoneLandscape: phone)
                g.letterLayout = layout
                g.layoutIfNeeded()
                let letters = g.renderedKeyFrames.filter { if case .character = $0.kind { return true }; return false }
                let rows = Dictionary(grouping: letters) { ($0.visualFrame.minY * 2).rounded() }
                let widest = rows.values.map(\.count).max() ?? 0
                XCTAssertEqual(widest, language == .german ? 11 : 10, "\(language) at \(width)")
                for key in letters {
                    XCTAssertGreaterThanOrEqual(key.visualFrame.minX, m.sideMargin - 0.5, "\(language) \(key.kind) at \(width)")
                    XCTAssertLessThanOrEqual(key.visualFrame.maxX, width - m.sideMargin + 0.5, "\(language) \(key.kind) at \(width)")
                }
            }
        }
    }

    /// Owner's report 2026-11-29 (closed Duo): a chip's top was cut off. The host shows nothing above the keyboard's
    /// view, so every chip in the bar must start inside it, still centred on the words where it fits.
    func testBarChipsStartInsideTheKeyboard() {
        let widths: [(CGFloat, Bool)] = [(393, false), (402, false), (440, false), (528, false), (528, true),
                                         (390, false), (852, true), (700, false), (906, false), (1180, false)]
        for (width, landscape) in widths {
            for split in [false, true] {
                for host in [KeyboardLayoutMetrics.HostPresentation.fresh, .cachedHeight, .resized] {
                    let m = KeyboardLayoutMetrics.resolve(width: width, showNumberRow: false, splitEnabled: split,
                                                          hostPresentation: host, phoneLandscape: landscape)
                    for nominal: CGFloat in [30, 32] {
                        let chip = m.barChip(height: nominal)
                        let label = "\(m.widthClass) \(width) \(host) \(nominal)"
                        XCTAssertGreaterThanOrEqual(chip.top, 1.5, "starts inside the view: \(label)")
                        XCTAssertGreaterThanOrEqual(chip.height, min(nominal, 24), label)
                        if m.suggestionCenterY >= nominal / 2 + 1.5 {
                            XCTAssertEqual(chip.height, nominal, label)
                            XCTAssertEqual(chip.top + chip.height / 2, m.suggestionCenterY, accuracy: 0.01, "centred: \(label)")
                        } else {
                            XCTAssertEqual(chip.top + chip.height / 2, m.suggestionCenterY, accuracy: 1.5, "nearly centred: \(label)")
                        }
                    }
                }
            }
        }
    }

    /// Pressed keys unfolded have Apple's greys there (measured 2026-12-24): the key under a letter's tile hardly darkens,
    /// the tile shows the press; with Character Preview off the key itself has to. Elsewhere nothing changed.
    @MainActor
    func testPressedKeysTakeApplesGreysUnfolded() throws {
        for layout in KeyboardTestLayout.all {
            for dark in [false, true] {
                let grid = layout.makeGrid { $0.overrideUserInterfaceStyle = dark ? .dark : .light }
                grid.updateTraitsIfNeeded() // no window does it here
                func pressed(_ kind: (NativeKeyKind) -> Bool) throws -> UIColor? {
                    let cap = try XCTUnwrap(grid.subviews.compactMap { $0 as? KeycapView }.first { kind($0.kind) })
                    cap.setPressed(true)
                    defer { cap.setPressed(false) }
                    return cap.backgroundColor
                }
                XCTAssertEqual(grid.traitCollection.userInterfaceStyle, dark ? .dark : .light, layout.name)
                let unfolded = KeyboardTestLayout.duoUnfolded.contains { $0.name == layout.name }
                let key = unfolded ? NativeKeyboardPalette.unfoldedPressedFill(dark: dark) : NativeKeyboardPalette.pressedFill(dark: dark)
                let letter = unfolded ? NativeKeyboardPalette.keyUnderTileFill(dark: dark) : key
                XCTAssertEqual(try pressed { $0.letter == "m" }, letter, layout.name)
                XCTAssertEqual(try pressed { $0 == .shift }, key, layout.name)
                grid.keyPopupsEnabled = false
                XCTAssertEqual(try pressed { $0.letter == "m" }, key, "\(layout.name), Character Preview off")
            }
        }
    }
}
