import SwiftUI
import UIKit
import XCTest

/// The hand-drawn look of Aere's own keyboard controls (InkPanelControls.swift): outlines built once per size, the
/// checker shadow as one tiled image, the faces' colours in light and dark, the mic / ••• / Fix glyphs, and the
/// UIKit editing-panel keys.
@MainActor
final class InkPanelControlsTests: XCTestCase {
    override func setUp() {
        super.setUp()
        InkPathCache.removeAll()
    }

    // MARK: Path cache

    func testRoughRectIsBuiltOncePerSizeAndSeed() {
        let a = InkPathCache.roughRect(size: CGSize(width: 80, height: 58), radius: 10, seed: 7, outline: true)
        let b = InkPathCache.roughRect(size: CGSize(width: 80, height: 58), radius: 10, seed: 7, outline: true)
        XCTAssertTrue(a === b, "the same size and seed reuse the path")
        XCTAssertEqual(InkPathCache.count, 1)
        // Sizes within an eighth of a point draw the same outline.
        let c = InkPathCache.roughRect(size: CGSize(width: 80.04, height: 58), radius: 10, seed: 7, outline: true)
        XCTAssertTrue(a === c)
        let d = InkPathCache.roughRect(size: CGSize(width: 80, height: 58), radius: 10, seed: 8, outline: true)
        XCTAssertFalse(a === d, "another seed, another hand")
        XCTAssertNotEqual(a.boundingBoxOfPath, d.boundingBoxOfPath)
        _ = InkPathCache.roughRect(size: CGSize(width: 80, height: 58), radius: 10, seed: 7, outline: false)
        XCTAssertEqual(InkPathCache.count, 3, "fill and outline are cached apart")
    }

    func testCachedPathMatchesThePenAndIsPlacedInItsRect() {
        let size = CGSize(width: 120, height: 44)
        let cached = InkPathCache.roughRect(size: size, radius: 9, seed: 3, outline: false)
        let pen = InkPen.roughRect(CGRect(origin: .zero, size: size), radius: 9, seed: 3, outline: false)
        XCTAssertEqual(cached.boundingBoxOfPath, pen.boundingBoxOfPath)
        let placed = InkPathCache.roughRect(in: CGRect(x: 10, y: 20, width: 120, height: 44), radius: 9, seed: 3, outline: false)
        XCTAssertEqual(placed.boundingBoxOfPath.minX, pen.boundingBoxOfPath.minX + 10, accuracy: 0.001)
        XCTAssertEqual(placed.boundingBoxOfPath.minY, pen.boundingBoxOfPath.minY + 20, accuracy: 0.001)
        // The outline stays close to its rect (it never spills into a neighbour's 8 pt gap).
        let outline = InkPathCache.roughRect(size: size, radius: 9, seed: 3, outline: true, overshoot: 1.1, lapScale: 0.7)
        XCTAssertTrue(CGRect(origin: .zero, size: size).insetBy(dx: -2.5, dy: -2.5).contains(outline.boundingBoxOfPath))
    }

    func testCacheStaysBounded() {
        for i in 0..<(InkPathCache.limit + 40) {
            _ = InkPathCache.roughRect(size: CGSize(width: 40 + CGFloat(i), height: 30), radius: 8, seed: 1, outline: false)
        }
        XCTAssertLessThanOrEqual(InkPathCache.count, InkPathCache.limit)
    }

    func testShapeUsesTheCache() {
        let shape = InkCachedRoughShape(seed: 5, cornerRadius: nil, outline: true)
        _ = shape.path(in: CGRect(x: 0, y: 0, width: 60, height: 30))
        _ = shape.path(in: CGRect(x: 4, y: 4, width: 60, height: 30))
        XCTAssertEqual(InkPathCache.count, 1, "moving a shape doesn't rebuild its outline")
    }

    // MARK: Checker shadow

    func testShadowIsOnlyWhatTheFaceDoesntCover() {
        let size = CGSize(width: 80, height: 50)
        let crescent = InkPathCache.shadowCrescent(size: size, radius: 10, seed: 4, offset: 2)
        XCTAssertFalse(crescent.contains(CGPoint(x: 40, y: 25)), "nothing under the (translucent) face")
        XCTAssertTrue(crescent.contains(CGPoint(x: 40, y: 51.2)), "a band below the face")
        XCTAssertTrue(crescent.contains(CGPoint(x: 81.2, y: 25)), "and to its right")
        XCTAssertTrue(crescent === InkPathCache.shadowCrescent(size: size, radius: 10, seed: 4, offset: 2), "cached")
    }

    func testCheckerIsOneSmallTiledImage() {
        let a = InkCheckerPaint.image(dark: false, alpha: 0.5, scale: 3)
        let b = InkCheckerPaint.image(dark: false, alpha: 0.5, scale: 3)
        XCTAssertTrue(a === b)
        XCTAssertEqual(a.size, CGSize(width: 2, height: 2))
        XCTAssertEqual(a.scale, 3)
        XCTAssertFalse(InkCheckerPaint.image(dark: true, alpha: 0.42, scale: 3) === a)
    }

    // MARK: Colours

    func testFaceColoursReadOnThePlatter() {
        for dark in [false, true] {
            let colors = InkBarColors(dark: dark)
            let card = InkFaceStyle(.card, colors: colors, dark: dark)
            XCTAssertEqual(card.face, colors.card, "cards use the key face")
            XCTAssertEqual(card.label, colors.ink, "labels use the keys' label colour")
            XCTAssertFalse(card.hatched)
            let selected = InkFaceStyle(.selected, colors: colors, dark: dark)
            XCTAssertEqual(selected.outline, colors.accent, "chosen = outlined in red")
            XCTAssertTrue(selected.hatched, "and scribbled in")
            let prominent = InkFaceStyle(.prominent, colors: colors, dark: dark)
            XCTAssertEqual(prominent.face, colors.ink)
            XCTAssertEqual(prominent.label, colors.onInk)
            let quiet = InkFaceStyle(.quiet, colors: colors, dark: dark)
            XCTAssertEqual(quiet.face, Color.clear)
            XCTAssertEqual(quiet.outline, colors.faint)
            XCTAssertEqual(InkFaceStyle(.quiet, colors: colors, dark: dark, highContrast: true).outline, colors.ink,
                           "Increase Contrast: full ink")
            let chip = InkFaceStyle(.chip, colors: colors, dark: dark)
            XCTAssertLessThan(chip.lineWidth, card.lineWidth, "the bar's chips are the lightest touch")
            XCTAssertEqual(chip.outline, colors.faint)
        }
    }

    // MARK: Glyphs

    func testGlyphsDrawInsideTheirBoxAndDontShimmer() {
        let box = CGRect(x: 0, y: 0, width: 13, height: 19)
        let mic = InkMicGlyph().path(in: box)
        XCTAssertFalse(mic.isEmpty)
        XCTAssertTrue(box.insetBy(dx: -1.5, dy: -1.5).contains(mic.boundingRect), "\(mic.boundingRect)")
        XCTAssertEqual(mic.boundingRect, InkMicGlyph().path(in: box).boundingRect, "same seed, same mic")
        XCTAssertGreaterThan(mic.boundingRect.height, box.height * 0.9, "the mic fills its height")

        let dotsBox = CGRect(x: 0, y: 0, width: 18, height: 6)
        let dots = InkDots().path(in: dotsBox)
        XCTAssertTrue(dotsBox.insetBy(dx: -1, dy: -1).contains(dots.boundingRect))

        let markBox = CGRect(x: 0, y: 0, width: 16, height: 16)
        for design in AereFixMark.Design.allCases {
            let mark = AereFixMark(design: design).path(in: markBox)
            XCTAssertFalse(mark.isEmpty, "\(design)")
            XCTAssertTrue(markBox.insetBy(dx: -1, dy: -1).contains(mark.boundingRect), "\(design): \(mark.boundingRect)")
            XCTAssertEqual(mark.boundingRect, AereFixMark(design: design).path(in: markBox).boundingRect, "same seed, same mark")
            XCTAssertTrue(AereFixMark.cached(design, side: 16, seed: 29) === AereFixMark.cached(design, side: 16, seed: 29),
                          "built once per size")
        }
        XCTAssertEqual(AereFixMark().design, AereFixMark.chosen)
        XCTAssertNil(AereFixMark.reviewOverride, "reviews put the chosen design back")
    }

    // MARK: Hand-drawn icons

    func testEveryAereControlIconIsHandDrawn() {
        let vm = KeyboardViewModel()
        vm.hasFullAccess = true
        var names = vm.moreMenuEntries().map(\.systemImage)
        names += ["textformat.123", "doc.on.clipboard", "wand.and.stars", "text.viewfinder", "character.cursor.ibeam",
                  "keyboard.onehanded.left", "keyboard.onehanded.right", "eyeglasses", "rectangle.split.2x1", "rectangle",
                  "clock.arrow.circlepath", "photo", "text.insert", "pin", "trash", "arrow.uturn.backward", "key.fill",
                  "link", "text.badge.plus", "arrow.up.left.and.arrow.down.right"]
        names += WritingTool.allCases.map(\.systemImage)
        names += EditingAction.allCases.compactMap(\.systemImage)
        names += [ClipPart.link, .phone, .email, .address].map(\.systemImage)
        for name in Set(names) {
            XCTAssertTrue(InkIcon.has(name), "\(name) needs a hand drawing")
        }
    }

    func testIconsDrawInsideTheirBoxOncePerSize() throws {
        for name in InkIcon.names {
            let path = try XCTUnwrap(InkIcon.path(name, size: 22), name)
            XCTAssertFalse(path.isEmpty, name)
            XCTAssertTrue(CGRect(x: 0, y: 0, width: 22, height: 22).insetBy(dx: -2, dy: -2).contains(path.boundingBoxOfPath),
                          "\(name): \(path.boundingBoxOfPath)")
            XCTAssertTrue(path === InkIcon.path(name, size: 22), "\(name) is built once")
        }
        XCTAssertNil(InkIcon.path("not.a.symbol", size: 22))
        let image = try XCTUnwrap(InkIcon.templateImage("trash", size: 16, lineWidth: 1.4))
        XCTAssertEqual(image.renderingMode, .alwaysTemplate, "UIKit tints it with the label colour")
        XCTAssertTrue(image === InkIcon.templateImage("trash", size: 16, lineWidth: 1.4))
    }

    // MARK: UIKit panel keys

    func testPanelKeyBuildsItsOutlineOncePerSize() throws {
        let key = PanelKeyButton(action: .copy)
        key.overrideUserInterfaceStyle = .light
        key.frame = CGRect(x: 0, y: 0, width: 90, height: 46)
        key.layoutIfNeeded()
        let ink = try XCTUnwrap(key.inkLayers)
        XCTAssertEqual(ink.buildCount, 1)
        XCTAssertNotNil(ink.outline.path)
        key.setNeedsLayout(); key.layoutIfNeeded()
        key.frame.origin = CGPoint(x: 100, y: 0)
        key.layoutIfNeeded()
        XCTAssertEqual(ink.buildCount, 1, "moving or re-laying out the key reuses its paths")
        key.frame.size.width = 120
        key.layoutIfNeeded()
        XCTAssertEqual(ink.buildCount, 2, "a new size draws a new outline")
        XCTAssertEqual(key.accessibilityIdentifier, "keyboard.editing.copy", "identifiers unchanged")
    }

    func testPanelKeyShowsOnAndPressed() throws {
        let key = PanelKeyButton(action: .select)
        key.frame = CGRect(x: 0, y: 0, width: 90, height: 46)
        key.layoutIfNeeded()
        let ink = try XCTUnwrap(key.inkLayers)
        XCTAssertTrue(ink.wash.isHidden, "off and not pressed: no scribble")
        key.isOn = true
        XCTAssertFalse(ink.wash.isHidden, "on: scribbled in red")
        XCTAssertTrue(key.accessibilityTraits.contains(.selected))
        key.isOn = false
        key.touchesBegan([], with: nil)
        XCTAssertFalse(ink.wash.isHidden, "pressed: an ink wash")
        XCTAssertNotEqual(ink.push.affineTransform(), .identity, "pressed: pushed onto its shadow")
        key.touchesCancelled([], with: nil)
        XCTAssertEqual(ink.push.affineTransform(), .identity)
    }

    // MARK: Renders for review

    /// The bar's chips (✨ Fix with Aere's own mark, Fixing…, Paste, an emoji, a notice with its action, Restore, the
    /// scribbled-through delete preview) and the mic, plus panel states the simulator can't reach (scan results, a
    /// clip), in light and dark at the iPhone, closed-Duo and unfolded-Duo widths. PNGs go to
    /// `TEST_RUNNER_INK_SNAPSHOT_DIR=<dir>` (otherwise the test's tmp dir).
    func testRenderInkControlsForReview() throws {
        let path = ProcessInfo.processInfo.environment["INK_SNAPSHOT_DIR"]
        let dir = path.map { URL(fileURLWithPath: $0, isDirectory: true) }
            ?? FileManager.default.temporaryDirectory.appendingPathComponent("InkSnapshots", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        for (name, width) in [("iPhone", CGFloat(402)), ("duoClosed", 452), ("duoUnfolded", 800), ("duoUnfoldedFull", 800)] {
            useSplitKeyboard(name == "duoUnfolded")
            for dark in [false, true] {
                let h = try InkHarness(dark: dark, width: width)
                defer { h.tearDown() }
                var frames: [UIImage] = []
                let vm = h.viewModel
                vm.suggestions = [TextSuggestion(chip: .proofread, label: "Fix", systemImage: "sparkles"),
                                  TextSuggestion(text: "the", kind: .prediction),
                                  TextSuggestion(text: "then", kind: .prediction)]
                h.settle(0.2); frames.append(h.barSnapshot())
                vm.suggestions = [TextSuggestion(chip: .proofread, label: "Fixing…", systemImage: "sparkles"),
                                  TextSuggestion(chip: .paste(.text), label: "Paste", systemImage: "doc.on.clipboard"),
                                  TextSuggestion(chip: .insert("🍕", replacing: 6, trailingSpace: true), label: "🍕")]
                h.settle(0.2); frames.append(h.barSnapshot())
                vm.suggestions = []
                vm.showBarNotice(BarNotice(message: "Fixed", actionTitle: "Undo", action: .undoReplacement))
                h.settle(0.2); frames.append(h.barSnapshot())
                vm.keysBarContent = .notice(message: "Deleted “brown fox”", actionTitle: "Restore")
                h.settle(0.2); frames.append(h.barSnapshot())
                vm.keysBarContent = .deleteSwipe(kept: "the quick ", doomed: "brown fox")
                h.settle(0.2); frames.append(h.barSnapshot())
                vm.keysBarContent = nil

                vm.hasFullAccess = true
                vm.barTools.recentPaste = "Gate B12, 6:40 pm"
                vm.barTools.scanPhase = .results(ScannedText(lines: ["Open 9 to 5", "Monday to Friday", "Closed Sundays"]))
                vm.barTools.scanSelected = [1]
                vm.barTools.panel = .scanText
                frames.append(h.panelSnapshot())
                vm.barTools.panel = .clipboard
                frames.append(h.panelSnapshot())
                vm.barTools.panel = .menu
                frames.append(h.panelSnapshot())
                vm.barTools.panel = nil
                frames.append(h.editingSnapshot())
                frames.append(iconSheet(dark: dark, width: width))
                try save(sheet(frames), name: "ink-render-\(name)-\(dark ? "dark" : "light")", in: dir)
            }
        }
    }

    /// Every hand-drawn icon at tile size on the platter.
    private func iconSheet(dark: Bool, width: CGFloat) -> UIImage {
        let names = InkIcon.names.sorted()
        let cell: CGFloat = 34
        let perRow = max(1, Int(width / cell))
        let rows = (names.count + perRow - 1) / perRow
        let format = UIGraphicsImageRendererFormat()
        format.scale = 3
        return UIGraphicsImageRenderer(size: CGSize(width: width, height: CGFloat(rows) * cell), format: format).image { ctx in
            (dark ? UIColor(red: 0.133, green: 0.133, blue: 0.137, alpha: 1) : UIColor(red: 0.886, green: 0.89, blue: 0.91, alpha: 1)).setFill()
            ctx.fill(CGRect(x: 0, y: 0, width: width, height: CGFloat(rows) * cell))
            for (i, name) in names.enumerated() {
                guard let image = InkIcon.templateImage(name, size: 22, lineWidth: 1.5) else { continue }
                let tinted = image.withTintColor(dark ? .white : .black, renderingMode: .alwaysOriginal)
                tinted.draw(at: CGPoint(x: CGFloat(i % perRow) * cell + 4, y: CGFloat(i / perRow) * cell + 4))
            }
        }
    }

    /// The three Fix mark designs side by side: in a bar chip at chip size (as "Fix" and "Fixing…") and large, on the
    /// light and dark platters. Saved as `fix-icon-options.png` (`TEST_RUNNER_INK_SNAPSHOT_DIR`).
    func testRenderFixMarkOptions() throws {
        let path = ProcessInfo.processInfo.environment["INK_SNAPSHOT_DIR"]
        let dir = path.map { URL(fileURLWithPath: $0, isDirectory: true) }
            ?? FileManager.default.temporaryDirectory.appendingPathComponent("InkSnapshots", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let designs = AereFixMark.Design.allCases
        let column: CGFloat = 260, rowHeight: CGFloat = 250, top: CGFloat = 34
        let size = CGSize(width: column * CGFloat(designs.count), height: top + rowHeight * 2)
        let format = UIGraphicsImageRendererFormat()
        format.scale = 3
        let image = UIGraphicsImageRenderer(size: size, format: format).image { ctx in
            let cg = ctx.cgContext
            UIColor.white.setFill(); ctx.fill(CGRect(origin: .zero, size: size))
            for (i, design) in designs.enumerated() {
                let title = design == AereFixMark.chosen ? "\(design.rawValue) (default)" : design.rawValue
                (title as NSString).draw(at: CGPoint(x: CGFloat(i) * column + 12, y: 8),
                                         withAttributes: [.font: UIFont.systemFont(ofSize: 15, weight: .semibold)])
            }
            for (r, dark) in [false, true].enumerated() {
                let y0 = top + CGFloat(r) * rowHeight
                let platter = dark ? UIColor(red: 0.133, green: 0.133, blue: 0.137, alpha: 1)
                    : UIColor(red: 0.886, green: 0.89, blue: 0.91, alpha: 1)
                let ink: UIColor = dark ? .white : .black
                let faint = UIColor(InkBarColors(dark: dark).faint)
                platter.setFill(); ctx.fill(CGRect(x: 0, y: y0, width: size.width, height: rowHeight))
                for (i, design) in designs.enumerated() {
                    let x0 = CGFloat(i) * column
                    for (k, label) in ["Fix", "Fixing…"].enumerated() {
                        // The bar chip: subtle rough capsule, a 14 pt mark, the label.
                        let chip = CGRect(x: x0 + 16, y: y0 + 16 + CGFloat(k) * 42, width: label == "Fix" ? 92 : 128, height: 30)
                        cg.addPath(InkPathCache.roughRect(in: chip, radius: 15, seed: 73, wobble: 0.55, outline: true,
                                                          overshoot: 1.1, lapScale: 0.7))
                        cg.setStrokeColor(faint.cgColor); cg.setLineWidth(1); cg.strokePath()
                        let mark = CGRect(x: chip.minX + 14, y: chip.midY - 7, width: 14, height: 14)
                        cg.addPath(AereFixMark(design: design).path(in: mark).cgPath)
                        cg.setStrokeColor(ink.cgColor); cg.setLineWidth(1.45); cg.setLineCap(.round); cg.setLineJoin(.round)
                        cg.strokePath()
                        (label as NSString).draw(at: CGPoint(x: mark.maxX + 5, y: chip.midY - 10.5),
                                                 withAttributes: [.font: UIFont.systemFont(ofSize: 17, weight: .semibold),
                                                                  .foregroundColor: ink])
                    }
                    // Large.
                    let big = CGRect(x: x0 + 70, y: y0 + 112, width: 120, height: 120)
                    cg.addPath(AereFixMark(design: design).path(in: big).cgPath)
                    cg.setStrokeColor(ink.cgColor); cg.setLineWidth(5); cg.strokePath()
                }
            }
        }
        try save(image, name: "fix-icon-options", in: dir)

        // The loop in the real bar (Fix and Fixing… chips), light and dark.
        AereFixMark.reviewOverride = .loop
        defer { AereFixMark.reviewOverride = nil }
        var frames: [UIImage] = []
        for dark in [false, true] {
            let h = try InkHarness(dark: dark, width: 402)
            defer { h.tearDown() }
            h.viewModel.suggestions = [TextSuggestion(chip: .proofread, label: "Fix", systemImage: "sparkles"),
                                       TextSuggestion(text: "the", kind: .prediction),
                                       TextSuggestion(text: "then", kind: .prediction)]
            h.settle(0.2); frames.append(h.barSnapshot())
            h.viewModel.suggestions = [TextSuggestion(chip: .proofread, label: "Fixing…", systemImage: "sparkles"),
                                       TextSuggestion(text: "the", kind: .prediction),
                                       TextSuggestion(text: "then", kind: .prediction)]
            h.settle(0.2); frames.append(h.barSnapshot())
        }
        try save(sheet(frames), name: "fix-icon-loop-bar", in: dir)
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

    private func save(_ image: UIImage, name: String, in dir: URL) throws {
        let data = try XCTUnwrap(image.pngData())
        try data.write(to: dir.appendingPathComponent(name + ".png"))
        let attachment = XCTAttachment(image: image)
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }
}

/// The bar over a stand-in for the system platter, and the ••• panel below it, in a real window (as
/// `KeyboardViewController` stacks them).
@MainActor
private final class InkHarness {
    let window: UIWindow
    let viewModel = KeyboardViewModel()
    let width: CGFloat
    private let barHeight: CGFloat
    private let panelHeight: CGFloat
    private let hosting: UIHostingController<KeyboardView>
    private let panel: UIHostingController<BarPanelView>

    init(dark: Bool, width: CGFloat) throws {
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        self.width = width
        viewModel.updateLayoutWidth(width)
        let metrics = viewModel.layoutMetrics
        barHeight = metrics.suggestionBarHeight
        panelHeight = metrics.totalHeight - barHeight
        window = UIWindow(windowScene: scene)
        window.frame = CGRect(x: 0, y: 80, width: width, height: metrics.totalHeight)
        window.overrideUserInterfaceStyle = dark ? .dark : .light
        window.windowLevel = .alert + 1
        let root = UIViewController()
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
        panel = UIHostingController(rootView: BarPanelView(viewModel: viewModel, tools: viewModel.barTools))
        panel.safeAreaRegions = []
        panel.view.backgroundColor = KeyboardTouchSurface.color
        panel.view.frame = CGRect(x: 0, y: barHeight, width: width, height: panelHeight)
        root.addChild(panel)
        root.view.addSubview(panel.view)
        panel.didMove(toParent: root)
        settle(0.1)
    }

    func settle(_ seconds: TimeInterval) {
        RunLoop.main.run(until: Date().addingTimeInterval(seconds))
    }

    /// The editing panel (Select on, Copy disabled) and the one-handed rail over the keys' area.
    func editingSnapshot() -> UIImage {
        let m = viewModel.layoutMetrics
        let root = window.rootViewController!.view!
        let area = CGRect(x: 0, y: barHeight, width: width, height: panelHeight)
        let editing = KeyboardEditingPanelView(frame: area.insetBy(dx: 0, dy: 0))
        editing.apply(EditingPanelState(isSelecting: true, canCopy: false, canPaste: true), metrics: m, top: 0,
                      dark: window.traitCollection.userInterfaceStyle == .dark)
        editing.button(for: .wordRight)?.touchesBegan([], with: nil) // one key shown pressed
        root.addSubview(editing)
        let rail = OneHandedRailView(frame: CGRect(x: 0, y: barHeight, width: 54, height: panelHeight))
        rail.configure(keysOn: .right, contentTop: 0, contentHeight: panelHeight, dark: false)
        root.addSubview(rail)
        editing.layoutIfNeeded(); rail.layoutIfNeeded()
        settle(0.15)
        let image = render(rect: CGRect(x: 0, y: 0, width: width, height: barHeight + panelHeight))
        editing.button(for: .wordRight)?.touchesCancelled([], with: nil)
        editing.removeFromSuperview(); rail.removeFromSuperview()
        return image
    }

    func barSnapshot() -> UIImage { render(rect: CGRect(x: 0, y: 0, width: width, height: barHeight + 4)) }

    func panelSnapshot() -> UIImage {
        settle(0.25)
        return render(rect: CGRect(x: 0, y: 0, width: width, height: barHeight + panelHeight))
    }

    private func render(rect: CGRect) -> UIImage {
        let view = window.rootViewController!.view!
        let format = UIGraphicsImageRendererFormat()
        format.scale = 3
        return UIGraphicsImageRenderer(bounds: rect, format: format).image { _ in
            _ = view.drawHierarchy(in: view.bounds, afterScreenUpdates: true)
        }
    }

    func tearDown() {
        viewModel.barTools.panel = nil
        window.isHidden = true
    }
}
