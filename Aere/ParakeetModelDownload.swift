import Foundation
import Network
import Observation
import UIKit

/// Gets Parakeet TDT 0.6B v2's Core ML files (464 MB) into the App Group for the keyboard. Parakeet is the default
/// final-text engine where the iPhone qualifies, so this runs for everyone the plan wants it for (see
/// `ParakeetDownloadPolicy`): from onboarding's speech step, from Home or Settings, or on its own on Wi-Fi for people
/// who never chose an engine and are past onboarding.
///
/// - A background `URLSession` fetches every file from one pinned Hugging Face revision, so the download carries on
///   while Aere is in the background or closed by iOS (`application(_:handleEventsForBackgroundURLSession:)` hands
///   the events back). The 445 MB encoder comes as 16 MiB Range pieces kept as they land, so an interrupted download
///   resumes where it stopped (`ParakeetDownloadLayout`).
/// - Each file's size, and SHA-256 where Hugging Face publishes one, is checked before it moves into the model's
///   folder; the `.aere-complete` marker is written last, and the keyboard loads only a marked folder.
/// - The app doesn't link FluidAudio: only the keyboard runs the model. Core ML compiles it in the keyboard's own
///   process the first time it loads (about 15 s), so the app can't do that part ahead of time; it posts
///   `ParakeetModelStore.readyNotification` so a keyboard that's on screen starts right away.
@MainActor
@Observable
final class ParakeetModelDownload {
    static let shared = ParakeetModelDownload()
    static let sessionIdentifier = "com.sanskarthapa.aere.parakeet-model"
    typealias State = ParakeetDownloadPhase

    /// The person's target model (`ParakeetModelLineup`) is downloaded and checked.
    private(set) var isDownloaded = ParakeetModelStore.isComplete(ParakeetModelLineup.currentTarget())
    /// Cellular, a hotspot or Low Data Mode.
    private(set) var isOnExpensiveNetwork = false
    private(set) var isOnline = true
    private(set) var freeBytes: Int64?
    private(set) var consent = ParakeetDownloadConsent.load()
    /// Whether the queued requests may use cellular.
    private(set) var allowsCellular = false
    private var phase = State.idle

    /// The download as the app shows it: queued requests that the network holds back read as waiting.
    var state: State {
        guard case .downloading = phase else { return phase }
        if !isOnline { return .waitingForConnection }
        if isOnExpensiveNetwork && !allowsCellular { return .waitingForWiFi }
        return phase
    }

    /// The target model's files: v2 for English alone, v3 once another language is enabled. Changes when the
    /// languages do (`startIfWanted`); a migration keeps the old model until the new one is in (`ParakeetMigration`).
    @ObservationIgnored private var layout = ParakeetDownloadLayout.standard(for: ParakeetModelLineup.currentTarget())
    /// Every file operation (landing a piece, joining, hashing, deleting) runs here, in order.
    @ObservationIgnored private let fileQueue = DispatchQueue(label: "com.sanskarthapa.aere.parakeet-files", qos: .utility)
    @ObservationIgnored private var session: URLSession?
    @ObservationIgnored private var running: Set<String> = []
    @ObservationIgnored private var loggedInFlight: Set<String> = []
    @ObservationIgnored private var received: [Int: Int64] = [:]
    @ObservationIgnored private var bytesOnDisk: Int64 = 0
    @ObservationIgnored private var failure: State.Failure?
    @ObservationIgnored private var retries = 0
    @ObservationIgnored private var backgroundCompletion: (() -> Void)?
    @ObservationIgnored private var pathMonitor: NWPathMonitor?
    /// What the network path last said, before any Debug stand-in.
    @ObservationIgnored private var pathExpensive = false
    @ObservationIgnored private var pathOnline = true
    /// Bumped by every stop, so task lists fetched before it are ignored.
    @ObservationIgnored private var generation = 0

    static var sizeText: String { ParakeetStatus.size }

    /// The download plus the keyboard's compiled copy, as it takes space on the iPhone.
    static var onDeviceSizeText: String {
        ByteCountFormatter.string(fromByteCount: ParakeetModelFiles.totalBytes + ParakeetModelFiles.compiledCopyBytes,
                                  countStyle: .file)
    }

    init() {
        let monitor = NWPathMonitor()
        monitor.pathUpdateHandler = { [weak self] path in
            let expensive = path.isExpensive || path.isConstrained
            let online = path.status == .satisfied
            Task { @MainActor in self?.networkChanged(expensive: expensive, online: online) }
        }
        monitor.start(queue: .main)
        pathMonitor = monitor
        // Nothing joins yet in this process: drop what a stopped join left, before the space is measured.
        fileQueue.sync { ParakeetModelVersion.allCases.forEach { ParakeetDownloadLayout.standard(for: $0).discardPartialJoins() } }
        freeBytes = Self.freeBytes()
    }

    nonisolated static func freeBytes() -> Int64? {
        if LaunchOptions.current.simulateLowSpace { return 800_000_000 }
        #if DEBUG
        if let stub = AppGroupConfig.defaults.object(forKey: DebugNetwork.freeBytesKey) as? NSNumber { return stub.int64Value }
        #endif
        // The volume the model is written to (the App Group's), which is where the space runs out.
        var folder = ParakeetModelStore.root.resolvingSymlinksInPath()
        while !FileManager.default.fileExists(atPath: folder.path), folder.pathComponents.count > 1 {
            folder = folder.deletingLastPathComponent()
        }
        return try? folder.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey])
            .volumeAvailableCapacityForImportantUsage
    }

    var plan: KeyboardParakeetPlan { KeyboardParakeetPlan.current() }

    /// Moving between v2 and v3, as the disk and the keyboard say now.
    var migration: ParakeetMigration {
        var failed = false
        if case .failed = phase { failed = true }
        return ParakeetMigration.current(downloadFailed: failed)
    }

    /// The download the app is on: the target model's size (464.4 MB for English alone, 483.1 MB multilingual).
    var sizeText: String { ParakeetStatus.size(of: layout.version) }
    var totalBytes: Int64 { layout.totalBytes }

    /// What Home, Settings and onboarding show.
    func status(keyboard: KeyboardParakeetSettings.KeyboardState?, detail: String) -> ParakeetStatus {
        ParakeetStatus.resolve(plan: plan, download: state, consent: consent, keyboard: keyboard, detail: detail,
                               migration: migration)
    }

    /// Free space the download still needs, and whether the iPhone has it.
    var spaceNeeded: Int64 { ParakeetDownloadPolicy.spaceNeeded(bytesOnDisk: bytesOnDisk) }
    var hasSpace: Bool { freeBytes.map { $0 >= spaceNeeded } ?? true }

    func refresh() {
        let target = ParakeetModelLineup.currentTarget()
        if layout.version != target {
            // The languages changed: the other model is wanted now. Requests for the old target stop (their
            // pieces stay on disk until a migration's cleanup).
            cancelTasks()
            phase = .idle
            layout = ParakeetDownloadLayout.standard(for: target)
            AppGroupConfig.appendLog("MainApp", "Parakeet target is now \(target.rawValue)")
        }
        isDownloaded = ParakeetModelStore.isComplete(target)
        consent = ParakeetDownloadConsent.load()
        freeBytes = Self.freeBytes()
        #if DEBUG
        networkChanged(expensive: pathExpensive, online: pathOnline)
        #endif
    }

    // MARK: - Asking

    /// Starts, resumes or stops the download as the plan and the person's consent say (launch, foreground, Settings).
    func startIfWanted() {
        guard !LaunchOptions.current.isUnitTestHost else { return }
        refresh()
        bytesOnDisk = layout.bytesOnDisk()
        // The keyboard runs the new model: the old one goes (never while it's the one in use).
        if let old = migration.removable {
            fileQueue.async { ParakeetModelStore.remove(old) }
            AppGroupConfig.appendLog("MainApp", "Parakeet \(old.rawValue) removed: the keyboard runs \(layout.version.rawValue)")
        }
        // Parakeet can't run here (the keyboard reported a limit too small, say, after a download began): nothing
        // downloads, and what was fetched goes, so the space comes back.
        if plan.isUnavailableOnThisIPhone {
            if isDownloaded || bytesOnDisk > 0 || phase != .idle { stopAndDelete() }
            return
        }
        if isDownloaded {
            if phase != .idle { phase = .idle }
            return
        }
        let onboardingDone = UserDefaults.standard.bool(forKey: AppModel.onboardingCompletedKey)
            && LaunchOptions.current.allowsAutomaticModelDownload
        let decision = ParakeetDownloadPolicy.decide(
            plan: plan, choice: KeyboardParakeetSettings().choice, consent: consent,
            onboardingDone: onboardingDone, freeBytes: freeBytes, bytesOnDisk: bytesOnDisk, migration: migration)
        switch decision {
        case .start(let allowsCellular):
            run(allowsCellular: allowsCellular)
        case .notWanted, .later:
            cancelTasks()
            phase = .idle
        case .waitingForOnboarding:
            break
        case .lowSpace(let needed, let free):
            cancelTasks()
            phase = .failed(.lowSpace(needed: needed, free: free))
            AppGroupConfig.appendLog("MainApp", "Parakeet download waits for space: needs \(needed / 1_000_000) MB, \(free / 1_000_000) MB free")
        }
    }

    /// "Download" (onboarding, Home, Settings, or picking Parakeet): on Wi-Fi it stays on Wi-Fi; asked on cellular, it
    /// may use cellular.
    func requestDownload() {
        store(isOnExpensiveNetwork ? .anyNetwork : .wifi)
        failure = nil
        retries = 0
        if case .failed = phase { phase = .idle }
        startIfWanted()
    }

    /// "Download Now" while waiting for Wi-Fi.
    func downloadNow() {
        store(.anyNetwork)
        startIfWanted()
    }

    /// "Use Apple for Now": stops, keeps what's downloaded, and doesn't start again until asked.
    func useAppleForNow() {
        store(.later)
        cancelTasks()
        phase = .idle
    }

    /// Apple picked in Settings: stops the download and deletes the model (as Hex does when its switch goes off).
    func stopAndDelete() {
        cancelTasks()
        store(nil)
        phase = .idle
        isDownloaded = false
        bytesOnDisk = 0
        fileQueue.async { ParakeetModelStore.remove() }
        KeyboardParakeetSettings().setKeyboardState(nil)
    }

    /// Kept for the Settings row's "Try Again".
    func retry() { requestDownload() }

    private func store(_ consent: ParakeetDownloadConsent?) {
        ParakeetDownloadConsent.store(consent)
        self.consent = consent
    }

    /// iOS relaunched the app (or woke it) for the background session's events.
    func handleBackgroundEvents(completion: @escaping () -> Void) {
        backgroundCompletion = completion
        _ = ensureSession()
    }

    // MARK: - Running

    private func ensureSession() -> URLSession {
        if let session { return session }
        let configuration = URLSessionConfiguration.background(withIdentifier: Self.sessionIdentifier)
        configuration.sessionSendsLaunchEvents = true
        configuration.isDiscretionary = false
        configuration.httpMaximumConnectionsPerHost = 4
        let delegateQueue = OperationQueue()
        delegateQueue.maxConcurrentOperationCount = 1
        delegateQueue.underlyingQueue = fileQueue
        let delegate = SessionDelegate(layouts: ParakeetModelVersion.allCases.map(ParakeetDownloadLayout.standard(for:)),
                                       owner: self)
        let session = URLSession(configuration: configuration, delegate: delegate, delegateQueue: delegateQueue)
        self.session = session
        return session
    }

    private func run(allowsCellular: Bool) {
        if case .failed = phase {
            phase = .idle
            failure = nil
        }
        self.allowsCellular = allowsCellular
        if !phase.isActive { phase = .downloading(fraction) }
        let session = ensureSession()
        let generation = generation
        let layout = layout
        fileQueue.async { [weak self] in
            ParakeetModelStore.prepareRoot()
            try? FileManager.default.createDirectory(at: layout.directory, withIntermediateDirectories: true)
            try? FileManager.default.createDirectory(at: layout.staging, withIntermediateDirectories: true)
            // Files whose pieces all landed while the app wasn't listening.
            let complete = Self.land(layout: layout, owner: self)
            session.getAllTasks { tasks in
                Task { @MainActor in
                    guard let self, generation == self.generation else { return }
                    if complete { self.finished(); return }
                    self.enqueue(existing: tasks, session: session)
                }
            }
        }
    }

    private func enqueue(existing tasks: [URLSessionTask], session: URLSession) {
        var inFlight = Set<String>()
        for task in tasks where task.state == .running || task.state == .suspended {
            // Queued for the other network rule (the person allowed cellular since): ask again.
            if task.originalRequest?.allowsExpensiveNetworkAccess != allowsCellular {
                task.cancel()
                continue
            }
            if let id = task.taskDescription { inFlight.insert(id) }
        }
        let remaining = layout.remainingPieces(inFlight: inFlight)
        for piece in remaining {
            var request = URLRequest(url: piece.url)
            if let range = piece.range { request.setValue(range, forHTTPHeaderField: "Range") }
            request.allowsExpensiveNetworkAccess = allowsCellular
            request.allowsConstrainedNetworkAccess = allowsCellular
            let task = session.downloadTask(with: request)
            task.taskDescription = piece.id
            task.countOfBytesClientExpectsToReceive = piece.length
            task.resume()
            inFlight.insert(piece.id)
        }
        running = inFlight
        bytesOnDisk = layout.bytesOnDisk()
        show()
        if !remaining.isEmpty || inFlight != loggedInFlight {
            loggedInFlight = inFlight
            AppGroupConfig.appendLog("MainApp", "Parakeet download: \(remaining.count) requests queued, \(inFlight.count - remaining.count) already running, \(bytesOnDisk / 1_000_000) MB kept\(allowsCellular ? "" : ", Wi-Fi only")")
        }
        if inFlight.isEmpty { landAll() }
    }

    private func cancelTasks() {
        generation += 1
        running = []
        received = [:]
        session?.getAllTasks { tasks in tasks.forEach { $0.cancel() } }
    }

    /// Joins and checks whatever is complete, then writes the marker if every file is in place. On the file queue.
    nonisolated fileprivate static func land(layout: ParakeetDownloadLayout, owner: ParakeetModelDownload?) -> Bool {
        do {
            let moved = try layout.assembleReady { _ in
                Task { @MainActor in owner?.phase = .verifying }
            }
            // The shared log keeps 50 lines: only the big files (the encoder and decoder weights) get one.
            let big = layout.files.filter { moved.contains($0.path) && $0.size > 10_000_000 }.map(\.path)
            if !big.isEmpty {
                AppGroupConfig.appendLog("MainApp", "Parakeet file checked (size and SHA-256): \(big.joined(separator: ", "))")
            }
        } catch where ParakeetDownloadError.isOutOfSpace(error) {
            // The pieces stay for when there's room; nothing is downloaded again.
            Task { @MainActor in owner?.outOfSpace(error) }
        } catch {
            AppGroupConfig.appendLog("MainApp", "Parakeet file failed its check, downloading it again: \(error.localizedDescription)")
            Task { @MainActor in owner?.failure = .badFile }
        }
        let complete = layout.markCompleteIfDone()
        let disk = layout.bytesOnDisk()
        Task { @MainActor in
            guard let owner else { return }
            owner.bytesOnDisk = disk
            if case .verifying = owner.phase { owner.phase = .downloading(owner.fraction) }
        }
        return complete
    }

    private func landAll() {
        let layout = layout
        fileQueue.async { [weak self] in
            let complete = Self.land(layout: layout, owner: self)
            Task { @MainActor in
                guard let self else { return }
                if complete { self.finished() } else if self.running.isEmpty { self.stalled() }
            }
        }
    }

    // MARK: - Session events (hopped to the main actor)

    fileprivate func progress(task: Int, bytes: Int64) {
        received[task] = bytes
        show()
    }

    /// A piece landed (or failed to) on the file queue; `complete` when that finished the model.
    fileprivate func pieceEnded(task: Int, id: String?, error: Error?, complete: Bool, disk: Int64?) {
        received.removeValue(forKey: task)
        if let id { running.remove(id) }
        if let disk { bytesOnDisk = disk }
        if complete { finished(); return }
        if let error, ParakeetDownloadError.isOutOfSpace(error) {
            outOfSpace(error)
            return
        }
        if let error {
            let cancelled = (error as? URLError)?.code == .cancelled
            if !cancelled {
                failure = failure ?? (error is ParakeetDownloadError ? .badFile : .network)
                AppGroupConfig.appendLog("MainApp", "Parakeet request \(id ?? "?") stopped: \(error.localizedDescription)")
            }
        }
        if running.isEmpty { checkIdle() } else { show() }
    }

    /// Nothing we queued is left: ask the session (after a background relaunch it holds tasks this process never
    /// queued), then land what's complete, or try again.
    private func checkIdle() {
        guard let session else { return }
        let generation = generation
        session.getAllTasks { tasks in
            let active = tasks.filter { $0.state == .running || $0.state == .suspended }.compactMap(\.taskDescription)
            Task { @MainActor [weak self] in
                guard let self, generation == self.generation else { return }
                if active.isEmpty {
                    self.landAll()
                } else {
                    self.running = Set(active)
                    self.show()
                }
            }
        }
    }

    fileprivate func backgroundEventsFinished() {
        backgroundCompletion?()
        backgroundCompletion = nil
    }

    /// Nothing is running and the model isn't complete: a request failed. Try again a few times while the app is
    /// open; otherwise the next launch or return to the foreground picks up from the pieces kept.
    private func stalled() {
        guard !isDownloaded else { return }
        // Out of space: trying again at once would only fill the disk again. The next launch, return to the
        // foreground or "Download" checks the space first.
        if case .lowSpace? = failure {
            phase = .failed(failure!)
            return
        }
        if retries < 3, UIApplication.shared.applicationState == .active {
            retries += 1
            let generation = generation
            Task { [weak self] in
                try? await Task.sleep(for: .seconds(5))
                guard let self, generation == self.generation else { return }
                self.startIfWanted()
            }
            return
        }
        phase = .failed(failure ?? .network)
    }

    /// The disk filled up while a piece landed or a file was joined: stop every request (they can't be kept either),
    /// keep the pieces already on disk, and say how much space it needs (the marker is never written).
    fileprivate func outOfSpace(_ error: Error) {
        cancelTasks()
        freeBytes = Self.freeBytes()
        bytesOnDisk = layout.bytesOnDisk()
        let lowSpace = State.Failure.lowSpace(needed: spaceNeeded, free: freeBytes ?? 0)
        failure = lowSpace
        if phase != .failed(lowSpace) {
            AppGroupConfig.appendLog("MainApp", "Parakeet download is out of space, \(bytesOnDisk / 1_000_000) MB kept for later (needs \(spaceNeeded / 1_000_000) MB, \((freeBytes ?? 0) / 1_000_000) MB free): \(error.localizedDescription)")
        }
        phase = .failed(lowSpace)
    }

    private func finished() {
        guard !isDownloaded || phase != .idle else { return }
        running = []
        received = [:]
        failure = nil
        isDownloaded = true
        phase = .idle
        bytesOnDisk = layout.totalBytes
        AppGroupConfig.appendLog("MainApp", "Parakeet \(layout.version.rawValue) downloaded and checked (\(sizeText))")
        // A keyboard on screen (onboarding's Try It) starts getting it ready now.
        ParakeetModelStore.postReady()
    }

    private func networkChanged(expensive: Bool, online: Bool) {
        pathExpensive = expensive
        pathOnline = online
        var expensive = expensive || LaunchOptions.current.simulateCellular
        var online = online
        #if DEBUG
        switch AppGroupConfig.defaults.string(forKey: DebugNetwork.key) {
        case "cellular", "constrained": expensive = true
        case "offline": online = false
        default: break
        }
        #endif
        if isOnExpensiveNetwork != expensive { isOnExpensiveNetwork = expensive }
        if isOnline != online { isOnline = online }
    }

    private var fraction: Double {
        let total = Double(layout.totalBytes)
        let kept = Double(bytesOnDisk + received.values.reduce(0, +))
        return min(0.999, max(0, kept / total))
    }

    private func show() {
        switch phase {
        case .downloading(let shown):
            let now = fraction
            if now > shown + 0.001 { phase = .downloading(now) }
        case .idle:
            if !running.isEmpty { phase = .downloading(fraction) }
        default:
            break
        }
    }
}

#if DEBUG
/// Debug builds only: App Group stand-ins for the network and free space, read on every status refresh, so the
/// simulator can show the app's side of cellular, Low Data Mode, offline and a full disk. They change what the app
/// shows and decides, not what the system's URL session does (see docs/research/parakeet-in-keyboard.md).
enum DebugNetwork {
    /// "cellular", "constrained" or "offline".
    static let key = "diagnostics.simulatedNetwork"
    /// Free bytes to report instead of the volume's.
    static let freeBytesKey = "diagnostics.parakeetFreeBytes"
}
#endif

/// The background session's delegate. Runs on the file queue, where every file operation happens, and reports to
/// `ParakeetModelDownload` on the main actor.
private final class SessionDelegate: NSObject, URLSessionDownloadDelegate, @unchecked Sendable {
    /// Every version's layout: a relaunch can deliver tasks for either (each id names its version).
    let layouts: [ParakeetDownloadLayout]
    weak var owner: ParakeetModelDownload?
    /// Per task: what landed or why it didn't, until `didCompleteWithError` reports it. File queue only.
    private var outcomes: [Int: (error: Error?, complete: Bool, disk: Int64?)] = [:]
    private var reported: [Int: Int64] = [:]

    init(layouts: [ParakeetDownloadLayout], owner: ParakeetModelDownload) {
        self.layouts = layouts
        self.owner = owner
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didWriteData bytesWritten: Int64,
                    totalBytesWritten: Int64, totalBytesExpectedToWrite: Int64) {
        // About once a megabyte, not once a packet.
        let id = downloadTask.taskIdentifier
        guard totalBytesWritten - (reported[id] ?? 0) >= 1 << 20 else { return }
        reported[id] = totalBytesWritten
        Task { @MainActor [weak owner] in owner?.progress(task: id, bytes: totalBytesWritten) }
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didFinishDownloadingTo location: URL) {
        // The temporary file is gone once this returns: land it now.
        let id = downloadTask.taskIdentifier
        guard let pieceID = downloadTask.taskDescription,
              let layout = layouts.first(where: { $0.piece(id: pieceID) != nil }), let piece = layout.piece(id: pieceID) else {
            outcomes[id] = (ParakeetDownloadError.unknownTask(downloadTask.taskDescription ?? "?"), false, nil)
            return
        }
        let code = (downloadTask.response as? HTTPURLResponse)?.statusCode ?? 0
        do {
            try layout.accept(downloaded: location, piece: piece, statusCode: code)
            let complete = ParakeetModelDownload.land(layout: layout, owner: owner)
            outcomes[id] = (nil, complete, layout.bytesOnDisk())
        } catch {
            outcomes[id] = (error, false, nil)
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        let id = task.taskIdentifier
        let outcome = outcomes.removeValue(forKey: id)
        reported.removeValue(forKey: id)
        let pieceID = task.taskDescription
        let failure = error ?? outcome?.error
        let complete = outcome?.complete ?? false
        let disk = outcome?.disk
        Task { @MainActor [weak owner] in
            owner?.pieceEnded(task: id, id: pieceID, error: failure, complete: complete, disk: disk)
        }
    }

    func urlSessionDidFinishEvents(forBackgroundURLSession session: URLSession) {
        Task { @MainActor [weak owner] in owner?.backgroundEventsFinished() }
    }
}
