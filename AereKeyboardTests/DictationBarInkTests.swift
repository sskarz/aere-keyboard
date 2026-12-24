import SwiftUI
import UIKit
import XCTest

/// The keys keep the iPhone look; only the dictation bar's controls (✕, style / language chips, ✓, the tray) are drawn
/// by hand, in the frames the bar always had. PNG renders for review go to `TEST_RUNNER_SCRIBBLE_SNAPSHOT_DIR=<dir>`
/// (otherwise the test's tmp dir).
@MainActor
final class DictationBarInkTests: XCTestCase {
    private func caps(_ grid: NativeKeyboardGridView) -> [KeycapView] {
        grid.subviews.compactMap { $0 as? KeycapView }
    }

    // MARK: Keys: the iPhone look

    func testKeysDrawTheIPhoneLook() throws {
        for width in [CGFloat(402), 452, 800] {
            let grid = NativeKeyboardGridView(frame: CGRect(x: 0, y: 0, width: width, height: width >= 700 ? 202 : 220))
            grid.overrideUserInterfaceStyle = .light
            grid.returnKeyAppearance = ReturnKeyAppearance(label: "Go", systemImage: nil, isHighlighted: true, isDisabledAppearance: false)
            grid.layoutIfNeeded()
            let keycaps = caps(grid)
            func rounded(_ r: CGRect) -> String { String(format: "%.2f %.2f %.2f %.2f", r.minX, r.minY, r.width, r.height) }
            XCTAssertEqual(keycaps.map { rounded($0.frame) }, grid.renderedKeyFrames.map { rounded($0.visualFrame) },
                           "keys sit at the layout's frames (\(width))")
            XCTAssertEqual(grid.layer.sublayers?.filter { !($0.delegate is UIView) }.count ?? 0, 0,
                           "no extra layers under the keys (\(width))")
            for cap in keycaps {
                XCTAssertEqual(cap.layer.cornerRadius, grid.metrics.keyCornerRadius, "\(cap.kind)")
                XCTAssertEqual(cap.layer.cornerCurve, .continuous)
                // With key flicks on (off by default), letters also carry their flick character.
                XCTAssertEqual(cap.layer.sublayers?.count, cap.flickText == nil ? 3 : 4, "title, icon and hint only (\(cap.kind))")
                XCTAssertTrue(CATransform3DIsIdentity(cap.layer.sublayerTransform))
                let expected: UIColor = cap.kind == .returnKey ? .systemBlue : NativeKeyboardPalette.keyFill(dark: false)
                XCTAssertEqual(cap.backgroundColor, expected, "\(cap.kind)")
            }
        }
        let grid = NativeKeyboardGridView(frame: CGRect(x: 0, y: 0, width: 402, height: 220))
        grid.overrideUserInterfaceStyle = .light
        grid.layoutIfNeeded()
        let g = try XCTUnwrap(caps(grid).first { $0.kind.letter == "g" })
        let label = try XCTUnwrap(g.subviews.compactMap { $0 as? UILabel }.first { !$0.isHidden })
        XCTAssertEqual(label.font, UIFont.systemFont(ofSize: grid.metrics.lowercaseFontSize, weight: .regular))
        g.setPressed(true)
        XCTAssertEqual(g.backgroundColor, NativeKeyboardPalette.pressedFill(dark: false))
        XCTAssertTrue(CATransform3DIsIdentity(g.layer.sublayerTransform))
        g.setPressed(false)
        XCTAssertEqual(grid.backgroundColor, KeyboardTouchSurface.color, "the 1% touch surface")

        let popup = KeyPopupView()
        popup.showAlternates(["e", "é", "è"], selectedIndex: 1, above: g.frame, containerWidth: 402, minY: -40,
                             keyRadius: 9.5, isDarkMode: false)
        let shape = try XCTUnwrap(popup.layer.sublayers?.compactMap { $0 as? CAShapeLayer }.first)
        XCTAssertEqual(shape.shadowRadius, 5)
        XCTAssertEqual(shape.shadowOpacity, 0.18)
        XCTAssertEqual(shape.lineWidth, 0.5)
        let selected = try XCTUnwrap(popup.subviews.compactMap { $0 as? UIStackView }.first?.arrangedSubviews[1] as? UILabel)
        XCTAssertEqual(selected.backgroundColor, .systemBlue)
    }

    func testControllerHasNoPaperBehindTheKeys() {
        let vc = KeyboardViewController(nibName: nil, bundle: nil)
        vc.loadViewIfNeeded()
        vc.view.frame = CGRect(x: 0, y: 0, width: 452, height: 262)
        vc.view.layoutIfNeeded()
        XCTAssertEqual(vc.view.backgroundColor, KeyboardTouchSurface.color)
        let grid = vc.view.subviews.compactMap { $0 as? NativeKeyboardGridView }.first
        XCTAssertEqual(grid?.backgroundColor, KeyboardTouchSurface.color)
        for view in vc.view.subviews where !(view is NativeKeyboardGridView) && !view.isHidden {
            var alpha: CGFloat = 0
            view.backgroundColor?.getWhite(nil, alpha: &alpha)
            XCTAssertLessThan(alpha, 0.05, "\(type(of: view)) draws nothing opaque behind the keys")
        }
        withExtendedLifetime(vc) {}
    }

    // MARK: Bar geometry

    /// The tap layer's zones are the bar's fixed ranges: ✕ left of the style chip, the two chips, ✓ right of the
    /// language chip; the tray's ×, four items and ›.
    func testDictationBarTapZonesAreTheFixedRanges() {
        for (width, split) in [(CGFloat(402), false), (452, false), (800, true), (800, false)] {
            useSplitKeyboard(split)
            let vm = KeyboardViewModel()
            vm.updateLayoutWidth(width)
            let m = vm.layoutMetrics
            let pad = max(6, m.sideMargin)
            vm.state = .recording
            let layer = SuggestionTapLayer(viewModel: vm)
            layer.frame = CGRect(x: 0, y: 0, width: width, height: m.suggestionBarHeight)
            let chips = KeyboardView.recordingChipRanges(width: width, metrics: m)
            XCTAssertEqual(chips.style.lowerBound, pad + KeyboardView.recordingButtonWidth + KeyboardView.recordingSpacing)
            XCTAssertEqual(chips.style.upperBound - chips.style.lowerBound, KeyboardView.styleChipWidth)
            XCTAssertEqual(chips.language.upperBound, width - pad - KeyboardView.recordingButtonWidth - KeyboardView.recordingSpacing)
            XCTAssertEqual(chips.language.upperBound - chips.language.lowerBound, KeyboardView.languageChipWidth)
            XCTAssertEqual(layer.zone(at: CGPoint(x: pad + 17, y: 20)), .cancel)
            XCTAssertEqual(layer.zone(at: CGPoint(x: (chips.style.lowerBound + chips.style.upperBound) / 2, y: 20)), .styleChip)
            XCTAssertEqual(layer.zone(at: CGPoint(x: (chips.language.lowerBound + chips.language.upperBound) / 2, y: 20)), .languageChip)
            XCTAssertEqual(layer.zone(at: CGPoint(x: width - pad - 17, y: 20)), .confirm)
            XCTAssertNil(layer.zone(at: CGPoint(x: width / 2, y: 20)), "the note between the chips takes no taps")

            vm.toggleDictationTray(.style)
            let tray = KeyboardView.trayRanges(width: width, metrics: m)
            XCTAssertEqual(tray.close, pad...(pad + KeyboardView.trayButtonWidth))
            XCTAssertEqual(tray.next, (width - pad - KeyboardView.trayButtonWidth)...(width - pad))
            XCTAssertEqual(layer.zone(at: CGPoint(x: tray.close.lowerBound + 5, y: 20)), .trayClose)
            XCTAssertEqual(layer.zone(at: CGPoint(x: (tray.items[0].lowerBound + tray.items[0].upperBound) / 2, y: 20)), .trayItem(0))
        }
    }

    func testPressedControlFollowsTheTapLayer() {
        let vm = KeyboardViewModel()
        vm.updateLayoutWidth(402)
        vm.state = .recording
        XCTAssertNil(vm.pressedBarControl)
        vm.pressedBarControl = .confirm
        XCTAssertEqual(vm.pressedBarControl, .confirm)
    }

    // MARK: Renders for review

    func testRenderDictationBarForReview() throws {
        let dir = snapshotDirectory()
        for (name, width) in [("phone", CGFloat(402)), ("duo-closed", 452), ("duo-open", 800), ("duo-open-full", 800)] {
            useSplitKeyboard(name == "duo-open")
            for dark in [false, true] {
                let h = try BarHarness(dark: dark, width: width)
                defer { h.tearDown() }
                var frames: [UIImage] = []
                h.viewModel.suggestions = [TextSuggestion(text: "the", kind: .literal),
                                           TextSuggestion(text: "they", kind: .autocorrect),
                                           TextSuggestion(text: "then", kind: .prediction)]
                h.settle(0.25)
                frames.append(h.snapshot())
                h.viewModel.state = .recording
                h.viewModel.partialText = "meet me at five"
                h.feedVoice(seconds: 1.2)
                h.settle(0.2)
                frames.append(h.snapshot())
                h.viewModel.pressedBarControl = .confirm
                h.settle(0.3)
                frames.append(h.barSnapshot())
                h.viewModel.pressedBarControl = .cancel
                h.settle(0.3)
                frames.append(h.barSnapshot())
                h.viewModel.pressedBarControl = nil
                h.viewModel.toggleDictationTray(.style)
                h.settle(0.3)
                frames.append(h.barSnapshot())
                h.viewModel.toggleDictationTray(.language)
                h.settle(0.3)
                frames.append(h.barSnapshot())
                h.viewModel.state = .idle
                try save(sheet(frames), name: "bar-\(name)-\(dark ? "dark" : "light")", in: dir)
            }
        }
    }

    private func sheet(_ frames: [UIImage]) -> UIImage {
        let width = frames.map(\.size.width).max() ?? 402
        let height = frames.map(\.size.height).reduce(0, +) + CGFloat(frames.count - 1) * 6
        let format = UIGraphicsImageRendererFormat()
        format.scale = 3
        return UIGraphicsImageRenderer(size: CGSize(width: width, height: height), format: format).image { ctx in
            UIColor.magenta.withAlphaComponent(0.25).setFill()
            ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))
            var y: CGFloat = 0
            for f in frames {
                f.draw(at: CGPoint(x: 0, y: y))
                y += f.size.height + 6
            }
        }
    }

    private func snapshotDirectory() -> URL {
        let path = ProcessInfo.processInfo.environment["SCRIBBLE_SNAPSHOT_DIR"]
        let url = path.map { URL(fileURLWithPath: $0, isDirectory: true) }
            ?? FileManager.default.temporaryDirectory.appendingPathComponent("ScribbleSnapshots", isDirectory: true)
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    private func save(_ image: UIImage, name: String, in dir: URL) throws {
        let data = try XCTUnwrap(image.pngData())
        try data.write(to: dir.appendingPathComponent(name + ".png"))
        let attachment = XCTAttachment(image: image)
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }
}

/// The SwiftUI bar over the UIKit key grid, as `KeyboardViewController` stacks them, on a stand-in for the system
/// keyboard platter, in a real window.
@MainActor
private final class BarHarness {
    let window: UIWindow
    let viewModel = KeyboardViewModel()
    let width: CGFloat
    private let barHeight: CGFloat
    private let hosting: UIHostingController<KeyboardView>

    init(dark: Bool, width: CGFloat) throws {
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        self.width = width
        viewModel.updateLayoutWidth(width)
        viewModel.dictationVisualStyle = .scribble
        let metrics = viewModel.layoutMetrics
        barHeight = metrics.suggestionBarHeight
        window = UIWindow(windowScene: scene)
        window.frame = CGRect(x: 0, y: 80, width: width, height: metrics.totalHeight)
        window.overrideUserInterfaceStyle = dark ? .dark : .light
        window.windowLevel = .alert + 1
        let root = UIViewController()
        // The system keyboard platter (sampled from iOS 27 screenshots).
        root.view.backgroundColor = dark ? UIColor(red: 0.133, green: 0.133, blue: 0.137, alpha: 1)
            : UIColor(red: 0.886, green: 0.89, blue: 0.91, alpha: 1)
        window.rootViewController = root
        window.isHidden = false
        hosting = UIHostingController(rootView: KeyboardView(viewModel: viewModel))
        hosting.safeAreaRegions = []
        hosting.view.backgroundColor = KeyboardTouchSurface.color
        hosting.view.frame = CGRect(x: 0, y: 0, width: width, height: barHeight)
        root.addChild(hosting)
        root.view.addSubview(hosting.view)
        hosting.didMove(toParent: root)
        let grid = NativeKeyboardGridView(frame: CGRect(x: 0, y: barHeight, width: width, height: metrics.totalHeight - barHeight))
        grid.page = .letters
        root.view.addSubview(grid)
        grid.layoutIfNeeded()
        settle(0.1)
    }

    func settle(_ seconds: TimeInterval) {
        RunLoop.main.run(until: Date().addingTimeInterval(seconds))
    }

    func feedVoice(seconds: TimeInterval) {
        var t: TimeInterval = 0
        while t < seconds {
            t += 1.0 / 24.0
            viewModel.pushSyntheticSample(KeyboardViewModel.syntheticLevel(at: t))
            RunLoop.main.run(until: Date().addingTimeInterval(1.0 / 24.0))
        }
    }

    func snapshot() -> UIImage { render(rect: window.rootViewController!.view!.bounds) }

    func barSnapshot() -> UIImage { render(rect: CGRect(x: 0, y: 0, width: width, height: barHeight + 8)) }

    private func render(rect: CGRect) -> UIImage {
        let view = window.rootViewController!.view!
        let format = UIGraphicsImageRendererFormat()
        format.scale = 3
        return UIGraphicsImageRenderer(bounds: rect, format: format).image { _ in
            _ = view.drawHierarchy(in: view.bounds, afterScreenUpdates: true)
        }
    }

    func tearDown() {
        viewModel.state = .idle
        window.isHidden = true
    }
}
