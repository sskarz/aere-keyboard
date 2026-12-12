import UIKit
import XCTest

/// A touch the tests drive through the grid's own `touches…` handlers (position, time and phase set by hand).
final class HapticTestTouch: UITouch {
    var point: CGPoint
    var time: TimeInterval
    var fakePhase: UITouch.Phase = .began
    init(_ point: CGPoint, at time: TimeInterval) {
        self.point = point
        self.time = time
        super.init()
    }
    override var timestamp: TimeInterval { time }
    override var phase: UITouch.Phase { fakePhase }
    override var majorRadius: CGFloat { 20 }
    override func location(in view: UIView?) -> CGPoint { point }
}

// MARK: - A model of UIKit's haptic generators

/// The simulator switches UIKit's feedback generators off (`-[UIFeedbackGenerator _isEnabled]` is NO, no engine), so
/// nothing about a real haptic can be observed here. These generators model what UIKit 27.3 does on a device, as read
/// from `UIKitCore` (`UIFeedbackGenerator`, `_UIFeedbackEngine`, `_UIFeedbackCoreHapticsEngine`):
/// - Each play activates the generator (`__activateWithStyle:forFeedback:completionBlock:`) and asks the shared engine
///   to play "when running" (`_activate:andPerformWhenRunning:`). The engine is (re)started only when that activation
///   takes the generator from 0 to 1 activations; otherwise the play just waits for "running".
/// - The play's activation is given back when the play completes, so a play waiting on a stopped engine holds the
///   generator active; every later play on that generator is then no 0 → 1 edge either, and waits too.
/// - iOS stops the Core Haptics engine on its own (`_coreHapticsEngineStoppedForReason:`: audio session
///   interruptions, the app or host suspending, the engine resetting, its idle cooldown).
/// - `prepare()` only pre-warms; it doesn't serve plays waiting for "running".
/// So an engine stop that lands while a play is in flight (fast, overlapping typing) leaves that generator silent for
/// as long as it lives. A fresh generator has no activations, so its first play restarts the engine.
@MainActor
final class ModelHapticEngine {
    var now: CFTimeInterval = 1_000
    private(set) var running = true
    private(set) var restarts = 0
    /// Plays that reached a running engine (felt), and plays left waiting on a stopped one (never felt in time).
    private(set) var felt = 0
    private(set) var stranded = 0
    private(set) var made = 0
    /// How long a play holds its generator's activation on a running engine (a transient's completion).
    var playDuration: CFTimeInterval = 0.03
    private var generators: [ModelGenerator] = []

    /// iOS stopped the engine (`stoppedHandler` / reset).
    func systemStop() { running = false }

    fileprivate func activationEdge() {
        guard !running else { return }
        running = true
        restarts += 1
        for g in generators { g.heldPlays = 0 } // waiting plays run late (a burst), then give their activation back
    }

    fileprivate func play(on g: ModelGenerator) {
        let edge = g.heldPlays == 0 && now >= g.inflightUntil
        if edge { activationEdge() }
        if running {
            felt += 1
            g.inflightUntil = now + playDuration
        } else {
            stranded += 1
            g.heldPlays += 1
        }
    }

    fileprivate func register(_ g: ModelGenerator) { made += 1; generators.append(g) }

    var factory: HapticGeneratorFactory {
        HapticGeneratorFactory(
            impact: { _ in ModelImpact(self) },
            selection: { ModelSelection(self) },
            notification: { ModelNotification(self) }
        )
    }
}

@MainActor
class ModelGenerator {
    let engine: ModelHapticEngine
    var heldPlays = 0
    var inflightUntil: CFTimeInterval = 0
    init(_ engine: ModelHapticEngine) {
        self.engine = engine
        engine.register(self)
    }
    func prepare() {}
}

@MainActor
final class ModelImpact: ModelGenerator, ImpactHapticGenerator {
    func impactOccurred(intensity: CGFloat) { engine.play(on: self) }
}

@MainActor
final class ModelSelection: ModelGenerator, SelectionHapticGenerator {
    func selectionChanged() { engine.play(on: self) }
}

@MainActor
final class ModelNotification: ModelGenerator, NotificationHapticGenerator {
    func notificationOccurred(_ type: UINotificationFeedbackGenerator.FeedbackType) { engine.play(on: self) }
}

// MARK: - Tests

@MainActor
final class KeyboardHapticsTests: XCTestCase {
    private var model: ModelHapticEngine!
    private var savedIntensity: HapticIntensity = .medium

    override func setUp() async throws {
        try await super.setUp()
        model = ModelHapticEngine()
        savedIntensity = AppGroupConfig.hapticIntensity
    }

    override func tearDown() async throws {
        AppGroupConfig.hapticIntensity = savedIntensity
        try await super.tearDown()
    }

    private func makeEngine(_ intensity: HapticIntensity = .medium) -> KeyboardFeedbackEngine {
        AppGroupConfig.hapticIntensity = intensity
        let model = self.model!
        let engine = KeyboardFeedbackEngine(factory: model.factory, clock: { model.now })
        engine.soundEnabled = false
        return engine
    }

    private func makeGrid(feedback: KeyboardFeedbackEngine) -> NativeKeyboardGridView {
        let grid = NativeKeyboardGridView(frame: CGRect(x: 0, y: 0, width: 402, height: 220))
        grid.showNumberRow = false
        grid.page = .letters
        grid.layoutIfNeeded()
        grid.onKeyTouchDownHaptic = { isModifier in
            if isModifier { feedback.playModifierTap() } else { feedback.playKeyTap() }
        }
        grid.onCharacterCommit = { _, _ in }
        return grid
    }

    /// Two-thumb typing at ~13 keys a second for 30 s: the second thumb lands 15 ms after the first, before it lifts;
    /// every seventh touch is cancelled instead of ended. iOS stops the haptic engine 5 s in, while a key's play is in
    /// flight. Every touch-down must ask for a haptic, and the haptics must come back within a second.
    func testFastOverlappingTypingKeepsHapticsAfterTheEngineStops() throws {
        let feedback = makeEngine()
        let grid = makeGrid(feedback: feedback)
        let frames = grid.letterAndSpaceFrames
        let keys = Array("thequickbrownfoxjumpsoverthelazydog")
        func point(_ i: Int) -> CGPoint {
            let r = frames.letters[keys[i % keys.count]]!
            return CGPoint(x: r.midX, y: r.midY)
        }
        let start = model.now
        var downs = 0
        var stopped = false
        var feltAtStop = 0
        var feltAtRecovery: Int?
        var downsAfterRecovery = 0
        var i = 0
        while model.now - start < 30 {
            let t0 = model.now
            if stopped, t0 - start >= 6.5 {
                if feltAtRecovery == nil { feltAtRecovery = model.felt }
                downsAfterRecovery += 2
            }
            let a = HapticTestTouch(point(i), at: t0)
            grid.touchesBegan([a], with: nil)
            downs += 1
            if !stopped, t0 - start >= 5 {
                model.systemStop() // with a's play in flight
                stopped = true
                feltAtStop = model.felt
            }
            model.now = t0 + 0.015
            let b = HapticTestTouch(point(i + 1), at: model.now)
            grid.touchesBegan([b], with: nil) // a is still down
            downs += 1
            model.now = t0 + 0.040
            a.fakePhase = .ended
            a.time = model.now
            grid.touchesEnded([a], with: nil)
            model.now = t0 + 0.060
            b.time = model.now
            if (i / 2) % 7 == 6 {
                b.fakePhase = .cancelled
                grid.touchesCancelled([b], with: nil)
            } else {
                b.fakePhase = .ended
                grid.touchesEnded([b], with: nil)
            }
            model.now = t0 + 0.150
            i += 2
        }
        let feltAfterRecovery = model.felt - (feltAtRecovery ?? model.felt)
        XCTAssertEqual(feedback.stats.requested, downs, "every touch-down asks for one haptic")
        XCTAssertEqual(feedback.stats.skippedBurst, 0)
        XCTAssertTrue(stopped)
        XCTAssertGreaterThanOrEqual(feltAfterRecovery, downsAfterRecovery,
                                    "haptics must come back within a second of fast typing after iOS stops the engine " +
                                    "(felt \(model.felt - feltAtStop) after the stop, \(model.stranded) stranded, \(downs) touch-downs)")
    }

    /// Space-bar trackpad steps (as fast as one every 12 ms) and hold-to-delete repeats (every 75 ms), with each
    /// intensity's tick generator, through an engine stop mid-drag.
    func testTrackpadAndDeleteTicksComeBackAfterTheEngineStops() {
        for intensity in [HapticIntensity.light, .medium, .strong] {
            model = ModelHapticEngine()
            let feedback = makeEngine(intensity)
            feedback.playLongPressActivate() // trackpad begins
            let start = model.now
            var lateTicks = 0
            let feltBefore = model.felt
            while model.now - start < 10 {
                if model.now - start >= 2, model.now - start < 2.012 { model.systemStop() }
                feedback.playSelectionTick()
                if model.now - start >= 3.5 { lateTicks += 1 }
                model.now += 0.012
            }
            let feltLate = model.felt - feltBefore
            XCTAssertGreaterThanOrEqual(feltLate, lateTicks, "\(intensity): trackpad ticks must come back after a stop")
            // Hold-to-delete: a tick every 75 ms.
            model.systemStop()
            let feltAtDelete = model.felt
            for _ in 0..<20 { feedback.playSelectionTick(); model.now += 0.075 }
            XCTAssertGreaterThanOrEqual(model.felt - feltAtDelete, 19, "\(intensity): delete-repeat ticks")
        }
    }

    /// A stuck generator (an engine stop while a play was in flight) and then a lifecycle moment: the very next tap
    /// is felt, without waiting for the hand-over.
    func testKeyboardAppearHostActiveAndDictationRearmAtOnce() {
        let feedback = makeEngine()
        for rearm in [{ feedback.refreshSettings() }, { feedback.rearm(.hostActive) }, { feedback.rearm(.dictation) }] {
            feedback.playKeyTap()
            model.systemStop()
            model.now += 0.015
            feedback.playKeyTap() // waits on the stopped engine and holds the generator
            model.now += 0.1
            let felt = model.felt
            feedback.playKeyTap()
            XCTAssertEqual(model.felt, felt, "the model's stuck state (sanity)")
            rearm()
            model.now += 0.1
            feedback.playKeyTap()
            XCTAssertEqual(model.felt, felt + 1, "the first tap after a rearm restarts the engine")
            model.now += 0.5
        }
    }

    /// The view model rearms when the keyboard appears, when the host becomes active again, and when the mic starts
    /// and stops.
    func testViewModelRearmsOnAppearHostActiveAndDictation() {
        let vm = KeyboardViewModel()
        var rearms = vm.feedback.stats.rearms
        vm.refreshState(hasFullAccess: true, needsInputModeSwitchKey: false, traits: FieldTraits(autocapitalizationType: .none))
        XCTAssertEqual(vm.feedback.stats.rearms, rearms + 1, "keyboard appeared (hidden and shown again)")
        rearms = vm.feedback.stats.rearms
        vm.hostDidBecomeActive()
        XCTAssertEqual(vm.feedback.stats.rearms, rearms + 1, "host back from the background")
        rearms = vm.feedback.stats.rearms
        vm.state = .recording
        XCTAssertEqual(vm.feedback.stats.rearms, rearms + 1, "mic started")
        vm.state = .transcribing
        XCTAssertEqual(vm.feedback.stats.rearms, rearms + 2, "mic stopped")
        vm.state = .idle
        XCTAssertEqual(vm.feedback.stats.rearms, rearms + 2, "no mic change")
    }

    /// 30 s of typing at ~13 keys a second makes no generator: the hand-over flips between the pair it already has.
    func testSustainedTypingAllocatesNoGenerators() {
        let feedback = makeEngine()
        let made = model.made
        XCTAssertEqual(made, 4, "two impact and two selection generators")
        for i in 0..<400 {
            if i % 3 == 0 { feedback.playSelectionTick() } else { feedback.playKeyTap() }
            model.now += 0.075
        }
        XCTAssertEqual(model.made, made)
        XCTAssertGreaterThanOrEqual(feedback.stats.handOvers, 28)
        XCTAssertEqual(feedback.stats.played, 400)
    }

    /// Haptics off: nothing is made or played, and every play is counted as skipped; the setting is read on each
    /// appearance, as before.
    func testHapticsOffPlaysNothingAndTheSettingIsReadOnAppear() {
        let feedback = makeEngine(.off)
        XCTAssertEqual(model.made, 0)
        feedback.playKeyTap(); feedback.playModifierTap(); feedback.playSelectionTick()
        feedback.playLongPressActivate(); feedback.playDictationStart(); feedback.playDictationSuccess()
        feedback.rearm(.dictation)
        XCTAssertEqual(model.made, 0)
        XCTAssertEqual(feedback.stats.played, 0)
        XCTAssertEqual(feedback.stats.skippedOff, 6)

        AppGroupConfig.hapticIntensity = .strong
        feedback.refreshSettings()
        XCTAssertEqual(feedback.intensity, .strong)
        XCTAssertEqual(model.made, 2, "strong ticks on the impact pair; no selection generators")
        feedback.playKeyTap()
        XCTAssertEqual(model.felt, 1)

        AppGroupConfig.hapticIntensity = .off
        feedback.refreshSettings()
        model.now += 1
        feedback.playKeyTap()
        XCTAssertEqual(model.felt, 1, "turned off on the next appearance")
    }
}

// MARK: - UIKit's haptic engine under fast typing (a model of UIKitCore 27.3, iPhone19,4)

/// A clock with scheduled events: the asynchronous hops of UIKit's and Core Haptics' haptic machinery, in order.
@MainActor
final class HapticClock {
    var now: CFTimeInterval = 1_000
    private var events: [(t: CFTimeInterval, seq: Int, run: () -> Void)] = []
    private var seq = 0

    func after(_ dt: CFTimeInterval, _ run: @escaping () -> Void) {
        events.append((now + dt, seq, run))
        seq += 1
    }

    /// Runs every event due by `t`, in time order, then sets the clock to `t`.
    func advance(to t: CFTimeInterval) {
        while let i = events.indices.min(by: { (events[$0].t, events[$0].seq) < (events[$1].t, events[$1].seq) }),
              events[i].t <= t {
            let e = events.remove(at: i)
            now = max(now, e.t)
            e.run()
        }
        now = max(now, t)
    }
}

/// The haptic server side of one `CHHapticEngine`: start and stop are asynchronous. A start asked for while the engine
/// still runs (a stop on its way) succeeds at once and changes nothing; the stop then lands.
@MainActor
final class ModelHapticServer {
    let clock: HapticClock
    private(set) var running = false
    /// Transients that reached the Taptic Engine, and plays sent to a stopped engine (never felt).
    private(set) var felt = 0
    private(set) var lost = 0
    private(set) var starts = 0
    var startLatency: CFTimeInterval = 0.010
    var stopLatency: CFTimeInterval = 0.030
    var transientDuration: CFTimeInterval = 0.020
    /// `notifyWhenPlayersFinished` on an engine that has already stopped: fires (true) or never does (false). Not
    /// knowable off a device; the tests run both.
    var finishedFiresWhenStopped = true
    /// A start that never completes (the haptic server is stuck).
    var startHangs = false
    private var lastPlayEnd: CFTimeInterval = 0
    var stoppedHandler: ((Int) -> Void)?
    var resetHandler: (() -> Void)?

    init(_ clock: HapticClock) { self.clock = clock }

    func start(_ done: @escaping (Bool) -> Void) {
        if running { done(true); return }
        if startHangs { return }
        clock.after(startLatency) {
            self.running = true
            self.starts += 1
            done(true)
        }
    }

    func stop(_ done: (() -> Void)? = nil) {
        clock.after(stopLatency) {
            self.running = false
            done?()
        }
    }

    /// A transient: felt when the engine runs. `false`: the engine isn't running (Core Haptics throws).
    @discardableResult
    func play() -> Bool {
        guard running else { lost += 1; return false }
        felt += 1
        lastPlayEnd = clock.now + transientDuration
        return true
    }

    func notifyWhenPlayersFinished(_ block: @escaping () -> Void) {
        guard running else {
            if finishedFiresWhenStopped { clock.after(0) { block() } }
            return
        }
        clock.after(max(0, lastPlayEnd - clock.now)) { block() }
    }

    /// iOS stops the engine on its own (`CHHapticEngine.StoppedReason`); `notify` false: it says nothing.
    func systemStop(reason: Int, notify: Bool = true) {
        running = false
        if notify { stoppedHandler?(reason) }
    }

    /// The haptic server restarted: the engine and its players are gone until started again.
    func systemReset() {
        running = false
        resetHandler?()
    }
}

/// UIKit's process-wide haptic engine (`_UIFeedbackCoreHapticsEngine sharedEngine`), as read from UIKitCore 27.3:
/// - Every generator of the process plays through it; `clients` counts the generators with a play in flight.
/// - A generator's play activates the engine only on that generator's 0 → 1 (`__activateWithStyle:forFeedback:…`,
///   `_activate:andPerformWhenRunning:`). The play then runs at once if the engine is running, else waits for it.
/// - When the last client leaves (after every key at typing speed), UIKit tears the engine down
///   (`_internal_teardownUnderlyingPlayerIfPossibleWithCompletion:` → state "deactivating",
///   `notifyWhenPlayersFinished:`, then `stopWithCompletionHandler:` and state "inactive" without waiting for the
///   stop). The next key activates it again (`startWithCompletionHandler:`); a key during "deactivating" aborts the
///   teardown (`_supportsAbortingDeactivation`).
/// - It forgets its state only for stop reasons −1, 1, 2 and 4 (`_internal_coreHapticsEngineStoppedForReason:`, mask
///   0x2d); for 3 (idle timeout) and 5 (engine destroyed) it keeps playing into a stopped engine.
/// - Nothing of this reaches the app: a lost or waiting play gives no error and no callback.
@MainActor
final class ModelUIKitHapticEngine {
    enum State { case inactive, activating, running, deactivating }
    let server: ModelHapticServer
    private(set) var state = State.inactive
    private(set) var clients = 0
    private var waiting: [(Bool) -> Void] = []
    /// The main-queue hop between a play and its deactivation (`dispatch_async(main, __deactivateWithStyle:)`).
    var deactivateHop: CFTimeInterval = 0.002

    init(_ server: ModelHapticServer) {
        self.server = server
        server.stoppedHandler = { [unowned self] reason in
            if [-1, 1, 2, 4].contains(reason) { self.state = .inactive }
        }
        server.resetHandler = { [unowned self] in self.state = .inactive }
    }

    func activate(_ activates: Bool, whenRunning block: @escaping (Bool) -> Void) {
        if activates { clients += 1 }
        switch state {
        case .running:
            block(true)
        case .deactivating where activates:
            state = .running
            block(true)
        case .activating:
            waiting.append(block)
        case .inactive, .deactivating:
            waiting.append(block)
            if activates { activateEngine() }
        }
    }

    private func activateEngine() {
        state = .activating
        server.start { [unowned self] ok in
            self.state = ok ? .running : .inactive
            let blocks = self.waiting
            self.waiting = []
            blocks.forEach { $0(ok) }
            if self.clients == 0 { self.teardown() }
        }
    }

    func clientLeft() {
        clients -= 1
        if clients == 0 { teardown() }
    }

    private func teardown() {
        guard state == .running else { return }
        state = .deactivating
        server.notifyWhenPlayersFinished { [unowned self] in
            guard self.state == .deactivating else { return }
            self.server.stop()
            self.state = .inactive
        }
    }

    var factory: HapticGeneratorFactory {
        HapticGeneratorFactory(
            impact: { _ in ModelUIKitGenerator(self) },
            selection: { ModelUIKitGenerator(self) },
            notification: { ModelUIKitGenerator(self) }
        )
    }
}

/// A UIKit feedback generator on the model engine (its style-2 activation count, as in `UIFeedbackGenerator`).
@MainActor
final class ModelUIKitGenerator: ImpactHapticGenerator, SelectionHapticGenerator, NotificationHapticGenerator {
    let engine: ModelUIKitHapticEngine
    private var activations = 0
    init(_ engine: ModelUIKitHapticEngine) { self.engine = engine }

    func prepare() {}
    func impactOccurred(intensity: CGFloat) { play() }
    func selectionChanged() { play() }
    func notificationOccurred(_ type: UINotificationFeedbackGenerator.FeedbackType) { play() }

    private func play() {
        let activates = activations == 0
        activations += 1
        engine.activate(activates) { [self] ok in
            if ok { engine.server.play() }
            engine.server.clock.after(engine.deactivateHop) { [self] in
                activations -= 1
                if activations == 0 { engine.clientLeft() }
            }
        }
    }
}

/// Two-thumb typing: a pair of keys every `1 / pairsPerSecond` s, the second `rollover` s after the first, each key
/// ±10 ms (a fixed seed). `tap` is called at each key's touch-down with the clock already there.
@MainActor
func typeFast(_ clock: HapticClock, seconds: Double, pairsPerSecond: Double, rollover: Double,
              tap: (Int) -> Void) -> Int {
    var seed: UInt64 = 42
    func jitter() -> Double {
        seed = seed &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
        return (Double(seed >> 11) / Double(1 << 53) - 0.5) * 0.02
    }
    let start = clock.now
    var t = start
    var keys = 0
    while t - start < seconds {
        clock.advance(to: t + jitter())
        tap(keys); keys += 1
        clock.advance(to: t + rollover + jitter())
        tap(keys); keys += 1
        t += 1 / pairsPerSecond
    }
    clock.advance(to: t + 1)
    return keys
}

@MainActor
final class KeyboardHapticsFastTypingTests: XCTestCase {
    private var savedIntensity: HapticIntensity = .medium

    override func setUp() async throws {
        try await super.setUp()
        savedIntensity = AppGroupConfig.hapticIntensity
        AppGroupConfig.hapticIntensity = .medium
    }

    override func tearDown() async throws {
        AppGroupConfig.hapticIntensity = savedIntensity
        try await super.tearDown()
    }

    /// The keyboard on UIKit's generators (main through bf61bed), on the model of UIKit's engine.
    private func uiKitKeyboard(_ server: ModelHapticServer) -> (KeyboardFeedbackEngine, ModelUIKitHapticEngine) {
        let uikit = ModelUIKitHapticEngine(server)
        let clock = server.clock
        let feedback = KeyboardFeedbackEngine(factory: uikit.factory, clock: { clock.now })
        feedback.soundEnabled = false
        return (feedback, uikit)
    }

    /// UIKit's generators at 4, 12, 16 and 20 keys a second (two thumbs) for 20 s. Slow typing feels every key; fast
    /// typing loses keys, and once the engine is stopped under UIKit's feet it can stay silent for good.
    func testUIKitGeneratorsLoseHapticsWhenTypingFast() {
        var report: [String] = []
        var lostFast = 0
        for finishedFiresWhenStopped in [true, false] {
            for stopLatency in [0.01, 0.03, 0.06] {
                for (pairs, rollover) in [(2.0, 0.25), (6.0, 0.08), (8.0, 0.045), (10.0, 0.03)] {
                    let clock = HapticClock()
                    let server = ModelHapticServer(clock)
                    server.finishedFiresWhenStopped = finishedFiresWhenStopped
                    server.stopLatency = stopLatency
                    let (feedback, uikit) = uiKitKeyboard(server)
                    let keys = typeFast(clock, seconds: 20, pairsPerSecond: pairs, rollover: rollover) { _ in
                        feedback.playKeyTap()
                    }
                    withExtendedLifetime(uikit) {}
                    report.append("\(Int(pairs * 2)) keys/s, stop \(Int(stopLatency * 1000)) ms, finished-when-" +
                                  "stopped \(finishedFiresWhenStopped): \(keys) keys, \(server.felt) felt, " +
                                  "\(server.lost) lost")
                    if pairs <= 2 {
                        XCTAssertEqual(server.felt, keys, "slow typing feels every key (\(report.last!))")
                    } else {
                        lostFast += server.lost
                    }
                    XCTAssertEqual(feedback.stats.requested, keys)
                }
            }
        }
        print("UIKit generators, fast typing:\n" + report.joined(separator: "\n"))
        // On main through bf61bed (the keyboard on UIKit's generators) this asserted 0 and failed: 1,728 keys lost.
        // The keyboard now plays on its own Core Haptics engine (`testCoreHapticsFeelsEveryKeyAtAnySpeed`); UIKit's
        // generators are only its fallback, and this keeps the model of why honest.
        XCTAssertGreaterThan(lostFast, 0, "UIKit's shared engine loses keys under fast typing:\n" +
                             report.joined(separator: "\n"))
    }

}

// MARK: - The keyboard's Core Haptics engine on the same model

/// `CHHapticEngine` on the model server (one per engine the output makes).
final class ModelCoreHapticsDriver: HapticEngineDriver {
    let server: ModelHapticServer
    /// This engine's start never completes.
    let hangs: Bool
    private(set) var players = 0
    private(set) var lastTaps: [HapticTap] = []
    var stoppedHandler: ((Int) -> Void)?
    var resetHandler: (() -> Void)?

    init(_ server: ModelHapticServer, hangs: Bool = false) {
        self.server = server
        self.hangs = hangs
        MainActor.assumeIsolated {
            server.stoppedHandler = { [weak self] reason in self?.stoppedHandler?(reason) }
            server.resetHandler = { [weak self] in self?.resetHandler?() }
        }
    }

    func start(_ completion: @escaping (Error?) -> Void) {
        guard !hangs else { return }
        MainActor.assumeIsolated { server.start { _ in completion(nil) } }
    }

    func stop(_ completion: @escaping () -> Void) {
        MainActor.assumeIsolated { server.stop(completion) }
    }

    func makePlayer(_ taps: [HapticTap]) throws -> HapticPatternPlaying {
        players += 1
        lastTaps = taps
        return ModelPatternPlayer(server)
    }
}

struct ModelEngineNotRunning: Error {}

final class ModelPatternPlayer: HapticPatternPlaying {
    let server: ModelHapticServer
    init(_ server: ModelHapticServer) { self.server = server }
    func play() throws {
        let played = MainActor.assumeIsolated { server.play() }
        if !played { throw ModelEngineNotRunning() }
    }
}

@MainActor
final class KeyboardCoreHapticsTests: XCTestCase {
    private var savedIntensity: HapticIntensity = .medium

    override func setUp() async throws {
        try await super.setUp()
        savedIntensity = AppGroupConfig.hapticIntensity
        AppGroupConfig.hapticIntensity = .medium
    }

    override func tearDown() async throws {
        AppGroupConfig.hapticIntensity = savedIntensity
        try await super.tearDown()
    }

    /// The keyboard on its own Core Haptics engine over `server` (every block of the output's queue run at once;
    /// `drivers` makes each engine, `makeFailures` engines fail to be made first).
    private func coreHapticsKeyboard(_ server: ModelHapticServer, uikit: HapticGeneratorFactory? = nil,
                                     makeFailures: Int = 0,
                                     drivers: ((Int) -> ModelCoreHapticsDriver)? = nil,
                                     perform: ((@escaping () -> Void) -> Void)? = nil)
        -> (KeyboardFeedbackEngine, CoreHapticsOutput, () -> [ModelCoreHapticsDriver]) {
        let clock = server.clock
        var made: [ModelCoreHapticsDriver] = []
        var attempts = 0
        let output = CoreHapticsOutput(
            makeDriver: {
                attempts += 1
                if attempts <= makeFailures { throw ModelEngineNotRunning() }
                let driver = drivers?(made.count) ?? ModelCoreHapticsDriver(server)
                made.append(driver)
                return driver
            },
            perform: perform ?? { $0() },
            clock: { MainActor.assumeIsolated { clock.now } }
        )
        let feedback = KeyboardFeedbackEngine(factory: uikit, coreHaptics: output, clock: { clock.now })
        feedback.soundEnabled = false
        return (feedback, output, { made })
    }

    /// The same typing as `testUIKitGeneratorsLoseHapticsWhenTypingFast`, on the keyboard's own engine: every key is
    /// felt at every speed, and the engine is started once (nothing stops between keys).
    func testCoreHapticsFeelsEveryKeyAtAnySpeed() {
        var report: [String] = []
        for finishedFiresWhenStopped in [true, false] {
            for stopLatency in [0.01, 0.03, 0.06] {
                for (pairs, rollover) in [(2.0, 0.25), (6.0, 0.08), (8.0, 0.045), (10.0, 0.03)] {
                    let clock = HapticClock()
                    let server = ModelHapticServer(clock)
                    server.finishedFiresWhenStopped = finishedFiresWhenStopped
                    server.stopLatency = stopLatency
                    let (feedback, output, _) = coreHapticsKeyboard(server)
                    let keys = typeFast(clock, seconds: 20, pairsPerSecond: pairs, rollover: rollover) { _ in
                        feedback.playKeyTap()
                    }
                    let line = "\(Int(pairs * 2)) keys/s, stop \(Int(stopLatency * 1000)) ms: \(keys) keys, " +
                        "\(server.felt) felt, \(server.lost) lost, \(server.starts) starts"
                    report.append(line)
                    XCTAssertEqual(server.felt, keys, line)
                    XCTAssertEqual(server.lost, 0, line)
                    XCTAssertEqual(server.starts, 1, "started once, never stopped between keys: \(line)")
                    XCTAssertEqual(feedback.stats.requested, keys)
                    XCTAssertEqual(feedback.stats.played, keys)
                    XCTAssertEqual(output.stats.played, keys)
                }
            }
        }
        print("Core Haptics, fast typing:\n" + report.joined(separator: "\n"))
    }

    /// Two thumbs at ~13 keys a second through the grid's own touch handlers (the real touch path: overlapping touches,
    /// every seventh cancelled): every touch-down reaches Core Haptics and is felt.
    func testGridRolloverHandsEveryTouchDownToCoreHaptics() throws {
        let clock = HapticClock()
        let server = ModelHapticServer(clock)
        let (feedback, output, _) = coreHapticsKeyboard(server)
        let grid = NativeKeyboardGridView(frame: CGRect(x: 0, y: 0, width: 402, height: 220))
        grid.showNumberRow = false
        grid.page = .letters
        grid.layoutIfNeeded()
        grid.onKeyTouchDownHaptic = { isModifier in
            if isModifier { feedback.playModifierTap() } else { feedback.playKeyTap() }
        }
        grid.onCharacterCommit = { _, _ in }
        let frames = grid.letterAndSpaceFrames
        let keys = Array("thequickbrownfoxjumpsoverthelazydog")
        func point(_ i: Int) -> CGPoint {
            let r = frames.letters[keys[i % keys.count]]!
            return CGPoint(x: r.midX, y: r.midY)
        }
        clock.advance(to: clock.now + 0.05)
        let start = clock.now
        var downs = 0
        var i = 0
        while clock.now - start < 30 {
            let t0 = clock.now
            let a = HapticTestTouch(point(i), at: t0)
            grid.touchesBegan([a], with: nil)
            downs += 1
            clock.advance(to: t0 + 0.015)
            let b = HapticTestTouch(point(i + 1), at: clock.now)
            grid.touchesBegan([b], with: nil) // a is still down
            downs += 1
            clock.advance(to: t0 + 0.040)
            a.fakePhase = .ended
            a.time = clock.now
            grid.touchesEnded([a], with: nil)
            clock.advance(to: t0 + 0.060)
            b.time = clock.now
            if (i / 2) % 7 == 6 {
                b.fakePhase = .cancelled
                grid.touchesCancelled([b], with: nil)
            } else {
                b.fakePhase = .ended
                grid.touchesEnded([b], with: nil)
            }
            clock.advance(to: t0 + 0.150)
            i += 2
        }
        XCTAssertEqual(feedback.stats.requested, downs, "every touch-down asks for one haptic")
        XCTAssertEqual(feedback.stats.skippedBurst, 0)
        XCTAssertEqual(output.stats.played, downs)
        XCTAssertEqual(server.felt, downs)
    }

    /// iOS stops the engine mid-burst for each of its reasons, then once without saying so (a play throws), then the
    /// haptic server resets: every key is still felt (the one after each stop as soon as the engine runs again).
    func testCoreHapticsComesBackAfterEveryKindOfStop() {
        let clock = HapticClock()
        let server = ModelHapticServer(clock)
        let (feedback, output, _) = coreHapticsKeyboard(server)
        clock.advance(to: clock.now + 0.05) // started on appearance
        let start = clock.now
        var events: [(at: Double, run: () -> Void)] = [-1, 1, 2, 3, 4, 5, 6].enumerated().map { i, reason in
            (1.0 + Double(i) * 0.5, { server.systemStop(reason: reason) })
        }
        events.append((5.0, { server.systemStop(reason: 0, notify: false) }))
        events.append((6.0, { server.systemReset() }))
        events.append((7.0, { server.systemStop(reason: 0, notify: false) }))
        let keys = typeFast(clock, seconds: 9, pairsPerSecond: 8, rollover: 0.045) { _ in
            while let next = events.first, clock.now - start >= next.at {
                events.removeFirst()
                next.run()
            }
            feedback.playKeyTap()
        }
        let s = output.stats
        XCTAssertEqual(server.felt, keys, "every key felt: \(s)")
        XCTAssertEqual(server.lost, 2, "only the two plays into a silently stopped engine threw (and were replayed)")
        XCTAssertEqual(s.stops, 7)
        XCTAssertEqual(s.resets, 1)
        XCTAssertEqual(s.playErrors, 2)
        XCTAssertEqual(s.lastStopReason, 6)
        XCTAssertEqual(s.playedLate, 7 + 1 + 2, "the key after each stop waited for the restart")
        XCTAssertEqual(s.dropped, 0)
    }

    /// A start that never completes (the haptic server stuck) is given up after `startTimeout` for a new engine.
    func testAStartThatHangsIsReplacedByANewEngine() {
        let clock = HapticClock()
        let server = ModelHapticServer(clock)
        let (feedback, output, made) = coreHapticsKeyboard(server, drivers: { n in
            ModelCoreHapticsDriver(server, hangs: n == 0)
        })
        let start = clock.now
        let keys = typeFast(clock, seconds: 3, pairsPerSecond: 8, rollover: 0.045) { _ in feedback.playKeyTap() }
        XCTAssertEqual(made().count, 2)
        XCTAssertEqual(output.stats.startTimeouts, 1)
        XCTAssertGreaterThanOrEqual(server.felt, keys - 10, "felt from ~0.5 s on (\(server.felt) of \(keys))")
        // Every key from 0.6 s on is felt.
        XCTAssertGreaterThan(clock.now - start, 3)
        XCTAssertEqual(server.lost, 0)
    }

    /// The keyboard goes away (the engine stops) and comes back at once, a host app comes back, the mic starts and
    /// stops: the engine runs again before the next key, and a start never overlaps a stop in flight (UIKit's race).
    func testDisappearAppearHostActiveAndMicKeepTheEngineRunning() {
        let clock = HapticClock()
        let server = ModelHapticServer(clock)
        server.stopLatency = 0.06
        let (feedback, output, _) = coreHapticsKeyboard(server)
        clock.advance(to: clock.now + 0.05)
        for moment in [{ feedback.refreshSettings() }, { feedback.rearm(.hostActive) }, { feedback.rearm(.dictation) }] {
            feedback.keyboardDidDisappear()
            clock.advance(to: clock.now + 0.01) // the stop is still on its way
            moment()
            clock.advance(to: clock.now + 0.2)
            XCTAssertTrue(server.running, "running again after the stop landed")
            let felt = server.felt, late = output.stats.playedLate
            feedback.playKeyTap()
            XCTAssertEqual(server.felt, felt + 1)
            XCTAssertEqual(output.stats.playedLate, late, "ready before the key")
        }
        // Hidden: iOS suspends the keyboard (stop reason 2); the next appearance restarts before any key.
        server.systemStop(reason: 2)
        feedback.refreshSettings()
        clock.advance(to: clock.now + 0.05)
        XCTAssertTrue(server.running)
        let late = output.stats.playedLate
        feedback.playKeyTap()
        XCTAssertEqual(output.stats.playedLate, late)
        XCTAssertEqual(server.lost, 0)
    }

    /// iOS shows a new keyboard controller (a new view model and feedback engine on the same process engine) and only
    /// then hides the old one: the old one's hide doesn't stop the new one's haptics.
    func testAnOldKeyboardHidingLateDoesNotStopTheNewOne() {
        let clock = HapticClock()
        let server = ModelHapticServer(clock)
        let (old, output, _) = coreHapticsKeyboard(server)
        old.refreshSettings()
        clock.advance(to: clock.now + 0.05)
        let new = KeyboardFeedbackEngine(coreHaptics: output, clock: { clock.now })
        new.soundEnabled = false
        new.refreshSettings()
        old.keyboardDidDisappear()
        clock.advance(to: clock.now + 0.2)
        XCTAssertTrue(server.running, "the old keyboard's hide stopped nothing")
        new.playKeyTap()
        XCTAssertEqual(server.felt, 1)
        XCTAssertEqual(output.stats.playedLate, 0)
        new.keyboardDidDisappear()
        clock.advance(to: clock.now + 0.2)
        XCTAssertFalse(server.running, "the keyboard on screen stops it when it goes")
    }

    /// Typing while the keyboard's stop is in flight (a quick dismiss and re-show): the keys wait for the stop to land,
    /// the engine starts again and they are felt.
    func testKeysDuringAStopInFlightAreFeltAfterIt() {
        let clock = HapticClock()
        let server = ModelHapticServer(clock)
        server.stopLatency = 0.04
        let (feedback, output, _) = coreHapticsKeyboard(server)
        clock.advance(to: clock.now + 0.05)
        feedback.keyboardDidDisappear()
        clock.advance(to: clock.now + 0.01)
        feedback.playKeyTap()
        clock.advance(to: clock.now + 0.2)
        XCTAssertTrue(server.running)
        XCTAssertEqual(server.felt, 1)
        XCTAssertEqual(output.stats.playedLate, 1)
        XCTAssertEqual(server.lost, 0)
    }

    /// Core Haptics can't be made here three times: the keyboard plays on UIKit's generators, and tries Core Haptics
    /// again at the next appearance.
    func testFallsBackToUIKitGeneratorsAndRetriesOnAppear() {
        let clock = HapticClock()
        let server = ModelHapticServer(clock)
        let uikit = ModelUIKitHapticEngine(ModelHapticServer(clock))
        let (feedback, output, made) = coreHapticsKeyboard(server, uikit: uikit.factory, makeFailures: 3)
        feedback.playKeyTap() // 2nd attempt
        clock.advance(to: clock.now + 0.1)
        feedback.playKeyTap() // 3rd: unavailable
        clock.advance(to: clock.now + 0.1)
        XCTAssertTrue(output.stats.unavailable)
        XCTAssertFalse(feedback.usesCoreHaptics)
        for _ in 0..<5 {
            feedback.playKeyTap()
            clock.advance(to: clock.now + 0.1)
        }
        XCTAssertEqual(feedback.stats.fallbackPlays, 5)
        XCTAssertEqual(uikit.server.felt, 5, "played on UIKit's generators")
        feedback.refreshSettings()
        clock.advance(to: clock.now + 0.1)
        XCTAssertTrue(feedback.usesCoreHaptics)
        XCTAssertEqual(made().count, 1)
        feedback.playKeyTap()
        XCTAssertEqual(server.felt, 1, "Core Haptics again after the appearance")
        XCTAssertEqual(uikit.server.felt, 5)
    }

    /// The engine starts but nothing it plays ever plays (every play throws): after a few keys the keyboard plays on
    /// UIKit's generators instead of restarting for every key.
    func testPlaysThatAlwaysFailFallBackToUIKitGenerators() {
        final class SilentDriver: HapticEngineDriver {
            var stoppedHandler: ((Int) -> Void)?
            var resetHandler: (() -> Void)?
            func start(_ completion: @escaping (Error?) -> Void) { completion(nil) }
            func stop(_ completion: @escaping () -> Void) { completion() }
            func makePlayer(_ taps: [HapticTap]) throws -> HapticPatternPlaying { Silent() }
            final class Silent: HapticPatternPlaying { func play() throws { throw ModelEngineNotRunning() } }
        }
        let clock = HapticClock()
        let uikit = ModelUIKitHapticEngine(ModelHapticServer(clock))
        let output = CoreHapticsOutput(makeDriver: { SilentDriver() }, perform: { $0() },
                                       clock: { MainActor.assumeIsolated { clock.now } })
        let feedback = KeyboardFeedbackEngine(factory: uikit.factory, coreHaptics: output, clock: { clock.now })
        feedback.soundEnabled = false
        for _ in 0..<20 {
            feedback.playKeyTap()
            clock.advance(to: clock.now + 0.1)
        }
        XCTAssertTrue(output.stats.unavailable)
        XCTAssertEqual(output.stats.playErrors, CoreHapticsOutput.failuresBeforeFallback * 2)
        XCTAssertEqual(uikit.server.felt, 20 - CoreHapticsOutput.failuresBeforeFallback * 2)
    }

    /// Settings toggled: each tier's patterns (strong is firmer and sharper than light), off plays nothing.
    func testIntensitySettingRebuildsThePatterns() {
        let clock = HapticClock()
        let server = ModelHapticServer(clock)
        let (feedback, output, made) = coreHapticsKeyboard(server)
        clock.advance(to: clock.now + 0.05)
        var keyTaps: [HapticIntensity: HapticTap] = [:]
        for tier in [HapticIntensity.light, .medium, .strong] {
            AppGroupConfig.hapticIntensity = tier
            feedback.refreshSettings()
            clock.advance(to: clock.now + 0.05)
            feedback.playKeyTap()
            keyTaps[tier] = HapticKind.key.taps(tier).first
            XCTAssertEqual(made().first?.lastTaps.count, 1)
        }
        XCTAssertLessThan(keyTaps[.light]!.intensity, keyTaps[.strong]!.intensity)
        XCTAssertLessThan(keyTaps[.light]!.sharpness, keyTaps[.strong]!.sharpness)
        XCTAssertGreaterThan(HapticKind.modifier.taps(.medium)[0].intensity, HapticKind.key.taps(.medium)[0].intensity)
        XCTAssertEqual(HapticKind.error.taps(.light).count, 3)
        AppGroupConfig.hapticIntensity = .off
        feedback.refreshSettings()
        let felt = server.felt
        feedback.playKeyTap(); feedback.playSelectionTick(); feedback.playDictationSuccess()
        clock.advance(to: clock.now + 0.1)
        XCTAssertEqual(server.felt, felt)
        XCTAssertEqual(feedback.stats.skippedOff, 3)
        XCTAssertEqual(output.stats.played, 3)
        XCTAssertTrue(HapticKind.key.taps(.off).isEmpty)
    }

    /// The touch path only enqueues: no engine call happens on the caller's thread; the output's queue plays them all.
    func testTouchPathOnlyEnqueues() {
        let clock = HapticClock()
        let server = ModelHapticServer(clock)
        var queued: [() -> Void] = []
        let (feedback, output, made) = coreHapticsKeyboard(server, perform: { queued.append($0) })
        for _ in 0..<50 {
            feedback.playKeyTap()
            clock.advance(to: clock.now + 0.06)
        }
        XCTAssertTrue(made().isEmpty, "no engine was touched on the touch path")
        XCTAssertEqual(feedback.stats.played, 50)
        XCTAssertEqual(output.stats.played, 0)
        func drain() {
            while !queued.isEmpty { queued.removeFirst()() }
        }
        drain() // the queue runs them in microseconds (the clock doesn't move)
        clock.advance(to: clock.now + 0.02) // the engine's start lands
        drain()
        XCTAssertEqual(made().count, 1)
        XCTAssertGreaterThanOrEqual(output.stats.played, 1)
    }

    /// Trackpad steps every 12 ms and hold-to-delete ticks every 75 ms, through a stop: each tick is felt.
    func testTrackpadAndDeleteTicksOnCoreHaptics() {
        for tier in [HapticIntensity.light, .medium, .strong] {
            AppGroupConfig.hapticIntensity = tier
            let clock = HapticClock()
            let server = ModelHapticServer(clock)
            let (feedback, _, _) = coreHapticsKeyboard(server)
            clock.advance(to: clock.now + 0.05)
            feedback.playLongPressActivate()
            var ticks = 0
            for step in 0..<500 {
                if step == 150 { server.systemStop(reason: 1) }
                feedback.playSelectionTick(); ticks += 1
                clock.advance(to: clock.now + 0.012)
            }
            for _ in 0..<20 {
                feedback.playSelectionTick(); ticks += 1
                clock.advance(to: clock.now + 0.075)
            }
            XCTAssertEqual(server.felt, ticks + 1, "\(tier)")
        }
    }
}
