import Foundation
import os

/// Performance instrumentation for the keyboard's hot paths.
///
/// Every interval is an `os_signpost` (subsystem `com.sanskarthapa.aere`, category
/// `Performance`), so a device profile in Instruments (Points of Interest / os_signpost) shows each
/// keystroke, suggestion refresh, swipe decode, dictation start and cleanup on a timeline. Signposts cost
/// a few nanoseconds when nobody is recording.
///
/// In addition, `KeyboardPerfStats` keeps a tiny in-memory latency histogram per interval (count, p50, p95,
/// max) that the debug log can dump, so regressions show up without attaching Instruments.
enum KeyboardSignpost {
    enum Interval: String, CaseIterable {
        case launch = "Launch"                     // viewDidLoad -> first viewDidAppear
        case keystroke = "Keystroke"               // touch up -> text inserted + grid updated
        case suggestions = "Suggestions"           // suggestion refresh (sync or async)
        case swipeDecode = "SwipeDecode"           // finished swipe -> word committed
        case pageSwitch = "PageSwitch"             // 123 / ABC / #+= rebuild
        case dictationStart = "DictationStart"     // mic press -> first audio chunk
        case firstPartial = "FirstPartial"         // mic press -> first partial transcript
        case transcribe = "Transcribe"             // ✓ -> final transcript
        case cleanup = "Cleanup"                   // Apple Intelligence cleanup
        case webViewSetup = "WebViewSetup"         // hidden capture WKWebView creation
        case emojiOpen = "EmojiOpen"               // emoji key -> panel shown
    }

    static let log = OSLog(subsystem: "com.sanskarthapa.aere", category: "Performance")
    private static let signposter = OSSignposter(logHandle: log)

    struct Token {
        let id: OSSignpostID
        let state: OSSignpostIntervalState
        let start: UInt64
    }

    static func begin(_ interval: Interval) -> Token {
        let id = signposter.makeSignpostID()
        let state: OSSignpostIntervalState
        switch interval {
        case .launch: state = signposter.beginInterval("Launch", id: id)
        case .keystroke: state = signposter.beginInterval("Keystroke", id: id)
        case .suggestions: state = signposter.beginInterval("Suggestions", id: id)
        case .swipeDecode: state = signposter.beginInterval("SwipeDecode", id: id)
        case .pageSwitch: state = signposter.beginInterval("PageSwitch", id: id)
        case .dictationStart: state = signposter.beginInterval("DictationStart", id: id)
        case .firstPartial: state = signposter.beginInterval("FirstPartial", id: id)
        case .transcribe: state = signposter.beginInterval("Transcribe", id: id)
        case .cleanup: state = signposter.beginInterval("Cleanup", id: id)
        case .webViewSetup: state = signposter.beginInterval("WebViewSetup", id: id)
        case .emojiOpen: state = signposter.beginInterval("EmojiOpen", id: id)
        }
        return Token(id: id, state: state, start: DispatchTime.now().uptimeNanoseconds)
    }

    static func end(_ interval: Interval, _ token: Token) {
        switch interval {
        case .launch: signposter.endInterval("Launch", token.state)
        case .keystroke: signposter.endInterval("Keystroke", token.state)
        case .suggestions: signposter.endInterval("Suggestions", token.state)
        case .swipeDecode: signposter.endInterval("SwipeDecode", token.state)
        case .pageSwitch: signposter.endInterval("PageSwitch", token.state)
        case .dictationStart: signposter.endInterval("DictationStart", token.state)
        case .firstPartial: signposter.endInterval("FirstPartial", token.state)
        case .transcribe: signposter.endInterval("Transcribe", token.state)
        case .cleanup: signposter.endInterval("Cleanup", token.state)
        case .webViewSetup: signposter.endInterval("WebViewSetup", token.state)
        case .emojiOpen: signposter.endInterval("EmojiOpen", token.state)
        }
        KeyboardPerfStats.shared.record(interval, nanoseconds: DispatchTime.now().uptimeNanoseconds &- token.start)
    }

    /// Times `body` as one interval.
    @discardableResult
    static func measure<T>(_ interval: Interval, _ body: () throws -> T) rethrows -> T {
        let token = begin(interval)
        defer { end(interval, token) }
        return try body()
    }
}

/// Fixed-size rolling latency samples per interval (last 256), thread-safe. Summaries go to the debug log.
final class KeyboardPerfStats: @unchecked Sendable {
    static let shared = KeyboardPerfStats()
    private let lock = NSLock()
    private var samples: [KeyboardSignpost.Interval: [Double]] = [:]
    private static let capacity = 256

    func record(_ interval: KeyboardSignpost.Interval, nanoseconds: UInt64) {
        let ms = Double(nanoseconds) / 1_000_000
        lock.lock()
        var list = samples[interval, default: []]
        if list.count >= Self.capacity { list.removeFirst(list.count - Self.capacity + 1) }
        list.append(ms)
        samples[interval] = list
        lock.unlock()
    }

    struct Summary: Equatable {
        let count: Int
        let p50: Double
        let p95: Double
        let max: Double
    }

    func summary(_ interval: KeyboardSignpost.Interval) -> Summary? {
        lock.lock()
        let list = samples[interval] ?? []
        lock.unlock()
        guard !list.isEmpty else { return nil }
        let sorted = list.sorted()
        func pct(_ p: Double) -> Double { sorted[min(sorted.count - 1, Int(Double(sorted.count - 1) * p + 0.5))] }
        return Summary(count: sorted.count, p50: pct(0.5), p95: pct(0.95), max: sorted.last ?? 0)
    }

    /// One line per interval with samples, e.g. "Keystroke n=120 p50=0.4ms p95=1.2ms max=3.0ms".
    func report() -> String {
        KeyboardSignpost.Interval.allCases.compactMap { interval in
            summary(interval).map {
                String(format: "%@ n=%d p50=%.1fms p95=%.1fms max=%.1fms", interval.rawValue, $0.count, $0.p50, $0.p95, $0.max)
            }
        }.joined(separator: "; ")
    }

    func reset() {
        lock.lock()
        samples.removeAll()
        lock.unlock()
    }
}

/// Counts how often the host's text lagged behind the keyboard when a word was committed, and what autocorrect
/// did about it (docs/research/multi-word-autocorrect.md, Stage 1). Written to the App Group log as one
/// `[Autocorrect]` line each time the keyboard hides, next to the `[Perf]` line, so a device build can confirm how
/// often a slow host used to cost a correction.
final class AutocorrectLagStats: @unchecked Sendable {
    static let shared = AutocorrectLagStats()

    struct Snapshot: Equatable {
        /// Words committed with autocorrect on.
        var commits = 0
        /// Commits where the host's current word differed from the keyboard's: the old guard skipped every one
        /// and locked the word.
        var guardMisses = 0
        /// Commits made while the host was only behind (its text an earlier state of ours): corrected anyway.
        var laggingCommits = 0
        /// Commits skipped because the host's text had really diverged from what the keyboard typed.
        var divergedSkips = 0
        /// `textDidChange` notices after the 120 ms echo window that were only our own edit arriving late (kept).
        var lateEchoesKept = 0
        /// Late notices that looked like a real external edit (window, revert record and taps cleared).
        var lateResets = 0
        /// Words changed by autocorrect, and how many of those were an earlier word fixed together with a later one.
        var wordsFixed = 0
        var earlierWordsFixed = 0
    }

    private let lock = NSLock()
    private var current = Snapshot()

    func update(_ body: (inout Snapshot) -> Void) {
        lock.lock()
        body(&current)
        lock.unlock()
    }

    func snapshot() -> Snapshot {
        lock.lock()
        defer { lock.unlock() }
        return current
    }

    /// e.g. "commits=120 guardMiss=9 lagging=9 diverged=0 lateEchoKept=3 lateReset=1 fixed=14 earlierFixed=4";
    /// empty when nothing happened.
    func report() -> String {
        let s = snapshot()
        guard s.commits > 0 || s.lateEchoesKept > 0 || s.lateResets > 0 else { return "" }
        return "commits=\(s.commits) guardMiss=\(s.guardMisses) lagging=\(s.laggingCommits) diverged=\(s.divergedSkips) " +
            "lateEchoKept=\(s.lateEchoesKept) lateReset=\(s.lateResets) fixed=\(s.wordsFixed) earlierFixed=\(s.earlierWordsFixed)"
    }

    func reset() {
        lock.lock()
        current = Snapshot()
        lock.unlock()
    }
}

#if DEBUG
/// Debug-only benchmark hook: the exact moment of each key's touch-up, for touch-up → host-text latency.
///
/// When the App Group bool `diagnostics.benchStampTouchUp` is on (read once per keyboard appearance), every
/// `touchesEnded` on the key grid records the touch's `UITouch.timestamp` converted to `mach_absolute_time` ticks,
/// plus the ticks when the grid finished handling it, in a 256-entry ring buffer. The buffer is written to the
/// App Group key `diagnostics.benchTouchUpStamps` 0.25 s after the last touch-up (and when the keyboard hides), as
///
///     { "seq": <stamps recorded so far>, "numer": n, "denom": d, "stamps": [[seq, upTicks, handledTicks], …] }
///
/// oldest first. Nanoseconds = ticks × numer / denom: the clock the benchmark's `BenchClock` and the host app's
/// stamps use. The simulator shares the Mac's mach clock, so a test on the Mac can line them up directly.
/// Off (the default), the only cost is one `Bool` check per touch-up, and Release builds don't contain it.
@MainActor
enum KeyboardBenchStamp {
    static let enabledKey = "diagnostics.benchStampTouchUp"
    static let stampsKey = "diagnostics.benchTouchUpStamps"
    static let capacity = 256

    private(set) static var isEnabled = false
    private static var ring: [(seq: Int, up: UInt64, handled: UInt64)] = []
    private static var seq = 0
    private static var flushWork: DispatchWorkItem?
    private static let timebase: mach_timebase_info_data_t = {
        var info = mach_timebase_info_data_t()
        mach_timebase_info(&info)
        return info
    }()

    /// Reads the switch; call when the keyboard appears.
    static func refresh(defaults: UserDefaults = AppGroupConfig.defaults) {
        isEnabled = defaults.bool(forKey: enabledKey)
        if !isEnabled {
            ring.removeAll()
            flushWork?.cancel()
            flushWork = nil
        }
    }

    /// `UITouch.timestamp` (seconds on the `mach_absolute_time` clock, like `CACurrentMediaTime`) → mach ticks.
    static func machTicks(fromUptime seconds: TimeInterval) -> UInt64 {
        guard seconds > 0 else { return 0 }
        return UInt64((seconds * 1_000_000_000 * Double(timebase.denom) / Double(timebase.numer)).rounded())
    }

    static func recordTouchUp(_ timestamp: TimeInterval, defaults: UserDefaults = AppGroupConfig.defaults) {
        let handled = mach_absolute_time()
        seq += 1
        ring.append((seq, machTicks(fromUptime: timestamp), handled))
        if ring.count > capacity { ring.removeFirst(ring.count - capacity) }
        flushWork?.cancel()
        let work = DispatchWorkItem { MainActor.assumeIsolated { flush(defaults: defaults) } }
        flushWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.25, execute: work)
    }

    /// Writes the ring to the App Group now (also called when the keyboard hides).
    static func flush(defaults: UserDefaults = AppGroupConfig.defaults) {
        flushWork?.cancel()
        flushWork = nil
        guard isEnabled else { return }
        defaults.set([
            "seq": seq,
            "numer": Int(timebase.numer),
            "denom": Int(timebase.denom),
            "stamps": ring.map { [Int64($0.seq), Int64(bitPattern: $0.up), Int64(bitPattern: $0.handled)] },
        ] as [String: Any], forKey: stampsKey)
    }

    /// Tests: switch on or off without the App Group, with an empty ring.
    static func setEnabledForTesting(_ on: Bool) {
        isEnabled = on
        ring.removeAll()
        seq = 0
        flushWork?.cancel()
        flushWork = nil
    }
}
#endif
