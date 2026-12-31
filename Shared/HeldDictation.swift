import Foundation

/// A dictation waiting for the next keyboard to put it in: the keyboard was frozen or closed mid-dictation (the
/// screen locked, another app came forward), or the dictation was made outside the keyboard (the "Dictate with
/// Aere" shortcut, the Control Center control, the Live Activity). The keyboard offers it as a Paste chip the next
/// time it appears, until the first input or until that keyboard goes (`leftTheBar`); from then on only the ••• menu
/// offers it (owner, 2026-11-29: the chip stayed in the way of the suggestions). Cleared once pasted or dismissed.
///
/// Contract shared by two workstreams (keep the API stable; extend, don't rename):
/// - The keyboard's interrupted-recording recovery writes `.interruptedKeyboard` items. When the keyboard is frozen
///   before it could transcribe, it holds `audioFileName` (a file in `HeldDictationStore.audioDirectory`) and an
///   empty `text`; the next keyboard (or the app) transcribes it and calls `HeldDictationStore.hold` again with text.
/// - The app's dictation outside the keyboard writes `.app` items with text (and copies the text to the clipboard).
///
/// How the keyboard's Paste chip (`HeldDictationChip`, AereKeyboard/HeldDictationRecovery.swift) treats them:
/// - `.interruptedKeyboard` text is the raw transcript: Paste runs it through the keyboard's finish (spoken symbols,
///   formatting, My Words and the user's cleanup style), as if the dictation had ended with ✓.
/// - `.app` text is final: Paste inserts it as it is (with a separating space and the first word cased for where it
///   lands). Never assumes a recording.
/// - An item that only has a recording shows "Transcribing…" while the keyboard transcribes it, then Paste.
/// - Never offered in a password, code or card field; never held from one, nor while Incognito is on.
struct HeldDictation: Codable, Equatable, Sendable, Identifiable {
    enum Source: String, Codable, Sendable {
        /// The keyboard stopped mid-dictation; what was said up to then.
        case interruptedKeyboard
        /// Dictated in the Aere app, from the shortcut, the control or the Live Activity.
        case app
    }

    var id: UUID = UUID()
    var source: Source
    /// The finished text, or empty while only the recording is kept.
    var text: String
    /// A recording still to be transcribed, by name inside `HeldDictationStore.audioDirectory`.
    var audioFileName: String?
    /// How long the recording ran, for the chip's label ("stopped at 0:44").
    var duration: TimeInterval?
    var createdAt: Date = Date()
    /// What the live caption showed when the keyboard stopped, pasted if the recording can't be transcribed.
    var fallbackText: String? = nil
    /// Said before the recording began and not in the field: goes in front of its text (typing while dictating).
    var leadingText: String? = nil
    /// The bar's chip was shown and stepped aside (typing, a new dictation, the keyboard going): only the ••• menu
    /// offers it now. Optional, so items written before it decode.
    var leftTheBar: Bool? = nil
    /// True only when none of it was ever private (Incognito, a private field, one iOS says nothing about), so the person's own
    /// cleanup provider may get it when it is pasted (OwnKeyCleaner.swift). Nil, as in items written before this: not known,
    /// so it stays on this iPhone.
    var mayLeavePhone: Bool? = nil
    /// Monotonic ordering sequence assigned by `HeldDictationStore.nextSequence()` (or nil for legacy/unsequenced callers).
    /// Survives backwards clock steps so a newer dictation is never dropped and an older one never overwrites it.
    var sequence: Int? = nil

    var needsTranscription: Bool { text.isEmpty && audioFileName != nil }
}

/// The App Group store for `HeldDictation`. One item at a time: a newer dictation replaces an older one.
enum HeldDictationStore {
    /// A held dictation older than this is dropped instead of offered.
    static let lifetime: TimeInterval = 15 * 60

    private static let key = "dictation.held"
    /// Monotonic ticket counter (allocated before transcription/polishing finishes). Never cleared.
    private static let sequenceKey = "dictation.heldSequence"
    /// High-water sequence of dictations that were actually delivered (stored, or cleared by private mode).
    /// Separate from `sequenceKey` so a cancelled/failed `stop()` or an unsequenced hold never drops an earlier
    /// dictation that finishes later. Never cleared.
    private static let highWaterSequenceKey = "dictation.heldHighWaterSequence"
    /// Sequence of the currently held sequenced item (stored beside `key` so value equality is preserved).
    private static let itemSequenceKey = "dictation.heldItemSequence"

    /// Where held recordings live: in the App Group container so the app can transcribe them too.
    static var audioDirectory: URL? {
        FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: AppGroupConfig.suiteName)?
            .appendingPathComponent("HeldDictation", isDirectory: true)
    }

    /// Returns the next monotonic sequence ticket persisted in `defaults`. Does NOT advance the high-water mark.
    static func nextSequence(defaults: UserDefaults = AppGroupConfig.defaults) -> Int {
        let next = max(defaults.integer(forKey: sequenceKey), defaults.integer(forKey: highWaterSequenceKey)) + 1
        defaults.set(next, forKey: sequenceKey)
        return next
    }

    /// The sequence of the currently held item, or `nil` for legacy or unsequenced items.
    static func currentSequence(defaults: UserDefaults = AppGroupConfig.defaults) -> Int? {
        if let data = defaults.data(forKey: key),
           let item = try? JSONDecoder().decode(HeldDictation.self, from: data),
           let seq = item.sequence {
            return seq
        }
        return defaults.object(forKey: itemSequenceKey) as? Int
    }

    /// Advances the delivered high-water mark to `sequence` (and keeps the ticket counter at least as high).
    /// Called only when a dictation is actually delivered (stored, or cleared by private mode).
    static func noteSequence(_ sequence: Int?, defaults: UserDefaults = AppGroupConfig.defaults) {
        guard let sequence else { return }
        if sequence > defaults.integer(forKey: highWaterSequenceKey) {
            defaults.set(sequence, forKey: highWaterSequenceKey)
        }
        if sequence > defaults.integer(forKey: sequenceKey) {
            defaults.set(sequence, forKey: sequenceKey)
        }
    }

    /// True only when `dictation` carries an explicit sequence strictly older than the delivered high-water mark
    /// or the currently held sequenced item (for a different `id`). Cancelled/failed tickets and unsequenced
    /// holds never cause an earlier completing dictation to be treated as stale.
    static func isStale(_ dictation: HeldDictation, defaults: UserDefaults = AppGroupConfig.defaults) -> Bool {
        guard let incomingSeq = dictation.sequence else { return false }
        let old = current(defaults: defaults, now: dictation.createdAt)
        if old?.id == dictation.id { return false }
        let highWater = defaults.integer(forKey: highWaterSequenceKey)
        let floorSeq = max(highWater, (old != nil ? (currentSequence(defaults: defaults) ?? 0) : 0))
        return floorSeq > 0 && incomingSeq < floorSeq
    }

    /// Holds `dictation` unless it carries a strictly older monotonic sequence than a newer delivered item
    /// (never compares wall-clock `createdAt` or un-delivered ticket numbers, so backwards clock steps and
    /// cancelled/failed newer dictations never drop a completing one). Returns whether `dictation` was stored.
    @discardableResult
    static func hold(_ dictation: HeldDictation, defaults: UserDefaults = AppGroupConfig.defaults) -> Bool {
        if isStale(dictation, defaults: defaults) { return false }
        let old = current(defaults: defaults, now: dictation.createdAt)
        if let old, old.id != dictation.id {
            removeAudio(of: old)
        }
        guard let data = try? JSONEncoder().encode(dictation) else { return false }
        defaults.set(data, forKey: key)
        if let incomingSeq = dictation.sequence {
            noteSequence(incomingSeq, defaults: defaults)
            defaults.set(incomingSeq, forKey: itemSequenceKey)
        } else if old?.id != dictation.id {
            // Unsequenced holds keep `highWaterSequenceKey` untouched so they never drop an in-flight ticketed
            // dictation that finishes after the unsequenced item is cleared.
            defaults.removeObject(forKey: itemSequenceKey)
        }
        return true
    }

    /// The held dictation, if one is waiting and still fresh.
    static func current(defaults: UserDefaults = AppGroupConfig.defaults, now: Date = Date()) -> HeldDictation? {
        guard let data = defaults.data(forKey: key),
              let item = try? JSONDecoder().decode(HeldDictation.self, from: data) else { return nil }
        guard now.timeIntervalSince(item.createdAt) <= lifetime else {
            clear(id: item.id, defaults: defaults)
            return nil
        }
        return item
    }

    /// Clears the held dictation if it is still `id` (a newer one is left alone), and deletes its recording.
    static func clear(id: UUID, defaults: UserDefaults = AppGroupConfig.defaults) {
        guard let data = defaults.data(forKey: key),
              let item = try? JSONDecoder().decode(HeldDictation.self, from: data), item.id == id else { return }
        removeAudio(of: item)
        defaults.removeObject(forKey: key)
        defaults.removeObject(forKey: itemSequenceKey)
    }

    /// The recording of `id` was transcribed: keeps `text` instead and deletes the recording. Nothing if a newer
    /// dictation took its place.
    static func resolve(id: UUID, text: String, defaults: UserDefaults = AppGroupConfig.defaults) {
        guard let data = defaults.data(forKey: key),
              var item = try? JSONDecoder().decode(HeldDictation.self, from: data), item.id == id else { return }
        removeAudio(of: item)
        item.text = text
        item.audioFileName = nil
        item.leadingText = nil
        guard let encoded = try? JSONEncoder().encode(item) else { return }
        defaults.set(encoded, forKey: key)
    }

    /// Words said before the recording of `id`, known only later (`HeldDictation.leadingText`).
    static func lead(id: UUID, with text: String, defaults: UserDefaults = AppGroupConfig.defaults) {
        guard let data = defaults.data(forKey: key),
              var item = try? JSONDecoder().decode(HeldDictation.self, from: data), item.id == id else { return }
        item.leadingText = text
        guard let encoded = try? JSONEncoder().encode(item) else { return }
        defaults.set(encoded, forKey: key)
    }

    /// The bar's chip for `id` steps aside for good: from now on only the ••• menu offers it.
    static func leaveTheBar(id: UUID, defaults: UserDefaults = AppGroupConfig.defaults) {
        guard let data = defaults.data(forKey: key),
              var item = try? JSONDecoder().decode(HeldDictation.self, from: data), item.id == id,
              item.leftTheBar != true else { return }
        item.leftTheBar = true
        guard let encoded = try? JSONEncoder().encode(item) else { return }
        defaults.set(encoded, forKey: key)
    }

    /// Forgets `id` but leaves its recording on disk (a checkpoint whose recording is still being written).
    static func forget(id: UUID, defaults: UserDefaults = AppGroupConfig.defaults) {
        guard let data = defaults.data(forKey: key),
              let item = try? JSONDecoder().decode(HeldDictation.self, from: data), item.id == id else { return }
        defaults.removeObject(forKey: key)
        defaults.removeObject(forKey: itemSequenceKey)
    }

    /// Clears whatever is held (tests, and a reset).
    static func removeAll(defaults: UserDefaults = AppGroupConfig.defaults) {
        if let data = defaults.data(forKey: key), let item = try? JSONDecoder().decode(HeldDictation.self, from: data) {
            removeAudio(of: item)
        }
        defaults.removeObject(forKey: key)
        defaults.removeObject(forKey: itemSequenceKey)
    }

    private static func removeAudio(of item: HeldDictation) {
        guard let name = item.audioFileName, let dir = audioDirectory else { return }
        try? FileManager.default.removeItem(at: dir.appendingPathComponent(name))
    }
}
