import SwiftUI
import UIKit

// MARK: - Typing

struct TypingSettingsView: View {
    @Environment(AppModel.self) private var model
    @State private var isConfirmingReset = false
    @State private var learnHowIType = AppGroupConfig.learnTouchOffsetsEnabled

    var body: some View {
        @Bindable var settings = model.settings
        StyledPage(title: Page.typing.title) {
            StyledSection(title: "As You Type") {
                StyledToggleRow(title: "Auto-Capitalization",
                                subtitle: "Capitalizes the first word of each sentence.",
                                isOn: $settings.autoCapitalizationEnabled, identifier: "toggle.autoCapitalization")
                StyledToggleRow(title: "Auto-Correction",
                                subtitle: "Fixes misspelled words as you type, including earlier words in the sentence.",
                                isOn: $settings.autocorrectEnabled, identifier: "toggle.autocorrect")
                StyledToggleRow(title: "“.” Shortcut",
                                subtitle: "Double-tapping the space bar inserts a period followed by a space.",
                                isOn: $settings.doubleSpacePeriodEnabled, identifier: "toggle.periodShortcut")
                StyledToggleRow(title: "Character Preview",
                                subtitle: "Shows a larger letter above your finger as you type.",
                                isOn: $settings.keyPopupsEnabled, identifier: "toggle.characterPreview")
            }

            StyledSection(title: "Learning",
                          footer: "Aere learns where your thumbs land on each key, typos you fix the same way twice, and word pairs you use often. It all stays on this iPhone.") {
                StyledToggleRow(title: "Learn How I Type",
                                subtitle: "Adapts the keys to your thumbs after about 20 taps per key.",
                                isOn: $learnHowIType, identifier: "toggle.learnHowIType")
            }

            StyledSection(title: "Dictionary", footer: "Removes words, fixes and touch adjustments the keyboard learned from you.") {
                Button {
                    isConfirmingReset = true
                } label: {
                    HStack {
                        Text("Reset Keyboard Dictionary")
                            .font(.body.weight(.semibold))
                            .foregroundStyle(settings.learnedWordCount > 0 ? AnyShapeStyle(.brandAccent) : AnyShapeStyle(.inkSecondary))
                        Spacer()
                        Text("\(settings.learnedWordCount) \(settings.learnedWordCount == 1 ? "word" : "words")")
                            .font(.subheadline)
                            .foregroundStyle(.inkSecondary)
                    }
                    .rowPadding()
                }
                .styledRowButton()
                .disabled(settings.learnedWordCount == 0)
                .accessibilityIdentifier("button.resetDictionary")
            }
        }
        .onChange(of: learnHowIType) { _, new in AppGroupConfig.learnTouchOffsetsEnabled = new }
        .confirmationDialog("Reset Keyboard Dictionary?", isPresented: $isConfirmingReset, titleVisibility: .visible) {
            Button("Reset Dictionary", role: .destructive) { settings.resetLearnedWords() }
        } message: {
            Text("The keyboard forgets the \(settings.learnedWordCount) words it learned from you.")
        }
        .task {
            // The keyboard learns words while you type, so keep the count fresh while this page is open.
            while !Task.isCancelled {
                settings.refreshLearnedWordCount()
                try? await Task.sleep(for: .seconds(2))
            }
        }
    }
}

// MARK: - Layout

struct LayoutSettingsView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        @Bindable var settings = model.settings
        StyledPage(title: Page.layout.title) {
            StyledSection(title: "Keys") {
                StyledToggleRow(title: "Number Row",
                                subtitle: "Adds a row of numbers above the letters. Also in the ••• menu when unfolded.",
                                isOn: $settings.showNumberRow, identifier: "toggle.numberRow")
                StyledToggleRow(title: "Numbers on Top Row",
                                subtitle: settings.showNumberRow
                                    ? "Not needed while Number Row is on."
                                    : "Shows small 1–0 on Q–P. Touch and hold a key to type its number.",
                                isOn: $settings.showTopRowDigitHints, identifier: "toggle.topRowDigitHints")
                    .disabled(settings.showNumberRow)
                StyledToggleRow(title: "Emoji Key",
                                subtitle: "Shows 😀 next to the space bar to open the emoji keyboard.",
                                isOn: $settings.showEmojiKey, identifier: "toggle.emojiKey")
            }

            StyledSection(title: "Bottom Row",
                          footer: "The 🌐 key shows whenever iPhone doesn't already show one below the keyboard.") {
                PageLink(page: .bottomRow, subtitle: bottomRowSummary(settings.bottomRowLayout))
            }

            StyledSection(title: "Passwords & Privacy",
                          footer: "iOS only lets Apple's keyboard show AutoFill, so the button switches to your next keyboard. Keep English (US) right after Aere in Settings › General › Keyboard › Keyboards. In password, code and card fields Aere never predicts, learns, dictates or logs what you type.") {
                StyledToggleRow(title: "Passwords Button",
                                subtitle: "Shows 🔑 Passwords in login, password and verification-code fields.",
                                isOn: $settings.showPasswordsChip, identifier: "toggle.passwordsChip")
            }

            StyledSection(title: "When Unfolded",
                          footer: "When you turn iPhone Duo, the keyboard switches between these by itself. The ••• menu above the keys (Split / Full) changes the one for the way the screen is turned. Changes here apply the next time the keyboard appears.") {
                StyledToggleRow(title: "Split in Landscape",
                                subtitle: "Splits the keys in two halves for thumb typing while the unfolded screen is wide.",
                                isOn: $settings.splitKeyboardLandscape, identifier: "toggle.splitKeyboardLandscape")
                StyledToggleRow(title: "Split in Portrait",
                                subtitle: "Splits the keys while the unfolded screen is turned upright. Off: one full-width keyboard.",
                                isOn: $settings.splitKeyboardPortrait, identifier: "toggle.splitKeyboardPortrait")
            }

            KeysSettingsSection() // keys: delete-swipe, symbols on letters, shortcodes, one-handed
            KeyLookSettingsSection() // key colours and key flicks
        }
    }

    /// "Default", or what was changed: "Custom keys · Key height L".
    private func bottomRowSummary(_ layout: BottomRowLayout?) -> String {
        guard let layout else { return "Default · Key height M" }
        let defaults = BottomRowLayout.seeded(showEmojiKey: layout.contains(.emoji), needsGlobe: model.settings.keyboardNeedsGlobe)
        let keys = layout.keys == defaults.keys ? "Default keys" : "Custom keys"
        return "\(keys) · Key height \(layout.heightPreset.rawValue)"
    }
}

// MARK: - Dictation

struct DictationSettingsView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        @Bindable var settings = model.settings
        let monitor = model.monitor
        StyledPage(title: Page.dictation.title) {
            StyledSection(title: "How to Dictate") {
                HStack(alignment: .top, spacing: 12) {
                    IconTile(systemName: "mic.fill")
                    VStack(alignment: .leading, spacing: 3) {
                        Text("Tap 🎤 in the suggestion bar to dictate.")
                            .font(.body).foregroundStyle(.ink)
                        Text("Tap ✓ to insert, ✕ to cancel.")
                            .font(.subheadline).foregroundStyle(.inkSecondary)
                    }
                }
                .rowPadding()
                .accessibilityElement(children: .combine)
                .accessibilityIdentifier("dictation.howTo")
            }

            VoiceSettingsSection()

            if KeyboardParakeetPlan.current().isUnavailableOnThisIPhone {
                // Where Parakeet can't run it isn't mentioned: Apple's speech is the model, shown plainly.
                StyledSection(title: "Speech Model",
                              footer: "Aere uses Apple's newest on-device speech model when it's on your iPhone, and the classic on-device recognizer until then.") {
                    speechModelRow
                }
            } else {
            StyledSection(title: "Speech Model",
                          footer: "Parakeet, NVIDIA's speech model, writes the final text inside the keyboard on iPhones that can run it. Apple's speech always shows the live words, and writes the text whenever Parakeet can't. Aere uses Apple's newest on-device speech model when it's on your iPhone, and the classic on-device recognizer until then.") {
                StyledChoiceRow(title: "Final Text", options: KeyboardParakeetSettings.pickerOptions(),
                                optionTitle: { $0.title }, selection: engineChoice,
                                identifier: "dictation.speechEngine")
                ParakeetStatusRow()
                speechModelRow
            }
            }

            StyledSection(title: "Cleanup") {
                PageLink(page: .cleanup,
                         subtitle: settings.dictationCleanupEnabled ? settings.dictationCleanupStyle.title : "Off")
            }

            // words: My Words, learned fixes, history
            StyledSection(title: "Your Words") {
                PageLink(page: .myWords, subtitle: AppGroupConfig.myWordsEnabled ? "\(AppGroupConfig.vocabularyTerms.count) words, \(AppGroupConfig.wordReplacements.count) replacements" : "Off")
                PageLink(page: .learned, subtitle: AppGroupConfig.learnFromDictationEdits ? "\(DictationLearningRule.active(AppGroupConfig.learnedDictationFixes).count) fixes" : "Off")
                PageLink(page: .history, subtitle: AppGroupConfig.dictationHistoryEnabled ? "On" : "Off")
            }

            StyledSection(title: "Translate") {
                PageLink(page: .translate,
                         subtitle: AppGroupConfig.dictationTranslateTarget.map { "Into \(DictationTranslation.displayName($0))" } ?? "Off")
            }

            StyledSection(title: "Permissions",
                          footer: "Dictation needs both. If you turned one off, turn it on in Settings.") {
                PermissionRow(title: "Microphone", systemImage: "mic", state: monitor.microphone,
                              identifier: "permission.microphone") {
                    Task { await monitor.requestMicrophone() }
                }
                PermissionRow(title: "Speech Recognition", systemImage: "waveform", state: monitor.speechRecognition,
                              identifier: "permission.speech") {
                    Task { await monitor.requestSpeechRecognition() }
                }
            }

            StyledSection(title: "Apple Dictation") {
                StyledToggleRow(title: "Apple Dictation Key",
                                subtitle: "Also shows Apple's microphone below the keyboard. Leave off to avoid two mic buttons.",
                                isOn: $settings.showSystemDictationKey, identifier: "toggle.systemDictationKey")
            }

            StyledSection(title: "Privacy",
                          footer: "Dictation needs Full Access and a language your iPhone can recognize on device.") {
                HStack(alignment: .top, spacing: 12) {
                    IconTile(systemName: "lock.fill")
                    Text("Dictation happens on your iPhone. Audio and text never leave the device.")
                        .font(.body).foregroundStyle(.ink)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .rowPadding()
                .accessibilityElement(children: .combine)
            }
        }
        .onAppear {
            monitor.refreshPermissions()
            monitor.prepareSpeechModel()
            ParakeetModelDownload.shared.startIfWanted()
        }
    }

    /// The Final Text picker. Picking stores an explicit choice (so "chose Apple" is kept apart from "never chose"):
    /// Parakeet starts the download; Apple stops it and frees the space, as Hex does when its switch goes off.
    private var engineChoice: Binding<KeyboardSpeechEngine> {
        let settings = model.settings
        return Binding(
            get: { settings.speechEngine },
            set: { engine in
                // Parakeet isn't offered where the iPhone can't run it; never store it there.
                guard KeyboardParakeetSettings.pickerOptions().contains(engine) else { return }
                settings.speechEngineChoice = engine
                switch engine {
                case .parakeet: ParakeetModelDownload.shared.requestDownload()
                case .apple: ParakeetModelDownload.shared.stopAndDelete()
                }
            }
        )
    }

    private var speechModelRow: some View {
        let monitor = model.monitor
        return HStack(alignment: .top, spacing: 12) {
            IconTile(systemName: "waveform.badge.mic")
            VStack(alignment: .leading, spacing: 3) {
                Text(monitor.speechModel?.displayName ?? "On-device speech")
                    .font(.body).foregroundStyle(.ink)
                Text(speechModelStatusText)
                    .font(.subheadline).foregroundStyle(.inkSecondary)
            }
        }
        .rowPadding()
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("dictation.speechModel")
    }

    private var speechModelStatusText: String {
        let monitor = model.monitor
        switch monitor.speechModelStatus {
        case .installed: return "Ready, runs on device"
        case .downloading:
            if let p = monitor.speechModelProgress { return "Downloading… \(Int(p * 100))%" }
            return "Downloading…"
        case .downloadable: return "Not downloaded yet: using the classic recognizer"
        case .unsupportedLanguage: return "Not available for your language: using the classic recognizer"
        case .unsupportedOS: return "Needs iOS 26: using the classic recognizer"
        case nil: return "Checking…"
        }
    }
}

/// Which engine writes the final text and why: Parakeet's download, what the keyboard last said about it, or why
/// it's Apple (`ParakeetStatus`). On Home, in Settings › Dictation and in onboarding's Try It step.
struct ParakeetStatusRow: View {
    /// The Download / Stop buttons (off in onboarding, which has its own).
    var showsActions = true
    @State private var download = ParakeetModelDownload.shared
    @State private var keyboardState = KeyboardParakeetSettings().keyboardState?.state
    @State private var keyboardDetail = KeyboardParakeetSettings().keyboardState?.detail ?? ""
    @State private var plan = KeyboardParakeetPlan.current()

    var body: some View {
        let status = ParakeetStatus.resolve(plan: plan, download: download.state, consent: download.consent,
                                            keyboard: keyboardState, detail: keyboardDetail)
        HStack(alignment: .top, spacing: 12) {
            IconTile(systemName: status.title == "Parakeet" ? "bolt.fill" : "waveform")
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 8) {
                    Text(status.title).font(.body).foregroundStyle(.ink)
                    Spacer(minLength: 8)
                    StatusTag(text: status.tag, tone: status.tone.tagTone)
                }
                if let progress = status.progress {
                    StyledProgressBar(value: progress).padding(.vertical, 2)
                }
                Text(status.detail)
                    .font(.footnote).foregroundStyle(.inkSecondary)
                    .fixedSize(horizontal: false, vertical: true)
                if showsActions, !status.actions.isEmpty {
                    HStack(spacing: 10) {
                        ForEach(status.actions, id: \.self) { action in
                            button(action)
                        }
                    }
                    .padding(.top, 2)
                }
            }
        }
        .rowPadding()
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("parakeet.status")
        .task {
            // The download moves and the keyboard reports in while this is on screen.
            while !Task.isCancelled {
                download.refresh()
                let next = KeyboardParakeetSettings().keyboardState
                if next?.state != keyboardState { keyboardState = next?.state }
                if (next?.detail ?? "") != keyboardDetail { keyboardDetail = next?.detail ?? "" }
                let nextPlan = KeyboardParakeetPlan.current()
                if nextPlan != plan { plan = nextPlan }
                try? await Task.sleep(for: .seconds(1))
            }
        }
    }

    @ViewBuilder
    private func button(_ action: ParakeetStatus.Action) -> some View {
        switch action {
        case .download:
            Button("Download") { download.requestDownload() }
            .secondaryButtonStyle(compact: true)
            .fixedSize()
            .accessibilityIdentifier("parakeet.download")
        case .downloadNow:
            Button("Use Cellular") { download.downloadNow() }
                .secondaryButtonStyle(compact: true)
                .fixedSize()
                .accessibilityIdentifier("parakeet.downloadNow")
        case .stop:
            Button("Stop") { download.useAppleForNow() }
                .textButtonStyle(secondary: true)
                .fixedSize()
                .accessibilityIdentifier("parakeet.stop")
        }
    }
}

extension ParakeetStatus.Tone {
    var tagTone: StatusTag.Tone {
        switch self {
        case .ok: return .ok
        case .warning: return .warning
        case .neutral: return .neutral
        }
    }
}

/// Microphone / Speech Recognition row: status tag, then "Allow" (not asked yet) or "Open Settings"
/// (turned off; iOS won't ask twice).
struct PermissionRow: View {
    var title: String
    var systemImage: String
    var state: PermissionState
    var identifier: String
    var request: () -> Void

    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 12) {
                label
                Spacer(minLength: 8)
                tag
                actionButton
            }
            // Narrow screens (the Duo's outer screen): the tag moves under the title so the button stays inline.
            HStack(spacing: 12) {
                HStack(alignment: .top, spacing: 12) {
                    IconTile(systemName: systemImage)
                    VStack(alignment: .leading, spacing: 6) {
                        titleText
                        tag
                    }
                }
                Spacer(minLength: 8)
                actionButton
            }
            VStack(alignment: .leading, spacing: 10) {
                HStack { label; Spacer(); tag }
                actionButton
            }
        }
        .rowPadding()
        .accessibilityIdentifier(identifier)
    }

    private var titleText: some View {
        Text(title).font(.body).foregroundStyle(.ink)
    }

    private var label: some View {
        HStack(spacing: 12) {
            IconTile(systemName: systemImage)
            titleText
        }
    }

    private var tag: some View {
        StatusTag(text: state.tagText, tone: state.tagTone)
    }

    @ViewBuilder
    private var actionButton: some View {
        switch state {
        case .granted:
            EmptyView()
        case .notDetermined:
            Button("Allow", action: request)
                .secondaryButtonStyle(compact: true)
                .fixedSize()
                .accessibilityIdentifier("\(identifier).allow")
        case .denied:
            Button("Open Settings") { KeyboardStatusMonitor.openAppSettings() }
                .secondaryButtonStyle(compact: true)
                .fixedSize()
                .accessibilityIdentifier("\(identifier).openSettings")
        }
    }
}

// MARK: - Sounds & Haptics

struct FeedbackSettingsView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        @Bindable var settings = model.settings
        StyledPage(title: Page.sounds.title) {
            StyledSection(title: "Haptics", footer: "Plays a light tap as you type.") {
                ForEach(HapticIntensity.allCases) { level in
                    Button {
                        settings.hapticIntensity = level
                        Self.previewHaptic(level)
                    } label: {
                        HStack {
                            Text(level.title).font(.body).foregroundStyle(.ink)
                            Spacer()
                            if settings.hapticIntensity == level {
                                Image(systemName: "checkmark")
                                    .font(.body.weight(.bold))
                                    .foregroundStyle(.brandAccent)
                            }
                        }
                        .rowPadding()
                    }
                    .styledRowButton()
                    .accessibilityAddTraits(settings.hapticIntensity == level ? .isSelected : [])
                    .accessibilityIdentifier("picker.haptics.\(level.rawValue)")
                }
            }
            .accessibilityIdentifier("picker.haptics")

            StyledSection(title: "Sound") {
                StyledToggleRow(title: "Sound", subtitle: "Plays a click as you type.",
                                isOn: $settings.keyClickSound, identifier: "toggle.keyClickSound")
            }
        }
    }

    static func previewHaptic(_ level: HapticIntensity) {
        switch level {
        case .off:
            break
        case .light:
            UIImpactFeedbackGenerator(style: .soft).impactOccurred(intensity: 0.62)
        case .medium:
            UIImpactFeedbackGenerator(style: .light).impactOccurred(intensity: 0.84)
        case .strong:
            UIImpactFeedbackGenerator(style: .rigid).impactOccurred(intensity: 0.90)
        }
    }
}

// MARK: - Appearance

struct AppearanceSettingsView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        @Bindable var settings = model.settings
        StyledPage(title: Page.appearance.title) {
            StyledSection(title: "Dictation",
                          footer: "How the suggestion bar shows your voice while you dictate. Key colors are on the Layout page.") {
                StyledChoiceRow(title: "Dictation Effect", options: DictationVisualStyle.allCases, optionTitle: \.title,
                                selection: $settings.dictationVisualStyle, identifier: "picker.dictationEffect")
            }
        }
    }
}

// MARK: - Keyboard Tips

struct KeyboardTipsView: View {
    private struct Tip: Identifiable {
        var symbol: String
        var title: String
        var detail: String
        var id: String { title }
    }

    private let tips: [Tip] = [
        Tip(symbol: "arrow.left.and.right", title: "Move the cursor",
            detail: "Touch and hold the space bar, then slide your finger."),
        Tip(symbol: "character", title: "Accents and numbers",
            detail: "Touch and hold a letter to see accents. With Numbers on Top Row on, hold Q–P for 1–0."),
        Tip(symbol: "scribble", title: "Slide to type",
            detail: "Slide your finger from letter to letter without lifting it."),
        Tip(symbol: "textformat.123", title: "Quick numbers",
            detail: "Touch 123, slide to a number or symbol, and lift. You're back on letters."),
        Tip(symbol: "magnifyingglass", title: "Emoji search",
            detail: "Tap 😀, then Search Emoji, and type what you're looking for."),
        Tip(symbol: "mic", title: "Dictate",
            detail: "Tap 🎤 in the suggestion bar. Tap ✓ to insert, ✕ to cancel."),
        Tip(symbol: "rectangle.split.2x1", title: "Split and number row",
            detail: "When iPhone Duo is unfolded, tap ••• in the suggestion bar."),
        // keys
        Tip(symbol: "delete.left", title: "Delete whole words",
            detail: "Touch and hold delete, then slide left. The bar shows what will go. Lift to delete; tap Restore to undo."),
        Tip(symbol: "character.cursor.ibeam", title: "Editing keys",
            detail: "Tap ••• in the suggestion bar, then Edit: arrows, word and line jumps, Select, Copy, Paste and Clear All."),
        Tip(symbol: "keyboard.onehanded.right", title: "One-handed keyboard",
            detail: "Tap ••• then One-Handed. The arrow moves the keys to the other side; the other button goes back to full width."),
        Tip(symbol: "face.smiling", title: "Emoji shortcodes",
            detail: "Type a colon and a word, like :pizza, then tap 🍕 in the suggestion bar."),
        Tip(symbol: "eyeglasses", title: "Incognito",
            detail: "Tap ••• then Incognito. Aere stops learning and keeping what you type. The space bar says incognito while it's on."),
    ]

    var body: some View {
        StyledPage(title: Page.tips.title) {
            StyledSection(title: "Tips") {
                ForEach(tips) { tip in
                    HStack(alignment: .top, spacing: 12) {
                        IconTile(systemName: tip.symbol)
                        VStack(alignment: .leading, spacing: 3) {
                            Text(tip.title).font(.body.weight(.semibold)).foregroundStyle(.ink)
                            Text(tip.detail).font(.subheadline).foregroundStyle(.inkSecondary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                    .rowPadding()
                    .accessibilityElement(children: .combine)
                }
            }
        }
    }
}
