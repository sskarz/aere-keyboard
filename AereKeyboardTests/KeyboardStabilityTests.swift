import AVFAudio
import FluidAudio
import ImageIO
import UIKit
import UniformTypeIdentifiers
import XCTest

/// What keeps iOS from ending the keyboard, and what it remembers when iOS did: the run record, the memory guard, the speech
/// model's load checks, and work that ends after the host app has gone.
@MainActor
final class KeyboardStabilityTests: XCTestCase {
    private let mb = ProcessMemory.megabyte
    private var directory: URL!

    override func setUp() async throws {
        try await super.setUp()
        directory = FileManager.default.temporaryDirectory.appendingPathComponent("KeyboardStabilityTests-\(UUID().uuidString)")
    }

    override func tearDown() async throws {
        try? FileManager.default.removeItem(at: directory)
        TextPredictionEngine.neuralOverride = nil
        try await super.tearDown()
    }

    // MARK: Run record

    /// One keyboard process after another, on the same files.
    private func process(build: String = "1", bootedAt: Date = Date(timeIntervalSince1970: 1_000_000)) -> KeyboardRunRecord {
        let directory = directory
        return KeyboardRunRecord(directory: directory, build: build, bootedAt: bootedAt)
    }

    /// A keyboard that is shown and in the middle of loading the speech model.
    private func processInALoad(_ keyboard: NSObject) async -> KeyboardRunRecord {
        let record = process()
        record.begin()
        record.appeared(keyboard)
        await Task.detached { record.willLoad(KeyboardRunRecord.speechModel) }.value
        return record
    }

    func testAKeyboardThatWasHiddenEndedNormally() {
        let keyboard = NSObject(), first = process()
        XCTAssertNil(first.begin(), "nothing before the first one")
        first.appeared(keyboard)
        first.disappeared(keyboard)
        first.waitUntilWritten()
        XCTAssertNil(process().begin())
    }

    func testAKeyboardThatEndedWhileShownIsToldOnce() throws {
        let keyboard = NSObject(), first = process()
        first.begin()
        first.appeared(keyboard)
        first.waitUntilWritten()
        let second = process()
        let last = try XCTUnwrap(second.begin())
        XCTAssertTrue(last.isShown)
        XCTAssertGreaterThan(last.footprint, 0)
        XCTAssertTrue(last.ending(now: Date()).hasPrefix("The last keyboard ended while it was shown"))
        XCTAssertNil(second.begin(), "a process begins once")
        XCTAssertNil(process().begin(), "the third one hears nothing of the first")
    }

    func testTwoKeyboardsInOneProcessAreShownUntilBothAreHidden() {
        let left = NSObject(), right = NSObject(), first = process()
        first.begin()
        first.appeared(left)
        first.appeared(right)
        first.disappeared(left)
        first.waitUntilWritten()
        XCTAssertNotNil(process().begin(), "one of two was still up")
    }

    /// The last one gives back what every keyboard shares, if iOS frees it without a word.
    func testOnlyTheLastKeyboardShownSaysSo() {
        let left = NSObject(), right = NSObject(), record = process()
        record.appeared(left)
        record.appeared(right)
        XCTAssertFalse(record.disappeared(ObjectIdentifier(left)), "another is up")
        XCTAssertTrue(record.disappeared(ObjectIdentifier(right)))
        XCTAssertFalse(record.disappeared(ObjectIdentifier(right)), "hidden before")
    }

    /// The first such end may be a coincidence. From the second in a row on, the next load waits.
    func testEndsInTheMiddleOfASpeechLoadHoldTheNextOneBack() async throws {
        let start = Date()
        for (count, wait) in [0, 600, 3_600, 21_600, 21_600].enumerated() {
            let keyboard = NSObject(), record = process()
            record.begin(now: start)
            if count == 0 { XCTAssertTrue(record.speechModelMayLoad(now: start)) }
            record.appeared(keyboard)
            await Task.detached { record.willLoad(KeyboardRunRecord.speechModel) }.value

            // The next process finds it, and the hold survives one that ends normally in between.
            let next = process(), end = "end \(count + 1)"
            let last = try XCTUnwrap(next.begin(now: start), end)
            XCTAssertEqual(last.loading, [KeyboardRunRecord.speechModel])
            if wait > 0 { XCTAssertFalse(next.speechModelMayLoad(now: start.addingTimeInterval(TimeInterval(wait - 1))), end) }
            XCTAssertTrue(next.speechModelMayLoad(now: start.addingTimeInterval(TimeInterval(wait))), end)
            next.appeared(keyboard)
            next.disappeared(keyboard)
            next.waitUntilWritten()
        }
    }

    func testALoadThatSucceedsOrANewVersionClearsTheHold() async {
        let keyboard = NSObject()
        for _ in 0..<2 { _ = await processInALoad(keyboard) }
        let updated = process(build: "2")
        updated.begin()
        XCTAssertTrue(updated.speechModelMayLoad(), "a new version tries again")

        directory = directory.appendingPathComponent("again")
        for _ in 0..<2 { _ = await processInALoad(keyboard) }
        let held = process()
        held.begin()
        XCTAssertFalse(held.speechModelMayLoad())
        held.didLoad(KeyboardRunRecord.speechModel, succeeded: true)
        XCTAssertTrue(held.speechModelMayLoad())
        held.waitUntilWritten()
        _ = await processInALoad(keyboard)
        let afterOneMore = process()
        XCTAssertNotNil(afterOneMore.begin())
        XCTAssertTrue(afterOneMore.speechModelMayLoad(), "not in a row")
    }

    /// Ends that have nothing to do with the load: also as the second one, they don't hold the next load back.
    func testOrdinaryEndsInTheMiddleOfALoadDoNotCount() async {
        let keyboard = NSObject()
        func secondEnd(_ name: String, isTold: Bool, mayLoad: Bool, nextBuild: String = "1", nextBoot: TimeInterval = 1_000_000,
                       _ end: @Sendable @escaping (KeyboardRunRecord) -> Void = { _ in }) async {
            directory = directory.appendingPathComponent("next")
            _ = await processInALoad(keyboard)
            let record = await processInALoad(keyboard)
            await Task.detached { end(record) }.value
            record.waitUntilWritten()
            let next = process(build: nextBuild, bootedAt: Date(timeIntervalSince1970: nextBoot))
            XCTAssertEqual(next.begin() != nil, isTold, name)
            XCTAssertEqual(next.speechModelMayLoad(), mayLoad, name)
        }
        await secondEnd("one that counts, to compare", isTold: true, mayLoad: false)
        let id = ObjectIdentifier(keyboard)
        await secondEnd("iOS removed a hidden keyboard", isTold: false, mayLoad: true) { $0.disappeared(id) }
        await secondEnd("iOS ended it while its app was in the background", isTold: true, mayLoad: true) { $0.willFreeze() }
        await secondEnd("an update", isTold: false, mayLoad: true, nextBuild: "2")
        await secondEnd("the phone restarted", isTold: false, mayLoad: true, nextBoot: 1_000_600)
        await secondEnd("the phone's clock was corrected a little: no restart", isTold: true, mayLoad: false, nextBoot: 1_000_002)
    }

    /// Back from the freezer: an end after that counts again.
    func testAThawedLoadCountsAgain() async {
        let keyboard = NSObject()
        _ = await processInALoad(keyboard)
        let record = await processInALoad(keyboard)
        await Task.detached { record.willFreeze() }.value
        record.appeared(keyboard)
        record.waitUntilWritten()
        let next = process()
        next.begin()
        XCTAssertFalse(next.speechModelMayLoad())
    }

    /// A restart keeps a hold that was already there.
    func testARestartDoesNotClearAHold() async {
        let keyboard = NSObject()
        for _ in 0..<2 { _ = await processInALoad(keyboard) }
        let held = process()
        held.begin()
        held.appeared(keyboard)
        held.disappeared(keyboard)
        held.waitUntilWritten()
        let afterRestart = process(bootedAt: Date(timeIntervalSince1970: 1_000_600))
        afterRestart.begin()
        XCTAssertFalse(afterRestart.speechModelMayLoad())
    }

    /// The host's app goes to the background: whatever iOS does to the keyboard there isn't the load's doing.
    func testTheHostInTheBackgroundIsNoted() async throws {
        let controller = KeyboardViewController()
        controller.heldDictationKeyboardWillAppear(controller.viewModelForTesting)
        let earlier = KeyboardRunRecord.shared
        defer { KeyboardRunRecord.shared = earlier }
        KeyboardRunRecord.shared = process()
        KeyboardRunRecord.shared.begin()
        NotificationCenter.default.post(name: .NSExtensionHostDidEnterBackground, object: nil)
        for _ in 0..<100 where !KeyboardRunRecord.shared.wasFrozen { try await Task.sleep(nanoseconds: 10_000_000) }
        XCTAssertTrue(KeyboardRunRecord.shared.wasFrozen)
    }

    func testTheBootTimeStaysTheSame() async throws {
        let first = KeyboardRunRecord.bootTime()
        try await Task.sleep(nanoseconds: 50_000_000)
        XCTAssertEqual(first.timeIntervalSince(KeyboardRunRecord.bootTime()), 0, accuracy: 0.02)
        XCTAssertLessThan(first, Date())
    }

    func testAnUnreadableRecordIsRemoved() throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try Data("not a record".utf8).write(to: directory.appendingPathComponent("1.json"))
        XCTAssertNil(process().begin())
        XCTAssertFalse(FileManager.default.fileExists(atPath: directory.appendingPathComponent("1.json").path))
    }

    /// A full disk: the keyboard loads as it did before there was a record, also when only the end of a load can't be written.
    func testAFullDiskHoldsNothingBack() async {
        struct DiskIsFull: Error {}
        let keyboard = NSObject(), full = process()
        full.writeFile = { _, _ in throw DiskIsFull() }
        full.begin()
        full.appeared(keyboard)
        await Task.detached { full.willLoad(KeyboardRunRecord.speechModel) }.value
        let next = process()
        XCTAssertNil(next.begin())
        XCTAssertTrue(next.speechModelMayLoad())

        let filledUp = await processInALoad(keyboard)
        filledUp.writeFile = { _, _ in throw DiskIsFull() }
        filledUp.didLoad(KeyboardRunRecord.speechModel, succeeded: true)
        filledUp.waitUntilWritten()
        let afterwards = process()
        XCTAssertNil(afterwards.begin(), "the old record went")
        XCTAssertTrue(afterwards.speechModelMayLoad())
    }

    /// Reading doesn't hold up the first frame: a keyboard may appear before it is done, and a load waits for it.
    func testTheLastRunIsReadInTheBackground() async {
        let keyboard = NSObject()
        for _ in 0..<2 { _ = await processInALoad(keyboard) }
        let record = process()
        let (told, tell) = AsyncStream.makeStream(of: Bool.self)
        record.beginOffMain { tell.yield($0.isShown) }
        record.appeared(keyboard)
        func end() {
            record.waitUntilWritten() // it reports right after it has read
            tell.finish()
        }
        if record.whenRead(end) { end() }
        var reports: [Bool] = []
        for await report in told { reports.append(report) }
        XCTAssertEqual(reports, [true])
        XCTAssertTrue(record.whenRead({}))
        XCTAssertFalse(record.speechModelMayLoad())
        record.waitUntilWritten()
        XCTAssertEqual(process().begin()?.isShown, true, "it appeared before the last run was read")
    }

    // MARK: Memory guard

    func testTheGuardShedsOneThingWhenLowAndAllWhenCritical() {
        typealias Item = KeyboardMemoryGuard.Item
        let all = Set(Item.allCases)
        XCTAssertEqual(KeyboardMemoryGuard.toShed(available: 0, held: all, isDictating: false), [], "no limit (the simulator)")
        XCTAssertEqual(KeyboardMemoryGuard.toShed(available: 16 * mb, held: all, isDictating: false), [])
        XCTAssertEqual(KeyboardMemoryGuard.toShed(available: 16 * mb - 1, held: all, isDictating: false), [.glassTrail])
        XCTAssertEqual(KeyboardMemoryGuard.toShed(available: 16 * mb - 1, held: all.subtracting([.glassTrail]), isDictating: false), [.panels])
        XCTAssertEqual(KeyboardMemoryGuard.toShed(available: 12 * mb, held: [.neural, .swipeNetwork], isDictating: false), [.swipeNetwork], "the next in order")
        XCTAssertEqual(KeyboardMemoryGuard.toShed(available: 12 * mb, held: [.capture, .speechModel], isDictating: false), [], "not while there is still some room")
        XCTAssertEqual(KeyboardMemoryGuard.toShed(available: 8 * mb - 1, held: all, isDictating: false),
                       [.glassTrail, .panels, .swipeNetwork, .neural, .capture, .speechModel])
        XCTAssertEqual(KeyboardMemoryGuard.toShed(available: 1, held: [], isDictating: false), [])
    }

    /// Nothing is taken from someone who is dictating, however little is left.
    func testADictationKeepsItsPageAndModel() {
        let all = Set(KeyboardMemoryGuard.Item.allCases)
        XCTAssertEqual(KeyboardMemoryGuard.toShed(available: 1, held: all, isDictating: true), [.glassTrail, .panels, .swipeNetwork, .neural])
        XCTAssertEqual(KeyboardMemoryGuard.toShed(available: 1, held: [.capture, .speechModel], isDictating: true), [])
    }

    func testTheMicrophonePageIsMadeAheadOnlyWithRoom() {
        XCTAssertTrue(KeyboardMemoryGuard.makesCaptureAhead(available: 0), "no limit (the simulator)")
        XCTAssertTrue(KeyboardMemoryGuard.makesCaptureAhead(available: (177 - 37) * mb), "an iPhone 16 or 17 Pro")
        XCTAssertFalse(KeyboardMemoryGuard.makesCaptureAhead(available: KeyboardMemoryBudget.smallestKnownLimit - 37 * mb))
        XCTAssertFalse(KeyboardMemoryGuard.makesCaptureAhead(available: 47 * mb), "a large limit, nearly used up")
    }

    func testADictationAlwaysGetsItsPage() {
        let engine = WebViewDictationEngine(), container = UIView()
        engine.attach(to: container)
        engine.makeBackend = { _ in SilentBackend() }
        XCTAssertEqual(container.subviews.count, 0, "nothing made ahead")
        engine.start()
        XCTAssertEqual(container.subviews.count, 1)
        engine.cancel()
        engine.releaseCapture()
    }

    // MARK: Speech model

    /// Only a warning or the very last of the memory: a load that gets through today isn't stopped.
    func testTheSpeechLoadStopsBetweenItsParts() {
        func stop(warned: Bool = false, available: Int) -> KeyboardParakeetLoadCheck.Stop? {
            KeyboardParakeetLoadCheck.stop(warned: warned, now: ProcessMemory(footprint: 90 * mb, available: available * mb))
        }
        // The least a load starts with (58 MB), what it adds on a Mac (29), and a keyboard in use meanwhile (20).
        XCTAssertNil(stop(available: 58 - 29 - 20))
        XCTAssertNil(stop(available: 8))
        XCTAssertEqual(stop(available: 7), .shortOfMemory)
        XCTAssertEqual(stop(warned: true, available: 90), .memoryWarning)
        XCTAssertNil(stop(available: 0), "no limit (the simulator)")
    }

    func testNoSpeechLoadAfterOneThatEndedTheKeyboard() {
        func decide(endedInLoad: Bool) -> KeyboardParakeetLoadDecision {
            .decide(plan: .ready, alreadyLoaded: false, loading: false, setAside: false, secondsSinceMemoryWarning: nil,
                    footprint: 45 * mb, available: 130 * mb, hasNeuralEngine: true, allowsCPU: false, endedInLoad: endedInLoad)
        }
        XCTAssertEqual(decide(endedInLoad: false), .load)
        XCTAssertEqual(decide(endedInLoad: true), .skip(KeyboardParakeetLoadDecision.endedInLoadReason))
    }

    /// A stand-in for the model's files: tells when it has begun and goes on when the test says so.
    private func speechModel(loading: @escaping @Sendable (_ check: @Sendable () throws -> Void) async throws -> Void) throws -> KeyboardParakeet {
        let parakeet = KeyboardParakeet()
        parakeet.record = process()
        parakeet.record.begin()
        parakeet.loader = { _, _, check in
            try await loading(check)
            return AsrManager(config: ASRConfig(parallelChunkConcurrency: 1))
        }
        return parakeet
    }

    /// A memory warning stops a load after the part it is at, or drops the model if that was the last.
    func testAMemoryWarningStopsALoad() async throws {
        let suite = "KeyboardStabilityTests"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let settings = KeyboardParakeetSettings(defaults: defaults)
        for warnedAtTheLastPart in [false, true] {
            let (begun, tellBegun) = AsyncStream.makeStream(of: Void.self)
            let (goOn, tellGoOn) = AsyncStream.makeStream(of: Void.self)
            let parakeet = try speechModel { check in
                tellBegun.finish()
                for await _ in goOn {}
                if !warnedAtTheLastPart { try check() }
            }
            let keyboard = NSObject()
            parakeet.record.appeared(keyboard)
            parakeet.startLoad(.v2, settings: settings, memory: ProcessMemory(footprint: 45 * mb))
            for await _ in begun {}
            XCTAssertTrue(parakeet.isLoading)
            parakeet.handleMemoryWarning()
            tellGoOn.finish()
            for _ in 0..<200 where parakeet.isLoading { try await Task.sleep(nanoseconds: 10_000_000) }
            XCTAssertFalse(parakeet.isLoading)
            XCTAssertFalse(parakeet.isLoaded, "warned at the last part: \(warnedAtTheLastPart)")
            XCTAssertEqual(settings.keyboardState?.state, .unavailable)
            XCTAssertEqual(settings.keyboardState?.detail, KeyboardParakeetLoadCheck.Stop.memoryWarning.rawValue)
            // Stopped, not ended: the next process may load at once.
            parakeet.record.waitUntilWritten()
            let next = process()
            XCTAssertNotNil(next.begin(), "shown to the end")
            XCTAssertTrue(next.speechModelMayLoad())
        }
    }

    /// The whole crash loop: a keyboard that ends in a load leaves a hold for the next one.
    func testALoadThatEndsTheKeyboardIsHeldBackInTheNext() async throws {
        let suite = "KeyboardStabilityTests"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let (begun, tellBegun) = AsyncStream.makeStream(of: Void.self)
        let (goOn, tellGoOn) = AsyncStream.makeStream(of: Void.self)
        let keyboard = NSObject()
        _ = await processInALoad(keyboard) // the first one
        let parakeet = try speechModel { _ in
            tellBegun.finish()
            for await _ in goOn {}
            throw CancellationError()
        }
        parakeet.record.appeared(keyboard)
        parakeet.startLoad(.v2, settings: KeyboardParakeetSettings(defaults: defaults), memory: ProcessMemory(footprint: 45 * mb))
        for await _ in begun {}
        let next = process() // the second one ends here, in the middle of the load
        XCTAssertNotNil(next.begin())
        XCTAssertFalse(next.speechModelMayLoad())
        XCTAssertTrue(next.speechModelMayLoad(now: Date().addingTimeInterval(601)))
        tellGoOn.finish()
        for _ in 0..<200 where parakeet.isLoading { try await Task.sleep(nanoseconds: 10_000_000) }
    }

    /// The keyboard appears during a dictation (rotation, split view): the model it uses stays, whatever the plan says now.
    func testTheModelStaysDuringADictation() async throws {
        let suite = "KeyboardStabilityTests"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let allowedCPU = KeyboardParakeetSettings().allowsCPUForTesting
        KeyboardParakeetSettings().allowsCPUForTesting = true // the simulator has no Neural Engine
        defer { KeyboardParakeetSettings().allowsCPUForTesting = allowedCPU }
        let parakeet = try speechModel { _ in }
        parakeet.startLoad(.v2, settings: KeyboardParakeetSettings(defaults: defaults), memory: ProcessMemory(footprint: 45 * mb))
        for _ in 0..<200 where parakeet.isLoading { try await Task.sleep(nanoseconds: 10_000_000) }
        XCTAssertTrue(parakeet.isLoaded)
        XCTAssertFalse(KeyboardParakeetPlan.current(settings: KeyboardParakeetSettings()).keyboardLoads, "nothing is downloaded here: it would go")
        parakeet.warmUp(isDictating: true)
        XCTAssertTrue(parakeet.isLoaded)
        parakeet.warmUp()
        XCTAssertFalse(parakeet.isLoaded, "after the dictation")
    }

    // MARK: Photos

    func testAPhotoIsShrunkToTheMemoryThereIs() {
        XCTAssertEqual(PhotoTextScanner.pixelSize(available: 0), 2400, "no limit")
        XCTAssertEqual(PhotoTextScanner.pixelSize(available: 120 * mb), 2400)
        XCTAssertEqual(PhotoTextScanner.pixelSize(available: 2 * mb), 1000)
        for free in [20, 30, 60] {
            let side = PhotoTextScanner.pixelSize(available: free * mb)
            XCTAssertTrue((1000..<2400).contains(side), "\(free) MB: \(side)")
            XCTAssertLessThanOrEqual(Int(side * side) * 4, free * mb / 4, "\(free) MB")
        }
    }

    func testJpegSubsampleFactorStaysWithinDimensionsAndMemoryBudget() throws {
        // Invalid dimensions and caps must return nil (never factor 1).
        XCTAssertNil(PhotoTextScanner.jpegSubsampleFactor(width: 0, height: 100, available: 0))
        XCTAssertNil(PhotoTextScanner.jpegSubsampleFactor(width: 100, height: 0, available: 30 * mb))
        XCTAssertNil(PhotoTextScanner.jpegSubsampleFactor(width: -10, height: 100, available: 30 * mb))
        XCTAssertNil(PhotoTextScanner.jpegSubsampleFactor(width: 1200, height: 1600, available: 30 * mb, maxPixelSize: 0))

        // Huge JPEGs (>8x maxPixelSize) must return nil so downsampledPhoto falls back to CreateThumbnailAtIndex.
        XCTAssertNil(PhotoTextScanner.jpegSubsampleFactor(width: 24000, height: 18000, available: 0, maxPixelSize: 2400))
        XCTAssertNil(PhotoTextScanner.jpegSubsampleFactor(width: 24000, height: 18000, available: 60 * mb, maxPixelSize: 1982))
        XCTAssertNil(PhotoTextScanner.jpegSubsampleFactor(width: 10000, height: 8000, available: 30 * mb, maxPixelSize: 1000))

        let sizes: [(Int, Int)] = [(4288, 2848), (3000, 2002), (1668, 2500), (8064, 6048), (1200, 1600)]
        for (w, h) in sizes {
            let unlimited = try XCTUnwrap(PhotoTextScanner.jpegSubsampleFactor(width: w, height: h, available: 0))
            XCTAssertTrue([1, 2, 4, 8].contains(unlimited))
            XCTAssertLessThanOrEqual(max((w + unlimited - 1) / unlimited, (h + unlimited - 1) / unlimited), 2400, "\(w)x\(h)")

            for freeMB in [16, 20, 30, 40, 60, 90] {
                let cap = PhotoTextScanner.pixelSize(available: freeMB * mb)
                let factor = try XCTUnwrap(PhotoTextScanner.jpegSubsampleFactor(width: w, height: h, available: freeMB * mb, maxPixelSize: cap))
                XCTAssertTrue([1, 2, 4, 8].contains(factor))
                let ow = (w + factor - 1) / factor
                let oh = (h + factor - 1) / factor
                XCTAssertLessThanOrEqual(max(ow, oh), Int(cap), "\(w)x\(h) @ \(freeMB) MB: factor \(factor)")
                if factor < 8 {
                    XCTAssertLessThanOrEqual(ow * oh * 4 * 4, freeMB * mb / 2, "\(w)x\(h) @ \(freeMB) MB: factor \(factor)")
                }
            }
        }
        // Specific regressions from large-JPEG measurements: never decode at full size.
        XCTAssertGreaterThanOrEqual(try XCTUnwrap(PhotoTextScanner.jpegSubsampleFactor(width: 4288, height: 2848, available: 20 * mb)), 4)
        XCTAssertGreaterThanOrEqual(try XCTUnwrap(PhotoTextScanner.jpegSubsampleFactor(width: 3000, height: 2002, available: 40 * mb)), 4)
        XCTAssertGreaterThanOrEqual(try XCTUnwrap(PhotoTextScanner.jpegSubsampleFactor(width: 8064, height: 6048, available: 60 * mb)), 4)
        // Small receipt JPEG keeps full resolution when there is room.
        XCTAssertEqual(PhotoTextScanner.jpegSubsampleFactor(width: 1200, height: 1600, available: 60 * mb), 1)
    }

    func testLargeJpegDownsamplesWithSubsamplingAndPreservesOrientation() throws {
        let w = 4288, h = 2848
        let cs = CGColorSpaceCreateDeviceRGB()
        let ctx = try XCTUnwrap(CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                                          space: cs, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        ctx.setFillColor(UIColor.white.cgColor)
        ctx.fill(CGRect(x: 0, y: 0, width: w, height: h))
        let cg = try XCTUnwrap(ctx.makeImage())

        let url = FileManager.default.temporaryDirectory.appendingPathComponent("large-\(UUID().uuidString).jpg")
        defer { try? FileManager.default.removeItem(at: url) }
        let dest = try XCTUnwrap(CGImageDestinationCreateWithURL(url as CFURL, UTType.jpeg.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(dest, cg, [
            kCGImageDestinationLossyCompressionQuality: 0.85,
            kCGImagePropertyOrientation: CGImagePropertyOrientation.right.rawValue,
        ] as CFDictionary)
        XCTAssertTrue(CGImageDestinationFinalize(dest))

        let tight = try XCTUnwrap(PhotoTextScanner.downsampledPhoto(at: url, maxPixelSize: PhotoTextScanner.pixelSize(available: 30 * mb), available: 30 * mb))
        XCTAssertEqual(tight.orientation, .right, "JPEG subsample path preserves EXIF orientation")
        XCTAssertLessThanOrEqual(max(tight.image.width, tight.image.height), 1072, "4288x2848 @ 30 MB should subsample by at least 4x")
        XCTAssertLessThanOrEqual(tight.image.width * tight.image.height * 4, 4 * mb)

        let roomy = try XCTUnwrap(PhotoTextScanner.downsampledPhoto(at: url, maxPixelSize: 2400, available: 0))
        XCTAssertEqual(roomy.orientation, .right)
        XCTAssertLessThanOrEqual(max(roomy.image.width, roomy.image.height), 2400)
        XCTAssertEqual(roomy.image.width, 2144, "factor 2 on 4288x2848")
        XCTAssertEqual(roomy.image.height, 1424)

        // >8x cap falls back to CreateThumbnailAtIndex and still enforces maxPixelSize upright.
        let capped = try XCTUnwrap(PhotoTextScanner.downsampledPhoto(at: url, maxPixelSize: 400, available: 0))
        XCTAssertEqual(capped.orientation, .up, "thumbnail fallback applies EXIF transform")
        XCTAssertLessThanOrEqual(max(capped.image.width, capped.image.height), 400)
    }

    func testPngStillUsesUprightThumbnailPath() throws {
        let size = CGSize(width: 1200, height: 800)
        let image = UIGraphicsImageRenderer(size: size).image { ctx in
            UIColor.red.setFill()
            ctx.fill(CGRect(origin: .zero, size: size))
        }
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("thumb-\(UUID().uuidString).png")
        try XCTUnwrap(image.pngData()).write(to: url)

        let photo = try XCTUnwrap(PhotoTextScanner.downsampledPhoto(at: url, maxPixelSize: 600, available: 30 * mb))
        // `loadFileRepresentation` deletes the temp file right after the closure returns: the CGImage must already
        // be decoded in memory so rendering succeeds after deletion.
        try FileManager.default.removeItem(at: url)
        XCTAssertEqual(photo.orientation, .up)
        XCTAssertLessThanOrEqual(max(photo.image.width, photo.image.height), 600)
        XCTAssertTrue(Self.rendersRedPixel(photo.image), "PNG thumbnail must remain renderable after temp file deletion")
    }

    func testHugeJpegThumbnailFallbackRemainsRenderableAfterTempFileDeletion() throws {
        let w = 2000, h = 1200
        let cs = CGColorSpaceCreateDeviceRGB()
        let ctx = try XCTUnwrap(CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                                          space: cs, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        ctx.setFillColor(UIColor.red.cgColor)
        ctx.fill(CGRect(x: 0, y: 0, width: w, height: h))
        let cg = try XCTUnwrap(ctx.makeImage())

        let url = FileManager.default.temporaryDirectory.appendingPathComponent("huge-thumb-\(UUID().uuidString).jpg")
        let dest = try XCTUnwrap(CGImageDestinationCreateWithURL(url as CFURL, UTType.jpeg.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(dest, cg, [kCGImageDestinationLossyCompressionQuality: 0.9] as CFDictionary)
        XCTAssertTrue(CGImageDestinationFinalize(dest))

        // maxPixelSize 200 forces >8x fallback to CGImageSourceCreateThumbnailAtIndex.
        XCTAssertNil(PhotoTextScanner.jpegSubsampleFactor(width: w, height: h, available: 0, maxPixelSize: 200))
        let photo = try XCTUnwrap(PhotoTextScanner.downsampledPhoto(at: url, maxPixelSize: 200, available: 0))
        try FileManager.default.removeItem(at: url)
        XCTAssertLessThanOrEqual(max(photo.image.width, photo.image.height), 200)
        XCTAssertTrue(Self.rendersRedPixel(photo.image), "thumbnail fallback CGImage must remain renderable after temp file deletion")
    }

    private static func rendersRedPixel(_ image: CGImage) -> Bool {
        var pixel = [UInt8](repeating: 0, count: 4)
        let cs = CGColorSpaceCreateDeviceRGB()
        guard let ctx = CGContext(data: &pixel, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4,
                                  space: cs, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else {
            return false
        }
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: 1, height: 1))
        return pixel[0] > 180 && pixel[1] < 80 && pixel[2] < 80 && pixel[3] > 200
    }

    // MARK: After the host has gone

    /// The next-word model's answer comes back later, maybe when the app is gone: it must not read the field again.
    func testTheModelsAnswerDoesNotReadTheField() async throws {
        try XCTSkipUnless(NeuralPredictor.shared.isAvailable, "neural model not bundled")
        TextPredictionEngine.neuralOverride = true
        NeuralPredictor.shared.prewarm()
        for _ in 0..<200 where NeuralPredictor.shared.loadState != .loaded { try await Task.sleep(nanoseconds: 50_000_000) }
        XCTAssertEqual(NeuralPredictor.shared.loadState, .loaded)
        NeuralPredictor.shared.dropCachedStates()

        var reads = 0
        let vm = KeyboardViewModel()
        vm.documentContextBeforeInputProvider = { reads += 1; return "my cousin wants the yellow umbrella back by " }
        vm.documentContextAfterInputProvider = { reads += 1; return "" }
        vm.hasTextProvider = { true }
        vm.refreshState(hasFullAccess: true, needsInputModeSwitchKey: true, traits: FieldTraits())
        NeuralPredictor.shared.dropCachedStates()
        vm.refreshSuggestionsImmediate()
        let before = vm.suggestions
        reads = 0
        for _ in 0..<100 where vm.suggestions == before { try await Task.sleep(nanoseconds: 20_000_000) }
        XCTAssertNotEqual(vm.suggestions, before, "the model's words arrived")
        XCTAssertEqual(reads, 0)
        NeuralPredictor.shared.unload()
    }

    /// Hidden and out of its window: nothing is typed any more. In split view a keyboard may only ever get a window.
    func testTheKeyboardWritesOnlyWhileItCanBeSeen() throws {
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene), controller = KeyboardViewController()
        XCTAssertFalse(controller.canWriteToHost)
        controller.loadViewIfNeeded()
        var made: [String] = []
        controller.field.timed = { label, _ in made.append(label()) }
        func typeAndDelete() {
            controller.viewModelForTesting.insertTextHandler?("a")
            controller.viewModelForTesting.deleteBackwardHandler?()
        }
        window.frame = CGRect(x: 0, y: 300, width: 402, height: 300)
        window.rootViewController = controller
        window.isHidden = false
        RunLoop.main.run(until: Date().addingTimeInterval(0.2))
        XCTAssertTrue(controller.canWriteToHost)
        made = []
        typeAndDelete()
        XCTAssertEqual(made, ["I \"a\"", "D deleteBackward"])
        controller.beginAppearanceTransition(false, animated: false)
        controller.endAppearanceTransition()
        XCTAssertTrue(controller.canWriteToHost, "in its window still")
        window.rootViewController = nil
        window.isHidden = true
        RunLoop.main.run(until: Date().addingTimeInterval(0.2))
        XCTAssertNil(controller.view.window)
        XCTAssertFalse(controller.canWriteToHost)
        made = []
        typeAndDelete()
        XCTAssertEqual(made, [], "gone")
    }

    /// iOS can take the keyboard off the screen without `viewWillDisappear`, and put it back.
    func testAKeyboardThatLostItsWindowWritesNothing() throws {
        final class Silent: UIViewController {
            override var shouldAutomaticallyForwardAppearanceMethods: Bool { false }
        }
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene), parent = Silent(), controller = KeyboardViewController()
        window.rootViewController = parent
        window.isHidden = false
        defer {
            window.rootViewController = nil
            window.isHidden = true
        }
        parent.addChild(controller)
        controller.loadViewIfNeeded()
        var made: [String] = []
        controller.field.timed = { label, _ in made.append(label()) }
        func writes() -> Bool {
            made = []
            controller.viewModelForTesting.insertTextHandler?("a")
            controller.viewModelForTesting.deleteBackwardHandler?()
            controller.viewModelForTesting.voice.setMarkedText?("live")
            XCTAssertEqual(controller.viewModelForTesting.canReadHost(), !made.isEmpty)
            XCTAssertTrue(made.isEmpty || made.count == 3)
            return !made.isEmpty
        }
        XCTAssertFalse(writes())
        controller.beginAppearanceTransition(true, animated: false)
        XCTAssertTrue(writes(), "before its first window")
        parent.view.addSubview(controller.view)
        controller.endAppearanceTransition()
        XCTAssertTrue(writes())
        controller.view.removeFromSuperview()
        XCTAssertNil(controller.view.window)
        XCTAssertFalse(writes(), "and nothing said so")
        parent.view.addSubview(controller.view)
        XCTAssertTrue(writes(), "back, as after a fold")
        controller.beginAppearanceTransition(false, animated: false)
        controller.endAppearanceTransition()
        controller.view.removeFromSuperview()
        XCTAssertFalse(writes())
        controller.beginAppearanceTransition(true, animated: false)
        XCTAssertTrue(writes(), "a new appearance, before its window")
        controller.endAppearanceTransition()
        controller.beginAppearanceTransition(false, animated: false)
        controller.endAppearanceTransition()
    }

    /// Split view can take a keyboard away without saying so. A dictation that ends then isn't written, and isn't lost.
    func testADictationThatCannotBeWrittenIsHeld() {
        HeldDictationStore.removeAll()
        defer { HeldDictationStore.removeAll() }
        var typed = "", isThere = false
        let vm = KeyboardViewModel()
        vm.canWriteHost = { isThere }
        vm.insertTextHandler = { typed += $0 }
        vm.documentContextBeforeInputProvider = { typed }
        vm.postProcessorProvider = { nil }
        vm.hasFullAccess = true
        vm.finishDictation(with: "call Sam tomorrow")
        XCTAssertEqual(typed, "")
        XCTAssertEqual(vm.state, .idle)
        XCTAssertEqual(HeldDictationStore.current()?.text.lowercased(), "call sam tomorrow")
        isThere = true
        vm.offerInterruptedDictationIfAny()
        vm.pasteRecoverableDictation()
        XCTAssertEqual(typed, "Call Sam tomorrow")
        XCTAssertNil(HeldDictationStore.current())
    }

    /// Clear All stops where it is when its panel closes or the keyboard goes.
    func testACancelledWalkStops() async {
        var paragraphs = 40
        let walker = HostTextWalker(before: { paragraphs > 0 ? "text" : "" }, after: { "" }, adjust: { _ in },
                                    deleteBackward: { _ in paragraphs -= 1 },
                                    pause: { try? await Task.sleep(nanoseconds: 5_000_000) })
        let task = Task { await walker.deleteAll() }
        while paragraphs > 35 { await Task.yield() }
        task.cancel()
        _ = await task.value
        XCTAssertGreaterThanOrEqual(paragraphs, 33)
    }

    /// A late touch on the bar of a keyboard that is gone does nothing.
    func testTheBarsTapLayerOutlivesItsKeyboard() {
        var vm: KeyboardViewModel? = KeyboardViewModel()
        weak var gone = vm
        let layer = SuggestionTapLayer(viewModel: vm!)
        layer.frame = CGRect(x: 0, y: 0, width: 400, height: 44)
        XCTAssertNotNil(layer.zone(at: CGPoint(x: 60, y: 20)))
        vm = nil
        XCTAssertNil(gone, "the layer doesn't keep the view model")
        XCTAssertNil(layer.zone(at: CGPoint(x: 60, y: 20)))
        layer.touchesCancelled([], with: nil)
    }

    /// A dictation that is still running or stopping when the keyboard goes must not leave a recording page behind.
    func testADictationThatEndsAfterTheKeyboardLeavesNoPage() async throws {
        let engine = WebViewDictationEngine(), container = UIView()
        engine.attach(to: container)
        engine.makeBackend = { _ in SilentBackend() }
        engine.prepareCapture()
        XCTAssertEqual(container.subviews.count, 1)
        XCTAssertTrue(engine.hasIdleCapture)
        engine.start()
        engine.receivePCMForTesting([Int16](repeating: 1_200, count: 2_048))
        XCTAssertTrue(engine.isInUse)
        XCTAssertFalse(engine.hasIdleCapture)
        engine.releaseCapture()
        XCTAssertEqual(container.subviews.count, 1, "not in the middle of a dictation")
        _ = try? await engine.stopAndTranscribe()
        XCTAssertEqual(container.subviews.count, 0)
        XCTAssertFalse(engine.hasIdleCapture)

        engine.start()
        XCTAssertEqual(container.subviews.count, 1, "the next dictation makes its own")
        engine.releaseCapture()
        engine.cancel()
        XCTAssertEqual(container.subviews.count, 0, "cancelled instead")
    }

    // MARK: Unusual input

    /// None of the words needs a spelling of its own ("Mckenna" for "McKenna"): that part of the table is empty.
    func testAWordTableWithoutSpellings() throws {
        let words = ["Hello", "World"]
        let table = try XCTUnwrap(SwipeWordTable.build(words.map { ($0, 1) }))
        XCTAssertEqual(table.count, 2)
        XCTAssertNil(SwipeWordTable.build([]))
    }

    func testAnEndlessSumIsNotCalculated() {
        XCTAssertEqual(Calculator.evaluate("(1+2)*-3"), -9)
        XCTAssertNil(Calculator.evaluate(String(repeating: "(", count: 100_000)))
        XCTAssertNil(Calculator.evaluate(String(repeating: "-", count: 100_000) + "1"))
    }

    // MARK: Nothing waits on the main thread

    /// Holds up a load where it asks for the free memory, 2 s at most, so that a wait for it fails the test and doesn't hang it.
    private final class SlowLoad: @unchecked Sendable {
        let begun = DispatchSemaphore(value: 0), goOn = DispatchSemaphore(value: 0)
        func availableMemory() -> Int {
            guard !Thread.isMainThread else { return 0 }
            begun.signal()
            _ = goOn.wait(timeout: .now() + 2)
            return 0
        }
    }

    /// Hiding the keyboard writes the [Perf] line: a load on the model's queue must not hold it up.
    func testHidingDoesNotWaitForTheNextWordModel() throws {
        try XCTSkipUnless(NeuralPredictor.shared.isAvailable, "neural model not bundled")
        let predictor = NeuralPredictor(bundle: Bundle(for: NeuralPredictor.self)), slow = SlowLoad()
        let saved = NeuralPredictor.availableMemory
        defer { NeuralPredictor.availableMemory = saved }
        NeuralPredictor.availableMemory = slow.availableMemory
        predictor.prewarm()
        XCTAssertEqual(slow.begun.wait(timeout: .now() + 5), .success)
        let start = CACurrentMediaTime()
        _ = predictor.summary()
        predictor.unload(backOff: true)
        XCTAssertLessThan(CACurrentMediaTime() - start, 0.5)
        slow.goOn.signal()
        _ = predictor.loadMetrics() // the queue is done
    }

    /// The same for the swipe network, which a dictation's start asks too.
    func testHidingDoesNotWaitForTheSwipeNetwork() throws {
        let url = try XCTUnwrap(Bundle(for: SwipeNetwork.self).url(forResource: "Swipe", withExtension: "kbswipe"))
        let network = SwipeNetwork(url: url), slow = SlowLoad()
        let saved = SwipeNetwork.availableMemory
        defer { SwipeNetwork.availableMemory = saved }
        SwipeNetwork.availableMemory = slow.availableMemory
        let done = expectation(description: "loaded")
        DispatchQueue.global().async {
            network.prewarm()
            done.fulfill()
        }
        XCTAssertEqual(slow.begun.wait(timeout: .now() + 5), .success)
        let start = CACurrentMediaTime()
        _ = network.summary()
        _ = network.loadState
        network.setDictating(true)
        network.unload(backOff: true)
        XCTAssertLessThan(CACurrentMediaTime() - start, 0.5)
        slow.goOn.signal()
        wait(for: [done], timeout: 5)
        XCTAssertNotEqual(network.loadState, .loaded, "let go of before it had loaded")
    }

    /// A pass that was asked for before a memory warning must not load the model again after it.
    func testAMemoryWarningKeepsTheNextWordModelAway() throws {
        try XCTSkipUnless(NeuralPredictor.shared.isAvailable, "neural model not bundled")
        let engine = TextPredictionEngine()
        NeuralPredictor.shared.resetBackOff()
        engine.releaseCaches()
        _ = NeuralPredictor.shared.loadMetrics() // the queue is done
        XCTAssertEqual(NeuralPredictor.shared.loadState, .backedOff)
        NeuralPredictor.shared.prewarm()
        _ = NeuralPredictor.shared.loadMetrics()
        XCTAssertEqual(NeuralPredictor.shared.loadState, .backedOff)
        NeuralPredictor.shared.resetBackOff() // as the next appearance does
        XCTAssertEqual(NeuralPredictor.shared.loadState, .notLoaded)
    }

    // MARK: Second language

    /// What the first bilingual keystroke reads on the main thread, and what it keeps.
    func testCostOfASecondLanguagesLists() throws {
        for language in [KeyboardLanguage.french, .german] {
            let name = try XCTUnwrap(CrossLanguageHomographs.pairName(.english, language))
            let url = try XCTUnwrap(Bundle(for: TypingLanguageResources.self).url(forResource: name + ".homographs", withExtension: "tsv"))
            var tables: [CrossLanguageHomographs] = []
            let before = ProcessMemory.now().footprint, start = CACurrentMediaTime()
            for _ in 0..<10 { tables.append(CrossLanguageHomographs(tables: [name: CrossLanguageHomographs.parse(try String(contentsOf: url, encoding: .utf8))])) }
            print(String(format: "PERF %@ homographs: %.1f ms, %.2f MB each", name, (CACurrentMediaTime() - start) * 100,
                         ProcessMemory.mb(ProcessMemory.now().footprint - before) / 10))
            XCTAssertFalse(tables.contains { $0.isEmpty })
        }
    }
}

@MainActor
private final class SilentBackend: SpeechRecognitionBackend {
    let name = "Silent"
    var onPartial: ((String) -> Void)?
    func append(_ buffer: AVAudioPCMBuffer) {}
    func finish(timeout: TimeInterval) async -> String { "" }
    func cancel() {}
}
