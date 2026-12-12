import QuartzCore
import UIKit

/// Host-side half of the touch telemetry (observe-only; on iOS 27 the host sees no keyboard touches at all,
/// which is itself the finding: keyboard touches go straight from the system to the extension). Runs in the containing app while its own Live Test Field
/// hosts the keyboard, so a trace shows every touch the HOST process sees (and which window / view got it)
/// next to what the keyboard extension received. Both sides log system-uptime clocks, so they merge.
///
/// Host line format: `<uptime> HOST <TAG> ...`
///   `H+` / `H-` / `Hx`  touch began / ended / cancelled as seen by a passive recognizer on a host window
///   `HW`                window inventory (class, level, frame, recognizer count)
///   `HG`                gesture recognizer inventory on keyboard-hosting windows
@MainActor
final class HostTouchTelemetry {
    static let shared = HostTouchTelemetry()

    private var buffer: [String] = []
    private var flushWork: DispatchWorkItem?
    private var observers: [ObjectIdentifier: HostArrivalObserver] = [:]
    private var lastWindowSignature: String = ""
    private var pollTimer: Timer?
    private var started = false
    private var nextTouchNumber = 1
    private var touchNumbers: [ObjectIdentifier: Int] = [:]

    private init() {}

    var isEnabled: Bool { AppGroupConfig.touchTelemetryEnabled }

    func start() {
        guard !started else { return }
        started = true
        let center = NotificationCenter.default
        for name in [
            UIResponder.keyboardWillShowNotification,
            UIResponder.keyboardDidShowNotification,
            UIWindow.didBecomeVisibleNotification,
            UIWindow.didBecomeKeyNotification,
        ] {
            center.addObserver(forName: name, object: nil, queue: .main) { _ in
                Task { @MainActor in HostTouchTelemetry.shared.refresh(reason: name.rawValue) }
            }
        }
        // Keyboard-hosting windows can be created lazily; a cheap 1s poll catches them.
        pollTimer = Timer.scheduledTimer(withTimeInterval: 1.0, repeats: true) { _ in
            Task { @MainActor in HostTouchTelemetry.shared.refresh(reason: "poll") }
        }
        refresh(reason: "start")
    }

    // MARK: - Window / Recognizer Management

    func refresh(reason: String) {
        let windows = allWindows()

        guard isEnabled else {
            for observer in observers.values {
                observer.view?.removeGestureRecognizer(observer)
            }
            observers.removeAll()
            lastWindowSignature = ""
            return
        }

        for window in windows where observers[ObjectIdentifier(window)] == nil {
            let observer = HostArrivalObserver()
            window.addGestureRecognizer(observer)
            observers[ObjectIdentifier(window)] = observer
        }

        let keyboardWindows = windows.filter(Self.isKeyboardHostingWindow)
        let signature = windows.map { w in
            "\(type(of: w)):\(ObjectIdentifier(w).hashValue):\(Self.allRecognizers(in: w).count)"
        }.joined(separator: ",")
        guard signature != lastWindowSignature else { return }
        lastWindowSignature = signature

        record("HW refresh(\(reason)) windows=\(windows.count)")
        for window in windows {
            let f = window.frame
            record(String(format: "HW   %@ level=%.0f frame=(%.0f,%.0f,%.0fx%.0f) key=%d hidden=%d recognizers=%d keyboardHost=%d",
                          "\(type(of: window))", window.windowLevel.rawValue, f.minX, f.minY, f.width, f.height,
                          window.isKeyWindow ? 1 : 0, window.isHidden ? 1 : 0,
                          Self.allRecognizers(in: window).count, Self.isKeyboardHostingWindow(window) ? 1 : 0))
        }
        for window in keyboardWindows {
            for (owner, gr) in Self.allRecognizers(in: window) where !(gr is HostArrivalObserver) {
                record("HG   win=\(type(of: window)) on=\(owner) \(type(of: gr)) st=\(gr.state.rawValue) en=\(gr.isEnabled ? 1 : 0) cancels=\(gr.cancelsTouchesInView ? 1 : 0) delayB=\(gr.delaysTouchesBegan ? 1 : 0) delayE=\(gr.delaysTouchesEnded ? 1 : 0)")
            }
        }
    }

    private func allWindows() -> [UIWindow] {
        UIApplication.shared.connectedScenes
            .compactMap { $0 as? UIWindowScene }
            .flatMap { $0.windows }
    }

    /// Everything that is not the app's own SwiftUI content window (remote keyboard / text effects / input hosts).
    static func isKeyboardHostingWindow(_ window: UIWindow) -> Bool {
        let name = "\(type(of: window))"
        return ["Keyboard", "TextEffects", "Remote", "Input", "Hosted"].contains { name.contains($0) }
    }

    static func allRecognizers(in window: UIWindow) -> [(owner: String, recognizer: UIGestureRecognizer)] {
        var out: [(String, UIGestureRecognizer)] = []
        var stack: [UIView] = [window]
        var visited = 0
        while let v = stack.popLast(), visited < 3000 {
            visited += 1
            for gr in v.gestureRecognizers ?? [] {
                out.append(("\(type(of: v))", gr))
            }
            stack.append(contentsOf: v.subviews)
        }
        return out
    }

    // MARK: - Recording

    func number(for touch: UITouch, isBegin: Bool) -> Int {
        let id = ObjectIdentifier(touch)
        if !isBegin, let n = touchNumbers[id] { return n }
        let n = nextTouchNumber
        nextTouchNumber &+= 1
        touchNumbers[id] = n
        if touchNumbers.count > 128 {
            touchNumbers.removeAll(keepingCapacity: true)
            touchNumbers[id] = n
        }
        return n
    }

    func record(_ message: String) {
        guard isEnabled else { return }
        buffer.append(String(format: "%.3f HOST ", CACurrentMediaTime()) + message)
        if buffer.count >= 400 {
            flushNow()
            return
        }
        flushWork?.cancel()
        let work = DispatchWorkItem {
            Task { @MainActor in HostTouchTelemetry.shared.flushNow() }
        }
        flushWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.75, execute: work)
    }

    func flushNow() {
        flushWork?.cancel()
        flushWork = nil
        guard !buffer.isEmpty else { return }
        AppGroupConfig.appendHostTouchTrace(buffer)
        buffer.removeAll(keepingCapacity: true)
    }

    // MARK: - Merged Trace

    /// Keyboard + host traces interleaved on one uptime clock, times shown relative to the first line.
    /// `K` = keyboard extension process, `H` = containing app (host) process.
    static func mergedTrace() -> String {
        HostTouchTelemetry.shared.flushNow()
        var entries: [(time: Double, order: Int, text: String)] = []
        var order = 0

        var sessionOrigin: Double?
        for line in AppGroupConfig.touchTrace {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            guard let space = trimmed.firstIndex(of: " "), let rel = Double(trimmed[..<space]) else { continue }
            let rest = String(trimmed[trimmed.index(after: space)...])
            if rest.hasPrefix("SESSION"), let range = rest.range(of: "up0=") {
                let value = rest[range.upperBound...].prefix { $0 == "." || $0.isNumber }
                sessionOrigin = Double(value).map { $0 - rel }
            }
            // Sessions recorded before `up0` existed cannot be aligned; keep their relative order at the top.
            let absolute = sessionOrigin.map { $0 + rel } ?? rel
            entries.append((absolute, order, "K " + rest))
            order += 1
        }
        for line in AppGroupConfig.hostTouchTrace {
            guard let space = line.firstIndex(of: " "), let t = Double(line[..<space]) else { continue }
            var rest = String(line[line.index(after: space)...])
            if rest.hasPrefix("HOST ") { rest.removeFirst(5) }
            entries.append((t, order, "H " + rest))
            order += 1
        }
        entries.sort { $0.time == $1.time ? $0.order < $1.order : $0.time < $1.time }
        guard let first = entries.first?.time else { return "" }
        return entries.map { String(format: "%9.3f ", $0.time - first) + $0.text }.joined(separator: "\n")
    }

    static var lineCount: Int {
        AppGroupConfig.touchTrace.count + AppGroupConfig.hostTouchTrace.count
    }
}

/// Passive host-window recognizer: never recognizes, never cancels, never delays.
final class HostArrivalObserver: UIGestureRecognizer, UIGestureRecognizerDelegate {
    init() {
        super.init(target: nil, action: nil)
        cancelsTouchesInView = false
        delaysTouchesBegan = false
        delaysTouchesEnded = false
        requiresExclusiveTouchType = false
        delegate = self
    }

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent) {
        let telemetry = HostTouchTelemetry.shared
        guard telemetry.isEnabled else { return }
        let now = CACurrentMediaTime()
        for touch in touches.sorted(by: { $0.timestamp < $1.timestamp }) {
            let n = telemetry.number(for: touch, isBegin: true)
            telemetry.record("H+ #\(n) ts=\(String(format: "%.3f", touch.timestamp)) lat=\(Self.ms(now - touch.timestamp)) p=\(Self.screenPoint(touch)) view=\(touch.view.map { "\(type(of: $0))" } ?? "nil") win=\(touch.window.map { "\(type(of: $0))" } ?? "nil") all=\(event.allTouches?.count ?? -1)")
        }
    }

    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent) {
        let telemetry = HostTouchTelemetry.shared
        guard telemetry.isEnabled else { return }
        let now = CACurrentMediaTime()
        for touch in touches {
            telemetry.record("H- #\(telemetry.number(for: touch, isBegin: false)) lat=\(Self.ms(now - touch.timestamp)) p=\(Self.screenPoint(touch))")
        }
    }

    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent) {
        let telemetry = HostTouchTelemetry.shared
        guard telemetry.isEnabled else { return }
        for touch in touches {
            telemetry.record("Hx #\(telemetry.number(for: touch, isBegin: false)) p=\(Self.screenPoint(touch))")
        }
    }

    override func canPrevent(_ preventedGestureRecognizer: UIGestureRecognizer) -> Bool { false }
    override func canBePrevented(by preventingGestureRecognizer: UIGestureRecognizer) -> Bool { false }

    func gestureRecognizer(
        _ gestureRecognizer: UIGestureRecognizer,
        shouldRecognizeSimultaneouslyWith otherGestureRecognizer: UIGestureRecognizer
    ) -> Bool { true }

    private static func ms(_ seconds: Double) -> String {
        String(format: "%.1fms", seconds * 1000)
    }

    private static func screenPoint(_ touch: UITouch) -> String {
        guard let window = touch.window else { return "?" }
        let p = window.convert(touch.location(in: window), to: window.screen.coordinateSpace)
        return String(format: "(%.0f,%.0f)", p.x, p.y)
    }
}
