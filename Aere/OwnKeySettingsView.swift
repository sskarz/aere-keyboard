import SwiftUI

// Settings › Dictation Cleanup › Cleaned Up By: this iPhone, or a provider with the person's own key
// (docs/research/own-key-cleanup.md).

/// The choice, on the cleanup page. A provider opens its page, where it is turned on.
struct CleanupProviderSection: View {
    /// The provider in use, kept by the page: its style rows depend on it.
    @Binding var active: CleanupProvider?
    @State private var problem: String?

    var body: some View {
        StyledSection(title: "Cleaned Up By",
                      footer: "With your own key, the words go to that company. Your voice always stays on this iPhone, and your iPhone does the cleanup whenever the company can't.") {
            Button {
                OwnKeySettings().turnOff()
                refresh()
            } label: {
                row("This iPhone", isSelected: active == nil)
            }
            .styledRowButton()
            .accessibilityAddTraits(active == nil ? .isSelected : [])
            .accessibilityIdentifier("cleanup.by.iPhone")

            ForEach(CleanupProvider.allCases) { provider in
                NavigationLink {
                    CleanupProviderView(provider: provider)
                } label: {
                    row(provider.title, detail: active == provider ? problem : nil, isSelected: active == provider, showsChevron: true)
                }
                .styledRowButton()
                .accessibilityAddTraits(active == provider ? .isSelected : [])
                .accessibilityIdentifier("cleanup.by.\(provider.rawValue)")
            }
        }
        .onAppear { refresh() }
    }

    private func refresh() {
        let settings = OwnKeySettings()
        active = settings.active?.provider
        problem = active.flatMap { settings.health.problem?.message(for: $0) }
    }

    private func row(_ title: String, detail: String? = nil, isSelected: Bool, showsChevron: Bool = false) -> some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.body.weight(isSelected ? .semibold : .regular)).foregroundStyle(.ink)
                if let detail {
                    Text(detail).font(.footnote).foregroundStyle(.warningText)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            Spacer(minLength: 8)
            if isSelected {
                Image(systemName: "checkmark").font(.body.weight(.bold)).foregroundStyle(.brandAccent).accessibilityHidden(true)
            }
            if showsChevron { RowChevron() }
        }
        .rowPadding()
        .contentShape(Rectangle())
    }
}

/// One provider: what is sent, the key, Turn On (the consent), the model.
struct CleanupProviderView: View {
    let provider: CleanupProvider

    private let store: OwnKeyStoring = KeychainOwnKeyStore()
    @State private var isOn = false
    @State private var hasKey = false
    @State private var isReplacing = false
    /// What is typed here, until it is saved. A saved key is never read back into the page.
    @State private var typedKey = ""
    @State private var isChecking = false
    @State private var turningOn: Task<Void, Never>?
    @State private var message: String?
    @State private var problem: String?
    @State private var model = ""

    private var asksForKey: Bool { !hasKey || isReplacing }

    var body: some View {
        StyledPage(title: provider.title) {
            StyledSection(title: "What Is Sent") {
                VStack(alignment: .leading, spacing: 8) {
                    Text("The words you dictate, after your iPhone has turned them into text, and your style instruction go to \(provider.title) to be tidied. Your voice stays on this iPhone.")
                        .font(.body).foregroundStyle(.ink)
                    Text("Replacements and spellings from My Words are already in that text, and so are names spelled the way they stand in the text box. Text you clean up in Try It goes there too.")
                        .font(.footnote).foregroundStyle(.inkSecondary)
                    Text("They go straight from your iPhone, under your own account and \(provider.title)'s terms. Never from Incognito or password fields.")
                        .font(.footnote).foregroundStyle(.inkSecondary)
                    if provider == .openRouter {
                        Text("OpenRouter passes them on to a company that runs the model. Aere asks for ones that don't collect your text or train on it. Some may keep it for a while to prevent abuse.")
                            .font(.footnote).foregroundStyle(.inkSecondary)
                    }
                }
                .fixedSize(horizontal: false, vertical: true)
                .rowPadding()
                .accessibilityIdentifier("ownKey.disclosure")
                Link(destination: provider.privacyURL) {
                    NavRowLabel(title: "\(provider.title)'s Privacy Policy", systemImage: "hand.raised.fill")
                }
                .styledRowButton()
            }

            StyledSection(title: "Your Key", footer: message ?? "The key is kept in this iPhone's Keychain.",
                          tone: message == nil ? .normal : .warning) {
                if asksForKey {
                    SecureField("Paste your \(provider.title) key", text: $typedKey)
                        .textContentType(.none)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .font(.body)
                        .styledInputField()
                        .rowPadding()
                        .accessibilityIdentifier("ownKey.field")
                    Link(destination: provider.keyPageURL) {
                        NavRowLabel(title: "Get a Key", systemImage: "key.fill", subtitle: provider.keyPageURL.host())
                    }
                    .styledRowButton()
                } else {
                    HStack(spacing: 12) {
                        Text("Key saved").font(.body).foregroundStyle(.ink)
                        Spacer(minLength: 8)
                        Button("Replace") { isReplacing = true }
                            .secondaryButtonStyle(compact: true)
                            .accessibilityIdentifier("ownKey.replace")
                        Button("Remove") { removeKey() }
                            .secondaryButtonStyle(compact: true)
                            .accessibilityIdentifier("ownKey.remove")
                    }
                    .disabled(isChecking)
                    .rowPadding()
                }
            }

            if isOn && !isReplacing {
                if let problem {
                    StyledSection(title: "Last Problem", tone: .warning) {
                        Text(problem).font(.body).foregroundStyle(.ink)
                            .fixedSize(horizontal: false, vertical: true)
                            .rowPadding()
                            .accessibilityIdentifier("ownKey.problem")
                    }
                }
                StyledSection(title: "Model") {
                    NavigationLink {
                        CleanupModelView(provider: provider, selected: $model)
                    } label: {
                        NavRowLabel(title: model, systemImage: "slider.horizontal.3",
                                    subtitle: model == provider.defaultModel ? "Aere's choice" : nil)
                    }
                    .styledRowButton()
                    .accessibilityIdentifier("ownKey.model")
                }
                Button("Turn Off") { turnOff() }
                    .secondaryButtonStyle()
                    .accessibilityIdentifier("ownKey.turnOff")
            } else {
                Button {
                    turningOn = Task { await turnOn() }
                } label: {
                    Text(isChecking ? "Checking the Key…" : "Turn On")
                }
                .primaryCTAStyle()
                .disabled(isChecking || (asksForKey && typedKey.isEmpty))
                .accessibilityIdentifier("ownKey.turnOn")
            }
        }
        .task { await refresh() }
        .onDisappear {
            turningOn?.cancel()
            typedKey = ""
        }
    }

    private func refresh() async {
        let settings = OwnKeySettings()
        isOn = settings.active?.provider == provider
        problem = isOn ? settings.health.problem?.message(for: provider) : nil
        model = settings.model(for: provider)
        let store = store, provider = provider
        hasKey = await Task.detached { ((try? store.key(for: provider)) ?? nil) != nil }.value
    }

    /// Checks the key without any of the person's words, keeps it, and turns the provider on.
    private func turnOn() async {
        message = nil
        isChecking = true
        defer { isChecking = false }
        do {
            try await OwnKeySetup(store: store).turnOn(provider, pasted: asksForKey ? typedKey : nil)
            typedKey = ""
            isReplacing = false
        } catch {
            let problem = error as? OwnKeySetup.Problem ?? .unreachable
            if problem == .cancelled { return }
            message = problem.message(for: provider)
        }
        await refresh()
    }

    private func turnOff() {
        OwnKeySettings().turnOff()
        Task { await refresh() }
    }

    private func removeKey() {
        // Off first: whatever the Keychain says, nothing more is sent.
        OwnKeySettings().keyChanged(for: provider, removed: true)
        do {
            try store.removeKey(for: provider)
            message = nil
        } catch {
            message = "The key couldn't be removed. Try again, or delete it at \(provider.title)."
        }
        Task { await refresh() }
    }
}

/// The provider's own list, read when the page opens: models come and go often.
private struct CleanupModelView: View {
    let provider: CleanupProvider
    @Binding var selected: String

    @State private var models: [String]?
    @State private var isLoading = true
    @State private var search = ""

    private var shown: [String] {
        (models ?? []).filter { $0 != provider.defaultModel && (search.isEmpty || $0.localizedCaseInsensitiveContains(search)) }
    }

    var body: some View {
        StyledPage(title: "Model") {
            StyledSection(title: "Aere's Choice", footer: "Picked for its speed. Others may be slower or change more of your words.") {
                row(provider.defaultModel)
            }
            StyledSection(title: "From \(provider.title)") {
                if isLoading {
                    HStack(spacing: 12) {
                        StyledActivityIndicator().controlSize(.small)
                        Text("Loading…").font(.body).foregroundStyle(.inkSecondary)
                    }
                    .rowPadding()
                } else if models == nil {
                    Text("The list couldn't be loaded.").font(.body).foregroundStyle(.inkSecondary).rowPadding()
                } else {
                    if (models?.count ?? 0) > 20 {
                        TextField("Search", text: $search)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                            .styledInputField()
                            .rowPadding()
                    }
                    ForEach(shown.prefix(60), id: \.self) { row($0) }
                    if shown.count > 60 {
                        Text("Search to see more.").font(.footnote).foregroundStyle(.inkSecondary).rowPadding()
                    }
                }
            }
        }
        .task {
            let provider = provider
            models = await Task.detached { () -> [String]? in
                guard let key = (try? KeychainOwnKeyStore().key(for: provider)) ?? nil else { return nil }
                return await OwnKeyCheck.models(for: provider, key: key)
            }.value
            isLoading = false
        }
    }

    private func row(_ name: String) -> some View {
        Button {
            OwnKeySettings().setModel(name, for: provider)
            selected = name
        } label: {
            HStack(spacing: 12) {
                Text(name).font(.body.weight(name == selected ? .semibold : .regular)).foregroundStyle(.ink)
                Spacer(minLength: 8)
                if name == selected {
                    Image(systemName: "checkmark").font(.body.weight(.bold)).foregroundStyle(.brandAccent).accessibilityHidden(true)
                }
            }
            .rowPadding()
            .contentShape(Rectangle())
        }
        .styledRowButton()
        .accessibilityAddTraits(name == selected ? .isSelected : [])
    }
}
