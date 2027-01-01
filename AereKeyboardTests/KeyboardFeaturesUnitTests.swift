import AVFAudio
import UIKit
import UIKit.UIGestureRecognizerSubclass
import WebKit
import XCTest

@MainActor
final class KeyboardFeaturesUnitTests: XCTestCase {
    override func setUp() async throws {
        try await super.setUp()
        AppGroupConfig.autocorrectEnabled = true
        AppGroupConfig.autoCapitalizationEnabled = true
        AppGroupConfig.doubleSpacePeriodEnabled = true
        AppGroupConfig.showNumberRow = false
        AppGroupConfig.splitKeyboardLandscape = true
        AppGroupConfig.splitKeyboardPortrait = true
        AppGroupConfig.showGlobeKey = true
    }

    // MARK: - 1. Ergonomic Staggered Split Keyboard Layout

    func testErgonomicSplitLayoutGeometry() {
        let grid = NativeKeyboardGridView(frame: CGRect(x: 0, y: 0, width: 744, height: 210))
        grid.splitKeyboardEnabled = true
        grid.showNumberRow = false
        grid.showGlobeKey = true
        grid.page = .letters
        grid.layoutIfNeeded()

        XCTAssertTrue(grid.isWideLayout, "744pt width must trigger wide/split layout")
        let frames = grid.renderedKeyFrames

        func framesForChar(_ ch: String) -> [CGRect] {
            frames.compactMap { item in
                if case .character(let raw, _) = item.kind, raw == ch { return item.visualFrame }
                return nil
            }
        }

        // All letter keys across rows 1-3 must have identical uniform key width (never boxy/stretched)
        let letterFrames = frames.compactMap { item -> CGRect? in
            if case .character(let raw, _) = item.kind, raw.count == 1, raw.first?.isLetter == true {
                return item.visualFrame
            }
            return nil
        }
        XCTAssertEqual(letterFrames.count, 28, "Split letters layout has 26 letters + duplicated G and V = 28 keys")
        let widths = letterFrames.map(\.width)
        let minW = widths.min() ?? 0
        let maxW = widths.max() ?? 0
        XCTAssertLessThan(maxW - minW, 0.5, "All split letter keycaps must share identical width (got \(minW)...\(maxW))")

        // Duplicated inner reach keys (G on Row 2, V on Row 3) matching Apple's split keyboard
        let gFrames = framesForChar("g").sorted { $0.minX < $1.minX }
        let vFrames = framesForChar("v").sorted { $0.minX < $1.minX }
        XCTAssertEqual(gFrames.count, 2, "G must appear on both left and right halves")
        XCTAssertEqual(vFrames.count, 2, "V must appear on both left and right halves")

        // Authentic QWERTY row staggering:
        // Left Row 2 ('a') indented +0.5u right of Left Row 1 ('q')
        // Right Row 2 ('l') indented -0.5u left of Right Row 1 ('p')
        let qFrame = try! XCTUnwrap(framesForChar("q").first)
        let wFrame = try! XCTUnwrap(framesForChar("w").first)
        let aFrame = try! XCTUnwrap(framesForChar("a").first)
        let pFrame = try! XCTUnwrap(framesForChar("p").first)
        let lFrame = try! XCTUnwrap(framesForChar("l").first)
        let pitch = wFrame.minX - qFrame.minX

        XCTAssertEqual(aFrame.minX - qFrame.minX, pitch * 0.5, accuracy: 1.0, "Left home row ('a') must stagger +0.5u right of 'q'")
        XCTAssertEqual(pFrame.maxX - lFrame.maxX, pitch * 0.5, accuracy: 1.0, "Right home row ('l') must stagger -0.5u left of 'p'")

        // Generous ergonomic center channel with zero overlap between left and right halves
        let leftMaxX = max(gFrames[0].maxX, vFrames[0].maxX)
        let rightMinX = min(gFrames[1].minX, vFrames[1].minX)
        XCTAssertGreaterThanOrEqual(rightMinX - leftMaxX, 56.0, "Split keyboard must maintain a wide ergonomic center gap")

        // Dual spacebars (left & right halves)
        let leftSpaces = frames.filter { $0.kind == .space(isRightHalf: false) }
        let rightSpaces = frames.filter { $0.kind == .space(isRightHalf: true) }
        XCTAssertEqual(leftSpaces.count, 1)
        XCTAssertEqual(rightSpaces.count, 1)

        // Number row & Numbers/Symbols pages also lay out cleanly without any overlapping keys
        grid.showNumberRow = true
        grid.layoutIfNeeded()
        XCTAssertEqual(framesForChar("1").count, 0) // sanity check old snapshot
        let numFrames = grid.renderedKeyFrames
        XCTAssertTrue(numFrames.contains(where: { if case .character("1", _) = $0.kind { return true }; return false }))
        XCTAssertTrue(numFrames.contains(where: { if case .character("0", _) = $0.kind { return true }; return false }))
        assertNoOverlaps(numFrames.map(\.visualFrame))

        grid.page = .numbers
        grid.layoutIfNeeded()
        assertNoOverlaps(grid.renderedKeyFrames.map(\.visualFrame))

        grid.page = .symbols
        grid.layoutIfNeeded()
        assertNoOverlaps(grid.renderedKeyFrames.map(\.visualFrame))
    }

    func testSplitMergeAndCompactLayoutThresholds() {
        // Wide + split OFF -> full-width merged layout (single spacebar, no duplicate G/V)
        let wideMerged = NativeKeyboardGridView(frame: CGRect(x: 0, y: 0, width: 744, height: 210))
        wideMerged.splitKeyboardEnabled = false
        wideMerged.layoutIfNeeded()
        XCTAssertTrue(wideMerged.isWideLayout)
        XCTAssertEqual(wideMerged.renderedKeyFrames.filter { $0.kind == .space(isRightHalf: true) }.count, 0)
        XCTAssertEqual(wideMerged.renderedKeyFrames.filter { if case .character("g", _) = $0.kind { return true }; return false }.count, 1)

        // Narrow phone (< 500pt) + split ON -> standard compact layout
        let phone = NativeKeyboardGridView(frame: CGRect(x: 0, y: 0, width: 393, height: 210))
        phone.splitKeyboardEnabled = true
        phone.layoutIfNeeded()
        XCTAssertFalse(phone.isWideLayout)
        XCTAssertEqual(phone.renderedKeyFrames.filter { $0.kind == .space(isRightHalf: true) }.count, 0)
    }

    // MARK: - 2. Shift / Caps Lock & Page Navigation

    // MARK: Shift double-tap -> caps lock (both starting states, timing)

    private func makeShiftRig(initial: String) -> (KeyboardViewModel, () -> String, (CFTimeInterval) -> Void) {
        var buffer = initial
        var clock: CFTimeInterval = 100
        let vm = makeViewModel(buffer: { buffer }, insert: { buffer.append($0) }, delete: { if !buffer.isEmpty { buffer.removeLast() } })
        vm.shiftClock = { clock }
        vm.refreshState(hasFullAccess: true, needsInputModeSwitchKey: false, traits: FieldTraits(autocapitalizationType: .sentences))
        return (vm, { buffer }, { clock += $0 })
    }

    func testFastDoubleTapFromAutoCapitalizedShiftTurnsOnCapsLock() {
        let (vm, _, advance) = makeShiftRig(initial: "")
        XCTAssertEqual(vm.shiftState, .shifted, "empty sentence-cap field starts shifted")
        vm.handleShiftTap()
        advance(0.2)
        vm.handleShiftTap()
        XCTAssertEqual(vm.shiftState, .capsLock)
    }

    func testFastDoubleTapFromLowercaseTurnsOnCapsLock() {
        let (vm, _, advance) = makeShiftRig(initial: "hello ")
        XCTAssertEqual(vm.shiftState, .lowercase)
        vm.handleShiftTap()
        XCTAssertEqual(vm.shiftState, .shifted)
        advance(0.2)
        vm.handleShiftTap()
        XCTAssertEqual(vm.shiftState, .capsLock)
    }

    func testDoubleTapWindowAcceptsHumanSpeedAndRejectsSlowTaps() {
        for start in ["", "hello "] {
            let (vm, _, advance) = makeShiftRig(initial: start)
            let first = vm.shiftState
            vm.handleShiftTap()
            advance(0.45)  // a relaxed double tap still counts
            vm.handleShiftTap()
            XCTAssertEqual(vm.shiftState, .capsLock, "0.45s apart from \(first)")

            let (slow, _, slowAdvance) = makeShiftRig(initial: start)
            slow.handleShiftTap()
            slowAdvance(0.8)  // two separate taps just toggle
            slow.handleShiftTap()
            XCTAssertNotEqual(slow.shiftState, .capsLock, "0.8s apart from \(first)")
        }
    }

    func testAutoCapitalizedSingleTapTurnsShiftOffThenOnForSlowSecondTap() {
        let (vm, _, advance) = makeShiftRig(initial: "")
        vm.handleShiftTap()
        XCTAssertEqual(vm.shiftState, .lowercase)
        advance(1.0)
        vm.handleShiftTap()
        XCTAssertEqual(vm.shiftState, .shifted)
    }

    func testTypingBetweenShiftTapsEndsTheDoubleTapWindow() {
        let (vm, _, advance) = makeShiftRig(initial: "hello ")
        vm.handleShiftTap()
        vm.handleCharacterTap("A")
        XCTAssertEqual(vm.shiftState, .lowercase)
        advance(0.1)
        vm.handleShiftTap()
        XCTAssertEqual(vm.shiftState, .shifted, "a letter in between means this is a fresh single tap")
    }

    func testCapsLockSingleTapExitsWithoutRelatching() {
        let (vm, _, advance) = makeShiftRig(initial: "")
        vm.handleShiftTap(); advance(0.1)
        vm.handleShiftTap()
        XCTAssertEqual(vm.shiftState, .capsLock)
        advance(0.1)
        vm.handleShiftTap()
        XCTAssertEqual(vm.shiftState, .lowercase)
        advance(0.1)
        vm.handleShiftTap()
        XCTAssertEqual(vm.shiftState, .shifted, "a fourth quick tap is a fresh single tap, not caps lock again")
    }

    func testShiftCapsLockAndPageSwitching() {
        var buffer = ""
        let vm = makeViewModel(buffer: { buffer }, insert: { buffer.append($0) }, delete: { if !buffer.isEmpty { buffer.removeLast() } })
        vm.refreshState(hasFullAccess: true, needsInputModeSwitchKey: false, traits: FieldTraits(autocapitalizationType: .none))

        XCTAssertEqual(vm.shiftState, .lowercase)

        // Single shift tap -> shifted -> drops to lowercase after one letter
        vm.handleShiftTap()
        XCTAssertEqual(vm.shiftState, .shifted)
        vm.handleCharacterTap("H")
        XCTAssertEqual(vm.shiftState, .lowercase)

        // Double shift tap -> capsLock -> stays capsLock across letters -> single tap exits
        vm.handleShiftTap()
        vm.handleShiftTap()
        XCTAssertEqual(vm.shiftState, .capsLock)
        vm.handleCharacterTap("I")
        XCTAssertEqual(vm.shiftState, .capsLock)
        vm.handleShiftTap()
        XCTAssertEqual(vm.shiftState, .lowercase)

        // Page switching: letters -> numbers -> symbols -> numbers -> Space returns to letters
        XCTAssertEqual(vm.page, .letters)
        vm.toggleNumberPage()
        XCTAssertEqual(vm.page, .numbers)
        vm.toggleSymbolPage()
        XCTAssertEqual(vm.page, .symbols)
        vm.toggleSymbolPage()
        XCTAssertEqual(vm.page, .numbers)
        vm.handleSpaceTap()
        XCTAssertEqual(vm.page, .letters)
    }

    // MARK: - 3. Long-Press Alternates & Spacebar Trackpad

    func testLongPressAlternatesAndTrackpadCursor() {
        // Top-row letters include digits only when number row is hidden
        let qWithNum = KeyboardLayoutData.alternates(for: "q", isUppercased: false, includeTopRowNumbers: true)
        XCTAssertEqual(qWithNum.first, "1")
        let qWithoutNum = KeyboardLayoutData.alternates(for: "q", isUppercased: false, includeTopRowNumbers: false)
        XCTAssertTrue(qWithoutNum.isEmpty)

        let eUpper = KeyboardLayoutData.alternates(for: "e", isUppercased: true, includeTopRowNumbers: true)
        XCTAssertEqual(eUpper.first, "3")
        XCTAssertTrue(eUpper.contains("É"))

        let dotAlts = KeyboardLayoutData.alternates(for: ".", isUppercased: false, includeTopRowNumbers: false)
        XCTAssertTrue(dotAlts.contains(".com"))

        // Trackpad cursor movement
        var totalOffset = 0
        let vm = KeyboardViewModel()
        vm.adjustTextPositionHandler = { totalOffset += $0 }
        vm.beginTrackpadMode()
        XCTAssertTrue(vm.isTrackpadActive)
        vm.moveCursor(by: -3)
        vm.moveCursor(by: 1)
        vm.endTrackpadMode()
        XCTAssertFalse(vm.isTrackpadActive)
        XCTAssertEqual(totalOffset, -2)
    }

    // MARK: - 4. Return Key Highlight & Dictation Guards

    func testReturnKeyHighlightAndDictationModeGuards() {
        var buffer = ""
        let vm = makeViewModel(buffer: { buffer }, insert: { buffer.append($0) }, delete: { if !buffer.isEmpty { buffer.removeLast() } })
        vm.refreshState(hasFullAccess: false, needsInputModeSwitchKey: false, traits: FieldTraits(returnKeyType: .default, hasText: false))

        // Native iOS 26/27: the default return key is a plain white ↵ key and never turns blue
        XCTAssertFalse(vm.returnKeyAppearance.isHighlighted)
        XCTAssertEqual(vm.returnKeyAppearance.systemImage, "return")
        vm.handleCharacterTap("a")
        XCTAssertFalse(vm.returnKeyAppearance.isHighlighted)
        XCTAssertFalse(vm.returnKeyAppearance.isDisabledAppearance)
        vm.beginDeletePress()
        vm.endDeletePress()
        XCTAssertEqual(buffer, "")

        // Auto-enabled action key (Contacts search): gray + dimmed while empty, blue once text is
        // typed, gray again after deleting all text
        vm.refreshState(hasFullAccess: false, needsInputModeSwitchKey: false,
                        traits: FieldTraits(returnKeyType: .search, enablesReturnKeyAutomatically: true, hasText: false))
        XCTAssertEqual(vm.returnKeyAppearance.systemImage, "magnifyingglass")
        XCTAssertFalse(vm.returnKeyAppearance.isHighlighted)
        XCTAssertTrue(vm.returnKeyAppearance.isDisabledAppearance)
        vm.handleCharacterTap("a")
        XCTAssertTrue(vm.returnKeyAppearance.isHighlighted)
        XCTAssertFalse(vm.returnKeyAppearance.isDisabledAppearance)
        vm.beginDeletePress()
        vm.endDeletePress()
        XCTAssertFalse(vm.returnKeyAppearance.isHighlighted)
        XCTAssertTrue(vm.returnKeyAppearance.isDisabledAppearance)

        // Action types that are not auto-disabled are always blue
        XCTAssertTrue(ReturnKeyAppearance.from(.go, hasText: false, enablesReturnKeyAutomatically: false).isHighlighted)
        XCTAssertTrue(ReturnKeyAppearance.from(.done, hasText: true, enablesReturnKeyAutomatically: true).isHighlighted)

        // Action return key (.send) shows paperplane icon
        vm.refreshState(hasFullAccess: false, needsInputModeSwitchKey: false, traits: FieldTraits(returnKeyType: .send, hasText: true))
        XCTAssertEqual(vm.returnKeyAppearance.systemImage, "paperplane.fill")
        XCTAssertTrue(vm.returnKeyAppearance.isHighlighted)

        // Dictation without Full Access reports friendly error rather than starting capture
        vm.startDictation()
        if case .error(let msg) = vm.state {
            XCTAssertTrue(msg.contains("Allow Full Access"))
        } else {
            XCTFail("Expected Full Access error state, got \(vm.state)")
        }
        vm.dismissError()
        XCTAssertEqual(vm.state, .idle)

    }

    // MARK: - 5. Backspace vs 'M' Hit-Testing, Ghost-Touch Rejection & Fast Typing Path

    func testBackspaceHitTargetCoversGapAndRightEdgeWithoutHittingM() throws {
        for width in [CGFloat(393), CGFloat(540), CGFloat(744)] {
            let grid = NativeKeyboardGridView(frame: CGRect(x: 0, y: 0, width: width, height: 210))
            grid.splitKeyboardEnabled = true
            grid.showNumberRow = false
            grid.page = .letters
            grid.layoutIfNeeded()

            let frames = grid.renderedKeyFrames
            let mFrame = try XCTUnwrap(frames.first(where: {
                if case .character("m", _) = $0.kind { return true }
                return false
            })?.visualFrame)
            let deleteFrame = try XCTUnwrap(frames.first(where: { $0.kind == .delete })?.visualFrame)

            // Center of 'm' hits 'm', center of Backspace hits Backspace
            XCTAssertEqual(grid.keyKind(at: CGPoint(x: mFrame.midX, y: mFrame.midY)), .character(raw: "m", isTopRowLetter: false))
            XCTAssertEqual(grid.keyKind(at: CGPoint(x: deleteFrame.midX, y: deleteFrame.midY)), .delete)

            // Left edge of Backspace & midpoint of gap between 'm' and Backspace MUST hit Backspace, never 'm'
            let gapMidX = (mFrame.maxX + deleteFrame.minX) / 2.0
            XCTAssertEqual(
                grid.keyKind(at: CGPoint(x: gapMidX, y: deleteFrame.midY)),
                .delete,
                "Gap between 'm' and Backspace at width \(width) must route to Backspace"
            )
            XCTAssertEqual(
                grid.keyKind(at: CGPoint(x: deleteFrame.minX - 1, y: deleteFrame.midY)),
                .delete,
                "Left edge of Backspace at width \(width) must route to Backspace"
            )

            // Far right edge of keyboard (within outer margin) must still hit Backspace
            XCTAssertEqual(
                grid.keyKind(at: CGPoint(x: width - 1, y: deleteFrame.midY)),
                .delete,
                "Right screen edge at width \(width) must route to Backspace"
            )
        }
    }

    func testSplitCenterChannelAndOutsideBoundsDoNotTriggerGhostTouches() throws {
        let grid = NativeKeyboardGridView(frame: CGRect(x: 0, y: 0, width: 744, height: 210))
        grid.splitKeyboardEnabled = true
        grid.showNumberRow = false
        grid.page = .letters
        grid.layoutIfNeeded()

        let frames = grid.renderedKeyFrames
        let gFrames = frames.compactMap { item -> CGRect? in
            if case .character("g", _) = item.kind { return item.visualFrame }
            return nil
        }.sorted { $0.minX < $1.minX }
        XCTAssertEqual(gFrames.count, 2)

        // The middle of the split channel types nothing; a thumb that reached a little past the inner keys types them.
        let channelMidX = (gFrames[0].maxX + gFrames[1].minX) / 2.0
        let row2Y = gFrames[0].midY
        XCTAssertNil(grid.keyKind(at: CGPoint(x: channelMidX, y: row2Y)), "Split center channel must not fire ghost keys")
        XCTAssertEqual(grid.keyKind(at: CGPoint(x: gFrames[0].maxX + 18, y: row2Y))?.letter, "g")
        XCTAssertEqual(grid.keyKind(at: CGPoint(x: gFrames[1].minX - 18, y: row2Y))?.letter, "g")
        XCTAssertNil(grid.keyKind(at: CGPoint(x: gFrames[0].maxX + 24, y: row2Y)), "24pt into split channel must not fire ghost keys")
        XCTAssertNil(grid.keyKind(at: CGPoint(x: gFrames[1].minX - 24, y: row2Y)), "24pt into split channel must not fire ghost keys")

        // Points well outside the grid bounds must not fire ghost keys
        XCTAssertNil(grid.keyKind(at: CGPoint(x: 100, y: -12)))
        XCTAssertNil(grid.keyKind(at: CGPoint(x: 100, y: 225)))
    }

    func testStandardLetterTapsAvoidSynchronousProxyReads() {
        var buffer = ""
        var beforeReads = 0
        var afterReads = 0

        let vm = KeyboardViewModel()
        vm.insertTextHandler = { buffer.append($0) }
        vm.deleteBackwardHandler = { if !buffer.isEmpty { buffer.removeLast() } }
        vm.documentContextBeforeInputProvider = {
            beforeReads += 1
            return buffer
        }
        vm.documentContextAfterInputProvider = {
            afterReads += 1
            return ""
        }
        vm.hasTextProvider = { !buffer.isEmpty }

        vm.refreshState(hasFullAccess: true, needsInputModeSwitchKey: false, traits: FieldTraits(autocapitalizationType: .none))
        beforeReads = 0
        afterReads = 0

        for ch in "hello" {
            vm.handleCharacterTap(String(ch))
        }

        XCTAssertEqual(buffer, "hello")
        XCTAssertEqual(beforeReads, 0, "Normal letter taps must not perform synchronous documentContextBeforeInput XPC reads")
        XCTAssertEqual(afterReads, 0, "Normal letter taps must not perform synchronous documentContextAfterInput XPC reads")
    }

    func testFastMultiTouchRolloverSameFrameEndedAndWideThumbNeverDropKeystrokes() throws {
        let grid = NativeKeyboardGridView(frame: CGRect(x: 0, y: 0, width: 466, height: 220))
        grid.page = .letters
        grid.showNumberRow = false
        grid.layoutIfNeeded()

        var typed = ""
        grid.onCharacterCommit = { text, _ in typed.append(text) }

        func centerOf(_ ch: String) throws -> CGPoint {
            let rect = try XCTUnwrap(grid.renderedKeyFrames.first(where: {
                if case .character(ch, _) = $0.kind { return true }
                return false
            })?.visualFrame)
            return CGPoint(x: rect.midX, y: rect.midY)
        }

        // 1. Reproduce exact 120Hz same-frame rollover from recording:
        //    Thumb 1 lands on 'k', Thumb 2 lands on 'e' (rollover commits 'k'),
        //    then 'e' transitions to `.ended` BEFORE `touchesBegan([y])` runs!
        //    With wide thumb pads (majorRadius = 48pt), NOTHING may be dropped or duplicated.
        let tK = TestTouch(point: try centerOf("k"), timestamp: 1.000, phase: .began, majorRadius: 48.0)
        grid.touchesBegan([tK], with: nil)

        let tE = TestTouch(point: try centerOf("e"), timestamp: 1.050, phase: .began, majorRadius: 48.0)
        tK.fakePhase = .ended
        grid.touchesBegan([tE], with: nil)
        grid.touchesEnded([tK], with: nil)

        // Same-frame lift of 'e' + land of 'y' (UIKit marks tE.phase = .ended BEFORE calling touchesBegan([tY]))
        tE.fakePhase = .ended
        let tY = TestTouch(point: try centerOf("y"), timestamp: 1.110, phase: .began, majorRadius: 48.0)
        grid.touchesBegan([tY], with: nil)
        grid.touchesEnded([tE], with: nil)

        tY.fakePhase = .ended
        grid.touchesEnded([tY], with: nil)

        XCTAssertEqual(typed, "key", "Same-frame 120Hz rollover with wide thumb pads must preserve every keystroke in exact order")

        // 2. Fast thumb micro-roll on lift ('s' rolling onto 'd' right before lift) must still commit 's'
        typed = ""
        let tS = TestTouch(point: try centerOf("s"), timestamp: 2.000, phase: .began, majorRadius: 44.0)
        grid.touchesBegan([tS], with: nil)
        tS.fakePhase = .moved
        tS.fakePoint = try centerOf("d")
        grid.touchesMoved([tS], with: nil)
        tS.fakePhase = .ended
        grid.touchesEnded([tS], with: nil)

        XCTAssertEqual(typed, "s", "Fast thumb micro-roll onto adjacent key during lift must keep touch-down letter 's'")
    }

    func testFullSentenceTwoThumbRolloverGridAndViewModelNeverDropsOrScrambles() throws {
        var buffer = ""
        let vm = makeViewModel(
            buffer: { buffer },
            insert: { buffer.append($0) },
            delete: { if !buffer.isEmpty { buffer.removeLast() } }
        )
        let grid = NativeKeyboardGridView(frame: CGRect(x: 0, y: 0, width: 466, height: 220))
        grid.layoutIfNeeded()

        func sync() {
            grid.page = vm.page
            grid.shiftState = vm.shiftState
            grid.activeWordPrefix = vm.activeWordPrefix
        }
        vm.onGridStateChanged = sync
        grid.onCharacterCommit = { text, fromLP in vm.handleCharacterTap(text, fromLongPress: fromLP) }
        grid.onSpaceTap = { vm.handleSpaceTap() }
        grid.onDeletePressBegan = { vm.beginDeletePress() }
        grid.onDeletePressEnded = { vm.endDeletePress() }
        grid.onReturnTap = { vm.handleReturnTap() }

        vm.refreshState(
            hasFullAccess: true,
            needsInputModeSwitchKey: false,
            traits: FieldTraits(autocapitalizationType: .sentences)
        )
        sync()
        XCTAssertEqual(vm.shiftState, .shifted, "Sentence start must auto-capitalize first letter")

        func pointFor(_ target: Character) throws -> CGPoint {
            let kindMatch: (NativeKeyKind) -> Bool
            if target == " " {
                kindMatch = { $0 == .space(isRightHalf: false) }
            } else {
                let s = String(target).lowercased()
                kindMatch = {
                    if case .character(let raw, _) = $0, raw == s { return true }
                    return false
                }
            }
            let rect = try XCTUnwrap(grid.renderedKeyFrames.first(where: { kindMatch($0.kind) })?.visualFrame)
            return CGPoint(x: rect.midX, y: rect.midY)
        }

        // Simulate rapid overlapping two-thumb typing at ~50ms/keystroke (200+ WPM rollover):
        // Every touch N+1 lands BEFORE touch N lifts, including Capital T -> y and Space -> next word!
        let phrase = "typing feels natural and significantly faster"
        var prevTouch: TestTouch?
        var t: TimeInterval = 10.0

        for ch in phrase {
            let cur = TestTouch(point: try pointFor(ch), timestamp: t, phase: .began, majorRadius: 46.0)
            // Alternate between still-down rollover and same-frame `.ended` + `.began` rollover
            if let prev = prevTouch {
                if Int(t * 20) % 2 == 0 {
                    prev.fakePhase = .ended
                }
            }
            grid.touchesBegan([cur], with: nil)
            if let prev = prevTouch {
                prev.fakePhase = .ended
                grid.touchesEnded([prev], with: nil)
            }
            prevTouch = cur
            t += 0.050
        }
        if let last = prevTouch {
            last.fakePhase = .ended
            grid.touchesEnded([last], with: nil)
        }

        XCTAssertEqual(
            buffer,
            "Typing feels natural and significantly faster",
            "Rapid two-thumb rollover through Grid + ViewModel must preserve every character, space, and auto-cap shift transition"
        )
    }

    func testSpaceDwellDoesNotPrematurelyHijackIntoTrackpadAndDragCancelsTrackpad() async throws {
        let grid = NativeKeyboardGridView(frame: CGRect(x: 0, y: 0, width: 466, height: 220))
        grid.page = .letters
        grid.layoutIfNeeded()

        var spaceCount = 0
        var trackpadBeganCount = 0
        grid.onSpaceTap = { spaceCount += 1 }
        grid.onTrackpadBegan = { trackpadBeganCount += 1 }

        let spaceFrame = try XCTUnwrap(grid.renderedKeyFrames.first(where: { $0.kind == .space(isRightHalf: false) })?.visualFrame)
        let center = CGPoint(x: spaceFrame.midX, y: spaceFrame.midY)

        // 1. Heavy 330ms Space dwell (previously hijacked by 290ms trackpad timer) must still insert a Space!
        let heavySpace = TestTouch(point: center, timestamp: 1.0, phase: .began)
        grid.touchesBegan([heavySpace], with: nil)
        try await Task.sleep(nanoseconds: 330_000_000)
        heavySpace.fakePhase = .ended
        grid.touchesEnded([heavySpace], with: nil)

        XCTAssertEqual(spaceCount, 1, "330ms Space dwell must still insert Space, not enter trackpad mode")
        XCTAssertEqual(trackpadBeganCount, 0)

        // 2. Dragging > 18pt on Space cancels trackpad timer so waiting 500ms does not hijack cursor
        let draggedSpace = TestTouch(point: center, timestamp: 2.0, phase: .began)
        grid.touchesBegan([draggedSpace], with: nil)
        draggedSpace.fakePhase = .moved
        draggedSpace.fakePoint = CGPoint(x: center.x + 25, y: center.y)
        grid.touchesMoved([draggedSpace], with: nil)
        try await Task.sleep(nanoseconds: 520_000_000)
        draggedSpace.fakePhase = .ended
        grid.touchesEnded([draggedSpace], with: nil)

        XCTAssertEqual(trackpadBeganCount, 0, "Dragging > 18pt before dwell completes must cancel trackpad activation")
        XCTAssertEqual(spaceCount, 2)

        // 3. Motionless hold >= 500ms DOES enter trackpad mode and suppresses Space tap
        let holdSpace = TestTouch(point: center, timestamp: 3.0, phase: .began)
        grid.touchesBegan([holdSpace], with: nil)
        try await Task.sleep(nanoseconds: 520_000_000)
        holdSpace.fakePhase = .ended
        grid.touchesEnded([holdSpace], with: nil)

        XCTAssertEqual(trackpadBeganCount, 1, "Intentional >= 460ms motionless Space hold must engage trackpad")
        XCTAssertEqual(spaceCount, 2, "Trackpad activation must not also insert a Space on lift")
    }

    func testSpaceRolloverBeforeDeleteAndTouchesCancelledPreventsGhostKeystrokes() throws {
        let grid = NativeKeyboardGridView(frame: CGRect(x: 0, y: 0, width: 466, height: 220))
        grid.page = .letters
        grid.layoutIfNeeded()

        var events: [String] = []
        grid.onCharacterCommit = { text, _ in events.append("char:\(text)") }
        grid.onSpaceTap = { events.append("space") }
        grid.onDeletePressBegan = { events.append("delBegan") }
        grid.onDeletePressEnded = { events.append("delEnded") }

        let spaceFrame = try XCTUnwrap(grid.renderedKeyFrames.first(where: { $0.kind == .space(isRightHalf: false) })?.visualFrame)
        let delFrame = try XCTUnwrap(grid.renderedKeyFrames.first(where: { $0.kind == .delete })?.visualFrame)
        let mFrame = try XCTUnwrap(grid.renderedKeyFrames.first(where: {
            if case .character("m", _) = $0.kind { return true }
            return false
        })?.visualFrame)

        // 1. Rollover from Space directly onto Delete must commit Space first, then begin Delete
        let tSpace = TestTouch(point: CGPoint(x: spaceFrame.midX, y: spaceFrame.midY), timestamp: 1.0)
        grid.touchesBegan([tSpace], with: nil)
        let tDel = TestTouch(point: CGPoint(x: delFrame.midX, y: delFrame.midY), timestamp: 1.04)
        grid.touchesBegan([tDel], with: nil)
        tSpace.fakePhase = .ended
        grid.touchesEnded([tSpace], with: nil)
        tDel.fakePhase = .ended
        grid.touchesEnded([tDel], with: nil)

        XCTAssertEqual(events, ["space", "delBegan", "delEnded"])

        // 2. UIKit touchesCancelled (e.g. hardware palm rejection) must NEVER commit a ghost key
        events.removeAll()
        let palmTouch = TestTouch(point: CGPoint(x: mFrame.midX, y: mFrame.midY), timestamp: 2.0)
        grid.touchesBegan([palmTouch], with: nil)
        palmTouch.fakePhase = .cancelled
        grid.touchesCancelled([palmTouch], with: nil)

        XCTAssertTrue(events.isEmpty, "Cancelled touch must never produce a ghost character")
    }

    func testStandardGridHasZeroDeadPixelsAcrossEntireBounds() {
        for width in [CGFloat(393), CGFloat(466)] {
            for showNum in [false, true] {
                for showGlobe in [false, true] {
                    let height: CGFloat = showNum ? 252 : 220
                    let grid = NativeKeyboardGridView(frame: CGRect(x: 0, y: 0, width: width, height: height))
                    grid.showNumberRow = showNum
                    grid.showGlobeKey = showGlobe
                    grid.page = .letters
                    grid.layoutIfNeeded()

                    // Sweep every 8pt across the entire standard keyboard bounds — ZERO dead spots allowed
                    var y: CGFloat = 1
                    while y < height {
                        var x: CGFloat = 1
                        while x < width {
                            XCTAssertNotNil(
                                grid.keyKind(at: CGPoint(x: x, y: y)),
                                "Dead pixel at (\(x), \(y)) for width=\(width), numRow=\(showNum), globe=\(showGlobe)"
                            )
                            x += 8
                        }
                        y += 8
                    }
                }
            }
        }
    }

    func testSingleLetterSuggestionsAreInstantWithoutSortingDictionary() async {
        let engine = TextPredictionEngine()

        // All 26 single-letter prefixes + common 2-letter prefixes must complete well under 25ms total
        let start = CACurrentMediaTime()
        for scalar in UnicodeScalar("a").value...UnicodeScalar("z").value {
            let letter = String(UnicodeScalar(scalar)!)
            let results = engine.suggestions(forContextBeforeInput: letter, enabled: true)
            XCTAssertEqual(results.first?.kind, .literal)
            XCTAssertEqual(results.first?.text, letter)
        }
        let elapsedMs = (CACurrentMediaTime() - start) * 1000.0
        XCTAssertLessThan(elapsedMs, 50.0, "26 single-letter suggestion queries should stay instant (<50ms total), took \(elapsedMs)ms")

        // Verify off-main-thread computeSuggestionsAsync produces the expected correction
        let exp = expectation(description: "Async suggestions complete")
        engine.computeSuggestionsAsync(forContextBeforeInput: "whst", enabled: true) { suggestions in
            XCTAssertTrue(suggestions.contains(where: { $0.kind == .autocorrect && $0.text == "what" }))
            exp.fulfill()
        }
        await fulfillment(of: [exp], timeout: 2.0)
    }

    func testZeroTopAndBottomDeadStripsAndPrefixSeamBiasing() throws {
        let grid = NativeKeyboardGridView(frame: CGRect(x: 0, y: 0, width: 466, height: 220))
        grid.page = .letters
        grid.showNumberRow = false
        grid.showGlobeKey = true
        grid.layoutIfNeeded()

        let frames = grid.renderedKeyFrames
        let qFrame = try XCTUnwrap(frames.first(where: {
            if case .character("q", _) = $0.kind { return true }
            return false
        })?.visualFrame)
        let spaceFrame = try XCTUnwrap(frames.first(where: { $0.kind == .space(isRightHalf: false) })?.visualFrame)

        // Zero top dead strip (y = 1) and zero bottom dead strip (y = bounds.height - 1)
        XCTAssertEqual(grid.keyKind(at: CGPoint(x: qFrame.midX, y: 1)), .character(raw: "q", isTopRowLetter: true))
        XCTAssertEqual(grid.keyKind(at: CGPoint(x: spaceFrame.midX, y: 219)), .space(isRightHalf: false))

        // Prefix seam biasing: after 'q', 'u' is the likely next letter (not 'y').
        // Center tap on 'y' stays 'y'; seam tap 2pt left of the y/u boundary snaps to 'u'.
        let yFrame = try XCTUnwrap(frames.first(where: {
            if case .character("y", _) = $0.kind { return true }
            return false
        })?.visualFrame)
        let uFrame = try XCTUnwrap(frames.first(where: {
            if case .character("u", _) = $0.kind { return true }
            return false
        })?.visualFrame)
        let seamX = (yFrame.maxX + uFrame.minX) / 2.0

        grid.activeWordPrefix = "q"
        XCTAssertEqual(grid.keyKind(at: CGPoint(x: yFrame.midX, y: yFrame.midY)), .character(raw: "y", isTopRowLetter: true))
        XCTAssertEqual(grid.keyKind(at: CGPoint(x: seamX - 2.0, y: yFrame.midY)), .character(raw: "u", isTopRowLetter: true))
    }

    func testProbabilisticKeyResolutionUsesRolledOverPrefix() throws {
        let grid = NativeKeyboardGridView(frame: CGRect(x: 0, y: 0, width: 466, height: 220))
        grid.page = .letters
        grid.showNumberRow = false
        grid.layoutIfNeeded()

        func frame(_ ch: String) throws -> CGRect {
            try XCTUnwrap(grid.renderedKeyFrames.first(where: {
                if case .character(ch, _) = $0.kind { return true }
                return false
            })?.visualFrame)
        }
        let yFrame = try frame("y")
        let uFrame = try frame("u")
        let seamX = (yFrame.maxX + uFrame.minX) / 2.0

        // 1. After "q", off-center taps on 'y' resolve to the near-certain 'u'; the central zone of 'y' never does.
        grid.activeWordPrefix = "q"
        XCTAssertEqual(grid.keyKind(at: CGPoint(x: seamX - 3.0, y: yFrame.midY)), .character(raw: "u", isTopRowLetter: true))
        XCTAssertEqual(grid.keyKind(at: CGPoint(x: seamX - 8.0, y: yFrame.midY)), .character(raw: "u", isTopRowLetter: true))
        XCTAssertEqual(grid.keyKind(at: CGPoint(x: yFrame.midX + 4.0, y: yFrame.midY)), .character(raw: "y", isTopRowLetter: true))

        // 2. Rollover: the held 'q' must be committed (updating the prefix) BEFORE the next touch is hit-tested,
        //    so a seam tap on 'y' while 'q' is still down resolves against prefix "q" -> 'u'.
        grid.activeWordPrefix = ""
        var typed = ""
        grid.onCharacterCommit = { text, _ in
            typed.append(text)
            grid.activeWordPrefix = typed
        }
        let qFrame = try frame("q")
        let tQ = TestTouch(point: CGPoint(x: qFrame.midX, y: qFrame.midY), timestamp: 1.00)
        grid.touchesBegan([tQ], with: nil)
        let tSeam = TestTouch(point: CGPoint(x: seamX - 2.0, y: yFrame.midY), timestamp: 1.05)
        grid.touchesBegan([tSeam], with: nil)
        tQ.fakePhase = .ended
        grid.touchesEnded([tQ], with: nil)
        tSeam.fakePhase = .ended
        grid.touchesEnded([tSeam], with: nil)
        XCTAssertEqual(typed, "qu")
    }

    /// Reproduces the on-device trace: after "testin" the thumb lands 5–12pt inside 'f' (x≈192–199 while the
    /// f|g boundary is ≈204). With a next-letter prior, those taps must type 'g'; a centered 'f' still types 'f',
    /// and a plausible letter is never swapped for a merely more likely neighbor.
    func testNextLetterPriorResolvesThumbUndershootFromDeviceTrace() throws {
        let grid = NativeKeyboardGridView(frame: CGRect(x: 0, y: 0, width: 452, height: 220))
        grid.page = .letters
        grid.showNumberRow = false
        grid.layoutIfNeeded()

        func frame(_ ch: String) throws -> CGRect {
            try XCTUnwrap(grid.renderedKeyFrames.first(where: {
                if case .character(ch, _) = $0.kind { return true }
                return false
            })?.visualFrame)
        }
        let fFrame = try frame("f")
        let gFrame = try frame("g")
        let boundary = (fFrame.maxX + gFrame.minX) / 2.0

        let engine = TextPredictionEngine()
        grid.letterPriorProvider = { engine.nextLetterPrior(forPrefix: $0) }
        grid.activeWordPrefix = "testin"
        for inset in [5.0, 8.0, 12.0] {
            XCTAssertEqual(grid.keyKind(at: CGPoint(x: boundary - inset, y: fFrame.midY)), .character(raw: "g", isTopRowLetter: false),
                           "Tap \(inset)pt inside 'f' after 'testin' must type 'g'")
        }
        XCTAssertEqual(grid.keyKind(at: CGPoint(x: fFrame.midX, y: fFrame.midY)), .character(raw: "f", isTopRowLetter: false))

        // Plausible letter guard: after "th", 'e' and 'r' are both plausible -> a seam tap on 'r' stays 'r'.
        grid.letterPriorProvider = { _ in ["e": 0.6, "r": 0.1, "i": 0.1, "a": 0.1, "o": 0.1] }
        grid.activeWordPrefix = "th"
        let eFrame = try frame("e")
        let rFrame = try frame("r")
        let erBoundary = (eFrame.maxX + rFrame.minX) / 2.0
        XCTAssertEqual(grid.keyKind(at: CGPoint(x: erBoundary + 3.0, y: rFrame.midY)), .character(raw: "r", isTopRowLetter: true))
    }

    /// Device trace: aiming for space after "this" / "to", the thumb landed ~1pt below the b/n keycaps
    /// (y≈160, space bar top ≈171) and typed "b"/"n". With the word complete, that gap must type space;
    /// a letter that genuinely continues the word ("a" + n -> "an...") must still type the letter.
    func testGapAboveSpaceBarEndsCompletedWordInsteadOfTypingBottomRowLetter() throws {
        let grid = NativeKeyboardGridView(frame: CGRect(x: 0, y: 0, width: 452, height: 220))
        grid.page = .letters
        grid.showNumberRow = false
        grid.layoutIfNeeded()

        func frame(_ ch: String) throws -> CGRect {
            try XCTUnwrap(grid.renderedKeyFrames.first(where: {
                if case .character(ch, _) = $0.kind { return true }
                return false
            })?.visualFrame)
        }
        let bFrame = try frame("b")
        let nFrame = try frame("n")
        let spaceFrame = try XCTUnwrap(grid.renderedKeyFrames.first(where: {
            if case .space = $0.kind { return true }
            return false
        })?.visualFrame)
        XCTAssertGreaterThan(spaceFrame.minY, bFrame.maxY)

        let engine = TextPredictionEngine()
        grid.letterPriorProvider = { engine.nextLetterPrior(forPrefix: $0) }
        grid.wordEndProbabilityProvider = { engine.wordEndProbability(forPrefix: $0) }

        let belowB = CGPoint(x: bFrame.midX, y: bFrame.maxY + 1.0)
        let belowN = CGPoint(x: nFrame.minX + 6.0, y: nFrame.maxY + 1.5)
        grid.activeWordPrefix = "this"
        XCTAssertEqual(grid.keyKind(at: belowB), .space(isRightHalf: false), "'this' + gap above space must type space")
        grid.activeWordPrefix = "to"
        let belowBNSeam = CGPoint(x: bFrame.midX + 14.0, y: bFrame.maxY + 1.5)  // trace #121: (289,161)
        XCTAssertEqual(grid.keyKind(at: belowBNSeam), .space(isRightHalf: false), "'to' + gap above space must type space")

        // An already-broken word ("rhis" after a mis-hit) is better ended than extended with a junk letter.
        engine.cacheLetterPriorCompletions([], forPrefix: "rhis")
        grid.activeWordPrefix = "rhis"
        XCTAssertEqual(grid.keyKind(at: belowB), .space(isRightHalf: false))

        // A letter that continues a real word stays a letter, and the centre of a keycap is never moved to space.
        // (The lower part of the keycap does compete with space once the word is done: space-aware decoding.)
        grid.activeWordPrefix = "a"
        XCTAssertEqual(grid.keyKind(at: belowN), .character(raw: "n", isTopRowLetter: false))
        grid.activeWordPrefix = "this"
        XCTAssertNotEqual(grid.keyKind(at: CGPoint(x: bFrame.midX, y: bFrame.midY + 4.0)), .space(isRightHalf: false))
        grid.activeWordPrefix = "the"
        XCTAssertEqual(grid.keyKind(at: CGPoint(x: nFrame.midX, y: nFrame.maxY - 4.0)), .character(raw: "n", isTopRowLetter: false),
                       "\"the\" + low n is still \"then\"")
    }

    /// The closed-Duo bottom row puts "." under n and return under m and delete. A thumb landing low on m mid-sentence
    /// typed a line break ("pick ⏎E up" for "pick me up"), and a sentence's last "." landing a little high typed "n"
    /// ("forgotn"). The top edges of return and "." weigh the letters against the key by how finished the word looks;
    /// the middle of either key always types it. docs/research/short-word-correction.md.
    func testBottomRightKeysAgainstTheLettersAbove() throws {
        let grid = TypingReplayTests.makeLiveGrid()
        let engine = TextPredictionEngine()
        grid.letterPriorProvider = { engine.nextLetterPrior(forPrefix: $0) }
        grid.wordEndProbabilityProvider = { engine.wordEndProbability(forPrefix: $0) }
        func frame(_ match: (NativeKeyKind) -> Bool) throws -> CGRect {
            try XCTUnwrap(grid.renderedKeyFrames.first(where: { match($0.kind) })?.visualFrame)
        }
        let m = try frame { $0 == .character(raw: "m", isTopRowLetter: false) }
        let n = try frame { $0 == .character(raw: "n", isTopRowLetter: false) }
        let period = try frame { $0 == .character(raw: ".", isTopRowLetter: false) }
        let ret = try frame { if case .returnKey = $0 { return true }; return false }
        XCTAssertGreaterThan(ret.minY, m.maxY)

        // Low on m, on return's top edge, at the start of a word: m.
        let returnTop = CGPoint(x: m.midX, y: ret.minY + 4)
        grid.activeWordPrefix = ""
        XCTAssertEqual(grid.keyKind(at: returnTop), .character(raw: "m", isTopRowLetter: false))
        grid.activeWordPrefix = "ho"
        XCTAssertEqual(grid.keyKind(at: returnTop), .character(raw: "m", isTopRowLetter: false), "\"ho\" + low m is \"hom…\"")
        // The middle of the return key is always a return.
        for prefix in ["", "ho", "thanks"] {
            grid.activeWordPrefix = prefix
            XCTAssertEqual(grid.keyKind(at: CGPoint(x: m.midX, y: ret.midY)), .returnKey)
            XCTAssertEqual(grid.keyKind(at: CGPoint(x: ret.midX, y: ret.midY)), .returnKey)
        }

        // On the top edge of "." after a finished word: the period. Mid-word: n.
        let periodTop = CGPoint(x: n.midX, y: period.minY + 3)
        grid.activeWordPrefix = "soon"
        XCTAssertEqual(grid.keyKind(at: periodTop), .character(raw: ".", isTopRowLetter: false))
        grid.activeWordPrefix = "buildi"
        XCTAssertEqual(grid.keyKind(at: periodTop), .character(raw: "n", isTopRowLetter: false))
        // A broken word mid-typing ("mvi" for "movi…"): the space floors would end it with "." ("mvi.g", wave 2's
        // live benchmark); the "." rule has its own, much lower, end probability for non-words.
        grid.periodEndProbabilityProvider = {
            engine.wordEndProbability(forPrefix: $0, misspelledEnd: TextPredictionEngine.periodEndMisspelled)
        }
        engine.cacheLetterPriorCompletions([], forPrefix: "mvi")
        grid.activeWordPrefix = "mvi"
        XCTAssertEqual(grid.keyKind(at: periodTop), .character(raw: "n", isTopRowLetter: false), "\"mvi\" + high \".\" is n")
        grid.activeWordPrefix = "soon"
        XCTAssertEqual(grid.keyKind(at: periodTop), .character(raw: ".", isTopRowLetter: false))
        XCTAssertEqual(grid.keyKind(at: CGPoint(x: period.midX, y: period.midY)), .character(raw: ".", isTopRowLetter: false))
    }

    /// Device trace: after the broken word "rhisbfe" a tap 0.5pt left of 'e' (inside the top row) was moved
    /// down a row to 's'. A tap inside a row never jumps rows, and a broken word gives no override at all;
    /// taps in the gap BETWEEN rows may still move to the likely row ("no" + gap -> 'w').
    func testKeyResolutionNeverJumpsRowsOrTrustsBrokenWords() throws {
        let grid = NativeKeyboardGridView(frame: CGRect(x: 0, y: 0, width: 452, height: 220))
        grid.page = .letters
        grid.showNumberRow = false
        grid.layoutIfNeeded()

        func frame(_ ch: String) throws -> CGRect {
            try XCTUnwrap(grid.renderedKeyFrames.first(where: {
                if case .character(ch, _) = $0.kind { return true }
                return false
            })?.visualFrame)
        }
        let eFrame = try frame("e")
        let wFrame = try frame("w")
        let seamTap = CGPoint(x: eFrame.minX - 1.0, y: eFrame.midY + 6.0)

        // 1. Broken word: the real engine has no signal, so the tap stays on the key it hit.
        let engine = TextPredictionEngine()
        engine.cacheLetterPriorCompletions([], forPrefix: "rhis")
        XCTAssertTrue(engine.nextLetterPrior(forPrefix: "rhisbfe").isEmpty, "A dead prefix must give no next-letter prior")
        grid.letterPriorProvider = { engine.nextLetterPrior(forPrefix: $0) }
        grid.wordEndProbabilityProvider = { engine.wordEndProbability(forPrefix: $0) }
        grid.activeWordPrefix = "rhisbfe"
        let hit = grid.keyKind(at: seamTap)
        XCTAssertTrue(hit == .character(raw: "e", isTopRowLetter: true) || hit == .character(raw: "w", isTopRowLetter: true),
                      "Got \(String(describing: hit))")

        // 2. Even a prior that strongly wants 's' cannot pull a top-row tap down a row.
        grid.letterPriorProvider = { _ in ["s": 1.0] }
        grid.activeWordPrefix = "fe"
        let pulled = grid.keyKind(at: seamTap)
        XCTAssertNotEqual(pulled, .character(raw: "s", isTopRowLetter: false))
        XCTAssertNotEqual(pulled, .character(raw: "d", isTopRowLetter: false))

        // 3. A tap in the gap between rows may still go to the likely letter in the next row ("no" + gap -> w).
        let aFrame = try frame("a")
        grid.letterPriorProvider = { _ in ["w": 0.7, "t": 0.2, "n": 0.1] }
        grid.activeWordPrefix = "no"
        let gapTap = CGPoint(x: aFrame.midX + 4.0, y: (wFrame.maxY + aFrame.minY) / 2.0 + 1.0)
        XCTAssertEqual(grid.keyKind(at: gapTap), .character(raw: "w", isTopRowLetter: true))
    }

    /// Device report: the dictation waveform did not react to speech in WebView mode. The level is now relative to
    /// the microphone's own noise floor and speaking level, so quiet and loud mics both fill the bars.
    func testSilenceWatchEndsDictationAfterSpeechThenQuiet() {
        var watch = SilenceWatch()
        let t0 = Date()
        func feed(_ db: Float, _ seconds: TimeInterval) -> Bool {
            watch.record(decibels: db, floorDecibels: -55, at: t0.addingTimeInterval(seconds),
                         silenceTimeout: 8, noSpeechTimeout: 20)
        }
        XCTAssertFalse(feed(-55, 0))      // room noise
        XCTAssertFalse(feed(-25, 1))      // speech
        XCTAssertFalse(feed(-54, 5))      // short pause: keep listening
        XCTAssertFalse(feed(-30, 6))      // speaking again
        XCTAssertFalse(feed(-55, 13.9))
        XCTAssertTrue(feed(-55, 14.1))    // 8 s after the last word
        XCTAssertFalse(feed(-55, 30), "fires only once")

        var silent = SilenceWatch()
        XCTAssertFalse(silent.record(decibels: -58, floorDecibels: -60, at: t0, silenceTimeout: 8, noSpeechTimeout: 20))
        XCTAssertFalse(silent.record(decibels: -58, floorDecibels: -60, at: t0.addingTimeInterval(19), silenceTimeout: 8, noSpeechTimeout: 20))
        XCTAssertTrue(silent.record(decibels: -58, floorDecibels: -60, at: t0.addingTimeInterval(20), silenceTimeout: 8, noSpeechTimeout: 20),
                      "never spoke: give up after the no-speech timeout")
    }

    func testMicLevelNormalizerAdaptsToQuietAndLoudMicrophones() {
        for (silence, speech) in [(Float(-75), Float(-48)), (-55, -22)] {
            var n = MicLevelNormalizer()
            var silentLevel: Float = 0
            for _ in 0..<60 { silentLevel = n.level(forDecibels: silence) }
            var speechLevel: Float = 0
            for _ in 0..<6 { speechLevel = n.level(forDecibels: speech) }
            XCTAssertLessThan(silentLevel, 0.25, "Silence stays near the baseline (mic \(silence) dB)")
            XCTAssertGreaterThan(speechLevel, 0.6, "Speech fills the bars (mic speech \(speech) dB)")
        }
        var n = MicLevelNormalizer()
        XCTAssertEqual(n.level(forDecibels: -.infinity), 0.12, accuracy: 0.001)
        XCTAssertLessThanOrEqual(n.level(forDecibels: 0), 1.0)
    }

    /// iOS drops keyboard-extension touches that land on fully transparent pixels (the gaps between keycaps)
    /// before they reach the process. The grid surface must never be fully transparent.
    func testKeyGridSurfaceIsNeverFullyTransparent() throws {
        let grid = NativeKeyboardGridView(frame: CGRect(x: 0, y: 0, width: 452, height: 220))
        var alpha: CGFloat = 0
        XCTAssertTrue(try XCTUnwrap(grid.backgroundColor).getWhite(nil, alpha: &alpha))
        XCTAssertGreaterThan(alpha, 0.0, "Fully transparent gaps silently drop fast taps on device")
        XCTAssertLessThanOrEqual(alpha, 0.02, "Touch surface must stay visually invisible")
        XCTAssertFalse(grid.isHidden)
        XCTAssertGreaterThan(grid.alpha, 0.0)
    }

    func testTapAwareEditCostUsesRealTouchPositions() throws {
        let grid = NativeKeyboardGridView(frame: CGRect(x: 0, y: 0, width: 452, height: 220))
        grid.page = .letters
        grid.showNumberRow = false
        grid.layoutIfNeeded()

        func frame(_ ch: String) throws -> CGRect {
            try XCTUnwrap(grid.renderedKeyFrames.first(where: {
                if case .character(ch, _) = $0.kind { return true }
                return false
            })?.visualFrame)
        }
        let uFrame = try frame("u")
        let iFrame = try frame("i")
        let uiBoundary = (uFrame.maxX + iFrame.minX) / 2.0
        let base = try ["t", "y"].map { ch -> [Character: Double] in
            let f = try frame(ch)
            return grid.letterLogLikelihoods(at: CGPoint(x: f.midX, y: f.midY))
        }
        let seamTap = grid.letterLogLikelihoods(at: CGPoint(x: uiBoundary - 3.0, y: uFrame.midY))
        let centerTap = grid.letterLogLikelihoods(at: CGPoint(x: uFrame.midX, y: uFrame.midY))

        let engine = TextPredictionEngine()
        let seamCost = engine.qwertyEditCost(from: "tyu", to: "tyi", taps: base + [seamTap])
        let centerCost = engine.qwertyEditCost(from: "tyu", to: "tyi", taps: base + [centerTap])
        XCTAssertLessThan(seamCost, 0.4, "u->i on the u|i seam must be nearly free")
        XCTAssertGreaterThan(centerCost, 1.0, "u->i for a dead-center 'u' tap must be expensive")
        XCTAssertLessThan(seamCost, engine.qwertyEditCost(from: "tyu", to: "tyi"))
    }

    func testTouchStolenByAncestorRecognizerIsSalvagedButSwipesAreNot() throws {
        let host = UIView(frame: CGRect(x: 0, y: 0, width: 466, height: 220))
        let grid = NativeKeyboardGridView(frame: host.bounds)
        host.addSubview(grid)
        grid.page = .letters
        grid.showNumberRow = false
        grid.layoutIfNeeded()

        let stealer = StuckRecognizer()
        host.addGestureRecognizer(stealer)

        var events: [String] = []
        grid.onCharacterCommit = { text, _ in events.append(text) }
        grid.onSpaceTap = { events.append("space") }

        let mFrame = try XCTUnwrap(grid.renderedKeyFrames.first(where: {
            if case .character("m", _) = $0.kind { return true }
            return false
        })?.visualFrame)
        let spaceFrame = try XCTUnwrap(grid.renderedKeyFrames.first(where: { $0.kind == .space(isRightHalf: false) })?.visualFrame)

        // 1. Stationary taps claimed by an active ancestor recognizer are real keystrokes.
        let tM = TestTouch(point: CGPoint(x: mFrame.midX, y: mFrame.midY), timestamp: 1.0)
        grid.touchesBegan([tM], with: nil)
        tM.fakePhase = .cancelled
        grid.touchesCancelled([tM], with: nil)

        let tSpace = TestTouch(point: CGPoint(x: spaceFrame.midX, y: spaceFrame.midY), timestamp: 1.1)
        grid.touchesBegan([tSpace], with: nil)
        tSpace.fakePhase = .cancelled
        grid.touchesCancelled([tSpace], with: nil)
        XCTAssertEqual(events, ["m", "space"])

        // 2. A swipe (e.g. the home gesture from the bottom row) that a recognizer claims is NOT typed.
        events.removeAll()
        let tSwipe = TestTouch(point: CGPoint(x: spaceFrame.midX, y: spaceFrame.midY), timestamp: 2.0)
        grid.touchesBegan([tSwipe], with: nil)
        tSwipe.fakePoint = CGPoint(x: spaceFrame.midX, y: spaceFrame.midY - 40)
        tSwipe.fakePhase = .cancelled
        grid.touchesCancelled([tSwipe], with: nil)
        XCTAssertTrue(events.isEmpty)

        // 3. Bare UIKit cancels (no recognizer claimed the touch, e.g. palm rejection) stay dropped.
        stealer.forcedState = .possible
        let tPalm = TestTouch(point: CGPoint(x: mFrame.midX, y: mFrame.midY), timestamp: 3.0)
        grid.touchesBegan([tPalm], with: nil)
        tPalm.fakePhase = .cancelled
        grid.touchesCancelled([tPalm], with: nil)
        XCTAssertTrue(events.isEmpty)
    }

    // MARK: - Press-and-Slide (123 / #+= / Shift)

    private final class TextBox { var text = "" }

    /// Grid + view model wired exactly like `KeyboardViewController` (model is authoritative, grid synced back).
    private func makeSlideRig(_ box: TextBox) -> (NativeKeyboardGridView, KeyboardViewModel) {
        let vm = makeViewModel(
            buffer: { box.text },
            insert: { box.text.append($0) },
            delete: { if !box.text.isEmpty { box.text.removeLast() } }
        )
        vm.refreshState(hasFullAccess: true, needsInputModeSwitchKey: false, traits: FieldTraits(autocapitalizationType: .none))
        let grid = NativeKeyboardGridView(frame: CGRect(x: 0, y: 0, width: 466, height: 220))
        grid.showNumberRow = false
        grid.page = vm.page
        grid.shiftState = vm.shiftState
        grid.layoutIfNeeded()
        vm.onGridStateChanged = { [weak grid, weak vm] in
            guard let grid, let vm else { return }
            grid.page = vm.page
            grid.shiftState = vm.shiftState
        }
        grid.onCharacterCommit = { [weak vm] text, fromLongPress in vm?.handleCharacterTap(text, fromLongPress: fromLongPress) }
        grid.onShiftTap = { [weak vm] in vm?.handleShiftTap() }
        grid.onRestoreShiftState = { [weak vm] state in vm?.restoreShiftState(state) }
        grid.onToggleNumberPage = { [weak vm] in vm?.toggleNumberPage() }
        grid.onToggleSymbolPage = { [weak vm] in vm?.toggleSymbolPage() }
        grid.onSpaceTap = { [weak vm] in vm?.handleSpaceTap() }
        return (grid, vm)
    }

    private func center(of kind: NativeKeyKind, in grid: NativeKeyboardGridView) throws -> CGPoint {
        let frame = try XCTUnwrap(grid.renderedKeyFrames.first(where: { $0.kind == kind })?.visualFrame, "missing \(kind)")
        return CGPoint(x: frame.midX, y: frame.midY)
    }

    private func center(ofCharacter ch: String, in grid: NativeKeyboardGridView) throws -> CGPoint {
        let frame = try XCTUnwrap(grid.renderedKeyFrames.first(where: {
            if case .character(ch, _) = $0.kind { return true }
            return false
        })?.visualFrame, "missing key \(ch)")
        return CGPoint(x: frame.midX, y: frame.midY)
    }

    private func slide(_ touch: TestTouch, to point: CGPoint, on grid: NativeKeyboardGridView) {
        touch.fakePoint = point
        touch.fakePhase = .moved
        grid.touchesMoved([touch], with: nil)
    }

    private func lift(_ touch: TestTouch, on grid: NativeKeyboardGridView) {
        touch.fakePhase = .ended
        grid.touchesEnded([touch], with: nil)
    }

    func testPressAndSlideFrom123TypesCharacterAndReturnsToLetters() throws {
        let box = TextBox()
        let (grid, vm) = makeSlideRig(box)

        // Touch-down on 123 switches to the numbers page immediately (before lift).
        let t = TestTouch(point: try center(of: .pageToggle, in: grid), timestamp: 1.0)
        grid.touchesBegan([t], with: nil)
        XCTAssertEqual(vm.page, .numbers)
        XCTAssertEqual(grid.page, .numbers)
        XCTAssertNotNil(grid.renderedKeyFrames.first(where: { $0.kind == .character(raw: "5", isTopRowLetter: false) }))

        // Slide onto "5" and lift: types "5" and returns to letters.
        slide(t, to: try center(ofCharacter: "5", in: grid), on: grid)
        lift(t, on: grid)
        XCTAssertEqual(box.text, "5")
        XCTAssertEqual(vm.page, .letters)
        XCTAssertEqual(grid.page, .letters)

        // 123 -> slide over #+= (flips to symbols) -> "%" -> lift: types "%" and returns to letters.
        let t2 = TestTouch(point: try center(of: .pageToggle, in: grid), timestamp: 2.0)
        grid.touchesBegan([t2], with: nil)
        XCTAssertEqual(vm.page, .numbers)
        slide(t2, to: try center(of: .symbolToggle, in: grid), on: grid)
        XCTAssertEqual(vm.page, .symbols)
        XCTAssertEqual(grid.page, .symbols)
        slide(t2, to: try center(ofCharacter: "%", in: grid), on: grid)
        lift(t2, on: grid)
        XCTAssertEqual(box.text, "5%")
        XCTAssertEqual(vm.page, .letters)

        // Slide off 123 onto a number and back onto ABC, then lift: nothing typed, back to letters.
        let t3 = TestTouch(point: try center(of: .pageToggle, in: grid), timestamp: 3.0)
        grid.touchesBegan([t3], with: nil)
        let abc = try center(of: .pageToggle, in: grid)
        slide(t3, to: try center(ofCharacter: "8", in: grid), on: grid)
        slide(t3, to: abc, on: grid)
        lift(t3, on: grid)
        XCTAssertEqual(box.text, "5%")
        XCTAssertEqual(vm.page, .letters)
        XCTAssertEqual(grid.page, .letters)
    }

    func testTapping123StaysOnNumbersUntilSpaceOrApostrophe() throws {
        let box = TextBox()
        let (grid, vm) = makeSlideRig(box)

        func tap(_ point: CGPoint, at time: TimeInterval) {
            let touch = TestTouch(point: point, timestamp: time)
            grid.touchesBegan([touch], with: nil)
            lift(touch, on: grid)
        }

        // Plain tap on 123: stays on numbers after lift.
        tap(try center(of: .pageToggle, in: grid), at: 1.0)
        XCTAssertEqual(vm.page, .numbers)
        XCTAssertEqual(grid.page, .numbers)

        // Digits and ordinary punctuation keep the numbers page; space returns to letters.
        tap(try center(ofCharacter: "4", in: grid), at: 1.2)
        tap(try center(ofCharacter: "2", in: grid), at: 1.4)
        XCTAssertEqual(vm.page, .numbers)
        tap(try center(of: .space(isRightHalf: false), in: grid), at: 1.6)
        XCTAssertEqual(box.text, "42 ")
        XCTAssertEqual(vm.page, .letters)
        XCTAssertEqual(grid.page, .letters)

        // Tapping 123 then ABC (two plain taps) goes numbers -> letters.
        tap(try center(of: .pageToggle, in: grid), at: 2.0)
        XCTAssertEqual(vm.page, .numbers)
        tap(try center(of: .pageToggle, in: grid), at: 2.5)
        XCTAssertEqual(vm.page, .letters)

        // An apostrophe on the numbers page returns to letters immediately.
        tap(try center(of: .pageToggle, in: grid), at: 3.0)
        tap(try center(ofCharacter: "'", in: grid), at: 3.2)
        XCTAssertEqual(box.text, "42 '")
        XCTAssertEqual(vm.page, .letters)
        XCTAssertEqual(grid.page, .letters)
    }

    func testShiftPressAndSlideTypesOneUppercaseLetterAndRestoresShift() throws {
        let box = TextBox()
        let (grid, vm) = makeSlideRig(box)
        XCTAssertEqual(vm.shiftState, .lowercase)

        // Shift acts on touch-down, so the slid-onto letter is uppercase.
        let t = TestTouch(point: try center(of: .shift, in: grid), timestamp: 1.0)
        grid.touchesBegan([t], with: nil)
        XCTAssertEqual(vm.shiftState, .shifted)
        XCTAssertEqual(grid.shiftState, .shifted)
        slide(t, to: try center(ofCharacter: "a", in: grid), on: grid)
        lift(t, on: grid)
        XCTAssertEqual(box.text, "A")
        XCTAssertEqual(vm.shiftState, .lowercase)
        XCTAssertEqual(grid.shiftState, .lowercase)

        // Plain shift tap (no slide) still arms shift for the next letter.
        Thread.sleep(forTimeInterval: 0.4) // outside the double-tap caps-lock window
        let t2 = TestTouch(point: try center(of: .shift, in: grid), timestamp: 2.0)
        grid.touchesBegan([t2], with: nil)
        lift(t2, on: grid)
        XCTAssertEqual(vm.shiftState, .shifted)
        let tb = TestTouch(point: try center(ofCharacter: "b", in: grid), timestamp: 2.2)
        grid.touchesBegan([tb], with: nil)
        lift(tb, on: grid)
        XCTAssertEqual(box.text, "AB")
        XCTAssertEqual(vm.shiftState, .lowercase)

        // From caps lock, a shift slide types a lowercase letter and caps lock comes back.
        Thread.sleep(forTimeInterval: 0.4)
        vm.handleShiftTap()
        vm.handleShiftTap()
        XCTAssertEqual(vm.shiftState, .capsLock)
        Thread.sleep(forTimeInterval: 0.4)
        let t3 = TestTouch(point: try center(of: .shift, in: grid), timestamp: 3.0)
        grid.touchesBegan([t3], with: nil)
        XCTAssertEqual(vm.shiftState, .lowercase)
        slide(t3, to: try center(ofCharacter: "c", in: grid), on: grid)
        lift(t3, on: grid)
        XCTAssertEqual(box.text, "ABc")
        XCTAssertEqual(vm.shiftState, .capsLock)
    }

    func testHolding123WhileSecondFingerTypesReturnsToLettersOnRelease() throws {
        let box = TextBox()
        let (grid, vm) = makeSlideRig(box)

        let t123 = TestTouch(point: try center(of: .pageToggle, in: grid), timestamp: 1.0)
        grid.touchesBegan([t123], with: nil)
        XCTAssertEqual(vm.page, .numbers)

        // Second finger taps "5" while 123 is held: typed immediately, page stays numbers while held.
        let t5 = TestTouch(point: try center(ofCharacter: "5", in: grid), timestamp: 1.1)
        grid.touchesBegan([t5], with: nil)
        lift(t5, on: grid)
        XCTAssertEqual(box.text, "5")
        XCTAssertEqual(vm.page, .numbers)

        let t7 = TestTouch(point: try center(ofCharacter: "7", in: grid), timestamp: 1.2)
        grid.touchesBegan([t7], with: nil)
        lift(t7, on: grid)
        XCTAssertEqual(box.text, "57")

        // Releasing 123 returns to letters.
        lift(t123, on: grid)
        XCTAssertEqual(vm.page, .letters)
        XCTAssertEqual(grid.page, .letters)

        // Letter rollover still works on the restored letters layout.
        let tH = TestTouch(point: try center(ofCharacter: "h", in: grid), timestamp: 2.0)
        grid.touchesBegan([tH], with: nil)
        let tI = TestTouch(point: try center(ofCharacter: "i", in: grid), timestamp: 2.05)
        grid.touchesBegan([tI], with: nil)
        lift(tH, on: grid)
        lift(tI, on: grid)
        XCTAssertEqual(box.text, "57hi")
    }

    private final class StuckRecognizer: UIGestureRecognizer {
        var forcedState: UIGestureRecognizer.State = .began
        override var state: UIGestureRecognizer.State {
            get { forcedState }
            set { forcedState = newValue }
        }
    }

    func testStaleProxyContextSkipsDestructiveAutocorrectAndBlocksHyphenCorruption() {
        // 1a. A host that is only behind: the user typed "whst", the host still reports "whs". Edits are applied in
        //     order (UITextDocumentProxy), so deleting the four letters the keyboard typed is still exactly right:
        //     the correction lands (docs/research/multi-word-autocorrect.md, Stage 1; it used to be skipped).
        var text = ""
        var shown = ""
        let vm = KeyboardViewModel()
        vm.insertTextHandler = { text.append($0) }
        vm.deleteBackwardHandler = { if !text.isEmpty { text.removeLast() } }
        vm.documentContextBeforeInputProvider = { shown }
        vm.documentContextAfterInputProvider = { "" }
        vm.hasTextProvider = { true }
        vm.refreshState(hasFullAccess: true, needsInputModeSwitchKey: false, traits: FieldTraits(autocapitalizationType: .none))
        for ch in "whst" {
            shown = text // the host shows everything but the latest key
            vm.handleCharacterTap(String(ch))
        }
        vm.handleSpaceTap()
        XCTAssertEqual(text, "what ", "A lagging host still gets the correction, applied to the right characters")

        // 1b. A host whose text really differs from what the keyboard typed (another edit): never delete blind,
        //     on Space, punctuation or Return.
        var deletedCount = 0
        var inserted: [String] = []
        let vm1 = KeyboardViewModel()
        vm1.insertTextHandler = { inserted.append($0) }
        vm1.deleteBackwardHandler = { deletedCount += 1 }
        var reads = 0
        vm1.documentContextBeforeInputProvider = { reads += 1; return "edit\(reads) " } // never anything the keyboard typed
        vm1.documentContextAfterInputProvider = { "" }
        vm1.hasTextProvider = { true }
        vm1.refreshState(hasFullAccess: true, needsInputModeSwitchKey: false, traits: FieldTraits(autocapitalizationType: .none))
        for ch in "whst" {
            vm1.handleCharacterTap(String(ch))
        }
        vm1.handleSpaceTap()
        XCTAssertEqual(deletedCount, 0, "A diverged host must never trigger destructive deleteBackward() on Space")
        XCTAssertEqual(inserted.last, " ", "Space must still insert cleanly")

        for ch in "helo" {
            vm1.handleCharacterTap(String(ch))
        }
        vm1.handleCharacterTap(".")
        XCTAssertEqual(deletedCount, 0, "A diverged host must never trigger destructive deleteBackward() on punctuation")
        XCTAssertEqual(inserted.last, ".")

        for ch in "teh" {
            vm1.handleCharacterTap(String(ch))
        }
        vm1.handleReturnTap()
        XCTAssertEqual(deletedCount, 0, "A diverged host must never trigger destructive deleteBackward() on Return")
        XCTAssertEqual(inserted.last, "\n")

        // 2. Bogus hyphenated UITextChecker guess ("howit" -> "how-it") must never autocorrect
        var buffer = ""
        let vm2 = makeViewModel(buffer: { buffer }, insert: { buffer.append($0) }, delete: { if !buffer.isEmpty { buffer.removeLast() } })
        vm2.refreshState(hasFullAccess: true, needsInputModeSwitchKey: false, traits: FieldTraits(autocapitalizationType: .none))
        for ch in "howit" {
            vm2.handleCharacterTap(String(ch))
        }
        vm2.handleSpaceTap()
        XCTAssertFalse(buffer.contains("-"), "Missed-space word 'howit' must never autocorrect to hyphenated 'how-it', got '\(buffer)'")
    }

    func testDeferredRebuildPreservesInFlightTouch() throws {
        let grid = NativeKeyboardGridView(frame: CGRect(x: 0, y: 0, width: 466, height: 220))
        grid.page = .letters
        grid.layoutIfNeeded()

        var typed = ""
        grid.onCharacterCommit = { text, _ in typed.append(text) }

        let aFrame = try XCTUnwrap(grid.renderedKeyFrames.first(where: {
            if case .character("a", _) = $0.kind { return true }
            return false
        })?.visualFrame)

        let touch = TestTouch(point: CGPoint(x: aFrame.midX, y: aFrame.midY), timestamp: 1.0)
        grid.touchesBegan([touch], with: nil)

        // Trigger a layout rebuild while finger is down (e.g. slight bounds change or page flip)
        grid.page = .numbers
        grid.rebuildKeys()

        // Lifting the finger must STILL commit 'a', and only then flush the pending rebuild to .numbers!
        touch.fakePhase = .ended
        grid.touchesEnded([touch], with: nil)

        XCTAssertEqual(typed, "a", "In-flight touch must never be discarded by a mid-touch rebuild")
        XCTAssertTrue(grid.renderedKeyFrames.contains(where: {
            if case .character("1", _) = $0.kind { return true }
            return false
        }), "Deferred rebuild must flush immediately after active touches finish")
    }

    // MARK: - Native Layout Metrics (measured on the iOS 27.3 simulator, docs/native-keyboard-measurements.md)

    func testLayoutMetricsMatchNativeKeyboardPerWidthClass() {
        // iPhone 17 (402pt): 33.5x43 keys, gap 6, row pitch 54, 6.5pt margins, keyboard top at 546 of 874.
        let phone = KeyboardLayoutMetrics.resolve(width: 402, showNumberRow: false, splitEnabled: true)
        XCTAssertEqual(phone.widthClass, .compactPhone)
        XCTAssertEqual(phone.keyWidth, 33.5, accuracy: 0.5)
        XCTAssertEqual(phone.keyHeight, 43, accuracy: 0.5)
        XCTAssertEqual(phone.keyGap, 6, accuracy: 0.5)
        XCTAssertEqual(phone.rowPitch, 54, accuracy: 0.5)
        XCTAssertEqual(phone.sideMargin, 6.5, accuracy: 0.5)
        XCTAssertEqual(phone.shiftWidth, 45.5, accuracy: 0.5)
        XCTAssertEqual(phone.visibleKeyboardHeight, 799 - 546, accuracy: 0.5)

        // iPhone 18 Pro Max (440pt): 37.3x45 keys, row pitch 56, shift 50, keyboard 609 -> 881.
        let proMax = KeyboardLayoutMetrics.resolve(width: 440, showNumberRow: false, splitEnabled: true)
        XCTAssertEqual(proMax.widthClass, .largePhone)
        XCTAssertEqual(proMax.keyWidth, 37.33, accuracy: 0.5)
        XCTAssertEqual(proMax.keyHeight, 45, accuracy: 0.5)
        XCTAssertEqual(proMax.rowPitch, 56, accuracy: 0.5)
        XCTAssertEqual(proMax.shiftWidth, 50.0, accuracy: 0.5)
        XCTAssertEqual(proMax.topToFirstRow, 52, accuracy: 0.5)
        XCTAssertEqual(proMax.visibleKeyboardHeight, 881 - 609, accuracy: 0.5)

        // iPhone Duo closed (466pt screen, 452pt extension view at x=7): 37.5x45 keys, pitch 43.5,
        // margin 18.5 on screen, row pitch 56, 52pt top -> row 1, keyboard 374 -> 646.
        let closed = KeyboardLayoutMetrics.resolve(width: 452, showNumberRow: false, splitEnabled: true)
        XCTAssertEqual(closed.widthClass, .foldClosed)
        XCTAssertEqual(closed.keyWidth, 37.5, accuracy: 0.5)
        XCTAssertEqual(closed.keyHeight, 45, accuracy: 0.5)
        XCTAssertEqual(closed.keyPitch, 43.5, accuracy: 0.5)
        XCTAssertEqual(closed.rowPitch, 56, accuracy: 0.5)
        XCTAssertEqual(closed.sideMargin + 7, 18.5, accuracy: 0.5)
        XCTAssertEqual(closed.shiftWidth, 50.5, accuracy: 0.5)
        XCTAssertEqual(closed.topToFirstRow, 52, accuracy: 0.5)
        XCTAssertEqual(closed.visibleKeyboardHeight, 646 - 374, accuracy: 0.5)
        XCTAssertEqual(closed.platterTopPadding + closed.suggestionCenterY, 25, accuracy: 0.5,
                       "Suggestion hairlines are centred 25pt below the keyboard top (native 387–411)")

        // iPhone Duo unfolded (951pt screen, 800pt extension view at x=75.5): split, 47x38.67 keys,
        // pitch 57, row pitch 51.78, side margin 85 on screen, 50pt top -> row 1, keyboard 405 -> 653.
        let open = KeyboardLayoutMetrics.resolve(width: 800, showNumberRow: false, splitEnabled: true)
        XCTAssertEqual(open.widthClass, .wideSplit)
        XCTAssertEqual(open.keyWidth, 47, accuracy: 0.5)
        XCTAssertEqual(open.keyHeight, 38.67, accuracy: 0.5)
        XCTAssertEqual(open.keyPitch, 57, accuracy: 0.5)
        XCTAssertEqual(open.rowPitch, 51.78, accuracy: 0.5)
        XCTAssertEqual(open.sideMargin + 75.5, 85, accuracy: 0.5)
        XCTAssertEqual(open.shiftWidth, 64, accuracy: 0.5)
        XCTAssertEqual(open.splitPageKeyWidth, 67.7, accuracy: 0.5)
        XCTAssertEqual(open.splitUtilityKeyWidth, 41.7, accuracy: 0.5)
        XCTAssertEqual(open.topToFirstRow, 50, accuracy: 0.5)
        XCTAssertEqual(open.visibleKeyboardHeight, 653 - 405, accuracy: 0.5)

        // Unfolded is ~24pt SHORTER than closed, like Apple's (not proportionally taller).
        XCTAssertLessThan(open.totalHeight, closed.totalHeight - 20)

        // Split off -> Apple's full-size landscape keyboard: keys across the width (69pt), the split's key height.
        let merged = KeyboardLayoutMetrics.resolve(width: 800, showNumberRow: false, splitEnabled: false)
        XCTAssertEqual(merged.widthClass, .wideMerged)
        XCTAssertEqual(merged.keyWidth, 69, accuracy: 0.5)
        XCTAssertEqual(merged.totalHeight, open.totalHeight, accuracy: 0.01)

        // The optional number row adds exactly one slim row + gutter.
        let closedNum = KeyboardLayoutMetrics.resolve(width: 452, showNumberRow: true, splitEnabled: true)
        XCTAssertEqual(closedNum.totalHeight - closed.totalHeight, closed.numberRowKeyHeight + closed.rowGap, accuracy: 0.01)
    }

    /// The iPhone Duo host draws less platter above a re-presented third-party keyboard; the bar grows
    /// by exactly that amount so the visible keyboard top stays on Apple's (374 closed / 404.33 open).
    func testPlatterShortfallKeepsVisibleKeyboardTopNative() {
        for (width, presentation, strip) in [
            (CGFloat(452), KeyboardLayoutMetrics.HostPresentation.fresh, CGFloat(12)),
            (452, .cachedHeight, 5),
            (452, .resized, 5),
            (800, .fresh, 12),
            (800, .cachedHeight, 7),
            (800, .resized, 7),
        ] {
            let nominal = KeyboardLayoutMetrics.resolve(width: width, showNumberRow: false, splitEnabled: true)
            let m = KeyboardLayoutMetrics.resolve(width: width, showNumberRow: false, splitEnabled: true,
                                                  hostPresentation: presentation)
            // Same key grid; only the bar (and the platter padding it assumes) changes.
            XCTAssertEqual(m.gridHeight, nominal.gridHeight, accuracy: 0.01)
            XCTAssertEqual(m.platterTopPadding, strip, accuracy: 0.01, "\(width) \(presentation)")
            XCTAssertEqual(m.visibleKeyboardHeight, nominal.visibleKeyboardHeight, accuracy: 0.01)
            XCTAssertEqual(m.topToFirstRow, nominal.topToFirstRow, accuracy: 0.01)
            XCTAssertEqual(m.platterTopPadding + m.suggestionCenterY,
                           nominal.platterTopPadding + nominal.suggestionCenterY, accuracy: 0.01,
                           "suggestion text stays at the same distance below the keyboard top")
        }
        // Regular iPhones: the host draws 17pt more after another keyboard; the bar gives it back.
        let fresh = KeyboardLayoutMetrics.resolve(width: 402, showNumberRow: false, splitEnabled: true)
        let phone = KeyboardLayoutMetrics.resolve(width: 402, showNumberRow: false, splitEnabled: true,
                                                  hostPresentation: .cachedHeight)
        XCTAssertEqual(phone.visibleKeyboardHeight, fresh.visibleKeyboardHeight, accuracy: 0.01)
        XCTAssertEqual(phone.topToFirstRow, fresh.topToFirstRow, accuracy: 0.01)
    }

    func testRenderedKeyFramesMatchNativeScreenGeometry() throws {
        func frames(width: CGFloat, globe: Bool) -> (grid: NativeKeyboardGridView, top: CGFloat) {
            let m = KeyboardLayoutMetrics.resolve(width: width, showNumberRow: false, splitEnabled: true)
            let grid = NativeKeyboardGridView(frame: CGRect(x: 0, y: 0, width: width, height: m.gridHeight))
            grid.showNumberRow = false
            grid.showGlobeKey = globe
            grid.splitKeyboardEnabled = true
            grid.page = .letters
            grid.layoutIfNeeded()
            return (grid, m.topToFirstRow - m.gridTopInset)
        }
        func frame(_ grid: NativeKeyboardGridView, _ match: (NativeKeyKind) -> Bool) throws -> CGRect {
            try XCTUnwrap(grid.renderedKeyFrames.first(where: { match($0.kind) })?.visualFrame)
        }
        func char(_ ch: String) -> (NativeKeyKind) -> Bool {
            { if case .character(ch, _) = $0 { return true }; return false }
        }

        // Closed Duo, in SCREEN points (view at x=7, keyboard top at 374, grid top = 374 + 52 - 4).
        let (closed, closedGridTop) = frames(width: 452, globe: true)
        let dx: CGFloat = 7
        let dy: CGFloat = 374 + closedGridTop
        let q = try frame(closed, char("q"))
        let a = try frame(closed, char("a"))
        let p = try frame(closed, char("p"))
        XCTAssertEqual(q.minX + dx, 18.67, accuracy: 0.5)
        XCTAssertEqual(q.minY + dy, 426, accuracy: 0.5)
        XCTAssertEqual(p.maxX + dx, 447.67, accuracy: 0.5)
        XCTAssertEqual(a.minX + dx, 40.33, accuracy: 0.5)
        XCTAssertEqual(a.minY + dy, 482, accuracy: 0.5)
        let shift = try frame(closed) { $0 == .shift }
        let delete = try frame(closed) { $0 == .delete }
        XCTAssertEqual(shift.minY + dy, 538, accuracy: 0.5)
        XCTAssertEqual(shift.width, 50.33, accuracy: 0.5)
        XCTAssertEqual(delete.maxX + dx, 447.67, accuracy: 0.5)
        let page = try frame(closed) { $0 == .pageToggle }
        let globe = try frame(closed) { $0 == .globe }
        let space = try frame(closed) { $0 == .space(isRightHalf: false) }
        let ret = try frame(closed) { $0 == .returnKey }
        XCTAssertEqual(page.minY + dy, 594, accuracy: 0.5)
        XCTAssertEqual(page.maxY + dy, 639, accuracy: 0.5)
        // Apple's footprint: 123 and globe are one key wide on the top-row grid (under q, w), space runs to
        // column 5 of the home row, then "." and a wide return (no mic: dictation lives in the bar).
        let period = try frame(closed, char("."))
        XCTAssertEqual(page.minX + dx, 18.67, accuracy: 0.5)
        XCTAssertEqual(page.width, 37.67, accuracy: 0.5)
        XCTAssertEqual(globe.minX + dx, 62, accuracy: 0.5)
        XCTAssertEqual(globe.width, 37.67, accuracy: 0.5)
        XCTAssertEqual(space.minX + dx, 105.33, accuracy: 0.5)
        XCTAssertEqual(space.maxX + dx, 295.25, accuracy: 0.5, "Space ends under b (home-row column 5)")
        XCTAssertEqual(closed.renderedKeyFrames.filter { $0.kind == .mic }.count, 0)
        XCTAssertEqual(period.minX + dx, 301.25, accuracy: 0.5)
        XCTAssertEqual(period.width, 37.67, accuracy: 0.5)
        XCTAssertEqual(period.minY + dy, 594, accuracy: 0.5)
        XCTAssertEqual(ret.minX + dx, 344.75, accuracy: 0.5)
        XCTAssertEqual(ret.maxX + dx, 447.67, accuracy: 0.5)
        XCTAssertEqual(closed.keyKind(at: CGPoint(x: period.midX, y: period.midY)), .character(raw: ".", isTopRowLetter: false))

        // Unfolded split, in SCREEN points (view at x=75.5, keyboard top at 405).
        let (open, openGridTop) = frames(width: 800, globe: true)
        let ox: CGFloat = 75.5
        let oy: CGFloat = 405 + openGridTop
        let oq = try frame(open, char("q"))
        XCTAssertEqual(oq.minX + ox, 85, accuracy: 0.5)
        XCTAssertEqual(oq.minY + oy, 455, accuracy: 0.5)
        XCTAssertEqual(try frame(open, char("y")).minX + ox, 591, accuracy: 0.5)
        XCTAssertEqual(try frame(open, char("a")).minX + ox, 113.67, accuracy: 0.5)
        let gs = open.renderedKeyFrames.filter { if case .character("g", _) = $0.kind { return true }; return false }
            .map(\.visualFrame).sorted { $0.minX < $1.minX }
        XCTAssertEqual(gs.count, 2)
        XCTAssertEqual(gs[1].minX + ox, 562.67, accuracy: 0.5)
        XCTAssertEqual(gs[0].minY + oy, 506.67, accuracy: 0.5)
        XCTAssertEqual(try frame(open) { $0 == .shift }.minY + oy, 558.67, accuracy: 0.5)
        XCTAssertEqual(try frame(open) { $0 == .delete }.minX + ox, 802, accuracy: 0.5)
        XCTAssertEqual(try frame(open) { $0 == .pageToggle }.maxY + oy, 649, accuracy: 0.5)
        XCTAssertEqual(try frame(open) { $0 == .globe }.minX + ox, 162.67, accuracy: 0.5)
        let openReturn = try frame(open) { $0 == .returnKey }
        XCTAssertEqual(openReturn.maxX + ox, 866, accuracy: 0.5)
        XCTAssertEqual(try frame(open) { $0 == .space(isRightHalf: true) }.maxX, openReturn.minX - open.metrics.keyGap, accuracy: 0.5,
                       "Right space reaches the return key (no mic key)")

        // iPhone 17 without a globe (Face ID: the system draws globe/mic in the chin).
        let (phone, _) = frames(width: 402, globe: false)
        XCTAssertEqual(try frame(phone) { $0 == .pageToggle }.width, 92.67, accuracy: 0.5)
        XCTAssertEqual(try frame(phone) { $0 == .space(isRightHalf: false) }.minX, 105.33, accuracy: 0.5)
        XCTAssertEqual(try frame(phone) { $0 == .space(isRightHalf: false) }.maxX,
                       try frame(phone) { $0 == .returnKey }.minX - phone.metrics.keyGap, accuracy: 0.5)
        XCTAssertEqual(phone.renderedKeyFrames.filter { $0.kind == .globe }.count, 0)
    }

    func testPeriodKeyTopEdgeMidWordTypesTheLetterAbove() throws {
        let m = KeyboardLayoutMetrics.resolve(width: 452, showNumberRow: false, splitEnabled: true)
        let grid = NativeKeyboardGridView(frame: CGRect(x: 0, y: 0, width: 452, height: m.gridHeight))
        grid.showNumberRow = false
        grid.showGlobeKey = true
        grid.page = .letters
        grid.touchModel = TouchModelStore(defaults: nil)
        grid.layoutIfNeeded()
        let periodKind = NativeKeyKind.character(raw: ".", isTopRowLetter: false)
        let period = try XCTUnwrap(grid.renderedKeyFrames.first { $0.kind == periodKind }?.visualFrame)
        let n = try XCTUnwrap(grid.renderedKeyFrames.first { $0.kind.letter == "n" }?.visualFrame)
        XCTAssertEqual(period.midX, n.midX, accuracy: 0.5, "Apple's '.' sits under n")

        grid.letterPriorProvider = { _ in ["n": 0.9] }
        grid.wordEndProbabilityProvider = { _ in 0.05 }
        grid.activeWordPrefix = "di"
        XCTAssertEqual(grid.resolvedKeyKind(at: CGPoint(x: period.midX, y: period.minY + 2)), .character(raw: "n", isTopRowLetter: false),
                       "Mid-word, a thumb on the top edge of '.' meant n (\"di\" -> \"din\")")
        XCTAssertEqual(grid.resolvedKeyKind(at: CGPoint(x: period.midX, y: period.midY)), periodKind, "The centre of '.' always types '.'")
        grid.activeWordPrefix = ""
        XCTAssertEqual(grid.resolvedKeyKind(at: CGPoint(x: period.midX, y: period.midY)), periodKind)
    }

    func testBottomRowHitFramesTileTheRowWithoutGaps() throws {
        for (width, globe) in [(CGFloat(402), false), (CGFloat(452), true), (CGFloat(440), true)] {
            let m = KeyboardLayoutMetrics.resolve(width: width, showNumberRow: false, splitEnabled: true)
            let grid = NativeKeyboardGridView(frame: CGRect(x: 0, y: 0, width: width, height: m.gridHeight))
            grid.showGlobeKey = globe
            grid.layoutIfNeeded()
            let bottom = grid.renderedHitFrames
                .filter { item in
                    switch item.kind {
                    case .pageToggle, .globe, .space, .mic, .returnKey: return true
                    case .character(".", _): return true // Apple's "." key in the globe row
                    default: return false
                    }
                }
                .map(\.hitFrame)
                .sorted { $0.minX < $1.minX }
            XCTAssertEqual(bottom.first?.minX ?? -1, 0, accuracy: 0.01)
            XCTAssertEqual(bottom.last?.maxX ?? -1, width, accuracy: 0.01)
            for (lhs, rhs) in zip(bottom, bottom.dropFirst()) {
                XCTAssertEqual(lhs.maxX, rhs.minX, accuracy: 0.01, "Bottom-row hit frames must meet mid-gap at width \(width)")
            }
            XCTAssertGreaterThanOrEqual(bottom.map(\.maxY).min() ?? 0, m.gridHeight - 0.01, "Bottom row reaches the view bottom")
        }
    }

    // MARK: - Helpers

    private final class TestTouch: UITouch {
        var fakePoint: CGPoint
        var fakeTimestamp: TimeInterval
        var fakePhase: UITouch.Phase
        var fakeMajorRadius: CGFloat

        init(point: CGPoint, timestamp: TimeInterval, phase: UITouch.Phase = .began, majorRadius: CGFloat = 44.0) {
            self.fakePoint = point
            self.fakeTimestamp = timestamp
            self.fakePhase = phase
            self.fakeMajorRadius = majorRadius
            super.init()
        }

        override var timestamp: TimeInterval { fakeTimestamp }
        override var phase: UITouch.Phase { fakePhase }
        override var majorRadius: CGFloat { fakeMajorRadius }
        override func location(in view: UIView?) -> CGPoint { fakePoint }
    }

    private func makeViewModel(
        buffer: @escaping () -> String,
        insert: @escaping (String) -> Void,
        delete: @escaping () -> Void
    ) -> KeyboardViewModel {
        let vm = KeyboardViewModel()
        vm.insertTextHandler = insert
        vm.deleteBackwardHandler = delete
        vm.documentContextBeforeInputProvider = buffer
        vm.documentContextAfterInputProvider = { "" }
        vm.hasTextProvider = { !buffer().isEmpty }
        return vm
    }

    private func assertNoOverlaps(_ rects: [CGRect], file: StaticString = #filePath, line: UInt = #line) {
        for i in 0..<rects.count {
            for j in (i + 1)..<rects.count {
                let intersection = rects[i].intersection(rects[j])
                if !intersection.isNull && intersection.width > 0.5 && intersection.height > 0.5 {
                    XCTFail("Overlapping key frames: \(rects[i]) and \(rects[j])", file: file, line: line)
                }
            }
        }
    }
}

// MARK: - Dictation speed (docs/research/dictation-speed.md)

@MainActor
final class DictationSpeedTests: XCTestCase {
    func testSignalBeforeTheWaitReturnsAtOnce() async {
        let signal = OneShotSignal()
        signal.signal()
        let started = Date()
        let fired = await signal.wait(timeout: 1)
        XCTAssertTrue(fired)
        XCTAssertLessThan(Date().timeIntervalSince(started), 0.05)
    }

    func testWaitEndsAsSoonAsTheSignalComes() async {
        let signal = OneShotSignal()
        Task { @MainActor in
            try? await Task.sleep(nanoseconds: 30_000_000)
            signal.signal()
        }
        let started = Date()
        let fired = await signal.wait(timeout: 2)
        XCTAssertTrue(fired)
        XCTAssertLessThan(Date().timeIntervalSince(started), 1, "doesn't sit out the whole allowance")
    }

    func testWaitGivesUpAfterTheTimeout() async {
        let signal = OneShotSignal()
        let started = Date()
        let fired = await signal.wait(timeout: 0.05)
        XCTAssertFalse(fired)
        XCTAssertGreaterThanOrEqual(Date().timeIntervalSince(started), 0.04)
        XCTAssertFalse(signal.isSignalled)
        signal.signal() // a late final result after the timeout is harmless
        let late = await signal.wait(timeout: 0.05)
        XCTAssertTrue(late)
    }

    func testClassicRecognizerWaitIsCapped() {
        XCTAssertEqual(ClassicSpeechBackend.finalResultWait, 0.45, accuracy: 0.0001)
    }

    func testPrewarmPolicy() {
        let mb = 1_048_576
        func ok(engine: DictationEngineChoice = .automatic, model: Bool = true, warm: Bool = false, warming: Bool = false,
                headroom: Int = 0) -> Bool {
            OnDeviceSpeechRuntime.shouldPrewarm(engine: engine, hasReadyModel: model, alreadyWarm: warm, warming: warming,
                                                headroomBytes: headroom)
        }
        XCTAssertTrue(ok(), "simulator (no limit reported)")
        XCTAssertTrue(ok(headroom: 64 * mb))
        XCTAssertFalse(ok(headroom: 16 * mb), "short of memory: the classic recognizer is used anyway")
        XCTAssertFalse(ok(engine: .classic))
        XCTAssertFalse(ok(model: false), "the model isn't installed yet")
        XCTAssertFalse(ok(warm: true), "one warm analyzer at a time")
        XCTAssertFalse(ok(warming: true))
        XCTAssertTrue(OnDeviceSpeechRuntime.hasHeadroom(OnDeviceSpeechRuntime.minimumHeadroomBytes))
    }

    func testFormatCacheIsPerModelAndLanguage() {
        let us = OnDeviceSpeechModel.Choice(module: .speechTranscriber, locale: Locale(identifier: "en_US"))
        let gb = OnDeviceSpeechModel.Choice(module: .speechTranscriber, locale: Locale(identifier: "en_GB"))
        let dictation = OnDeviceSpeechModel.Choice(module: .dictationTranscriber, locale: Locale(identifier: "en_US"))
        let keys = Set([us, gb, dictation].map(OnDeviceSpeechRuntime.formatKey))
        XCTAssertEqual(keys.count, 3)
        // An analyzer that also runs the live companion caches its own format.
        XCTAssertEqual(OnDeviceSpeechRuntime.formatKey(us, live: nil), OnDeviceSpeechRuntime.formatKey(us))
        XCTAssertFalse(keys.contains(OnDeviceSpeechRuntime.formatKey(us, live: dictation)))
    }

    func testLiveCaptionPrefersTheQuickerCompanion() {
        XCTAssertEqual(LiveTranscriptChoice.displayed(main: "", live: "", liveFailed: false), "")
        XCTAssertEqual(LiveTranscriptChoice.displayed(main: "I just", live: "", liveFailed: false), "I just",
                       "the main model's text until the companion has any")
        XCTAssertEqual(LiveTranscriptChoice.displayed(main: "I just", live: "I just finished reviewing", liveFailed: false),
                       "I just finished reviewing")
        XCTAssertEqual(LiveTranscriptChoice.displayed(main: "I just finished, reviewing the", live: "I just finished",
                                                      liveFailed: false), "I just finished", "no flip-flopping between models")
        // A companion that failed: keep its last text until the main model has caught up, then follow the main model.
        XCTAssertEqual(LiveTranscriptChoice.displayed(main: "I just", live: "I just finished", liveFailed: true), "I just finished")
        XCTAssertEqual(LiveTranscriptChoice.displayed(main: "I just finished reviewing", live: "I just finished", liveFailed: true),
                       "I just finished reviewing")
    }

    func testCaptureTimelineLine() {
        var timeline = CaptureTimeline(pressedAt: 100, webViewCreatedAt: 99, pageLoadedAt: 99.5)
        timeline.scriptAt = 100.002
        timeline.getUserMediaMs = 250.4
        timeline.startedAt = 100.3
        let line = timeline.firstAudioLine(at: 100.4, chunkSeconds: 2048.0 / 48_000)
        XCTAssertEqual(line, "Capture timeline: first audio +357 ms after mic press (web view -1000, page -500, start +2, "
                       + "getUserMedia 250 ms, started +300, first chunk +400)")
        let cold = CaptureTimeline(pressedAt: 5, webViewCreatedAt: nil, pageLoadedAt: nil)
        XCTAssertTrue(cold.firstAudioLine(at: 5.5, chunkSeconds: 0).contains("web view -, page -"))
    }

    // MARK: - Accessibility tree (VoiceOver, Voice Control, XCUITest)

    private func accessibilityGrid(width: CGFloat = 402) -> NativeKeyboardGridView {
        let grid = NativeKeyboardGridView(frame: CGRect(x: 0, y: 0, width: width, height: 216))
        grid.layoutIfNeeded()
        return grid
    }

    private func labels(_ grid: NativeKeyboardGridView) -> [String] {
        grid.keyAccessibilityElementsForTesting.compactMap(\.accessibilityLabel)
    }

    /// One element per key, Apple's names, the keyboard-key trait, and none of the keycaps' own labels.
    func testKeyGridIsOneAccessibilityContainerWithOneElementPerKey() {
        let grid = accessibilityGrid()
        XCTAssertFalse(grid.isAccessibilityElement)
        let elements = grid.keyAccessibilityElementsForTesting
        XCTAssertEqual(elements.count, grid.renderedKeyFrames.count, "one element per key")
        XCTAssertTrue(elements.allSatisfy { $0 is KeyAccessibilityElement }, "only key elements: no keycap labels, no popup")
        XCTAssertEqual(grid.accessibilityElements?.count, elements.count)

        let names = labels(grid)
        for expected in ["q", "p", "a", "m", "shift", "delete", "space", "return", "more, numbers", "next keyboard"] {
            XCTAssertTrue(names.contains(expected), "\(expected) in \(names)")
        }
        for element in elements {
            XCTAssertTrue(element.accessibilityTraits.contains(.keyboardKey), "\(element.accessibilityLabel ?? "?")")
            XCTAssertFalse(element.accessibilityFrameInContainerSpace.isEmpty)
            XCTAssertTrue(grid.bounds.contains(element.accessibilityFrameInContainerSpace.integral.insetBy(dx: 1, dy: 1)))
        }
        // Keys' hit frames don't overlap (so exploring by touch reads one key at a time) and q's sits on q.
        let q = elements.first { $0.accessibilityLabel == "q" }!
        let qFrame = grid.renderedKeyFrames.first { $0.kind == .character(raw: "q", isTopRowLetter: true) }!.visualFrame
        XCTAssertTrue(q.accessibilityFrameInContainerSpace.contains(CGPoint(x: qFrame.midX, y: qFrame.midY)))
        XCTAssertEqual(q.accessibilityIdentifier, "keyboard.key.q")
        // The keycaps themselves are decoration.
        for cap in grid.subviews where cap is KeycapView {
            XCTAssertTrue(cap.accessibilityElementsHidden)
        }
    }

    /// Labels follow shift, page and the return key without rebuilding the elements; a layout change rebuilds them.
    func testKeyAccessibilityLabelsFollowShiftPageAndReturnKey() {
        let grid = accessibilityGrid()
        let before = grid.keyAccessibilityElementsForTesting
        grid.shiftState = .shifted
        XCTAssertTrue(labels(grid).contains("capital Q"))
        XCTAssertFalse(labels(grid).contains("q"))
        let shift = grid.keyAccessibilityElementsForTesting.first { $0.accessibilityLabel == "shift" }!
        XCTAssertTrue(shift.accessibilityTraits.contains(.selected))
        grid.shiftState = .capsLock
        XCTAssertEqual(shift.accessibilityValue, "caps lock")
        grid.returnKeyAppearance = .from(.go)
        XCTAssertTrue(labels(grid).contains("go"))
        grid.returnKeyAppearance = .from(.send, hasText: false, enablesReturnKeyAutomatically: true)
        let send = grid.keyAccessibilityElementsForTesting.first { $0.accessibilityLabel == "send" }!
        XCTAssertTrue(send.accessibilityTraits.contains(.notEnabled))
        XCTAssertTrue(zip(before, grid.keyAccessibilityElementsForTesting).allSatisfy { $0 === $1 },
                      "shift / return changes reuse the elements")

        grid.page = .numbers
        let numbers = grid.keyAccessibilityElementsForTesting
        XCTAssertFalse(zip(before, numbers).contains { $0 === $1 }, "a page switch builds new elements")
        XCTAssertTrue(labels(grid).contains("1"))
        XCTAssertTrue(labels(grid).contains("more, letters"))
        XCTAssertTrue(labels(grid).contains("more, symbols"))
        XCTAssertTrue(labels(grid).contains("period") || labels(grid).contains("comma"))
        XCTAssertFalse(labels(grid).contains("capital Q"))
    }

    /// The customisable bottom row: emoji, comma and period keys get their spoken names.
    func testBottomRowKeysHaveSpokenNames() {
        let grid = accessibilityGrid()
        var row = BottomRowLayout.defaults(hasGlobe: true, showEmojiKey: true)
        row.add(.comma)
        grid.bottomRowLayout = row.validated(needsGlobe: true)
        grid.layoutIfNeeded()
        let names = labels(grid)
        for expected in ["emoji", "comma", "period", "next keyboard", "space", "return"] {
            XCTAssertTrue(names.contains(expected), "\(expected) in \(names)")
        }
        XCTAssertEqual(KeyAccessibility.label(for: .mic, in: .init()), "dictate")
        XCTAssertEqual(KeyAccessibility.value(for: .mic, in: .init(mic: .recording)), "recording")
    }

    /// Debug bench stamp: off unless switched on; touch-ups land in the App Group ring on the mach clock.
    func testBenchStampRecordsTouchUpsOnTheMachClockOnlyWhenOn() throws {
        let suite = "aere.tests.benchStamp"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defaults.removePersistentDomain(forName: suite)
        KeyboardBenchStamp.refresh(defaults: defaults)
        XCTAssertFalse(KeyboardBenchStamp.isEnabled, "off when the key is unset")
        KeyboardBenchStamp.flush(defaults: defaults)
        XCTAssertNil(defaults.dictionary(forKey: KeyboardBenchStamp.stampsKey))

        defaults.set(true, forKey: KeyboardBenchStamp.enabledKey)
        KeyboardBenchStamp.refresh(defaults: defaults)
        XCTAssertTrue(KeyboardBenchStamp.isEnabled)
        KeyboardBenchStamp.setEnabledForTesting(true)
        // UITouch.timestamp is on CACurrentMediaTime's clock (mach_absolute_time): the conversion must agree.
        let now = CACurrentMediaTime()
        let ticks = KeyboardBenchStamp.machTicks(fromUptime: now)
        let mach = mach_absolute_time()
        XCTAssertLessThan(abs(Double(Int64(bitPattern: mach &- ticks))), 24_000_000, "within 1 s of ticks, same clock")
        for i in 0..<(KeyboardBenchStamp.capacity + 10) {
            KeyboardBenchStamp.recordTouchUp(now + Double(i) * 0.001, defaults: defaults)
        }
        KeyboardBenchStamp.flush(defaults: defaults)
        let dict = try XCTUnwrap(defaults.dictionary(forKey: KeyboardBenchStamp.stampsKey))
        XCTAssertEqual(dict["seq"] as? Int, KeyboardBenchStamp.capacity + 10)
        let stamps = try XCTUnwrap(dict["stamps"] as? [[Int64]])
        XCTAssertEqual(stamps.count, KeyboardBenchStamp.capacity, "a ring: the oldest fall off")
        XCTAssertEqual(stamps.first?.first, 11)
        XCTAssertTrue(stamps.allSatisfy { $0.count == 3 && $0[2] >= $0[1] - 24_000_000 })
        KeyboardBenchStamp.setEnabledForTesting(false)
        defaults.removePersistentDomain(forName: suite)
    }
}

// MARK: - Dictation start: the microphone is asked for first (docs/performance.md, "Dictation start")

@MainActor
final class DictationStartOrderTests: XCTestCase {
    private func makeViewModel() -> KeyboardViewModel {
        let vm = KeyboardViewModel()
        vm.documentContextBeforeInputProvider = { "Ask Priya about the Vercel deploy" }
        vm.documentContextAfterInputProvider = { "" }
        vm.hasTextProvider = { true }
        vm.postProcessorProvider = { nil }
        vm.hasFullAccess = true
        return vm
    }

    /// The page is asked for the microphone before the recognizer is made and the field's words are read, so WebKit
    /// opens it while the rest of the start runs; the recognizer still gets the field's words.
    func testMicPressAsksForTheMicrophoneBeforeTheRecognizer() {
        let vm = makeViewModel()
        var askedBeforeRecognizer: Bool?
        var hints: [String] = []
        vm.webViewEngine.makeBackend = { [unowned vm] strings in
            askedBeforeRecognizer = vm.webViewEngine.hasAskedForMicrophoneForTesting
            hints = DictationVocabulary.current.hints(appendingLexicon: strings)
            return FakeStartBackend()
        }
        vm.micPressBegan()
        XCTAssertEqual(vm.state, .recording)
        XCTAssertEqual(askedBeforeRecognizer, true, "the microphone is asked for first")
        XCTAssertTrue(vm.webViewEngine.hasAskedForMicrophoneForTesting, "it starts once the page loads")
        if AppGroupConfig.fieldWordsInDictationEnabled { // on by default
            XCTAssertTrue(hints.contains("Vercel"), "the field's words still reach the recognizer: \(hints)")
        }
        vm.cancelDictation()
        XCTAssertFalse(vm.webViewEngine.hasAskedForMicrophoneForTesting)
    }

    /// No recognizer (the language has no model here): the request is withdrawn and the bar says why.
    func testAFailedStartWithdrawsTheMicrophoneRequest() {
        let vm = makeViewModel()
        vm.webViewEngine.makeBackend = { _ in throw DictationEngineError.onDeviceRecognitionUnavailable }
        vm.micPressBegan()
        XCTAssertFalse(vm.webViewEngine.hasAskedForMicrophoneForTesting, "nothing is left asking for the microphone")
        if case .error = vm.state {} else { XCTFail("the bar shows the error, not \(vm.state)") }
    }

    /// Without Full Access nothing asks for the microphone.
    func testNoFullAccessAsksForNothing() {
        let vm = makeViewModel()
        vm.hasFullAccess = false
        vm.webViewEngine.makeBackend = { _ in FakeStartBackend() }
        vm.micPressBegan()
        XCTAssertFalse(vm.webViewEngine.hasAskedForMicrophoneForTesting)
    }

    /// The engine on its own (no early request) still asks when it starts.
    func testEngineStartAloneStillAsks() {
        let engine = WebViewDictationEngine()
        engine.makeBackend = { _ in FakeStartBackend() }
        engine.start()
        XCTAssertTrue(engine.hasAskedForMicrophoneForTesting)
        engine.cancel()
        XCTAssertFalse(engine.hasAskedForMicrophoneForTesting)
    }
}

@MainActor
private final class FakeStartBackend: SpeechRecognitionBackend {
    let name = "FakeStart"
    var onPartial: ((String) -> Void)?
    func append(_ buffer: AVAudioPCMBuffer) {}
    func finish(timeout: TimeInterval) async -> String { "" }
    func cancel() {}
}

// MARK: - A capture that stops mid-dictation (device report: the bar froze, the caption stopped, the mic stayed on)

/// A recognizer that returns what the test says it heard.
@MainActor
private final class FakeSpeechBackend: SpeechRecognitionBackend {
    let name = "Fake"
    var onPartial: ((String) -> Void)?
    var heard = ""
    private(set) var appendedBuffers = 0
    private(set) var finished = false
    private(set) var cancelled = false

    func append(_ buffer: AVAudioPCMBuffer) { appendedBuffers += 1 }
    func finish(timeout: TimeInterval) async -> String {
        finished = true
        return heard
    }
    func cancel() { cancelled = true }

    func hear(_ text: String) {
        heard = text
        onPartial?(text)
    }
}

@MainActor
final class CaptureStallTests: XCTestCase {
    private var text = ""
    private var vm: KeyboardViewModel!
    private var backend: FakeSpeechBackend!
    private var clock: CFTimeInterval = 1_000

    override func setUp() async throws {
        try await super.setUp()
        text = ""
        clock = 1_000
        vm = KeyboardViewModel()
        vm.insertTextHandler = { [unowned self] in self.text.append($0) }
        vm.deleteBackwardHandler = { [unowned self] in if !self.text.isEmpty { self.text.removeLast() } }
        vm.documentContextBeforeInputProvider = { [unowned self] in self.text }
        vm.documentContextAfterInputProvider = { "" }
        vm.hasTextProvider = { [unowned self] in !self.text.isEmpty }
        vm.postProcessorProvider = { nil }
        vm.hasFullAccess = true
        let backend = FakeSpeechBackend()
        self.backend = backend
        vm.webViewEngine.makeBackend = { _ in backend }
        vm.webViewEngine.now = { [unowned self] in self.clock }
    }

    override func tearDown() async throws {
        if vm.state == .recording { vm.cancelDictation() }
        try await super.tearDown()
    }

    private var engine: WebViewDictationEngine { vm.webViewEngine }

    /// About 43 ms of 48 kHz audio, the capture page's chunk.
    private func chunk(at time: CFTimeInterval) {
        clock = time
        engine.receivePCMForTesting([Int16](repeating: 1_200, count: 2_048), sampleRate: 48_000, decibels: -28)
    }

    /// Moves the clock and runs the watchdog, as its timer does every 0.5 s.
    private func check(at time: CFTimeInterval) {
        clock = time
        engine.checkCapture()
    }

    private func waitUntilIdle(timeout: TimeInterval = 3) async throws {
        let deadline = Date().addingTimeInterval(timeout)
        while vm.state != .idle && Date() < deadline {
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        XCTAssertEqual(vm.state, .idle)
    }

    func testCaptureWatchRestartsTwiceThenGivesUp() {
        var watch = CaptureWatch(startedAt: 0)
        XCTAssertEqual(watch.check(now: 5), .none, "the page is still starting")
        watch.heardAudio(at: 6)
        XCTAssertEqual(watch.check(now: 7.9), .none, "a normal gap between chunks")
        XCTAssertEqual(watch.check(now: 8.0), .restart, "2 s without audio")
        XCTAssertEqual(watch.restarts, 1)
        XCTAssertEqual(watch.check(now: 9.0), .none, "restarts are spaced out")
        XCTAssertEqual(watch.check(now: 11.0), .restart)
        XCTAssertEqual(watch.check(now: 13.5), .none, "only two restarts")
        XCTAssertEqual(watch.check(now: 14.0), .giveUp, "8 s without audio")
        XCTAssertEqual(watch.check(now: 30), .none, "gives up once")

        var healed = CaptureWatch(startedAt: 0)
        healed.heardAudio(at: 1)
        XCTAssertEqual(healed.check(now: 3.2), .restart)
        healed.heardAudio(at: 4)
        XCTAssertEqual(healed.restarts, 0, "audio came back: the next stall gets its own restarts")
        XCTAssertEqual(healed.check(now: 11.9), .restart)
        XCTAssertEqual(healed.check(now: 12.0), .giveUp)
    }

    func testCaptureWatchWaitsOutAnInterruptionThenCountsQuietFromItsEnd() {
        var watch = CaptureWatch(startedAt: 0)
        watch.heardAudio(at: 1)
        XCTAssertEqual(watch.page(interrupted: true, at: 1.5), .interrupted)
        XCTAssertNil(watch.page(interrupted: true, at: 2), "reported once")
        XCTAssertEqual(watch.check(now: 10), .none, "no restart or give-up while the page says another sound has the mic")
        XCTAssertEqual(watch.page(interrupted: false, at: 11), .resumed(after: 9.5))
        XCTAssertEqual(watch.check(now: 12.9), .none, "quiet counts again from the end of the interruption")
        XCTAssertEqual(watch.check(now: 13.0), .restart)

        var long = CaptureWatch(startedAt: 0)
        long.heardAudio(at: 1)
        _ = long.page(interrupted: true, at: 2)
        XCTAssertEqual(long.check(now: 17), .none)
        XCTAssertEqual(long.check(now: 17.1), .giveUp, "a call or an alarm: finish with what was said")

        var neverStarted = CaptureWatch(startedAt: 0)
        XCTAssertEqual(neverStarted.check(now: CaptureWatch.startupPatience), .none)
        XCTAssertEqual(neverStarted.check(now: CaptureWatch.startupPatience + 0.1), .giveUp)
    }

    /// The device report end to end: audio stops arriving mid-dictation. Before, the bar stayed in "recording"
    /// forever (the silence timeout only runs on arriving audio). Now the dictation finishes with what was heard, and
    /// the bar says the microphone stopped.
    func testStalledCaptureFinishesWithWhatWasHeardAndSaysSo() async throws {
        vm.startDictation()
        XCTAssertEqual(vm.state, .recording)
        XCTAssertTrue(engine.isWatchingCaptureForTesting)
        for i in 0..<50 { chunk(at: 1_000 + Double(i) * 0.043) }
        XCTAssertEqual(backend.appendedBuffers, 50)
        backend.hear("I'd like this done if possible as part of the benchmark")
        XCTAssertEqual(vm.partialText, "I'd like this done if possible as part of the benchmark")
        let lastChunk = clock

        // The page stops posting. A short gap is normal; then two restarts are tried, and the bar shows silence.
        check(at: lastChunk + 1.0)
        XCTAssertEqual(vm.state, .recording)
        check(at: lastChunk + 2.5)
        check(at: lastChunk + 5.5)
        XCTAssertEqual(vm.state, .recording, "still waiting for the restarted capture")
        XCTAssertEqual(vm.waveformBars.last, 0.12, "no audio shows as silence, not the last level frozen")

        check(at: lastChunk + 8.1)
        XCTAssertEqual(vm.state, .transcribing, "gave up: finishing as if ✓ was tapped")
        try await waitUntilIdle()
        XCTAssertTrue(backend.finished)
        XCTAssertEqual(text, "I'd like this done if possible as part of the benchmark")
        XCTAssertEqual(vm.barNotice?.message, KeyboardViewModel.microphoneStoppedNotice)
        XCTAssertFalse(engine.isWatchingCaptureForTesting)

        // The next dictation starts clean.
        vm.startDictation()
        XCTAssertNil(vm.barNotice)
        vm.cancelDictation()
    }

    func testStalledCaptureWithNothingHeardSaysTheMicrophoneStopped() async throws {
        vm.startDictation()
        chunk(at: 1_000)
        check(at: 1_009)
        let deadline = Date().addingTimeInterval(3)
        while vm.state == .transcribing && Date() < deadline { try await Task.sleep(nanoseconds: 10_000_000) }
        XCTAssertEqual(vm.state, .error(KeyboardViewModel.microphoneStoppedError))
        XCTAssertEqual(text, "")
    }

    /// The mic was pressed before the capture page had loaded: the dictation line stands still until audio arrives.
    func testTheLineWaitsForTheFirstSound() {
        XCTAssertFalse(vm.isWaitingForSound)
        vm.startDictation()
        XCTAssertEqual(vm.state, .recording)
        XCTAssertTrue(vm.isWaitingForSound, "no page yet: nothing said now is heard")
        let still = vm.waveformBars
        engine.receiveLevelForTesting(decibels: -20)
        XCTAssertTrue(vm.isWaitingForSound)
        XCTAssertEqual(vm.waveformBars, still, "a level without audio doesn't move it")
        chunk(at: 1_001.2)
        XCTAssertFalse(vm.isWaitingForSound)
        XCTAssertNotEqual(vm.waveformBars, still, "the first sound already moves the line")
        check(at: 1_002.2)
        XCTAssertFalse(vm.isWaitingForSound, "a pause later on is silence, not waiting")
        XCTAssertEqual(vm.waveformBars.last, 0.12)
        vm.cancelDictation()
    }

    /// The page has loaded and was asked for the microphone, but iOS hasn't opened it yet: still nothing is heard.
    func testALoadedPageWithoutSoundStillWaits() throws {
        let container = UIView()
        engine.attach(to: container)
        vm.startDictation()
        let webView = try XCTUnwrap(engine.capture.webView, "the hidden capture web view")
        engine.webView(webView, didFinish: nil)
        XCTAssertTrue(container.subviews.contains { $0 === webView })
        XCTAssertTrue(engine.isPageReadyForTesting)
        XCTAssertFalse(engine.isWaitingForPage)
        XCTAssertEqual(vm.state, .recording)
        XCTAssertTrue(vm.isWaitingForSound)
        chunk(at: 1_000.4)
        XCTAssertFalse(vm.isWaitingForSound)
        vm.cancelDictation()
    }

    /// No sound ever comes: the dictation gives up when it always did, and says the same.
    func testWaitingForASoundThatNeverComesEndsAsBefore() async throws {
        vm.startDictation()
        check(at: 1_011.9)
        XCTAssertEqual(vm.state, .recording)
        XCTAssertTrue(vm.isWaitingForSound)
        check(at: 1_012.1)
        XCTAssertFalse(vm.isWaitingForSound)
        let deadline = Date().addingTimeInterval(3)
        while vm.state == .transcribing && Date() < deadline { try await Task.sleep(nanoseconds: 10_000_000) }
        XCTAssertEqual(vm.state, .error(KeyboardViewModel.microphoneStoppedError))
    }

    func testCancelAndCheckMarkEndTheWaiting() {
        vm.startDictation()
        vm.cancelDictation()
        XCTAssertFalse(vm.isWaitingForSound)
        vm.startDictation()
        XCTAssertTrue(vm.isWaitingForSound, "each start waits for its own first sound")
        vm.confirmDictation()
        XCTAssertFalse(vm.isWaitingForSound)
    }

    /// The page is there before the mic is pressed, as nearly always: nothing about the start changes.
    func testAReadyPageNeverWaits() async throws {
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        window.isHidden = false
        defer { window.isHidden = true }
        engine.attach(to: window)
        engine.prepareCapture()
        let deadline = Date().addingTimeInterval(15)
        while !engine.isPageReadyForTesting && Date() < deadline { try await Task.sleep(nanoseconds: 20_000_000) }
        XCTAssertTrue(engine.isPageReadyForTesting)
        vm.startDictation()
        XCTAssertEqual(vm.state, .recording)
        XCTAssertFalse(vm.isWaitingForSound)
        vm.cancelDictation()
        engine.releaseCapture()
    }

    func testInterruptedCaptureIsWaitedForThenGivenUp() async throws {
        vm.startDictation()
        chunk(at: 1_000)
        backend.hear("hello there")
        engine.receivePageStateForTesting(context: "interrupted", muted: true)
        check(at: 1_010)
        XCTAssertEqual(vm.state, .recording, "a notification or Siri: wait for the page to heal")
        engine.receivePageStateForTesting(context: "running")
        chunk(at: 1_011)
        check(at: 1_012)
        XCTAssertEqual(vm.state, .recording, "back: the same dictation goes on")

        engine.receivePageStateForTesting(context: "suspended")
        check(at: 1_020)
        XCTAssertEqual(vm.state, .recording)
        check(at: 1_027.1)
        XCTAssertEqual(vm.state, .transcribing, "interrupted for more than 15 s")
        try await waitUntilIdle()
        XCTAssertEqual(text, "Hello there")
    }

    func testCancelAndSilenceStillWorkWithTheWatchdog() async throws {
        vm.startDictation()
        chunk(at: 1_000)
        vm.cancelDictation()
        XCTAssertFalse(engine.isWatchingCaptureForTesting)
        XCTAssertTrue(backend.cancelled)
        check(at: 1_100)
        XCTAssertEqual(vm.state, .idle, "a cancelled dictation is never finished by the watchdog")
        XCTAssertNil(vm.barNotice)
    }

    /// ✓ must not wait on a call that never returns (a speech service or page that stopped answering).
    func testWaitForTaskReturnsAtTheTimeoutEvenIfTheTaskIgnoresCancellation() async {
        var release = false
        let stuck = Task { @MainActor in
            while !release { try? await Task.sleep(nanoseconds: 20_000_000) }
        }
        let started = Date()
        let finished = await OneShotSignal.wait(for: stuck, timeout: 0.2)
        XCTAssertFalse(finished)
        XCTAssertLessThan(Date().timeIntervalSince(started), 1)
        release = true
        let quick = Task { @MainActor in }
        let quickFinished = await OneShotSignal.wait(for: quick, timeout: 1)
        XCTAssertTrue(quickFinished)
    }

    /// The capture page's script loads and defines its functions (a syntax error would silently break all dictation).
    func testCapturePageScriptLoads() async throws {
        let webView = WKWebView(frame: CGRect(x: 0, y: 0, width: 1, height: 1))
        webView.loadHTMLString(WebViewDictationEngine.captureHTML, baseURL: URL(string: "https://keyboard-dictation.example/"))
        let deadline = Date().addingTimeInterval(10)
        var defined = false
        while !defined && Date() < deadline {
            try await Task.sleep(nanoseconds: 50_000_000)
            let result = try? await webView.evaluateJavaScript(
                "typeof window.startCapture === 'function' && typeof window.stopCapture === 'function' "
                + "&& typeof heal === 'function' && typeof report === 'function' && typeof reopen === 'function'")
            defined = (result as? Bool) == true
        }
        XCTAssertTrue(defined)
        // Stopping (and healing) with nothing running is harmless.
        let stopped = try await webView.evaluateJavaScript("window.stopCapture(); heal(); 1;")
        XCTAssertEqual(stopped as? Int, 1)
    }
}
