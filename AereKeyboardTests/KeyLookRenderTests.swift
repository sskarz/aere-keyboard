import UIKit
import XCTest

/// Renders of the key grid as the system hosts it (platter, posture, light and dark), and the render-side cost of a
/// keystroke (press, callout, release). The Default look's renders are written to `KEYLOOK_DIR`
/// (`TEST_RUNNER_KEYLOOK_DIR=<folder>`) so they can be compared byte for byte with a build from before a change.
@MainActor
final class KeyLookRenderTests: XCTestCase {
    /// The first pop-up of a keyboard faded in from black: its colour was set outside the transaction that turns animations off.
    func testTheFirstKeyPopupHasItsColorAtOnce() throws {
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.first as? UIWindowScene)
        let window = UIWindow(windowScene: scene)
        window.isHidden = false
        defer { window.isHidden = true }
        let popup = KeyPopupView()
        window.addSubview(popup)
        popup.isHidden = false
        CATransaction.flush() // on screen, as in a keyboard that has been up for a moment
        popup.showSingle(text: "H", above: CGRect(x: 100, y: 100, width: 40, height: 44), containerWidth: 400, minY: 0,
                         fontSize: 32, keyRadius: 8, isDarkMode: false)
        let shape = try XCTUnwrap(popup.layer.sublayers?.compactMap { $0 as? CAShapeLayer }.first)
        XCTAssertEqual(shape.animationKeys() ?? [], [])
    }

    // MARK: Default renders (byte-compared before/after)

    /// The Default keys on every posture, light and dark: letters, shifted, numbers, a pressed key with its callout,
    /// and the long-press alternates. PNGs go to `KEYLOOK_DIR` (or the tmp dir); `KEYLOOK sha` lines are printed.
    func testRenderDefaultKeysForComparison() throws {
        let dir = Self.outputDirectory("default")
        for posture in KeyLookHarness.Posture.allCases {
            for dark in [false, true] {
                // Key flicks off: these renders isolate the key colours' Default (flicks change the unfolded look).
                let h = try KeyLookHarness(posture: posture, dark: dark) {
                    $0.keysConfig.keyFlicks = KeyFlickPreference(unfolded: false, phone: false)
                }
                defer { h.tearDown() }
                let name = "default-\(posture.rawValue)-\(dark ? "dark" : "light")"
                for (step, image) in h.standardSequence().enumerated() {
                    try Self.save(image, name: "\(name)-\(step)", in: dir, test: self)
                }
            }
        }
    }

    // MARK: Key colours and key flicks (review renders)

    /// Every key colour on every posture, light and dark, as one contact sheet each: letters, shifted, numbers, a
    /// pressed key and its callout, the alternates, an action return key, the space-bar trackpad, a swipe trail and a
    /// half-pulled key flick. PNGs go to `KEYLOOK_DIR/themes`.
    func testRenderKeyColorsForReview() throws {
        let dir = Self.outputDirectory("themes")
        for theme in KeyColorTheme.allCases {
            for posture in KeyLookHarness.Posture.allCases {
                for dark in [false, true] {
                    let h = try KeyLookHarness(posture: posture, dark: dark) {
                        $0.keysConfig.keyColors = theme
                        $0.keysConfig.keyFlicks = KeyFlickPreference(unfolded: true, phone: true)
                    }
                    defer { h.tearDown() }
                    var frames = h.standardSequence()
                    frames += h.interactionSequence()
                    try Self.save(Self.sheet(frames), name: "keys-\(theme.rawValue)-\(posture.rawValue)-\(dark ? "dark" : "light")",
                                  in: dir, test: self)
                }
            }
        }
    }

    static func sheet(_ frames: [UIImage]) -> UIImage {
        let width = frames.map(\.size.width).max() ?? 402
        let height = frames.map(\.size.height).reduce(0, +) + CGFloat(max(0, frames.count - 1)) * 4
        let format = UIGraphicsImageRendererFormat()
        format.scale = 2
        return UIGraphicsImageRenderer(size: CGSize(width: width, height: height), format: format).image { ctx in
            UIColor.magenta.withAlphaComponent(0.3).setFill()
            ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))
            var y: CGFloat = 0
            for f in frames {
                f.draw(at: CGPoint(x: 0, y: y))
                y += f.size.height + 4
            }
        }
    }

    // MARK: Render-side cost of a keystroke

    /// The same per-tap view work with coloured keys (and the grid build, page switch and shift with them).
    func testPerfKeyColors() throws {
        for theme in [KeyColorTheme.standard, .card, .red, .black, .glass] {
            let h = try KeyLookHarness(posture: .phone, dark: false) { $0.keysConfig.keyColors = theme }
            defer { h.tearDown() }
            Self.report("keys.pressVisuals(\(theme.rawValue))", h.benchPressVisuals(iterations: 400))
            let d = try KeyLookHarness(posture: .duoOpen, dark: true) { $0.keysConfig.keyColors = theme }
            defer { d.tearDown() }
            Self.report("keys.render(\(theme.rawValue), duoOpen dark)", d.benchRender(iterations: 30))
            Self.report("grid.pageSwitch(\(theme.rawValue))", d.benchPageSwitch(iterations: 40))
            Self.report("grid.shiftToggle(\(theme.rawValue))", d.benchShift(iterations: 40))
            Self.report("grid.build+layout(\(theme.rawValue))", KeyLookHarness.benchBuild(theme: theme, iterations: 20))
        }
    }

    /// What a key flick adds per finger move: the pull's geometry and the key's transform (fake touches through the
    /// grid's own touchesMoved), against the same moves with flicks off.
    func testPerfFlickMoves() throws {
        for on in [false, true] {
            let h = try KeyLookHarness(posture: .duoOpen, dark: false) {
                $0.keysConfig.keyFlicks = KeyFlickPreference(unfolded: on, phone: on)
                $0.swipeTypingEnabled = false
            }
            defer { h.tearDown() }
            Self.report("grid.touchMoved(flicks \(on ? "on" : "off"))", h.benchPullMoves(iterations: 300))
        }
    }


    /// Press, callout and release on letter keys (what the grid does for every tap), Default look.
    func testPerfKeyPressVisualsDefault() throws {
        let h = try KeyLookHarness(posture: .phone, dark: false)
        defer { h.tearDown() }
        let r = h.benchPressVisuals(iterations: 400)
        Self.report("keys.pressVisuals(default)", r)
    }

    /// One full render of the grid's layer tree into a bitmap (a CPU proxy for what a frame costs to draw).
    func testPerfGridRenderDefault() throws {
        let h = try KeyLookHarness(posture: .duoOpen, dark: true)
        defer { h.tearDown() }
        let r = h.benchRender(iterations: 30)
        Self.report("keys.render(default, duoOpen dark)", r)
    }

    // MARK: Helpers

    static func outputDirectory(_ sub: String) -> URL {
        let base = ProcessInfo.processInfo.environment["KEYLOOK_DIR"].map { URL(fileURLWithPath: $0, isDirectory: true) }
            ?? FileManager.default.temporaryDirectory.appendingPathComponent("KeyLook", isDirectory: true)
        let url = base.appendingPathComponent(sub, isDirectory: true)
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    static func save(_ image: UIImage, name: String, in dir: URL, test: XCTestCase) throws {
        let data = try XCTUnwrap(image.pngData())
        try data.write(to: dir.appendingPathComponent(name + ".png"))
        print("KEYLOOK png \(name) bytes=\(data.count)")
    }

    static func report(_ name: String, _ samples: [Double]) {
        let s = samples.sorted()
        let median = s[s.count / 2]
        let p95 = s[min(s.count - 1, Int(Double(s.count) * 0.95))]
        print(String(format: "PERF %@ median=%.4fms p95=%.4fms n=%d", name, median, p95, s.count))
    }
}

/// The key grid in a window over a stand-in for the system platter, at the size and place the system hosts the
/// extension (iPhone 17: 402pt view; iPhone Duo closed: 452pt view at x 7; unfolded: 800pt split view at x 75.5).
@MainActor
final class KeyLookHarness {
    enum Posture: String, CaseIterable {
        case phone, duoClosed, duoOpen

        var viewWidth: CGFloat { switch self { case .phone: 402; case .duoClosed: 452; case .duoOpen: 800 } }
        var screenWidth: CGFloat { switch self { case .phone: 402; case .duoClosed: 466; case .duoOpen: 951 } }
        var platterAbove: CGFloat { self == .phone ? 0 : 12 }
    }

    let window: UIWindow
    let grid: NativeKeyboardGridView
    let posture: Posture
    let dark: Bool
    /// Room above the keys for callouts (the suggestion bar's place).
    let barHeight: CGFloat = 44

    init(posture: Posture, dark: Bool, configure: (NativeKeyboardGridView) -> Void = { _ in }) throws {
        self.posture = posture
        self.dark = dark
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let width = posture.viewWidth
        let probe = KeyboardLayoutMetrics.resolve(width: width, showNumberRow: false, splitEnabled: true)
        let gridHeight = probe.gridHeight
        window = UIWindow(windowScene: scene)
        window.frame = CGRect(x: 0, y: 80, width: posture.screenWidth,
                              height: posture.platterAbove + barHeight + gridHeight + 22)
        window.overrideUserInterfaceStyle = dark ? .dark : .light
        window.windowLevel = .alert + 1
        let root = UIViewController()
        root.view.backgroundColor = dark ? UIColor(red: 34 / 255, green: 34 / 255, blue: 35 / 255, alpha: 1)
            : UIColor(red: 226 / 255, green: 227 / 255, blue: 232 / 255, alpha: 1)
        window.rootViewController = root
        window.isHidden = false
        grid = NativeKeyboardGridView(frame: CGRect(x: (posture.screenWidth - width) / 2,
                                                    y: posture.platterAbove + barHeight,
                                                    width: width, height: gridHeight))
        grid.page = .letters
        grid.splitKeyboardEnabled = true
        grid.returnKeyAppearance = .from(.default)
        configure(grid)
        root.view.addSubview(grid)
        grid.layoutIfNeeded()
        settle(0.05)
    }

    var keycaps: [KeycapView] { grid.subviews.compactMap { $0 as? KeycapView } }
    var popup: KeyPopupView? { grid.subviews.compactMap { $0 as? KeyPopupView }.first }

    func cap(_ letter: Character) -> KeycapView? { keycaps.first { $0.kind.letter == letter } }

    func settle(_ seconds: TimeInterval) {
        RunLoop.main.run(until: Date().addingTimeInterval(seconds))
    }

    func snapshot() -> UIImage {
        let view = window.rootViewController!.view!
        let format = UIGraphicsImageRendererFormat()
        format.scale = 3
        // `layer.render(in:)`, not `drawHierarchy`: the render server's snapshot of the callout's soft shadow differs
        // from run to run (and greys the bubble), so it can't be compared byte for byte.
        view.layoutIfNeeded()
        return UIGraphicsImageRenderer(bounds: view.bounds, format: format).image { ctx in
            view.layer.render(in: ctx.cgContext)
        }
    }

    func showCallout(on cap: KeycapView, text: String) {
        popup?.showSingle(text: text, above: cap.frame, containerWidth: grid.bounds.width, minY: -barHeight + 1,
                          fontSize: (grid.metrics.letterFontSize * 1.7).rounded(),
                          keyRadius: grid.metrics.keyCornerRadius, isDarkMode: dark)
    }

    /// Letters, shifted, numbers, a pressed "g" with its callout, the alternates on "e".
    func standardSequence() -> [UIImage] {
        var out: [UIImage] = []
        out.append(snapshot())
        grid.shiftState = .shifted
        grid.layoutIfNeeded()
        out.append(snapshot())
        grid.shiftState = .lowercase
        grid.page = .numbers
        grid.layoutIfNeeded()
        out.append(snapshot())
        grid.page = .letters
        grid.layoutIfNeeded()
        if let g = cap("g") {
            g.setPressed(true)
            showCallout(on: g, text: "g")
            out.append(snapshot())
            g.setPressed(false)
            popup?.hide()
        }
        if let e = cap("e") {
            e.setPressed(true)
            popup?.showAlternates(["e", "é", "è", "ê", "ë"], selectedIndex: 2, above: e.frame,
                                  containerWidth: grid.bounds.width, minY: -barHeight + 1,
                                  keyRadius: grid.metrics.keyCornerRadius, isDarkMode: dark)
            out.append(snapshot())
            e.setPressed(false)
            popup?.hide()
        }
        return out
    }

    /// Per-tap view work: press a key, show its callout, release it (the work `touchesBegan` / `touchesEnded` do on
    /// the keycap and the popup). Milliseconds per tap.
    func benchPressVisuals(iterations: Int) -> [Double] {
        let letters = Array("thequickbrownfoxjumpsoverlazydog").compactMap { cap($0) }
        for c in letters.prefix(8) { c.setPressed(true); showCallout(on: c, text: "x"); c.setPressed(false); popup?.hide() }
        var samples: [Double] = []
        for i in 0..<iterations {
            let c = letters[i % letters.count]
            let start = DispatchTime.now().uptimeNanoseconds
            CATransaction.begin()
            c.setPressed(true)
            showCallout(on: c, text: String(c.kind.letter ?? "x"))
            CATransaction.commit()
            CATransaction.begin()
            c.setPressed(false)
            popup?.hide()
            CATransaction.commit()
            samples.append(Double(DispatchTime.now().uptimeNanoseconds - start) / 1_000_000)
        }
        return samples
    }

    /// Renders the grid's layer tree into a bitmap.
    func benchRender(iterations: Int) -> [Double] {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 3
        let renderer = UIGraphicsImageRenderer(bounds: grid.bounds, format: format)
        _ = renderer.image { ctx in grid.layer.render(in: ctx.cgContext) }
        var samples: [Double] = []
        for _ in 0..<iterations {
            let start = DispatchTime.now().uptimeNanoseconds
            _ = renderer.image { ctx in grid.layer.render(in: ctx.cgContext) }
            samples.append(Double(DispatchTime.now().uptimeNanoseconds - start) / 1_000_000)
        }
        return samples
    }

    // MARK: Interactions (fake touches through the grid's own handlers)

    final class FakeTouch: UITouch {
        var point: CGPoint
        var time: TimeInterval
        var fakePhase: UITouch.Phase = .began
        init(_ point: CGPoint, _ time: TimeInterval) { self.point = point; self.time = time; super.init() }
        override var timestamp: TimeInterval { time }
        override var phase: UITouch.Phase { fakePhase }
        override var majorRadius: CGFloat { 20 }
        override func location(in view: UIView?) -> CGPoint { point }
    }

    private var clock: TimeInterval = 500

    func frame(of kind: (NativeKeyKind) -> Bool) -> CGRect? { grid.renderedKeyFrames.first { kind($0.kind) }?.visualFrame }

    /// Action return key, the trackpad, a swipe trail and a half-pulled flick.
    func interactionSequence() -> [UIImage] {
        var out: [UIImage] = []
        grid.returnKeyAppearance = ReturnKeyAppearance(label: "send", systemImage: nil, isHighlighted: true, isDisabledAppearance: false)
        out.append(snapshot())
        grid.returnKeyAppearance = .from(.default)
        grid.onCharacterCommit = { _, _ in }
        if let space = frame(of: { if case .space = $0 { return true }; return false }) {
            clock += 1
            let t = FakeTouch(CGPoint(x: space.midX, y: space.midY), clock)
            grid.touchesBegan([t], with: nil)
            settle(0.55)
            t.fakePhase = .moved
            t.point.x += 30
            grid.touchesMoved([t], with: nil)
            out.append(snapshot())
            t.fakePhase = .ended
            grid.touchesEnded([t], with: nil)
        }
        let word = Array("hello").compactMap { ch in frame(of: { $0.letter == ch }) }
        if word.count == 5 {
            clock += 1
            let t = FakeTouch(CGPoint(x: word[0].midX, y: word[0].midY), clock)
            grid.touchesBegan([t], with: nil)
            t.fakePhase = .moved
            for (a, b) in zip(word, word.dropFirst()) {
                for i in 1...8 {
                    let f = CGFloat(i) / 8
                    t.point = CGPoint(x: a.midX + (b.midX - a.midX) * f, y: a.midY + (b.midY - a.midY) * f)
                    t.time += 0.012
                    grid.touchesMoved([t], with: nil)
                }
            }
            out.append(snapshot())
            t.fakePhase = .cancelled
            grid.touchesCancelled([t], with: nil)
        }
        if let e = frame(of: { $0.letter == "e" }) {
            clock += 1
            let t = FakeTouch(CGPoint(x: e.midX, y: e.midY), clock)
            grid.touchesBegan([t], with: nil)
            t.fakePhase = .moved
            for dy in stride(from: CGFloat(3), through: 14, by: 3) {
                t.point.y = e.midY + dy
                grid.touchesMoved([t], with: nil)
            }
            out.append(snapshot()) // short of half way: the character on its way down
            for dy in stride(from: CGFloat(15), through: 24, by: 3) {
                t.point.y = e.midY + dy
                grid.touchesMoved([t], with: nil)
            }
            out.append(snapshot()) // past half way: lifting types it
            t.fakePhase = .cancelled
            grid.touchesCancelled([t], with: nil)
        }
        settle(0.35) // the trail's fade
        return out
    }

    func benchPageSwitch(iterations: Int) -> [Double] {
        let pages: [KeyboardPage] = [.numbers, .letters, .symbols, .numbers, .letters]
        var i = 0
        return timed(iterations) {
            grid.page = pages[i % pages.count]
            grid.layoutIfNeeded()
            i += 1
        }
    }

    func benchShift(iterations: Int) -> [Double] {
        var on = false
        return timed(iterations) {
            on.toggle()
            grid.shiftState = on ? .shifted : .lowercase
            grid.layoutIfNeeded()
        }
    }

    static func benchBuild(theme: KeyColorTheme, iterations: Int) -> [Double] {
        var samples: [Double] = []
        for i in 0..<(iterations + 2) {
            let start = DispatchTime.now().uptimeNanoseconds
            let grid = NativeKeyboardGridView(frame: CGRect(x: 0, y: 0, width: 452, height: 220))
            grid.keysConfig.keyColors = theme
            grid.page = .letters
            grid.layoutIfNeeded()
            if i >= 2 { samples.append(Double(DispatchTime.now().uptimeNanoseconds - start) / 1_000_000) }
        }
        return samples
    }

    /// One finger move on a letter key (the pull of a flick when flicks are on).
    func benchPullMoves(iterations: Int) -> [Double] {
        guard let e = frame(of: { $0.letter == "e" }) else { return [0] }
        grid.onCharacterCommit = { _, _ in }
        var samples: [Double] = []
        var n = 0
        while samples.count < iterations {
            clock += 1
            let t = FakeTouch(CGPoint(x: e.midX, y: e.midY), clock)
            grid.touchesBegan([t], with: nil)
            t.fakePhase = .moved
            for dy in stride(from: CGFloat(2), through: 26, by: 2) {
                t.point.y = e.midY + dy
                t.time += 0.008
                let start = DispatchTime.now().uptimeNanoseconds
                grid.touchesMoved([t], with: nil)
                if n > 20 { samples.append(Double(DispatchTime.now().uptimeNanoseconds - start) / 1_000_000) }
                n += 1
            }
            t.fakePhase = .ended
            grid.touchesEnded([t], with: nil)
        }
        return samples
    }

    private func timed(_ iterations: Int, _ body: () -> Void) -> [Double] {
        body(); body()
        var samples: [Double] = []
        for _ in 0..<iterations {
            let start = DispatchTime.now().uptimeNanoseconds
            body()
            samples.append(Double(DispatchTime.now().uptimeNanoseconds - start) / 1_000_000)
        }
        return samples
    }

    func tearDown() {
        window.isHidden = true
    }
}
