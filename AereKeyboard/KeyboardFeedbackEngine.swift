import CoreHaptics
import QuartzCore
import UIKit

// MARK: - Generators (UIKit's, or a test's): the fallback when Core Haptics can't run

/// The calls the engine makes on an impact generator (`UIImpactFeedbackGenerator`; tests pass their own).
@MainActor
protocol ImpactHapticGenerator: AnyObject {
    func prepare()
    func impactOccurred(intensity: CGFloat)
}

/// The calls the engine makes on a selection generator (`UISelectionFeedbackGenerator`).
@MainActor
protocol SelectionHapticGenerator: AnyObject {
    func prepare()
    func selectionChanged()
}

/// The calls the engine makes on a notification generator (`UINotificationFeedbackGenerator`).
@MainActor
protocol NotificationHapticGenerator: AnyObject {
    func prepare()
    func notificationOccurred(_ type: UINotificationFeedbackGenerator.FeedbackType)
}

extension UIImpactFeedbackGenerator: ImpactHapticGenerator {}
extension UISelectionFeedbackGenerator: SelectionHapticGenerator {}
extension UINotificationFeedbackGenerator: NotificationHapticGenerator {}

/// Makes the engine's generators. `.system` makes UIKit's; tests make recorders.
@MainActor
struct HapticGeneratorFactory {
    var impact: (UIImpactFeedbackGenerator.FeedbackStyle) -> ImpactHapticGenerator
    var selection: () -> SelectionHapticGenerator
    var notification: () -> NotificationHapticGenerator

    static var system: HapticGeneratorFactory {
        HapticGeneratorFactory(
            impact: { UIImpactFeedbackGenerator(style: $0) },
            selection: { UISelectionFeedbackGenerator() },
            notification: { UINotificationFeedbackGenerator() }
        )
    }
}

/// What the engine was asked to play and what it did (a test seam; plain counters, nothing allocated).
struct HapticStats: Equatable {
    /// Calls to `play…` while haptics are on.
    var requested = 0
    /// Calls handed to the haptic output: the keyboard's Core Haptics engine, or a UIKit generator.
    var played = 0
    /// Calls dropped because the user turned haptics off.
    var skippedOff = 0
    /// Key taps dropped by the 10 ms double-touch guard.
    var skippedBurst = 0
    /// Calls dropped because there was no generator to play on (UIKit fallback).
    var skippedNoGenerator = 0
    /// Hand-overs from one generator of a pair to the other (UIKit fallback, `KeyboardFeedbackEngine.handOverInterval`).
    var handOvers = 0
    /// Lifecycle moments that re-armed the output (`KeyboardFeedbackEngine.rearm`).
    var rearms = 0
    /// Plays that went to UIKit's generators because Core Haptics wasn't available.
    var fallbackPlays = 0
}

/// Why the engine re-armed its output.
enum HapticRearmReason {
    /// The keyboard appeared (also re-reads the haptics settings).
    case appeared
    /// The host app is active again (back from the background, Control Center, a call).
    case hostActive
    /// The microphone started or stopped (dictation).
    case dictation
}

// MARK: - Core Haptics: the keyboard's own haptic engine

// `HapticKind`, `HapticTap` and what each plays at a strength: Shared/HapticStrength.swift.

/// The calls the Core Haptics output makes on an engine (`CHHapticEngine`; tests pass a model). The handlers and
/// completions may come on any thread.
protocol HapticEngineDriver: AnyObject {
    /// iOS stopped the engine (`CHHapticEngine.StoppedReason.rawValue`).
    var stoppedHandler: ((Int) -> Void)? { get set }
    /// The haptic server restarted: the engine is stopped and its players are gone.
    var resetHandler: (() -> Void)? { get set }
    func start(_ completion: @escaping (Error?) -> Void)
    func stop(_ completion: @escaping () -> Void)
    func makePlayer(_ taps: [HapticTap]) throws -> HapticPatternPlaying
}

/// A ready-made pattern (`CHHapticPatternPlayer`).
protocol HapticPatternPlaying: AnyObject {
    /// Plays now; throws when the engine isn't running.
    func play() throws
}

/// `CHHapticEngine`, haptics only (no audio session use), never shut down for being idle.
final class SystemHapticEngineDriver: HapticEngineDriver {
    private let engine: CHHapticEngine

    init() throws {
        engine = try CHHapticEngine()
        engine.playsHapticsOnly = true
        engine.isAutoShutdownEnabled = false
    }

    var stoppedHandler: ((Int) -> Void)? {
        didSet {
            let handler = stoppedHandler
            engine.stoppedHandler = { reason in handler?(reason.rawValue) }
        }
    }

    var resetHandler: (() -> Void)? {
        didSet {
            let handler = resetHandler
            engine.resetHandler = { handler?() }
        }
    }

    func start(_ completion: @escaping (Error?) -> Void) { engine.start(completionHandler: completion) }

    func stop(_ completion: @escaping () -> Void) { engine.stop { _ in completion() } }

    func makePlayer(_ taps: [HapticTap]) throws -> HapticPatternPlaying {
        let events = taps.map {
            CHHapticEvent(eventType: .hapticTransient, parameters: [
                CHHapticEventParameter(parameterID: .hapticIntensity, value: $0.intensity),
                CHHapticEventParameter(parameterID: .hapticSharpness, value: $0.sharpness),
            ], relativeTime: $0.time)
        }
        return SystemHapticPlayer(try engine.makePlayer(with: CHHapticPattern(events: events, parameters: [])))
    }
}

private final class SystemHapticPlayer: HapticPatternPlaying {
    let player: CHHapticPatternPlayer
    init(_ player: CHHapticPatternPlayer) { self.player = player }
    func play() throws { try player.start(atTime: CHHapticTimeImmediate) }
}

/// What the keyboard's Core Haptics engine did (Debug probe and log, tests).
struct CoreHapticsStats: Equatable {
    /// Patterns started on a running engine.
    var played = 0
    /// Of those, a key asked for while the engine was (re)starting, played once it ran.
    var playedLate = 0
    /// Asked for while the engine (re)started and too old by then, or replaced by a newer one; or failed twice.
    var dropped = 0
    /// Plays that threw: the engine had stopped without saying so. It is restarted and the key played then.
    var playErrors = 0
    /// Engine starts that completed, and that failed or timed out.
    var starts = 0
    var startFailures = 0
    var startTimeouts = 0
    /// Stops by iOS (`stoppedHandler`), the last one's reason, and haptic-server resets.
    var stops = 0
    var lastStopReason: Int?
    var resets = 0
    /// Core Haptics failed to start several times in a row: the keyboard plays on UIKit's generators until it appears
    /// again.
    var unavailable = false
}

/// The keyboard's own haptic engine, on Core Haptics.
///
/// **Why not UIKit's feedback generators.** Every `UIFeedbackGenerator` of a process plays through one shared UIKit
/// engine (`_UIFeedbackCoreHapticsEngine`). As UIKitCore 27.3 does it, that engine stops its Core Haptics engine
/// whenever its last generator goes idle — after every key at typing speed — and starts it again on the next key. The
/// stop is asynchronous, and UIKit marks itself stopped before it lands, so a key that comes in that gap (fast typing)
/// "starts" an engine that is still running, the stop then lands, and UIKit keeps playing into a stopped engine. It
/// also forgets its state only for some of Core Haptics' stop reasons, and a play on a generator that already has one
/// in flight never starts the engine. None of it reaches the app: no error, no callback. So under fast typing the
/// haptics went out, came back after a pause (UIKit's next clean stop and start), or not at all; replacing or pairing
/// generators (5efb014) can't help, they all share that engine.
///
/// This engine is started once per keyboard appearance and left running (`isAutoShutdownEnabled` off), so nothing
/// stops between keys. When iOS stops it (`stoppedHandler`), resets it (`resetHandler`), or a play throws because it
/// stopped without saying, the next key restarts it and is played as soon as it runs. A start never overlaps a stop
/// in flight; a start that hangs is abandoned for a new engine after `startTimeout`.
///
/// All of it runs on its own serial queue (`perform`): the touch path only enqueues a play.
final class CoreHapticsOutput: @unchecked Sendable {
    /// A start that hasn't completed by then is abandoned for a new engine.
    static let startTimeout: CFTimeInterval = 0.5
    /// A key asked for while the engine (re)starts is still played if the engine runs within this.
    static let lateLimit: CFTimeInterval = 0.12
    /// Players per frequent haptic, taking turns (a key never waits for the previous key's pattern to finish).
    static let ringSize = 3
    /// Consecutive failed starts before the keyboard falls back to UIKit's generators (until it appears again).
    static let failuresBeforeFallback = 3

    private enum EngineState {
        case stopped
        case starting(since: CFTimeInterval)
        case running
        case stopping(since: CFTimeInterval, restart: Bool)
    }

    private let makeDriver: () throws -> HapticEngineDriver
    private let perform: (@escaping () -> Void) -> Void
    private let clock: () -> CFTimeInterval
    private let log: (String) -> Void

    // Confined to `perform`'s queue.
    private var driver: HapticEngineDriver?
    private var state = EngineState.stopped
    /// Bumped whenever a start or stop in flight goes stale (a new engine, an iOS stop).
    private var generation = 0
    private var strength = HapticStrength.defaultValue
    private var players: [HapticKind: [HapticPatternPlaying]] = [:]
    private var nextPlayer: [HapticKind: Int] = [:]
    private var pending: (kind: HapticKind, at: CFTimeInterval)?
    private var failuresInARow = 0
    /// Plays that threw since the last one that played.
    private var playFailuresInARow = 0
    /// The keyboard that prepared the engine last (`prepare(owner:)`).
    private var owner: ObjectIdentifier?

    private let statsLock = NSLock()
    private var lockedStats = CoreHapticsStats()

    /// `perform` runs a block on the output's serial queue (tests: at once); `clock` is that queue's time.
    init(makeDriver: @escaping () throws -> HapticEngineDriver,
         perform: @escaping (@escaping () -> Void) -> Void,
         clock: @escaping () -> CFTimeInterval = CACurrentMediaTime,
         log: @escaping (String) -> Void = { _ in }) {
        self.makeDriver = makeDriver
        self.perform = perform
        self.clock = clock
        self.log = log
    }

    /// The keyboard process's engine; nil where the hardware has no haptics (the simulator, iPads).
    static let shared: CoreHapticsOutput? = {
        guard CHHapticEngine.capabilitiesForHardware().supportsHaptics else { return nil }
        let queue = DispatchQueue(label: "com.sanskarthapa.aere.haptics", qos: .userInteractive)
        return CoreHapticsOutput(
            makeDriver: { try SystemHapticEngineDriver() },
            perform: { queue.async(execute: $0) },
            log: { message in
                #if DEBUG
                AppGroupConfig.appendLog("Haptics", message)
                #endif
            }
        )
    }()

    var stats: CoreHapticsStats {
        statsLock.lock()
        defer { statsLock.unlock() }
        return lockedStats
    }

    /// Read on the touch path: a lock, no queue hop.
    var isUnavailable: Bool { stats.unavailable }

    private func count(_ change: (inout CoreHapticsStats) -> Void) {
        statsLock.lock()
        change(&lockedStats)
        statsLock.unlock()
    }

    // MARK: Entry points (any thread; they hop to the output's queue)

    func play(_ kind: HapticKind, strength: Double) {
        perform { self.handlePlay(kind, strength: strength) }
    }

    /// The keyboard appeared, the host is active again, or the mic started or stopped: be running for the next key.
    /// After an appearance (`retry`), Core Haptics is tried again even if it had failed. `owner`: the keyboard that
    /// is on screen now (only it can `suspend` the engine).
    func prepare(strength: Double, retry: Bool = false, owner: ObjectIdentifier? = nil) {
        perform {
            if let owner { self.owner = owner }
            if retry, self.failuresInARow > 0 || self.playFailuresInARow > 0 || self.stats.unavailable {
                self.failuresInARow = 0
                self.playFailuresInARow = 0
                self.count { $0.unavailable = false }
            }
            self.setStrength(strength)
            self.ensureRunning()
        }
    }

    /// The keyboard `owner` is gone: stop the engine (the next appearance starts it). A keyboard that isn't the one on
    /// screen any more (iOS often hides the old controller after showing the new one) stops nothing.
    func suspend(owner: ObjectIdentifier? = nil) {
        perform {
            if let owner, let current = self.owner, owner != current { return }
            self.dropPending()
            guard let driver = self.driver else { return }
            switch self.state {
            case .running, .starting:
                self.generation += 1
                let g = self.generation
                self.state = .stopping(since: self.clock(), restart: false)
                driver.stop { [weak self] in self?.perform { self?.stopFinished(g) } }
            case .stopping, .stopped:
                break
            }
        }
    }

    // MARK: Engine (on the output's queue)

    private func handlePlay(_ kind: HapticKind, strength: Double) {
        setStrength(strength)
        let now = clock()
        switch state {
        case .running:
            if playNow(kind) { return }
            // The engine stopped without saying so: restart it and play this key once it runs.
            count { $0.playErrors += 1 }
            log("play failed: restarting the engine")
            playFailuresInARow += 1
            if playFailuresInARow >= Self.failuresBeforeFallback * 2, !stats.unavailable {
                // Starts succeed but nothing plays: give the keys to UIKit's generators until the next appearance.
                count { $0.unavailable = true }
                log("Core Haptics plays keep failing: UIKit's generators until the keyboard appears again")
            }
            state = .stopped
            players.removeAll()
            hold(kind, at: now)
            ensureRunning()
        case .starting(let since):
            hold(kind, at: now)
            if now - since > Self.startTimeout {
                count { $0.startTimeouts += 1 }
                log("start didn't complete in \(Int(Self.startTimeout * 1000)) ms: new engine")
                replaceDriver()
                ensureRunning()
            }
        case .stopping(let since, _):
            hold(kind, at: now)
            if now - since > Self.startTimeout {
                log("stop didn't complete in \(Int(Self.startTimeout * 1000)) ms: new engine")
                replaceDriver()
            }
            ensureRunning()
        case .stopped:
            hold(kind, at: now)
            ensureRunning()
        }
    }

    private func hold(_ kind: HapticKind, at time: CFTimeInterval) {
        if pending != nil { count { $0.dropped += 1 } }
        pending = (kind, time)
    }

    private func dropPending() {
        if pending != nil { count { $0.dropped += 1 } }
        pending = nil
    }

    private func ensureRunning() {
        switch state {
        case .running, .starting:
            return
        case .stopping(let since, _):
            state = .stopping(since: since, restart: true) // started once the stop has landed
            return
        case .stopped:
            break
        }
        if driver == nil {
            do {
                let made = try makeDriver()
                wire(made)
                driver = made
            } catch {
                dropPending()
                startFailed("engine", error)
                return
            }
        }
        generation += 1
        let g = generation
        state = .starting(since: clock())
        driver?.start { [weak self] error in self?.perform { self?.startFinished(g, error) } }
    }

    private func startFinished(_ g: Int, _ error: Error?) {
        guard g == generation, case .starting = state else { return }
        if let error {
            state = .stopped
            dropPending()
            startFailed("start", error)
            return
        }
        state = .running
        failuresInARow = 0
        count { $0.starts += 1 }
        makeFrequentPlayers()
        if let held = pending {
            pending = nil
            if clock() - held.at <= Self.lateLimit, playNow(held.kind) {
                count { $0.playedLate += 1 }
            } else {
                count { $0.dropped += 1 }
            }
        }
    }

    private func stopFinished(_ g: Int) {
        guard g == generation, case .stopping(_, let restart) = state else { return }
        state = .stopped
        if restart { ensureRunning() }
    }

    private func startFailed(_ what: String, _ error: Error) {
        failuresInARow += 1
        count { $0.startFailures += 1 }
        log("\(what) failed (\(failuresInARow) in a row): \(error.localizedDescription)")
        if failuresInARow >= Self.failuresBeforeFallback, !stats.unavailable {
            count { $0.unavailable = true }
            log("Core Haptics unavailable: UIKit's generators until the keyboard appears again")
        }
    }

    private func wire(_ driver: HapticEngineDriver) {
        driver.stoppedHandler = { [weak self, weak driver] reason in
            self?.perform {
                guard let self, let driver, driver === self.driver else { return }
                self.systemStopped(reason)
            }
        }
        driver.resetHandler = { [weak self, weak driver] in
            self?.perform {
                guard let self, let driver, driver === self.driver else { return }
                self.systemReset()
            }
        }
    }

    private func systemStopped(_ reason: Int) {
        let wanted = wantsToRun
        generation += 1
        state = .stopped
        count { $0.stops += 1; $0.lastStopReason = reason }
        log("engine stopped by iOS (reason \(reason)); the next key restarts it")
        if wanted { ensureRunning() } // a key is waiting, or a start was asked for behind a stop
    }

    private func systemReset() {
        let wanted = wantsToRun
        generation += 1
        state = .stopped
        players.removeAll()
        count { $0.resets += 1 }
        log("haptic server reset; the next key restarts the engine")
        if wanted { ensureRunning() }
    }

    /// A key is waiting, or a restart was asked for while a stop was in flight.
    private var wantsToRun: Bool {
        if pending != nil { return true }
        if case .stopping(_, true) = state { return true }
        return false
    }

    private func replaceDriver() {
        generation += 1
        driver?.stoppedHandler = nil
        driver?.resetHandler = nil
        driver = nil
        players.removeAll()
        state = .stopped
    }

    /// The players are made for one strength: new ones only when it changes (a setting, so when the keyboard appears).
    private func setStrength(_ newStrength: Double) {
        guard newStrength != strength else { return }
        strength = newStrength
        players.removeAll()
        if case .running = state { makeFrequentPlayers() }
    }

    /// Ready before the first key.
    private func makeFrequentPlayers() {
        for kind in HapticKind.frequent { _ = ring(for: kind) }
    }

    private func ring(for kind: HapticKind) -> [HapticPatternPlaying]? {
        if let ring = players[kind], !ring.isEmpty { return ring }
        guard let driver else { return nil }
        let taps = kind.taps(strength: strength)
        guard !taps.isEmpty else { return nil }
        do {
            let ring = try (0..<(kind.isFrequent ? Self.ringSize : 1)).map { _ in try driver.makePlayer(taps) }
            players[kind] = ring
            return ring
        } catch {
            log("player failed: \(error.localizedDescription)")
            return nil
        }
    }

    private func playNow(_ kind: HapticKind) -> Bool {
        guard let ring = ring(for: kind) else { return false }
        let i = (nextPlayer[kind] ?? 0) % ring.count
        nextPlayer[kind] = i + 1
        do {
            try ring[i].play()
            playFailuresInARow = 0
            count { $0.played += 1 }
            return true
        } catch {
            players[kind] = nil
            return false
        }
    }
}

// MARK: - Engine

/// Tactile feedback for typing.
///
/// Plays on the keyboard's own Core Haptics engine (`CoreHapticsOutput`, which says why UIKit's generators lost
/// haptics under fast typing). Where Core Haptics isn't there (the simulator) or fails to start, it plays on UIKit's
/// generators as before: one impact style per old setting (light, medium, strong) with its intensity scaled to the
/// strength, each kind as a pair that hands over every `handOverInterval` and is replaced on appear, host active and
/// mic changes.
@MainActor
final class KeyboardFeedbackEngine {
    /// How long one generator of a pair plays before the other takes over (UIKit fallback).
    static let handOverInterval: CFTimeInterval = 1.0

    /// Two impact generators of `activeStyle` (UIKit fallback; none while haptics are off or Core Haptics plays).
    private var impacts: [ImpactHapticGenerator] = []
    /// Two selection generators (the medium tier's ticks; the other tiers tick on `impacts`).
    private var selections: [SelectionHapticGenerator] = []
    /// Made on the first dictation result after a rearm (rare, so it needs no pair).
    private var notificationGenerator: NotificationHapticGenerator?
    /// Which generator of each pair plays, and since when.
    private var current = 0
    private var currentSince: CFTimeInterval = 0

    private var activeStyle: UIImpactFeedbackGenerator.FeedbackStyle?
    private var lastImpactTimestamp: CFTimeInterval = 0

    /// 0 (off) to 1 (`HapticStrength`).
    var strength: Double = AppGroupConfig.hapticStrength
    /// The old setting nearest to `strength`: UIKit's impact style in the fallback.
    var intensity: HapticIntensity { HapticIntensity(nearest: strength) }
    var soundEnabled: Bool = AppGroupConfig.keyClickSound

    private let factory: HapticGeneratorFactory
    /// The keyboard's Core Haptics engine (nil: UIKit's generators only).
    let coreHaptics: CoreHapticsOutput?
    private let clock: () -> CFTimeInterval
    private(set) var stats = HapticStats()

    /// Both nil: the process's Core Haptics engine where there is one, UIKit's generators otherwise. A `factory` alone:
    /// UIKit's generators (or a test's) only.
    init(factory: HapticGeneratorFactory? = nil, coreHaptics: CoreHapticsOutput? = nil,
         clock: @escaping () -> CFTimeInterval = CACurrentMediaTime) {
        self.factory = factory ?? .system
        self.coreHaptics = coreHaptics ?? (factory == nil ? CoreHapticsOutput.shared : nil)
        self.clock = clock
        if usesCoreHaptics {
            if strength > 0 { self.coreHaptics?.prepare(strength: strength, owner: ObjectIdentifier(self)) }
        } else {
            buildGenerators()
        }
    }

    /// Core Haptics plays (else UIKit's generators).
    var usesCoreHaptics: Bool {
        guard let coreHaptics else { return false }
        return !coreHaptics.isUnavailable
    }

    /// Re-reads the haptics settings and gets the output ready (every keyboard appearance).
    func refreshSettings() {
        strength = AppGroupConfig.hapticStrength
        soundEnabled = AppGroupConfig.keyClickSound
        rearm(.appeared)
    }

    /// A moment iOS is likely to have stopped haptics: Core Haptics is (re)started if it isn't running; UIKit's
    /// generators are replaced with fresh ones.
    func rearm(_ reason: HapticRearmReason) {
        stats.rearms += 1
        if let coreHaptics, strength > 0 {
            coreHaptics.prepare(strength: strength, retry: reason == .appeared, owner: ObjectIdentifier(self))
        }
        if usesCoreHaptics {
            releaseGenerators()
        } else {
            buildGenerators()
        }
    }

    /// The keyboard went away: Core Haptics stops until it appears again (unless another keyboard has prepared it
    /// since). Debug builds log the counters.
    func keyboardDidDisappear() {
        coreHaptics?.suspend(owner: ObjectIdentifier(self))
        #if DEBUG
        AppGroupConfig.appendLog("Haptics", summary)
        #endif
    }

    func prepare() {
        guard intensity != .off else { return }
        if let coreHaptics, usesCoreHaptics {
            coreHaptics.prepare(strength: strength)
            return
        }
        if impacts.isEmpty || activeStyle != Self.style(for: intensity) { buildGenerators() }
        if impacts.indices.contains(current) { impacts[current].prepare() }
        if selections.indices.contains(current) { selections[current].prepare() }
    }

    /// Standard letter / character key tap — fired synchronously inside UIKit `touchesBegan`.
    func playKeyTap() {
        if soundEnabled {
            UIDevice.current.playInputClick()
        }
        fireImpact(isModifier: false)
    }

    /// Modifier / space / return / delete key tap — subtly firmer on the same impact style, so Taptic Engine
    /// engagement stays consistent.
    func playModifierTap() {
        if soundEnabled {
            UIDevice.current.playInputClick()
        }
        fireImpact(isModifier: true)
    }

    /// Subtle tick for hold-to-delete repeats, alternate picker slides, and trackpad steps.
    func playSelectionTick() {
        guard admit() else { return }
        if playOnCoreHaptics(.tick) { return }
        let now = clock()
        switch intensity {
        case .off:
            break
        case .light:
            playImpact(0.42, .tick, prepareAfter: false, now: now)
        case .medium where strength != HapticStrength.medium:
            // The selection generator has no strength: off its mark, the impact one ticks (0.42 of the most, as in Core Haptics).
            playImpact(0.42 / 0.66, .tick, prepareAfter: false, now: now)
        case .medium:
            handOverIfDue(now)
            if selections.isEmpty { buildGenerators() }
            guard selections.indices.contains(current) else {
                stats.skippedNoGenerator += 1
                return
            }
            let generator = selections[current]
            generator.selectionChanged()
            generator.prepare()
            stats.played += 1
        case .strong:
            playImpact(0.68, .tick, prepareAfter: false, now: now)
        }
    }

    /// Distinct confirmation pulse when entering trackpad mode or opening long-press alternates.
    func playLongPressActivate() {
        guard admit() else { return }
        if playOnCoreHaptics(.longPress) { return }
        playImpact(1.0, .longPress, prepareAfter: true, now: clock())
    }

    func playDictationStart() {
        guard admit() else { return }
        if playOnCoreHaptics(.dictationStart) { return }
        playImpact(0.95, .dictationStart, prepareAfter: true, now: clock())
    }

    func playDictationSuccess() {
        playNotification(.success)
    }

    func playDictationError() {
        playNotification(.error)
    }

    /// The counters in one line (Debug probe and log).
    var summary: String {
        let s = stats
        var line = "requested=\(s.requested) played=\(s.played) off=\(s.skippedOff) burst=\(s.skippedBurst) " +
            "noGenerator=\(s.skippedNoGenerator) handOvers=\(s.handOvers) rearms=\(s.rearms) fallback=\(s.fallbackPlays)"
        if let c = coreHaptics?.stats {
            line += " backend=\(usesCoreHaptics ? "coreHaptics" : "uikit") chPlayed=\(c.played) chLate=\(c.playedLate) " +
                "chDropped=\(c.dropped) chPlayErrors=\(c.playErrors) chStarts=\(c.starts) " +
                "chStartFailures=\(c.startFailures) chStartTimeouts=\(c.startTimeouts) chStops=\(c.stops) " +
                "chLastStop=\(c.lastStopReason.map(String.init) ?? "-") chResets=\(c.resets)"
        } else {
            line += " backend=uikit"
        }
        return line
    }

    // MARK: - Private

    private static func style(for intensity: HapticIntensity) -> UIImpactFeedbackGenerator.FeedbackStyle? {
        switch intensity {
        case .off: return nil
        case .light: return .soft
        case .medium: return .light
        case .strong: return .rigid
        }
    }

    /// Counts the request; false (and counted as skipped) when the user turned haptics off.
    private func admit() -> Bool {
        guard intensity != .off else {
            stats.skippedOff += 1
            return false
        }
        stats.requested += 1
        return true
    }

    /// Hands the haptic to Core Haptics (one enqueue); false when the keyboard plays on UIKit's generators.
    private func playOnCoreHaptics(_ kind: HapticKind) -> Bool {
        guard let coreHaptics else { return false }
        guard !coreHaptics.isUnavailable else {
            stats.fallbackPlays += 1
            if impacts.isEmpty { buildGenerators() }
            return false
        }
        coreHaptics.play(kind, strength: strength)
        stats.played += 1
        if !impacts.isEmpty { releaseGenerators() } // Core Haptics is back after a fallback
        return true
    }

    private func releaseGenerators() {
        impacts = []
        selections = []
        notificationGenerator = nil
        activeStyle = Self.style(for: intensity)
    }

    /// Fresh generators for the current intensity (none while it is off), the first of each pair prepared.
    private func buildGenerators() {
        activeStyle = Self.style(for: intensity)
        notificationGenerator = nil
        current = 0
        currentSince = clock()
        guard let style = activeStyle else {
            impacts = []
            selections = []
            return
        }
        impacts = [factory.impact(style), factory.impact(style)]
        impacts[0].prepare()
        if intensity == .medium {
            selections = [factory.selection(), factory.selection()]
            selections[0].prepare()
        } else {
            selections = []
        }
    }

    /// Every `handOverInterval`, the other generator of each pair takes over (UIKit fallback).
    private func handOverIfDue(_ now: CFTimeInterval) {
        guard now - currentSince >= Self.handOverInterval else { return }
        current ^= 1
        currentSince = now
        stats.handOvers += 1
    }

    /// `power`: `kind` at the nearest old setting; between two settings it is scaled to the strength.
    private func playImpact(_ power: CGFloat, _ kind: HapticKind, prepareAfter: Bool, now: CFTimeInterval) {
        handOverIfDue(now)
        if impacts.isEmpty || activeStyle != Self.style(for: intensity) { buildGenerators() }
        guard impacts.indices.contains(current) else {
            stats.skippedNoGenerator += 1
            return
        }
        let generator = impacts[current]
        generator.impactOccurred(intensity: min(1, power * CGFloat(kind.scale(strength: strength))))
        if prepareAfter { generator.prepare() }
        stats.played += 1
    }

    private func playNotification(_ type: UINotificationFeedbackGenerator.FeedbackType) {
        guard admit() else { return }
        let kind: HapticKind = type == .success ? .success : .error
        if playOnCoreHaptics(kind) { return }
        // The notification generator has no strength either. From Light to Strong these haptics are all the same; fainter or
        // firmer ones are played as the impacts they are made of.
        let taps = kind.taps(strength: strength)
        if taps != kind.taps(.medium) {
            playImpacts(taps)
            return
        }
        let generator = notificationGenerator ?? factory.notification()
        notificationGenerator = generator
        generator.notificationOccurred(type)
        generator.prepare()
        stats.played += 1
    }

    private func playImpacts(_ taps: [HapticTap]) {
        handOverIfDue(clock())
        if impacts.isEmpty || activeStyle != Self.style(for: intensity) { buildGenerators() }
        guard impacts.indices.contains(current) else {
            stats.skippedNoGenerator += 1
            return
        }
        let generator = impacts[current]
        for tap in taps {
            guard tap.time > 0 else {
                generator.impactOccurred(intensity: CGFloat(tap.intensity))
                continue
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + tap.time) {
                MainActor.assumeIsolated { generator.impactOccurred(intensity: CGFloat(tap.intensity)) }
            }
        }
        stats.played += 1
    }

    private func fireImpact(isModifier: Bool) {
        guard admit() else { return }

        // Guard against simultaneous sub-10ms Taptic collisions while allowing 100+ WPM rollover
        let now = clock()
        if now - lastImpactTimestamp < 0.010 {
            stats.skippedBurst += 1
            return
        }
        lastImpactTimestamp = now

        if playOnCoreHaptics(isModifier ? .modifier : .key) { return }

        let power: CGFloat
        switch intensity {
        case .off:
            return
        case .light:
            power = isModifier ? 0.78 : 0.62
        case .medium:
            power = isModifier ? 0.96 : 0.84
        case .strong:
            power = isModifier ? 1.0 : 0.90
        }

        playImpact(power, isModifier ? .modifier : .key, prepareAfter: true, now: now)
    }
}

#if DEBUG
/// Debug builds: the haptic counters as an accessibility value (`keyboard.debug.haptics`) for the live UI tests, which
/// can't feel a haptic or read the keyboard's memory. Read only when asked: nothing on the touch path.
final class HapticStatsProbeView: UIView {
    weak var engine: KeyboardFeedbackEngine?

    override init(frame: CGRect) {
        super.init(frame: frame)
        isUserInteractionEnabled = false
        isAccessibilityElement = true
        accessibilityIdentifier = "keyboard.debug.haptics"
        accessibilityLabel = "haptics"
        alpha = 0.02
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override var accessibilityValue: String? {
        get {
            MainActor.assumeIsolated { engine?.summary ?? "none" }
        }
        set {}
    }
}
#endif
