import SwiftUI
import UIKit

/// Touch telemetry, the shared diagnostic log and setup-detection tools. Hidden unless unlocked by
/// long-pressing Version in About (or launched with `--developer`).
///
/// Debug builds only. App Store guideline 2.5.19 (Oct 2026) bans hidden or dormant features, so Release builds
/// get the empty stub at the bottom of this file and `AppGroupConfig.developerToolsCompiledIn` is false.
#if DEBUG
struct DeveloperView: View {
    @Environment(AppModel.self) private var model
    @State private var traceLineCount = HostTouchTelemetry.lineCount
    @State private var logs: [String] = AppGroupConfig.logs
    @State private var copiedTrace = false
    @State private var copiedLog = false

    var body: some View {
        @Bindable var settings = model.settings
        StyledPage(title: Page.developer.title) {
            StyledSection(title: "Touch Telemetry",
                          footer: "Turn on Record Touch Trace, re-open the keyboard so it picks up the setting, type, then Copy Trace. The trace includes the text you type. K = keyboard, H = this app; merged on one clock.") {
                StyledToggleRow(title: "Record Touch Trace",
                                subtitle: "Records every keyboard touch and inserted text for debugging. Turn off when done.",
                                isOn: $settings.touchTelemetryEnabled, identifier: "toggle.touchTrace")
                StyledToggleRow(title: "Relax System Touch Gates",
                                subtitle: "A/B switch for system recognizer delays above the keyboard. On by default.",
                                isOn: $settings.relaxSystemTouchGates, identifier: "toggle.relaxTouchGates")
                HStack {
                    Text("Trace Lines").font(.body).foregroundStyle(.ink)
                    Spacer()
                    Text("\(traceLineCount)").font(.body).foregroundStyle(.inkSecondary)
                        .accessibilityIdentifier("developer.traceLineCount")
                }
                .rowPadding()
                .accessibilityElement(children: .combine)
                buttonRow {
                    Button("Copy Trace") {
                        UIPasteboard.general.string = HostTouchTelemetry.mergedTrace()
                        copiedTrace = true
                    }
                    .secondaryButtonStyle(seed: "Copy Trace", compact: true)
                    .disabled(traceLineCount == 0)
                    ShareLink(item: HostTouchTelemetry.mergedTrace()) { Text("Share Trace") }
                        .secondaryButtonStyle(seed: "Share Trace", compact: true)
                        .disabled(traceLineCount == 0)
                    Button("Clear Trace", role: .destructive) {
                        AppGroupConfig.clearTouchTrace()
                        traceLineCount = 0
                        copiedTrace = false
                    }
                    .secondaryButtonStyle(seed: "Clear Trace", compact: true)
                    if copiedTrace { StatusTag(text: "Copied", tone: .ok) }
                }
            }

            StyledSection(title: "Field Types",
                          footer: "Test fields for Aere's privacy mode and 🔑 Passwords button. Password, Code and Card turn off predictions, learning, swipe, dictation and logging. Web pages don't tell third-party keyboards their field type, so only app fields like these are detected.") {
                fieldTypeRow("Username", type: .username, id: "devField.username")
                fieldTypeRow("Email", type: .emailAddress, id: "devField.email", keyboard: .emailAddress)
                fieldTypeRow("Password (shown)", type: .password, id: "devField.password")
                fieldTypeRow("Verification Code", type: .oneTimeCode, id: "devField.code")
                fieldTypeRow("Note", type: nil, id: "devField.note")
                // A chat's box labelled as a code field to hide AutoFill: it must type like Note.
                TextField("Message Labeled as Code", text: devFieldBinding("devField.messageAsCode"))
                    .textContentType(.oneTimeCode)
                    .font(.body)
                    .foregroundStyle(.ink)
                    .rowPadding()
                    .accessibilityIdentifier("devField.messageAsCode")
            }

            StyledSection(title: "Diagnostic Log", footer: "Last 50 events from the app and the keyboard.") {
                buttonRow {
                    Button("Copy Log") {
                        UIPasteboard.general.string = logs.joined(separator: "\n")
                        copiedLog = true
                    }
                    .secondaryButtonStyle(seed: "Copy Log", compact: true)
                    .disabled(logs.isEmpty)
                    Button("Clear Log", role: .destructive) {
                        AppGroupConfig.clearLogs()
                        logs = []
                        copiedLog = false
                    }
                    .secondaryButtonStyle(seed: "Clear Log", compact: true)
                    if copiedLog { StatusTag(text: "Copied", tone: .ok) }
                }
                if logs.isEmpty {
                    Text("No events yet. Open the keyboard and tap 🎤.")
                        .font(.footnote).foregroundStyle(.inkSecondary).rowPadding()
                } else {
                    VStack(alignment: .leading, spacing: 4) {
                        ForEach(Array(logs.reversed().enumerated()), id: \.offset) { _, line in
                            Text(line)
                                .font(.caption2)
                                .foregroundStyle(.ink)
                                .textSelection(.enabled)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                    .rowPadding()
                    .accessibilityIdentifier("developer.logLines")
                }
            }

            StyledSection(title: "Setup Detection",
                          footer: "The keyboard reports in each time it appears: a shared heartbeat (Full Access only) and a Darwin notification (always).") {
                HStack(alignment: .top) {
                    Text("Keyboard Heartbeat").font(.body).foregroundStyle(.ink)
                    Spacer()
                    Text(heartbeatText).font(.subheadline).foregroundStyle(.inkSecondary)
                        .multilineTextAlignment(.trailing)
                }
                .rowPadding()
                .accessibilityElement(children: .combine)
                .accessibilityIdentifier("developer.heartbeat")
                buttonRow {
                    Button("Reset Heartbeat") { model.monitor.resetHeartbeat() }
                        .secondaryButtonStyle(seed: "Reset Heartbeat", compact: true)
                    Button("Reset Onboarding") { model.resetOnboarding() }
                        .secondaryButtonStyle(seed: "Reset Onboarding", compact: true)
                }
            }

            StyledSection(seed: "developer.hide") {
                Button("Hide Developer Menu") {
                    settings.developerMenuUnlocked = false
                }
                .font(.body.weight(.semibold))
                .foregroundStyle(.brandAccent)
                .rowPadding()
                .styledRowButton()
                .accessibilityIdentifier("developer.hide")
            }
        }
        .onChange(of: settings.touchTelemetryEnabled) { _, _ in
            HostTouchTelemetry.shared.refresh(reason: "toggle")
        }
        .task {
            // Refresh while visible only.
            while !Task.isCancelled {
                let count = HostTouchTelemetry.lineCount
                if count != traceLineCount { traceLineCount = count; copiedTrace = false }
                let next = AppGroupConfig.logs
                if next != logs { logs = next }
                model.monitor.refresh()
                try? await Task.sleep(for: .seconds(2))
            }
        }
    }

    private var heartbeatText: String {
        guard let beat = model.monitor.heartbeat else { return "Never" }
        let when = KeyboardSetupStatus.lastUsedText(beat.date)
        return "\(when)\n\(beat.hasFullAccess ? "Full Access" : "No Full Access")\(model.monitor.isActiveInThisApp ? "\nActive here" : "")"
    }

    private func buttonRow<Content: View>(@ViewBuilder _ content: () -> Content) -> some View {
        FlowRow(spacing: 8) { content() }
            .rowPadding()
    }

    @State private var devFieldText: [String: String] = [:]

    private func devFieldBinding(_ id: String) -> Binding<String> {
        Binding(get: { devFieldText[id] ?? "" }, set: { devFieldText[id] = $0 })
    }

    private func fieldTypeRow(_ title: String, type: UITextContentType?, id: String,
                              keyboard: UIKeyboardType = .default) -> some View {
        TextField(title, text: devFieldBinding(id))
            .textContentType(type)
            .keyboardType(keyboard)
            .textInputAutocapitalization(.never)
            .autocorrectionDisabled(type != nil)
            .font(.body)
            .foregroundStyle(.ink)
            .rowPadding()
            .accessibilityIdentifier(id)
    }
}

/// Lays children out left to right, wrapping to new lines (buttons at large Dynamic Type sizes).
struct FlowRow: Layout {
    var spacing: CGFloat = 8

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let width = proposal.width ?? .infinity
        var x: CGFloat = 0, y: CGFloat = 0, rowHeight: CGFloat = 0, maxX: CGFloat = 0
        for view in subviews {
            let size = view.sizeThatFits(.unspecified)
            if x > 0 && x + size.width > width {
                y += rowHeight + spacing
                x = 0
                rowHeight = 0
            }
            x += size.width + spacing
            maxX = max(maxX, x - spacing)
            rowHeight = max(rowHeight, size.height)
        }
        return CGSize(width: min(maxX, width), height: y + rowHeight)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var x = bounds.minX, y = bounds.minY, rowHeight: CGFloat = 0
        for view in subviews {
            let size = view.sizeThatFits(.unspecified)
            if x > bounds.minX && x + size.width > bounds.maxX {
                y += rowHeight + spacing
                x = bounds.minX
                rowHeight = 0
            }
            view.place(at: CGPoint(x: x, y: y), proposal: ProposedViewSize(size))
            x += size.width + spacing
            rowHeight = max(rowHeight, size.height)
        }
    }
}
#else
/// Release builds have no Developer menu (see above); the page can't be reached.
struct DeveloperView: View {
    var body: some View { EmptyView() }
}
#endif
