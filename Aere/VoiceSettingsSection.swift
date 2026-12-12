import SwiftUI

/// Settings › Dictation › "While You Speak" and "Voice Commands": live words in the field, open mic, commands, edit by
/// voice and formatting. Each switch writes the App Group at once (`AppGroupConfig.voice…`), which the keyboard reads at
/// the start of each dictation.
struct VoiceSettingsSection: View {
    @State private var liveText = AppGroupConfig.voiceLiveTextEnabled
    @State private var openMic = AppGroupConfig.voiceOpenMicEnabled
    @State private var commands = AppGroupConfig.voiceCommandsEnabled
    @State private var edit = AppGroupConfig.voiceEditEnabled
    @State private var formatting = AppGroupConfig.voiceFormattingEnabled

    var body: some View {
        StyledSection(title: "While You Speak",
                      footer: "Open mic keeps listening through pauses. The microphone stays on until you say “stop”, tap ✓ or leave the text box.") {
            StyledToggleRow(title: "Show Words in the Text Box",
                            subtitle: "Words appear in the text box while you speak. The finished text replaces them when you stop.",
                            isOn: $liveText, identifier: "toggle.voiceLiveText")
                .onChange(of: liveText) { _, on in AppGroupConfig.voiceLiveTextEnabled = on }
            StyledToggleRow(title: "Double-Tap 🎤 for Open Mic",
                            subtitle: "Double-tap the mic to keep listening. Say “stop” to end.",
                            isOn: $openMic, identifier: "toggle.voiceOpenMic")
                .onChange(of: openMic) { _, on in AppGroupConfig.voiceOpenMicEnabled = on }
            StyledToggleRow(title: "Write Numbers, Lists and Emails",
                            subtitle: "“five thirty” → 5:30, “one milk two eggs” → a list, “sam at gmail dot com” → sam@gmail.com.",
                            isOn: $formatting, identifier: "toggle.voiceFormatting")
                .onChange(of: formatting) { _, on in AppGroupConfig.voiceFormattingEnabled = on }
            FieldWordsToggleRow() // ContextSmartsToggleRows.swift
        }

        StyledSection(title: "Voice Commands",
                      footer: "Say a command on its own, with a short pause before and after. Mid-sentence, “send” and “delete” are just words.") {
            StyledToggleRow(title: "Voice Commands",
                            subtitle: "“Delete that”, “delete”, “clear”, “clear all”, “undo”, “stop”, and “send” where the return key says Send.",
                            isOn: $commands, identifier: "toggle.voiceCommands")
                .onChange(of: commands) { _, on in AppGroupConfig.voiceCommandsEnabled = on }
            StyledToggleRow(title: "Edit by Voice",
                            subtitle: "Right after a dictation, or with text selected, say “change Saturday to Sunday”, “make it shorter” or “add a pizza emoji”. Or select text with two thumbs and tap Edit.",
                            isOn: $edit, identifier: "toggle.voiceEdit")
                .onChange(of: edit) { _, on in AppGroupConfig.voiceEditEnabled = on }
        }

        MicrophoneSettingsSection() // Microphone and Voice Isolation (MicrophoneSettingsSection.swift)
    }
}

extension View {
    /// DEBUG only: `--notes-test` replaces the app's UI with a Notes-like page (a full-screen text view, focused), for
    /// the voice demos and UI tests: words in the field show above the keyboard. A no-op otherwise (and in Release).
    @ViewBuilder
    func notesTestLaunchOverride() -> some View {
        #if DEBUG
        if ProcessInfo.processInfo.arguments.contains("--notes-test") {
            NotesTestPage()
        } else {
            self
        }
        #else
        self
        #endif
    }
}

#if DEBUG
private struct NotesTestPage: UIViewRepresentable {
    func makeUIView(context: Context) -> UITextView {
        let view = UITextView()
        view.font = .systemFont(ofSize: 20)
        view.textContainerInset = UIEdgeInsets(top: 80, left: 16, bottom: 16, right: 16)
        view.accessibilityIdentifier = "notesTestField"
        let arguments = ProcessInfo.processInfo.arguments
        if let index = arguments.firstIndex(of: "--prefill-text"), arguments.indices.contains(index + 1) {
            view.text = arguments[index + 1]
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { view.becomeFirstResponder() }
        return view
    }

    func updateUIView(_ uiView: UITextView, context: Context) {}
}
#endif
