import AVFAudio
import XCTest

// Dictation reliability (docs/research/dictation-reliability.md): held dictations and their Paste chip, Undo after
// ✕ on a long dictation, Voice Isolation's constraints and the Microphone choice.

// MARK: - The store

final class HeldDictationStoreTests: XCTestCase {
    private var defaults: UserDefaults!
    private let suite = "aere.tests.heldDictation"

    override func setUp() {
        super.setUp()
        defaults = UserDefaults(suiteName: suite)
        defaults.removePersistentDomain(forName: suite)
    }

    override func tearDown() {
        HeldDictationStore.removeAll(defaults: defaults)
        defaults.removePersistentDomain(forName: suite)
        super.tearDown()
    }

    private func recording(seconds: Double = 0.5) throws -> HeldRecording {
        guard let dir = HeldDictationStore.audioDirectory,
              let file = DictationRecordingFile(directory: dir, sampleRate: 16_000) else {
            throw XCTSkip("needs the App Group container (a signed simulator build)")
        }
        file.append(Data(count: Int(seconds * 16_000) * 2))
        file.close()
        return HeldRecording(fileName: file.fileName, duration: file.duration)
    }

    private func exists(_ name: String) -> Bool {
        guard let dir = HeldDictationStore.audioDirectory else { return false }
        return FileManager.default.fileExists(atPath: dir.appendingPathComponent(name).path)
    }

    func testAHeldDictationLastsItsLifetimeThenGoesWithItsRecording() throws {
        let rec = try recording()
        let made = Date(timeIntervalSince1970: 1_000_000)
        HeldDictationStore.hold(HeldDictation(source: .interruptedKeyboard, text: "", audioFileName: rec.fileName,
                                              duration: rec.duration, createdAt: made), defaults: defaults)
        let fresh = HeldDictationStore.current(defaults: defaults, now: made.addingTimeInterval(HeldDictationStore.lifetime - 1))
        XCTAssertNotNil(fresh)
        XCTAssertTrue(fresh?.needsTranscription ?? false)
        XCTAssertNil(HeldDictationStore.current(defaults: defaults, now: made.addingTimeInterval(HeldDictationStore.lifetime + 1)))
        XCTAssertFalse(exists(rec.fileName), "an expired dictation's recording is deleted")
        XCTAssertNil(HeldDictationStore.current(defaults: defaults, now: made), "and it is gone for good")
    }

    func testANewerDictationReplacesTheOlderAndClearOnlyTakesItsOwn() throws {
        let rec = try recording()
        let old = HeldDictation(source: .interruptedKeyboard, text: "", audioFileName: rec.fileName)
        HeldDictationStore.hold(old, defaults: defaults)
        let newer = HeldDictation(source: .app, text: "from the app")
        HeldDictationStore.hold(newer, defaults: defaults)
        XCTAssertFalse(exists(rec.fileName), "the older one's recording goes")
        HeldDictationStore.clear(id: old.id, defaults: defaults)
        XCTAssertEqual(HeldDictationStore.current(defaults: defaults)?.id, newer.id, "clearing an older id leaves the newer")
        HeldDictationStore.clear(id: newer.id, defaults: defaults)
        XCTAssertNil(HeldDictationStore.current(defaults: defaults))
    }

    func testResolveKeepsTheTextAndDeletesTheRecording() throws {
        let rec = try recording()
        let item = HeldDictation(source: .interruptedKeyboard, text: "", audioFileName: rec.fileName, fallbackText: "caption")
        HeldDictationStore.hold(item, defaults: defaults)
        HeldDictationStore.resolve(id: item.id, text: "the whole thing", defaults: defaults)
        let resolved = HeldDictationStore.current(defaults: defaults)
        XCTAssertEqual(resolved?.text, "the whole thing")
        XCTAssertNil(resolved?.audioFileName)
        XCTAssertFalse(resolved?.needsTranscription ?? true)
        XCTAssertFalse(exists(rec.fileName))
        HeldDictationStore.resolve(id: UUID(), text: "someone else's", defaults: defaults)
        XCTAssertEqual(HeldDictationStore.current(defaults: defaults)?.text, "the whole thing", "another id changes nothing")
    }

    func testRecordingsStayOutOfBackups() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("held-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true) // an older version made it
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = try XCTUnwrap(DictationRecordingFile(directory: folder, sampleRate: 16_000))
        file.close()
        let fresh = URL(fileURLWithPath: folder.path, isDirectory: true) // a URL caches what was set through it
        XCTAssertEqual(try fresh.resourceValues(forKeys: [.isExcludedFromBackupKey]).isExcludedFromBackup, true)
    }

    func testForgetLeavesTheRecordingForTheDictationStillWritingIt() throws {
        let rec = try recording()
        let item = HeldDictation(source: .interruptedKeyboard, text: "", audioFileName: rec.fileName)
        HeldDictationStore.hold(item, defaults: defaults)
        HeldDictationStore.forget(id: item.id, defaults: defaults)
        XCTAssertNil(HeldDictationStore.current(defaults: defaults))
        XCTAssertTrue(exists(rec.fileName))
        if let dir = HeldDictationStore.audioDirectory { try? FileManager.default.removeItem(at: dir.appendingPathComponent(rec.fileName)) }
    }

    @MainActor func testStrayRecordingsGoOnlyWhenOldAndUnheld() throws {
        let kept = try recording()
        let stray = try recording()
        let young = try recording()
        HeldDictationStore.hold(HeldDictation(source: .interruptedKeyboard, text: "", audioFileName: kept.fileName), defaults: defaults)
        let later = Date().addingTimeInterval(HeldDictationStore.strayAudioAge + 5)
        // `young` is touched "now" relative to the later clock: rewrite its date to just before `later`.
        if let dir = HeldDictationStore.audioDirectory {
            try FileManager.default.setAttributes([.modificationDate: later.addingTimeInterval(-1)],
                                                  ofItemAtPath: dir.appendingPathComponent(young.fileName).path)
        }
        let twoLanguage = try TwoLanguageDictation.writeWAV([0, 0.1, 0])
        HeldDictationStore.removeStrayAudio(defaults: defaults)
        XCTAssertTrue(FileManager.default.fileExists(atPath: twoLanguage.path), "still being read")
        HeldDictationStore.removeStrayAudio(defaults: defaults, now: later)
        XCTAssertFalse(FileManager.default.fileExists(atPath: twoLanguage.path), "two-language dictation's file too")
        XCTAssertFalse(exists(stray.fileName), "an old file no dictation names is deleted")
        XCTAssertTrue(exists(kept.fileName), "the held dictation's recording stays")
        // The held one is past its lifetime at `later` only if lifetime < strayAudioAge; it is still named until then.
        XCTAssertTrue(exists(young.fileName), "a young file may be a recording in progress")
        if let dir = HeldDictationStore.audioDirectory {
            try? FileManager.default.removeItem(at: dir.appendingPathComponent(young.fileName))
            try? FileManager.default.removeItem(at: dir.appendingPathComponent(kept.fileName))
        }
    }

    func testOlderItemsWithoutTheNewFieldStillDecode() throws {
        let json = #"{"id":"6E1D3A2C-9F0B-4C55-9D5E-6B1E2B3A4C5D","source":"app","text":"hi","createdAt":0}"#
        let item = try JSONDecoder().decode(HeldDictation.self, from: Data(json.utf8))
        XCTAssertEqual(item.text, "hi")
        XCTAssertNil(item.fallbackText)
    }
}

// MARK: - The recording file

final class DictationRecordingFileTests: XCTestCase {
    func testChunksBecomeAReadableWavCheckpointedAndClosed() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("held-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        let file = try XCTUnwrap(DictationRecordingFile(directory: dir, sampleRate: 48_000))
        let chunk = [Int16](repeating: 900, count: 2_048).withUnsafeBufferPointer { Data(buffer: $0) }
        for _ in 0..<10 { file.append(chunk) }
        file.checkpoint()
        let partial = try AVAudioFile(forReading: file.url)
        XCTAssertEqual(partial.length, 20_480, "a checkpoint makes what was heard so far readable")
        XCTAssertEqual(partial.fileFormat.sampleRate, 48_000)
        for _ in 0..<5 { file.append(chunk) }
        file.close()
        let whole = try AVAudioFile(forReading: file.url)
        XCTAssertEqual(whole.length, 30_720)
        XCTAssertEqual(file.duration, 30_720 / 48_000, accuracy: 0.001)
        XCTAssertEqual(try FileManager.default.attributesOfItem(atPath: file.url.path)[.size] as? Int,
                       DictationRecordingFile.headerSize + 61_440)
        file.delete()
        XCTAssertFalse(FileManager.default.fileExists(atPath: file.url.path))
    }

    func testTheHeaderIsAMonoSixteenBitPcmWav() {
        let header = DictationRecordingFile.header(sampleRate: 16_000, dataBytes: 3_200)
        XCTAssertEqual(header.count, 44)
        XCTAssertEqual(String(data: header.prefix(4), encoding: .ascii), "RIFF")
        XCTAssertEqual(String(data: header.subdata(in: 8..<12), encoding: .ascii), "WAVE")
        let u32 = { (o: Int) in header.subdata(in: o..<(o + 4)).withUnsafeBytes { $0.loadUnaligned(as: UInt32.self) } }
        XCTAssertEqual(u32(4), 36 + 3_200)
        XCTAssertEqual(u32(24), 16_000)
        XCTAssertEqual(u32(40), 3_200)
    }
}

// MARK: - The chip and the cancel Undo (pure rules)

final class HeldDictationChipRuleTests: XCTestCase {
    func testWhatTheBarOffers() {
        var ready = HeldDictation(source: .interruptedKeyboard, text: "call Sam", duration: 44.6)
        XCTAssertEqual(HeldDictationChip.offer(for: ready, isPrivate: false)?.phase, .ready)
        XCTAssertNil(HeldDictationChip.offer(for: ready, isPrivate: true), "never in a password field")
        XCTAssertNil(HeldDictationChip.offer(for: nil, isPrivate: false))
        ready.leftTheBar = true
        XCTAssertNil(HeldDictationChip.offer(for: ready, isPrivate: false), "it left the bar")
        XCTAssertEqual(HeldDictationChip.offer(for: ready, isPrivate: false, onBar: false)?.phase, .ready, "the menu has it")
        XCTAssertNil(HeldDictationChip.offer(for: ready, isPrivate: true, onBar: false), "the menu neither in a password field")
        let audio = HeldDictation(source: .interruptedKeyboard, text: "", audioFileName: "r.wav", duration: 5)
        XCTAssertEqual(HeldDictationChip.offer(for: audio, isPrivate: false)?.phase, .transcribing)
        let empty = HeldDictation(source: .app, text: "  ")
        XCTAssertNil(HeldDictationChip.offer(for: empty, isPrivate: false))
    }

    func testAnItemWrittenBeforeLeftTheBarStillDecodes() throws {
        let old = #"{"id":"6F9619FF-8B86-D011-B42D-00C04FC964FF","source":"app","text":"hi","createdAt":0}"#
        let item = try JSONDecoder().decode(HeldDictation.self, from: Data(old.utf8))
        XCTAssertNil(item.leftTheBar)
        XCTAssertNotNil(HeldDictationChip.offer(for: item, isPrivate: false))
    }

    func testTheChipsWords() {
        let stopped = HeldDictationChip(HeldDictation(source: .interruptedKeyboard, text: "x", duration: 44.6), phase: .ready)
        XCTAssertEqual(stopped.title, "Dictation stopped at 0:44")
        XCTAssertEqual(stopped.actionTitle, "Paste")
        let short = HeldDictationChip(HeldDictation(source: .interruptedKeyboard, text: "x", duration: 0.4), phase: .ready)
        XCTAssertEqual(short.title, "Dictation stopped")
        let app = HeldDictationChip(HeldDictation(source: .app, text: "from the app", duration: 12), phase: .ready)
        XCTAssertEqual(app.title, "Dictation from Aere", "the app's needs no stop time and assumes no recording")
        XCTAssertEqual(app.text, "from the app")
        let waiting = HeldDictationChip(HeldDictation(source: .interruptedKeyboard, text: "", audioFileName: "a", duration: 61), phase: .transcribing)
        XCTAssertEqual(waiting.title, "Dictation stopped at 1:01")
        XCTAssertEqual(waiting.actionTitle, "Transcribing…")
        XCTAssertEqual(waiting.text, "")
        XCTAssertEqual(HeldDictationChip.clock(3_725), "1:02:05")
        XCTAssertEqual(HeldDictationChip.clock(9.99), "0:09")
    }

    func testOnlyLongDictationsKeepUndo() {
        XCTAssertFalse(DictationCancelRestore.offersUndo(elapsed: 9.9, isPrivate: false), "short ones cancel as before")
        XCTAssertTrue(DictationCancelRestore.offersUndo(elapsed: DictationCancelRestore.longDictation, isPrivate: false))
        XCTAssertTrue(DictationCancelRestore.offersUndo(elapsed: 42, isPrivate: false))
        XCTAssertFalse(DictationCancelRestore.offersUndo(elapsed: 42, isPrivate: true), "nothing kept from a private field")
        XCTAssertFalse(DictationCancelRestore.offersUndo(elapsed: nil, isPrivate: false))
        XCTAssertEqual(DictationCancelRestore(generation: 1, seconds: 42.7).message, "Discarded 0:42")
    }
}

// MARK: - Voice Isolation and the Microphone choice

final class CaptureRequestTests: XCTestCase {
    func testOffAsksForExactlyWhatThePageAlwaysAskedFor() {
        let off = CaptureRequest(voiceIsolation: false, microphone: .system)
        XCTAssertEqual(off.audioConstraints, ["echoCancellation": false, "noiseSuppression": true, "autoGainControl": true])
        XCTAssertEqual(off, .standard)
        XCTAssertTrue(WebViewDictationEngine.captureHTML.contains(
            "audio: { echoCancellation: false, noiseSuppression: true, autoGainControl: true }, microphone: \"system\""),
            "the page's own default is the same")
    }

    func testOnAddsEchoCancellationAndNoiseSuppression() {
        let on = CaptureRequest(voiceIsolation: true, microphone: .builtIn)
        XCTAssertEqual(on.audioConstraints["echoCancellation"], true)
        XCTAssertEqual(on.audioConstraints["noiseSuppression"], true)
        let json = on.javaScriptArgument
        let object = try? JSONSerialization.jsonObject(with: Data(json.utf8)) as? [String: Any]
        XCTAssertEqual(object?["microphone"] as? String, "builtIn")
        XCTAssertEqual((object?["audio"] as? [String: Bool])?["echoCancellation"], true)
    }

    func testTheSettingsDefaults() {
        let isolation = AppGroupConfig.voiceIsolationEnabled
        let choice = AppGroupConfig.microphoneChoice
        defer {
            AppGroupConfig.voiceIsolationEnabled = isolation
            AppGroupConfig.microphoneChoice = choice
        }
        AppGroupConfig.defaults.removeObject(forKey: "dictation.voiceIsolation")
        AppGroupConfig.defaults.removeObject(forKey: "dictation.microphoneChoice")
        XCTAssertFalse(AppGroupConfig.voiceIsolationEnabled, "Voice Isolation is off by default")
        XCTAssertEqual(AppGroupConfig.microphoneChoice, .automatic)
        AppGroupConfig.microphoneChoice = .iPhone
        XCTAssertEqual(AppGroupConfig.microphoneChoice, .iPhone)
        AppGroupConfig.defaults.set("bluetooth", forKey: "dictation.microphoneChoice")
        XCTAssertEqual(AppGroupConfig.microphoneChoice, .automatic, "the old Bluetooth Too choice reads as Automatic")
        AppGroupConfig.defaults.removeObject(forKey: "dictation.microphoneChoice")
    }

    func testWhatTheKeyboardsPageAsksForPerChoiceAndRoute() {
        XCTAssertEqual(CaptureMicrophone.resolve(.automatic, outputs: [.builtInSpeaker]), .system,
                       "no headphones: WebKit's choice, exactly as before")
        XCTAssertEqual(CaptureMicrophone.resolve(.automatic, outputs: [.builtInReceiver]), .system)
        XCTAssertEqual(CaptureMicrophone.resolve(.automatic, outputs: []), .system)
        XCTAssertEqual(CaptureMicrophone.resolve(.automatic, outputs: [.bluetoothA2DP]), .system,
                       "AirPods keep their mic, so dictation works away from the iPhone")
        XCTAssertEqual(CaptureMicrophone.resolve(.automatic, outputs: [.bluetoothHFP]), .system)
        XCTAssertEqual(CaptureMicrophone.resolve(.automatic, outputs: [.bluetoothLE]), .system)
        XCTAssertEqual(CaptureMicrophone.resolve(.automatic, outputs: [.headphones]), .system, "a wired headset keeps its mic")
        XCTAssertEqual(CaptureMicrophone.resolve(.automatic, outputs: [.carAudio]), .system, "CarPlay keeps the car's")
        XCTAssertEqual(CaptureMicrophone.resolve(.automatic, outputs: [.usbAudio, .bluetoothA2DP]), .system)
        XCTAssertEqual(CaptureMicrophone.resolve(.iPhone, outputs: [.headphones]), .builtIn)
        XCTAssertEqual(CaptureMicrophone.resolve(.iPhone, outputs: []), .builtIn)
    }

    func testTheAppsRecorderPicksAnInputPerChoice() {
        let phone = Microphone(uid: "b", name: "iPhone Microphone", port: .builtInMic)
        let airpods = Microphone(uid: "a", name: "AirPods", port: .bluetoothHFP)
        let wired = Microphone(uid: "w", name: "Headset Microphone", port: .headsetMic)
        let car = Microphone(uid: "c", name: "CarPlay", port: .carAudio)
        XCTAssertEqual(MicrophoneRoute.capture(.automatic, from: [phone, airpods]), airpods)
        XCTAssertEqual(MicrophoneRoute.capture(.automatic, from: [phone, wired]), wired)
        XCTAssertEqual(MicrophoneRoute.capture(.automatic, from: [phone, car]), car)
        XCTAssertEqual(MicrophoneRoute.capture(.iPhone, from: [wired, phone]), phone)
        XCTAssertEqual(MicrophoneRoute.capture(.automatic, from: [airpods, wired]), wired, "a wired headset still comes first")
        XCTAssertTrue(MicrophoneChoice.automatic.allowsBluetooth)
        XCTAssertFalse(MicrophoneChoice.iPhone.allowsBluetooth)
        XCTAssertNil(MicrophoneRoute.capture(.iPhone, from: [airpods]))
        XCTAssertFalse(MicrophoneRoute.categoryOptions(allowingBluetooth: false).contains(.allowBluetoothHFP))
        XCTAssertTrue(MicrophoneRoute.categoryOptions(allowingBluetooth: true).contains(.allowBluetoothHFP))
        XCTAssertTrue(MicrophoneRoute.categoryOptions(allowingBluetooth: false).contains(.mixWithOthers))
        XCTAssertEqual(MicrophoneRoute.mode(voiceIsolation: true), .voiceChat)
        XCTAssertEqual(MicrophoneRoute.mode(voiceIsolation: false), .measurement)
    }
}

// MARK: - The keyboard: holding, the chip, Paste, Undo

/// A recognizer that returns what the test says it heard.
@MainActor
private final class HeldFakeBackend: SpeechRecognitionBackend {
    let name = "Fake"
    var onPartial: ((String) -> Void)?
    var heard = ""
    func append(_ buffer: AVAudioPCMBuffer) {}
    func finish(timeout: TimeInterval) async -> String { heard }
    func cancel() {}
    func hear(_ text: String) {
        heard = text
        onPartial?(text)
    }
}

/// Cleanup that marks what it touched.
private final class MarkingCleanup: DictationPostProcessor {
    func process(_ transcript: String) async throws -> String { transcript + " (cleaned)" }
    func fallback(for transcript: String) -> String { transcript }
    func immediateResult(for transcript: String) -> String? { transcript + " (cleaned)" }
}

@MainActor
final class HeldDictationFlowTests: XCTestCase {
    private var text = ""
    private var vm: KeyboardViewModel!
    private var backend: HeldFakeBackend!
    private var clock = Date(timeIntervalSince1970: 2_000_000_000)
    private var transcribed: [URL] = []
    private var transcriberAnswer = "remember the milk"

    override func setUp() async throws {
        try await super.setUp()
        guard HeldDictationStore.audioDirectory != nil else {
            throw XCTSkip("needs the App Group container (a signed simulator build)")
        }
        text = ""
        transcribed = []
        transcriberAnswer = "remember the milk"
        clock = Date()
        HeldDictationStore.removeAll()
        InProgressRecording.removeAll()
        AppGroupConfig.interruptedDictation = nil
        AppGroupConfig.defaults.removeObject(forKey: WebViewDictationEngine.syntheticTranscriptKey)
        vm = KeyboardViewModel()
        vm.insertTextHandler = { [unowned self] in self.text.append($0) }
        vm.deleteBackwardHandler = { [unowned self] in if !self.text.isEmpty { self.text.removeLast() } }
        vm.documentContextBeforeInputProvider = { [unowned self] in self.text }
        vm.documentContextAfterInputProvider = { "" }
        vm.hasTextProvider = { [unowned self] in !self.text.isEmpty }
        vm.postProcessorProvider = { nil }
        vm.hasFullAccess = true
        let backend = HeldFakeBackend()
        self.backend = backend
        vm.webViewEngine.makeBackend = { _ in backend }
        vm.dictationNow = { [unowned self] in self.clock }
        vm.transcribeHeldRecording = { [unowned self] url, _ in
            self.transcribed.append(url)
            return self.transcriberAnswer
        }
    }

    override func tearDown() async throws {
        if vm != nil, vm.state == .recording { vm.cancelDictation(offeringUndo: false) }
        vm?.dropCancelRestore()
        HeldDictationStore.removeAll()
        InProgressRecording.removeAll()
        if vm?.isIncognito == true { vm.keys.toggleIncognito() }
        try await super.tearDown()
    }

    private var engine: WebViewDictationEngine { vm.webViewEngine }

    private func speak(_ words: String, chunks: Int = 12) {
        backend.hear(words)
        for _ in 0..<chunks {
            engine.receivePCMForTesting([Int16](repeating: 1_200, count: 2_048), sampleRate: 48_000, decibels: -28)
        }
    }

    private func audioExists(_ item: HeldDictation?) -> Bool {
        guard let item, let url = HeldDictationStore.audioURL(of: item) else { return false }
        return FileManager.default.fileExists(atPath: url.path)
    }

    private func waitFor(_ timeout: TimeInterval = 3, _ check: () -> Bool) async {
        let deadline = Date().addingTimeInterval(timeout)
        while !check() && Date() < deadline { try? await Task.sleep(nanoseconds: 10_000_000) }
    }

    /// A held recording as a frozen keyboard leaves it: audio only.
    private func holdRecording(fallback: String? = nil, duration: TimeInterval = 44.2) throws -> HeldDictation {
        let dir = try XCTUnwrap(HeldDictationStore.audioDirectory)
        let file = try XCTUnwrap(DictationRecordingFile(directory: dir, sampleRate: 16_000))
        file.append(Data(count: 16_000))
        file.close()
        let item = HeldDictation(source: .interruptedKeyboard, text: "", audioFileName: file.fileName,
                                 duration: duration, fallbackText: fallback)
        HeldDictationStore.hold(item)
        return item
    }

    func testStoppedMidDictationTheRecordingIsHeldThenItsTextIsOffered() async throws {
        vm.startDictation()
        XCTAssertEqual(vm.state, .recording)
        speak("call the plumber tomorrow")
        clock = clock.addingTimeInterval(44)

        vm.interruptDictationForDisappearance()
        XCTAssertEqual(vm.state, .idle)
        XCTAssertEqual(text, "", "nothing goes into whatever field comes next")
        let held = try XCTUnwrap(HeldDictationStore.current())
        XCTAssertEqual(held.source, .interruptedKeyboard)
        XCTAssertNotNil(held.audioFileName, "the recording is kept first, in case iOS ends the keyboard")
        XCTAssertEqual(held.fallbackText, "call the plumber tomorrow")
        XCTAssertTrue(audioExists(held))

        // The quick finish lands while this process still runs: the text replaces the recording.
        await waitFor { HeldDictationStore.current()?.text.isEmpty == false }
        let finished = try XCTUnwrap(HeldDictationStore.current())
        XCTAssertEqual(finished.text, "call the plumber tomorrow")
        XCTAssertNil(finished.audioFileName)
        XCTAssertFalse(audioExists(held), "its recording is deleted")

        vm.offerInterruptedDictationIfAny()
        XCTAssertEqual(vm.heldChip?.phase, .ready)
        XCTAssertEqual(vm.heldChip?.title, "Dictation stopped", "under a second of test audio: no time shown")
        text = "Notes:"
        vm.pasteRecoverableDictation()
        XCTAssertEqual(text, "Notes: call the plumber tomorrow")
        XCTAssertNil(vm.heldChip)
        XCTAssertNil(HeldDictationStore.current(), "pasted once, then forgotten")
        XCTAssertTrue(transcribed.isEmpty, "nothing needed transcribing again")
    }

    func testARecordingOnlyIsTranscribedWhenTheChipComesThenPasted() async throws {
        let item = try holdRecording()
        vm.offerInterruptedDictationIfAny()
        XCTAssertEqual(vm.heldChip?.phase, .transcribing)
        XCTAssertEqual(vm.heldChip?.title, "Dictation stopped at 0:44")
        XCTAssertNil(vm.recoverableDictation, "nothing to paste yet")
        await waitFor { vm.heldChip?.phase == .ready }
        XCTAssertEqual(transcribed.count, 1)
        XCTAssertEqual(vm.recoverableDictation, "remember the milk")
        XCTAssertFalse(audioExists(item), "the recording goes once it's text")
        vm.postProcessorProvider = { MarkingCleanup() }
        vm.pasteRecoverableDictation()
        await waitFor { vm.state == .idle && !text.isEmpty }
        XCTAssertEqual(text, "Remember the milk (cleaned)", "the keyboard's own goes through the cleanup style")
    }

    func testAFailedTranscriptionFallsBackToTheCaptionOrLetsGo() async throws {
        transcriberAnswer = ""
        _ = try holdRecording(fallback: "what the caption showed")
        vm.offerInterruptedDictationIfAny()
        await waitFor { vm.heldChip?.phase == .ready }
        XCTAssertEqual(vm.recoverableDictation, "what the caption showed")

        HeldDictationStore.removeAll()
        let silent = try holdRecording()
        vm.offerInterruptedDictationIfAny()
        await waitFor { vm.heldChip == nil }
        XCTAssertNil(vm.heldChip, "nothing was heard: nothing to offer")
        XCTAssertNil(HeldDictationStore.current())
        XCTAssertFalse(audioExists(silent))
    }

    func testTheAppsDictationIsPastedAsItIs() {
        HeldDictationStore.hold(HeldDictation(source: .app, text: "Lunch at noon, see you there.", duration: 9))
        vm.postProcessorProvider = { MarkingCleanup() }
        vm.offerInterruptedDictationIfAny()
        XCTAssertEqual(vm.heldChip?.title, "Dictation from Aere")
        vm.pasteRecoverableDictation()
        XCTAssertEqual(text, "Lunch at noon, see you there.", "final text: no cleanup")
        XCTAssertNil(HeldDictationStore.current())
    }

    func testAnOpenKeyboardNeverPastesAnOlderAppDictationAfterANewerOneArrives() {
        var now = Date()
        vm.dictationNow = { now }
        let older = HeldDictation(source: .app, text: "First old message.", createdAt: now)
        HeldDictationStore.hold(older)
        vm.offerInterruptedDictationIfAny()
        XCTAssertEqual(vm.heldChip?.text, "First old message.")

        now += 5
        let newer = HeldDictation(source: .app, text: "Second newer message.", createdAt: now)
        HeldDictationStore.hold(newer)

        // Tapping Paste on the open keyboard's stale chip refreshes to the newer item instead of pasting the old one.
        vm.pasteRecoverableDictation()
        XCTAssertEqual(text, "", "must not paste the older dictation")
        XCTAssertEqual(vm.heldChip?.id, newer.id)
        XCTAssertEqual(vm.heldChip?.text, "Second newer message.")
        XCTAssertEqual(vm.heldRecovery.barChipShownAt, now, "replacement resets the seen clock")

        vm.pasteRecoverableDictation()
        XCTAssertEqual(text, "Second newer message.")
        XCTAssertNil(HeldDictationStore.current())
    }

    func testAnOpenKeyboardDropsStaleAppChipWhenClearedOrExpired() {
        var now = Date()
        vm.dictationNow = { now }
        let older = HeldDictation(source: .app, text: "Should vanish.", createdAt: now)
        HeldDictationStore.hold(older)
        vm.offerInterruptedDictationIfAny()
        XCTAssertEqual(vm.heldChip?.id, older.id)

        // Cleared externally (e.g. a newer private Dictate Anywhere or another keyboard).
        HeldDictationStore.clear(id: older.id)
        vm.pasteRecoverableDictation()
        XCTAssertEqual(text, "")
        XCTAssertNil(vm.heldChip)
        XCTAssertNil(vm.heldMenuChip)

        // Opening the ••• menu also syncs against a newer replacement.
        let menuOld = HeldDictation(source: .app, text: "Old menu item.", createdAt: now)
        HeldDictationStore.hold(menuOld)
        vm.offerInterruptedDictationIfAny()
        vm.moveHeldDictationToMenu()
        XCTAssertNil(vm.heldChip)
        XCTAssertEqual(vm.heldMenuChip?.id, menuOld.id)

        now += 5
        let menuNew = HeldDictation(source: .app, text: "New menu item.", createdAt: now)
        HeldDictationStore.hold(menuNew)
        vm.toggleBarMenu()
        XCTAssertEqual(vm.heldMenuChip?.id, menuNew.id)
        XCTAssertEqual(vm.heldMenuChip?.text, "New menu item.")

        // Expired while the keyboard stayed open.
        now += HeldDictationStore.lifetime + 1
        vm.pasteRecoverableDictation()
        XCTAssertEqual(text, "")
        XCTAssertNil(vm.heldChip)
        XCTAssertNil(vm.heldMenuChip)
    }

    func testHoldingAnOlderDictationKeepsTheNewerRecording() throws {
        var newer = try holdRecording()
        let staleSeq = HeldDictationStore.nextSequence()
        let newerSeq = HeldDictationStore.nextSequence()
        newer.sequence = newerSeq
        XCTAssertTrue(HeldDictationStore.hold(newer))

        let older = HeldDictation(source: .app, text: "late old note",
                                  createdAt: newer.createdAt.addingTimeInterval(30), sequence: staleSeq)
        XCTAssertFalse(HeldDictationStore.hold(older))
        XCTAssertEqual(HeldDictationStore.current()?.id, newer.id)
        XCTAssertTrue(audioExists(newer), "newer recording must not be deleted")

        // A backwards clock step with a higher sequence still replaces cleanly.
        let freshAfterClockStep = HeldDictation(source: .app, text: "newer despite clock",
                                                createdAt: newer.createdAt.addingTimeInterval(-60),
                                                sequence: HeldDictationStore.nextSequence())
        XCTAssertTrue(HeldDictationStore.hold(freshAfterClockStep))
        XCTAssertEqual(HeldDictationStore.current(now: freshAfterClockStep.createdAt)?.id, freshAfterClockStep.id)
    }

    /// Owner, 2026-11-29: the chip stayed in the way of the suggestions. It's offered when the keyboard comes; the
    /// first input moves it to the ••• menu for good.
    func testTheChipStepsAsideAtTheFirstInputAndTheMenuKeepsIt() throws {
        HeldDictationStore.hold(HeldDictation(source: .app, text: "Lunch at noon.", duration: 4))
        vm.offerInterruptedDictationIfAny()
        XCTAssertNotNil(vm.heldChip, "on the bar when the keyboard comes")
        XCTAssertTrue(vm.moreMenuEntries().contains { $0.id == "held.pasteDictation" })
        vm.handleCharacterTap("h")
        XCTAssertNil(vm.heldChip, "typing moves it off the bar")
        vm.offerInterruptedDictationIfAny() // the next keyboard
        XCTAssertNil(vm.heldChip, "and it doesn't come back")
        XCTAssertEqual(HeldDictationStore.current()?.leftTheBar, true)
        XCTAssertEqual(vm.heldMenuChip?.phase, .ready)

        text = "Ok."
        let entry = try XCTUnwrap(vm.moreMenuEntries().first { $0.id == "held.pasteDictation" })
        XCTAssertTrue(entry.isEnabled)
        entry.perform()
        XCTAssertTrue(text.hasSuffix("Lunch at noon."), "pasted from the menu, got '\(text)'")
        XCTAssertNil(HeldDictationStore.current(), "pasted once, then forgotten")
        XCTAssertFalse(vm.moreMenuEntries().contains { $0.id == "held.pasteDictation" })
    }

    func testAChipSeenForAMomentGoesToTheMenuButAFlickerDoesnt() {
        var now = Date()
        vm.dictationNow = { now }
        HeldDictationStore.hold(HeldDictation(source: .app, text: "Lunch at noon.", createdAt: now))
        vm.offerInterruptedDictationIfAny()
        now += 0.5
        vm.heldDictationKeyboardWillDisappear()
        vm.offerInterruptedDictationIfAny()
        XCTAssertNotNil(vm.heldChip, "a presentation that flickers doesn't count")
        now += 3
        vm.heldDictationKeyboardWillDisappear()
        vm.offerInterruptedDictationIfAny()
        XCTAssertNil(vm.heldChip, "seen: the next keyboard leaves it to the menu")
        XCTAssertNotNil(vm.heldMenuChip)
    }

    /// iOS often ends a keyboard without `viewWillDisappear` (its app quit or killed): a chip up for 2 s counts as
    /// seen anyway, stays for this appearance, and the next keyboard leaves it to the menu.
    func testAChipUpForTwoSecondsIsSeenEvenIfTheKeyboardIsEndedWithoutAWord() async {
        HeldDictationStore.hold(HeldDictation(source: .app, text: "Lunch at noon."))
        vm.offerInterruptedDictationIfAny()
        XCTAssertNotNil(vm.heldChip)
        XCTAssertNotEqual(HeldDictationStore.current()?.leftTheBar, true, "not seen yet")
        try? await Task.sleep(nanoseconds: UInt64((KeyboardViewModel.heldChipSeenAfter + 0.5) * 1_000_000_000))
        XCTAssertNotNil(vm.heldChip, "still up in this appearance")
        XCTAssertEqual(HeldDictationStore.current()?.leftTheBar, true, "the next keyboard leaves it to the menu")
        // The next keyboard (iOS ended this one without viewWillDisappear).
        vm.refreshState(hasFullAccess: true, needsInputModeSwitchKey: false, traits: FieldTraits())
        vm.offerInterruptedDictationIfAny()
        XCTAssertNil(vm.heldChip)
        XCTAssertNotNil(vm.heldMenuChip)
    }

    func testANewDictationMovesTheChipToTheMenu() {
        HeldDictationStore.hold(HeldDictation(source: .app, text: "Lunch at noon."))
        vm.offerInterruptedDictationIfAny()
        XCTAssertNotNil(vm.heldChip)
        vm.moveHeldDictationToMenu()
        vm.offerInterruptedDictationIfAny()
        XCTAssertNil(vm.heldChip)
        XCTAssertNotNil(vm.heldMenuChip)
    }

    func testDismissForgetsItAndDeletesTheRecording() throws {
        let item = try holdRecording(fallback: "x")
        HeldDictationStore.resolve(id: item.id, text: "keep me")
        vm.offerInterruptedDictationIfAny()
        XCTAssertNotNil(vm.heldChip)
        vm.dismissHeldDictation()
        XCTAssertNil(vm.heldChip)
        XCTAssertNil(HeldDictationStore.current())
        vm.offerInterruptedDictationIfAny()
        XCTAssertNil(vm.heldChip)

        let audio = try holdRecording()
        vm.transcribeHeldRecording = { _, _ in try? await Task.sleep(nanoseconds: 2_000_000_000); return "late" }
        vm.offerInterruptedDictationIfAny()
        vm.dismissHeldDictation()
        XCTAssertFalse(audioExists(audio), "dismissed while transcribing: the recording goes too")
    }

    func testNeverHeldFromAPrivateFieldOrIncognito() {
        vm.refreshState(hasFullAccess: true, needsInputModeSwitchKey: false, traits: FieldTraits(isSecureTextEntry: true))
        vm.startDictation()
        XCTAssertEqual(vm.state, .idle, "no dictation in a password field at all")

        vm.refreshState(hasFullAccess: true, needsInputModeSwitchKey: false, traits: FieldTraits())
        vm.keys.toggleIncognito()
        XCTAssertTrue(vm.isIncognito)
        vm.startDictation()
        XCTAssertFalse(engine.recordsForRecovery, "no recording kept while Incognito is on")
        speak("a private thought")
        vm.interruptDictationForDisappearance()
        XCTAssertNil(HeldDictationStore.current(), "nothing held from Incognito")
        vm.keys.toggleIncognito()
    }

    private func holdADictation(privateForAMoment: Bool) throws -> HeldDictation {
        vm.refreshState(hasFullAccess: true, needsInputModeSwitchKey: false, traits: FieldTraits())
        vm.startDictation()
        speak("call the plumber tomorrow")
        vm.checkpointDictation()
        XCTAssertEqual(try XCTUnwrap(InProgressRecording.load()).mayLeavePhone, true)
        if privateForAMoment {
            vm.keys.toggleIncognito()
            XCTAssertEqual(try XCTUnwrap(InProgressRecording.load()).mayLeavePhone, false, "at once: iOS may end the keyboard now")
            vm.keys.toggleIncognito()
        }
        vm.interruptDictationForDisappearance()
        return try XCTUnwrap(HeldDictationStore.current())
    }

    func testAHeldDictationMayGoToThePersonsProvider() throws {
        XCTAssertEqual(try holdADictation(privateForAMoment: false).mayLeavePhone, true)
    }

    /// Public again when the keyboard goes: kept, but only for this iPhone.
    func testAHeldDictationRemembersThatItWasPrivate() throws {
        XCTAssertEqual(try holdADictation(privateForAMoment: true).mayLeavePhone, false)
    }

    /// iOS can report a field without settings while the keyboard goes away: that is no password field.
    func testABlankReadingAtTheEndDoesNotDropTheDictation() {
        vm.startDictation()
        speak("remember the milk")
        vm.handleTextDidChange(traits: FieldTraits(keyboardAppearance: .default))
        vm.interruptDictationForDisappearance()
        XCTAssertNotNil(HeldDictationStore.current())
    }

    func testNeverHeldFromAFieldThatWasBlankAtTheStart() {
        vm.refreshState(hasFullAccess: true, needsInputModeSwitchKey: false, traits: FieldTraits(keyboardAppearance: .default))
        vm.startDictation()
        XCTAssertEqual(vm.state, .recording, "dictation works there")
        XCTAssertFalse(engine.recordsForRecovery)
        speak("maybe a password")
        vm.interruptDictationForDisappearance()
        XCTAssertNil(HeldDictationStore.current())
    }

    private func recordingURL(_ record: InProgressRecording?) -> URL? {
        guard let record, let dir = HeldDictationStore.audioDirectory else { return nil }
        return dir.appendingPathComponent(record.fileName)
    }

    func testCheckpointsKeepTheRecordingReadableWhileItGoesOn() async throws {
        HeldDictationStore.hold(HeldDictation(source: .app, text: "from the app"))
        vm.startDictation()
        speak("first half")
        vm.checkpointDictation() // the host resigned active, or the watch's 5 s
        let record = try XCTUnwrap(InProgressRecording.load())
        let url = try XCTUnwrap(recordingURL(record))
        XCTAssertGreaterThan(try AVAudioFile(forReading: url).length, 0, "the header is written: readable as it stands")
        XCTAssertEqual(record.fallbackText, "first half")
        XCTAssertEqual(HeldDictationStore.current()?.text, "from the app", "a dictation in progress replaces no held one")
        XCTAssertEqual(vm.state, .recording, "recording goes on")

        vm.hostDidBecomeActive()
        XCTAssertNotNil(InProgressRecording.load())
        vm.offerInterruptedDictationIfAny()
        XCTAssertNotNil(InProgressRecording.load(), "not taken over while this keyboard is still writing it")
        speak("first half second half")
        vm.confirmDictation()
        await waitFor { vm.state == .idle }
        XCTAssertEqual(text, "First half second half")
        XCTAssertNil(InProgressRecording.load(), "the text is in: the record goes")
        XCTAssertFalse(FileManager.default.fileExists(atPath: url.path), "and its recording")
        XCTAssertEqual(HeldDictationStore.current()?.text, "from the app")
    }

    func testTheWatchCheckpointsEveryFewSecondsAndNoticesAFrozenKeyboard() async throws {
        vm.startDictation()
        speak("said before the lock")
        clock = clock.addingTimeInterval(2)
        vm.heldWatchTick()
        XCTAssertNil(InProgressRecording.load(), "no checkpoint yet")
        clock = clock.addingTimeInterval(3.5)
        vm.heldWatchTick()
        XCTAssertNotNil(InProgressRecording.load(), "a checkpoint after 5 s")

        clock = clock.addingTimeInterval(40) // iOS froze the keyboard; it thaws back in its field
        vm.heldWatchTick()
        XCTAssertEqual(vm.state, .idle, "the dictation stops")
        XCTAssertNil(InProgressRecording.load())
        XCTAssertNotNil(vm.heldChip, "and the chip offers it at once")
        await waitFor { vm.heldChip?.phase == .ready }
        XCTAssertEqual(vm.recoverableDictation, "said before the lock")
        XCTAssertEqual(text, "", "nothing went in by itself")
    }

    func testARecordingAnEndedKeyboardLeftIsTakenOverAndTranscribed() async throws {
        let dir = try XCTUnwrap(HeldDictationStore.audioDirectory)
        let file = try XCTUnwrap(DictationRecordingFile(directory: dir, sampleRate: 16_000))
        file.append(Data(count: 32_000))
        file.checkpoint() // iOS ended that keyboard after a checkpoint; the file was never closed
        let record = InProgressRecording(id: UUID(), fileName: file.fileName, duration: 1, fallbackText: "caption", at: clock)
        record.save()
        vm.offerInterruptedDictationIfAny()
        XCTAssertNil(InProgressRecording.load(), "taken over")
        XCTAssertEqual(vm.heldChip?.phase, .transcribing)
        XCTAssertEqual(HeldDictationStore.current()?.id, record.id)
        await waitFor { vm.heldChip?.phase == .ready }
        XCTAssertEqual(vm.recoverableDictation, "remember the milk")
        XCTAssertEqual(transcribed.count, 1)

        let stale = InProgressRecording(id: UUID(), fileName: "missing.wav", duration: 3, at: clock)
        stale.save()
        HeldDictationStore.removeAll()
        vm.offerInterruptedDictationIfAny()
        XCTAssertNil(InProgressRecording.load())
        XCTAssertNil(HeldDictationStore.current(), "a record whose file is gone is dropped")
    }

    func testAMemoryWarningMidDictationFinishesItAndLetsTheRecordGo() async throws {
        vm.startDictation()
        speak("before iOS runs out")
        vm.dictationMemoryWarning()
        XCTAssertEqual(vm.state, .transcribing)
        XCTAssertNotNil(InProgressRecording.load(), "checkpointed in case iOS ends the keyboard now")
        await waitFor { vm.state == .idle }
        XCTAssertEqual(text, "Before iOS runs out")
        XCTAssertNil(InProgressRecording.load(), "inserted: nothing left to take over")
        XCTAssertNil(HeldDictationStore.current())
    }

    func testStoppedWhileTranscribingTheTranscriptGoesToTheHold() async throws {
        vm.startDictation()
        speak("almost done")
        vm.confirmDictation()
        XCTAssertEqual(vm.state, .transcribing)
        vm.interruptDictationForDisappearance()
        XCTAssertEqual(vm.state, .idle)
        await waitFor { HeldDictationStore.current()?.text == "almost done" }
        XCTAssertEqual(HeldDictationStore.current()?.text, "almost done")
        XCTAssertEqual(text, "", "not inserted into the field the keyboard left")
    }

    // MARK: ✕ and Undo

    func testAShortDictationCancelsAsBefore() {
        vm.startDictation()
        speak("never mind")
        clock = clock.addingTimeInterval(4)
        vm.cancelDictation()
        XCTAssertEqual(vm.state, .idle)
        XCTAssertNil(vm.barNotice, "no Undo for a short one")
    }

    func testUndoPutsBackALongDictationThatXCancelled() async throws {
        vm.startDictation()
        speak("a long thought about the trip")
        vm.checkpointDictation()
        clock = clock.addingTimeInterval(42)
        vm.cancelDictation()
        XCTAssertNil(InProgressRecording.load(), "cancelled: no keyboard takes its recording over later")
        XCTAssertEqual(vm.state, .idle, "the bar is back at once")
        XCTAssertEqual(vm.barNotice?.message, "Discarded 0:42")
        XCTAssertEqual(vm.barNotice?.actionTitle, "Undo")
        XCTAssertEqual(text, "")
        vm.performBarNoticeAction()
        await waitFor { !text.isEmpty }
        XCTAssertEqual(text, "A long thought about the trip")
        XCTAssertEqual(vm.state, .idle)
    }

    func testUndoWhileTranscribingRestoresWhatTheCheckmarkWasFinishing() async throws {
        vm.startDictation()
        speak("finish this one")
        clock = clock.addingTimeInterval(15)
        vm.confirmDictation()
        vm.cancelDictation()
        XCTAssertEqual(vm.barNotice?.message, "Discarded 0:15")
        await waitFor(1) { false }
        XCTAssertEqual(text, "", "cancelled: not inserted by itself")
        vm.performBarNoticeAction()
        await waitFor { !text.isEmpty }
        XCTAssertEqual(text, "Finish this one")
    }

    /// While a lesson listens, Undo after ✕ and the Paste chip tell it so (the "Never lose a dictation" and
    /// "Dictate anywhere" lessons), through the real Darwin channel in this process.
    func testUndoAndPasteTellALessonListening() async throws {
        var heard: [KeyboardEvent] = []
        let observer = KeyboardEventChannel.Observer { heard.append($0) }
        KeyboardEventChannel.startListening()
        KeyboardEventChannel.announceListening()
        await waitFor { KeyboardEventChannel.isListening }
        try XCTSkipUnless(KeyboardEventChannel.isListening, "the Darwin notice didn't arrive")
        defer {
            KeyboardEventChannel.announceStopped()
            withExtendedLifetime(observer) {}
        }

        vm.startDictation()
        speak("a long thought about the trip")
        clock = clock.addingTimeInterval(42)
        vm.cancelDictation()
        vm.performBarNoticeAction()
        await waitFor { !text.isEmpty && heard.contains(.dictationInserted) }
        let undo = LessonObservation(text: text, starterText: "", events: heard, channelReady: true)
        XCTAssertTrue(heard.contains(.cancelledDictationRestored), "\(heard)")
        XCTAssertTrue(LessonCatalog.neverLoseDictation.succeeded(undo), "\(heard)")
        XCTAssertFalse(LessonCatalog.dictateAnywhere.succeeded(undo))

        heard = []
        text = ""
        HeldDictationStore.hold(HeldDictation(source: .app, text: "Lunch at noon.", duration: 4))
        vm.offerInterruptedDictationIfAny()
        vm.pasteRecoverableDictation()
        await waitFor { heard.contains(.appDictationPasted) && heard.contains(.dictationInserted) }
        XCTAssertTrue(LessonCatalog.dictateAnywhere.succeeded(
            LessonObservation(text: text, starterText: "", events: heard, channelReady: true)), "\(heard)")

        KeyboardEventChannel.announceStopped()
        await waitFor { !KeyboardEventChannel.isListening }
        XCTAssertFalse(KeyboardEventChannel.isListening)
    }

    func testTypingEndsTheUndo() {
        vm.startDictation()
        speak("drop it")
        clock = clock.addingTimeInterval(20)
        vm.cancelDictation()
        XCTAssertNotNil(vm.barNotice)
        vm.dismissCleanupUndo() // typing
        XCTAssertNil(vm.barNotice)
        vm.performBarNoticeAction()
        XCTAssertEqual(text, "")
    }

    func testTheCaptureFollowsTheSettings() {
        let isolation = AppGroupConfig.voiceIsolationEnabled
        let choice = AppGroupConfig.microphoneChoice
        defer {
            AppGroupConfig.voiceIsolationEnabled = isolation
            AppGroupConfig.microphoneChoice = choice
        }
        AppGroupConfig.voiceIsolationEnabled = true
        AppGroupConfig.microphoneChoice = .iPhone
        vm.startDictation()
        XCTAssertEqual(engine.captureRequest, CaptureRequest(voiceIsolation: true, microphone: .builtIn))
        vm.cancelDictation()
        AppGroupConfig.voiceIsolationEnabled = false
        AppGroupConfig.microphoneChoice = .automatic
        vm.startDictation()
        XCTAssertEqual(engine.captureRequest.audioConstraints, CaptureRequest.standard.audioConstraints)
        vm.cancelDictation()
    }
}
