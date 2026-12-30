import SwiftUI
import UIKit
import XCTest

/// The keyboard's looks (Shared/KeyboardLook.swift): what follows from the picked theme, the drawn glass,
/// and that nothing hand-drawn is left in the glass look outside its dictation bar.
@MainActor
final class KeyboardLookTests: XCTestCase {
    private let keys = ["keyboard.keyColors", "keyboard.dictationVisualStyle", "keyboard.swipeTrailStyle"]
    private var saved: [String: Any] = [:]

    override func setUp() async throws {
        try await super.setUp()
        for key in keys {
            saved[key] = AppGroupConfig.defaults.object(forKey: key)
            AppGroupConfig.defaults.removeObject(forKey: key)
        }
        KeyboardLookCaches.removeAll()
    }

    override func tearDown() async throws {
        for key in keys {
            if let value = saved[key] { AppGroupConfig.defaults.set(value, forKey: key) } else { AppGroupConfig.defaults.removeObject(forKey: key) }
        }
        saved = [:]
        KeyboardLookCaches.removeAll()
        try await super.tearDown()
    }

    // MARK: What follows from the look

    func testEveryLookHasOneChrome() {
        for theme in KeyColorTheme.allCases {
            XCTAssertEqual(KeyboardLook(theme).chrome, theme == .glass ? .glass : .drawn, theme.rawValue)
        }
    }

    func testTheDictationBarIsHandDrawnOnlyAroundTheHandDrawnEffect() {
        for theme in KeyColorTheme.allCases {
            let look = KeyboardLook(theme)
            for effect in DictationVisualStyle.allCases where theme != .glass {
                let bar = look.dictationBar(effect: effect)
                XCTAssertEqual(bar.theme, theme)
                XCTAssertEqual(bar.chrome, effect == .scribble ? .drawn : .clean, "\(theme) \(effect)")
            }
        }
    }

    /// Under Liquid Glass the dictation bar is the iPhone look's, not glass: clean around Light, the default there.
    func testDictationUnderLiquidGlassIsTheIPhoneLooksBar() throws {
        XCTAssertEqual(KeyColorTheme.glass.defaultDictationEffect, .glow)
        for effect in DictationVisualStyle.allCases {
            XCTAssertEqual(KeyboardLook(.glass).dictationBar(effect: effect), KeyboardLook.iPhone.dictationBar(effect: effect), "\(effect)")
        }
        let h = try KeyboardLookHarness(theme: .glass, dark: false, width: 402)
        defer { h.tearDown() }
        h.viewModel.state = .recording
        h.settle(0.6) // the idle bar has faded out
        KeyboardLookCaches.removeAll()
        h.viewModel.toggleDictationTray(.style)
        h.settle(0.3)
        XCTAssertEqual(KeyboardGlass.cachedCount, 0, "no glass in it")
    }

    /// The switch for the system's glass: off for now, and with it on a panel's buttons and tiles need no drawn glass.
    func testSystemGlassTakesOverThePanelsWhenItIsOn() throws {
        guard #available(iOS 26.0, *) else { throw XCTSkip("needs the system's glass") }
        let before = KeyboardGlass.systemGlassOverride
        defer { KeyboardGlass.systemGlassOverride = before }
        KeyboardGlass.systemGlassOverride = nil
        XCTAssertFalse(KeyboardGlass.usesSystemGlass, "off until its memory has been measured")
        func drawnForTheMenu(_ on: Bool) throws -> Int {
            KeyboardGlass.systemGlassOverride = on
            let h = try KeyboardLookHarness(theme: .glass, dark: false, width: 402)
            defer { h.tearDown() }
            return h.glassDrawnFor(.menu)
        }
        XCTAssertGreaterThan(try drawnForTheMenu(false), 0)
        XCTAssertEqual(try drawnForTheMenu(true), 0)
    }

    func testSystemGlassNeedsRoom() {
        XCTAssertTrue(KeyboardGlass.hasRoomForSystemGlass(freeBytes: 0), "no limit, in the simulator")
        XCTAssertTrue(KeyboardGlass.hasRoomForSystemGlass(freeBytes: KeyboardGlass.freeBytesForSystemGlass))
        XCTAssertFalse(KeyboardGlass.hasRoomForSystemGlass(freeBytes: KeyboardGlass.freeBytesForSystemGlass - 1))
    }

    func testNeverPickedAndPickedScribbleAreKeptApart() {
        for theme in KeyColorTheme.allCases {
            AppGroupConfig.keyColorTheme = theme
            XCTAssertNil(AppGroupConfig.chosenDictationVisualStyle)
            XCTAssertEqual(AppGroupConfig.dictationVisualStyle, KeyboardLook(theme).isDrawn ? .scribble : .glow, theme.rawValue)
            XCTAssertEqual(AppGroupConfig.swipeTrailStyle, theme == .glass ? .glassDrop : .ink)
        }
        AppGroupConfig.dictationVisualStyle = .scribble
        AppGroupConfig.chosenSwipeTrailStyle = .ink
        for theme in KeyColorTheme.allCases {
            AppGroupConfig.keyColorTheme = theme
            XCTAssertEqual(AppGroupConfig.dictationVisualStyle, .scribble, "picked: it stays")
            XCTAssertEqual(AppGroupConfig.swipeTrailStyle, .ink, "picked: it stays")
        }
    }

    func testTheAppShowsWhatWillBeUsed() {
        let settings = KeyboardSettings()
        XCTAssertEqual(settings.dictationVisualStyle, .scribble)
        settings.keyboardLook = .glass
        XCTAssertEqual(settings.dictationVisualStyle, .glow, "the picker follows the look until something is picked")
        XCTAssertEqual(settings.swipeTrailStyle, .glassDrop)
        XCTAssertNil(AppGroupConfig.chosenDictationVisualStyle, "showing it isn't picking it")
        XCTAssertNil(AppGroupConfig.chosenSwipeTrailStyle)
        settings.dictationVisualStyle = .bars
        settings.swipeTrailStyle = .fine
        settings.keyboardLook = .standard
        XCTAssertEqual(AppGroupConfig.dictationVisualStyle, .bars)
        XCTAssertEqual(AppGroupConfig.swipeTrailStyle, .fine)
    }

    func testTheLookReachesHostedSwiftUI() throws {
        final class Seen { var look: KeyboardLook? }
        struct Probe: View {
            let seen: Seen
            @Environment(\.keyboardLook) private var look
            var body: some View { seen.look = look; return Color.clear }
        }
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        window.frame = CGRect(x: 0, y: 0, width: 100, height: 100)
        let root = UIViewController()
        window.rootViewController = root
        root.view.traitOverrides.keyboardLook = KeyboardLook(.glass)
        let seen = Seen()
        let hosting = UIHostingController(rootView: Probe(seen: seen))
        root.addChild(hosting)
        root.view.addSubview(hosting.view)
        hosting.view.frame = root.view.bounds
        hosting.didMove(toParent: root)
        window.isHidden = false
        defer { window.isHidden = true }
        RunLoop.main.run(until: Date().addingTimeInterval(0.1))
        XCTAssertEqual(seen.look, KeyboardLook(.glass))
        root.view.traitOverrides.keyboardLook = KeyboardLook(.red)
        RunLoop.main.run(until: Date().addingTimeInterval(0.1))
        XCTAssertEqual(seen.look, KeyboardLook(.red), "and follows a change")
    }

    // MARK: Frames

    func testNoLookMovesAKeyInAnyLayout() {
        for layout in KeyboardTestLayout.all {
            let plain = layout.makeGrid()
            for theme in KeyColorTheme.allCases where theme != .standard {
                let grid = layout.makeGrid { $0.keysConfig.keyColors = theme }
                XCTAssertEqual(grid.renderedKeyFrames.map(\.visualFrame), plain.renderedKeyFrames.map(\.visualFrame), "\(layout) \(theme)")
                XCTAssertEqual(grid.renderedHitFrames.map(\.hitFrame), plain.renderedHitFrames.map(\.hitFrame), "\(layout) \(theme)")
            }
        }
    }

    // MARK: Glass

    private func spec(_ tone: GlassTone = .clear, dark: Bool = false, radius: CGFloat = 8.5, solid: Bool = false) -> GlassSpec {
        GlassSpec(tone: tone, dark: dark, radius: radius, scale: 3, solid: solid, highContrast: false)
    }

    func testAKeyboardSharesAHandfulOfGlassImages() {
        for layout in KeyboardTestLayout.all {
            KeyboardGlass.removeAll()
            let grid = layout.makeGrid { $0.keysConfig.keyColors = .glass }
            XCTAssertGreaterThan(grid.subviews.compactMap { $0 as? KeycapView }.count, 25)
            XCTAssertGreaterThan(KeyboardGlass.cachedCount, 0)
            XCTAssertLessThanOrEqual(KeyboardGlass.cachedCount, 3, "\(layout): one image per tone, not per key")
            XCTAssertLessThan(KeyboardGlass.cachedBytes, 200 * 1024, "\(layout)")
            withExtendedLifetime(grid) {}
        }
    }

    func testTheGlassCacheIsBoundedByBytesAndGivenBack() {
        for radius in stride(from: CGFloat(2), through: 40, by: 0.5) {
            for tone in GlassTone.allCases { _ = KeyboardGlass.image(spec(tone, radius: radius)) }
            XCTAssertLessThanOrEqual(KeyboardGlass.cachedBytes, KeyboardGlass.byteLimit)
        }
        KeyboardLookCaches.removeAll()
        XCTAssertEqual(KeyboardGlass.cachedBytes, 0)
        XCTAssertEqual(KeyboardGlass.cachedCount, 0)
    }

    /// Hiding gives the glass back and keeps the pen's paths (the next appearance needs them); a memory warning takes all.
    func testHidingKeepsTheInkAndAMemoryWarningDoesNot() {
        _ = KeyboardGlass.image(spec())
        _ = InkPathCache.roughRect(size: CGSize(width: 40, height: 30), radius: 8, seed: 1, outline: true)
        _ = InkIcon.image("globe", size: 12, lineWidth: 1.4, look: .iPhone)
        let icons = InkIcon.imageCount
        KeyboardLookCaches.keyboardHid()
        XCTAssertEqual(KeyboardGlass.cachedCount, 0)
        XCTAssertGreaterThan(InkPathCache.count, 0)
        XCTAssertEqual(InkIcon.imageCount, icons)
        KeyboardLookCaches.removeAll()
        XCTAssertEqual(InkPathCache.count, 0)
        XCTAssertEqual(InkIcon.imageCount, 0)
    }

    /// A view's first colours come before its first layout: an empty face makes no layer frame out of the null rect.
    func testAnEmptyFaceIsLeftAlone() {
        for look in [KeyboardLook(.glass), .iPhone, KeyboardLook(.standard).dictationBar(effect: .bars)] {
            let face = InkFaceLayers(seed: 1, cornerRadius: 9)
            let host = CALayer()
            face.install(in: host)
            for size in [CGSize.zero, CGSize(width: 1, height: 40), CGSize(width: 60, height: 40)] {
                face.apply(.card, pressed: false, dark: false, highContrast: false, scale: 3, look: look)
                face.layout(in: CGRect(origin: .zero, size: size))
                for layer in host.sublayers ?? [] {
                    XCTAssertTrue(layer.frame.width.isFinite && layer.frame.minX.isFinite, "\(look) \(size)")
                }
            }
        }
    }

    func testAGlassImageIsWhatItCountsAndFourBytesAPixel() throws {
        let s = spec()
        let image = try XCTUnwrap(KeyboardGlass.image(s).cgImage)
        XCTAssertEqual(image.width * image.height * 4, s.bytes)
        XCTAssertEqual(image.bitsPerPixel, 32)
        XCTAssertTrue(KeyboardGlass.image(s) === KeyboardGlass.image(s))
    }

    func testNoOtherLookMakesGlass() {
        for theme in KeyColorTheme.allCases where theme != .glass {
            let grid = KeyboardTestLayout.phone.makeGrid { $0.keysConfig.keyColors = theme }
            XCTAssertEqual(KeyboardGlass.cachedCount, 0, theme.rawValue)
            withExtendedLifetime(grid) {}
        }
    }

    /// The letters on a glass key at 4.5:1 over the system's platter, and over a platter a step lighter or darker than it.
    func testGlassLabelsReadOverThePlatterAndAWorseOne() {
        func gray(_ hex: UInt32) -> Double { Double(hex & 0xFF) }
        for dark in [false, true] {
            let c = KeyColorPalette.glass.colors(dark: dark)
            for behind in dark ? [0x22, 0x00, 0x50] : [0xE4, 0xFF, 0xB0] as [Double] {
                for tone in [GlassTone.clear, .pressed] {
                    let a = Double(KeyboardGlass.faceAlpha(tone, dark: dark))
                    let v = UInt32((255 * a + behind * (1 - a)).rounded())
                    let face = v << 16 | v << 8 | v
                    let ratio = KeyColorContrast.ratio(c.label, face)
                    XCTAssertGreaterThanOrEqual(ratio, 4.5, "dark \(dark), behind \(behind), \(tone)")
                }
            }
            XCTAssertGreaterThanOrEqual(KeyColorContrast.ratio(c.actionLabel, c.actionFill), 4.5)
        }
    }

    func testReduceTransparencyMakesTheFaceSolid() {
        for dark in [false, true] {
            for tone in [GlassTone.clear, .pressed, .action] {
                XCTAssertEqual(KeyboardGlass.faceColor(spec(tone, dark: dark, solid: true)).cgColor.alpha, 1)
            }
            XCTAssertLessThan(KeyboardGlass.faceColor(spec(.clear, dark: dark)).cgColor.alpha, 1)
        }
    }

    // MARK: Quiet and red words

    private func hex(_ color: UIColor, over base: UInt32) -> UInt32 {
        var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
        color.getRed(&r, green: &g, blue: &b, alpha: &a)
        func mix(_ c: CGFloat, _ shift: UInt32) -> UInt32 {
            let behind = CGFloat((base >> shift) & 0xFF)
            let value: CGFloat = c * 255 * a + behind * (1 - a)
            return UInt32(value.rounded()) << shift
        }
        return mix(r, 16) | mix(g, 8) | mix(b, 0)
    }

    private func traits(_ look: KeyboardLook, dark: Bool) -> UITraitCollection {
        UITraitCollection { $0.userInterfaceStyle = dark ? .dark : .light; $0.keyboardLook = look }
    }

    /// Liquid Glass and the clean dictation bar: quiet text, Delete and an error at 4.5:1 or more on the platter, on a
    /// chip and on the error's red note; the emoji panel's quiet text on its fields.
    func testQuietAndRedWordsReadInTheSmoothLooks() {
        let looks: [(String, KeyboardLook)] = [
            ("glass", KeyboardLook(.glass)), ("clean bar", KeyboardLook(.standard).dictationBar(effect: .bars)),
        ]
        for (name, look) in looks {
            for dark in [false, true] {
                let seenWith = traits(look, dark: dark)
                let platter = KeyColorContrast.platter(dark: dark)
                func check(_ color: UIColor, _ behind: UInt32, _ what: String) {
                    let ratio = KeyColorContrast.ratio(hex(color, over: behind), behind)
                    XCTAssertGreaterThanOrEqual(ratio, 4.5, "\(name) \(dark ? "dark" : "light"): \(what)")
                }
                let colors = InkBarColors(dark: dark, look: look)
                let quiet = UIColor(colors.secondary)
                guard let danger = colors.danger.map({ UIColor($0) }) else { XCTFail("\(name): no red"); continue }
                let chip = SmoothFaceStyle(.chip, look: look, dark: dark)
                let chipFill = chip.glass.map { UIColor(white: 1, alpha: KeyboardGlass.faceAlpha($0, dark: dark)) } ?? chip.fill
                let chipFace = hex(chipFill, over: platter)
                let red = UIColor(Color.red).resolvedColor(with: seenWith).withAlphaComponent(dark ? 0.22 : 0.12)
                let note = hex(red, over: platter)
                for (color, words) in [(quiet, "quiet text"), (danger, "red words")] {
                    check(color, platter, "\(words) on the platter")
                    check(color, chipFace, "\(words) on a chip")
                    check(color, note, "\(words) on the error note")
                }
                check(UIColor(InkBarColors.revert(dark: dark, look: look)), platter, "undo autocorrect")
                let emoji = EmojiKeyboardView.Palette.secondaryText.resolvedColor(with: seenWith)
                check(emoji, platter, "emoji panel")
                for fill in [EmojiKeyboardView.Palette.fieldFill, EmojiKeyboardView.Palette.pillFill] {
                    check(emoji, hex(fill.resolvedColor(with: seenWith), over: platter), "emoji panel field")
                }
            }
        }
    }

    /// The hand-drawn looks keep the quiet colours and the reds they had.
    func testTheHandDrawnLooksKeepTheirColours() {
        for theme in KeyColorTheme.allCases where KeyboardLook(theme).isDrawn {
            let look = KeyboardLook(theme)
            for dark in [false, true] {
                let colors = InkBarColors(dark: dark, look: look)
                XCTAssertNil(colors.danger)
                XCTAssertEqual(InkBarColors.revert(dark: dark, look: look), dark ? Color(red: 0.42, green: 0.72, blue: 1.0) : .blue)
                XCTAssertEqual(UIColor(colors.secondary).cgColor.alpha, dark ? 0.62 : 0.5, accuracy: 0.001)
                let emoji = EmojiKeyboardView.Palette.secondaryText.resolvedColor(with: traits(look, dark: dark))
                XCTAssertEqual(emoji.cgColor.alpha, dark ? 0.55 : 0.45, accuracy: 0.001)
            }
        }
    }

    // MARK: The bar's controls are where the taps are

    func testTheBarsWaveformTakesNoMoreThanItsWidth() {
        XCTAssertEqual(LevelBarsWaveform.barsThatFit(137.5), 28, "all of them")
        XCTAssertEqual(LevelBarsWaveform.barsThatFit(131), 26)
        XCTAssertEqual(LevelBarsWaveform.barsThatFit(0), 0)
    }

    /// The bar's taps are matched by position (`SuggestionTapLayer`), so in every look each control has to be drawn exactly
    /// over its range.
    func testEveryLookDrawsTheBarsControlsWhereTheyAreTapped() throws {
        BarControlFrames.seen = [:]
        defer { BarControlFrames.seen = nil }
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        var bars = KeyColorTheme.allCases.map { ($0, $0.defaultDictationEffect) }
        bars.append((.standard, .bars)) // the clean bar around the iPhone keys
        for (width, split) in [(CGFloat(375), false), (402, false), (452, false), (800, true), (800, false)] {
            useSplitKeyboard(split)
            for (theme, effect) in bars {
                let vm = KeyboardViewModel()
                vm.updateLayoutWidth(width)
                vm.dictationVisualStyle = effect
                let m = vm.layoutMetrics
                let hosting = UIHostingController(rootView: KeyboardView(viewModel: vm).coordinateSpace(name: BarControlFrames.space))
                hosting.safeAreaRegions = []
                let window = UIWindow(windowScene: scene)
                window.frame = CGRect(x: 0, y: 80, width: width, height: m.suggestionBarHeight)
                window.rootViewController = hosting
                window.traitOverrides.keyboardLook = KeyboardLook(theme)
                window.isHidden = false
                defer { vm.state = .idle; window.isHidden = true; window.rootViewController = nil }
                let taps = SuggestionTapLayer(viewModel: vm)
                taps.frame = CGRect(x: 0, y: 0, width: width, height: m.suggestionBarHeight)

                func show(_ change: () -> Void) {
                    BarControlFrames.seen = [:]
                    change()
                    RunLoop.main.run(until: Date().addingTimeInterval(0.1))
                }
                func check(_ control: String, _ zone: SuggestionTapLayer.Zone, _ range: ClosedRange<CGFloat>? = nil) {
                    let name = "\(theme) \(effect) \(width) split \(split): \(control)"
                    guard let frame = BarControlFrames.seen?[control] else { return XCTFail("\(name) isn't drawn") }
                    if let range {
                        XCTAssertEqual(frame.minX, range.lowerBound, accuracy: 0.5, name)
                        XCTAssertEqual(frame.maxX, range.upperBound, accuracy: 0.5, name)
                    }
                    XCTAssertGreaterThanOrEqual(frame.minY, -0.5, name)
                    XCTAssertLessThanOrEqual(frame.maxY, m.suggestionBarHeight + 0.5, name)
                    for x in [frame.minX + 1, frame.midX, frame.maxX - 1] {
                        XCTAssertEqual(taps.zone(at: CGPoint(x: x, y: frame.midY)), zone, "\(name) at \(x)")
                    }
                }

                let pad = max(6, m.sideMargin), button = KeyboardView.recordingButtonWidth
                let chips = KeyboardView.recordingChipRanges(width: width, metrics: m)
                show { vm.state = .recording }
                check("cancel", .cancel, pad...(pad + button))
                check("style", .styleChip, chips.style)
                check("language", .languageChip, chips.language)
                check("confirm", .confirm, (width - pad - button)...(width - pad))

                let tray = KeyboardView.trayRanges(width: width, metrics: m)
                show { vm.toggleDictationTray(.style) }
                check("close", .trayClose, tray.close)
                for i in 0..<min(vm.trayPageItems.count, tray.items.count) { check("item \(i)", .trayItem(i), tray.items[i]) }
                if vm.trayPageCount > 1 { check("next", .trayNext, tray.next) }

                show { vm.state = .transcribing }
                check("cancel", .cancel, pad...(pad + button))
                show { vm.state = .error("No speech heard") }
                check("dismiss", .dismissError)
            }
        }
    }

    // MARK: The real controller

    private func present(_ theme: KeyColorTheme, dark: Bool = false) throws -> (UIWindow, KeyboardViewController) {
        AppGroupConfig.keyColorTheme = theme
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        window.frame = CGRect(x: 0, y: 300, width: 402, height: 300)
        window.overrideUserInterfaceStyle = dark ? .dark : .light
        let controller = KeyboardViewController()
        window.rootViewController = controller
        window.isHidden = false
        RunLoop.main.run(until: Date().addingTimeInterval(0.3))
        return (window, controller)
    }

    func testTheControllerSetsTheLookAndNothingElse() throws {
        for theme in KeyColorTheme.allCases {
            KeyboardLookCaches.removeAll() // what the look before left
            let (window, controller) = try present(theme)
            defer { window.isHidden = true; window.rootViewController = nil }
            XCTAssertEqual(controller.view.traitCollection.keyboardLook, KeyboardLook(theme))
            XCTAssertEqual(controller.view.traitCollection.userInterfaceStyle, .light, theme.rawValue)
            XCTAssertEqual(controller.view.backgroundColor, KeyboardTouchSurface.color, "never fully transparent")
            if theme != .glass { XCTAssertEqual(KeyboardGlass.cachedCount, 0, theme.rawValue) }
            let grid = controller.view.subviews.compactMap { $0 as? NativeKeyboardGridView }.first
            XCTAssertNil(grid?.swipeTrail, "no trail before the first swipe")
        }
    }

    /// A glass trail is made a moment after the keyboard shows, on every appearance, and goes with it and at a memory warning.
    func testTheGlassTrailComesAndGoesWithTheKeyboard() throws {
        guard #available(iOS 26.0, *) else { throw XCTSkip("needs the system's glass") }
        let (window, controller) = try present(.glass)
        defer { window.isHidden = true; window.rootViewController = nil }
        let grid = try XCTUnwrap(controller.view.subviews.compactMap { $0 as? NativeKeyboardGridView }.first)
        grid.swipeTypingEnabled = true
        grid.keysConfig.swipeTrail = .glassRibbon
        let letters = grid.subviews.compactMap { $0 as? KeycapView }.filter { $0.kind.letter != nil }
        func swipe() throws -> [KeycapView] {
            let trail = try XCTUnwrap(grid.swipeTrail as? GlassSwipeTrailView), start = CACurrentMediaTime()
            let points = (0...30).map { CGPoint(x: letters[0].center.x + CGFloat($0) * 4, y: letters[0].center.y) }
            grid.updateSwipeTrail(points, times: points.indices.map { start - 0.3 + Double($0) * 0.01 })
            XCTAssertGreaterThan(trail.liftedKeys.count, 1)
            return trail.liftedKeys.map(\.key)
        }
        func wait(_ seconds: TimeInterval) { RunLoop.main.run(until: Date().addingTimeInterval(seconds)) }
        wait(1.6)
        XCTAssertNotNil(grid.swipeTrail, "before the first swipe")

        var up = try swipe()
        controller.viewWillDisappear(false)
        XCTAssertNil(grid.swipeTrail)
        for key in up { XCTAssertGreaterThanOrEqual(key.subviews.count, 3, "hidden with every letter on its key") }
        wait(1.6)
        XCTAssertNil(grid.swipeTrail, "none for a hidden keyboard")

        controller.viewWillAppear(false) // the same controller, without viewDidDisappear
        controller.viewDidAppear(false)
        wait(1.6)
        XCTAssertNotNil(grid.swipeTrail, "again when it shows again")

        up = try swipe()
        controller.didReceiveMemoryWarning()
        XCTAssertNil(grid.swipeTrail)
        for key in up { XCTAssertGreaterThanOrEqual(key.subviews.count, 3, "after a memory warning") }
    }

    // MARK: Nothing hand-drawn

    /// The ring's translucent face must not lie over the icon: in light it turned the black icon grey.
    func testTheRailsIconIsAsDarkInGlassAsInTheOtherLooks() throws {
        func darkest(_ theme: KeyColorTheme) throws -> UInt8 {
            let rail = OneHandedRailView(frame: CGRect(x: 0, y: 0, width: 54, height: 216))
            rail.traitOverrides.userInterfaceStyle = .light
            rail.traitOverrides.keyboardLook = KeyboardLook(theme)
            rail.configure(keysOn: .right, contentTop: 0, contentHeight: 216, dark: false)
            let window = UIWindow(frame: rail.bounds)
            window.addSubview(rail)
            window.isHidden = false
            defer { window.isHidden = true }
            window.layoutIfNeeded()
            let icon = CGRect(x: 17, y: 132, width: 20, height: 20) // in the lower ring, clear of its outline
            var pixels = [UInt8](repeating: 255, count: 40 * 40 * 4)
            let context = try XCTUnwrap(CGContext(data: &pixels, width: 40, height: 40, bitsPerComponent: 8, bytesPerRow: 160,
                                                  space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
            context.setFillColor(UIColor.white.cgColor)
            context.fill(CGRect(x: 0, y: 0, width: 40, height: 40))
            context.scaleBy(x: 2, y: 2)
            context.translateBy(x: -icon.minX, y: -icon.minY)
            rail.layer.render(in: context)
            return stride(from: 0, to: pixels.count, by: 4).map { pixels[$0] }.min() ?? 255
        }
        XCTAssertLessThan(try darkest(.standard), 60)
        XCTAssertLessThan(try darkest(.glass), 60)
    }

    /// Every state of the bar and every panel, in Liquid Glass with Light: no ink outline, ink icon or hatched image is made.
    func testNothingHandDrawnIsMadeInLiquidGlass() throws {
        for dark in [false, true] {
            KeyboardLookCaches.removeAll()
            let h = try KeyboardLookHarness(theme: .glass, dark: dark, width: 402)
            defer { h.tearDown() }
            h.everyState { name in
                XCTAssertEqual(InkPathCache.count, 0, "\(dark) \(name): an ink outline")
                XCTAssertEqual(InkIcon.imageCount, 0, "\(dark) \(name): an ink icon")
                XCTAssertEqual(KeyInkPaths.count + KeyInkPaths.calloutCount, 0, "\(dark) \(name): an ink key")
            }
        }
    }

    /// The iPhone look with an effect that isn't Scribble: the dictation bar is clean, the rest stays Aere's.
    func testTheDictationBarIsCleanAroundOtherEffects() throws {
        let h = try KeyboardLookHarness(theme: .standard, dark: false, width: 402)
        defer { h.tearDown() }
        h.viewModel.dictationVisualStyle = .scribble
        h.viewModel.state = .recording
        h.settle(0.3)
        XCTAssertGreaterThan(InkPathCache.count, 0, "Scribble keeps its hand-drawn controls")
        h.viewModel.state = .idle
        h.settle(0.5)
        for effect in [DictationVisualStyle.bars, .dither, .glow] {
            h.viewModel.dictationVisualStyle = effect
            h.viewModel.state = .recording
            h.settle(0.6) // the idle bar has faded out
            InkPathCache.removeAll()
            h.viewModel.toggleDictationTray(.style)
            h.settle(0.3)
            XCTAssertEqual(InkPathCache.count, 0, "\(effect)")
            h.viewModel.state = .idle
            h.settle(0.5)
        }
    }

    // MARK: Contact sheets

    /// Every look, on the three keyboards people have, light and dark: the bar at rest, dictating, its tray, an error, the
    /// ••• menu, the panels. PNGs go to `KEYLOOK_DIR/looks` (`TEST_RUNNER_KEYLOOK_DIR=<folder>`).
    func testRenderLooksForReview() throws {
        let dir = KeyLookRenderTests.outputDirectory("looks")
        for (name, width, split) in [("phone", CGFloat(402), false), ("duoClosed", 452, false),
                                     ("duoOpenFull", 800, false), ("duoOpenSplit", 800, true)] {
            useSplitKeyboard(split)
            for theme in KeyColorTheme.allCases {
                for dark in [false, true] {
                    let h = try KeyboardLookHarness(theme: theme, dark: dark, width: width)
                    defer { h.tearDown() }
                    var frames: [UIImage] = []
                    h.everyState { _ in frames.append(h.snapshot()) }
                    try KeyLookRenderTests.save(KeyLookRenderTests.sheet(frames), name: "look-\(theme.rawValue)-\(name)-\(dark ? "dark" : "light")",
                                                in: dir, test: self)
                }
            }
        }
    }
}

/// The bar over the key grid, and the ••• panels in the keys' place, on a stand-in for the system platter, with the look
/// set on the root view as `KeyboardViewController` does.
@MainActor
final class KeyboardLookHarness {
    let window: UIWindow
    let viewModel = KeyboardViewModel()
    let grid: NativeKeyboardGridView
    private let input = UIView()
    private let panel: UIHostingController<BarPanelView>
    private let bar: UIHostingController<KeyboardView>

    init(theme: KeyColorTheme, dark: Bool, width: CGFloat) throws {
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        viewModel.updateLayoutWidth(width)
        viewModel.dictationVisualStyle = theme.defaultDictationEffect
        viewModel.hasFullAccess = true
        let metrics = viewModel.layoutMetrics
        let bar = metrics.suggestionBarHeight, keys = metrics.totalHeight - bar
        window = UIWindow(windowScene: scene)
        window.frame = CGRect(x: 0, y: 80, width: width + 12, height: metrics.totalHeight + 30)
        window.overrideUserInterfaceStyle = dark ? .dark : .light
        window.windowLevel = .alert + 1
        let root = UIViewController()
        root.view.backgroundColor = KeyColorSet.color(KeyColorContrast.platter(dark: dark))
        window.rootViewController = root
        window.isHidden = false

        input.frame = CGRect(x: 6, y: 0, width: width, height: metrics.totalHeight)
        input.traitOverrides.keyboardLook = KeyboardLook(theme)
        root.view.addSubview(input)
        let hosting = UIHostingController(rootView: KeyboardView(viewModel: viewModel))
        self.bar = hosting
        hosting.safeAreaRegions = []
        hosting.view.backgroundColor = KeyboardTouchSurface.color
        hosting.view.frame = CGRect(x: 0, y: 0, width: width, height: bar)
        root.addChild(hosting)
        input.addSubview(hosting.view)
        hosting.didMove(toParent: root)

        grid = NativeKeyboardGridView(frame: CGRect(x: 0, y: bar, width: width, height: keys))
        grid.splitKeyboardEnabled = metrics.isSplit
        grid.keysConfig.keyColors = theme
        grid.page = .letters
        input.addSubview(grid)
        grid.layoutIfNeeded()

        panel = UIHostingController(rootView: BarPanelView(viewModel: viewModel, tools: viewModel.barTools))
        panel.safeAreaRegions = []
        panel.view.backgroundColor = KeyboardTouchSurface.color
        panel.view.frame = grid.frame
        panel.view.isHidden = true
        root.addChild(panel)
        input.addSubview(panel.view)
        panel.didMove(toParent: root)
        settle(0.15)
    }

    func settle(_ seconds: TimeInterval) { RunLoop.main.run(until: Date().addingTimeInterval(seconds)) }

    /// How many drawn glass images this panel needs, on screen in place of the keys. The suggestion bar is taken away: its •••
    /// gets a chip of its own while a panel is open.
    func glassDrawnFor(_ kind: BarPanel) -> Int {
        bar.view.removeFromSuperview()
        grid.isHidden = true
        panel.view.isHidden = false
        settle(0.3)
        KeyboardLookCaches.removeAll()
        viewModel.barTools.panel = kind
        settle(0.4)
        return KeyboardGlass.cachedCount
    }

    /// Shows each state in turn and calls `body` with its name.
    func everyState(_ body: (String) -> Void) {
        let vm = viewModel
        func shown(_ name: String, _ wait: TimeInterval = 0.25) { settle(wait); body(name) }
        vm.suggestions = [TextSuggestion(text: "the", kind: .literal), TextSuggestion(text: "they", kind: .autocorrect),
                          TextSuggestion(text: "then", kind: .prediction)]
        shown("suggestions")
        vm.suggestions = [TextSuggestion(chip: .proofread, label: "Fix", systemImage: "sparkles"),
                          TextSuggestion(chip: .paste(.text), label: "Paste", systemImage: "doc.on.clipboard")]
        shown("chips")
        vm.suggestions = []
        vm.keysBarContent = .notice(message: "Deleted “brown fox”", actionTitle: "Restore")
        shown("notice")
        vm.keysBarContent = .deleteSwipe(kept: "the quick ", doomed: "brown fox")
        shown("delete swipe")
        vm.keysBarContent = nil
        vm.state = .recording
        vm.partialText = "meet me at five"
        for i in 0..<12 { vm.pushSyntheticSample(KeyboardViewModel.syntheticLevel(at: Double(i) / 24)); settle(1.0 / 24) }
        shown("dictating")
        vm.pressedBarControl = .confirm
        shown("confirm pressed")
        vm.pressedBarControl = nil
        vm.toggleDictationTray(.style)
        shown("style tray")
        vm.toggleDictationTray(.language)
        shown("language tray")
        vm.state = .transcribing
        shown("transcribing")
        vm.state = .cleaningUp
        shown("cleaning up")
        vm.state = .error("No speech heard")
        shown("error", 1) // once the paper has gone
        vm.state = .idle
        settle(0.4)
        grid.isHidden = true
        panel.view.isHidden = false
        vm.barTools.recentPaste = "Gate B12, 6:40 pm"
        vm.barTools.scanPhase = .results(ScannedText(lines: ["Open 9 to 5", "Monday to Friday"]))
        vm.barTools.scanSelected = [1]
        for (name, kind) in [("menu", BarPanel.menu), ("clipboard", .clipboard), ("writing tools", .writingTools), ("scan text", .scanText)] {
            vm.barTools.panel = kind
            shown(name)
        }
        vm.barTools.panel = nil
        panel.view.isHidden = true
        grid.isHidden = false

        let editing = KeyboardEditingPanelView(frame: grid.frame)
        let isDark = input.traitCollection.userInterfaceStyle == .dark
        editing.apply(EditingPanelState(isSelecting: true, canCopy: false, canPaste: true), metrics: vm.layoutMetrics, top: 0, dark: isDark)
        grid.isHidden = true
        input.addSubview(editing)
        let rail = OneHandedRailView(frame: CGRect(x: 0, y: grid.frame.minY, width: 54, height: grid.frame.height))
        rail.configure(keysOn: .right, contentTop: 0, contentHeight: grid.frame.height, dark: isDark)
        input.addSubview(rail)
        editing.layoutIfNeeded(); rail.layoutIfNeeded()
        shown("editing and one-handed")
        editing.removeFromSuperview(); rail.removeFromSuperview()
        grid.isHidden = false
    }

    func snapshot() -> UIImage {
        let view = window.rootViewController!.view!
        let format = UIGraphicsImageRendererFormat()
        format.scale = 2
        return UIGraphicsImageRenderer(bounds: view.bounds, format: format).image { _ in
            _ = view.drawHierarchy(in: view.bounds, afterScreenUpdates: true)
        }
    }

    func tearDown() {
        viewModel.state = .idle
        viewModel.barTools.panel = nil
        window.isHidden = true
        window.rootViewController = nil
    }
}
