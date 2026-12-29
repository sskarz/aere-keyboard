import SwiftUI
import UIKit
import XCTest

/// The keyboard's looks (Shared/KeyboardLook.swift): what follows from the picked theme, the drawn glass, the black
/// backdrop, and that nothing hand-drawn is left in the clean and glass looks.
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
            let expected: KeyboardChrome = theme == .black ? .clean : theme == .glass ? .glass : .drawn
            XCTAssertEqual(KeyboardLook(theme).chrome, expected, theme.rawValue)
            XCTAssertEqual(theme.isAlwaysDark, theme == .black)
        }
    }

    func testTheDictationBarIsHandDrawnOnlyAroundTheHandDrawnEffect() {
        for theme in KeyColorTheme.allCases {
            let look = KeyboardLook(theme)
            for effect in DictationVisualStyle.allCases {
                let bar = look.dictationBar(effect: effect)
                XCTAssertEqual(bar.theme, theme)
                switch look.chrome {
                case .drawn: XCTAssertEqual(bar.chrome, effect == .scribble ? .drawn : .clean, "\(theme) \(effect)")
                case .clean, .glass: XCTAssertEqual(bar, look, "\(theme) \(effect)")
                }
            }
        }
    }

    func testNeverPickedAndPickedScribbleAreKeptApart() {
        for theme in KeyColorTheme.allCases {
            AppGroupConfig.keyColorTheme = theme
            XCTAssertNil(AppGroupConfig.chosenDictationVisualStyle)
            XCTAssertEqual(AppGroupConfig.dictationVisualStyle, KeyboardLook(theme).isDrawn ? .scribble : .glow, theme.rawValue)
            XCTAssertEqual(AppGroupConfig.swipeTrailStyle, theme == .glass ? .glass : .ink)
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
        XCTAssertEqual(settings.swipeTrailStyle, .glass)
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
        root.view.traitOverrides.keyboardLook = KeyboardLook(.black)
        RunLoop.main.run(until: Date().addingTimeInterval(0.1))
        XCTAssertEqual(seen.look, KeyboardLook(.black), "and follows a change")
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

    // MARK: Black

    func testBlackIsBlackWithCharcoalKeysInLightAndDark() {
        for dark in [false, true] {
            let c = KeyColorPalette.black.colors(dark: dark)
            XCTAssertEqual(c.face, 0x1C1C1E)
            XCTAssertEqual(c.label, 0xFFFFFF)
        }
        let grid = KeyboardTestLayout.phone.makeGrid { $0.keysConfig.keyColors = .black }
        XCTAssertNil(grid.keyShadowLayer, "no hatched shadow")
        for cap in grid.subviews.compactMap({ $0 as? KeycapView }) {
            XCTAssertEqual(cap.backgroundColor, KeyColorPalette.black.dark.faceColor, "\(cap.kind): modifiers match the letters")
        }
    }

    func testTheBackdropCoversItsEdge() {
        let bounds = CGRect(x: 0, y: 0, width: 402, height: 262)
        for edge in [KeyboardBackdropEdge.fade, .panel] {
            let view = KeyboardBackdropView(edge: edge)
            view.layout(in: bounds)
            XCTAssertEqual(view.frame, bounds.inset(by: edge.inset))
            XCTAssertFalse(view.isUserInteractionEnabled)
            let gradient = view.layer as? CAGradientLayer
            if edge.bottomFade > 0 {
                XCTAssertEqual(gradient?.colors?.count, gradient?.locations?.count)
                XCTAssertEqual(gradient?.locations?.last, 1)
            } else {
                XCTAssertNil(gradient?.colors)
                XCTAssertEqual(view.backgroundColor, .black)
            }
        }
        XCTAssertEqual(KeyboardBackdropEdge.inUse(platterIsDark: true), .fade)
        XCTAssertEqual(KeyboardBackdropEdge.inUse(platterIsDark: false), .panel)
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

    func testOnlyBlackHasABackdropAndItIsDarkInLightMode() throws {
        for theme in KeyColorTheme.allCases {
            let (window, controller) = try present(theme)
            defer { window.isHidden = true; window.rootViewController = nil }
            XCTAssertEqual(controller.view.traitCollection.keyboardLook, KeyboardLook(theme))
            XCTAssertEqual(controller.backdrop != nil, theme == .black, theme.rawValue)
            XCTAssertEqual(controller.view.traitCollection.userInterfaceStyle, theme == .black ? .dark : .light, theme.rawValue)
            XCTAssertEqual(controller.view.backgroundColor, KeyboardTouchSurface.color, "never fully transparent")
            if theme != .glass { XCTAssertEqual(KeyboardGlass.cachedCount, 0, theme.rawValue) }
            let grid = controller.view.subviews.compactMap { $0 as? NativeKeyboardGridView }.first
            XCTAssertNil(grid?.swipeTrail, "no trail before the first swipe")
        }
    }

    // MARK: Nothing hand-drawn

    /// Every state of the bar and every panel, in the smooth looks: no ink outline, ink icon or hatched image is made.
    func testNothingHandDrawnIsMadeInTheSmoothLooks() throws {
        for theme in [KeyColorTheme.black, .glass] {
            for dark in [false, true] {
                KeyboardLookCaches.removeAll()
                let h = try KeyboardLookHarness(theme: theme, dark: dark, width: 402)
                defer { h.tearDown() }
                h.everyState { name in
                    XCTAssertEqual(InkPathCache.count, 0, "\(theme) \(dark) \(name): an ink outline")
                    XCTAssertEqual(InkIcon.imageCount, 0, "\(theme) \(dark) \(name): an ink icon")
                    XCTAssertEqual(KeyInkPaths.count + KeyInkPaths.calloutCount, 0, "\(theme) \(dark) \(name): an ink key")
                }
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
        if theme.isAlwaysDark { input.overrideUserInterfaceStyle = .dark }
        root.view.addSubview(input)
        if theme == .black {
            let backdrop = KeyboardBackdropView(edge: .inUse(platterIsDark: dark))
            input.addSubview(backdrop)
            backdrop.layout(in: input.bounds)
        }
        let hosting = UIHostingController(rootView: KeyboardView(viewModel: viewModel))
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
        shown("error")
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
