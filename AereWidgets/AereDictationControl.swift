import AppIntents
import SwiftUI
import WidgetKit

/// Control Center, the Lock Screen and the Action button's Controls list: "Dictate" runs `DictateWithAereIntent` (the
/// same intent as Siri and Shortcuts), which records in the app with a Live Activity. Press again to finish.
/// After Hex's `ios/HEXWidgets/HexDictationControl.swift` (github.com/anomalyco/hex, MIT).
struct AereDictationControl: ControlWidget {
    static let kind = "com.sanskarthapa.aere.control.dictate"

    var body: some ControlWidgetConfiguration {
        StaticControlConfiguration(kind: Self.kind) {
            ControlWidgetButton(action: DictateWithAereIntent()) {
                Label("Dictate", systemImage: "mic")
                Text("Aere")
            }
        }
        .displayName("Dictate with Aere")
        .description("Records on your phone, then copies the text for the Aere keyboard to paste.")
    }
}
