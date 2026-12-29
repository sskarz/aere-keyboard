import SwiftUI

/// Settings › Languages: the languages Aere types (and, with W6's two-language dictation, dictates) in, in order —
/// the first is the primary one, whose keyboard layout is used — plus bilingual typing and two-language dictation.
/// Stored as `AppGroupConfig.keyboardLanguages` (`Shared/KeyboardLanguages.swift`), read by the keyboard on every
/// appearance.
struct LanguagesSettingsView: View {
    @State private var settings = AppGroupConfig.keyboardLanguages
    @State private var isAdding = false

    private var enabled: [KeyboardLanguage] { settings.enabled }
    /// The enabled languages dictation can hear (Telugu in English letters is only typed).
    private var dictated: [KeyboardLanguage] { settings.dictation.enabled }
    private var addable: [KeyboardLanguage] {
        TypingLanguageNames.typingLanguages.filter { !enabled.contains($0) }
    }

    var body: some View {
        StyledPage(title: Page.languages.title) {
            StyledSection(title: "Keyboard Languages",
                          footer: "The first language is the main one: the keyboard uses its layout. With more than one, the globe key switches between them.") {
                ForEach(Array(enabled.enumerated()), id: \.element) { index, language in
                    LanguageRow(language: language, isPrimary: index == 0,
                                canMoveUp: index > 0, canMoveDown: index < enabled.count - 1, canRemove: enabled.count > 1,
                                moveUp: { move(language, by: -1) }, moveDown: { move(language, by: 1) },
                                remove: { remove(language) })
                }
                if !addable.isEmpty {
                    Button {
                        isAdding = true
                    } label: {
                        HStack {
                            Text("Add Language").font(.body.weight(.semibold)).foregroundStyle(.brandAccent)
                            Spacer()
                        }
                        .rowPadding()
                    }
                    .styledRowButton()
                    .accessibilityIdentifier("languages.add")
                }
            }

            StyledSection(title: "Typing",
                          footer: enabled.count >= 2
                              ? "Type \(name(enabled[0])) and \(name(enabled[1])) in the same sentence: autocorrect and predictions work out each word's language, and never change a word of one into the other."
                              : "Add a second language to type both in the same sentence.") {
                StyledToggleRow(title: "Bilingual Typing",
                                subtitle: "One keyboard for your first two languages, mixed freely.",
                                isOn: binding(\.bilingualTyping), identifier: "toggle.bilingualTyping")
                    .disabled(enabled.count < 2)
            }

            StyledSection(title: "Dictation",
                          footer: "Listens for both of your first two languages and keeps the better reading of each phrase.") {
                StyledToggleRow(title: "Two-Language Dictation",
                                subtitle: TypingLanguageNames.twoLanguageDictation(settings),
                                isOn: binding(\.twoLanguageDictation), identifier: "toggle.twoLanguageDictation")
                    .disabled(dictated.count < 2)
            }
        }
        .confirmationDialog("Add Language", isPresented: $isAdding, titleVisibility: .visible) {
            ForEach(addable) { language in
                Button(TypingLanguageNames.listName(language)) { add(language) }
            }
        }
    }

    private func name(_ language: KeyboardLanguage) -> String {
        TypingLanguageNames.name(language)
    }

    private func binding(_ keyPath: WritableKeyPath<KeyboardLanguageSettings, Bool>) -> Binding<Bool> {
        Binding(get: { settings[keyPath: keyPath] }, set: { settings[keyPath: keyPath] = $0; save() })
    }

    private func add(_ language: KeyboardLanguage) {
        guard !settings.enabled.contains(language) else { return }
        settings.enabled.append(language)
        save()
    }

    private func remove(_ language: KeyboardLanguage) {
        guard settings.enabled.count > 1 else { return }
        settings.enabled.removeAll { $0 == language }
        save()
    }

    private func move(_ language: KeyboardLanguage, by step: Int) {
        guard let i = settings.enabled.firstIndex(of: language) else { return }
        let j = i + step
        guard settings.enabled.indices.contains(j) else { return }
        settings.enabled.swapAt(i, j)
        save()
    }

    private func save() {
        AppGroupConfig.keyboardLanguages = settings
        // The keyboard starts again from the (new) first language.
        AppGroupConfig.activeTypingLanguage = nil
    }
}

private struct LanguageRow: View {
    var language: KeyboardLanguage
    var isPrimary: Bool
    var canMoveUp: Bool
    var canMoveDown: Bool
    var canRemove: Bool
    var moveUp: () -> Void
    var moveDown: () -> Void
    var remove: () -> Void

    var body: some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text(TypingLanguageNames.name(language)).font(.body).foregroundStyle(.ink)
                Text(isPrimary ? "Main language · \(TypingLanguageNames.layout(language))" : TypingLanguageNames.layout(language))
                    .font(.footnote).foregroundStyle(.inkSecondary)
            }
            Spacer()
            Button(action: moveUp) { Image(systemName: "arrow.up") }
                .disabled(!canMoveUp)
                .accessibilityLabel("Move \(TypingLanguageNames.name(language)) up")
                .accessibilityIdentifier("languages.up.\(language.rawValue)")
            Button(action: moveDown) { Image(systemName: "arrow.down") }
                .disabled(!canMoveDown)
                .accessibilityLabel("Move \(TypingLanguageNames.name(language)) down")
                .accessibilityIdentifier("languages.down.\(language.rawValue)")
            Button(role: .destructive, action: remove) { Image(systemName: "minus.circle") }
                .disabled(!canRemove)
                .accessibilityLabel("Remove \(TypingLanguageNames.name(language))")
                .accessibilityIdentifier("languages.remove.\(language.rawValue)")
        }
        .buttonStyle(.borderless)
        .foregroundStyle(.ink)
        .rowPadding()
        .accessibilityIdentifier("languages.row.\(language.rawValue)")
    }
}

/// Names the app shows for the typing languages (the language's own name, as Apple's keyboard list does).
enum TypingLanguageNames {
    /// The languages offered for typing (the keyboard's `TypingLanguageSupport.typingLanguages`).
    static let typingLanguages: [KeyboardLanguage] = [.english, .spanish, .french, .german, .portuguese, .telugu]

    static func name(_ language: KeyboardLanguage) -> String {
        switch language {
        case .english: return "English"
        case .spanish: return "Español"
        case .french: return "Français"
        case .german: return "Deutsch"
        case .portuguese: return "Português"
        default: return language.endonym
        }
    }

    /// The name where nothing else says how the language is written (the Add Language list).
    static func listName(_ language: KeyboardLanguage) -> String {
        language == .telugu ? "Telugu in English letters" : name(language)
    }

    /// The two languages Two-Language Dictation would hear, or why it can't.
    static func twoLanguageDictation(_ settings: KeyboardLanguageSettings) -> String {
        let heard = settings.dictation.enabled
        if heard.count >= 2 { return "\(name(heard[0])) and \(name(heard[1]))" }
        guard settings.enabled.count >= 2, let typed = settings.enabled.first(where: { !$0.isDictated }) else {
            return "Needs two languages"
        }
        return "Not available in \(name(typed))"
    }

    static func layout(_ language: KeyboardLanguage) -> String {
        switch language {
        case .telugu: return "In English letters"
        case .spanish: return "QWERTY with Ñ"
        case .french: return "AZERTY"
        case .german: return "QWERTZ"
        default: return "QWERTY"
        }
    }

    /// Home's subtitle for the Languages row.
    static func summary(_ settings: KeyboardLanguageSettings) -> String {
        let names = settings.enabled.map(name)
        if names.count >= 2 && settings.bilingualTyping { return names.prefix(2).joined(separator: " + ") + (names.count > 2 ? " …" : "") }
        return names.joined(separator: ", ")
    }
}
