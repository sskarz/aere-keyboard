import Foundation

/// Launch arguments used by UI tests and screenshots. Only honoured in DEBUG builds.
///
/// - `--focus-test-field`: focus the Try It field on launch (implies `--skip-onboarding`).
/// - `--prefill-text <text>`: put text in the Try It field.
/// - `--skip-onboarding` / `--show-onboarding`: force onboarding off / on for this launch.
/// - `--reset-onboarding`: forget that onboarding was completed (it shows again).
/// - `--developer`: show the Developer menu for this launch.
/// - `--reset-developer`: re-hide a Developer menu that was unlocked from About.
/// - `--open-page <page>`: open a page on launch (`typing`, `layout`, … see `Page`), for screenshots.
/// - `--onboarding-step <0-6>`: open onboarding at this step (implies `--show-onboarding`), for screenshots. The
///   numbers are `OnboardingView.Step`'s: 0 welcome, 5 the speech model (shown second), 1 add keyboard,
///   2 Full Access, 3 dictation, 4 try it, 6 the "Try it" lessons (last).
/// - `--open-lesson <id>`: open the lesson practice on one lesson (`Lesson.id`, e.g. `changeOfMind`; `all` for every
///   lesson from the first), for screenshots and the lesson UI tests.
/// - `--show-pending-lessons`: also show the lessons for features still being built (Tier A, hidden otherwise).
/// - `--lesson-scripted-dictation`: in each dictation lesson 🎤 "hears" the lesson's sentence
///   through voice's synthetic speech (`debug.syntheticTranscript`, like `--synthetic-transcript`, written per lesson), so
///   the lesson UI tests dictate in the simulator (no speech model there) through the real live path.
/// - `--lesson-no-dictation`: treat dictation as not set up (no Full Access), to check that the lessons explain or
///   skip it.
/// - `--reset-lessons`: forget which lessons were done and seen (Home's What's New offers them again).
/// - `--lessons-seen-release <n>`: with `--reset-lessons`, as if the lessons up to release n were seen (What's New
///   after an update from that release).
/// - `--no-model-download`: never start the Parakeet download on its own (tests). Every other flag here implies it,
///   and so does running as the unit tests' host, so a test run never fetches 464 MB unasked.
/// - `--simulate-cellular` / `--simulate-low-space`: show the speech model step and status as if on cellular, or with
///   800 MB free (screenshots; the network itself isn't changed).
/// - `--simulate-keyboard-limit <MB|clear>` / `--simulate-device-memory <GB|clear>`: stand in for the keyboard's measured
///   memory limit, or this iPhone's memory, so the simulator shows the screens of an iPhone that can't run Parakeet.
///
/// - `--synthetic-transcript <script>`: the keyboard's dictation "hears" this script instead of the microphone
///   (`debug.syntheticTranscript`, see `SyntheticSpeechBackend`); a launch without it clears it.
///
/// - `--typing-languages <codes>` (e.g. `es,en`) with optional `--bilingual 0|1`: the keyboard's typing languages for
///   this launch (UI tests). A later launch without it puts back English alone if a launch had set them.
///
/// The Scribble gallery has its own DEBUG hook, `--scribble-gallery [page]` (see ScribbleGallery.swift).
struct LaunchOptions: Equatable {
    var focusTestField = false
    var prefillText: String?
    var skipOnboarding = false
    var showOnboarding = false
    var resetOnboarding = false
    var developer = false
    var resetDeveloper = false
    var openPage: String?
    var onboardingStep: Int?
    var noModelDownload = false
    var simulateCellular = false
    var simulateLowSpace = false
    var simulateKeyboardLimit: String?
    var simulateDeviceMemory: String?
    // onboarding: the "Try it" lessons
    var openLesson: String?
    var showPendingLessons = false
    var lessonScriptedDictation = false
    var lessonNoDictation = false
    var resetLessons = false
    var lessonsSeenRelease: Int?
    var syntheticTranscript: String?
    /// `--typing-languages` / `--bilingual` (UI tests): nil leaves the user's languages alone.
    var typingLanguages: KeyboardLanguageSettings?
    /// Running as the unit tests' host app: never downloads, not even a download the person agreed to earlier on
    /// this simulator (it would fetch 464 MB, and land files in the App Group, while the tests run).
    var isUnitTestHost = false

    init(arguments: [String], environment: [String: String] = ProcessInfo.processInfo.environment) {
        isUnitTestHost = environment["XCTestConfigurationFilePath"] != nil
        focusTestField = arguments.contains("--focus-test-field")
        if let index = arguments.firstIndex(of: "--prefill-text"), arguments.indices.contains(index + 1) {
            prefillText = arguments[index + 1]
        }
        onboardingStep = Self.value(after: "--onboarding-step", in: arguments).flatMap(Int.init)
        showOnboarding = arguments.contains("--show-onboarding") || onboardingStep != nil
        // The live keyboard tests need the keyboard on screen right after launch.
        skipOnboarding = !showOnboarding && (arguments.contains("--skip-onboarding") || focusTestField)
        resetOnboarding = arguments.contains("--reset-onboarding")
        developer = arguments.contains("--developer")
        resetDeveloper = arguments.contains("--reset-developer")
        openPage = Self.value(after: "--open-page", in: arguments)
        syntheticTranscript = Self.value(after: "--synthetic-transcript", in: arguments)
        if let codes = Self.value(after: "--typing-languages", in: arguments) {
            let languages = codes.split(separator: ",").compactMap { KeyboardLanguage(rawValue: String($0)) }
            if !languages.isEmpty {
                typingLanguages = KeyboardLanguageSettings(
                    enabled: languages, bilingualTyping: Self.value(after: "--bilingual", in: arguments) != "0")
            }
        }
        simulateCellular = arguments.contains("--simulate-cellular")
        simulateLowSpace = arguments.contains("--simulate-low-space")
        simulateKeyboardLimit = Self.value(after: "--simulate-keyboard-limit", in: arguments)
        simulateDeviceMemory = Self.value(after: "--simulate-device-memory", in: arguments)
        openLesson = Self.value(after: "--open-lesson", in: arguments)
        showPendingLessons = arguments.contains("--show-pending-lessons")
        lessonScriptedDictation = arguments.contains("--lesson-scripted-dictation")
        lessonNoDictation = arguments.contains("--lesson-no-dictation")
        resetLessons = arguments.contains("--reset-lessons")
        lessonsSeenRelease = Self.value(after: "--lessons-seen-release", in: arguments).flatMap(Int.init)
        noModelDownload = arguments.contains("--no-model-download") || focusTestField || prefillText != nil
            || skipOnboarding || showOnboarding || resetOnboarding || developer || resetDeveloper || openPage != nil
            || simulateCellular || simulateLowSpace || openLesson != nil || lessonScriptedDictation || resetLessons
            || showPendingLessons || lessonNoDictation || simulateKeyboardLimit != nil || simulateDeviceMemory != nil
    }

    /// Whether the app may start the Parakeet download without being asked (see `ParakeetDownloadPolicy`).
    var allowsAutomaticModelDownload: Bool {
        !noModelDownload && !isUnitTestHost
    }

    private static func value(after flag: String, in arguments: [String]) -> String? {
        guard let index = arguments.firstIndex(of: flag), arguments.indices.contains(index + 1) else { return nil }
        return arguments[index + 1]
    }

    static let current: LaunchOptions = {
        #if DEBUG
        return LaunchOptions(arguments: ProcessInfo.processInfo.arguments)
        #else
        return LaunchOptions(arguments: [])
        #endif
    }()
}
