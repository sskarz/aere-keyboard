import SwiftUI

/// Settings › Dictation Cleanup › Style for Each App: the apps the person's automation named (Shared/AppStyles.swift), a style
/// for each, and the setup in the Shortcuts app with its floating window (AppStylesGuide.swift).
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
    @Environment(\.openURL) private var openURL
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var apps: [AppStyleEntry] = []
    @State private var isOn = false
    /// "Show the Steps", after the setup.
    @State private var showsSteps = false
    @State private var shortcutsIsMissing = false
    private var window: AppStylesGuideWindow { .shared }
    private let way = AppStylesGuide.way()

    var body: some View {
        StyledPage(title: "Style for Each App") {
            // While the window is up its card stays: it closes into it.
            if isOn && (showsSteps || !window.isUp) { afterSetup } else { setup }
            yourApps
        }
        .onAppear(perform: reload)
        .onChange(of: scenePhase) { _, phase in if phase == .active { reload() } }
        .onChange(of: window.runs) { reload() }
        .onChange(of: window.showsOn) { _, shows in if !shows { showsSteps = false } }
        .alert("Shortcuts Isn't Installed", isPresented: $shortcutsIsMissing) {
            Button("OK", role: .cancel) {}
        } message: {
            Text("Get Apple's Shortcuts app from the App Store, then try again.")
        }
    }

    // MARK: Set Up

    private var setup: some View {
        StyledSection(title: "Set Up",
                      footer: "iOS doesn't tell a keyboard which app it's in, so a shortcut does. The names stay on this iPhone.") {
            if let destination = AppStylesGuide.destination(for: way) {
                steps(destination)
            } else {
                Text("This needs iOS 18.2 or later.")
                    .font(.body).foregroundStyle(.inkSecondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .rowPadding()
            }
        }
    }

    private func steps(_ destination: URL) -> some View {
        VStack(spacing: 14) {
            AppStylesGuideCard(steps: AppStylesGuide.steps(for: way))
            Button("Set Up in Shortcuts") { startSetup(destination) }
                .primaryCTAStyle(seed: "Set Up in Shortcuts")
                .accessibilityIdentifier("appStyle.setUp")
        }
        .rowPadding()
    }

    private var afterSetup: some View {
        StyledSection(title: "Set Up") {
            HStack(spacing: 12) {
                Text("On").font(.body).foregroundStyle(.ink)
                Spacer(minLength: 8)
                ScribbleCheckShape(seed: 7)
                    .stroke(ScribbleKit.accent, style: StrokeStyle(lineWidth: ScribbleKit.marker, lineCap: .round, lineJoin: .round))
                    .frame(width: 18, height: 18)
                    .accessibilityHidden(true)
            }
            .rowPadding()
            .accessibilityElement(children: .combine)
            .accessibilityIdentifier("appStyle.on")
            Button {
                open(AppStylesGuide.changeAppsDestination(readyMade: AppStyleStore().usesReadyMadeShortcut))
            } label: {
                NavRowLabel(title: "Change Apps", systemImage: "arrow.up.forward.app")
            }
            .styledRowButton()
            .accessibilityIdentifier("appStyle.changeApps")
            if let destination = AppStylesGuide.destination(for: way) {
                if showsSteps {
                    steps(destination)
                } else {
                    Button { showsSteps = true } label: {
                        NavRowLabel(title: "Show the Steps", systemImage: "list.number", showsChevron: false)
                    }
                    .styledRowButton()
                    .accessibilityIdentifier("appStyle.showSteps")
                }
            }
        }
    }

    private func startSetup(_ destination: URL) {
        AppStyleStore().noteSetup(readyMade: way == .readyMade)
        window.start(AppStylesGuide.steps(for: way), stillPictures: reduceMotion) { open(destination) }
    }

    private func open(_ url: URL) {
        openURL(url) { isOpened in
            // In the background iOS opens nothing: that says nothing about Shortcuts.
            guard !isOpened, UIApplication.shared.applicationState == .active else { return }
            window.cancel()
            shortcutsIsMissing = true
        }
    }

    // MARK: Your Apps

    private var yourApps: some View {
        StyledSection(title: "Your Apps",
                      footer: apps.isEmpty ? nil : "Usual is the style on the page before. While you dictate in one of these apps, the style you pick in the bar is kept for that app.") {
            if apps.isEmpty {
                Text(isOn ? "Open an app you picked, and it shows up here." : "Your apps show up here.")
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
        }
    }

    private func reload() {
        let store = AppStyleStore()
        apps = store.apps
        isOn = store.isOn
    }

    private func style(of app: AppStyleEntry) -> Binding<Choice> {
        Binding(get: { DictationStyleChoice(stored: app.style).map(Choice.own) ?? .usual },
                set: { choice in
                    if case .own(let own) = choice { AppStyleStore().setStyle(own.stored, for: app.name) }
                    else { AppStyleStore().setStyle(nil, for: app.name) }
                    reload()
                })
    }
}
