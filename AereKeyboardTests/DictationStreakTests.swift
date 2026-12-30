import SwiftUI
import UIKit
import XCTest

/// Dictation visual styles (scribble / bars / dither / light): style selection, level → intensity mapping and smoothing,
/// the voice → shape curve, the siriwave-derived undulation, the light renderer (pixel checks), accessibility
/// fallbacks, the streak view's lifecycle and placement, a render-cost check, and a harness that writes PNG
/// snapshots (full keyboard per style, the bar at silence / mid / loud in light and dark, Reduce Transparency,
/// 4-frame sequences showing the ripple, and a large render on black beside
/// docs/reference/siri_new_orb_reference.webp). Set `TEST_RUNNER_STREAK_SNAPSHOT_DIR=/some/dir` on
/// `xcodebuild test` to choose where they go (default: the test process's temporary directory; they are also
/// attached to the test result).
@MainActor
final class DictationStreakTests: XCTestCase {
    private static let styleKey = "keyboard.dictationVisualStyle"
    private var savedStyle: Any?

    override func setUp() async throws {
        try await super.setUp()
        savedStyle = AppGroupConfig.defaults.object(forKey: Self.styleKey)
    }

    override func tearDown() async throws {
        if let savedStyle {
            AppGroupConfig.defaults.set(savedStyle, forKey: Self.styleKey)
        } else {
            AppGroupConfig.defaults.removeObject(forKey: Self.styleKey)
        }
        try await super.tearDown()
    }

    // MARK: - Style selection

    func testGlowStyleIsPresentedAsLight() {
        XCTAssertEqual(DictationVisualStyle.glow.title, "Light")
        XCTAssertEqual(DictationVisualStyle.glow.rawValue, "glow", "stored value stays compatible")
        XCTAssertEqual(DictationVisualStyle.allCases.map(\.title), ["Scribble", "Bars", "Dither", "Light"])
    }

    func testViewModelReadsVisualStyleOnRefresh() {
        let vm = KeyboardViewModel()
        for style in DictationVisualStyle.allCases {
            AppGroupConfig.dictationVisualStyle = style
            vm.refreshState(hasFullAccess: true, needsInputModeSwitchKey: false, traits: FieldTraits())
            XCTAssertEqual(vm.dictationVisualStyle, style, "refreshState must pick up the app's \(style) choice")
        }
    }

    func testVisualStyleDefaultsToScribble() {
        AppGroupConfig.defaults.removeObject(forKey: Self.styleKey)
        let vm = KeyboardViewModel()
        vm.refreshState(hasFullAccess: true, needsInputModeSwitchKey: false, traits: FieldTraits())
        XCTAssertEqual(vm.dictationVisualStyle, .scribble)
        AppGroupConfig.defaults.set("sparkles", forKey: Self.styleKey) // unknown value → default
        vm.refreshState(hasFullAccess: true, needsInputModeSwitchKey: false, traits: FieldTraits())
        XCTAssertEqual(vm.dictationVisualStyle, .scribble)
    }

    // MARK: - Level mapping and smoothing

    func testSilenceMapsToZeroAndFullVoiceToOne() {
        XCTAssertEqual(StreakLevel.normalized(0.12), 0, accuracy: 0.0001)
        XCTAssertEqual(StreakLevel.normalized(0.14), 0, accuracy: 0.0001, "the 0.14 reset value is silence")
        XCTAssertEqual(StreakLevel.normalized(0.0), 0, accuracy: 0.0001)
        XCTAssertEqual(StreakLevel.normalized(1.0), 1, accuracy: 0.0001)
        XCTAssertEqual(StreakLevel.normalized(1.7), 1, accuracy: 0.0001)
        XCTAssertGreaterThan(StreakLevel.normalized(0.4), 0.4, "normal speech gets a perceptual lift")
    }

    func testNormalizedLevelIsMonotonic() {
        var previous: CGFloat = -1
        for step in 0...100 {
            let value = StreakLevel.normalized(0.12 + CGFloat(step) / 100 * 0.88)
            XCTAssertGreaterThanOrEqual(value, previous)
            previous = value
        }
    }

    func testIntensityUsesPeakOfNewestSamples() {
        let quietThenLoud: [CGFloat] = Array(repeating: 0.12, count: 25) + [0.2, 0.9, 0.3]
        XCTAssertEqual(StreakLevel.intensity(from: quietThenLoud), StreakLevel.normalized(0.9), accuracy: 0.0001)
        let loudThenQuiet: [CGFloat] = [0.9] + Array(repeating: 0.12, count: 27)
        XCTAssertEqual(StreakLevel.intensity(from: loudThenQuiet), 0, accuracy: 0.0001, "old peaks must not keep it lit")
        XCTAssertEqual(StreakLevel.intensity(from: []), 0)
    }

    func testSmootherAttacksFasterThanItReleases() {
        var up = StreakLevelSmoother()
        XCTAssertGreaterThan(up.step(toward: 1), 0.5, "fast attack")
        var down = StreakLevelSmoother(value: 1)
        XCTAssertGreaterThan(down.step(toward: 0), 0.75, "gentle decay")
        for _ in 0..<40 { _ = down.step(toward: 0) }
        XCTAssertLessThan(down.value, 0.01, "settles back to silence within ~2 s at 24 Hz")
        var clamped = StreakLevelSmoother()
        for _ in 0..<50 { _ = clamped.step(toward: 5) }
        XCTAssertLessThanOrEqual(clamped.value, 1, "targets are clamped")
    }

    func testShapeGrowsWithVoice() {
        let quiet = StreakShape.at(intensity: 0)
        let mid = StreakShape.at(intensity: 0.5)
        let loud = StreakShape.at(intensity: 1)
        for (a, b) in [(quiet, mid), (mid, loud)] {
            XCTAssertLessThan(a.lengthFraction, b.lengthFraction, "lengthens")
            XCTAssertLessThan(a.thickness, b.thickness, "thickens")
            XCTAssertLessThan(a.brightness, b.brightness, "brightens")
            XCTAssertLessThan(a.bloom, b.bloom)
            XCTAssertLessThan(a.wobbleGain, b.wobbleGain, "ripples more")
            XCTAssertLessThan(a.speed, b.speed)
        }
        XCTAssertLessThan(quiet.thickness, 1, "silence: a thin line")
        XCTAssertGreaterThan(quiet.brightness, 0.4, "the line stays visible while recording")
        XCTAssertLessThan(quiet.lengthFraction, 0.4)
        XCTAssertEqual(loud.lengthFraction, 1, accuracy: 0.0001, "full voice: the whole available width")
        XCTAssertLessThanOrEqual(loud.brightness, 1)
        XCTAssertEqual(StreakShape.at(intensity: -2), StreakShape.at(intensity: 0))
        XCTAssertEqual(StreakShape.at(intensity: 7), StreakShape.at(intensity: 1))
    }

    // MARK: - Undulation (siriwave iOS 9 curve)

    func testAttenuationMatchesSiriwave() {
        XCTAssertEqual(StreakWobble.attenuation(0), 1, accuracy: 0.0001)
        XCTAssertEqual(StreakWobble.attenuation(2), pow(4.0 / 8.0, 4), accuracy: 0.0001)
        XCTAssertEqual(StreakWobble.attenuation(-3), StreakWobble.attenuation(3), accuracy: 0.0001, "symmetric")
        XCTAssertLessThan(StreakWobble.attenuation(6), 0.01, "bumps are local")
    }

    func testWobbleIsBoundedDeterministicAndKeepsMoving() {
        var a = StreakWobble(seed: 42), b = StreakWobble(seed: 42)
        XCTAssertEqual(a, b, "seeded: reproducible")
        let samples = stride(from: -1.0, through: 1.0, by: 0.05).map { CGFloat($0) }
        var maxima: [CGFloat] = []
        var profiles: [[CGFloat]] = []
        for _ in 0..<600 { // 10 s at 60 Hz: every bump despawns and respawns several times
            a.advance(by: 1.0 / 60, speed: 0.6)
            b.advance(by: 1.0 / 60, speed: 0.6)
            let profile = samples.map { a.value(at: $0) }
            for value in profile {
                XCTAssertGreaterThanOrEqual(value, 0)
                XCTAssertLessThanOrEqual(value, 1)
            }
            maxima.append(profile.max() ?? 0)
            profiles.append(profile)
        }
        XCTAssertEqual(a, b)
        XCTAssertGreaterThan(maxima.suffix(120).min() ?? 0, 0.02, "bumps respawn one at a time: never flat")
        XCTAssertNotEqual(profiles[100], profiles[130], "the ripple moves")
        XCTAssertNotEqual(StreakWobble(seed: 1), StreakWobble(seed: 2))
    }

    // MARK: - Renderer

    func testStreakIsBrightestAtItsCentreAndTapersToPoints() throws {
        let size = CGSize(width: 200, height: 40)
        let frame = StreakFrame(centre: CGPoint(x: 100, y: 20), length: 160, shape: .at(intensity: 0.7),
                                dark: true, showsBloom: true)
        let px = try pixels(of: XCTUnwrap(render(frame, size: size)))
        let centre = px.at(100, 20)
        XCTAssertGreaterThan(centre.a, 0.95)
        XCTAssertGreaterThan(centre.luma, 0.95, "white-hot core")
        XCTAssertLessThan(px.at(100, 20 + 9).a, centre.a * 0.6, "thin: falls off across the band")
        XCTAssertLessThan(px.at(100, 1).a, 0.02, "fades out before the view's top edge")
        XCTAssertLessThan(px.at(23, 20).a, centre.a * 0.25, "tapered tip")
        XCTAssertEqual(px.at(5, 20).a, 0, accuracy: 0.01, "nothing past the bloom")
        XCTAssertGreaterThan(px.at(60, 20).a, px.at(30, 20).a, "brighter towards the centre")
        // Warm on the left, cool on the right.
        let left = px.at(45, 20), right = px.at(155, 20)
        XCTAssertGreaterThan(left.r, left.b + 0.1, "warm left")
        XCTAssertGreaterThan(right.b, right.r + 0.1, "cool right")
    }

    func testLightKeyboardGetsADarkUnderGlow() throws {
        let size = CGSize(width: 200, height: 40)
        let base = StreakFrame(centre: CGPoint(x: 100, y: 20), length: 160, shape: .at(intensity: 0.5),
                               dark: false, showsBloom: true)
        var dark = base
        dark.dark = true
        let light = try pixels(of: XCTUnwrap(render(base, size: size)))
        let night = try pixels(of: XCTUnwrap(render(dark, size: size)))
        let lightEdge = light.at(100, 29), nightEdge = night.at(100, 29)
        XCTAssertGreaterThan(lightEdge.a, nightEdge.a, "extra coverage around the band on light")
        XCTAssertLessThan(lightEdge.luma, nightEdge.luma, "and it is darker, so the white reads on a light bar")
        XCTAssertGreaterThan(light.at(100, 20).luma, 0.9, "the core is still white")
    }

    func testReduceTransparencyRendersOnlyTheCrispCore() throws {
        let size = CGSize(width: 200, height: 40)
        var frame = StreakFrame(centre: CGPoint(x: 100, y: 20), length: 160, shape: .at(intensity: 0.6),
                                dark: true, showsBloom: true)
        let bloomed = try pixels(of: XCTUnwrap(render(frame, size: size)))
        frame.showsBloom = false
        let crisp = try pixels(of: XCTUnwrap(render(frame, size: size)))
        XCTAssertGreaterThan(crisp.at(100, 20).a, 0.7, "core kept")
        XCTAssertGreaterThan(bloomed.at(100, 27).a, 0.05)
        XCTAssertLessThan(crisp.at(100, 27).a, 0.01, "no bloom around it")
        XCTAssertEqual(crisp.at(10, 20).a, 0, accuracy: 0.01, "no bloom past the tips")
    }

    func testRippleChangesTheBandAlongItsLength() throws {
        let size = CGSize(width: 200, height: 40)
        let frame = StreakFrame(centre: CGPoint(x: 100, y: 20), length: 170, shape: .at(intensity: 0.9),
                                dark: true, showsBloom: false)
        var wobble = StreakWobble(seed: 7)
        wobble.advance(by: 0.4, speed: 0.6)
        let flat = try pixels(of: XCTUnwrap(render(frame, size: size)))
        let rippled = try pixels(of: XCTUnwrap(render(frame, size: size, wobble: wobble)))
        let columns = stride(from: 30, through: 170, by: 10)
        let differences = columns.map { abs(rippled.at($0, 22).a - flat.at($0, 22).a) }
        XCTAssertGreaterThan(differences.max() ?? 0, 0.05, "the undulation shapes the band")
    }

    func testRenderCostStaysSmall() throws {
        // The bar's light at 2x: well under a frame's budget even in an unoptimised Debug build.
        let size = CGSize(width: 290, height: 34)
        let frame = StreakFrame(centre: CGPoint(x: 145, y: 17), length: 245, shape: .at(intensity: 1),
                                dark: false, showsBloom: true)
        var wobble = StreakWobble()
        let canvas = StreakCanvas()
        _ = StreakRenderer.render(frame, wobble: wobble, size: size, scale: 2, canvas: canvas)
        XCTAssertEqual(canvas.pixels.count, 580 * 68 * 4, "one small reusable canvas (~160 KB of pixels)")
        let start = CACurrentMediaTime()
        let frames = 30
        for _ in 0..<frames {
            wobble.advance(by: 1.0 / 60, speed: 0.7)
            _ = StreakRenderer.render(frame, wobble: wobble, size: size, scale: 2, canvas: canvas)
        }
        let perFrame = (CACurrentMediaTime() - start) / Double(frames) * 1000
        print("[streak] render cost: \(String(format: "%.3f", perFrame)) ms / frame (loud, light, 2x)")
        XCTAssertLessThan(perFrame, 2.5, "per-frame work must stay small (Debug, simulator)")
    }

    // MARK: - Accessibility

    func testReduceMotionStopsRippleButKeepsBrightness() {
        let normal = StreakConfiguration.resolve(reduceMotion: false, reduceTransparency: false)
        let reduced = StreakConfiguration.resolve(reduceMotion: true, reduceTransparency: false)
        XCTAssertTrue(normal.animatesWobble)
        XCTAssertFalse(reduced.animatesWobble, "Reduce Motion: no undulation or wave")
        XCTAssertTrue(reduced.breathesBrightness, "brightness changes are not motion")
        XCTAssertTrue(reduced.showsBloom)
    }

    func testReduceTransparencyDropsBloom() {
        let config = StreakConfiguration.resolve(reduceMotion: false, reduceTransparency: true)
        XCTAssertFalse(config.showsBloom)
        XCTAssertTrue(config.animatesWobble)
    }

    // MARK: - View

    func testStreakAnimatesOnlyWhileActiveAndOnScreen() throws {
        let window = try makeWindow(size: CGSize(width: 300, height: 40))
        let streak = DictationStreakView(frame: CGRect(x: 0, y: 0, width: 260, height: 34))
        streak.apply(levels: silence, compact: false, configuration: .resolve(reduceMotion: false, reduceTransparency: false))
        streak.layoutIfNeeded()
        XCTAssertFalse(streak.isAnimating, "off screen: no frames")

        window.addSubview(streak)
        streak.layoutIfNeeded()
        XCTAssertTrue(streak.isAnimating)
        XCTAssertNotNil(streak.layer.contents, "draws its first frame immediately")

        streak.setActive(false)
        XCTAssertTrue(streak.isHidden)
        XCTAssertFalse(streak.isAnimating, "frames must stop when not recording")
        streak.setActive(true)
        XCTAssertTrue(streak.isAnimating)

        streak.removeFromSuperview()
        XCTAssertFalse(streak.isAnimating, "removed from the bar: frames stop")
        window.isHidden = true
    }

    /// Before the first sound (`WaitingForSound`): a frame is there, and nothing moves.
    func testStreakStandsStillWhileItWaitsForSound() throws {
        let window = try makeWindow(size: CGSize(width: 300, height: 40))
        defer { window.isHidden = true }
        let config = StreakConfiguration.resolve(reduceMotion: false, reduceTransparency: false)
        let streak = DictationStreakView(frame: CGRect(x: 0, y: 0, width: 260, height: 34))
        streak.apply(levels: silence, compact: false, isWaiting: true, configuration: config)
        window.addSubview(streak)
        streak.layoutIfNeeded()
        XCTAssertFalse(streak.isAnimating)
        XCTAssertNotNil(streak.layer.contents, "the line is there")
        XCTAssertEqual(streak.clock, 0)
        XCTAssertEqual(streak.layer.opacity, Float(WaitingForSound.opacity))

        streak.apply(levels: silence, compact: false, isWaiting: false, configuration: config)
        XCTAssertTrue(streak.isAnimating, "the first sound: it moves")
        XCTAssertEqual(streak.layer.opacity, 1)
        XCTAssertNotNil(streak.layer.animation(forKey: WaitingForSound.animationKey), "softly")

        let calm = StreakConfiguration.resolve(reduceMotion: true, reduceTransparency: false)
        streak.apply(levels: silence, compact: false, isWaiting: true, configuration: calm)
        streak.apply(levels: silence, compact: false, isWaiting: false, configuration: calm)
        XCTAssertEqual(streak.layer.opacity, 1)
        XCTAssertNil(streak.layer.animation(forKey: WaitingForSound.animationKey), "at once with Reduce Motion")
    }

    func testDisplayLinkDrivesFramesInRealTime() throws {
        let window = try makeWindow(size: CGSize(width: 300, height: 40))
        let streak = DictationStreakView(frame: CGRect(x: 0, y: 0, width: 260, height: 34))
        window.addSubview(streak)
        streak.apply(levels: silence, compact: false, configuration: .resolve(reduceMotion: false, reduceTransparency: false))
        streak.layoutIfNeeded()
        let before = streak.clock
        RunLoop.main.run(until: Date().addingTimeInterval(0.3))
        XCTAssertGreaterThan(streak.clock - before, 0.1, "the display link advances time")
        window.isHidden = true
        streak.removeFromSuperview()
    }

    func testVoiceDrivesStreakAndDecaysInSilence() throws {
        let window = try makeWindow(size: CGSize(width: 300, height: 40))
        let streak = DictationStreakView(frame: CGRect(x: 0, y: 0, width: 260, height: 34))
        window.addSubview(streak)
        streak.apply(levels: silence, compact: false, configuration: .resolve(reduceMotion: false, reduceTransparency: false))
        streak.layoutIfNeeded()
        settleFrames(streak, seconds: 0.5)
        let quiet = streak.bandFrame
        XCTAssertEqual(quiet.midX, 130, accuracy: 0.5, "centred without text")
        XCTAssertLessThan(quiet.height, 2.5, "silence: a thin line")
        feed(streak, level: 0.95, count: 10)
        settleFrames(streak, seconds: 0.4)
        let loud = streak.bandFrame
        XCTAssertGreaterThan(loud.width, quiet.width * 2.5, "loud voice stretches the light across the bar")
        XCTAssertGreaterThan(loud.height, quiet.height * 2.5, "and thickens it")
        XCTAssertGreaterThan(streak.lastFrame?.shape.brightness ?? 0, 0.9)
        XCTAssertGreaterThanOrEqual(loud.minX - loud.width * StreakRenderer.bloomOverhang / 2, 0,
                                    "bloom included, never past the view's edges (the ✕ / ✓ buttons)")
        XCTAssertLessThanOrEqual(loud.maxX + loud.width * StreakRenderer.bloomOverhang / 2, 260)
        feed(streak, level: 0.12, count: 60)
        settleFrames(streak, seconds: 0.5)
        XCTAssertLessThan(streak.intensity, 0.01)
        XCTAssertEqual(streak.bandFrame.width, quiet.width, accuracy: 1)
        window.isHidden = true
        streak.removeFromSuperview()
    }

    func testReduceMotionStreakIsStillButFollowsVoice() throws {
        let window = try makeWindow(size: CGSize(width: 300, height: 40))
        let streak = DictationStreakView(frame: CGRect(x: 0, y: 0, width: 260, height: 34))
        window.addSubview(streak)
        streak.apply(levels: silence, compact: false, configuration: .resolve(reduceMotion: true, reduceTransparency: false))
        streak.layoutIfNeeded()
        settleFrames(streak, seconds: 0.3)
        let wobble = streak.wobble
        let before = streak.bandFrame
        feed(streak, level: 0.85, count: 10)
        settleFrames(streak, seconds: 0.4)
        XCTAssertEqual(streak.wobble, wobble, "Reduce Motion: the ripple is frozen")
        XCTAssertEqual(streak.lastFrame?.waveAmplitude, 0, "and the centre line stays straight")
        XCTAssertEqual(streak.lastFrame?.thicknessBreath, 1)
        XCTAssertGreaterThan(streak.bandFrame.width, before.width * 2, "length still follows the voice")
        XCTAssertGreaterThan(streak.lastFrame?.shape.brightness ?? 0, 0.85, "brightness still follows the voice")
        window.isHidden = true
        streak.removeFromSuperview()
    }

    func testCompactStreakMovesAsideForTranscript() throws {
        let window = try makeWindow(size: CGSize(width: 300, height: 40))
        let streak = DictationStreakView(frame: CGRect(x: 0, y: 0, width: 260, height: 34))
        window.addSubview(streak)
        let config = StreakConfiguration.resolve(reduceMotion: false, reduceTransparency: false)
        streak.apply(levels: silence, compact: true, configuration: config)
        feed(streak, level: 0.95, count: 10)
        settleFrames(streak, seconds: 0.8)
        let band = streak.bandFrame
        XCTAssertLessThan(band.maxX + band.width * StreakRenderer.bloomOverhang / 2,
                          DictationStreakView.compactWidth + 2.5, "leading edge, clear of the text")
        XCTAssertGreaterThan(band.minX, 0)
        streak.apply(levels: silence, compact: false, configuration: config)
        settleFrames(streak, seconds: 0.8)
        XCTAssertEqual(streak.bandFrame.midX, 130, accuracy: 1, "glides back to the centre")
        window.isHidden = true
        streak.removeFromSuperview()
    }

    func testStreakNeverTakesTouches() {
        let streak = DictationStreakView(frame: CGRect(x: 0, y: 0, width: 240, height: 34))
        XCTAssertFalse(streak.isUserInteractionEnabled)
        XCTAssertNil(streak.hitTest(CGPoint(x: 120, y: 17), with: nil))
        XCTAssertTrue(streak.accessibilityElementsHidden)
    }

    // MARK: - Synthetic dictation hook

    func testSyntheticLevelStaysInEngineRange() {
        var sawSpeech = false
        for i in 0..<400 {
            let level = KeyboardViewModel.syntheticLevel(at: Double(i) / 40)
            XCTAssertGreaterThanOrEqual(level, 0.12)
            XCTAssertLessThanOrEqual(level, 1.0)
            if level > 0.6 { sawSpeech = true }
        }
        XCTAssertTrue(sawSpeech)
    }

    func testSyntheticDictationRecordsAndCancels() {
        let vm = KeyboardViewModel()
        vm.startSyntheticDictation(style: .glow)
        XCTAssertEqual(vm.state, .recording)
        XCTAssertEqual(vm.dictationVisualStyle, .glow)
        vm.cancelDictation()
        XCTAssertEqual(vm.state, .idle)
        XCTAssertFalse(vm.stopSyntheticDictation(), "already stopped")
    }

    // MARK: - Visual snapshots

    func testRenderDictationStyleSnapshots() throws {
        let dir = snapshotDirectory()
        for dark in [false, true] {
            for style in DictationVisualStyle.allCases {
                let harness = try KeyboardRenderHarness(style: style, dark: dark)
                harness.feedSyntheticVoice(until: 1.35)
                harness.settle(0.45)
                let image = harness.snapshot()
                try save(image, name: "keyboard_\(style == .glow ? "light_streak" : style.rawValue)_\(dark ? "dark" : "light")", in: dir)
                XCTAssertGreaterThan(image.size.height, 200)
                harness.tearDown()
            }
        }
        // With a partial transcript beside the streak.
        let text = try KeyboardRenderHarness(style: .glow, dark: true)
        text.viewModel.partialText = "Remind me to call mum at five"
        text.feedSyntheticVoice(until: 1.35)
        text.settle(0.6)
        try save(text.snapshot(), name: "keyboard_light_streak_dark_transcript", in: dir)
        try save(text.barSnapshot(), name: "streak_transcript_dark", in: dir)
        text.tearDown()
    }

    /// The bar alone, zoomed, at silence / mid / loud voice, light and dark (plus Reduce Transparency).
    func testRenderStreakLevelSnapshots() throws {
        let dir = snapshotDirectory()
        var crops: [String: Data] = [:]
        for dark in [false, true] {
            for (name, level) in [("silence", CGFloat(0.12)), ("mid", 0.42), ("loud", 0.95)] {
                let harness = try KeyboardRenderHarness(style: .glow, dark: dark)
                harness.feedConstant(level, samples: 30)
                harness.settle(0.4)
                let image = harness.barSnapshot()
                crops[name + "\(dark)"] = image.pngData()
                try save(image, name: "streak_\(name)_\(dark ? "dark" : "light")", in: dir)
                harness.tearDown()
            }
        }
        XCTAssertNotEqual(crops["silencetrue"], crops["loudtrue"], "voice must change the streak")
        XCTAssertNotEqual(crops["silencefalse"], crops["loudfalse"])
        // Reduce Transparency (no bloom), on bar-like backdrops.
        for dark in [true, false] {
            let window = try makeWindow(size: CGSize(width: 300, height: 44))
            window.overrideUserInterfaceStyle = dark ? .dark : .light
            window.backgroundColor = dark ? UIColor(white: 0.17, alpha: 1) : UIColor(red: 0.82, green: 0.835, blue: 0.86, alpha: 1)
            let streak = DictationStreakView(frame: CGRect(x: 20, y: 5, width: 260, height: 34))
            window.addSubview(streak)
            streak.apply(levels: silence, compact: false, configuration: .resolve(reduceMotion: false, reduceTransparency: true))
            feed(streak, level: 0.6, count: 20)
            settleFrames(streak, seconds: 0.4)
            XCTAssertEqual(streak.lastFrame?.showsBloom, false)
            try save(render(window, scale: 3), name: "streak_mid_\(dark ? "dark" : "light")_reduce_transparency", in: dir)
            window.isHidden = true
            streak.removeFromSuperview()
        }
    }

    /// A large streak on black beside a crop of the reference image (left: Apple, right: ours).
    func testRenderLargeStreakBesideReference() throws {
        let dir = snapshotDirectory()
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        var renders: [UIImage] = []
        for (name, level) in [("quiet", CGFloat(0.12)), ("speaking", 0.5), ("loud", 0.95)] {
            let window = UIWindow(windowScene: scene)
            window.frame = CGRect(x: 0, y: 0, width: 400, height: 225)
            window.overrideUserInterfaceStyle = .dark
            window.windowLevel = .alert + 1
            let root = UIViewController()
            root.view.backgroundColor = .black
            window.rootViewController = root
            window.isHidden = false
            let streak = DictationStreakView(frame: CGRect(x: 0, y: 40, width: 400, height: 145))
            streak.magnification = 2.6
            streak.renderScale = 3
            root.view.addSubview(streak)
            streak.apply(levels: silence, compact: false, configuration: .resolve(reduceMotion: false, reduceTransparency: false))
            feed(streak, level: level, count: 30)
            for _ in 0..<45 { streak.step(by: 1.0 / 60) } // deterministic: 0.75 s of frames
            let image = render(root.view, scale: 3)
            renders.append(image)
            try save(image, name: "streak_large_\(name)", in: dir)
            window.isHidden = true
        }
        // Side by side with the reference (cropped around its streak to the same 16:9 frame).
        let referenceURL = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("docs/reference/siri_new_orb_reference.webp")
        let reference = UIImage(contentsOfFile: referenceURL.path)?.cgImage
            .flatMap { $0.cropping(to: CGRect(x: 600, y: 350, width: 800, height: 450)) }
            .map { UIImage(cgImage: $0) }
        let tile = CGSize(width: 400, height: 225)
        let format = UIGraphicsImageRendererFormat()
        format.scale = 3
        let sheet = UIGraphicsImageRenderer(size: CGSize(width: tile.width * 2, height: tile.height), format: format).image { ctx in
            UIColor.black.setFill()
            ctx.fill(CGRect(x: 0, y: 0, width: tile.width * 2, height: tile.height))
            reference?.draw(in: CGRect(origin: .zero, size: tile))
            renders[1].draw(in: CGRect(origin: CGPoint(x: tile.width, y: 0), size: tile))
        }
        try save(sheet, name: "streak_vs_reference", in: dir)
    }

    /// Four frames, ~0.15 s apart, at a steady voice: the band ripples (bar in light and dark, and a large one).
    func testRenderStreakRippleSequence() throws {
        let dir = snapshotDirectory()
        for dark in [true, false] {
            let harness = try KeyboardRenderHarness(style: .glow, dark: dark)
            harness.feedConstant(0.6, samples: 24)
            var frames: [Data] = []
            for frame in 0..<4 {
                harness.feedConstant(0.6, samples: 9) // ~0.15 s
                let image = harness.barSnapshot()
                frames.append(image.pngData() ?? Data())
                try save(image, name: "streak_sequence_\(dark ? "dark" : "light")_\(frame + 1)", in: dir)
            }
            XCTAssertNotEqual(frames.first, frames.last, "the streak must ripple between frames")
            harness.tearDown()
        }
        // Large and deterministic, stacked into one sheet.
        let streak = DictationStreakView(frame: CGRect(x: 0, y: 0, width: 400, height: 90))
        streak.overrideUserInterfaceStyle = .dark
        streak.magnification = 2.2
        streak.renderScale = 2
        streak.apply(levels: silence, compact: false, configuration: .resolve(reduceMotion: false, reduceTransparency: false))
        feed(streak, level: 0.6, count: 30)
        streak.layoutIfNeeded()
        var images: [CGImage] = []
        for _ in 0..<4 {
            for _ in 0..<9 { streak.step(by: 1.0 / 60) }
            let contents = try XCTUnwrap(streak.layer.contents)
            images.append(contents as! CGImage) // swiftlint:disable:this force_cast
        }
        XCTAssertNotEqual(images.first?.dataProvider?.data as Data?, images.last?.dataProvider?.data as Data?)
        let format = UIGraphicsImageRendererFormat()
        format.scale = 2
        let sheet = UIGraphicsImageRenderer(size: CGSize(width: 400, height: 360), format: format).image { ctx in
            UIColor.black.setFill()
            ctx.fill(CGRect(x: 0, y: 0, width: 400, height: 360))
            for (index, image) in images.enumerated() {
                UIImage(cgImage: image).draw(in: CGRect(x: 0, y: CGFloat(index) * 90, width: 400, height: 90))
            }
        }
        try save(sheet, name: "streak_sequence_large", in: dir)
    }

    // MARK: - Helpers

    private let silence: [CGFloat] = Array(repeating: 0.12, count: 28)

    private func feed(_ streak: DictationStreakView, level: CGFloat, count: Int) {
        var levels = silence
        for i in 0..<count {
            levels.removeFirst()
            // Tiny jitter so consecutive histories differ (the view ignores identical updates).
            levels.append(min(1, max(0.12, level + (i.isMultiple(of: 2) ? 0.001 : 0))))
            streak.update(levels: levels)
        }
    }

    /// Steps frames deterministically (what the display link does), 60 Hz.
    private func settleFrames(_ streak: DictationStreakView, seconds: Double) {
        streak.layoutIfNeeded()
        for _ in 0..<Int(seconds * 60) { streak.step(by: 1.0 / 60) }
    }

    private func render(_ frame: StreakFrame, size: CGSize, wobble: StreakWobble? = nil) -> CGImage? {
        StreakRenderer.render(frame, wobble: wobble, size: size, scale: 1, canvas: StreakCanvas())
    }

    private func makeWindow(size: CGSize) throws -> UIWindow {
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        window.frame = CGRect(origin: .zero, size: size)
        window.isHidden = false
        return window
    }

    private func render(_ view: UIView, scale: CGFloat) -> UIImage {
        let format = UIGraphicsImageRendererFormat()
        format.scale = scale
        return UIGraphicsImageRenderer(bounds: view.bounds, format: format).image { _ in
            _ = view.drawHierarchy(in: view.bounds, afterScreenUpdates: true)
        }
    }

    private func snapshotDirectory() -> URL {
        let path = ProcessInfo.processInfo.environment["STREAK_SNAPSHOT_DIR"]
        let url = path.map { URL(fileURLWithPath: $0, isDirectory: true) }
            ?? FileManager.default.temporaryDirectory.appendingPathComponent("DictationStreakSnapshots", isDirectory: true)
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

/// RGBA pixels (premultiplied, sRGB, row 0 = top) with tiny helpers.
private struct Pixels {
    struct RGBA { var r, g, b, a: CGFloat; var luma: CGFloat { 0.2126 * r + 0.7152 * g + 0.0722 * b } }
    let width: Int, height: Int
    let bytes: [UInt8]

    func at(_ x: Int, _ y: Int) -> RGBA {
        let cx = min(width - 1, max(0, x)), cy = min(height - 1, max(0, y))
        let i = (cy * width + cx) * 4
        let a = CGFloat(bytes[i + 3]) / 255
        guard a > 0 else { return RGBA(r: 0, g: 0, b: 0, a: 0) }
        // Un-premultiply so colour comparisons ignore coverage.
        return RGBA(r: CGFloat(bytes[i]) / 255 / a, g: CGFloat(bytes[i + 1]) / 255 / a, b: CGFloat(bytes[i + 2]) / 255 / a, a: a)
    }

    /// Coverage-weighted average colour around a point (fringes are thin; this avoids off-by-one misses).
    func average(around p: (Int, Int), radius: Int) -> RGBA {
        var sum = RGBA(r: 0, g: 0, b: 0, a: 0)
        var n: CGFloat = 0
        for dy in -radius...radius {
            for dx in -radius...radius {
                let px = at(p.0 + dx, p.1 + dy)
                sum.r += px.r * px.a; sum.g += px.g * px.a; sum.b += px.b * px.a; sum.a += px.a
                n += 1
            }
        }
        guard sum.a > 0 else { return sum }
        return RGBA(r: sum.r / sum.a, g: sum.g / sum.a, b: sum.b / sum.a, a: sum.a / n)
    }
}

private func pixels(of image: CGImage) throws -> Pixels {
    var bytes = [UInt8](repeating: 0, count: image.width * image.height * 4)
    let ok = bytes.withUnsafeMutableBytes { buffer -> Bool in
        guard let ctx = CGContext(data: buffer.baseAddress, width: image.width, height: image.height, bitsPerComponent: 8,
                                  bytesPerRow: image.width * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return false }
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        return true
    }
    XCTAssertTrue(ok)
    return Pixels(width: image.width, height: image.height, bytes: bytes)
}

/// Builds the keyboard the way `KeyboardViewController` does (the SwiftUI bar over the UIKit key grid) in a real
/// window over a system-like keyboard backdrop, in a recording state fed with synthetic voice.
@MainActor
private final class KeyboardRenderHarness {
    let window: UIWindow
    let viewModel = KeyboardViewModel()
    private let hosting: UIHostingController<KeyboardView>
    private let barHeight: CGFloat
    private var fedUntil: TimeInterval = 0

    init(style: DictationVisualStyle, dark: Bool, width: CGFloat = 402) throws {
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        viewModel.updateLayoutWidth(width)
        let metrics = viewModel.layoutMetrics
        let size = CGSize(width: width, height: metrics.totalHeight)
        barHeight = metrics.suggestionBarHeight

        window = UIWindow(windowScene: scene)
        window.frame = CGRect(origin: CGPoint(x: 0, y: 80), size: size)
        window.overrideUserInterfaceStyle = dark ? .dark : .light
        window.windowLevel = .alert + 1
        let root = UIViewController()
        // Approximation of the system keyboard backdrop our extension is composited on.
        root.view.backgroundColor = dark ? UIColor(white: 0.17, alpha: 1) : UIColor(red: 0.82, green: 0.835, blue: 0.86, alpha: 1)
        window.rootViewController = root
        window.isHidden = false
        let container = root.view!

        hosting = UIHostingController(rootView: KeyboardView(viewModel: viewModel))
        hosting.safeAreaRegions = []
        hosting.view.backgroundColor = KeyboardTouchSurface.color
        hosting.view.frame = CGRect(x: 0, y: 0, width: width, height: metrics.suggestionBarHeight)
        root.addChild(hosting)
        container.addSubview(hosting.view)
        hosting.didMove(toParent: root)

        let grid = NativeKeyboardGridView(frame: CGRect(x: 0, y: metrics.suggestionBarHeight, width: width,
                                                        height: size.height - metrics.suggestionBarHeight))
        grid.page = .letters
        grid.showNumberRow = viewModel.showNumberRow
        grid.splitKeyboardEnabled = viewModel.splitKeyboardEnabled
        grid.micKeyState = viewModel.micKeyState
        container.addSubview(grid)
        grid.layoutIfNeeded()

        viewModel.dictationVisualStyle = style
        viewModel.state = .recording
    }

    /// Pushes synthetic engine samples (24 Hz, like the DEBUG fake session) up to time `t`.
    func feedSyntheticVoice(until t: TimeInterval) {
        while fedUntil < t {
            fedUntil += 1.0 / 24.0
            viewModel.pushSyntheticSample(KeyboardViewModel.syntheticLevel(at: fedUntil))
        }
    }

    func feedConstant(_ level: CGFloat, samples: Int) {
        for i in 0..<samples {
            viewModel.pushSyntheticSample(level + (i.isMultiple(of: 2) ? 0.001 : 0))
            RunLoop.main.run(until: Date().addingTimeInterval(1.0 / 60.0))
        }
    }

    /// Lets SwiftUI and Core Animation run for real time.
    func settle(_ seconds: TimeInterval) {
        RunLoop.main.run(until: Date().addingTimeInterval(seconds))
    }

    func snapshot() -> UIImage {
        render(rect: window.rootViewController!.view!.bounds)
    }

    /// The suggestion bar plus the top of the first key row (to show the light doesn't spill onto the keys).
    func barSnapshot() -> UIImage {
        render(rect: CGRect(x: 0, y: 0, width: window.bounds.width, height: barHeight + 22))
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
        viewModel.state = .idle
        window.isHidden = true
    }
}
