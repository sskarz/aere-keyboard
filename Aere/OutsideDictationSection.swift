import AppIntents
import SwiftUI
import UIKit

/// Home › Dictate Anywhere: the last dictation made outside the keyboard, a button to dictate right here, and how to
/// put "Dictate with Aere" on the Action button, Back Tap, Control Center and the Lock Screen.
struct OutsideDictationSection: View {
    @State private var controller = OutsideDictationController.shared
    @State private var last: HeldDictation? = OutsideDictationHistory.last()
    @State private var showsSetup = false
    @State private var copiedAt: Date?
    @Environment(\.scenePhase) private var scenePhase

    var body: some View {
        StyledSection(title: "Dictate Anywhere",
                      footer: "Dictate without the keyboard: the text is copied, and \(AppBrand.keyboardName) offers it to paste.") {
            dictateRow
            if let last {
                lastRow(last)
            }
            Button {
                showsSetup = true
            } label: {
                NavRowLabel(title: "Action Button, Control Center…", systemImage: "button.horizontal.top.press",
                            subtitle: "Set up Dictate with Aere")
            }
            .styledRowButton()
            .accessibilityIdentifier("outside.setup")
        }
        .sheet(isPresented: $showsSetup) { OutsideDictationSetupSheet() }
        .onChange(of: controller.phase) { _, phase in
            // The one just made, also when nothing of it is kept (Incognito, history off): then only until Aere or Home is left.
            if case .done(let dictation) = phase { last = dictation }
        }
        .onAppear { last = OutsideDictationHistory.last() }
        .onChange(of: scenePhase) { _, phase in
            // Also on the way back: one made from the Action button while Aere was in the background.
            if phase != .inactive { last = OutsideDictationHistory.last() }
        }
        .onReceive(NotificationCenter.default.publisher(for: AppGroupConfig.dictationHistoryCleared)) { _ in
            last = nil
        }
    }

    // MARK: Dictate here

    @ViewBuilder private var dictateRow: some View {
        switch controller.phase {
        case .recording:
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 12) {
                    IconTile(systemName: "mic.fill")
                    Text(controller.liveText.isEmpty ? "Listening…" : controller.liveText)
                        .font(.body).foregroundStyle(.ink)
                        .lineLimit(3)
                        .accessibilityIdentifier("outside.liveText")
                    Spacer(minLength: 0)
                }
                HStack(spacing: 10) {
                    Button("Done") { Task { await controller.stop() } }
                        .primaryCTAStyle(seed: "outside.stop", fullWidth: false)
                        .accessibilityIdentifier("outside.stop")
                    Button("Cancel", role: .cancel) { controller.cancel() }
                        .secondaryButtonStyle(seed: "outside.cancel", compact: true)
                        .accessibilityIdentifier("outside.cancel")
                }
            }
            .rowPadding()
        case .transcribing:
            HStack(spacing: 12) {
                StyledActivityIndicator()
                Text("Transcribing…").font(.body).foregroundStyle(.inkSecondary)
            }
            .rowPadding()
            .accessibilityIdentifier("outside.transcribing")
        default:
            Button {
                Task {
                    let result = await controller.start()
                    if result == .needsForeground { _ = await controller.start() }
                }
            } label: {
                NavRowLabel(title: "Dictate Now", systemImage: "mic", subtitle: failureText, showsChevron: false)
            }
            .styledRowButton()
            .accessibilityIdentifier("outside.dictate")
        }
    }

    private var failureText: String? {
        if case .failed(let failure) = controller.phase { return failure.message }
        return nil
    }

    // MARK: Last dictation

    private func lastRow(_ item: HeldDictation) -> some View {
        HStack(alignment: .top, spacing: 12) {
            IconTile(systemName: "doc.on.clipboard")
            VStack(alignment: .leading, spacing: 3) {
                Text(item.text)
                    .font(.body).foregroundStyle(.ink)
                    .lineLimit(4)
                    .accessibilityIdentifier("outside.lastText")
                Text(lastSubtitle(item))
                    .font(.footnote).foregroundStyle(.inkSecondary)
            }
            Spacer(minLength: 8)
            Button(copiedAt == nil ? "Copy" : "Copied") {
                UIPasteboard.general.string = item.text
                copiedAt = Date()
            }
            .textButtonStyle()
            .accessibilityIdentifier("outside.copyLast")
        }
        .rowPadding()
    }

    private func lastSubtitle(_ item: HeldDictation) -> String {
        let when = item.createdAt.formatted(.relative(presentation: .named))
        let waiting = HeldDictationStore.current()?.id == item.id
        return waiting ? "\(when) · waiting in \(AppBrand.keyboardName)" : when
    }
}

/// How to reach "Dictate with Aere" from outside the app.
struct OutsideDictationSetupSheet: View {
    @Environment(\.dismiss) private var dismiss

    private struct Step: Identifiable {
        let id: String
        let symbol: String
        let title: String
        let detail: String
    }

    private let steps: [Step] = [
        Step(id: "action", symbol: "button.horizontal.top.press", title: "Action Button",
             detail: "Settings › Action Button › Shortcut › Choose a Shortcut › Aere › Dictate. Press once to record, again to finish."),
        Step(id: "control", symbol: "switch.2", title: "Control Center",
             detail: "Open Control Center, touch and hold an empty spot, tap Add a Control, then search for Aere."),
        Step(id: "lock", symbol: "lock", title: "Lock Screen",
             detail: "Touch and hold the Lock Screen, tap Customize › Lock Screen, tap a control at the bottom and choose Aere › Dictate."),
        Step(id: "backtap", symbol: "hand.tap", title: "Back Tap",
             detail: "In Shortcuts, make a shortcut with Aere › Dictate. Then Settings › Accessibility › Touch › Back Tap › Double Tap › that shortcut."),
        Step(id: "siri", symbol: "waveform", title: "Siri",
             detail: "Say “Dictate with Aere”."),
    ]

    var body: some View {
        NavigationStack {
            StyledPage(title: "Dictate Anywhere") {
                StyledSection(footer: "While Aere records, the Lock Screen and the Dynamic Island show the time, Done and ✕. The text is copied and waits 15 minutes for you to paste it: in \(AppBrand.keyboardName)'s bar when it next opens, then in ••• › Paste Dictation.") {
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
                        .accessibilityIdentifier("outside.step.\(step.id)")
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
                        .accessibilityIdentifier("outside.setup.done")
                }
            }
        }
    }
}
