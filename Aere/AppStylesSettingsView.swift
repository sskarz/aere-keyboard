import SwiftUI

/// Settings › Dictation Cleanup › Style for Each App: the apps the person's automation named (Shared/AppStyles.swift), a style
/// for each, and how to set the automation up.
struct AppStylesSettingsView: View {
    private enum Choice: Hashable, Identifiable {
        case usual, own(DictationStyleChoice)

        var id: Self { self }
        static let all: [Choice] = [.usual] + DictationStyleChoice.all.map { .own($0) }

        var title: String {
            switch self {
            case .usual: return "Usual"
            case .own(let choice): return choice.title
            }
        }
    }

    @Environment(\.scenePhase) private var scenePhase
    @State private var apps: [AppStyleEntry] = []
    @State private var newName = ""

    var body: some View {
        StyledPage(title: "Style for Each App") {
            StyledSection(title: "Your Apps",
                          footer: "Usual is the style on the page before. While you dictate in one of these apps, the style you pick in the bar is kept for that app.") {
                if apps.isEmpty {
                    Text("Apps show up here once the automation below has run in them.")
                        .font(.body).foregroundStyle(.inkSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                        .rowPadding()
                }
                ForEach(apps) { app in
                    HStack(spacing: 0) {
                        StyledChoiceRow(title: app.name, options: Choice.all, optionTitle: \.title, selection: style(of: app),
                                        identifier: "appStyle.\(app.id)")
                        Button {
                            AppStyleStore().remove(app.name)
                            reload()
                        } label: {
                            Image(systemName: "minus.circle").font(.body).foregroundStyle(.inkSecondary)
                                .frame(width: 44, height: 44)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("Remove \(app.name)")
                    }
                }
                HStack(spacing: 12) {
                    TextField("App name", text: $newName)
                        .autocorrectionDisabled()
                        .submitLabel(.done)
                        .onSubmit(add)
                        .styledInputField()
                        .accessibilityIdentifier("appStyle.newName")
                    Button("Add", action: add)
                        .secondaryButtonStyle(compact: true)
                        .disabled(AppStyleStore.cleanedName(newName) == nil)
                        .accessibilityIdentifier("appStyle.add")
                }
                .rowPadding()
            }

            StyledSection(title: "Set It Up Once",
                          footer: "iOS doesn't tell a keyboard which app it's in, so a Shortcuts automation does. The names stay on this iPhone. If an automation doesn't run, you get your usual style.") {
                step(1, "In Shortcuts, open Automation, tap + and choose App.")
                step(2, "Choose your apps, tick both Is Opened and Is Closed, and choose Run Immediately.")
                step(3, "Make a new blank automation and add Get Current App.")
                step(4, "Add Aere's Use Style for App, and put Current App in its field.")
                Link(destination: URL(string: "shortcuts://")!) {
                    NavRowLabel(title: "Open Shortcuts", systemImage: "arrow.up.forward.app")
                }
                .styledRowButton()
                .accessibilityIdentifier("appStyle.openShortcuts")
            }
        }
        .onAppear(perform: reload)
        .onChange(of: scenePhase) { _, phase in if phase == .active { reload() } }
    }

    private func reload() { apps = AppStyleStore().apps }

    private func add() {
        guard let name = AppStyleStore.cleanedName(newName) else { return }
        let store = AppStyleStore()
        if store.entry(for: name) == nil { store.setStyle(nil, for: name) }
        newName = ""
        reload()
    }

    private func style(of app: AppStyleEntry) -> Binding<Choice> {
        Binding(get: { DictationStyleChoice(stored: app.style).map(Choice.own) ?? .usual },
                set: { choice in
                    if case .own(let own) = choice { AppStyleStore().setStyle(own.stored, for: app.name) }
                    else { AppStyleStore().setStyle(nil, for: app.name) }
                    reload()
                })
    }

    private func step(_ number: Int, _ text: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 12) {
            StepNumber(number: number, done: false)
            Text(text).font(.body).foregroundStyle(.ink)
                .fixedSize(horizontal: false, vertical: true)
        }
        .rowPadding()
        .accessibilityElement(children: .combine)
    }
}
