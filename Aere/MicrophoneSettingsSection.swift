import SwiftUI

/// Settings › Dictation › "Microphone": which microphone dictation records from while a headset, AirPods or a car is
/// connected, and Voice Isolation. Both write the App Group at once (`AppGroupConfig.microphoneChoice`,
/// `AppGroupConfig.voiceIsolationEnabled`); the keyboard reads them as each dictation starts, and the app's own
/// recorder follows them too (`MicrophoneRoute`). After Hex (MIT): `MicrophoneChoice`, `VoiceIsolationSettings`.
struct MicrophoneSettingsSection: View {
    @State private var choice = AppGroupConfig.microphoneChoice
    @State private var voiceIsolation = AppGroupConfig.voiceIsolationEnabled

    var body: some View {
        StyledSection(title: "Microphone",
                      footer: "Voice Isolation turns on the iPhone's echo cancellation and noise suppression while you dictate. It helps on a call, in a car or near a speaker, and can make a quiet voice softer.") {
            StyledChoiceRow(title: "Microphone", options: MicrophoneChoice.allCases, optionTitle: { $0.title },
                            selection: $choice, identifier: "dictation.microphone")
                .onChange(of: choice) { _, value in AppGroupConfig.microphoneChoice = value }
            Text(choice.detail)
                .font(.footnote)
                .foregroundStyle(.inkSecondary)
                .frame(maxWidth: .infinity, alignment: .leading)
                .rowPadding()
                .accessibilityIdentifier("dictation.microphone.detail")
            StyledToggleRow(title: "Voice Isolation",
                            subtitle: "Filters out the sound around you and other voices.",
                            isOn: $voiceIsolation, identifier: "toggle.voiceIsolation")
                .onChange(of: voiceIsolation) { _, on in AppGroupConfig.voiceIsolationEnabled = on }
        }
    }
}
