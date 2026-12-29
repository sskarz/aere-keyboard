import UIKit
import XCTest

/// Key colours (`KeyColorTheme`, KeyInkKeycaps.swift) and key flicks (`KeyFlicks`, `KeyFlickGesture`).
@MainActor
final class KeyColorsAndFlicksTests: XCTestCase {
    override func tearDown() async throws {
        AppGroupConfig.keyColorTheme = .standard
        AppGroupConfig.keyFlickPreference = KeyFlickPreference()
        try await super.tearDown()
    }

    // MARK: - Key colours: setting and palette

    func testKeyColorsDefaultToTheIPhoneLookAndRoundTrip() {
        AppGroupConfig.defaults.removeObject(forKey: "keyboard.keyColors")
        XCTAssertEqual(AppGroupConfig.keyColorTheme, .standard)
        XCTAssertNil(KeyColorTheme.standard.palette)
        for theme in KeyColorTheme.allCases {
            AppGroupConfig.keyColorTheme = theme
            XCTAssertEqual(AppGroupConfig.keyColorTheme, theme)
        }
        AppGroupConfig.defaults.set("paper-on-paper", forKey: "keyboard.keyColors")
        XCTAssertEqual(AppGroupConfig.keyColorTheme, .standard, "an unknown value falls back to the iPhone look")
        AppGroupConfig.defaults.set("black", forKey: "keyboard.keyColors")
        XCTAssertEqual(AppGroupConfig.keyColorTheme, .standard, "so does the black look, which was dropped before release")
    }

    func testThePaletteIsSmallAndHasAeresInkAndRed() {
        let themed = KeyColorTheme.allCases.compactMap(\.palette)
        XCTAssertEqual(themed.filter { $0.finish == .ink }.count, 5, "a small curated palette")
        XCTAssertEqual(KeyColorTheme.allCases, [.standard, .glass, .card, .ink, .red, .blue, .green], "the picker's order")
        XCTAssertEqual(KeyColorPalette.ink.light.face & 0xF0F0F0, 0x101010, "Ink keys are the app's ink")
        XCTAssertEqual(KeyColorPalette.card.light.label, 0x151515, "Paper keys carry the app's ink")
        XCTAssertEqual(KeyColorPalette.card.light.selectedFill, 0xC92A2A, "the cursor red marks the chosen alternate")
        XCTAssertEqual(KeyColorPalette.ink.light.actionFill, 0xC92A2A, "the ink keys' return key is the cursor red")
    }

    /// WCAG AA: letters, hints and flick characters, callout letters, the chosen alternate and the action key at
    /// 4.5:1 or more on their faces, pressed included; each hand-drawn key's face or edge at 3:1 or more against the
    /// platter (the glass ones are as quiet as the iPhone's own; Increase Contrast outlines them).
    func testEveryThemeMeetsWCAGAAInLightAndDark() {
        for theme in KeyColorTheme.allCases {
            guard let palette = theme.palette else { continue }
            for dark in [false, true] {
                let c = palette.colors(dark: dark)
                let name = "\(theme.rawValue) \(dark ? "dark" : "light")"
                func check(_ fg: UInt32, _ bg: UInt32, _ what: String, min: Double = 4.5) {
                    let r = KeyColorContrast.ratio(fg, bg)
                    XCTAssertGreaterThanOrEqual(r, min, "\(name): \(what) \(String(format: "%.2f", r)):1")
                }
                check(c.label, c.face, "letters on keys")
                check(c.hint, c.face, "hints and flicks on keys")
                check(c.label, c.pressed, "letters on a pressed key")
                check(c.label, c.callout, "callout letter")
                check(c.selectedLabel, c.selectedFill, "chosen alternate")
                check(c.actionLabel, c.actionFill, "return key with an action")
                guard palette.finish == .ink else {
                    check(c.hint, c.pressed, "hints and flicks on a pressed key")
                    continue
                }
                let platter = KeyColorContrast.platter(dark: dark)
                let boundary = max(KeyColorContrast.ratio(c.face, platter), KeyColorContrast.ratio(c.outline, platter))
                XCTAssertGreaterThanOrEqual(boundary, 3, "\(name): the key must stand off the platter")
            }
        }
        // The iPhone keys' new flick characters too (alpha over the composited key face).
        XCTAssertGreaterThanOrEqual(KeyColorContrast.ratio(0x6F6F6F, 0xFDFDFD), 4.5, "light flick: black 56% on white")
        XCTAssertGreaterThanOrEqual(KeyColorContrast.ratio(0xC7C7C7, 0x464646), 4.5, "dark flick: white 70% on the key")
    }

    func testContrastFormula() {
        XCTAssertEqual(KeyColorContrast.ratio(0x000000, 0xFFFFFF), 21, accuracy: 0.01)
        XCTAssertEqual(KeyColorContrast.ratio(0x777777, 0xFFFFFF), 4.48, accuracy: 0.02)
    }

    // MARK: - Key colours: the grid

    /// Flicks are on when unfolded here, as someone who turned them on has them (they are off by default).
    private func grid(width: CGFloat = 402, colors: KeyColorTheme = .standard,
                      flicks: KeyFlickPreference = KeyFlickPreference(unfolded: true, phone: false)) -> NativeKeyboardGridView {
        let m = KeyboardLayoutMetrics.resolve(width: width, showNumberRow: false, splitEnabled: true)
        let g = NativeKeyboardGridView(frame: CGRect(x: 0, y: 0, width: width, height: m.gridHeight))
        g.keysConfig.keyColors = colors
        g.keysConfig.keyFlicks = flicks
        g.layoutIfNeeded()
        return g
    }

    private func caps(_ g: NativeKeyboardGridView) -> [KeycapView] { g.subviews.compactMap { $0 as? KeycapView } }
    private func popup(_ g: NativeKeyboardGridView) -> KeyPopupView? { g.subviews.compactMap { $0 as? KeyPopupView }.first }

    /// The iPhone look draws exactly as before: no ink layers, no shadow, flat continuous corners, the native colours.
    /// (`KeyLookRenderTests.testRenderDefaultKeysForComparison` also renders it for a byte-for-byte comparison with a
    /// build from before key colours: all 30 renders matched, see docs/research/key-colors-and-flicks.md.)
    func testDefaultKeysAreTheIPhoneKeysUnchanged() {
        let g = grid()
        XCTAssertNil(g.keyShadowLayer)
        XCTAssertNil(g.keyColorPalette)
        XCTAssertNil(popup(g)?.keyColors)
        for cap in caps(g) {
            XCTAssertNil(cap.keyColors)
            XCTAssertFalse(cap.layer.sublayers?.contains { $0 is CAShapeLayer } ?? false, "no ink layers on \(cap.kind)")
            XCTAssertEqual(cap.layer.cornerRadius, g.metrics.keyCornerRadius)
            XCTAssertEqual(cap.layer.cornerCurve, .continuous)
            XCTAssertTrue(CATransform3DIsIdentity(cap.layer.sublayerTransform))
            if case .character = cap.kind {
                XCTAssertEqual(cap.backgroundColor, NativeKeyboardPalette.keyFill(dark: false))
            }
        }
    }

    /// Switching to a colour and back leaves nothing behind: the render is the same, pixel for pixel.
    func testSwitchingBackToTheIPhoneLookRendersIdentically() throws {
        let g = grid()
        let before = render(g)
        g.keysConfig.keyColors = .red
        g.layoutIfNeeded()
        XCTAssertNotEqual(render(g), before)
        g.keysConfig.keyColors = .standard
        g.layoutIfNeeded()
        XCTAssertNil(g.keyShadowLayer)
        XCTAssertEqual(render(g), before)
    }

    /// Colours never move a key: drawn frames and hit frames are the same in every theme and posture.
    func testColoursNeverChangeAFrame() {
        for width in [402, 452, 800] as [CGFloat] {
            let plain = grid(width: width)
            for theme in KeyColorTheme.allCases {
                let themed = grid(width: width, colors: theme)
                XCTAssertEqual(themed.renderedKeyFrames.map(\.visualFrame), plain.renderedKeyFrames.map(\.visualFrame))
                XCTAssertEqual(themed.renderedHitFrames.map(\.hitFrame), plain.renderedHitFrames.map(\.hitFrame))
            }
        }
    }

    func testColouredKeysAreDrawnInInkOverOneHatchedShadow() throws {
        let g = grid(colors: .card)
        let shadow = try XCTUnwrap(g.keyShadowLayer)
        XCTAssertFalse(try XCTUnwrap(shadow.hatchPath).isEmpty)
        XCTAssertTrue(shadow.shouldRasterize, "the shadow never changes between layouts")
        XCTAssertNotNil(popup(g)?.keyColors)
        for cap in caps(g) {
            XCTAssertEqual(cap.keyColors, .card)
            XCTAssertEqual(cap.backgroundColor, .clear)
            let shapes = cap.layer.sublayers?.compactMap { $0 as? CAShapeLayer } ?? []
            XCTAssertEqual(shapes.count, 2, "face and edge on \(cap.kind)")
            XCTAssertNotNil(shapes.first?.path)
        }
        // A letter's face is the theme's.
        let e = try XCTUnwrap(caps(g).first { $0.kind.letter == "e" })
        let face = try XCTUnwrap(e.layer.sublayers?.compactMap { $0 as? CAShapeLayer }.first?.fillColor)
        XCTAssertEqual(UIColor(cgColor: face), KeyColorPalette.card.light.faceColor)
    }

    /// A press shifts the whole key onto its shadow and swaps the fill; letting go puts it back. Nothing animates.
    func testPressSinksTheKeyWithoutAnimating() throws {
        let g = grid(colors: .blue)
        let e = try XCTUnwrap(caps(g).first { $0.kind.letter == "e" })
        let fill = try XCTUnwrap(e.layer.sublayers?.compactMap { $0 as? CAShapeLayer }.first)
        e.setPressed(true)
        XCTAssertEqual(e.layer.sublayerTransform.m41, KeyInkStyle.shadowOffset)
        XCTAssertEqual(e.layer.sublayerTransform.m42, KeyInkStyle.shadowOffset)
        XCTAssertEqual(UIColor(cgColor: try XCTUnwrap(fill.fillColor)), KeyColorPalette.blue.light.pressedColor)
        XCTAssertNil(fill.animationKeys())
        XCTAssertNil(e.layer.animationKeys())
        e.setPressed(false)
        XCTAssertTrue(CATransform3DIsIdentity(e.layer.sublayerTransform))
    }

    /// Paths are built once per key size and reused by every press, shift, page switch back and appearance change; a
    /// key's callout is built on its first press only.
    func testInkPathsAreCachedAndNothingIsRebuiltPerKeystroke() throws {
        let g = grid(colors: .ink)
        g.page = .numbers
        g.layoutIfNeeded()
        g.page = .letters
        g.layoutIfNeeded()
        let built = KeyInkPaths.buildCount
        for _ in 0..<3 {
            g.page = .numbers; g.layoutIfNeeded()
            g.page = .letters; g.layoutIfNeeded()
            g.shiftState = .shifted; g.layoutIfNeeded()
            g.shiftState = .lowercase; g.layoutIfNeeded()
        }
        g.overrideUserInterfaceStyle = .dark
        g.layoutIfNeeded()
        XCTAssertEqual(KeyInkPaths.buildCount, built, "no key path is rebuilt after the first layout of each page")
        let e = try XCTUnwrap(caps(g).first { $0.kind.letter == "e" })
        let p = try XCTUnwrap(popup(g))
        func press() {
            e.setPressed(true)
            p.showSingle(text: "e", above: e.frame, containerWidth: g.bounds.width, minY: -40, fontSize: 38,
                         keyRadius: g.metrics.keyCornerRadius, isDarkMode: false)
            e.setPressed(false)
            p.hide()
        }
        press()
        let callouts = KeyInkPaths.calloutCount
        for _ in 0..<5 { press() }
        XCTAssertEqual(KeyInkPaths.calloutCount, callouts, "the callout's rough path is cached per key")
        XCTAssertEqual(KeyInkPaths.buildCount, built)
    }

    /// Seeds are stable across launches (not `hashValue`), and differ per key.
    func testInkSeedsAreStablePerKey() {
        XCTAssertEqual(KeyInkPaths.seed(for: .character(raw: "e", isTopRowLetter: true)),
                       KeyInkPaths.seed(for: .character(raw: "E", isTopRowLetter: false)))
        XCTAssertNotEqual(KeyInkPaths.seed(for: .character(raw: "e", isTopRowLetter: true)),
                          KeyInkPaths.seed(for: .character(raw: "r", isTopRowLetter: true)))
        XCTAssertEqual(KeyInkPaths.seed(for: .shift), KeyInkPaths.seed(for: .shift))
        XCTAssertNotEqual(KeyInkPaths.seed(for: .space(isRightHalf: false)), KeyInkPaths.seed(for: .space(isRightHalf: true)))
    }

    // MARK: - Key flicks: the table

    func testFlickRowsAreApplesIPadRows() {
        func row(_ letters: String, _ layout: KeyFlickLayout = .qwerty) -> String {
            letters.compactMap { KeyFlicks.character(for: String($0), layout: layout) }.joined()
        }
        XCTAssertEqual(row("qwertyuiop"), "1234567890")
        XCTAssertEqual(row("asdfghjkl"), "@#$&*()'\"")
        XCTAssertEqual(row("zxcvbnm"), "%-+=/;:")
        XCTAssertEqual(row("qwertzuiop", .qwertz), "1234567890")
        XCTAssertEqual(row("yxcvbnm", .qwertz), "%-+=/;:")
        XCTAssertEqual(row("azertyuiop", .azerty), "1234567890")
        XCTAssertEqual(row("qsdfghjklm", .azerty), "@#&\"$(!)-*")
        XCTAssertEqual(row("wxcvbn", .azerty), "%_+=/;")
        XCTAssertEqual(KeyFlicks.character(for: "E"), "3", "any case")
        XCTAssertNil(KeyFlicks.character(for: "e", includeDigits: false))
        XCTAssertEqual(KeyFlicks.character(for: "a", includeDigits: false), "@")
        XCTAssertNil(KeyFlicks.character(for: "."))
        for layout in KeyFlickLayout.allCases {
            XCTAssertNotNil(KeyFlicks.rows[layout], "\(layout) has rows")
            for r in KeyFlicks.rows[layout] ?? [] { XCTAssertLessThanOrEqual(r.flicks.count, r.letters.count) }
        }
    }

    func testFlicksAreOffByDefaultAndKeepWhatWasChosen() {
        AppGroupConfig.defaults.removeObject(forKey: "keyboard.keyFlicks.unfolded")
        AppGroupConfig.defaults.removeObject(forKey: "keyboard.keyFlicks.phone")
        let pref = AppGroupConfig.keyFlickPreference
        XCTAssertFalse(pref.isOn(wide: true))
        XCTAssertFalse(pref.isOn(wide: false))
        AppGroupConfig.keyFlickPreference = KeyFlickPreference(unfolded: true, phone: false)
        XCTAssertTrue(AppGroupConfig.keyFlickPreference.isOn(wide: true), "turned on in Settings")
        AppGroupConfig.keyFlickPreference = KeyFlickPreference(unfolded: false, phone: true)
        XCTAssertEqual(AppGroupConfig.keyFlickPreference, KeyFlickPreference(unfolded: false, phone: true))
    }

    /// Changing one switch stores that one only: the other keeps following its default.
    func testChangingOneFlickSwitchLeavesTheOtherUnset() {
        let unfolded = "keyboard.keyFlicks.unfolded", phone = "keyboard.keyFlicks.phone"
        AppGroupConfig.defaults.removeObject(forKey: unfolded)
        AppGroupConfig.defaults.removeObject(forKey: phone)
        AppGroupConfig.keyFlickPreference.phone = true
        XCTAssertEqual(AppGroupConfig.defaults.object(forKey: phone) as? Bool, true)
        XCTAssertNil(AppGroupConfig.defaults.object(forKey: unfolded))
        AppGroupConfig.keyFlickPreference.phone = false
        XCTAssertEqual(AppGroupConfig.defaults.object(forKey: phone) as? Bool, false, "turned off again: stored")
        XCTAssertNil(AppGroupConfig.defaults.object(forKey: unfolded))
    }

    // MARK: - Key flicks: thresholds

    func testPullThresholds() {
        XCTAssertEqual(KeyFlicks.progress(pull: 8), 0)
        XCTAssertEqual(KeyFlicks.progress(pull: 17), 0.5)
        XCTAssertEqual(KeyFlicks.progress(pull: 26), 1)
        XCTAssertEqual(KeyFlicks.progress(pull: 60), 1)
        XCTAssertEqual(KeyFlicks.progress(pull: -10), 0)

        var g = KeyFlickGesture(character: "3", start: .zero)
        XCTAssertFalse(g.move(to: CGPoint(x: 0, y: 4)), "4 pt is not a pull")
        XCTAssertFalse(g.isEngaged)
        XCTAssertFalse(g.move(to: CGPoint(x: 9, y: 6)), "more across than down is not a pull")
        g.move(to: CGPoint(x: 1, y: 6))
        XCTAssertTrue(g.isEngaged)
        XCTAssertFalse(g.stopsLongPress, "a held finger's jitter still opens the accents")
        g.move(to: CGPoint(x: 1, y: 16.9))
        XCTAssertFalse(g.commits, "short of half way: the letter")
        XCTAssertTrue(g.stopsLongPress)
        g.move(to: CGPoint(x: 1, y: 17))
        XCTAssertTrue(g.commits)
        g.move(to: CGPoint(x: 0, y: 2))
        XCTAssertFalse(g.commits, "pulled back up: the letter")
        XCTAssertEqual(g.progress, 0)
        g.move(to: CGPoint(x: 0, y: 30))
        XCTAssertTrue(g.commits)
        g.cancel()
        XCTAssertFalse(g.commits)
        XCTAssertFalse(g.move(to: CGPoint(x: 0, y: 40)), "cancelled for good")
    }

    func testOnlyAStraightShortPullHoldsOffSwipeTyping() {
        let overPull: CGFloat = 45
        var g = KeyFlickGesture(character: "3", start: CGPoint(x: 100, y: 100))
        g.move(to: CGPoint(x: 101, y: 110))
        XCTAssertTrue(g.holdsOffSwipe(at: CGPoint(x: 101, y: 110), overPull: overPull))
        XCTAssertTrue(g.holdsOffSwipe(at: CGPoint(x: 110, y: 130), overPull: overPull), "a slightly slanted pull")
        XCTAssertFalse(g.holdsOffSwipe(at: CGPoint(x: 100, y: 146), overPull: overPull), "on to the key below")
        XCTAssertFalse(g.holdsOffSwipe(at: CGPoint(x: 140, y: 130), overPull: overPull), "turned sideways")
        XCTAssertFalse(g.holdsOffSwipe(at: CGPoint(x: 100, y: 95), overPull: overPull), "back above the start")
        let idle = KeyFlickGesture(character: "3", start: .zero)
        XCTAssertFalse(idle.holdsOffSwipe(at: CGPoint(x: 0, y: 3), overPull: overPull), "not engaged")
    }

    // MARK: - Key flicks: the grid

    func testFlicksShowWhereTheyAreTurnedOn() throws {
        let wide = grid(width: 800)
        XCTAssertEqual(wide.flickCharacter(for: "e"), "3")
        let e = try XCTUnwrap(caps(wide).first { $0.kind.letter == "e" })
        XCTAssertEqual(e.flickText, "3")
        let phone = grid(width: 402)
        XCTAssertNil(phone.flickCharacter(for: "e"))
        XCTAssertNil(caps(phone).first { $0.kind.letter == "e" }?.flickText)
        let closed = grid(width: 452)
        XCTAssertNil(closed.flickCharacter(for: "e"))
        let phoneOn = grid(width: 402, flicks: KeyFlickPreference(unfolded: true, phone: true))
        XCTAssertEqual(phoneOn.flickCharacter(for: "m"), ":")
        let wideOff = grid(width: 800, flicks: KeyFlickPreference()) // the default
        XCTAssertNil(wideOff.flickCharacter(for: "e"))
    }

    func testFlicksAreLettersPageOnlyAndSkipDigitsUnderTheNumberRow() {
        let g = grid(width: 800)
        g.page = .numbers
        g.layoutIfNeeded()
        XCTAssertNil(g.flickCharacter(for: "e"))
        g.page = .letters
        g.showNumberRow = true
        g.layoutIfNeeded()
        XCTAssertNil(g.flickCharacter(for: "e"), "the number row already has the digits")
        XCTAssertEqual(g.flickCharacter(for: "a"), "@")
    }

    /// A flick replaces the faint corner hint on its key (one small character, not two).
    func testFlickReplacesTheCornerHint() throws {
        let g = grid(width: 800)
        g.showTopRowDigitHints = true
        g.keysConfig.showSymbolHints = true
        g.layoutIfNeeded()
        let a = try XCTUnwrap(caps(g).first { $0.kind.letter == "a" })
        XCTAssertEqual(a.flickText, "@")
        let hints = a.subviews.compactMap { $0 as? UILabel }.filter { !$0.isHidden && $0.text == "@" }
        XCTAssertEqual(hints.count, 1)
    }

    // MARK: - Key flicks: gesture disambiguation on the grid (fake touches)

    private final class FakeTouch: UITouch {
        var point: CGPoint
        var time: TimeInterval
        var fakePhase: UITouch.Phase = .began
        init(_ point: CGPoint, _ time: TimeInterval) { self.point = point; self.time = time; super.init() }
        override var timestamp: TimeInterval { time }
        override var phase: UITouch.Phase { fakePhase }
        override var majorRadius: CGFloat { 20 }
        override func location(in view: UIView?) -> CGPoint { point }
    }

    private final class Recorder {
        var typed = ""
        var swipes = 0
        var trackpadBegan = 0
        var trackpadMoves = 0
    }

    private func wire(_ g: NativeKeyboardGridView) -> Recorder {
        let r = Recorder()
        g.onCharacterCommit = { text, _ in r.typed += text }
        g.onSpaceTap = { r.typed += " " }
        g.onTimedSwipeCompleted = { _, _, _, _ in r.swipes += 1 }
        g.onTrackpadBegan = { r.trackpadBegan += 1 }
        g.onTrackpadMove = { _ in r.trackpadMoves += 1 }
        return r
    }

    private func center(_ g: NativeKeyboardGridView, _ letter: Character) throws -> CGPoint {
        let f = try XCTUnwrap(g.renderedKeyFrames.first { $0.kind.letter == letter }?.visualFrame)
        return CGPoint(x: f.midX, y: f.midY)
    }

    private var clock: TimeInterval = 100

    /// Drags a touch from `start` through `points` (12 ms apart) and lifts it (unless `lift` is false).
    @discardableResult
    private func drag(_ g: NativeKeyboardGridView, from start: CGPoint, through points: [CGPoint], lift: Bool = true) -> FakeTouch {
        clock += 1
        let t = FakeTouch(start, clock)
        g.touchesBegan([t], with: nil)
        for p in points {
            t.fakePhase = .moved
            t.point = p
            t.time += 0.012
            g.touchesMoved([t], with: nil)
        }
        if lift {
            t.fakePhase = .ended
            t.time += 0.012
            g.touchesEnded([t], with: nil)
        }
        return t
    }

    private func pull(_ g: NativeKeyboardGridView, _ letter: Character, by dy: CGFloat, back: Bool = false, dx: CGFloat = 0,
                      lift: Bool = true) throws -> FakeTouch {
        let s = try center(g, letter)
        var points = stride(from: CGFloat(3), through: dy, by: 3).map { CGPoint(x: s.x + dx * $0 / dy, y: s.y + $0) }
        if back { points.append(s) }
        return drag(g, from: s, through: points, lift: lift)
    }

    func testPullingAKeyDownTypesItsFlick() throws {
        let g = grid(width: 800)
        let r = wire(g)
        try pull(g, "e", by: 26)
        XCTAssertEqual(r.typed, "3")
        try pull(g, "e", by: 12)
        XCTAssertEqual(r.typed, "3e", "a short pull types the letter")
        try pull(g, "e", by: 26, back: true)
        XCTAssertEqual(r.typed, "3ee", "pulled back up: the letter")
        try pull(g, "a", by: 30, dx: 8)
        XCTAssertEqual(r.typed, "3ee@", "a slightly slanted pull still flicks")
        try pull(g, "m", by: 20)
        XCTAssertEqual(r.typed, "3ee@:")
        XCTAssertEqual(r.swipes, 0)
    }

    func testATapStillTypesTheLetter() throws {
        let g = grid(width: 800)
        let r = wire(g)
        drag(g, from: try center(g, "e"), through: [])
        drag(g, from: try center(g, "e"), through: [try center(g, "e").applying(CGAffineTransform(translationX: 1, y: 3))])
        XCTAssertEqual(r.typed, "ee")
    }

    /// Swipe typing is untouched: a sideways word, a word that starts straight down then turns, and a straight pull
    /// that carries on to the key below ("ok", "ed") are all swipes; with swipe typing off, the long pull flicks.
    func testFlicksDoNotBreakSwipeTyping() throws {
        let g = grid(width: 800)
        let r = wire(g)
        func path(_ word: String) throws -> [CGPoint] {
            var out: [CGPoint] = []
            let centers = try word.map { try center(g, $0) }
            for (a, b) in zip(centers, centers.dropFirst()) {
                for i in 1...8 { let t = CGFloat(i) / 8; out.append(CGPoint(x: a.x + (b.x - a.x) * t, y: a.y + (b.y - a.y) * t)) }
            }
            return out
        }
        drag(g, from: try center(g, "t"), through: try path("the"))
        XCTAssertEqual(r.swipes, 1, "the")
        drag(g, from: try center(g, "e"), through: try path("edge"))
        XCTAssertEqual(r.swipes, 2, "straight down, then sideways: still a swipe")
        drag(g, from: try center(g, "o"), through: try path("ok"))
        XCTAssertEqual(r.swipes, 3, "a pull on to the key below is a swipe")
        XCTAssertEqual(r.typed, "", "no flick and no letter typed by a swipe")

        g.swipeTypingEnabled = false
        drag(g, from: try center(g, "o"), through: try path("ok"))
        XCTAssertEqual(r.typed, "9", "swipe typing off: the long pull flicks")
        XCTAssertEqual(r.swipes, 3)
    }

    /// Long-press alternates still open on a held key (a held finger's small drift included) and pick by sliding;
    /// once the pull has begun they don't open.
    func testLongPressAccentsStillWork() throws {
        let g = grid(width: 800)
        let r = wire(g)
        let s = try center(g, "e")
        clock += 1
        let t = FakeTouch(s, clock)
        g.touchesBegan([t], with: nil)
        t.fakePhase = .moved
        t.point = CGPoint(x: s.x, y: s.y + 5) // engaged, but no progress yet
        g.touchesMoved([t], with: nil)
        RunLoop.main.run(until: Date().addingTimeInterval(0.55))
        t.point = CGPoint(x: s.x + 36, y: s.y + 5)
        g.touchesMoved([t], with: nil)
        t.fakePhase = .ended
        g.touchesEnded([t], with: nil)
        XCTAssertEqual(r.typed, "è", "the accents open and the slide picks the second")

        // A pull that has begun stops the timer: no accents, the flick.
        let t2 = try pull(g, "e", by: 26, lift: false)
        RunLoop.main.run(until: Date().addingTimeInterval(0.55))
        t2.fakePhase = .ended
        g.touchesEnded([t2], with: nil)
        XCTAssertEqual(r.typed, "è3")
    }

    /// A key with no accents offers its flick on touch and hold too (VoiceOver and slow fingers can reach it).
    func testHoldingAKeyWithoutAccentsOffersItsFlick() throws {
        let g = grid(width: 800)
        let r = wire(g)
        clock += 1
        let t = FakeTouch(try center(g, "w"), clock)
        g.touchesBegan([t], with: nil)
        RunLoop.main.run(until: Date().addingTimeInterval(0.55))
        t.fakePhase = .ended
        g.touchesEnded([t], with: nil)
        XCTAssertEqual(r.typed, "2")
    }

    /// Rollover: a pulled key still held when the next key goes down types its flick first.
    func testRolloverKeepsTheFlick() throws {
        let g = grid(width: 800)
        let r = wire(g)
        let held = try pull(g, "e", by: 26, lift: false)
        clock = held.time + 0.05 - 1 // drag() adds 1
        drag(g, from: try center(g, "r"), through: [])
        held.fakePhase = .ended
        g.touchesEnded([held], with: nil)
        XCTAssertEqual(r.typed, "3r")
    }

    /// The space trackpad and delete are untouched by flicks.
    func testSpaceTrackpadAndDeleteAreUnaffected() throws {
        let g = grid(width: 800)
        let r = wire(g)
        var deletes = 0
        g.onDeletePressEnded = { deletes += 1 }
        let space = try XCTUnwrap(g.renderedKeyFrames.first { if case .space = $0.kind { return true }; return false }?.visualFrame)
        clock += 1
        let t = FakeTouch(CGPoint(x: space.midX, y: space.midY), clock)
        g.touchesBegan([t], with: nil)
        RunLoop.main.run(until: Date().addingTimeInterval(0.55))
        XCTAssertEqual(r.trackpadBegan, 1)
        t.fakePhase = .moved
        for i in 1...6 { t.point = CGPoint(x: space.midX + CGFloat(i) * 12, y: space.midY + 20); g.touchesMoved([t], with: nil) }
        XCTAssertGreaterThan(r.trackpadMoves, 0)
        t.fakePhase = .ended
        g.touchesEnded([t], with: nil)
        XCTAssertEqual(r.typed, "")
        let del = try XCTUnwrap(g.renderedKeyFrames.first { if case .delete = $0.kind { return true }; return false }?.visualFrame)
        drag(g, from: CGPoint(x: del.midX, y: del.midY), through: [CGPoint(x: del.midX, y: del.midY + 26)])
        XCTAssertEqual(deletes, 1)
        XCTAssertEqual(r.typed, "")
    }

    /// The flick belongs to the key the touch went down on, as the (probabilistic) hit test resolved it: a touch on the
    /// seam between e and r flicks whichever key that is.
    func testFlickFollowsTheResolvedKey() throws {
        let g = grid(width: 800)
        let r = wire(g)
        let e = try XCTUnwrap(g.renderedKeyFrames.first { $0.kind.letter == "e" }?.visualFrame)
        let seam = CGPoint(x: e.maxX + g.metrics.keyGap / 2 - 0.5, y: e.midY)
        let resolved = try XCTUnwrap(g.keyKind(at: seam)?.letter)
        drag(g, from: seam, through: stride(from: CGFloat(3), through: 26, by: 3).map { CGPoint(x: seam.x, y: seam.y + $0) })
        XCTAssertEqual(r.typed, KeyFlicks.character(for: String(resolved)))
    }

    // MARK: - Helpers

    private func render(_ view: UIView) -> Data {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 2
        return UIGraphicsImageRenderer(bounds: view.bounds, format: format).image { ctx in
            view.layer.render(in: ctx.cgContext)
        }.pngData() ?? Data()
    }

    // MARK: - Key flicks follow the typing language's letter rows

    /// Key flicks' "unfolded" setting is the inner display's: the closed Duo in landscape (528pt keyboard on the 466pt
    /// outer display) follows the phone setting (off by default).
    func testOnlyTheClosedDuosOuterDisplayCountsAsClosed() {
        XCTAssertTrue(KeyboardLayoutMetrics.isClosedDuoScreen(CGSize(width: 678, height: 466)))
        XCTAssertTrue(KeyboardLayoutMetrics.isClosedDuoScreen(CGSize(width: 466, height: 678)))
        XCTAssertFalse(KeyboardLayoutMetrics.isClosedDuoScreen(CGSize(width: 669, height: 800)), "unfolded")
        XCTAssertFalse(KeyboardLayoutMetrics.isClosedDuoScreen(CGSize(width: 874, height: 402)), "iPhone 17 Pro")
        XCTAssertFalse(KeyboardLayoutMetrics.isClosedDuoScreen(nil))
    }

    func testFlickTableFollowsTheTypingLanguagesLetterRows() {
        let g = grid()
        XCTAssertEqual(g.flickLayout, .qwerty)
        g.letterLayout = TypingLanguageLayout.forLanguage(.german)
        XCTAssertEqual(g.flickLayout, .qwertz)
        g.letterLayout = TypingLanguageLayout.forLanguage(.french)
        XCTAssertEqual(g.flickLayout, .azerty)
        g.letterLayout = TypingLanguageLayout.forLanguage(.spanish)
        XCTAssertEqual(g.flickLayout, .qwerty)
        g.letterLayout = .english
        XCTAssertEqual(g.flickLayout, .qwerty)
    }
}
