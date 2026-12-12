import QuartzCore
import UIKit
import os

/// On-device keystroke telemetry for diagnosing dropped / mangled keystrokes on real hardware.
///
/// Enabled from the containing app ("Touch Telemetry" section). When enabled, every event is:
///   * appended to an in-memory buffer that is flushed to the App Group (`AppGroupConfig.touchTrace`)
///     after ~0.75s of idle (so the flush never runs mid-burst), and
///   * mirrored to `os_log` (subsystem `com.sanskarthapa.aere.keyboard`, category `touch`)
///     so it can also be streamed live in Console.app.
///
/// Line format: `<seconds since session start> <TAG> ...`. Tags:
///   `W+` / `W-` / `Wx`  touch began / ended / cancelled as seen by a passive recognizer on the WINDOW
///                       (ground truth: the hardware touch exists even if the grid never hears about it)
///   `B`                 grid `touchesBegan` (lat = delivery latency vs. `UITouch.timestamp`)
///   `B-MISS`            grid got the touch but no key was hit
///   `BIAS`              prefix seam-bias changed the hit key
///   `R`                 rollover commit of an older touch triggered by a newer touch
///   `E`                 grid `touchesEnded` and what it did (commit / reject / already-committed / orphan)
///   `C`                 grid `touchesCancelled` (+ which ancestor recognizers were active = the culprit)
///   `LP` / `TP`         long-press alternates / spacebar trackpad activated
///   `I` / `D`           `textDocumentProxy.insertText` / `deleteBackward` (with call duration)
///   `H`                 view-model handler duration for a commit
///   `RB`                `rebuildKeys` (run or deferred)
///   `GR`                gesture recognizer inventory on grid → window chain
///   `STALL`             main thread missed frames (gap between display-link callbacks)
@MainActor
final class TouchTelemetry {
    static let shared = TouchTelemetry()

    private(set) var isEnabled: Bool = false

    private var buffer: [String] = []
    private var flushWork: DispatchWorkItem?
    private var sessionStart: CFTimeInterval = CACurrentMediaTime()
    private var touchNumbers: [ObjectIdentifier: Int] = [:]
    private var nextTouchNumber: Int = 1
    private var stallLink: CADisplayLink?
    private var lastFrameTimestamp: CFTimeInterval = 0
    private let logger = Logger(subsystem: "com.sanskarthapa.aere.keyboard", category: "touch")

    private init() {}

    // MARK: - Lifecycle

    func refreshEnabled(sessionInfo: @autoclosure () -> String) {
        let enabled = AppGroupConfig.touchTelemetryEnabled
        if enabled && !isEnabled {
            isEnabled = true
            sessionStart = CACurrentMediaTime()
            nextTouchNumber = 1
            touchNumbers.removeAll()
            record("SESSION up0=\(String(format: "%.3f", sessionStart)) \(sessionInfo())")
            startStallDetector()
        } else if !enabled && isEnabled {
            flushNow()
            isEnabled = false
            stopStallDetector()
        }
    }

    func suspend() {
        guard isEnabled else { return }
        record("SESSION end")
        flushNow()
        isEnabled = false
        stopStallDetector()
    }

    // MARK: - Touch Numbering

    /// Assigns a fresh short number to a touch at the moment it begins (UIKit may recycle UITouch objects).
    @discardableResult
    func beginNumber(for touch: UITouch) -> Int {
        let n = nextTouchNumber
        nextTouchNumber &+= 1
        touchNumbers[ObjectIdentifier(touch)] = n
        if touchNumbers.count > 128 {
            touchNumbers.removeAll(keepingCapacity: true)
            touchNumbers[ObjectIdentifier(touch)] = n
        }
        return n
    }

    /// Number already assigned by the window observer, or a fresh one if the grid sees it first.
    func number(for touch: UITouch) -> Int {
        if let n = touchNumbers[ObjectIdentifier(touch)] { return n }
        return beginNumber(for: touch)
    }

    // MARK: - Recording

    func record(_ message: @autoclosure () -> String) {
        guard isEnabled else { return }
        let line = String(format: "%8.3f ", CACurrentMediaTime() - sessionStart) + message()
        buffer.append(line)
        logger.notice("\(line, privacy: .public)")
        scheduleFlush()
    }

    /// Times `body` and records `label dur=…ms` when telemetry is on (zero overhead otherwise).
    func timed<T>(_ label: @autoclosure () -> String, _ body: () -> T) -> T {
        guard isEnabled else { return body() }
        let start = CACurrentMediaTime()
        let result = body()
        let dur = CACurrentMediaTime() - start
        record("\(label()) dur=\(Self.ms(dur))")
        return result
    }

    func relativeTime(_ timestamp: TimeInterval) -> String {
        String(format: "%.3f", timestamp - sessionStart)
    }

    func flushNow() {
        flushWork?.cancel()
        flushWork = nil
        guard !buffer.isEmpty else { return }
        let lines = buffer
        buffer.removeAll(keepingCapacity: true)
        AppGroupConfig.appendTouchTrace(lines)
    }

    private func scheduleFlush() {
        if buffer.count >= 400 {
            flushNow()
            return
        }
        flushWork?.cancel()
        let work = DispatchWorkItem { [weak self] in
            Task { @MainActor [weak self] in self?.flushNow() }
        }
        flushWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.75, execute: work)
    }

    // MARK: - Main-Thread Stall Detector

    private func startStallDetector() {
        guard stallLink == nil else { return }
        let link = CADisplayLink(target: StallLinkTarget(owner: self), selector: #selector(StallLinkTarget.tick(_:)))
        link.preferredFrameRateRange = CAFrameRateRange(minimum: 60, maximum: 120, preferred: 120)
        link.add(to: .main, forMode: .common)
        stallLink = link
        lastFrameTimestamp = 0
    }

    private func stopStallDetector() {
        stallLink?.invalidate()
        stallLink = nil
    }

    fileprivate func displayLinkTick(_ link: CADisplayLink) {
        defer { lastFrameTimestamp = link.timestamp }
        guard lastFrameTimestamp > 0 else { return }
        let gap = link.timestamp - lastFrameTimestamp
        if gap > 0.030 {
            record("STALL gap=\(Self.ms(gap))")
        }
    }

    // MARK: - Formatting Helpers

    static func ms(_ seconds: Double) -> String {
        String(format: "%.1fms", seconds * 1000)
    }

    static func fmt(_ p: CGPoint) -> String {
        String(format: "(%.0f,%.0f)", p.x, p.y)
    }

    static func phaseName(_ phase: UITouch.Phase) -> String {
        switch phase {
        case .began: return "began"
        case .moved: return "moved"
        case .stationary: return "stationary"
        case .ended: return "ended"
        case .cancelled: return "cancelled"
        case .regionEntered: return "regionEntered"
        case .regionMoved: return "regionMoved"
        case .regionExited: return "regionExited"
        @unknown default: return "unknown"
        }
    }

    static func describe(_ kind: NativeKeyKind) -> String {
        switch kind {
        case .character(let raw, _): return "'\(raw)'"
        case .shift: return "shift"
        case .delete: return "delete"
        case .pageToggle: return "123"
        case .symbolToggle: return "#+="
        case .globe: return "globe"
        case .mic: return "mic"
        case .emoji: return "emoji"
        case .space: return "space"
        case .returnKey: return "return"
        }
    }

    static func stateName(_ state: UIGestureRecognizer.State) -> String {
        switch state {
        case .possible: return "possible"
        case .began: return "began"
        case .changed: return "changed"
        case .ended: return "ended"
        case .cancelled: return "cancelled"
        case .failed: return "failed"
        @unknown default: return "unknown"
        }
    }

    static func summary(of gr: UIGestureRecognizer) -> String {
        "\(type(of: gr))[st=\(stateName(gr.state)) en=\(gr.isEnabled ? 1 : 0) cancels=\(gr.cancelsTouchesInView ? 1 : 0) delayB=\(gr.delaysTouchesBegan ? 1 : 0) delayE=\(gr.delaysTouchesEnded ? 1 : 0)]"
    }

    /// Every gesture recognizer on `view` and all of its ancestors up to (and including) the window.
    static func ancestorRecognizers(from view: UIView) -> [(owner: String, recognizer: UIGestureRecognizer)] {
        var out: [(String, UIGestureRecognizer)] = []
        var current: UIView? = view
        while let v = current {
            for gr in v.gestureRecognizers ?? [] where !(gr is TouchArrivalObserver) {
                out.append(("\(type(of: v))", gr))
            }
            current = v.superview
        }
        return out
    }

    func recordRecognizerInventory(from view: UIView, reason: String) {
        guard isEnabled else { return }
        let all = Self.ancestorRecognizers(from: view)
        record("GR \(reason) count=\(all.count) window=\(view.window.map { "\(type(of: $0))" } ?? "nil")")
        for (owner, gr) in all {
            record("GR   on=\(owner) \(Self.summary(of: gr))")
        }
    }

    /// Recognizers on the chain that are NOT idle — the ones that can cancel or delay our touches.
    func activeRecognizerSummary(from view: UIView) -> String {
        let active = Self.ancestorRecognizers(from: view).filter {
            $0.recognizer.state != .possible && $0.recognizer.state != .failed
        }
        if active.isEmpty { return "none" }
        return active.map { "\($0.owner):\(Self.summary(of: $0.recognizer))" }.joined(separator: " | ")
    }
}

private final class StallLinkTarget: NSObject {
    weak var owner: TouchTelemetry?
    init(owner: TouchTelemetry) { self.owner = owner }
    @MainActor @objc func tick(_ link: CADisplayLink) {
        owner?.displayLinkTick(link)
    }
}

/// Passive window-level recognizer that never recognizes, never cancels, never delays.
/// Recognizers see touches *before* hit-test delivery to the view and are NOT subject to other
/// recognizers' `delaysTouchesBegan`, so this is ground truth for "did the hardware touch exist?".
final class TouchArrivalObserver: UIGestureRecognizer, UIGestureRecognizerDelegate {
    weak var gridView: UIView?

    init(gridView: UIView) {
        self.gridView = gridView
        super.init(target: nil, action: nil)
        cancelsTouchesInView = false
        delaysTouchesBegan = false
        delaysTouchesEnded = false
        requiresExclusiveTouchType = false
        delegate = self
    }

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent) {
        let telemetry = TouchTelemetry.shared
        guard telemetry.isEnabled else { return }
        let now = CACurrentMediaTime()
        let all = event.allTouches?.count ?? touches.count
        for touch in touches.sorted(by: { $0.timestamp < $1.timestamp }) {
            let n = telemetry.beginNumber(for: touch)
            let target = touch.view.map { "\(type(of: $0))" } ?? "nil"
            let p = gridView.map { touch.location(in: $0) } ?? touch.location(in: nil)
            telemetry.record("W+ #\(n) ts=\(telemetry.relativeTime(touch.timestamp)) lat=\(TouchTelemetry.ms(now - touch.timestamp)) p=\(TouchTelemetry.fmt(p)) r=\(String(format: "%.1f", touch.majorRadius)) view=\(target) all=\(all)")
        }
    }

    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent) {
        let telemetry = TouchTelemetry.shared
        guard telemetry.isEnabled else { return }
        let now = CACurrentMediaTime()
        for touch in touches {
            let p = gridView.map { touch.location(in: $0) } ?? touch.location(in: nil)
            telemetry.record("W- #\(telemetry.number(for: touch)) lat=\(TouchTelemetry.ms(now - touch.timestamp)) p=\(TouchTelemetry.fmt(p))")
        }
    }

    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent) {
        let telemetry = TouchTelemetry.shared
        guard telemetry.isEnabled else { return }
        for touch in touches {
            telemetry.record("Wx #\(telemetry.number(for: touch))")
        }
    }

    override func canPrevent(_ preventedGestureRecognizer: UIGestureRecognizer) -> Bool { false }
    override func canBePrevented(by preventingGestureRecognizer: UIGestureRecognizer) -> Bool { false }

    func gestureRecognizer(
        _ gestureRecognizer: UIGestureRecognizer,
        shouldRecognizeSimultaneouslyWith otherGestureRecognizer: UIGestureRecognizer
    ) -> Bool { true }
}
