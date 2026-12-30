import QuartzCore
import SwiftUI

// Suggestion-bar features after Hex (MIT): the two-thumb selection strip, the dictation style / language trays,
// "Translate What I Say", and hold-a-suggestion to add it to the dictionary.

// MARK: - Two-thumb selection

/// A selection kept by the keyboard (a keyboard can only move the host's cursor, not select). `before` / `after`
/// are the host's text around the anchor when the selection began; `offset` is where the cursor (the moving end)
/// is relative to the anchor, in characters: negative = selected leftwards.
struct TextSelection: Equatable {
    enum Phase: Equatable { case selecting, actions }

    enum Action: String, CaseIterable, Equatable {
        case delete, cut, copy, dictate, edit, cancel

        var title: String {
            switch self {
            case .delete: return "Delete"
            case .cut: return "Cut"
            case .copy: return "Copy"
            case .dictate: return "Dictate"
            case .edit: return "Edit" // voice: edit the selection by voice (VoiceDictation.swift)
            case .cancel: return "Cancel"
            }
        }
    }

    var phase: Phase = .selecting
    var offset: Int = 0
    /// The sticky column for vertical trackpad steps (nil after a horizontal move; see `TrackpadLineNavigator`).
    var goalColumn: Int?
    let before: String
    let after: String

    init(before: String, after: String) {
        self.before = before
        self.after = after
    }

    var selectedText: String {
        offset < 0 ? String(before.suffix(-offset)) : String(after.prefix(offset))
    }

    /// The text shown left / right of the highlighted selection in the strip (trimmed to `context` characters).
    func surrounding(context: Int = 28) -> (leading: String, trailing: String) {
        let left = offset < 0 ? String(before.dropLast(-offset)) : before
        let right = offset > 0 ? String(after.dropFirst(offset)) : after
        let leading = String(left.suffix(context)).replacingOccurrences(of: "\n", with: " ")
        let trailing = String(right.prefix(context)).replacingOccurrences(of: "\n", with: " ")
        return (leading, trailing)
    }
}

// MARK: - Waiting for the microphone

/// How the dictation line looks while `KeyboardViewModel.isWaitingForSound`: it stands still, this pale, without any words.
/// Every style takes it from here.
enum WaitingForSound {
    static let opacity: Double = 0.4
    /// Seconds from this pale to full strength, once the first sound has come. At once with Reduce Motion.
    static let easing: TimeInterval = 0.2
    /// For VoiceOver, on the ✓.
    static let accessibilityValue = "Starting"

    /// Layers (Scribble, Light): from pale to full strength. Core Animation plays it by itself, so it needs no frames from the
    /// display link, and `renderFrame` may go on setting the opacity.
    static func ease(_ layer: CALayer) {
        let fade = CABasicAnimation(keyPath: "opacity")
        fade.fromValue = opacity
        fade.toValue = 1
        fade.duration = easing
        fade.timingFunction = CAMediaTimingFunction(name: .easeOut)
        layer.add(fade, forKey: animationKey)
    }
    static let animationKey = "waitingForSound"
}

extension View {
    /// The same for the styles SwiftUI draws (Bars, Dither). Only the opacity is animated, never the levels.
    func pale(whileWaitingForSound isWaiting: Bool, reduceMotion: Bool) -> some View {
        animation(isWaiting || reduceMotion ? nil : .easeOut(duration: WaitingForSound.easing)) {
            $0.opacity(isWaiting ? WaitingForSound.opacity : 1)
        }
    }
}

// MARK: - Dictation trays

/// Which tray the suggestion bar shows while recording (the style or language row replaces the waveform row).
enum DictationTray: Equatable {
    case none, style, language
}

/// The cleanup choice in the style tray: off ("As Said") or one of the cleanup styles.
enum DictationStyleChoice: Equatable, Hashable {
    case asSaid
    case style(DictationCleanupStyle)

    static var all: [DictationStyleChoice] {
        [.asSaid] + DictationCleanupStyle.allCases.map { .style($0) }
    }

    /// What the next dictation gets: the current app's own style, else the usual one. The one place that decides it
    /// (the cleaner, the tray and Dictate Anywhere all ask here).
    static var current: DictationStyleChoice { current(in: AppStyleStore()) }

    static func current(in apps: AppStyleStore, now: Date = Date()) -> DictationStyleChoice {
        apps.currentApp(now: now).flatMap { apps.entry(for: $0) }.flatMap { DictationStyleChoice(stored: $0.style) } ?? usual
    }

    /// The style chosen in the app (Dictation Cleanup), for every app without its own.
    static var usual: DictationStyleChoice {
        AppGroupConfig.dictationCleanupEnabled ? .style(AppGroupConfig.dictationCleanupStyle) : .asSaid
    }

    /// As kept in `AppStyleEntry.style`; nil for anything unknown (a style a later version had), which means the usual one.
    init?(stored: String?) {
        guard let stored else { return nil }
        if stored == Self.asSaid.stored { self = .asSaid; return }
        guard let style = DictationCleanupStyle(rawValue: stored) else { return nil }
        self = .style(style)
    }

    var stored: String {
        switch self {
        case .asSaid: return "asSaid"
        case .style(let style): return style.rawValue
        }
    }

    var title: String {
        switch self {
        case .asSaid: return "As Said"
        case .style(let style): return style.title
        }
    }

    /// Saves the choice as the usual style, the app's cleanup setting (the app and the tray stay in step, like Hex).
    func apply() {
        switch self {
        case .asSaid:
            AppGroupConfig.dictationCleanupEnabled = false
        case .style(let style):
            AppGroupConfig.dictationCleanupEnabled = true
            AppGroupConfig.dictationCleanupStyle = style
        }
    }
}

// MARK: - Translate What I Say

/// Cleanup (if any), then translation into `target`. A failed translation inserts the cleaned text as spoken and
/// leaves `failure` set so the bar can say why.
final class TranslatingPostProcessor: DictationPostProcessor {
    let inner: DictationPostProcessor?
    let target: String
    /// Set wherever `process` runs, and read on the main thread, at a timeout while it still runs.
    var failure: DictationTranslation.Failure? { lock.withLock { _failure } }
    private var _failure: DictationTranslation.Failure?
    private let lock = NSLock()
    /// Swappable for tests.
    var translate: (String, String) async throws -> String = { try await DictationTranslation.translate($0, to: $1) }

    init(inner: DictationPostProcessor?, target: String) {
        self.inner = inner
        self.target = target
    }

    func prepare() { inner?.prepare() }

    /// The cleanup's own limit plus time for the translation (the view model never allows less than its
    /// `translationTimeout`).
    func timeLimit(for transcript: String) -> TimeInterval? {
        inner?.timeLimit(for: transcript).map { $0 + 4 }
    }

    func process(_ transcript: String) async throws -> String {
        var text = transcript
        if let inner {
            text = (try? await inner.process(transcript)) ?? inner.fallback(for: transcript)
        }
        do {
            return try await translate(text, target)
        } catch let failure as DictationTranslation.Failure {
            lock.withLock { _failure = failure }
            return text
        } catch {
            lock.withLock { _failure = .failed }
            return text
        }
    }

    func fallback(for transcript: String) -> String {
        inner?.fallback(for: transcript) ?? transcript
    }
}

enum DictationPostProcessing {
    /// What the settings ask for: cleanup, translation, both, or nothing. `style`: picked for one dictation only.
    static func fromSettings(style: DictationStyleChoice = .current) -> DictationPostProcessor? {
        let cleaner = DictationCleaner.fromSettings(style: style).map(cleanup)
        if let target = AppGroupConfig.dictationTranslateTarget {
            return TranslatingPostProcessor(inner: cleaner, target: target)
        }
        return cleaner
    }

    /// This iPhone does the cleanup, or the person's own provider first when they turned one on.
    static func cleanup(_ cleaner: DictationCleaner) -> DictationPostProcessor {
        OwnKeySettings().active == nil ? cleaner : OwnKeyCleaner(local: cleaner)
    }

    /// The part of a processor that may ask the person's provider, also behind a translation.
    static func ownKeyCleaner(of processor: DictationPostProcessor?) -> OwnKeyCleaner? {
        processor as? OwnKeyCleaner ?? (processor as? TranslatingPostProcessor)?.inner as? OwnKeyCleaner
    }
}

// MARK: - Bar notices

/// A one-line message in the suggestion bar (e.g. "Added “Aere” to your dictionary · Undo"). Tapping it runs
/// `action` (if any); it goes away on the next input.
struct BarNotice: Equatable {
    enum Action: Equatable {
        case none
        case undoAddWord(String)
        /// Puts back what ✨ Fix or a writing tool replaced (`KeyboardViewModel.undoBarReplacement`).
        case undoReplacement
        /// voice: undo the last voice command or edit (VoiceDictation.swift).
        case undoVoiceEdit
        /// Undo on "Discarded 0:42": puts back a long dictation ✕ cancelled (HeldDictationRecovery.swift).
        case restoreCancelledDictation
    }

    let message: String
    var actionTitle: String?
    var action: Action = .none
}
