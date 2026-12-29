import AppIntents
import SwiftUI

/// Smart Suggestions › Save with the Action Button: how to reach "Save Clipboard to Aere" from any app.
struct ClipboardShortcutSheet: View {
    @Environment(\.dismiss) private var dismiss

    private struct Step: Identifiable {
        let id: String
        let symbol: String
        let title: String
        let detail: String
    }

    private let steps: [Step] = [
        Step(id: "action", symbol: "button.horizontal.top.press", title: "Action Button",
             detail: "Settings › Action Button › Shortcut › Choose a Shortcut › Aere › Save Clipboard."),
        Step(id: "backtap", symbol: "hand.tap", title: "Back Tap",
             detail: "In Shortcuts, make a shortcut with Aere › Save Clipboard. Then Settings › Accessibility › Touch › Back Tap › Double Tap › that shortcut."),
        Step(id: "recipe", symbol: "doc.on.clipboard", title: "Without Opening Aere",
             detail: "In Shortcuts, add Get Clipboard, then Save Clipboard to Aere with Clipboard as its Text. Use that shortcut instead."),
    ]

    var body: some View {
        NavigationStack {
            StyledPage(title: "Save Clipboard") {
                StyledSection(footer: "This saves whatever you copied, even a password. If an app marked the copy as secret, Aere skips it, but Get Clipboard doesn't pass that mark on.") {
                    ForEach(steps) { step in
                        HStack(alignment: .top, spacing: 12) {
                            IconTile(systemName: step.symbol)
                            VStack(alignment: .leading, spacing: 3) {
                                Text(step.title).font(.headline).foregroundStyle(.ink)
                                Text(step.detail).font(.subheadline).foregroundStyle(.inkSecondary)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                        }
                        .rowPadding()
                        .accessibilityElement(children: .combine)
                        .accessibilityIdentifier("clipboard.step.\(step.id)")
                    }
                }
                StyledSection(title: "Shortcuts") {
                    ShortcutsLink()
                        .shortcutsLinkStyle(.automaticOutline)
                        .rowPadding()
                }
            }
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                        .accessibilityIdentifier("clipboard.setup.done")
                }
            }
        }
    }
}
