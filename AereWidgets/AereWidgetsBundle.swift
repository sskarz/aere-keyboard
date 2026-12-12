import SwiftUI
import WidgetKit

/// Aere's widget extension: the Live Activity of a dictation made outside the keyboard, and the Control Center /
/// Lock Screen "Dictate" control. The recording happens in the app (`Aere/OutsideDictationController.swift`).
@main
struct AereWidgetsBundle: WidgetBundle {
    var body: some Widget {
        AereDictationLiveActivity()
        AereDictationControl()
    }
}
