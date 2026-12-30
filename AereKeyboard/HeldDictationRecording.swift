import AVFAudio
import Foundation
import os

// Keeping a dictation the keyboard was stopped in the middle of (the screen locked, another app came forward, the
// keyboard was dismissed or frozen). The idea is Hex's (https://github.com/anomalyco/hex, MIT):
// `ios/HEXShared/KeyboardInterruptedRecording.swift` and how `ios/HEXKeyboard/KeyboardLocalDictation.swift` holds and
// re-transcribes a recording. See docs/research/dictation-reliability.md.

/// A dictation's audio, written to a WAV file in `HeldDictationStore.audioDirectory` as it is heard: 16-bit mono PCM
/// at the capture page's rate, about 96 KB a second at 48 kHz. Appends are cheap (one write per page chunk, on a
/// utility queue), nothing is kept in memory, and the WAV header is patched at a checkpoint and at the close, so a
/// keyboard that iOS freezes or ends afterwards leaves a file any later keyboard (or the app) can read.
/// Deleted when the dictation ends normally (✓ inserted it, ✕ dropped it), and never part of an iPhone backup.
final class DictationRecordingFile: @unchecked Sendable {
    static let headerSize = 44

    let url: URL
    let sampleRate: Double
    /// Bytes of PCM appended so far (main thread).
    private(set) var appendedBytes = 0
    private let handle: FileHandle
    private let queue = DispatchQueue(label: "com.sanskarthapa.aere.keyboard.recording", qos: .utility)
    /// On `queue`.
    private var writtenBytes = 0
    private var closed = false

    var fileName: String { url.lastPathComponent }
    var duration: TimeInterval { Double(appendedBytes / 2) / max(1, sampleRate) }

    /// A new, empty recording in `directory`; nil if it can't be written there.
    init?(directory: URL, sampleRate: Double) {
        let url = directory.appendingPathComponent("recording-\(UUID().uuidString).wav")
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            var folder = directory, values = URLResourceValues()
            values.isExcludedFromBackup = true // with everything in it, also what an older version left
            try folder.setResourceValues(values)
            guard FileManager.default.createFile(atPath: url.path, contents: Self.header(sampleRate: sampleRate, dataBytes: 0)) else {
                return nil
            }
            handle = try FileHandle(forWritingTo: url)
            try handle.seekToEnd()
        } catch {
            AppGroupConfig.appendLog("HeldDictation", "Can't record to a file: \(error.localizedDescription)")
            return nil
        }
        self.url = url
        self.sampleRate = sampleRate
    }

    /// Appends one chunk of 16-bit PCM (the page's, at `sampleRate`).
    func append(_ data: Data) {
        guard !data.isEmpty else { return }
        appendedBytes += data.count
        queue.async { [self] in
            guard !closed else { return }
            do {
                try handle.write(contentsOf: data)
                writtenBytes += data.count
            } catch {
                closed = true
                AppGroupConfig.appendLog("HeldDictation", "Recording write failed: \(error.localizedDescription)")
            }
        }
    }

    /// Writes the header for everything appended so far, and keeps recording.
    func checkpoint() {
        queue.sync { patchHeader() }
    }

    /// Writes the header and closes the file (it stays on disk).
    func close() {
        queue.sync {
            guard !closed else { return }
            patchHeader()
            try? handle.synchronize()
            try? handle.close()
            closed = true
        }
    }

    /// Closes the file and deletes it.
    func delete() {
        close()
        try? FileManager.default.removeItem(at: url)
    }

    /// On `queue`.
    private func patchHeader() {
        guard !closed else { return }
        do {
            try handle.seek(toOffset: 0)
            try handle.write(contentsOf: Self.header(sampleRate: sampleRate, dataBytes: writtenBytes))
            try handle.seekToEnd()
        } catch {
            AppGroupConfig.appendLog("HeldDictation", "Recording header failed: \(error.localizedDescription)")
        }
    }

    /// A 44-byte PCM WAV header: mono, 16-bit, `sampleRate`, `dataBytes` of samples.
    static func header(sampleRate: Double, dataBytes: Int) -> Data {
        var data = Data(capacity: headerSize)
        func u32(_ v: UInt32) { withUnsafeBytes(of: v.littleEndian) { data.append(contentsOf: $0) } }
        func u16(_ v: UInt16) { withUnsafeBytes(of: v.littleEndian) { data.append(contentsOf: $0) } }
        let rate = UInt32(max(1, sampleRate.rounded()))
        let size = UInt32(clamping: dataBytes)
        data.append(contentsOf: Array("RIFF".utf8)); u32(36 &+ size)
        data.append(contentsOf: Array("WAVE".utf8))
        data.append(contentsOf: Array("fmt ".utf8)); u32(16); u16(1); u16(1); u32(rate); u32(rate * 2); u16(2); u16(16)
        data.append(contentsOf: Array("data".utf8)); u32(size)
        return data
    }
}

/// A recording the engine handed over (its file closed or checkpointed), for `HeldDictation`.
struct HeldRecording: Equatable {
    let fileName: String
    let duration: TimeInterval
}

// MARK: - The recording of a dictation in progress

/// The dictation being recorded now, written every few seconds while it records (`checkpointDictation`): its file
/// (with the header written up to then) and what the caption showed. iOS can freeze a keyboard mid-dictation without
/// a word (the screen locking, the host going to the background: no `viewWillDisappear`, no notification, in the
/// simulator) and end it while frozen. The next keyboard that finds this record while not recording it itself takes
/// it as a held dictation (`HeldDictation`) and transcribes it. Kept apart from `HeldDictationStore`, so a dictation in
/// progress never replaces a held one (the app's, say) until it is really cut short. After Hex's
/// `KeyboardInterruptedRecording`.
struct InProgressRecording: Codable, Equatable {
    var id: UUID
    var fileName: String
    /// Seconds of audio in the file as of the last checkpoint.
    var duration: TimeInterval
    var fallbackText: String?
    /// Said before the recording began and not in the field (`HeldDictation.leadingText`).
    var leadingText: String?
    var at: Date
    /// `HeldDictation.mayLeavePhone`.
    var mayLeavePhone: Bool?

    private static let key = "dictation.recordingInProgress"

    static func load(defaults: UserDefaults = AppGroupConfig.defaults) -> InProgressRecording? {
        guard let data = defaults.data(forKey: key) else { return nil }
        return try? JSONDecoder().decode(InProgressRecording.self, from: data)
    }

    func save(defaults: UserDefaults = AppGroupConfig.defaults) {
        if let data = try? JSONEncoder().encode(self) { defaults.set(data, forKey: Self.key) }
    }

    /// Forgets `id`'s record (its file is the caller's business); another dictation's is left.
    static func clear(id: UUID, defaults: UserDefaults = AppGroupConfig.defaults) {
        guard load(defaults: defaults)?.id == id else { return }
        defaults.removeObject(forKey: key)
    }

    static func removeAll(defaults: UserDefaults = AppGroupConfig.defaults) {
        defaults.removeObject(forKey: key)
    }

    /// The dictation became private after its last checkpoint.
    static func keepOnPhone(id: UUID, defaults: UserDefaults = AppGroupConfig.defaults) {
        guard var record = load(defaults: defaults), record.id == id, record.mayLeavePhone != false else { return }
        record.mayLeavePhone = false
        record.save(defaults: defaults)
    }

    /// Takes over a record no live dictation is writing (`activeFileName`: this process's recording now, if any): it
    /// becomes a held dictation to transcribe. Returns whether one was taken. A record past the held lifetime, or
    /// whose file is gone, is dropped.
    @discardableResult
    static func adoptOrphan(activeFileName: String?, defaults: UserDefaults = AppGroupConfig.defaults,
                            now: Date = Date()) -> Bool {
        guard let record = load(defaults: defaults), record.fileName != activeFileName else { return false }
        defaults.removeObject(forKey: key)
        guard let dir = HeldDictationStore.audioDirectory else { return false }
        let url = dir.appendingPathComponent(record.fileName)
        guard now.timeIntervalSince(record.at) <= HeldDictationStore.lifetime, record.duration > 0,
              FileManager.default.fileExists(atPath: url.path) else {
            try? FileManager.default.removeItem(at: url)
            return false
        }
        HeldDictationStore.hold(HeldDictation(id: record.id, source: .interruptedKeyboard, text: "",
                                              audioFileName: record.fileName, duration: record.duration,
                                              createdAt: record.at, fallbackText: record.fallbackText,
                                              leadingText: record.leadingText, mayLeavePhone: record.mayLeavePhone),
                                defaults: defaults)
        AppGroupConfig.appendLog("HeldDictation", String(format: "Took over a recording a stopped keyboard left (%.1f s)",
                                                         record.duration))
        return true
    }
}

// MARK: - Store additions for the keyboard

extension HeldDictationStore {
    /// Files in `audioDirectory` this old that no held dictation names are left from a keyboard iOS ended
    /// mid-dictation before it could hold them: deleted when a keyboard appears.
    static let strayAudioAge: TimeInterval = 10 * 60

    /// Deletes recordings no held dictation names (a keyboard ended before holding, or before deleting its own).
    /// A file younger than `strayAudioAge` may be another keyboard's recording in progress, and is left.
    static func removeStrayAudio(defaults: UserDefaults = AppGroupConfig.defaults, now: Date = Date()) {
        let temporary = (try? FileManager.default.contentsOfDirectory(at: FileManager.default.temporaryDirectory,
                                                                      includingPropertiesForKeys: [.contentModificationDateKey])) ?? []
        removeOld(temporary.filter { $0.lastPathComponent.hasPrefix(TwoLanguageDictation.filePrefix) }, now: now)
        guard let dir = audioDirectory,
              let files = try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: [.contentModificationDateKey])
        else { return }
        let kept: Set<String?> = [current(defaults: defaults, now: now)?.audioFileName,
                                  InProgressRecording.load(defaults: defaults)?.fileName]
        removeOld(files.filter { !kept.contains($0.lastPathComponent) }, now: now)
    }

    private static func removeOld(_ files: [URL], now: Date) {
        for file in files {
            let modified = (try? file.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate ?? .distantPast
            if now.timeIntervalSince(modified) > strayAudioAge {
                try? FileManager.default.removeItem(at: file)
            }
        }
    }

    /// The URL of `item`'s recording, if it has one.
    static func audioURL(of item: HeldDictation) -> URL? {
        guard let name = item.audioFileName else { return nil }
        return audioDirectory?.appendingPathComponent(name)
    }
}

// MARK: - Transcribing a held recording

/// Transcribes a held recording with the keyboard's own engines, the same way a live dictation's final text is made:
/// Parakeet when it is loaded and the recording fits its budget, Apple's on-device speech otherwise
/// (`KeyboardFinalTextRoute`). The cleanup style runs later, when the chip pastes it (`finishDictation`).
@MainActor
enum HeldDictationTranscriber {
    /// Longest wait for a Parakeet that is still loading when the chip asks.
    static let parakeetLoadWait: TimeInterval = 8
    /// Audio is read and fed in pieces this long, so a long recording is never all in memory at the capture rate.
    static let chunkSeconds: Double = 0.5

    #if DEBUG
    /// App Group key, Debug builds only: the text a held recording "transcribes" to in the simulator, where Apple's
    /// speech models don't run (the UI tests set it).
    static let syntheticTextKey = "debug.syntheticHeldTranscript"
    #endif

    /// The text of the recording at `url`; empty when nothing was heard or no engine could run.
    static func transcribe(_ url: URL, contextualStrings: [String]) async -> String {
        #if DEBUG
        if let text = AppGroupConfig.defaults.string(forKey: syntheticTextKey) {
            try? await Task.sleep(nanoseconds: 600_000_000)
            return text
        }
        // The synthetic speech script with "~" (a keyboard frozen mid-dictation): its recording "says" the script.
        if let script = AppGroupConfig.defaults.string(forKey: WebViewDictationEngine.syntheticTranscriptKey),
           script.contains("~") {
            try? await Task.sleep(nanoseconds: 600_000_000)
            return SyntheticSpeechBackend.scriptWords(script)
        }
        #endif
        guard let file = try? AVAudioFile(forReading: url, commonFormat: .pcmFormatInt16, interleaved: true),
              file.length > 0 else {
            AppGroupConfig.appendLog("HeldDictation", "Held recording unreadable or empty")
            return ""
        }
        let format = file.processingFormat
        let seconds = Double(file.length) / format.sampleRate
        // Parakeet, the default final text, may still be loading right after the keyboard appeared.
        let deadline = Date().addingTimeInterval(parakeetLoadWait)
        while KeyboardParakeet.shared.isLoading, !KeyboardParakeet.shared.isLoaded, Date() < deadline {
            try? await Task.sleep(nanoseconds: 200_000_000)
        }
        let backend = try? OnDeviceSpeechRuntime.makeBackend(contextualStrings: contextualStrings)
        let parakeet = KeyboardParakeet.shared.wantsAudio ? ParakeetAudioBuffer() : nil
        let frames = AVAudioFrameCount(max(256, format.sampleRate * chunkSeconds))
        while file.framePosition < file.length {
            guard let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frames),
                  (try? file.read(into: buffer, frameCount: frames)) != nil, buffer.frameLength > 0 else { break }
            backend?.append(buffer)
            parakeet?.append(buffer)
            await Task.yield()
        }
        let parakeetText: String?
        if let parakeet {
            let heard = parakeet.heardSeconds
            parakeetText = await KeyboardParakeet.shared.transcribe(parakeet.take(), heardSeconds: heard)
        } else {
            parakeetText = nil
        }
        // Apple's analyzer works through a file faster than it was spoken, but give a long one time to finish.
        let appleText: String
        if let parakeetText, !parakeetText.isEmpty {
            backend?.cancel()
            appleText = ""
        } else {
            appleText = await backend?.finish(timeout: min(20, 3 + seconds * 0.3)) ?? ""
        }
        let (text, usedParakeet) = KeyboardFinalTextRoute.finalText(parakeet: parakeetText,
                                                                    apple: appleText.trimmingCharacters(in: .whitespacesAndNewlines))
        AppGroupConfig.appendLog("HeldDictation", String(format: "Transcribed a held recording (%.1f s): %d chars, %@",
                                                         seconds, text.count, usedParakeet ? "Parakeet" : "Apple"))
        return text
    }
}

/// Keyboard work on a held dictation that this process is doing now, so no other view model (a second controller
/// while iOS swaps them) starts it again.
@MainActor
enum HeldDictationWork {
    private(set) static var inFlight: Set<UUID> = []

    static func begin(_ id: UUID) -> Bool { inFlight.insert(id).inserted }
    static func end(_ id: UUID) { inFlight.remove(id) }
    static func isRunning(_ id: UUID) -> Bool { inFlight.contains(id) }
}
