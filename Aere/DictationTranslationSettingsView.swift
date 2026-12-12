import SwiftUI
import Translation

// MARK: - Translate What I Say

/// Picks the languages the keyboard can translate dictation into and downloads them. A keyboard can translate on
/// its own (iOS 26+) but can't download languages, so it happens here. The keyboard's language tray (tap the
/// globe chip while dictating) then picks one per dictation.
struct DictationTranslationSettingsView: View {
    @State private var languages = AppGroupConfig.dictationTranslateLanguages
    @State private var statuses: [String: LanguageAvailability.Status] = [:]
    @State private var configuration: TranslationSession.Configuration?
    @State private var downloading: String?

    private var source: Locale.Language { DictationTranslation.spokenLanguage }

    private var addable: [String] {
        DictationTranslation.catalog.filter { code in
            !languages.contains(code) && Locale.Language(identifier: code).languageCode != source.languageCode
        }
    }

    var body: some View {
        StyledPage(title: Page.translate.title) {
            StyledSection(title: "How It Works",
                          footer: "Translation happens on your iPhone with Apple's on-device models. Needs iOS 26 in the keyboard.") {
                HStack(alignment: .top, spacing: 12) {
                    IconTile(systemName: "character.bubble")
                    VStack(alignment: .leading, spacing: 3) {
                        Text("Speak in \(DictationTranslation.displayName(source.minimalIdentifier)), type in another language.")
                            .font(.body).foregroundStyle(.ink)
                        Text("While dictating, tap the 🌐 chip in the suggestion bar and pick a language. Tap Undo Translation to get back what you said.")
                            .font(.subheadline).foregroundStyle(.inkSecondary)
                    }
                }
                .rowPadding()
                .accessibilityElement(children: .combine)
            }

            StyledSection(title: "Your Languages",
                          footer: languages.isEmpty ? "Add up to \(DictationTranslation.maxLanguages) languages below."
                              : "These show in the keyboard's language tray.") {
                if languages.isEmpty {
                    Text("None yet")
                        .font(.body).foregroundStyle(.inkSecondary)
                        .rowPadding()
                }
                ForEach(languages, id: \.self) { code in
                    languageRow(code)
                }
            }

            if languages.count < DictationTranslation.maxLanguages {
                StyledSection(title: "Add a Language") {
                    ForEach(addable, id: \.self) { code in
                        Button {
                            add(code)
                        } label: {
                            NavRowLabel(title: DictationTranslation.displayName(code), systemImage: "plus",
                                        showsChevron: false)
                        }
                        .styledRowButton()
                        .accessibilityIdentifier("translate.add.\(code)")
                    }
                }
            }
        }
        .translationTask(configuration) { session in
            do {
                try await session.prepareTranslation() // shows Apple's download sheet when needed
            } catch {
                AppGroupConfig.appendLog("App", "Translation download failed: \(error.localizedDescription)")
            }
            downloading = nil
            await refreshStatuses()
        }
        .task { await refreshStatuses() }
    }

    private func languageRow(_ code: String) -> some View {
        HStack(spacing: 12) {
            IconTile(systemName: "globe")
            VStack(alignment: .leading, spacing: 2) {
                Text(DictationTranslation.displayName(code))
                    .font(.body).foregroundStyle(.ink)
                Text(statusText(code))
                    .font(.subheadline).foregroundStyle(.inkSecondary)
            }
            Spacer(minLength: 8)
            if statuses[code] == .supported, downloading != code {
                Button("Download") { download(code) }
                    .font(.subheadline.weight(.semibold))
                    .buttonStyle(.borderless)
                    .accessibilityIdentifier("translate.download.\(code)")
            } else if downloading == code {
                StyledActivityIndicator()
            }
            Button {
                remove(code)
            } label: {
                Image(systemName: "minus.circle.fill")
                    .foregroundStyle(.red)
                    .font(.title3)
            }
            .buttonStyle(.borderless)
            .accessibilityLabel("Remove \(DictationTranslation.displayName(code))")
        }
        .rowPadding()
    }

    private func statusText(_ code: String) -> String {
        if downloading == code { return "Downloading…" }
        switch statuses[code] {
        case .installed: return "Ready, runs on device"
        case .supported: return "Not downloaded yet"
        case .unsupported: return "Can't translate from \(DictationTranslation.displayName(source.minimalIdentifier))"
        default: return "Checking…"
        }
    }

    private func add(_ code: String) {
        languages.append(code)
        AppGroupConfig.dictationTranslateLanguages = languages
        languages = AppGroupConfig.dictationTranslateLanguages
        download(code)
    }

    private func remove(_ code: String) {
        languages.removeAll { $0 == code }
        AppGroupConfig.dictationTranslateLanguages = languages
    }

    private func download(_ code: String) {
        downloading = code
        let next = TranslationSession.Configuration(source: source, target: Locale.Language(identifier: code))
        if configuration == next {
            configuration?.invalidate()
        } else {
            configuration = next
        }
    }

    private func refreshStatuses() async {
        let availability = LanguageAvailability()
        var next: [String: LanguageAvailability.Status] = [:]
        for code in languages {
            next[code] = await availability.status(from: source, to: Locale.Language(identifier: code))
        }
        statuses = next
    }
}
