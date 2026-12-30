import SwiftUI

struct HomeView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        StyledPage(title: AppBrand.appName, largeTitle: true) {
            StatusCard()

            // Which engine writes the final text: Parakeet downloading or ready, or Apple and why.
            // Nothing where this iPhone can't run Parakeet: Apple's speech just is the model there.
            if !KeyboardParakeetPlan.current().isUnavailableOnThisIPhone {
                StyledSection(title: "Speech Model") {
                    ParakeetStatusRow()
                }
            }

            if model.settings.touchTelemetryEnabled && model.isDeveloperMenuVisible {
                StyledSection(seed: "home.recording") {
                    RecordingWarningRow()
                }
            }

            TryItSection()

            WhatsNewSection() // onboarding: new lessons after an update (LessonViews.swift)

            StyledSection(title: "Keyboard") {
                PageLink(page: .typing)
                PageLink(page: .languages, subtitle: TypingLanguageNames.summary(AppGroupConfig.keyboardLanguages))
                PageLink(page: .layout)
                PageLink(page: .smart)
                PageLink(page: .dictation)
                PageLink(page: .cleanup)
                PageLink(page: .sounds)
                PageLink(page: .appearance)
            }

            // Dictate with Aere: last dictation, Dictate Now, Action button setup. Below the Keyboard section, so what
            // sits behind the keyboard while Try It is focused is unchanged (the live tests measure the platter there).
            OutsideDictationSection()

            StyledSection(title: "Help") {
                PageLink(page: .learn) // onboarding
                PageLink(page: .tips)
                Button {
                    model.showOnboarding()
                } label: {
                    NavRowLabel(title: "Setup Guide", systemImage: "checklist")
                }
                .styledRowButton()
                .accessibilityIdentifier("nav.setupGuide")
            }

            StyledSection(seed: "home.about") {
                PageLink(page: .about)
            }

            if model.isDeveloperMenuVisible {
                StyledSection(title: "Developer", tone: .developer) {
                    PageLink(page: .developer, subtitle: "Touch trace, diagnostic log")
                }
            }
        }
        .onAppear { model.monitor.refresh() }
    }
}

// MARK: - Status card

struct StatusCard: View {
    @Environment(AppModel.self) private var model

    private struct Content {
        var symbol: String
        var title: String
        var subtitle: String
        var button: String?
        var isWarning: Bool
    }

    private var content: Content {
        switch model.monitor.status {
        case .notDetected:
            return Content(symbol: "keyboard.badge.ellipsis", title: "Finish Setting Up",
                           subtitle: "Add \(AppBrand.keyboardName) in Settings to start typing.",
                           button: "Set Up", isWarning: true)
        case .addedNoFullAccess:
            return Content(symbol: "lock.fill", title: "Allow Full Access",
                           subtitle: "Dictation and your settings need Full Access.",
                           button: "Open Settings", isWarning: true)
        case .permissionsMissing:
            let denied = model.monitor.microphone == .denied || model.monitor.speechRecognition == .denied
            return Content(symbol: "mic.slash.fill", title: "Allow Dictation",
                           subtitle: denied ? "Microphone or Speech Recognition is off." : "Microphone and Speech Recognition aren't allowed yet.",
                           button: denied ? "Open Settings" : "Allow", isWarning: true)
        case .ready(let lastUsed):
            return Content(symbol: "checkmark.seal.fill", title: "Ready to Use",
                           subtitle: "Last used \(KeyboardSetupStatus.lastUsedText(lastUsed)).",
                           button: nil, isWarning: false)
        }
    }

    private func performAction() {
        switch model.monitor.status {
        case .notDetected: model.showOnboarding()
        case .addedNoFullAccess: KeyboardStatusMonitor.openAppSettings()
        case .permissionsMissing: Task { await model.monitor.requestDictationPermissions() }
        case .ready: break
        }
    }

    var body: some View {
        let content = content
        StyledSection(title: "Status", tone: content.isWarning ? .warning : .normal) {
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 14) {
                    message(content)
                    Spacer(minLength: 8)
                    actionButton(content)
                }
                VStack(alignment: .leading, spacing: 12) {
                    message(content)
                    actionButton(content)
                }
            }
            .padding(styledCardPadding)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("\(content.title). \(content.subtitle)")
            .accessibilityAddTraits(content.button != nil ? .isButton : [])
            .accessibilityAction { performAction() }
            .accessibilityIdentifier("home.status")
        }
    }

    private func message(_ content: Content) -> some View {
        HStack(alignment: .top, spacing: 12) {
            IconTile(systemName: content.symbol)
            VStack(alignment: .leading, spacing: 3) {
                Text(content.title).font(.headline).foregroundStyle(.ink)
                Text(content.subtitle).font(.subheadline).foregroundStyle(.inkSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    @ViewBuilder
    private func actionButton(_ content: Content) -> some View {
        if let title = content.button {
            Button(title, action: performAction)
                .primaryCTAStyle(seed: "home.status", fullWidth: false)
                .fixedSize()
        }
    }
}

/// "Touch recording is on": opens the Developer page.
struct RecordingWarningRow: View {
    @Environment(\.pageSelection) private var selection

    private var label: some View {
        HStack(spacing: 12) {
            IconTile(systemName: "record.circle")
            Text("Touch recording is on").font(.subheadline.weight(.semibold)).foregroundStyle(.ink)
            Spacer()
            RowChevron()
        }
        .rowPadding()
    }

    var body: some View {
        Group {
            if let selection {
                Button { selection.wrappedValue = .developer } label: { label }
            } else {
                NavigationLink(value: Page.developer) { label }
            }
        }
        .styledRowButton()
        .accessibilityIdentifier("home.recordingWarning")
    }
}

// MARK: - Try It

/// The Try It field. Keep default text traits: the live keyboard UI tests depend on them.
struct TryItField: View {
    @Environment(AppModel.self) private var model
    var identifier: String
    @FocusState private var isFocused: Bool
    var onFocusChange: ((Bool) -> Void)?

    var body: some View {
        @Bindable var model = model
        TextField("Type something…", text: $model.tryItText, axis: .vertical)
            .font(.body)
            .foregroundStyle(.ink)
            .lineLimit(3...6)
            .focused($isFocused)
            .padding(.horizontal, styledCardPadding)
            .padding(.vertical, 12)
            .frame(maxWidth: .infinity, minHeight: 88, alignment: .topLeading)
            .accessibilityIdentifier(identifier)
            .onChange(of: isFocused) { _, focused in onFocusChange?(focused) }
            .onAppear {
                guard model.pendingTestFieldFocus else { return }
                model.pendingTestFieldFocus = false
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { isFocused = true }
            }
    }
}

struct TryItSection: View {
    @Environment(AppModel.self) private var model
    @State private var isFocused = false

    var body: some View {
        StyledSection(title: "Try It", footer: "Type here to try the keyboard. Switch keyboards with 🌐.") {
            TryItField(identifier: "liveTestField") { isFocused = $0 }
            if isFocused && model.monitor.isActiveInThisApp {
                HStack {
                    StatusTag(text: "\(AppBrand.keyboardName) is active", tone: .ok)
                    Spacer()
                }
                .rowPadding()
                .accessibilityIdentifier("tryIt.keyboardActive")
            }
            if !model.tryItText.isEmpty {
                Button("Clear Text", role: .destructive) {
                    model.tryItText = ""
                }
                .font(.body.weight(.semibold))
                .foregroundStyle(.brandAccent)
                .rowPadding()
                .styledRowButton()
            }
        }
    }
}
