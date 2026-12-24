import Foundation
import Observation

// MARK: - "Try it" lessons: data, success checks and the session that runs them
//
// Each lesson is data: a title, what to say or do, "Show me" steps and illustration, the text the field starts
// with, what the lesson needs (dictation, cleanup), the feature it teaches (shipped, behind a setting, or pending),
// and a success check over the field's text plus the keyboard's events (Shared/KeyboardEvents.swift). Lessons for
// features still being built are `.pending` and stay hidden until their feature is wired in here. The views are in
// LessonViews.swift; the write-up is docs/research/onboarding-lessons.md.

/// What a lesson needs before it can work.
enum LessonRequirement: String, Hashable {
    /// The keyboard with Full Access, plus the microphone and speech recognition allowed.
    case dictation
    /// The keyboard with Full Access (the clipboard, Fix and Writing Tools, Last Dictation, My Words: things that
    /// read the App Group, the clipboard or Apple Intelligence).
    case fullAccess
    /// Dictation Cleanup on (change of mind, Undo Cleanup and styles come from it).
    case cleanup

    /// Unmet, these leave a lesson out of first run (the practice screen says why); cleanup is offered on the card.
    var skipsFirstRun: Bool { self != .cleanup }
}

/// What this iPhone has set up, as far as the lessons care.
struct LessonEnvironment: Equatable {
    var keyboardHasFullAccess: Bool
    var dictationPermissionsGranted: Bool
    var cleanupEnabled: Bool

    static let ready = LessonEnvironment(keyboardHasFullAccess: true, dictationPermissionsGranted: true, cleanupEnabled: true)

    var dictationReady: Bool { keyboardHasFullAccess && dictationPermissionsGranted }

    /// The first thing `lesson` needs that isn't set up, nil when it can run.
    func unmet(_ lesson: Lesson) -> LessonRequirement? {
        if lesson.requirements.contains(.dictation) && !dictationReady { return .dictation }
        if lesson.requirements.contains(.fullAccess) && !keyboardHasFullAccess { return .fullAccess }
        if lesson.requirements.contains(.cleanup) && !cleanupEnabled { return .cleanup }
        return nil
    }
}

/// The feature a lesson teaches: shipped, behind a setting, or still being built (hidden).
struct LessonFeature {
    /// "shipped", or the master list's ID ("A2").
    let id: String
    let isPending: Bool
    private let isOn: () -> Bool

    init(id: String, isPending: Bool = false, isOn: @escaping () -> Bool = { true }) {
        self.id = id
        self.isPending = isPending
        self.isOn = isOn
    }

    static let shipped = LessonFeature(id: "shipped")

    /// A Tier A feature another agent is building. Hidden (Debug: `--show-pending-lessons` shows it) until it lands;
    /// then change it to `.setting(id) { AppGroupConfig.<feature>Enabled }` (or `.shipped`) and bump its `release`.
    static func pending(_ id: String) -> LessonFeature {
        LessonFeature(id: id, isPending: true) { LessonCatalog.showsPendingLessons }
    }

    /// A feature with its own on/off setting: the lesson shows while the setting is on.
    static func setting(_ id: String, _ isOn: @escaping () -> Bool) -> LessonFeature {
        LessonFeature(id: id, isOn: isOn)
    }

    var isAvailable: Bool { isOn() }
}

/// The big line on the card: something to say, or something to do.
enum LessonPrompt: Equatable {
    case say(String)
    case action(String)

    var label: String {
        switch self {
        case .say: return "Say"
        case .action: return "Try"
        }
    }

    var text: String {
        switch self {
        case .say(let text), .action(let text): return text
        }
    }
}

/// The looping "Show me" illustration.
enum LessonDemo: Equatable {
    /// 🎤, what's said in a speech bubble, then what lands in the field.
    case speak(said: String, result: String)
    /// A finger holds the space bar and slides up; the cursor climbs the lines above.
    case trackpad
    /// A finger slides across the letters of `word`.
    case swipe(word: String)
    /// A chip in the bar is tapped and the text changes.
    case chip(label: String, before: String, after: String)

    /// The Fix chip's label: drawn with the keyboard's hand-drawn Fix mark (`AereFixMark`) in front, as in the bar.
    static let fixChipLabel = "Fix"
    /// A finger slides left from delete and words disappear.
    case deleteSwipe(before: String, after: String)
    /// A finger pulls a letter key down and the character drawn above it is typed.
    case flick(letter: String, character: String)
}

/// Something on the card besides the prompt.
enum LessonSetup: Equatable {
    case none
    /// Remove Fillers / Casual / Professional chips that change the real cleanup style.
    case cleanupStylePicker
    /// A Copy button that puts this text on the clipboard.
    case copyToClipboard(String)
    /// The Key Colors swatches (Layout › Key Colors), changing the real setting.
    case keyColorPicker
}

/// What a success check can look at.
struct LessonObservation {
    var text: String
    var starterText: String
    /// Keyboard events since the lesson started, in order.
    var events: [KeyboardEvent]
    /// Whether the keyboard answered "listening" (events work). Without it, checks fall back to the text alone.
    var channelReady: Bool
    /// The cleanup style the keyboard uses now.
    var cleanupStyle: DictationCleanupStyle = .removeFillers
    /// How many typing languages are on (Languages in the app).
    var typingLanguageCount = 1
    /// The key colours the keyboard uses now.
    var keyColorTheme: KeyColorTheme = .standard

    func saw(_ event: KeyboardEvent) -> Bool { events.contains(event) }
    func sawAny(_ candidates: KeyboardEvent...) -> Bool { candidates.contains(where: events.contains) }
    /// `event` came after `earlier` (Undo, then the text it put back).
    func saw(_ event: KeyboardEvent, after earlier: KeyboardEvent) -> Bool {
        guard let first = events.firstIndex(of: earlier), let last = events.lastIndex(of: event) else { return false }
        return last > first
    }
    /// How often `word` appears in the text, exactly as spelled (case and all).
    func count(of word: String) -> Int { text.components(separatedBy: word).count - 1 }

    /// The field's words, lower case, without punctuation ("I'll" → "i'll").
    var words: [String] { LessonText.words(text) }
    var changed: Bool { text != starterText }
    /// The text was changed somewhere other than its end (the cursor was moved first).
    var editedInside: Bool { changed && !text.hasPrefix(starterText) }

    func has(anyOf candidates: [String]) -> Bool {
        let present = Set(words)
        return candidates.contains { present.contains($0.lowercased()) }
    }

    func contains(phrase: String) -> Bool {
        let target = LessonText.words(phrase)
        let mine = words
        guard !target.isEmpty, mine.count >= target.count else { return false }
        return (0...(mine.count - target.count)).contains { Array(mine[$0..<($0 + target.count)]) == target }
    }
}

enum LessonText {
    static func words(_ text: String) -> [String] {
        text.lowercased()
            .split { !($0.isLetter || $0.isNumber || $0 == "'" || $0 == "’") }
            .map { $0.replacingOccurrences(of: "’", with: "'") }
            .filter { !$0.isEmpty && $0 != "'" }
    }
}

struct Lesson: Identifiable {
    let id: String
    let title: String
    let symbol: String
    let prompt: LessonPrompt
    /// One line under the prompt: how to do it.
    let hint: String
    /// "Show me": a few short steps.
    let steps: [String]
    let demo: LessonDemo
    var setup: LessonSetup = .none
    /// What the field holds when the lesson starts.
    var starterText = ""
    var requirements: Set<LessonRequirement> = []
    var feature: LessonFeature = .shipped
    /// "What's new": lessons whose release is newer than the one the person has seen are offered on Home.
    var release = 1
    /// The short line under the check when it worked.
    let cheer: String
    /// Debug builds with `--lesson-scripted-dictation`: what the fake dictation "hears" (raw, as Parakeet writes it).
    var scriptedTranscript: String?
    let succeeded: (LessonObservation) -> Bool
}

// MARK: - The lessons

enum LessonCatalog {
    /// The first lessons (release 1), for the features Aere had before Tier A.
    static let current: [Lesson] = [dictate, changeOfMind, spokenSymbols, undoCleanup, cleanupStyle, swipe, trackpad]
    /// Tier A (release 2). Wired ones are `.setting(…)`; the rest stay `.pending` (hidden) until their feature lands.
    static let tierA: [Lesson] = [liveWords, voiceCommands, editByVoice, myWords, learnedFixes, pasteLast,
                                  clipboardChip, fixIt, scanPhoto, deleteSwipe, editingPanel, oneHanded,
                                  shortcodes, incognito, spokenFormatting, openMic]
    /// Tier A lessons still waiting for their feature.
    static var pending: [Lesson] { tierA.filter(\.feature.isPending) }
    /// Hex parity (release 3): languages, the reliability work, dictating outside the keyboard and the key look. In
    /// What's New order (it offers the first `whatsNewLimit`).
    static let hexParity: [Lesson] = [languages, fieldWords, emojiMeaning, neverLoseDictation, dictateAnywhere,
                                      keyColors, keyFlicks]
    /// Learn and What's New list everything available in this order.
    static let all: [Lesson] = current + tierA + hexParity

    /// First run shows only these highlights, in this order (those available and set up); everything else lives in
    /// Learn Aere and What's New. Voice commands and edit by voice join once their features land. Release 3 adds
    /// none: a highlight there would also cut its What's New down to that one lesson.
    static let firstRunOrder = ["dictate", "changeOfMind", "voiceCommands", "editByVoice", "fixIt", "deleteSwipe",
                                "swipe", "trackpad"]

    /// Every lesson whose feature is there.
    static var available: [Lesson] { all.filter { $0.feature.isAvailable } }

    static func lesson(_ id: String) -> Lesson? { all.first { $0.id == id } }

    /// Debug: `--show-pending-lessons` shows the pending lessons too (screenshots, trying them out).
    static var showsPendingLessons: Bool {
        #if DEBUG
        return LaunchOptions.current.showPendingLessons
        #else
        return false
        #endif
    }

    /// The newest release among the lessons that can show.
    static var latestRelease: Int { available.map(\.release).max() ?? 1 }

    /// First run: the highlights (`firstRunOrder`) among `lessons`, without those that need dictation or Full Access
    /// when that isn't set up (the practice screen says why). `hidDictation` tells it whether any were left out.
    static func firstRun(_ environment: LessonEnvironment,
                         from lessons: [Lesson] = available) -> (lessons: [Lesson], hidDictation: Bool) {
        let highlights = firstRunOrder.compactMap { id in lessons.first { $0.id == id } }
        let kept = highlights.filter { environment.unmet($0)?.skipsFirstRun != true }
        return (kept, kept.count < highlights.count)
    }

    /// Lessons added since the person last saw the lessons (Home's "What's New"), kept short like first run: the
    /// highlights among them (`firstRunOrder`), or, when none of them is a highlight, the first few. Everything else
    /// is in Learn Aere.
    static func newLessons(seenRelease: Int) -> [Lesson] {
        let new = available.filter { $0.release > seenRelease }
        let highlights = firstRunOrder.compactMap { id in new.first { $0.id == id } }
        return highlights.isEmpty ? Array(new.prefix(whatsNewLimit)) : highlights
    }

    /// The most lessons What's New offers at once.
    static let whatsNewLimit = 8

    // MARK: Today's features

    static let dictate = Lesson(
        id: "dictate", title: "Say a sentence", symbol: "mic.fill",
        prompt: .say("Remind me to call Sam at noon"),
        hint: "Tap 🎤 in the bar above the keys, say it, then tap ✓.",
        steps: ["Tap 🎤 at the right of the bar above the keys.",
                "Say the sentence. Your words show as you talk.",
                "Tap ✓, or just stop talking."],
        demo: .speak(said: "remind me to call sam at noon", result: "Remind me to call Sam at noon."),
        requirements: [.dictation], cheer: "It all happened on your iPhone.",
        scriptedTranscript: "Remind me to call Sam at noon"
    ) { o in
        (o.saw(.dictationInserted) && o.words.count >= 2) || (!o.channelReady && o.contains(phrase: "call sam"))
    }

    static let changeOfMind = Lesson(
        id: "changeOfMind", title: "Change your mind", symbol: "arrow.uturn.backward",
        prompt: .say("Let's meet at 5, actually 6"),
        hint: "Change your mind out loud. Aere keeps only the 6.",
        steps: ["Tap 🎤 and say the whole thing.",
                "Words like \"actually\", \"no wait\" or \"never mind\" take back what came before.",
                "Tap ✓. Only what you meant is written."],
        demo: .speak(said: "let's meet at 5, actually 6", result: "Let's meet at 6."),
        requirements: [.dictation, .cleanup], cheer: "Only the 6 made it in.",
        scriptedTranscript: "Let's meet at 5 actually 6"
    ) { o in
        (o.saw(.dictationInserted) || !o.channelReady) && o.has(anyOf: ["meet"])
            && o.has(anyOf: ["6", "six"]) && !o.has(anyOf: ["5", "five"])
    }

    static let spokenSymbols = Lesson(
        id: "spokenSymbols", title: "Say the punctuation", symbol: "questionmark.bubble",
        prompt: .say("Are you free tonight question mark laughing emoji"),
        hint: "Say symbols and emoji by name.",
        steps: ["Tap 🎤 and say it, symbols and all.",
                "\"Question mark\", \"comma\" and \"new line\" become symbols.",
                "Any emoji works: \"heart emoji\", \"fire emoji\"."],
        demo: .speak(said: "are you free tonight question mark laughing emoji", result: "Are you free tonight? 😂"),
        requirements: [.dictation], cheer: "? and 😂, just by saying them.",
        scriptedTranscript: "Are you free tonight question mark laughing emoji"
    ) { o in
        (o.saw(.dictationInserted) || !o.channelReady) && o.text.contains("?") && o.text.contains("😂")
    }

    static let undoCleanup = Lesson(
        id: "undoCleanup", title: "Undo a cleanup", symbol: "arrow.uturn.left.circle",
        prompt: .say("Um so I think, uh, we're good"),
        hint: "Aere takes out the ums. Tap Undo Cleanup in the bar to get your exact words.",
        steps: ["Tap 🎤 and say it, ums and all.",
                "Tap ✓. The ums are gone.",
                "Tap Undo Cleanup in the bar to put back exactly what you said."],
        demo: .chip(label: "Undo Cleanup", before: "So I think we're good.", after: "Um so I think, uh, we're good"),
        requirements: [.dictation, .cleanup], cheer: "Your exact words are back.",
        scriptedTranscript: "Um so I think uh we're good"
    ) { o in
        o.saw(.cleanupUndone) || (!o.channelReady && o.has(anyOf: ["um", "uh"]))
    }

    static let cleanupStyle = Lesson(
        id: "cleanupStyle", title: "Pick a style", symbol: "wand.and.stars",
        prompt: .say("Hey are you coming tonight? I'll bring snacks."),
        hint: "Pick Casual, then say it. It comes out like a text: lower case, commas, no periods.",
        steps: ["Pick a style below. Casual writes like a text to a friend.",
                "Tap 🎤 and say the sentence.",
                "Change the style any time in Dictation Cleanup."],
        demo: .speak(said: "hey are you coming tonight? I'll bring snacks.", result: "hey are you coming tonight, i'll bring snacks"),
        setup: .cleanupStylePicker,
        requirements: [.dictation, .cleanup], cheer: "That's your style now. Change it any time.",
        scriptedTranscript: "Hey are you coming tonight I'll bring snacks"
    ) { o in
        guard o.saw(.dictationInserted) || !o.channelReady, o.words.count >= 3 else { return false }
        guard o.cleanupStyle == .casual else { return true }
        // Lower case after the first letter: the keyboard capitalizes a dictation that starts the field (or a
        // sentence), Casual or not (`KeyboardViewModel.composeDictationInsertion`).
        let rest = String(o.text.drop { !$0.isLetter }.dropFirst())
        return rest == rest.lowercased() && !o.text.contains(".")
    }

    static let swipe = Lesson(
        id: "swipe", title: "Slide to type", symbol: "scribble",
        prompt: .action("Slide across h-e-l-l-o without lifting"),
        hint: "Keep your finger down and slide from letter to letter.",
        steps: ["Put your finger on h.",
                "Slide through e, l and o without lifting.",
                "Lift. The word appears, and the next swipe adds a space."],
        demo: .swipe(word: "hello"), feature: .setting("slideToType") { AppGroupConfig.slideToTypeEnabled },
        cheer: "One slide, one word."
    ) { o in
        (o.saw(.swipeTyped) && !o.words.isEmpty) || (!o.channelReady && o.words.contains("hello"))
    }

    static let trackpad = Lesson(
        id: "trackpad", title: "Move the cursor", symbol: "arrow.up.and.down.and.arrow.left.and.right",
        prompt: .action("Hold the space bar, slide up to the top line, and type a word there"),
        hint: "The space bar turns into a trackpad. Slide up and down as well as sideways.",
        steps: ["Touch and hold the space bar until the keys go blank.",
                "Slide up: the cursor climbs line by line.",
                "Lift, then type a word on the top line."],
        demo: .trackpad, starterText: "Buy milk\nCall Sam\nBook flights", cheer: "Right where you wanted it."
    ) { o in
        o.editedInside && (o.sawAny(.trackpadMovedVertically) || !o.channelReady)
    }

    // MARK: Tier A (release 2). Scripts are voice's synthetic speech (Debug): "|" a pause, "/" the next dictation.

    static let liveWords = Lesson(
        id: "liveWords", title: "Watch your words appear", symbol: "text.cursor",
        prompt: .say("I'm on my way, see you in ten minutes"),
        hint: "Your words show up in the field, underlined, while you talk. At ✓ the final text takes their place.",
        steps: ["Tap 🎤 and start talking.", "Underlined words appear in the field as you speak.",
                "Tap ✓: the final, tidied text replaces them."],
        demo: .speak(said: "i'm on my way, see you in ten minutes", result: "I'm on my way, see you in 10 minutes."),
        requirements: [.dictation], feature: .setting("A1") { AppGroupConfig.voiceLiveTextEnabled }, release: 2,
        cheer: "Live, right in the field.",
        scriptedTranscript: "I'm on my way see you in ten minutes"
    ) { o in
        o.saw(.liveWordsShown) && o.saw(.dictationInserted)
    }

    static let voiceCommands = Lesson(
        id: "voiceCommands", title: "Fix it by voice", symbol: "mic.badge.xmark",
        prompt: .say("Buy eggs and milk … then: delete that"),
        hint: "Dictate a line, then tap 🎤 again and say \"delete that\" on its own. It's gone; Undo in the bar brings it back.",
        steps: ["Tap 🎤, say \"Buy eggs and milk\", and tap ✓.",
                "Tap 🎤 again and say \"delete that\", then pause.",
                "Also: \"delete\" (last word), \"clear\" (last sentence), \"clear all\", \"undo\", \"send\", \"stop\"."],
        demo: .speak(said: "delete that", result: ""),
        requirements: [.dictation], feature: .setting("A2") { AppGroupConfig.voiceCommandsEnabled }, release: 2,
        cheer: "Gone, hands free.",
        scriptedTranscript: "buy eggs and milk / delete that"
    ) { o in
        o.saw(.voiceCommandRan)
    }

    static let editByVoice = Lesson(
        id: "editByVoice", title: "Edit by voice", symbol: "wand.and.rays",
        prompt: .say("See you Saturday … then: change Saturday to Sunday"),
        hint: "Dictate, then tap 🎤 again and say what to change. Aere edits what you just said.",
        steps: ["Tap 🎤, say \"See you Saturday at the park\", and tap ✓.",
                "Tap 🎤 again, say \"change Saturday to Sunday\", and tap ✓.",
                "Also try \"add a pizza emoji\", or select words with two thumbs, tap Edit and say the change."],
        demo: .speak(said: "change saturday to sunday", result: "See you Sunday at the park."),
        requirements: [.dictation], feature: .setting("A3") { AppGroupConfig.voiceEditEnabled }, release: 2,
        cheer: "Edited without touching a key.",
        scriptedTranscript: "see you on Saturday at the park / change Saturday to Sunday"
    ) { o in
        (o.saw(.voiceEditApplied) || !o.channelReady) && o.has(anyOf: ["sunday"]) && !o.has(anyOf: ["saturday"])
    }

    static let spokenFormatting = Lesson(
        id: "spokenFormatting", title: "Times and lists", symbol: "list.number",
        prompt: .say("Meet at five thirty"),
        hint: "Say times and numbers the way you talk; Aere writes 5:30. Say \"one milk two eggs\" for a list.",
        steps: ["Tap 🎤 and say \"meet at five thirty\".", "Tap ✓: it's written \"Meet at 5:30\".",
                "Try \"one milk two eggs three bread\" for a list."],
        demo: .speak(said: "meet at five thirty", result: "Meet at 5:30."),
        requirements: [.dictation], feature: .setting("A11") { AppGroupConfig.voiceFormattingEnabled }, release: 2,
        cheer: "Written the way you'd type it.",
        scriptedTranscript: "meet at five thirty"
    ) { o in
        o.saw(.dictationInserted) && (o.saw(.spokenFormattingApplied) || o.text.contains("5:30"))
    }

    static let openMic = Lesson(
        id: "openMic", title: "Open mic", symbol: "mic.circle",
        prompt: .action("Double-tap 🎤, talk, then say \"stop\""),
        hint: "Open mic keeps listening through pauses. The bar says “Open mic · say “stop” to end”.",
        steps: ["Double-tap 🎤.", "Talk, with pauses if you like.", "Say \"stop\" to end. No ✓ needed."],
        demo: .speak(said: "running five minutes late … stop", result: "Running 5 minutes late."),
        requirements: [.dictation], feature: .setting("A12") { AppGroupConfig.voiceOpenMicEnabled }, release: 2,
        cheer: "Hands free from start to stop.",
        scriptedTranscript: "running five minutes late | stop"
    ) { o in
        o.saw(.openMicOn)
    }

    static let myWords = Lesson(
        id: "myWords", title: "Teach it a name", symbol: "text.book.closed",
        prompt: .action("Add a name to My Words, then say it"),
        hint: "Add a name with how speech hears it. From then on it's spelled your way.",
        steps: ["In Aere, open Dictation › Your Words › My Words.",
                "Add a name, like Siobhan, sounds like \"shivawn\".",
                "Come back, tap 🎤 and say \"Text Siobhan I'm running late\"."],
        demo: .speak(said: "text shivawn i'm running late", result: "Text Siobhan, I'm running late."),
        requirements: [.dictation, .fullAccess], feature: .setting("A4") { AppGroupConfig.myWordsEnabled }, release: 2,
        cheer: "Spelled your way."
    ) { o in
        o.saw(.vocabularyWordUsed)
    }

    static let learnedFixes = Lesson(
        id: "learnedFixes", title: "Fix it once", symbol: "brain",
        prompt: .action("Fix the same dictated word twice; the third time it's right"),
        hint: "Change a word Aere wrote the same way twice, and it spells it your way from then on.",
        steps: ["Tap 🎤, say \"Meet Jon at noon\", then change \"Jon\" to \"John\".",
                "Dictate it again and fix it the same way.",
                "Dictate it a third time: it comes out as John. See Dictation › What Aere Learned."],
        demo: .speak(said: "meet jon at noon", result: "Meet John at noon."),
        requirements: [.dictation, .fullAccess], feature: .setting("A5") { AppGroupConfig.learnFromDictationEdits },
        release: 2, cheer: "Noted for next time."
    ) { o in
        o.saw(.learnedFixApplied)
    }

    static let pasteLast = Lesson(
        id: "pasteLast", title: "Paste your last dictation", symbol: "clock.arrow.circlepath",
        prompt: .action("Tap ••• › Paste Last Dictation"),
        hint: "Your recent dictations stay on this iPhone for a week. ••• › Paste Last Dictation puts the newest one in, in any app.",
        steps: ["Dictate something first, here or in another app.",
                "Tap ••• in the bar, then Paste Last Dictation."],
        demo: .chip(label: "Paste Last Dictation", before: "", after: "Remind me to call Sam at noon."),
        requirements: [.fullAccess], feature: .setting("A6") { AppGroupConfig.dictationHistoryEnabled }, release: 2,
        cheer: "Back in one tap."
    ) { o in
        o.saw(.pastedLastDictation) || (!o.channelReady && o.words.count >= 2)
    }

    static let clipboardChip = Lesson(
        id: "clipboardChip", title: "Paste what you copied", symbol: "doc.on.clipboard",
        prompt: .action("Tap Copy, then tap the chip in the bar"),
        hint: "Something you just copied shows up in the bar until you start typing. After that it's in ••• › Clipboard. If iOS asks, tap Allow Paste.",
        steps: ["Tap Copy below.", "Look at the bar above the keys.", "Tap 📋 Paste to paste it."],
        demo: .chip(label: "Gate B12, 6:40 pm", before: "", after: "Gate B12, 6:40 pm"),
        setup: .copyToClipboard("Gate B12, 6:40 pm"), requirements: [.fullAccess],
        feature: .setting("A7") { AppGroupConfig.clipboardChipEnabled }, release: 2, cheer: "No menus needed."
    ) { o in
        o.text.lowercased().contains("b12")
    }

    static let fixIt = Lesson(
        id: "fixIt", title: "Fix it", symbol: AereFixMark.symbolName,
        prompt: .action("Type a period, then tap Fix"),
        hint: "Aere checks your grammar on your iPhone. Undo is one tap away.",
        steps: ["Type a period at the end of the sentence.", "Tap Fix in the bar.", "Tap Undo to go back."],
        demo: .chip(label: LessonDemo.fixChipLabel, before: "i has went to the store", after: "I went to the store."),
        starterText: "i has went to the store yesterday", requirements: [.fullAccess],
        feature: .setting("A8") { AppGroupConfig.proofreadEnabled }, release: 2, cheer: "Fixed."
    ) { o in
        o.saw(.proofreadApplied) || (!o.channelReady && o.changed && !o.text.contains("has went"))
    }

    static let scanPhoto = Lesson(
        id: "scanPhoto", title: "Scan text from a photo", symbol: "text.viewfinder",
        prompt: .action("Tap ••• › Scan Text, then pick a photo"),
        hint: "Pick a photo with words in it, choose the lines you want, and they're typed for you.",
        steps: ["Tap ••• in the bar.", "Tap Scan Text and pick a photo.", "Pick the lines to insert."],
        demo: .chip(label: "Scan Text", before: "", after: "Open 9 to 5, Monday to Friday"),
        feature: .setting("A9") { AppGroupConfig.scanTextEnabled }, release: 2, cheer: "Straight from the photo."
    ) { o in
        o.saw(.photoTextInserted)
    }

    static let deleteSwipe = Lesson(
        id: "deleteSwipe", title: "Erase whole words", symbol: "delete.left",
        prompt: .action("Touch delete and slide left"),
        hint: "Slide further to erase more words. Slide back to keep them.",
        steps: ["Touch and hold delete.", "Slide left: words are marked one by one.", "Lift to erase them."],
        demo: .deleteSwipe(before: "This sentence has a few extra words", after: "This sentence has a"),
        starterText: "This sentence has a few extra words", feature: .setting("A10") { AppGroupConfig.deleteSwipeEnabled }, release: 2,
        cheer: "Words gone in one move."
    ) { o in
        let original = LessonText.words(o.starterText)
        let now = o.words
        return now.count <= original.count - 2 && Array(original.prefix(now.count)) == now
            && (o.saw(.deleteSwipeUsed) || !o.channelReady)
    }

    static let editingPanel = Lesson(
        id: "editingPanel", title: "The editing panel", symbol: "character.cursor.ibeam",
        prompt: .action("Tap ••• › Edit, then Select All"),
        hint: "Arrows, select, copy and paste, all on one panel.",
        steps: ["Tap ••• in the bar.", "Tap Edit.", "Tap Select All, then Copy."],
        demo: .chip(label: "Select All", before: "Buy milk", after: "Buy milk"),
        starterText: "Buy milk", feature: .setting("A12") { true }, release: 2, cheer: "Handy, right?"
    ) { o in
        o.saw(.editingPanelUsed)
    }

    static let oneHanded = Lesson(
        id: "oneHanded", title: "Type with one hand", symbol: "hand.point.up.left",
        prompt: .action("Tap ••• › One-Handed"),
        hint: "The keys move toward your thumb.",
        steps: ["Tap ••• in the bar.", "Tap One-Handed: the keys move right.", "Tap the arrow to switch sides, or the full-width button to go back."],
        demo: .chip(label: "One-Handed", before: "", after: ""),
        feature: .setting("A12") { true }, release: 2, cheer: "Easier on the thumb."
    ) { o in
        o.saw(.oneHandedOn)
    }

    static let shortcodes = Lesson(
        id: "shortcodes", title: "Emoji by name", symbol: "face.smiling",
        prompt: .action("Type :fire and tap 🔥 in the bar"),
        hint: "Type a colon and a name. Matching emoji show up in the bar.",
        steps: ["Tap 123 and type a colon.", "Tap ABC and type \"fire\".", "Tap 🔥 in the bar."],
        demo: .chip(label: "🔥", before: ":fire", after: "🔥"),
        feature: .setting("A12") { AppGroupConfig.emojiShortcodesEnabled }, release: 2, cheer: "🔥"
    ) { o in
        o.text.contains("🔥")
    }

    static let incognito = Lesson(
        id: "incognito", title: "Incognito", symbol: "eye.slash",
        prompt: .action("Tap ••• › Incognito"),
        hint: "While it's on, Aere doesn't learn words or keep history.",
        steps: ["Tap ••• in the bar.", "Tap Incognito.", "Tap it again to turn it off."],
        demo: .chip(label: "Incognito", before: "", after: ""),
        feature: .setting("A12") { true }, release: 2, cheer: "Nothing is learned while it's on."
    ) { o in
        o.saw(.incognitoOn)
    }

    // MARK: Hex parity (release 3)

    static let languages = Lesson(
        id: "languages", title: "Type in two languages", symbol: "globe",
        prompt: .action("Type “I need to comprar pan”"),
        hint: "First add Español on Home › Languages. Aere works out each word's language, so both stay as you typed them.",
        steps: ["Close this, open Languages on Home and add Español (or French, German, Portuguese).",
                "Come back and type “I need to comprar pan”.",
                "Tap 🌐 for the next language's keys. Hold it for the iPhone's keyboard list."],
        demo: .chip(label: "English · Español", before: "I need to comprar pan", after: "I need to comprar pan"),
        feature: .setting("languages") { true }, release: 3, cheer: "Two languages, one sentence."
    ) { o in
        o.typingLanguageCount >= 2 && o.contains(phrase: "comprar pan")
    }

    static let fieldWords = Lesson(
        id: "fieldWords", title: "It reads your text", symbol: "text.magnifyingglass",
        prompt: .say("Is Vercel down again"),
        hint: "Names already in the text, like Vercel or @sam, help dictation spell them. Never in password fields or Incognito.",
        steps: ["The box already says “We deploy on Vercel.”",
                "Tap 🎤 and say “Is Vercel down again”.",
                "Tap ✓: Vercel is spelled the way the text has it."],
        demo: .speak(said: "is vercel down again", result: "Is Vercel down again?"),
        starterText: "We deploy on Vercel.", requirements: [.dictation],
        feature: .setting("fieldWords") { AppGroupConfig.fieldWordsInDictationEnabled }, release: 3,
        cheer: "Spelled like the text around it.",
        scriptedTranscript: "is vercel down again"
    ) { o in
        (o.saw(.dictationInserted) || !o.channelReady) && o.count(of: "Vercel") > 1
    }

    static let emojiMeaning = Lesson(
        id: "emojiMeaning", title: "Emoji by meaning", symbol: "face.smiling.inverse",
        prompt: .action("Type “celebrate” and tap 🎊 in the bar"),
        hint: "Words that mean something get an emoji too, not only emoji names.",
        steps: ["Type “celebrate”.", "Tap 🎊 at the right of the bar.",
                "Emoji search finds them too: 🍔 for “starving”."],
        demo: .chip(label: "🎊", before: "Let's celebrate", after: "Let's 🎊"),
        feature: .setting("emojiMeaning") { AppGroupConfig.emojiSuggestionsEnabled && AppGroupConfig.emojiMeaningEnabled },
        release: 3, cheer: "🎊"
    ) { o in
        ["🎊", "🎉", "🥳", "🪅"].contains { o.text.contains($0) }
    }

    static let neverLoseDictation = Lesson(
        id: "neverLoseDictation", title: "Never lose a dictation", symbol: "arrow.uturn.backward.circle",
        prompt: .action("Talk for 10 seconds, tap ✕, then tap Undo"),
        hint: "✕ on a long dictation can be undone for a few seconds. If your iPhone locks or you leave mid-sentence, tap Paste in the bar when you're back, or ••• › Paste Dictation.",
        steps: ["Tap 🎤 and talk for 10 seconds or more.",
                "Tap ✕. The bar says “Discarded 0:12 · Undo”.",
                "Tap Undo: it all goes in.",
                "With AirPods on, dictation uses their microphone. Dictation › Microphone can keep it on the iPhone."],
        demo: .chip(label: "Discarded 0:12 · Undo", before: "", after: "Pick up milk on the way home."),
        requirements: [.dictation], feature: .setting("heldDictation") { true }, release: 3,
        cheer: "Back, word for word."
    ) { o in
        o.saw(.dictationInserted, after: .cancelledDictationRestored) || o.saw(.dictationInserted, after: .heldDictationPasted)
    }

    static let dictateAnywhere = Lesson(
        id: "dictateAnywhere", title: "Dictate anywhere", symbol: "mic.badge.plus",
        prompt: .action("Dictate from Home, then paste it here"),
        hint: "Say “Dictate with Aere”, or put it on the Action button or in Control Center. Aere listens, copies the text, and the keyboard offers it to paste.",
        steps: ["Close this. On Home, tap Dictate Anywhere › Dictate Now and say a sentence.",
                "Tap Done: the text is copied.",
                "Come back here and tap Paste in the bar (later: ••• › Paste Dictation)."],
        demo: .chip(label: "Dictation from Aere · Paste", before: "", after: "Remind me to call Sam at noon."),
        requirements: [.dictation], feature: .setting("outsideDictation") { true }, release: 3,
        cheer: "From anywhere, into any app."
    ) { o in
        o.saw(.appDictationPasted)
    }

    static let keyColors = Lesson(
        id: "keyColors", title: "Color the keys", symbol: "paintpalette",
        prompt: .action("Pick a color for the keys"),
        hint: "Paper, Ink, Red, Blue or Green keys, drawn by hand like Aere's buttons. The keys change the next time the keyboard comes up.",
        steps: ["Pick a color below.", "Hide the keyboard and bring it back to see it.",
                "Change it any time in Layout › Key Colors."],
        demo: .chip(label: "Ink", before: "", after: ""),
        setup: .keyColorPicker, feature: .setting("keyColors") { true }, release: 3, cheer: "Your keys, your color."
    ) { o in
        o.saw(.keyColorsPicked) && o.keyColorTheme != .standard
    }

    /// Only where flicks are on for this screen: the unfolded iPhone Duo by default.
    static let keyFlicks = Lesson(
        id: "keyFlicks", title: "Pull for numbers", symbol: "arrow.down.to.line",
        prompt: .action("Pull e down to type 3, and a down for @"),
        hint: "Each letter shows a small number or symbol above it. Pull the key down a little to type it.",
        steps: ["Touch e and pull down a little: 3.", "Touch a and pull down: @.",
                "Pull further, onto the key below, and it's a swipe again."],
        demo: .flick(letter: "e", character: "3"),
        feature: .setting("keyFlicks") { keyFlicksAreOn }, release: 3, cheer: "No 123 key needed."
    ) { o in
        o.saw(.keyFlickTyped) || (!o.channelReady && (o.text.contains("3") || o.text.contains("@")))
    }

    /// Key flicks are on for the screen the app is on now (Layout › Key Flicks).
    static var keyFlicksAreOn: Bool {
        AppGroupConfig.keyFlickPreference.isOn(wide: DeviceModel.isUnfolded)
    }
}

extension KeyboardEvent {
    /// App side only (never posted by the keyboard): a colour was picked on the Key Colors lesson's card.
    static let keyColorsPicked = KeyboardEvent(rawValue: "lesson.keyColors")
}

// MARK: - Progress (what's done, what's been seen)

enum LessonProgress {
    static let completedKey = "learn.completedLessons"
    static let seenReleaseKey = "learn.seenRelease"

    static func completed(_ defaults: UserDefaults = .standard) -> Set<String> {
        Set(defaults.stringArray(forKey: completedKey) ?? [])
    }

    static func markCompleted(_ id: String, _ defaults: UserDefaults = .standard) {
        var all = completed(defaults)
        guard all.insert(id).inserted else { return }
        defaults.set(all.sorted(), forKey: completedKey)
    }

    /// The newest lesson release the person has been shown (0: none, e.g. updating from before lessons existed).
    static func seenRelease(_ defaults: UserDefaults = .standard) -> Int { defaults.integer(forKey: seenReleaseKey) }

    static func markSeen(release: Int = LessonCatalog.latestRelease, _ defaults: UserDefaults = .standard) {
        if release > seenRelease(defaults) { defaults.set(release, forKey: seenReleaseKey) }
    }

    static func reset(_ defaults: UserDefaults = .standard) {
        defaults.removeObject(forKey: completedKey)
        defaults.removeObject(forKey: seenReleaseKey)
    }
}

// MARK: - Session

/// Runs a list of lessons: the field's text, the keyboard's events, success, the short celebration and moving on.
@MainActor
@Observable
final class LessonSession {
    enum Phase: Equatable {
        /// Waiting for the person to do it.
        case trying
        /// It worked: the check draws on, then the next lesson comes (or `done` on the last).
        case celebrating
        /// The last lesson worked and the celebration is over.
        case done
    }

    static let celebrationDuration: TimeInterval = 1.4

    let lessons: [Lesson]
    private(set) var index: Int
    var text: String = "" {
        didSet { if text != oldValue { evaluate() } }
    }
    private(set) var phase: Phase = .trying
    var isShowingDemo = false
    /// Lessons that worked in this session.
    private(set) var succeededIDs: Set<String> = []
    /// Whether the keyboard answered "listening".
    private(set) var channelReady = false
    private(set) var events: [KeyboardEvent] = []
    var environment: LessonEnvironment
    /// Bumped on each lesson change (the views key their transition on it).
    private(set) var lessonSerial = 0

    @ObservationIgnored var onFinish: (() -> Void)?
    @ObservationIgnored private var observer: KeyboardEventChannel.Observer?
    @ObservationIgnored private var appearObserver: DarwinNotificationObserver?
    @ObservationIgnored private var renewTimer: Timer?
    @ObservationIgnored private var advanceTask: Task<Void, Never>?
    @ObservationIgnored private let scriptedDictation: Bool
    @ObservationIgnored private let persistsProgress: Bool
    @ObservationIgnored private(set) var isListening = false

    init(lessons: [Lesson], start: Int = 0, environment: LessonEnvironment = .ready,
         scriptedDictation: Bool = false, persistsProgress: Bool = true) {
        self.lessons = lessons
        self.index = min(max(start, 0), max(lessons.count - 1, 0))
        self.environment = environment
        self.scriptedDictation = scriptedDictation
        self.persistsProgress = persistsProgress
        if let first = lessons.indices.contains(index) ? lessons[index] : nil { text = first.starterText }
    }

    var current: Lesson? { lessons.indices.contains(index) ? lessons[index] : nil }
    var isLast: Bool { index >= lessons.count - 1 }
    var unmetRequirement: LessonRequirement? { current.flatMap(environment.unmet) }

    /// The main button: Skip while trying, Next once it worked, Done on the last.
    var primaryTitle: String {
        switch phase {
        case .trying: return "Skip"
        case .celebrating, .done: return isLast ? "Done" : "Next"
        }
    }

    var observation: LessonObservation {
        LessonObservation(text: text, starterText: current?.starterText ?? "", events: events, channelReady: channelReady,
                          cleanupStyle: cleanupStyleProvider(), typingLanguageCount: typingLanguageCountProvider(),
                          keyColorTheme: keyColorThemeProvider())
    }

    /// The style the casual check compares against (tests replace it; the App Group is simulator-wide).
    @ObservationIgnored var cleanupStyleProvider: () -> DictationCleanupStyle = { AppGroupConfig.dictationCleanupStyle }
    /// The typing languages that are on (tests replace it).
    @ObservationIgnored var typingLanguageCountProvider: () -> Int = { AppGroupConfig.keyboardLanguages.enabled.count }
    /// The key colours (tests replace it).
    @ObservationIgnored var keyColorThemeProvider: () -> KeyColorTheme = { AppGroupConfig.keyColorTheme }

    // MARK: Listening

    /// Starts listening for keyboard events (the practice screen appeared).
    func start() {
        guard !isListening else { return }
        isListening = true
        observer = KeyboardEventChannel.Observer { [weak self] event in
            MainActor.assumeIsolated { self?.receive(event) }
        }
        // A keyboard that appears after the lesson opened hears "listening" from its reply.
        appearObserver = DarwinNotificationObserver(names: KeyboardDarwinEvent.allCases.map(\.rawValue)) { _ in
            KeyboardEventChannel.announceListening()
        }
        renewTimer = Timer.scheduledTimer(withTimeInterval: KeyboardEventChannel.renewInterval, repeats: true) { _ in
            KeyboardEventChannel.announceListening()
        }
        KeyboardEventChannel.announceListening()
        writeScriptedTranscript()
    }

    /// Stops listening (the screen closed or the app went to the background).
    func stop() {
        guard isListening else { return }
        isListening = false
        observer = nil
        appearObserver = nil
        renewTimer?.invalidate()
        renewTimer = nil
        KeyboardEventChannel.announceStopped()
        #if DEBUG
        if scriptedDictation { AppGroupConfig.defaults.removeObject(forKey: Self.scriptedTranscriptKey) }
        #endif
    }

    /// A keyboard event arrived.
    func receive(_ event: KeyboardEvent) {
        if event == .channelReady {
            channelReady = true
            return
        }
        events.append(event)
        evaluate()
    }

    // MARK: Moving through the lessons

    func primaryAction() {
        if isLast && phase != .trying { finish() } else { advance() }
    }

    /// Skip / Next.
    func advance() {
        if isLast { finish() } else { show(index + 1) }
    }

    func show(_ newIndex: Int) {
        guard lessons.indices.contains(newIndex) else { return }
        advanceTask?.cancel()
        advanceTask = nil
        index = newIndex
        phase = .trying
        isShowingDemo = false
        events = []
        lessonSerial &+= 1
        text = lessons[newIndex].starterText
        writeScriptedTranscript()
    }

    /// Back to the start of this lesson (its starter text, nothing seen yet).
    func retry() { show(index) }


    func finish() {
        advanceTask?.cancel()
        advanceTask = nil
        stop()
        onFinish?()
    }

    private func evaluate() {
        guard phase == .trying, let lesson = current, unmetRequirement == nil, lesson.succeeded(observation) else { return }
        succeed(lesson)
    }

    private func succeed(_ lesson: Lesson) {
        phase = .celebrating
        isShowingDemo = false
        succeededIDs.insert(lesson.id)
        if persistsProgress { LessonProgress.markCompleted(lesson.id) }
        advanceTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(Self.celebrationDuration * 1_000_000_000))
            guard let self, !Task.isCancelled, self.phase == .celebrating else { return }
            if self.isLast { self.phase = .done } else { self.show(self.index + 1) }
        }
    }

    // MARK: Debug: scripted dictation

    /// Voice's synthetic speech (`WebViewDictationEngine.syntheticTranscriptKey`, Debug builds): the keyboard "hears" it.
    static let scriptedTranscriptKey = "debug.syntheticTranscript"

    private func writeScriptedTranscript() {
        #if DEBUG
        guard scriptedDictation, isListening else { return }
        if let transcript = current?.scriptedTranscript {
            AppGroupConfig.defaults.set(transcript, forKey: Self.scriptedTranscriptKey)
        } else {
            AppGroupConfig.defaults.removeObject(forKey: Self.scriptedTranscriptKey)
        }
        #endif
    }
}
