import SwiftUI
import UniformTypeIdentifiers

// The words pages (Dictation › Your Words): My Words, What Aere Learned, and Dictation History. All of it is stored
// in the App Group on this iPhone (Shared/DictationWords.swift); the keyboard reads My Words each time it appears.

// MARK: - My Words

struct MyWordsView: View {
    @State private var enabled = AppGroupConfig.myWordsEnabled
    @State private var includeContacts = AppGroupConfig.includeContactNamesInDictation
    @State private var terms = AppGroupConfig.vocabularyTerms
    @State private var replacements = AppGroupConfig.wordReplacements
    @State private var newWord = ""
    @State private var newSoundsLike = ""
    @State private var newHeard = ""
    @State private var newWrite = ""
    @State private var problem: String?
    @State private var isImporting = false
    @State private var importMessage: String?

    var body: some View {
        StyledPage(title: Page.myWords.title) {
            StyledSection(footer: "Dictation spells these the way you write them here, and autocorrect leaves them alone. Saved on this iPhone only.") {
                StyledToggleRow(title: "Use My Words",
                                subtitle: "For dictation and typing.",
                                isOn: $enabled, identifier: "toggle.myWords")
            }

            StyledSection(title: "Words and Names",
                          footer: "Add names, brands and words speech gets wrong. “Sounds like” is how speech writes it instead, e.g. Aere: air, arey. Avoid everyday words: every match is changed.") {
                ForEach(terms) { term in
                    entryRow(title: term.written,
                             subtitle: term.soundsLike.isEmpty ? nil : "Sounds like: " + term.soundsLike.joined(separator: ", "),
                             identifier: "myWords.term.\(term.id)") {
                        terms.removeAll { $0.id == term.id }
                    }
                }
                VStack(alignment: .leading, spacing: 8) {
                    TextField("Word or name", text: $newWord)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .accessibilityIdentifier("myWords.newWord")
                    TextField("Sounds like (optional, commas between)", text: $newSoundsLike)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .font(.subheadline)
                        .accessibilityIdentifier("myWords.newSoundsLike")
                    Button("Add Word", action: addWord)
                        .secondaryButtonStyle(seed: "Add Word", compact: true)
                        .disabled(newWord.trimmingCharacters(in: .whitespaces).isEmpty)
                        .accessibilityIdentifier("myWords.addWord")
                }
                .rowPadding()
            }

            StyledSection(title: "Replacements",
                          footer: "When dictation writes the first, Aere writes the second. Case, “’s” and hyphens are kept.") {
                ForEach(replacements) { replacement in
                    entryRow(title: "\(replacement.heard) → \(replacement.write)", subtitle: nil,
                             identifier: "myWords.replacement.\(replacement.id)") {
                        replacements.removeAll { $0.id == replacement.id }
                    }
                }
                VStack(alignment: .leading, spacing: 8) {
                    HStack(spacing: 8) {
                        TextField("When I say", text: $newHeard)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                            .accessibilityIdentifier("myWords.newHeard")
                        Image(systemName: "arrow.right").foregroundStyle(.inkSecondary).accessibilityHidden(true)
                        TextField("Write", text: $newWrite)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                            .accessibilityIdentifier("myWords.newWrite")
                    }
                    Button("Add Replacement", action: addReplacement)
                        .secondaryButtonStyle(seed: "Add Replacement", compact: true)
                        .disabled(newHeard.trimmingCharacters(in: .whitespaces).isEmpty || newWrite.trimmingCharacters(in: .whitespaces).isEmpty)
                        .accessibilityIdentifier("myWords.addReplacement")
                }
                .rowPadding()
            }

            if let problem {
                Text(problem)
                    .font(.footnote).foregroundStyle(.inkSecondary)
                    .padding(.horizontal, 6)
                    .accessibilityIdentifier("myWords.problem")
            }

            StyledSection(title: "Contacts",
                          footer: "Uses the names iOS already gives every keyboard. Aere doesn't ask for your contacts or store them.") {
                StyledToggleRow(title: "Include Contact Names",
                                subtitle: "Helps dictation spell the people you know.",
                                isOn: $includeContacts, identifier: "toggle.includeContacts")
            }

            StyledSection(title: "Share",
                          footer: "A plain text file, one word per line. “heard -> written” lines are replacements.") {
                ShareLink(item: exportFile(), preview: SharePreview("Aere words")) {
                    NavRowLabel(title: "Export Words", systemImage: "square.and.arrow.up", showsChevron: false)
                }
                .styledRowButton()
                .accessibilityIdentifier("myWords.export")
                Button { isImporting = true } label: {
                    NavRowLabel(title: "Import Words", systemImage: "square.and.arrow.down",
                                subtitle: importMessage, showsChevron: false)
                }
                .styledRowButton()
                .accessibilityIdentifier("myWords.import")
            }
        }
        .fileImporter(isPresented: $isImporting, allowedContentTypes: [.plainText, .text]) { result in
            importFile(result)
        }
        .onChange(of: enabled) { _, new in AppGroupConfig.myWordsEnabled = new }
        .onChange(of: includeContacts) { _, new in AppGroupConfig.includeContactNamesInDictation = new }
        .onChange(of: terms) { _, new in AppGroupConfig.vocabularyTerms = new }
        .onChange(of: replacements) { _, new in AppGroupConfig.wordReplacements = new }
    }

    private func entryRow(title: String, subtitle: String?, identifier: String,
                          delete: @escaping () -> Void) -> some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.body).foregroundStyle(.ink)
                if let subtitle { Text(subtitle).font(.footnote).foregroundStyle(.inkSecondary) }
            }
            .accessibilityElement(children: .combine)
            .accessibilityIdentifier(identifier)
            Spacer(minLength: 8)
            Button(role: .destructive, action: delete) {
                Image(systemName: "trash")
            }
            .textButtonStyle(secondary: true)
            .accessibilityLabel("Delete \(title)")
            .accessibilityIdentifier(identifier + ".delete")
        }
        .rowPadding()
    }

    private func addWord() {
        let alike = newSoundsLike.split(separator: ",").map(String.init)
        guard let term = MyWordsRules.cleanTerm(written: newWord, soundsLike: alike) else {
            problem = "That word needs at least two letters and at most \(MyWordsRules.maxWords) words."
            return
        }
        guard terms.count < AppGroupConfig.maxVocabularyTerms else {
            problem = "My Words holds \(AppGroupConfig.maxVocabularyTerms) words. Delete one to add another."
            return
        }
        problem = nil
        if let index = terms.firstIndex(where: { $0.id == term.id }) {
            terms[index] = term
        } else {
            terms.append(term)
        }
        newWord = ""
        newSoundsLike = ""
    }

    private func addReplacement() {
        guard let replacement = MyWordsRules.cleanReplacement(heard: newHeard, write: newWrite) else {
            problem = "A replacement needs words to listen for and something different to write."
            return
        }
        guard replacements.count < AppGroupConfig.maxWordReplacements else {
            problem = "You have the most replacements Aere keeps. Delete one to add another."
            return
        }
        problem = nil
        if let index = replacements.firstIndex(where: { $0.id == replacement.id }) {
            replacements[index] = replacement
        } else {
            replacements.append(replacement)
        }
        newHeard = ""
        newWrite = ""
    }

    private func exportFile() -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("Aere Words.txt")
        try? MyWordsFile.export(terms: terms, replacements: replacements).write(to: url, atomically: true, encoding: .utf8)
        return url
    }

    private func importFile(_ result: Result<URL, Error>) {
        guard case .success(let url) = result else { return }
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        guard let text = try? String(contentsOf: url, encoding: .utf8) else {
            importMessage = "Couldn't read that file."
            return
        }
        let parsed = MyWordsFile.parse(text)
        let merged = MyWordsFile.merge(parsed, intoTerms: terms, replacements: replacements)
        terms = merged.terms
        replacements = merged.replacements
        importMessage = "Added \(merged.added)" + (parsed.skipped > 0 ? ", skipped \(parsed.skipped) lines" : "")
    }
}

// MARK: - What Aere Learned

struct LearnedFixesView: View {
    @State private var learnOn = AppGroupConfig.learnFromDictationEdits
    @State private var records = AppGroupConfig.learnedDictationFixes
    @Environment(\.scenePhase) private var scenePhase

    var body: some View {
        let learned = DictationLearningRule.learned(records)
        let waiting = records.filter { record in
            record.contradictions == 0 && !learned.contains { $0.id == record.id }
        }
        StyledPage(title: Page.learned.title) {
            StyledSection(footer: "After a dictation, Aere notices when you change one of its words. When you make the same fix twice and never undo it, Aere makes it for you. Never in password or code fields.") {
                StyledToggleRow(title: "Learn From My Fixes",
                                subtitle: "Only the changed words are kept, never the dictation.",
                                isOn: $learnOn, identifier: "toggle.learnFromFixes")
            }

            StyledSection(title: "Learned",
                          footer: learned.isEmpty ? "Nothing yet. Fix a dictated word twice the same way and it shows up here." : "Switch one off to stop it, or delete it.") {
                ForEach(learned) { fix in
                    HStack(spacing: 12) {
                        Toggle(isOn: binding(for: fix)) {
                            VStack(alignment: .leading, spacing: 2) {
                                Text("\(fix.heard) → \(fix.meant)").font(.body).foregroundStyle(.ink)
                                Text("Fixed \(fix.count) times").font(.footnote).foregroundStyle(.inkSecondary)
                            }
                        }
                        .toggleStyle(ScribbleToggleStyle(seed: fix.heard))
                        .accessibilityIdentifier("learned.\(fix.heard)")
                        deleteButton(fix)
                    }
                    .rowPadding()
                }
            }

            if !waiting.isEmpty {
                StyledSection(title: "Seen Once", footer: "Fix it once more and Aere learns it.") {
                    ForEach(waiting) { fix in
                        HStack(spacing: 12) {
                            Text("\(fix.heard) → \(fix.meant)").font(.body).foregroundStyle(.ink)
                            Spacer(minLength: 8)
                            deleteButton(fix)
                        }
                        .rowPadding()
                    }
                }
            }

            if !records.isEmpty {
                StyledSection(seed: "learned.deleteAll") {
                    Button(role: .destructive) {
                        records = []
                    } label: {
                        NavRowLabel(title: "Delete Everything Aere Learned", systemImage: "trash", showsChevron: false)
                    }
                    .styledRowButton()
                    .accessibilityIdentifier("learned.deleteAll")
                }
            }
        }
        .onChange(of: learnOn) { _, new in AppGroupConfig.learnFromDictationEdits = new }
        .onChange(of: records) { _, new in AppGroupConfig.learnedDictationFixes = new }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active { records = AppGroupConfig.learnedDictationFixes }
        }
    }

    private func binding(for fix: LearnedDictationFix) -> Binding<Bool> {
        Binding(
            get: { records.first { $0.id == fix.id }?.isEnabled ?? true },
            set: { value in
                if let index = records.firstIndex(where: { $0.id == fix.id }) { records[index].isEnabled = value }
            }
        )
    }

    private func deleteButton(_ fix: LearnedDictationFix) -> some View {
        Button(role: .destructive) {
            records.removeAll { $0.id == fix.id }
        } label: {
            Image(systemName: "trash")
        }
        .textButtonStyle(secondary: true)
        .accessibilityLabel("Delete \(fix.heard) to \(fix.meant)")
    }
}

// MARK: - Dictation History

struct DictationHistoryView: View {
    @State private var enabled = AppGroupConfig.dictationHistoryEnabled
    @State private var items = AppGroupConfig.dictationHistory
    /// Home still shows the last text dictated outside the keyboard.
    @State private var hasOutside = OutsideDictationHistory.last() != nil
    @State private var query = ""
    @State private var copiedID: UUID?
    @State private var confirmingClear = false
    @Environment(\.scenePhase) private var scenePhase

    var body: some View {
        let shown = DictationHistory.search(items, for: query)
        StyledPage(title: Page.history.title) {
            StyledSection(footer: "Keeps your last \(DictationHistory.maxItems) dictations for 7 days, on this iPhone only, so you can copy one again or paste it with Last Dictation in the keyboard. Never from password or code fields. Turning it off deletes the history.") {
                StyledToggleRow(title: "Keep Dictation History",
                                subtitle: "Last \(DictationHistory.maxItems) dictations, 7 days.",
                                isOn: $enabled, identifier: "toggle.dictationHistory")
            }

            if enabled {
                if !items.isEmpty {
                    TextField("Search", text: $query)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .styledInputField(seed: "history.search")
                        .accessibilityIdentifier("history.search")
                }
                StyledSection(title: "Recent",
                              footer: items.isEmpty ? "Nothing yet. Your dictations show up here." : nil) {
                    ForEach(shown) { item in
                        historyRow(item)
                    }
                }
                if !items.isEmpty || hasOutside {
                    StyledSection(seed: "history.clear") {
                        Button(role: .destructive) { confirmingClear = true } label: {
                            NavRowLabel(title: "Clear History", systemImage: "trash", showsChevron: false)
                        }
                        .styledRowButton()
                        .accessibilityIdentifier("history.clear")
                    }
                }
            }
        }
        .confirmationDialog("Clear all dictation history?", isPresented: $confirmingClear, titleVisibility: .visible) {
            Button("Clear History", role: .destructive) {
                AppGroupConfig.clearDictationHistory()
                items = []
                hasOutside = false
            }
        }
        .onChange(of: enabled) { _, new in
            AppGroupConfig.dictationHistoryEnabled = new
            reload()
        }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active { reload() }
        }
        .onAppear { reload() }
    }

    private func reload() {
        items = AppGroupConfig.dictationHistory
        hasOutside = OutsideDictationHistory.last() != nil
    }

    private func historyRow(_ item: DictationHistoryItem) -> some View {
        HStack(alignment: .top, spacing: 12) {
            VStack(alignment: .leading, spacing: 3) {
                Text(item.text).font(.body).foregroundStyle(.ink)
                    .lineLimit(4)
                    .fixedSize(horizontal: false, vertical: true)
                Text(item.at, format: .relative(presentation: .named))
                    .font(.footnote).foregroundStyle(.inkSecondary)
            }
            .accessibilityElement(children: .combine)
            .accessibilityIdentifier("history.item")
            Spacer(minLength: 8)
            Button(copiedID == item.id ? "Copied" : "Copy") {
                UIPasteboard.general.string = item.text
                copiedID = item.id
            }
            .secondaryButtonStyle(seed: "history.copy.\(item.id)", compact: true)
            .accessibilityIdentifier("history.copy")
            Button(role: .destructive) {
                AppGroupConfig.removeDictationHistoryItem(item.id)
                items.removeAll { $0.id == item.id }
            } label: {
                Image(systemName: "trash")
            }
            .textButtonStyle(secondary: true)
            .accessibilityLabel("Delete")
        }
        .rowPadding()
    }
}
