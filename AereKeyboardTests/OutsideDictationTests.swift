import AVFAudio
import UIKit
import XCTest

// Dictate with Aere (Aere/OutsideDictationController.swift): the state machine with fake microphone, recognizer,
// cleanup, Live Activity and delivery; the real delivery into the App Group store; the Live Activity's content; the
// command bus; and the text pipeline (Aere/OutsideDictationPolisher.swift).

// MARK: - Fakes

@MainActor
private final class FakeAudio: OutsideDictationAudioSource {
    var permission: OutsideDictationMicPermission = .granted
    var grantsRequest = true
    var startError: Error?
    private(set) var requested = 0
    private(set) var started = 0
    private(set) var stopped = 0
    var onBuffer: (@MainActor (AVAudioPCMBuffer) -> Void)?
    var onLevel: (@MainActor (Float) -> Void)?
    var onInterruption: (@MainActor () -> Void)?

    func requestPermission() async -> Bool {
        requested += 1
        if grantsRequest { permission = .granted }
        return grantsRequest
    }

    func start(onBuffer: @escaping @MainActor (AVAudioPCMBuffer) -> Void, onLevel: @escaping @MainActor (Float) -> Void,
               onInterruption: @escaping @MainActor () -> Void) async throws {
        if let startError { throw startError }
        started += 1
        self.onBuffer = onBuffer
        self.onLevel = onLevel
        self.onInterruption = onInterruption
    }

    func stop() async { stopped += 1 }

    /// One second of 16 kHz silence.
    func sendSecond() {
        let format = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 16_000, channels: 1, interleaved: false)!
        let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 16_000)!
        buffer.frameLength = 16_000
        onBuffer?(buffer)
    }
}

@MainActor
private final class FakeRecognizer: OutsideDictationRecognizer {
    var beginError: Error?
    var transcript = "hello there"
    private(set) var appended = 0
    private(set) var cancelled = false
    private(set) var finishedWith: Double?
    var onPartial: (@MainActor (String) -> Void)?
    /// Holds `finish` until released, to test a cancel while transcribing.
    var finishGate: CheckedContinuation<Void, Never>?
    var holdsFinish = false

    func begin(onPartial: @escaping @MainActor (String) -> Void) async throws {
        if let beginError { throw beginError }
        self.onPartial = onPartial
    }

    func append(_ buffer: AVAudioPCMBuffer) { appended += 1 }

    func finish(heardSeconds: Double) async -> String {
        finishedWith = heardSeconds
        if holdsFinish { await withCheckedContinuation { finishGate = $0 } }
        return transcript
    }

    func cancel() { cancelled = true }
}

@MainActor
private final class FakePolisher: OutsideDictationPolishing {
    private(set) var inputs: [String] = []
    private(set) var staysOnPhone: [Bool] = []
    /// Works until it is cancelled.
    var isEndless = false
    private(set) var wasCancelled = false
    func polish(_ transcript: String, staysOnPhone: Bool) async -> String {
        inputs.append(transcript)
        self.staysOnPhone.append(staysOnPhone)
        if isEndless {
            while !Task.isCancelled { try? await Task.sleep(nanoseconds: 5_000_000) }
            wasCancelled = true
        }
        return "Polished: " + transcript
    }
}

@MainActor
private final class FakeActivity: OutsideDictationActivityPresenting {
    private(set) var started: [AereDictationActivityAttributes.ContentState] = []
    private(set) var updates: [AereDictationActivityAttributes.ContentState] = []
    private(set) var ends: [(AereDictationActivityAttributes.ContentState?, TimeInterval)] = []

    func start(_ state: AereDictationActivityAttributes.ContentState) { started.append(state) }
    func update(_ state: AereDictationActivityAttributes.ContentState) { updates.append(state) }
    func end(_ state: AereDictationActivityAttributes.ContentState?, dismissAfter: TimeInterval) {
        ends.append((state, dismissAfter))
    }
}

@MainActor
private final class FakeOutput: OutsideDictationDelivering {
    private var sequence = 0
    private(set) var delivered: [HeldDictation] = []
    private(set) var isPrivate: [Bool] = []
    func nextSequence() -> Int {
        sequence += 1
        return sequence
    }
    func deliver(_ dictation: HeldDictation, isPrivate: Bool) {
        delivered.append(dictation)
        self.isPrivate.append(isPrivate)
    }
}

private final class Clock: @unchecked Sendable {
    var now = Date(timeIntervalSince1970: 1_000_000)
    func advance(_ seconds: TimeInterval) { now = now.addingTimeInterval(seconds) }
}

// MARK: - State machine

@MainActor
final class OutsideDictationControllerTests: XCTestCase {
    private var audio: FakeAudio!
    private var recognizer: FakeRecognizer!
    private var polisher: FakePolisher!
    private var activity: FakeActivity!
    private var output: FakeOutput!
    private var clock: Clock!
    private var background = false
    private var incognito = false
    private var controller: OutsideDictationController!

    override func setUp() async throws {
        audio = FakeAudio()
        recognizer = FakeRecognizer()
        polisher = FakePolisher()
        activity = FakeActivity()
        output = FakeOutput()
        clock = Clock()
        background = false
        incognito = false
        controller = makeController()
    }

    private func makeController(maxDuration: TimeInterval? = nil) -> OutsideDictationController {
        OutsideDictationController(audio: audio, recognizer: { [unowned self] in self.recognizer },
                                   polisher: polisher, activity: activity, output: output,
                                   now: { [clock] in clock!.now }, isInBackground: { [unowned self] in self.background },
                                   isIncognito: { [unowned self] in self.incognito },
                                   maxDuration: maxDuration)
    }

    func testRecordTranscribeCopyAndHold() async {
        let started = await controller.start()
        XCTAssertEqual(started, .started)
        guard case .recording(let at) = controller.phase else { return XCTFail("not recording: \(controller.phase)") }
        XCTAssertEqual(at, clock.now)
        // The Live Activity comes up before the microphone (AudioRecordingIntent needs it while it records).
        XCTAssertEqual(activity.started.map(\.stage), [.recording])
        XCTAssertEqual(audio.started, 1)

        audio.sendSecond()
        audio.sendSecond()
        XCTAssertEqual(recognizer.appended, 2)
        recognizer.onPartial?("hello")
        XCTAssertEqual(controller.liveText, "hello")

        clock.advance(7)
        let result = await controller.stop()
        XCTAssertEqual(result, .finished(text: "Polished: hello there"))
        XCTAssertEqual(recognizer.finishedWith ?? 0, 2, accuracy: 0.001)
        XCTAssertEqual(polisher.inputs, ["hello there"])
        XCTAssertEqual(audio.stopped, 1)
        XCTAssertEqual(output.delivered.count, 1)
        let held = output.delivered[0]
        XCTAssertEqual(held.source, .app)
        XCTAssertEqual(held.text, "Polished: hello there")
        XCTAssertEqual(held.duration ?? 0, 7, accuracy: 0.001)
        XCTAssertNil(held.audioFileName)
        XCTAssertFalse(held.needsTranscription)
        XCTAssertEqual(controller.phase, .done(held))
        // transcribing, then the copied state shown for a few seconds.
        XCTAssertEqual(activity.updates.last?.stage, .transcribing)
        XCTAssertEqual(activity.ends.count, 1)
        XCTAssertEqual(activity.ends[0].0?.stage, .copied)
        XCTAssertEqual(activity.ends[0].0?.message, "Copied · paste in Aere keyboard")
        XCTAssertEqual(activity.ends[0].1, OutsideDictationController.doneDismissal)
    }

    func testToggleStartsThenFinishes() async {
        let first = await controller.handle(.toggle)
        XCTAssertEqual(first, .started)
        let second = await controller.handle(.toggle)
        XCTAssertEqual(second, .finished(text: "Polished: hello there"))
        // A third press starts the next dictation.
        let third = await controller.handle(.toggle)
        XCTAssertEqual(third, .started)
        XCTAssertEqual(audio.started, 2)
    }

    func testStopAndCancelWhenIdleDoNothing() async {
        let stop = await controller.handle(.stop)
        XCTAssertEqual(stop, .idle)
        let cancel = await controller.handle(.cancel)
        XCTAssertEqual(cancel, .idle)
        XCTAssertTrue(activity.started.isEmpty)
        XCTAssertEqual(controller.phase, .idle)
    }

    func testCancelWhileRecordingDropsEverything() async {
        await controller.start()
        audio.sendSecond()
        let result = await controller.handle(.cancel)
        XCTAssertEqual(result, .cancelled)
        XCTAssertEqual(controller.phase, .idle)
        XCTAssertTrue(recognizer.cancelled)
        XCTAssertTrue(output.delivered.isEmpty)
        XCTAssertEqual(activity.ends.count, 1)
        XCTAssertNil(activity.ends[0].0, "the activity goes at once, with no Copied")
        // The buffer callback of the cancelled dictation is ignored.
        audio.sendSecond()
        XCTAssertEqual(recognizer.appended, 1)
    }

    func testCancelWhileTranscribingDeliversNothing() async {
        recognizer.holdsFinish = true
        await controller.start()
        let stopping = Task { await controller.stop() }
        while recognizer.finishGate == nil { await Task.yield() }
        guard case .transcribing = controller.phase else { return XCTFail("not transcribing: \(controller.phase)") }
        XCTAssertEqual(controller.cancel(), .cancelled)
        recognizer.finishGate?.resume()
        let result = await stopping.value
        XCTAssertEqual(result, .cancelled)
        XCTAssertTrue(output.delivered.isEmpty)
        XCTAssertTrue(polisher.inputs.isEmpty)
        XCTAssertEqual(controller.phase, .idle)
    }

    /// Incognito is turned on and off in the keyboard, another process: on at any time means the words stay on this iPhone.
    func testIncognitoAtAnyTimeKeepsTheWordsOnThisIPhone() async {
        await controller.start()
        audio.sendSecond()
        _ = await controller.stop()

        incognito = true // only at the start
        await controller.start()
        incognito = false
        audio.sendSecond()
        _ = await controller.stop()

        await controller.start() // only in the middle
        incognito = true
        audio.sendSecond()
        incognito = false
        _ = await controller.stop()

        await controller.start() // only at the end
        incognito = true
        _ = await controller.stop()
        incognito = false

        await controller.start()
        _ = await controller.stop()
        XCTAssertEqual(polisher.staysOnPhone, [false, true, true, true, false], "the last one starts fresh")
        XCTAssertEqual(output.isPrivate, [false, true, true, true, false], "and nothing of those is kept")
        XCTAssertEqual(activity.ends.map { $0.0?.message == "Copied" }, [false, true, true, true, false], "the keyboard doesn't offer them")
    }

    func testCancelEndsTheCleanupUnderWay() async {
        polisher.isEndless = true
        await controller.start()
        let stopping = Task { await controller.stop() }
        while polisher.inputs.isEmpty { await Task.yield() }
        XCTAssertEqual(controller.cancel(), .cancelled)
        let result = await stopping.value
        XCTAssertEqual(result, .cancelled)
        XCTAssertTrue(polisher.wasCancelled)
        XCTAssertTrue(output.delivered.isEmpty)
    }

    func testMicrophoneDeniedFailsWithoutAnActivity() async {
        audio.permission = .denied
        let result = await controller.start()
        XCTAssertEqual(result, .failed(message: OutsideDictationFailure.microphoneDenied.message))
        XCTAssertEqual(controller.phase, .failed(.microphoneDenied))
        XCTAssertTrue(activity.started.isEmpty)
        XCTAssertEqual(audio.started, 0)
    }

    func testUndeterminedPermissionInTheBackgroundAsksForTheForeground() async {
        audio.permission = .undetermined
        background = true
        let result = await controller.start()
        XCTAssertEqual(result, .needsForeground)
        XCTAssertEqual(audio.requested, 0, "iOS can't show the prompt from the background")
        XCTAssertEqual(controller.phase, .idle)
    }

    func testUndeterminedPermissionInTheForegroundAsks() async {
        audio.permission = .undetermined
        let granted = await controller.start()
        XCTAssertEqual(granted, .started)
        XCTAssertEqual(audio.requested, 1)
        controller.cancel()

        audio.permission = .undetermined
        audio.grantsRequest = false
        let refused = await controller.start()
        XCTAssertEqual(refused, .failed(message: OutsideDictationFailure.microphoneDenied.message))
    }

    func testSpeechModelMissingFailsBeforeRecording() async {
        recognizer.beginError = OutsideDictationFailure.speechModelMissing
        let result = await controller.start()
        XCTAssertEqual(result, .failed(message: OutsideDictationFailure.speechModelMissing.message))
        XCTAssertEqual(controller.phase, .failed(.speechModelMissing))
        XCTAssertTrue(activity.started.isEmpty)
        XCTAssertEqual(audio.started, 0)
    }

    func testMicrophoneThatWontStartInTheForegroundFails() async {
        audio.startError = NSError(domain: NSOSStatusErrorDomain, code: 560_557_684)
        let result = await controller.start()
        XCTAssertEqual(result, .failed(message: OutsideDictationFailure.microphoneUnavailable.message))
        XCTAssertTrue(recognizer.cancelled)
        XCTAssertEqual(activity.ends.last?.0?.stage, .failed)
    }

    func testMicrophoneThatWontStartInTheBackgroundAsksForTheForeground() async {
        audio.startError = NSError(domain: NSOSStatusErrorDomain, code: 560_557_684)
        background = true
        let result = await controller.start()
        XCTAssertEqual(result, .needsForeground)
        XCTAssertEqual(controller.phase, .idle)
        XCTAssertNil(activity.ends.last?.0, "the activity goes quietly; the foreground retry starts a new one")
        // The retry, now in the foreground, records.
        background = false
        audio.startError = nil
        let retry = await controller.start()
        XCTAssertEqual(retry, .started)
    }

    func testNothingHeardFails() async {
        recognizer.transcript = "  "
        await controller.start()
        let result = await controller.stop()
        XCTAssertEqual(result, .failed(message: OutsideDictationFailure.nothingHeard.message))
        XCTAssertEqual(controller.phase, .failed(.nothingHeard))
        XCTAssertTrue(output.delivered.isEmpty)
        XCTAssertEqual(activity.ends.last?.0?.stage, .failed)
        XCTAssertEqual(activity.ends.last?.1, OutsideDictationController.failedDismissal)
    }

    func testInterruptionKeepsWhatWasHeard() async {
        await controller.start()
        audio.sendSecond()
        audio.onInterruption?()
        for _ in 0..<200 where output.delivered.isEmpty { await Task.yield() }
        XCTAssertEqual(output.delivered.map(\.text), ["Polished: hello there"])
    }

    func testStopsItselfAtTheLimit() async {
        controller = makeController(maxDuration: 0.05)
        await controller.start()
        let deadline = Date().addingTimeInterval(3)
        while output.delivered.isEmpty, Date() < deadline { try? await Task.sleep(nanoseconds: 20_000_000) }
        XCTAssertEqual(output.delivered.count, 1)
        if case .done = controller.phase {} else { XCTFail("not done: \(controller.phase)") }
    }

    func testStartWhileRecordingIsIgnored() async {
        await controller.start()
        let again = await controller.start()
        XCTAssertEqual(again, .idle)
        XCTAssertEqual(activity.started.count, 1)
    }

    func testActivityUpdatesAreThrottledAndSkipRepeats() async {
        await controller.start()
        // Within the first second: no update (the start already showed the recording state).
        audio.onLevel?(0.5)
        recognizer.onPartial?("hello")
        XCTAssertTrue(activity.updates.isEmpty)
        clock.advance(1.1)
        audio.onLevel?(0.52) // quantized to 0.5
        XCTAssertEqual(activity.updates.count, 1)
        XCTAssertEqual(activity.updates[0].words, "hello")
        XCTAssertEqual(activity.updates[0].level, 0.5)
        // Same content a second later: no new update.
        clock.advance(1.1)
        audio.onLevel?(0.49)
        XCTAssertEqual(activity.updates.count, 1)
        clock.advance(1.1)
        recognizer.onPartial?("hello there")
        XCTAssertEqual(activity.updates.count, 2)
        XCTAssertEqual(activity.updates[1].words, "hello there")
    }

    func testAcknowledgeReturnsToIdleOnlyWhenNotBusy() async {
        await controller.start()
        controller.acknowledge()
        if case .recording = controller.phase {} else { XCTFail("acknowledge must not stop a recording") }
        await controller.stop()
        controller.acknowledge()
        XCTAssertEqual(controller.phase, .idle)
    }
}

// MARK: - Delivery into the App Group store

@MainActor
final class OutsideDictationOutputTests: XCTestCase {
    private var suiteName: String!
    private var defaults: UserDefaults!
    private var pasteboard: UIPasteboard!

    override func setUp() async throws {
        suiteName = "OutsideDictationOutputTests.\(UUID().uuidString)"
        defaults = UserDefaults(suiteName: suiteName)
        pasteboard = UIPasteboard.withUniqueName()
    }

    override func tearDown() async throws {
        defaults.removePersistentDomain(forName: suiteName)
        UIPasteboard.remove(withName: pasteboard.name)
    }

    func testDeliveryCopiesHoldsAndRemembers() {
        let output = OutsideDictationOutput(defaults: defaults, pasteboard: { [pasteboard] in pasteboard })
        let item = HeldDictation(source: .app, text: "See you at 5:30.", duration: 4)
        output.deliver(item, isPrivate: false)
        XCTAssertEqual(pasteboard.string, "See you at 5:30.")
        let held = HeldDictationStore.current(defaults: defaults)
        XCTAssertEqual(held, item)
        XCTAssertEqual(held?.source, .app)
        XCTAssertFalse(held?.needsTranscription ?? true)
        XCTAssertEqual(OutsideDictationHistory.last(defaults: defaults), item)
    }

    func testANewerDictationReplacesTheHeldOne() {
        let output = OutsideDictationOutput(defaults: defaults, pasteboard: { [pasteboard] in pasteboard })
        output.deliver(HeldDictation(source: .app, text: "first"), isPrivate: false)
        let second = HeldDictation(source: .app, text: "second")
        output.deliver(second, isPrivate: false)
        XCTAssertEqual(HeldDictationStore.current(defaults: defaults), second)
        XCTAssertEqual(pasteboard.string, "second")
    }

    func testHeldCopyExpiresButHomeKeepsTheLastDictation() {
        let output = OutsideDictationOutput(defaults: defaults, pasteboard: { [pasteboard] in pasteboard })
        let old = HeldDictation(source: .app, text: "old", createdAt: Date().addingTimeInterval(-HeldDictationStore.lifetime - 5))
        output.deliver(old, isPrivate: false)
        XCTAssertNil(HeldDictationStore.current(defaults: defaults))
        XCTAssertEqual(OutsideDictationHistory.last(defaults: defaults)?.text, "old")
    }

    /// Incognito: the text is copied and nothing of it stays. An older one goes from the bar, or it would be pasted instead.
    func testAPrivateDictationIsOnlyCopied() {
        var passedOver: [Int] = []
        let output = OutsideDictationOutput(defaults: defaults, pasteboard: { [pasteboard] in pasteboard }, passOverCopy: { passedOver.append($0) })
        let before = HeldDictation(source: .app, text: "before")
        output.deliver(before, isPrivate: false)
        XCTAssertEqual(passedOver, [])
        output.deliver(HeldDictation(source: .app, text: "secret"), isPrivate: true)
        XCTAssertEqual(pasteboard.string, "secret")
        XCTAssertEqual(passedOver, [pasteboard.changeCount], "Save What You Copy leaves it out")
        XCTAssertNil(HeldDictationStore.current(defaults: defaults))
        XCTAssertEqual(OutsideDictationHistory.last(defaults: defaults), before)
    }

    func testAPrivateDictationLeavesWhatTheKeyboardHolds() {
        let output = OutsideDictationOutput(defaults: defaults, pasteboard: { [pasteboard] in pasteboard }, passOverCopy: { _ in })
        let interrupted = HeldDictation(source: .interruptedKeyboard, text: "cut off")
        HeldDictationStore.hold(interrupted, defaults: defaults)
        output.deliver(HeldDictation(source: .app, text: "secret"), isPrivate: true)
        XCTAssertEqual(HeldDictationStore.current(defaults: defaults), interrupted)
    }

    func testTheLastDictationFollowsTheHistory() {
        let item = HeldDictation(source: .app, text: "old", createdAt: Date().addingTimeInterval(-DictationHistory.maxAge + 60))
        OutsideDictationHistory.record(item, defaults: defaults, isHistoryOn: false)
        XCTAssertNil(OutsideDictationHistory.last(defaults: defaults, isHistoryOn: true), "history off: not kept")
        OutsideDictationHistory.record(item, defaults: defaults, isHistoryOn: true)
        XCTAssertEqual(OutsideDictationHistory.last(defaults: defaults, isHistoryOn: true), item)
        XCTAssertNil(OutsideDictationHistory.last(defaults: defaults, now: Date().addingTimeInterval(120), isHistoryOn: true), "too old")
        XCTAssertNil(OutsideDictationHistory.last(defaults: defaults, isHistoryOn: true), "and deleted")
        OutsideDictationHistory.record(item, defaults: defaults, isHistoryOn: true)
        XCTAssertNil(OutsideDictationHistory.last(defaults: defaults, isHistoryOn: false), "turned off")
        XCTAssertNil(OutsideDictationHistory.last(defaults: defaults, isHistoryOn: true), "and deleted")
    }

    func testClearingTheHistoryClearsTheLastDictation() {
        let kept = AppGroupConfig.defaults.data(forKey: AppGroupConfig.lastOutsideDictationKey)
        defer { AppGroupConfig.defaults.set(kept, forKey: AppGroupConfig.lastOutsideDictationKey) }
        OutsideDictationHistory.record(HeldDictation(source: .app, text: "last"), isHistoryOn: true)
        AppGroupConfig.clearDictationHistory()
        XCTAssertNil(OutsideDictationHistory.last(isHistoryOn: true))
    }

    func testTheKeyboardCanClearWhatWasHeld() {
        let output = OutsideDictationOutput(defaults: defaults, pasteboard: { [pasteboard] in pasteboard })
        let item = HeldDictation(source: .app, text: "paste me")
        output.deliver(item, isPrivate: false)
        HeldDictationStore.clear(id: item.id, defaults: defaults)
        XCTAssertNil(HeldDictationStore.current(defaults: defaults))
    }

    func testAnOlderDictationNeverReplacesANewerOne() {
        let output = OutsideDictationOutput(defaults: defaults, pasteboard: { [pasteboard] in pasteboard }, passOverCopy: { _ in })
        let now = Date()

        // Legacy item without sequence is cleanly replaced by a sequenced newer item.
        let legacy = HeldDictation(source: .app, text: "legacy", createdAt: now)
        guard let legacyData = try? JSONEncoder().encode(legacy) else { return XCTFail("encode legacy") }
        defaults.set(legacyData, forKey: "dictation.held")
        XCTAssertNil(HeldDictationStore.currentSequence(defaults: defaults))

        let seq1 = HeldDictationStore.nextSequence(defaults: defaults)
        let seq2 = HeldDictationStore.nextSequence(defaults: defaults)
        let newer = HeldDictation(source: .app, text: "newer text", createdAt: now, sequence: seq2)
        // Even with a newer wall-clock createdAt, the lower sequence is strictly stale.
        let staleLowerSeq = HeldDictation(source: .app, text: "stale text", createdAt: now.addingTimeInterval(60), sequence: seq1)

        XCTAssertTrue(HeldDictationStore.hold(newer, defaults: defaults))
        XCTAssertFalse(HeldDictationStore.hold(staleLowerSeq, defaults: defaults))
        XCTAssertEqual(HeldDictationStore.current(defaults: defaults, now: now), newer)

        output.deliver(newer, isPrivate: false)
        output.deliver(staleLowerSeq, isPrivate: false)
        XCTAssertEqual(pasteboard.string, "newer text")
        XCTAssertEqual(HeldDictationStore.current(defaults: defaults, now: now), newer)
        XCTAssertEqual(OutsideDictationHistory.last(defaults: defaults, now: now), newer)

        // A stale lower-sequence private delivery must not clear a newer .app dictation or overwrite the clipboard.
        let stalePrivate = HeldDictation(source: .app, text: "old secret", createdAt: now.addingTimeInterval(120), sequence: seq1)
        output.deliver(stalePrivate, isPrivate: true)
        XCTAssertEqual(pasteboard.string, "newer text")
        XCTAssertEqual(HeldDictationStore.current(defaults: defaults, now: now), newer)

        // A stale lower-sequence delivery arriving after the newer item was cleared still cannot resurrect it.
        HeldDictationStore.clear(id: newer.id, defaults: defaults)
        XCTAssertFalse(HeldDictationStore.hold(staleLowerSeq, defaults: defaults))
        XCTAssertNil(HeldDictationStore.current(defaults: defaults, now: now))

        // Backwards clock step: a newer delivery (higher or unassigned sequence) is NEVER dropped.
        let earlierWallClock = now.addingTimeInterval(-300)
        let afterClockStep = HeldDictation(source: .app, text: "after clock step", createdAt: earlierWallClock,
                                           sequence: HeldDictationStore.nextSequence(defaults: defaults))
        output.deliver(afterClockStep, isPrivate: false)
        XCTAssertEqual(pasteboard.string, "after clock step")
        XCTAssertEqual(HeldDictationStore.current(defaults: defaults, now: earlierWallClock), afterClockStep)

        let evenEarlierUnsequenced = HeldDictation(source: .app, text: "unsequenced after clock step",
                                                   createdAt: earlierWallClock.addingTimeInterval(-300))
        output.deliver(evenEarlierUnsequenced, isPrivate: false)
        XCTAssertEqual(pasteboard.string, "unsequenced after clock step")
        XCTAssertEqual(HeldDictationStore.current(defaults: defaults, now: earlierWallClock), evenEarlierUnsequenced)
    }

    func testNewerFailedTicketOrUnsequencedHoldNeverDropsEarlierCompletingDictation() {
        let output = OutsideDictationOutput(defaults: defaults, pasteboard: { [pasteboard] in pasteboard }, passOverCopy: { _ in })
        let now = Date()

        // Dictation A stops and receives ticket 1 (not delivered yet).
        let ticketA = output.nextSequence()
        // Dictation B stops and receives ticket 2, then fails/cancels without delivering.
        _ = output.nextSequence()
        // An unsequenced item is held and cleared before A finishes.
        let unsequenced = HeldDictation(source: .interruptedKeyboard, text: "temp", createdAt: now)
        XCTAssertTrue(HeldDictationStore.hold(unsequenced, defaults: defaults))
        HeldDictationStore.clear(id: unsequenced.id, defaults: defaults)

        // Dictation A completes and MUST still be delivered.
        let completedA = HeldDictation(source: .app, text: "completed A", createdAt: now, sequence: ticketA)
        output.deliver(completedA, isPrivate: false)
        XCTAssertEqual(pasteboard.string, "completed A")
        XCTAssertEqual(HeldDictationStore.current(defaults: defaults, now: now), completedA)
        XCTAssertEqual(OutsideDictationHistory.last(defaults: defaults, now: now), completedA)

        // Once a higher ticket (C) actually delivers and is cleared, an older ticket (0 / < C) IS rejected.
        let ticketC = output.nextSequence()
        let completedC = HeldDictation(source: .app, text: "completed C", createdAt: now, sequence: ticketC)
        output.deliver(completedC, isPrivate: false)
        HeldDictationStore.clear(id: completedC.id, defaults: defaults)
        let lateA = HeldDictation(source: .app, text: "late A", createdAt: now.addingTimeInterval(60), sequence: ticketA)
        XCTAssertFalse(HeldDictationStore.hold(lateA, defaults: defaults))
        XCTAssertNil(HeldDictationStore.current(defaults: defaults, now: now))
    }
}

// MARK: - Live Activity content

final class OutsideDictationActivityContentTests: XCTestCase {
    private let start = Date(timeIntervalSince1970: 500)

    func testStates() {
        let recording = OutsideDictationActivityContent.recording(startedAt: start, level: 0.83, words: "hello")
        XCTAssertEqual(recording.stage, .recording)
        XCTAssertEqual(recording.startedAt, start)
        XCTAssertEqual(recording.level, 0.8)
        XCTAssertEqual(recording.words, "hello")
        XCTAssertEqual(OutsideDictationActivityContent.transcribing(startedAt: start).stage, .transcribing)
        let copied = OutsideDictationActivityContent.copied(startedAt: start, text: "Done text")
        XCTAssertEqual(copied.stage, .copied)
        XCTAssertEqual(copied.message, "Copied · paste in Aere keyboard")
        let failed = OutsideDictationActivityContent.failed(startedAt: start, message: "No speech heard.")
        XCTAssertEqual(failed.stage, .failed)
        XCTAssertEqual(failed.message, "No speech heard.")
    }

    func testLevelIsClampedAndQuantized() {
        XCTAssertEqual(OutsideDictationActivityContent.quantized(-1), 0)
        XCTAssertEqual(OutsideDictationActivityContent.quantized(3), 1)
        XCTAssertEqual(OutsideDictationActivityContent.quantized(0.44), 0.4)
        XCTAssertEqual(OutsideDictationActivityContent.quantized(0.46), 0.5)
    }

    func testWordsTailKeepsTheNewestWholeWords() {
        XCTAssertEqual(OutsideDictationActivityContent.tail(of: "  short\nline "), "short line")
        let long = "one two three four five six seven eight nine ten eleven twelve thirteen fourteen"
        let tail = OutsideDictationActivityContent.tail(of: long, limit: 30)
        XCTAssertTrue(tail.hasPrefix("…"))
        XCTAssertTrue(tail.hasSuffix("fourteen"))
        XCTAssertLessThanOrEqual(tail.count, 31)
        XCTAssertFalse(tail.dropFirst().hasPrefix(" "))
        XCTAssertTrue(long.contains(tail.dropFirst()), "a cut lands on a word boundary: \(tail)")
    }

    func testContentStateRoundTripsThroughCodable() throws {
        let state = OutsideDictationActivityContent.recording(startedAt: start, level: 0.3, words: "hi")
        let data = try JSONEncoder().encode(state)
        XCTAssertEqual(try JSONDecoder().decode(AereDictationActivityAttributes.ContentState.self, from: data), state)
    }

    func testAStaleRecordingShowsAsEnded() {
        let recording = OutsideDictationActivityContent.recording(startedAt: start, words: "hello")
        XCTAssertEqual(AereDictationActivityAttributes.shownStage(recording, isStale: false), .recording)
        XCTAssertEqual(AereDictationActivityAttributes.shownLine(recording, isStale: false), "hello")
        XCTAssertEqual(AereDictationActivityAttributes.shownStage(recording, isStale: true), .failed)
        XCTAssertEqual(AereDictationActivityAttributes.shownLine(recording, isStale: true), "Recording ended. Open Aere to try again.")
        let copied = OutsideDictationActivityContent.copied(startedAt: start, text: "x")
        XCTAssertEqual(AereDictationActivityAttributes.shownStage(copied, isStale: true), .copied)
        XCTAssertEqual(AereDictationActivityAttributes.shownLine(copied, isStale: true), "Copied · paste in Aere keyboard")
    }
}

// MARK: - Command bus

final class OutsideDictationCommandBusTests: XCTestCase {
    func testWithoutAHandlerNothingHappens() async {
        let bus = OutsideDictationCommandBus()
        let result = await bus.dispatch(.toggle, patience: 0.05)
        XCTAssertNil(result)
    }

    func testDispatchReachesTheHandler() async {
        let bus = OutsideDictationCommandBus()
        let received = LockedBox<[OutsideDictationCommand]>([])
        await bus.register { command in
            received.mutate { $0.append(command) }
            return command == .stop ? .finished(text: "done") : .started
        }
        let start = await bus.dispatch(.toggle)
        let stop = await bus.dispatch(.stop)
        XCTAssertEqual(start, .started)
        XCTAssertEqual(stop, .finished(text: "done"))
        XCTAssertEqual(received.value, [.toggle, .stop])
    }

    func testAHandlerRegisteredLateIsWaitedFor() async {
        let bus = OutsideDictationCommandBus()
        Task {
            try? await Task.sleep(nanoseconds: 100_000_000)
            await bus.register { _ in .cancelled }
        }
        let result = await bus.dispatch(.cancel, patience: 2)
        XCTAssertEqual(result, .cancelled)
    }
}

private final class LockedBox<Value>: @unchecked Sendable {
    private let lock = NSLock()
    private var stored: Value
    init(_ value: Value) { stored = value }
    var value: Value { lock.lock(); defer { lock.unlock() }; return stored }
    func mutate(_ change: (inout Value) -> Void) { lock.lock(); change(&stored); lock.unlock() }
}

// MARK: - Text pipeline

@MainActor
final class OutsideDictationPolisherTests: XCTestCase {
    private final class RulesOnly: DictationPostProcessor {
        let cleaner: DictationCleaner
        init(_ style: DictationCleanupStyle) { cleaner = DictationCleaner(style: style, languageCode: "en") }
        func process(_ transcript: String) async throws -> String { throw DictationCleanerError.unavailable }
        func fallback(for transcript: String) -> String { cleaner.fallback(for: transcript) }
    }

    private final class Slow: DictationPostProcessor {
        func process(_ transcript: String) async throws -> String {
            try await Task.sleep(nanoseconds: 5_000_000_000)
            return "too late"
        }
        func fallback(for transcript: String) -> String { "fallback: " + transcript }
        func timeLimit(for transcript: String) -> TimeInterval? { 0.1 }
    }

    private func polisher(_ processor: DictationPostProcessor?, vocabulary: DictationVocabulary = DictationVocabulary(),
                          formats: Bool = true) -> KeyboardPipelinePolisher {
        KeyboardPipelinePolisher(processor: { processor }, vocabulary: { vocabulary }, formats: { formats })
    }

    func testSpokenSymbolsAndACapitalWithoutCleanup() async {
        let text = await polisher(nil).polish("hello there comma how are you question mark", staysOnPhone: false)
        XCTAssertEqual(text, "Hello there, how are you?")
    }

    func testSpokenFormattingFollowsTheSetting() async {
        let on = await polisher(nil).polish("meet me at five thirty", staysOnPhone: false)
        XCTAssertEqual(on, "Meet me at 5:30")
        let off = await polisher(nil, formats: false).polish("meet me at five thirty", staysOnPhone: false)
        XCTAssertEqual(off, "Meet me at five thirty")
    }

    func testMyWordsApply() async {
        var vocabulary = DictationVocabulary()
        vocabulary.terms = [VocabularyTerm(written: "Aere")]
        let text = await polisher(nil, vocabulary: vocabulary).polish("i use aere every day", staysOnPhone: false)
        XCTAssertEqual(text, "I use Aere every day")
    }

    func testRemoveFillersFallback() async {
        let text = await polisher(RulesOnly(.removeFillers)).polish("um so I think uh we should go", staysOnPhone: false)
        XCTAssertEqual(text, "So I think we should go")
    }

    func testSpokenEmojiUsesTheKeyboardsNames() async {
        let text = await polisher(nil).polish("that is great heart emoji", staysOnPhone: false)
        XCTAssertEqual(text, "That is great ❤️")
    }

    private final class Endless: DictationPostProcessor {
        private(set) var hasStarted = false
        private(set) var wasCancelled = false
        func process(_ transcript: String) async throws -> String {
            hasStarted = true
            do { try await Task.sleep(nanoseconds: 20_000_000_000) } catch {
                wasCancelled = true
                throw error
            }
            return "too late"
        }
        func fallback(for transcript: String) -> String { transcript }
        func timeLimit(for transcript: String) -> TimeInterval? { 10 }
    }

    func testCancellingEndsTheProcessorsWorkAtOnce() async {
        let processor = Endless()
        let task = Task { await polisher(processor).polish("hello there", staysOnPhone: false) }
        while !processor.hasStarted { try? await Task.sleep(nanoseconds: 5_000_000) }
        let start = Date()
        task.cancel()
        _ = await task.value
        XCTAssertTrue(processor.wasCancelled)
        XCTAssertLessThan(Date().timeIntervalSince(start), 2)
    }

    func testWordsThatStayAreMarkedForThePersonsProvider() async {
        for staysOnPhone in [true, false] {
            let cleaner = OwnKeyCleaner(local: DictationCleaner(style: .polished, languageCode: "en", cleanupLanguage: nil),
                                        send: { _, _, _ in throw OwnKeyConnectionError.unreachable }, warmUp: {}, onDevice: { $0 })
            cleaner.mayLeavePhone = { false } // whatever is set up in this simulator: nothing is sent
            _ = await polisher(cleaner).polish("send the slides", staysOnPhone: staysOnPhone)
            XCTAssertEqual(cleaner.staysOnPhone, staysOnPhone)
        }
    }

    func testASlowCleanupFallsBackAtItsLimit() async {
        let started = Date()
        let text = await KeyboardPipelinePolisher.run(Slow(), on: "hello")
        XCTAssertEqual(text, "fallback: hello")
        XCTAssertLessThan(Date().timeIntervalSince(started), 2)
    }
}

// MARK: - App-only stand-ins stay in step with the keyboard

final class OutsideDictationShimTests: XCTestCase {
    /// `Aere/OutsideDictationKeyboardShims.swift` copies `EmojiSuggester.curated` (SmartChips.swift) for the app target;
    /// the keyboard's table here must be the same entries.
    func testTheAppsEmojiTableMatchesTheKeyboards() throws {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        let shim = try String(contentsOf: root.appendingPathComponent("Aere/OutsideDictationKeyboardShims.swift"), encoding: .utf8)
        let pairs = try NSRegularExpression(pattern: #""([^"]+)": "([^"]+)""#)
        var table: [String: String] = [:]
        let range = NSRange(shim.startIndex..., in: shim)
        for match in pairs.matches(in: shim, range: range) {
            guard let key = Range(match.range(at: 1), in: shim), let value = Range(match.range(at: 2), in: shim) else { continue }
            table[String(shim[key])] = String(shim[value])
        }
        XCTAssertEqual(table, EmojiSuggester.curated)
    }
}
