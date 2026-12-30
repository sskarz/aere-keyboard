import SwiftUI

// MARK: - Dictation Cleanup

/// Master toggle, style picker (each with a before / after), custom instruction, Apple Intelligence status and a
/// "Try It" box that runs the same cleaner the keyboard uses.
struct DictationCleanupSettingsView: View {
    @Environment(AppModel.self) private var model
    @State private var availability = DictationCleaner.availability
    @State private var provider = OwnKeySettings().active?.provider

    var body: some View {
        @Bindable var settings = model.settings
        StyledPage(title: Page.cleanup.title) {
            StyledSection(title: "Cleanup",
                          footer: "Runs when you tap ✓. Tap Undo Cleanup in the suggestion bar to get back exactly what you said.") {
                StyledToggleRow(title: "Clean Up Dictation",
                                subtitle: "Tidies dictated text before it's inserted.",
                                isOn: $settings.dictationCleanupEnabled, identifier: "toggle.dictationCleanup")
            }

            CleanupProviderSection(active: $provider)

            StyledSection(title: "Apple Intelligence") {
                CleanupAvailabilityRow(availability: availability)
            }

            StyledSection(title: "Style") {
                ForEach(DictationCleanupStyle.allCases) { style in
                    CleanupStyleRow(style: style, isSelected: settings.dictationCleanupStyle == style,
                                    needsModel: style != .removeFillers && availability != .available && provider == nil) {
                        settings.dictationCleanupStyle = style
                    }
                }
            }
            .disabled(!settings.dictationCleanupEnabled)

            if settings.dictationCleanupStyle == .custom {
                StyledSection(title: "Custom Instruction",
                              footer: "Describe how your text should read, e.g. “British spelling, no emoji”. Up to \(AppGroupConfig.dictationCleanupCustomPromptLimit) characters.") {
                    CleanupTextEditor(text: $settings.dictationCleanupCustomPrompt,
                                      placeholder: "British spelling, no emoji",
                                      identifier: "field.cleanupCustomPrompt",
                                      limit: AppGroupConfig.dictationCleanupCustomPromptLimit)
                }
            }

            StyledSection(title: "Apps") {
                NavigationLink {
                    AppStylesSettingsView()
                } label: {
                    NavRowLabel(title: "Style for Each App", systemImage: "square.grid.2x2", subtitle: "Casual in one app, Professional in another")
                }
                .styledRowButton()
                .accessibilityIdentifier("cleanup.appStyles")
            }

            CleanupTryItSection(style: settings.dictationCleanupStyle, customPrompt: settings.dictationCleanupCustomPrompt,
                                provider: provider)
        }
        .task {
            // The model can finish downloading (or Apple Intelligence be turned on) while this page is open.
            while !Task.isCancelled {
                let next = DictationCleaner.availability
                if next != availability { availability = next }
                try? await Task.sleep(for: .seconds(3))
            }
        }
    }
}

/// Side by side, or one below the other when the text is so large that words would break or vanish.
struct RowOrColumn<Content: View>: View {
    var spacing: CGFloat
    @ViewBuilder var content: Content
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        let layout = typeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: spacing)) : AnyLayout(HStackLayout(spacing: spacing))
        layout { content }
    }
}

private struct CleanupAvailabilityRow: View {
    var availability: DictationCleanerAvailability

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            IconTile(systemName: "sparkles")
            VStack(alignment: .leading, spacing: 6) {
                RowOrColumn(spacing: 8) {
                    Text("Status").font(.body).foregroundStyle(.ink)
                    Spacer(minLength: 8)
                    StatusTag(text: availability.title, tone: tone, seed: "cleanup.status")
                }
                Text(availability.detail)
                    .font(.footnote).foregroundStyle(.inkSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .rowPadding()
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("cleanup.availability")
    }

    private var tone: StatusTag.Tone {
        switch availability {
        case .available: return .ok
        case .modelNotReady: return .neutral
        case .appleIntelligenceNotEnabled, .deviceNotEligible, .unsupportedOS: return .warning
        }
    }
}

private struct CleanupStyleRow: View {
    var style: DictationCleanupStyle
    var isSelected: Bool
    /// The style needs Apple Intelligence, which isn't available: the raw text is inserted instead.
    var needsModel: Bool
    var select: () -> Void

    var body: some View {
        Button(action: select) {
            HStack(alignment: .top, spacing: 12) {
                VStack(alignment: .leading, spacing: 4) {
                    Text(style.title).font(.body.weight(isSelected ? .semibold : .regular)).foregroundStyle(.ink)
                    Text(style.summary).font(.footnote).foregroundStyle(.inkSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                    if style != .custom {
                        CleanupExample(before: style.example.before, after: style.example.after)
                    }
                    if needsModel {
                        Text("Needs Apple Intelligence. Until then, your words are inserted as you said them.")
                            .font(.caption).foregroundStyle(.warningText)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                Image(systemName: "checkmark")
                    .font(.body.weight(.bold))
                    .foregroundStyle(.brandAccent)
                    .opacity(isSelected ? 1 : 0)
                    .accessibilityHidden(true)
            }
            .rowPadding()
            .contentShape(Rectangle())
        }
        .styledRowButton()
        .accessibilityAddTraits(isSelected ? .isSelected : [])
        .accessibilityIdentifier("picker.cleanupStyle.\(style.rawValue)")
    }
}

/// "before → after", small and secondary.
private struct CleanupExample: View {
    var before: String
    var after: String

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text("“\(before)”").strikethrough(color: ScribbleKit.inkSecondary)
                .foregroundStyle(.inkSecondary)
            HStack(alignment: .firstTextBaseline, spacing: 4) {
                Image(systemName: "arrow.turn.down.right").font(.caption2.weight(.semibold))
                    .foregroundStyle(.inkSecondary)
                Text(after).foregroundStyle(.ink)
            }
        }
        .font(.caption)
        .fixedSize(horizontal: false, vertical: true)
        .padding(.top, 2)
        .accessibilityElement(children: .combine)
        .accessibilityLabel("Example: \(before), becomes: \(after)")
    }
}

/// Multi-line text field inside a row; the style draws its chrome.
private struct CleanupTextEditor: View {
    @Binding var text: String
    var placeholder: String
    var identifier: String
    var limit: Int?
    var minHeight: CGFloat = 76

    var body: some View {
        ZStack(alignment: .topLeading) {
            if text.isEmpty {
                Text(placeholder)
                    .font(.body).foregroundStyle(.inkSecondary)
                    .padding(.horizontal, 5).padding(.vertical, 8)
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
            }
            TextEditor(text: $text)
                .font(.body)
                .foregroundStyle(.ink)
                .scrollContentBackground(.hidden)
                .frame(minHeight: minHeight)
                .accessibilityLabel(placeholder)
                .accessibilityIdentifier(identifier)
                .onChange(of: text) { _, newValue in
                    if let limit, newValue.count > limit { text = String(newValue.prefix(limit)) }
                }
        }
        .styledInputField(seed: identifier)
        .rowPadding()
    }
}

/// Runs the cleaner on sample text inside the app, with whichever engine the keyboard would use.
private struct CleanupTryItSection: View {
    var style: DictationCleanupStyle
    var customPrompt: String
    /// The person's own provider, when one is on: the text goes there, as from the keyboard.
    var provider: CleanupProvider?
    @State private var sample = DictationCleanupStyle.removeFillers.example.before
    @State private var result: String?
    @State private var source = CleanupSource.rules
    @State private var isRunning = false
    @State private var runTask: Task<Void, Never>?

    var body: some View {
        StyledSection(title: "Try It", footer: "Type or dictate a sentence, then tap Clean Up to see what the keyboard would insert."
                          + (provider.map { " It goes to \($0.title)." } ?? "")) {
            CleanupTextEditor(text: $sample, placeholder: "Type something with um and uh…", identifier: "field.cleanupSample",
                              limit: 1000, minHeight: 64)
            HStack(spacing: 12) {
                Button {
                    run()
                } label: {
                    HStack(spacing: 6) {
                        if isRunning { StyledActivityIndicator().controlSize(.small) }
                        Text(isRunning ? "Cleaning Up…" : "Clean Up")
                    }
                }
                .secondaryButtonStyle(seed: "Clean Up", compact: true)
                .disabled(isRunning || sample.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                .accessibilityIdentifier("button.cleanupTry")
                Spacer(minLength: 0)
                Text(style.title).font(.footnote).foregroundStyle(.inkSecondary)
            }
            .rowPadding()
            if let result {
                VStack(alignment: .leading, spacing: 4) {
                    Text(result)
                        .font(.body).foregroundStyle(.ink)
                        .textSelection(.enabled)
                        .fixedSize(horizontal: false, vertical: true)
                        .accessibilityIdentifier("cleanup.tryResult")
                    Text(resultSource)
                        .font(.caption).foregroundStyle(.inkSecondary)
                }
                .rowPadding()
            }
        }
        .onChange(of: style) { _, newStyle in
            result = nil
            // An untouched sample follows the style, so each style shows off its own kind of input.
            if Self.isUntouchedSample(sample) { sample = newStyle.example.before }
        }
        .onAppear { if Self.isUntouchedSample(sample) { sample = style.example.before } }
        .onChange(of: provider) { result = nil }
        .onDisappear { runTask?.cancel() }
    }

    private var resultSource: String {
        switch source {
        case .provider(let provider): return "Cleaned up with \(provider.title)."
        case .appleIntelligence:
            guard let provider else { return "Cleaned up with Apple Intelligence." }
            return "Cleaned up with Apple Intelligence, because \(provider.title) wasn't used or its answer didn't fit."
        case .rules: break
        }
        return style == .removeFillers || (style == .custom && customPrompt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            ? "Cleaned up with built-in rules (Apple Intelligence wasn't used)."
            : "Apple Intelligence wasn't available or couldn't safely rewrite this, so the keyboard would insert it with only filler words removed."
    }

    private static func isUntouchedSample(_ text: String) -> Bool {
        DictationCleanupStyle.allCases.contains { $0.example.before == text }
    }

    private func run() {
        let text = sample
        let cleaner = DictationCleaner(style: style, customPrompt: customPrompt)
        isRunning = true
        runTask = Task {
            let outcome: (text: String, source: CleanupSource)
            if let ownKey = DictationPostProcessing.cleanup(cleaner) as? OwnKeyCleaner {
                outcome = await ownKey.cleanOrFallback(text)
            } else {
                let cleaned = await cleaner.cleanOrFallback(text)
                outcome = (cleaned.text, cleaned.usedModel ? .appleIntelligence : .rules)
            }
            guard !Task.isCancelled else { return }
            result = outcome.text
            source = outcome.source
            isRunning = false
        }
    }
}
