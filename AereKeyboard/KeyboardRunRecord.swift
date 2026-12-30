import Foundation

/// What this keyboard process was doing, kept in a small file, so that the next one can say how it ended. iOS ends a keyboard
/// that goes over its memory limit without a word, and shows Apple's in its place: nothing in the process gets to log it.
///
/// - The file says "shown" while a keyboard is up. A normal hide clears that. A new process that finds it still set knows the
///   last one ended while shown (or was frozen with its app in the background and ended there: iOS seldom tells the keyboard about
///   either, so the two can't be told apart; the log says both).
/// - It also names what was loading. A process that ends in the middle of loading the speech model would do it again at the
///   next appearance, 0.35 s in, and again: after two in a row `speechModelMayLoad` waits a while first.
/// - Ordinary ends don't count as such: the keyboard was hidden (`isShown`), its process was frozen with its app (`wasFrozen`),
///   the phone restarted (`bootedAt`), or a new version was installed (`build`).
///
/// Numbers only, in the keyboard's own container: no typed text, nothing sent anywhere.
final class KeyboardRunRecord: @unchecked Sendable {
    static var shared = KeyboardRunRecord(directory: defaultDirectory, watchesFreezing: true)
    static let speechModel = "speech model"

    struct Run: Codable, Equatable {
        var id = ""
        var startedAt = Date.distantPast
        var seenAt = Date.distantPast
        var isShown = false
        var footprint = 0
        var peak = 0
        var available = 0
        var loading: [String] = []
        var isLowPower = false
        /// During a load iOS said that it would freeze the process, as it does some time after its app went to the background. It
        /// ends frozen processes whenever it wants their memory.
        var wasFrozen = false
        /// When the phone started, to know a restart.
        var bootedAt = Date.distantPast
        /// The version that ran: a new one gets a new try.
        var build = ""
        /// How many processes in a row ended in the middle of loading the speech model, and when the last one was found.
        var endedSpeechLoads = 0
        var endedSpeechLoadAt: Date?

        var endedWhileLoadingSpeech: Bool { isShown && !wasFrozen && loading.contains(KeyboardRunRecord.speechModel) }

        /// For the log.
        func ending(now: Date) -> String {
            let memory = ProcessMemory(footprint: footprint, peak: peak, available: available)
            return String(format: "The last keyboard ended while it was shown, or with its app in the background: up %.0f s, last seen %.0f s ago, "
                            + "footprint %.1f MB, peak %.1f MB, %@%@%@",
                          seenAt.timeIntervalSince(startedAt), now.timeIntervalSince(seenAt), ProcessMemory.mb(memory.footprint),
                          ProcessMemory.mb(memory.peak), available > 0 ? String(format: "%.1f MB free", ProcessMemory.mb(available)) : "no limit",
                          loading.isEmpty ? "" : ", loading the \(loading.joined(separator: " and the "))", isLowPower ? ", Low Power Mode" : "")
        }
    }

    /// Asked for on `queue`: finding it touches the disk.
    private let directory: () -> URL?
    private let build: String
    private let bootedAt: Date
    /// Asks iOS not to freeze the process during a load, and to say so when it will (`holdOffFreezing`).
    private let watchesFreezing: Bool
    private let lock = NSLock()
    private let queue = DispatchQueue(label: "com.sanskarthapa.aere.run-record", qos: .userInitiated)
    // Under `lock`:
    private var run = Run()
    private var hasBegun = false
    private var isReading = false
    private var waiting: [@MainActor () -> Void] = []
    private var shown: Set<ObjectIdentifier> = []
    private var freezeWatch: DispatchSemaphore?
    /// Swappable for tests (a full disk).
    var writeFile: (Data, URL) throws -> Void = { try $0.write(to: $1, options: .atomic) }
    private var isHeldOff = false

    init(directory: @escaping @autoclosure () -> URL?, build: String = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "",
         bootedAt: Date = KeyboardRunRecord.bootTime(), watchesFreezing: Bool = false) {
        self.directory = directory
        self.build = build
        self.bootedAt = bootedAt
        self.watchesFreezing = watchesFreezing
    }

    /// The same for every process until the phone restarts, but for small corrections of its clock.
    static func bootTime() -> Date {
        Date(timeIntervalSinceNow: -Double(clock_gettime_nsec_np(CLOCK_MONOTONIC_RAW)) / 1_000_000_000)
    }

    /// Not Caches: iOS empties those when storage is low, which is one of the times this is for.
    private static var defaultDirectory: URL? {
        try? FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: true)
            .appendingPathComponent("KeyboardRuns", isDirectory: true)
    }

    // MARK: The keyboard's side

    /// The first keyboard of this process: reads what the last process left and starts this one's record. Returns the last run
    /// when it ended while shown; nil otherwise (also after a restart or an update), and on every later call.
    ///
    /// It reads files: the keyboard calls `beginOffMain`.
    @discardableResult
    func begin(now: Date = Date()) -> Run? {
        let isFirst = lock.withLock { () -> Bool in
            defer { isReading = true }
            return !isReading && !hasBegun
        }
        guard isFirst else { return nil }
        let last = takeEarlierRuns() // without the lock: `appeared` doesn't wait for the disk
        lock.lock()
        defer { lock.unlock() }
        hasBegun = true
        defer {
            save() // the keyboard may have appeared meanwhile
            let waiting = self.waiting
            self.waiting = []
            if !waiting.isEmpty { DispatchQueue.main.async { MainActor.assumeIsolated { waiting.forEach { $0() } } } }
        }
        run = Run(id: "\(Int(now.timeIntervalSince1970 * 1000))-\(ProcessInfo.processInfo.processIdentifier)", startedAt: now, seenAt: now,
                  bootedAt: bootedAt, build: build)
        guard let last, last.build == build else { return nil }
        run.endedSpeechLoads = last.endedSpeechLoads
        run.endedSpeechLoadAt = last.endedSpeechLoadAt
        // Setting the clock by hand looks like a restart too: then one end goes uncounted.
        guard abs(last.bootedAt.timeIntervalSince(bootedAt)) < 30 else { return nil }
        if last.endedWhileLoadingSpeech {
            run.endedSpeechLoads += 1
            run.endedSpeechLoadAt = now
        }
        return last.isShown ? last : nil
    }

    /// `begin` without a wait for the first frame. `report` gets a last run that ended while shown.
    func beginOffMain(report: @escaping @Sendable (Run) -> Void) {
        queue.async { [self] in
            if let last = begin() { report(last) }
        }
    }

    /// True when the last run is known. Otherwise false, and `then` is called on the main thread once it is.
    func whenRead(_ then: @escaping @MainActor () -> Void) -> Bool {
        lock.withLock {
            if !hasBegun { waiting.append(then) }
            return hasBegun
        }
    }

    /// `keyboard`: two apps in Split View share one process, each with a keyboard of its own.
    func appeared(_ keyboard: AnyObject) {
        update {
            $0.shown.insert(ObjectIdentifier(keyboard))
            $0.run.wasFrozen = false
        }
    }

    func disappeared(_ keyboard: AnyObject) { disappeared(ObjectIdentifier(keyboard)) }

    var isAnyShown: Bool { lock.withLock { !shown.isEmpty } }

    /// True when it was shown until now, and no other is.
    @discardableResult
    func disappeared(_ keyboard: ObjectIdentifier) -> Bool {
        var wasLast = false
        update { wasLast = $0.shown.remove(keyboard) != nil && $0.shown.isEmpty }
        return wasLast
    }

    /// Now and then while typing (a finished word), so that the last reading isn't an old one. Writes every 5 s at most.
    func noteUse(now: Date = Date()) {
        lock.lock()
        let isDue = hasBegun && now.timeIntervalSince(run.seenAt) >= 5
        lock.unlock()
        if isDue { update { $0.run.wasFrozen = false } }
    }

    /// Off the main thread, right before a load: the file is written when this returns, whatever the load does to the process.
    func willLoad(_ what: String) {
        dispatchPrecondition(condition: .notOnQueue(.main))
        update { $0.run.loading.append(what) }
        waitForTheFile()
        if watchesFreezing { holdOffFreezing() }
    }

    func didLoad(_ what: String, succeeded: Bool) {
        update {
            $0.run.loading.removeAll { $0 == what }
            $0.freezeWatch?.signal()
            $0.freezeWatch = nil
            if what == Self.speechModel, succeeded {
                $0.run.endedSpeechLoads = 0
                $0.run.endedSpeechLoadAt = nil
            }
        }
    }

    /// iOS will freeze this process with its app, and may end it there: that isn't the load's doing. Written when this returns.
    func willFreeze() {
        update { $0.run.wasFrozen = true }
        waitForTheFile()
    }

    /// Not for long: a disk in trouble must not keep the model away.
    private func waitForTheFile() {
        let isWritten = DispatchSemaphore(value: 0)
        queue.async { isWritten.signal() }
        _ = isWritten.wait(timeout: .now() + 0.5)
    }

    /// Until `didLoad`. The block runs on a thread of its own and holds the process awake while it waits; when the time is up, iOS
    /// calls it again with `true` and freezes the process soon after.
    private func holdOffFreezing() {
        let watch = DispatchSemaphore(value: 0)
        let hasBegun = lock.withLock { () -> Bool in
            guard self.hasBegun else { return false } // else `didLoad` would never let go of it
            freezeWatch?.signal()
            freezeWatch = watch
            isHeldOff = false
            return true
        }
        guard hasBegun else { return }
        ProcessInfo.processInfo.performExpiringActivity(withReason: "Loading the speech model") { [weak self] isExpired in
            guard isExpired else {
                self?.lock.withLock { self?.isHeldOff = true }
                return watch.wait()
            }
            // `true` without a `false` before it: iOS gave no time at all, which says nothing about freezing.
            guard let self, self.lock.withLock({ self.isHeldOff }) else { return }
            self.willFreeze()
            watch.signal()
        }
    }

    /// False for a while after the keyboard ended in the middle of loading the speech model: dictation keeps Apple's text.
    func speechModelMayLoad(now: Date = Date()) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        guard let ended = run.endedSpeechLoadAt else { return true }
        let since = now.timeIntervalSince(ended)
        return since < 0 || since >= Self.wait(afterEndedLoads: run.endedSpeechLoads)
    }

    /// One may be a coincidence: the first load takes 15 s, and someone closes the app, or something else crashes, meanwhile.
    static func wait(afterEndedLoads count: Int) -> TimeInterval {
        switch count {
        case ..<2: return 0
        case 2: return 10 * 60
        case 3: return 60 * 60
        default: return 6 * 60 * 60
        }
    }

    /// Tests: iOS said that it would freeze the process, and no key came since.
    var wasFrozen: Bool { lock.withLock { run.wasFrozen } }
    /// Tests: the file is written.
    func waitUntilWritten() { queue.sync {} }

    // MARK: The file

    private func update(_ change: (KeyboardRunRecord) -> Void) {
        lock.lock()
        defer { lock.unlock() }
        change(self)
        save()
    }

    /// `lock` held. Nothing is written before the last run was read.
    private func save() {
        guard hasBegun else { return }
        let memory = ProcessMemory.now()
        run.isShown = !shown.isEmpty
        run.seenAt = Date()
        run.footprint = memory.footprint
        run.peak = memory.peak
        run.available = memory.available
        run.isLowPower = ProcessInfo.processInfo.isLowPowerModeEnabled
        let snapshot = run
        // Queued under the lock, so that the file ends up with the newest.
        queue.async { [directory, writeFile] in Self.write(snapshot, in: directory(), with: writeFile) }
    }

    private static func write(_ run: Run, in directory: URL?, with writeFile: (Data, URL) throws -> Void) {
        guard let directory, let data = try? JSONEncoder().encode(run) else { return }
        let file = directory.appendingPathComponent(run.id + ".json")
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            try writeFile(data, file)
        } catch {
            // A full disk: no record, rather than an old one that still says "loading".
            try? FileManager.default.removeItem(at: file)
        }
    }

    /// The newest record an earlier process left. All of them are removed: each is told once. (One file per process, because the last
    /// one may still be there, frozen, and write that it was hidden after this one began.)
    private func takeEarlierRuns() -> Run? {
        guard let directory = directory(), let files = try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil) else { return nil }
        let runs = files.compactMap { file -> Run? in
            defer { try? FileManager.default.removeItem(at: file) }
            return (try? Data(contentsOf: file)).flatMap { try? JSONDecoder().decode(Run.self, from: $0) }
        }
        return runs.max { $0.startedAt < $1.startedAt }
    }
}
