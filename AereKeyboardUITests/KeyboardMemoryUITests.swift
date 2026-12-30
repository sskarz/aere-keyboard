import Darwin
import XCTest

/// What the real keyboard process uses, step by step, as one table: run it with scripts/keyboard-memory.sh
/// ("Memory limit for a change" in docs/performance.md). Fails over the whole keyboard's limits (`KeyboardMemoryBudget`), or when the
/// keyboard's process ends on the way.
///
/// The numbers come from outside the keyboard: a simulator's processes are the Mac's, so this one can ask the kernel for the
/// keyboard's footprint. XCUITest reads the keyboard's accessibility tree, which makes the keyboard keep one: a person's keyboard
/// uses a little less.
final class KeyboardMemoryUITests: XCTestCase {
    private struct Row {
        var step: String
        var rest: Int
        var peak: Int
    }
    private var rows: [Row] = []
    private var watch: KeyboardProcessWatch!

    override func setUpWithError() throws {
        guard ProcessInfo.processInfo.environment["KEYBOARD_MEMORY"] != nil else {
            throw XCTSkip("set TEST_RUNNER_KEYBOARD_MEMORY=1 (scripts/keyboard-memory.sh)")
        }
        continueAfterFailure = true
        DuoPosture.applyRequested()
        watch = try KeyboardProcessWatch()
    }

    override func tearDown() { watch?.stop() }

    func testKeyboardMemoryTable() throws {
        let app = XCUIApplication()
        app.terminate()
        watch.endRunningKeyboard() // a new process: an old one keeps what it used before
        let languages = ProcessInfo.processInfo.environment["KEYBOARD_MEMORY_LANGUAGES"] ?? "en"
        app.launchArguments = ["--focus-test-field", "--skip-onboarding", "--no-model-download", "--prefill-text", "",
                               "--typing-languages", languages,
                               "--synthetic-transcript", "pick up the dry cleaning on the way home and call sam about dinner"]
        watch.start()
        app.launch()
        let keyboard = LiveKeyboard(app: app, test: self)
        XCTAssertTrue(keyboard.field.waitForExistence(timeout: 12), "the Try It field")
        keyboard.requireAere()
        XCTAssertTrue(watch.isFollowing, "no AereKeyboard process on this simulator")

        // The warm-up starts 0.35 s after the keyboard appears: the capture page, the emoji list and the models.
        step("appeared, warmed up") { Thread.sleep(forTimeInterval: 4) }

        try RecordedTouch.aim(at: app)
        let frames = try XCTUnwrap(keyboard.frames())
        step("typed 60 words") {
            for _ in 0..<5 { type("i was goign to the store but it was closed so we went home ", frames) }
        }
        step("swiped 30 words") {
            for _ in 0..<5 { for word in ["hello", "there", "something", "important", "people", "great"] { swipe(word, frames) } }
        }
        step("emoji, scrolled through") {
            keyboard.tapKey("emoji", wait: 0.9)
            let grid = keyboard.element("emoji.grid").frame
            for i in 0..<24 {
                let (from, to): (CGFloat, CGFloat) = i < 16 ? (0.9, 0.1) : (0.1, 0.9)
                keyboard.coordinate(CGPoint(x: grid.minX + grid.width * from, y: grid.midY))
                    .press(forDuration: 0.05, thenDragTo: keyboard.coordinate(CGPoint(x: grid.minX + grid.width * to, y: grid.midY)),
                           withVelocity: 2500, thenHoldForDuration: 0)
            }
        }
        step("back on the letters") {
            let abc = keyboard.element("emoji.abc").frame
            keyboard.tap(CGPoint(x: abc.midX, y: abc.midY), wait: 0.7)
        }
        // A new ••• panel goes here.
        for panel in ["clipboard", "writingTools", "keys.editing", "scanText"] {
            guard let more = tap("keyboard.more", keyboard), let entry = tap("keyboard.more.\(panel)", keyboard, wait: 1.5) else {
                XCTFail("••• › \(panel) must open")
                continue
            }
            step("••• \(panel)") { Thread.sleep(forTimeInterval: 1) }
            switch panel {
            case "keys.editing": // ••• › Edit again; by position, because `KeyboardFrames` needs the q key
                keyboard.tap(CGPoint(x: more.midX, y: more.midY), wait: 0.8)
                keyboard.tap(CGPoint(x: entry.midX, y: entry.midY), wait: 0.8)
            case "scanText":
                app.buttons["Cancel"].firstMatch.tap()
                tap("keyboard.panel.close", keyboard, timeout: 2)
            default:
                tap("keyboard.panel.close", keyboard)
            }
            XCTAssertTrue(keyboard.waitForKeys(), "the keys come back after ••• \(panel)")
        }
        step("dictation bar") {
            guard tap("keyboard.dictation", keyboard, wait: 5) != nil else { return XCTFail("the mic needs Full Access (scripts/prepare-sim.sh)") }
            if let bar = KeyboardFrames.read(app), let style = bar.elements["keyboard.dictation.styleChip"] {
                keyboard.tap(CGPoint(x: bar.view.minX + 24, y: style.midY), wait: 1) // ✕
            }
        }
        step("after 25 times away and back") {
            var returns = 0
            for _ in 0..<25 {
                keyboard.dismiss() // Apple's keyboard too, so that a return is a real one
                keyboard.reshow() // fails when Aere isn't the one that comes
                guard keyboard.key("q").exists else { continue }
                returns += 1
                keyboard.type("abc", wait: 0.05)
            }
            print("KBMEM-RETURNS \(returns) of 25")
        }
        step("after a memory warning") {
            // `KeyboardViewController.debugMemoryWarningNotification`
            CFNotificationCenterPostNotification(CFNotificationCenterGetDarwinNotifyCenter(),
                                                 CFNotificationName("com.sanskarthapa.aere.debug.memoryWarning" as CFString), nil, nil, true)
            Thread.sleep(forTimeInterval: 1.5)
        }
        step("typing on after it") { type("this still works ", frames) }

        print("KBMEM-LIMIT rest \(KeyboardMemoryBudget.keyboardAtRest / ProcessMemory.megabyte) peak \(KeyboardMemoryBudget.keyboardPeak / ProcessMemory.megabyte)")
        XCTAssertEqual(watch.ended, 0, "the keyboard's process ended \(watch.ended) time(s) on the way")
        for row in rows {
            XCTAssertLessThanOrEqual(row.rest, KeyboardMemoryBudget.keyboardAtRest, "\(row.step): at rest")
            XCTAssertLessThanOrEqual(row.peak, KeyboardMemoryBudget.keyboardPeak, "\(row.step): at its peak")
        }
    }

    // MARK: Helpers

    /// Runs `body`, waits for the footprint to settle, and adds a line to the table.
    private func step(_ name: String, _ body: () -> Void) {
        watch.beginStep()
        body()
        let rest = watch.settled()
        add(name, rest: rest, peak: max(rest, watch.stepPeak))
    }

    private func add(_ step: String, rest: Int, peak: Int) {
        rows.append(Row(step: step, rest: rest, peak: peak))
        print(String(format: "KBMEM | %@ | %.1f | %.1f |", step, ProcessMemory.mb(rest), ProcessMemory.mb(peak)))
    }

    /// Taps the element once it is there; where it was, or nil.
    @discardableResult
    private func tap(_ identifier: String, _ keyboard: LiveKeyboard, timeout: TimeInterval = 4, wait: TimeInterval = 0.8) -> CGRect? {
        let deadline = Date().addingTimeInterval(timeout)
        repeat {
            if let frame = KeyboardFrames.read(keyboard.app)?.elements[identifier] {
                keyboard.tap(CGPoint(x: frame.midX, y: frame.midY), wait: wait)
                return frame
            }
            Thread.sleep(forTimeInterval: 0.25)
        } while Date() < deadline
        return nil
    }

    private func type(_ text: String, _ frames: KeyboardFrames) {
        let points = text.compactMap { frames.key($0 == " " ? "space" : String($0)) }.map { CGPoint(x: $0.midX, y: $0.midY) }
        XCTAssertNoThrow(try RecordedTouch.tap(points, every: 0.1, slip: 0))
    }

    private func swipe(_ word: String, _ frames: KeyboardFrames) {
        let keys = word.compactMap { frames.key(String($0)) }.map { CGPoint(x: $0.midX, y: $0.midY) }
        var points = [keys[0]], times: [TimeInterval] = [0]
        for (from, to) in zip(keys, keys.dropFirst()) where from != to {
            let start = times[times.count - 1]
            for step in 1...6 {
                let share = CGFloat(step) / 6
                points.append(CGPoint(x: from.x + (to.x - from.x) * share, y: from.y + (to.y - from.y) * share))
                times.append(start + 0.2 * TimeInterval(share))
            }
        }
        XCTAssertNoThrow(try RecordedTouch.play(points: points, times: times))
    }
}

/// Follows this simulator's AereKeyboard process from outside and reads its footprint every 2 ms.
final class KeyboardProcessWatch: @unchecked Sendable {
    // libproc isn't in the iOS SDK, but it is in the simulator's libSystem.
    private typealias ListPids = @convention(c) (UnsafeMutableRawPointer?, Int32) -> Int32
    private typealias PidPath = @convention(c) (Int32, UnsafeMutableRawPointer, UInt32) -> Int32
    private typealias Usage = @convention(c) (Int32, Int32, UnsafeMutableRawPointer) -> Int32
    private let listPids: ListPids
    private let pidPath: PidPath
    private let usage: Usage

    private let queue = DispatchQueue(label: "keyboard-process-watch", qos: .userInteractive)
    private var timer: DispatchSourceTimer?
    // On `queue`:
    private var pid: Int32?
    private var nextLook = Date.distantPast
    private var last = 0
    private var highest = 0
    private var lifetimeAtStepStart = 0
    private var ends = 0

    init() throws {
        func symbol(_ name: String) throws -> UnsafeMutableRawPointer {
            guard let found = dlsym(UnsafeMutableRawPointer(bitPattern: -2), name) else { throw XCTSkip("no \(name) here: simulator only") }
            return found
        }
        listPids = unsafeBitCast(try symbol("proc_listallpids"), to: ListPids.self)
        pidPath = unsafeBitCast(try symbol("proc_pidpath"), to: PidPath.self)
        usage = unsafeBitCast(try symbol("proc_pid_rusage"), to: Usage.self)
    }

    /// Whether it has found the keyboard's process.
    var isFollowing: Bool { queue.sync { pid != nil } }
    /// How often a keyboard process ended while it was being watched.
    var ended: Int { queue.sync { ends } }
    /// The highest footprint since `beginStep`: the kernel's own record where the step set a new one, else the highest reading.
    var stepPeak: Int {
        queue.sync {
            let lifetime = pid.flatMap(read)?.lifetime ?? 0
            return max(highest, lifetime > lifetimeAtStepStart ? lifetime : 0)
        }
    }

    func start() {
        let timer = DispatchSource.makeTimerSource(queue: queue)
        timer.schedule(deadline: .now(), repeating: .milliseconds(2))
        timer.setEventHandler { [weak self] in self?.tick() }
        timer.resume()
        self.timer = timer
    }

    func stop() {
        timer?.cancel()
        timer = nil
    }

    func beginStep() {
        queue.sync {
            highest = 0
            lifetimeAtStepStart = pid.flatMap(read)?.lifetime ?? 0
        }
    }

    /// The footprint once two readings 0.5 s apart are within 0.2 MB (15 s at most).
    func settled() -> Int {
        var before = Int.max
        for _ in 0..<30 {
            Thread.sleep(forTimeInterval: 0.5)
            let now = queue.sync { last }
            if abs(now - before) < ProcessMemory.megabyte / 5 { return now }
            before = now
        }
        return before
    }

    /// Ends this simulator's keyboard process, so that the next keyboard gets a new one.
    func endRunningKeyboard() {
        guard let running = find() else { return }
        kill(running, SIGKILL)
        for _ in 0..<50 where find() != nil { Thread.sleep(forTimeInterval: 0.1) }
    }

    private func tick() {
        if let pid {
            guard let now = read(pid) else {
                self.pid = nil
                ends += 1
                return
            }
            last = now.footprint
            highest = max(highest, last)
        } else if Date() >= nextLook {
            nextLook = Date().addingTimeInterval(0.02)
            pid = find()
        }
    }

    private func read(_ pid: Int32) -> (footprint: Int, lifetime: Int)? {
        var info = rusage_info_v4()
        guard withUnsafeMutablePointer(to: &info, { usage(pid, Int32(RUSAGE_INFO_V4), $0) }) == 0, info.ri_phys_footprint > 0 else { return nil }
        return (Int(info.ri_phys_footprint), Int(info.ri_lifetime_max_phys_footprint))
    }

    /// This simulator's own keyboard: other simulators on the Mac may be running one too.
    private func find() -> Int32? {
        guard let device = ProcessInfo.processInfo.environment["SIMULATOR_UDID"] else { return nil }
        var pids = [Int32](repeating: 0, count: 8192)
        let count = pids.withUnsafeMutableBytes { listPids($0.baseAddress, Int32($0.count)) }
        var path = [CChar](repeating: 0, count: 4096)
        for pid in pids.prefix(max(0, Int(count))) where pid > 0 {
            guard path.withUnsafeMutableBytes({ pidPath(pid, $0.baseAddress!, UInt32($0.count)) }) > 0 else { continue }
            let name = String(cString: path)
            if name.hasSuffix("/AereKeyboard.appex/AereKeyboard"), name.contains("/\(device)/") { return pid }
        }
        return nil
    }
}
