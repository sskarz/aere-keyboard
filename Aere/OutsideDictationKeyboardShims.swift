import Foundation

// The app compiles a few keyboard files unchanged for "Dictate with Aere" (SpeechRecognitionBackends, KeyboardParakeet,
// SpokenSymbols, SpokenFormatting, DictationVocabulary, KeyboardBarFeatures, EmojiData). They name two keyboard types
// whose files would drag in the whole keyboard (WebViewDictationEngine.swift, SmartChips.swift). These copies stand
// in for them in the app target ONLY; the keyboard and the tests keep the originals. Keep them in step, and delete a
// copy here if its original file ever joins the app target (the build then fails with a duplicate).

/// Copy of `DictationEngineError` (AereKeyboard/WebViewDictationEngine.swift), which `ClassicSpeechBackend` throws.
enum DictationEngineError: LocalizedError {
    case speechRecognizerUnavailable
    case onDeviceRecognitionUnavailable
    case noTranscript

    var errorDescription: String? {
        switch self {
        case .speechRecognizerUnavailable:
            return "Dictation isn't available right now. Try again in a moment."
        case .onDeviceRecognitionUnavailable:
            return "On-device dictation isn't available for this language"
        case .noTranscript:
            return "No speech detected."
        }
    }
}

/// The curated word → emoji table of `EmojiSuggester` (AereKeyboard/SmartChips.swift), which `SpokenSymbols` reads
/// for spoken emoji ("laugh emoji").
enum EmojiSuggester {
    static let curated: [String: String] = [
        "love": "❤️", "lol": "😂", "haha": "😂", "lmao": "😂", "happy": "😊", "sad": "😢", "cry": "😭",
        "ok": "👌", "okay": "👌", "yes": "👍", "thanks": "🙏", "thank": "🙏", "please": "🙏", "congrats": "🎉",
        "congratulations": "🎉", "party": "🎉", "birthday": "🎂", "fire": "🔥", "cool": "😎", "wow": "😮",
        "omg": "😱", "kiss": "😘", "hug": "🤗", "think": "🤔", "sleep": "😴", "tired": "😴", "angry": "😠",
        "mad": "😠", "sick": "🤒", "money": "💰", "coffee": "☕️", "beer": "🍺", "wine": "🍷", "pizza": "🍕",
        "cake": "🎂", "dog": "🐶", "cat": "🐱", "sun": "☀️", "rain": "🌧️", "snow": "❄️", "heart": "❤️",
        "home": "🏠", "car": "🚗", "music": "🎵", "phone": "📱", "work": "💼", "gym": "💪", "strong": "💪",
        "win": "🏆", "smile": "😄", "laugh": "😂", "wink": "😉", "hot": "🥵", "cold": "🥶", "eyes": "👀",
        "100": "💯", "perfect": "💯", "clap": "👏", "pray": "🙏", "star": "⭐️", "sorry": "😔", "nice": "👍",
        "great": "👍", "awesome": "🤩", "yay": "🥳", "hello": "👋", "hi": "👋", "bye": "👋", "goodnight": "🌙",
    ]
}
