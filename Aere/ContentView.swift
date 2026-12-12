import Observation
import SwiftUI

/// App-wide state shared by every screen.
@MainActor
@Observable
final class AppModel {
    static let onboardingCompletedKey = "app.onboardingCompleted"

    let launch: LaunchOptions
    let settings: KeyboardSettings
    let monitor = KeyboardStatusMonitor()
    /// Text in the Try It field. Lives here so it survives the stack ↔ split switch on fold / unfold.
    var tryItText: String
    var isShowingOnboarding: Bool
    /// Set by `--focus-test-field`; consumed by the first Try It field that appears.
    var pendingTestFieldFocus: Bool
    /// Folded navigation path. Lives here so it survives the stack ↔ split switch on fold / unfold.
    var path: [Page] = []
    // MARK: onboarding (the "Try it" lessons, LessonViews.swift)
    /// The practice cover opened from Learn or What's New.
    var lessonRun: LessonRun?
    /// The newest lesson release the person has seen (What's New offers newer ones).
    var lessonsSeenRelease = LessonProgress.seenRelease()

    var isDeveloperMenuVisible: Bool { settings.developerMenuUnlocked || launch.developer }

    init(launch: LaunchOptions = .current) {
        self.launch = launch
        if launch.resetOnboarding {
            UserDefaults.standard.removeObject(forKey: Self.onboardingCompletedKey)
        }
        if launch.resetDeveloper {
            AppGroupConfig.developerMenuUnlocked = false
        }
        #if DEBUG
        // voice: the keyboard's synthetic speech for UI tests (`debug.syntheticTranscript`).
        if let script = launch.syntheticTranscript {
            AppGroupConfig.defaults.set(script, forKey: "debug.syntheticTranscript")
        } else {
            // Only while the app was launched with it: the next launch (or test) gets the real microphone again.
            AppGroupConfig.defaults.removeObject(forKey: "debug.syntheticTranscript")
        }
        // Typing languages for UI tests (`--typing-languages`); a later test launch without them gets English back.
        if let languages = launch.typingLanguages {
            AppGroupConfig.keyboardLanguages = languages
            AppGroupConfig.activeTypingLanguage = nil
            AppGroupConfig.defaults.set(true, forKey: "debug.typingLanguagesFromLaunch")
        } else if AppGroupConfig.defaults.bool(forKey: "debug.typingLanguagesFromLaunch") {
            AppGroupConfig.keyboardLanguages = KeyboardLanguageSettings()
            AppGroupConfig.activeTypingLanguage = nil
            AppGroupConfig.defaults.removeObject(forKey: "debug.typingLanguagesFromLaunch")
        }
        #endif
        settings = KeyboardSettings()
        tryItText = launch.prefillText ?? ""
        pendingTestFieldFocus = launch.focusTestField
        isShowingOnboarding = launch.showOnboarding
            || (!launch.skipOnboarding && !UserDefaults.standard.bool(forKey: Self.onboardingCompletedKey))
        if let raw = launch.openPage, let page = Page(rawValue: raw) {
            path = [page]
            isShowingOnboarding = false
        }
        // onboarding: lesson launch options (Debug only, see LaunchOptions).
        if launch.resetLessons {
            LessonProgress.reset()
            if let seen = launch.lessonsSeenRelease { LessonProgress.markSeen(release: seen) }
            lessonsSeenRelease = LessonProgress.seenRelease()
        }
        // (A leftover scripted dictation is cleared above, with voice's `--synthetic-transcript`.)
        if let id = launch.openLesson {
            let lessons = LessonCatalog.available
            let start = lessons.firstIndex { $0.id == id }
            if id == "all" || start != nil {
                lessonRun = LessonRun(lessonIDs: lessons.map(\.id), start: start ?? 0)
                isShowingOnboarding = false
            }
        }
    }

    /// "Not Now" and "Done" both end onboarding; the status card on Home carries on from there.
    func finishOnboarding() {
        UserDefaults.standard.set(true, forKey: Self.onboardingCompletedKey)
        isShowingOnboarding = false
        // Left before the speech model step: Parakeet, the default, now downloads on Wi-Fi on its own.
        ParakeetModelDownload.shared.startIfWanted()
    }

    func showOnboarding() {
        isShowingOnboarding = true
    }

    func resetOnboarding() {
        UserDefaults.standard.removeObject(forKey: Self.onboardingCompletedKey)
        isShowingOnboarding = true
    }
}

/// Every page reachable from Home.
enum Page: String, Hashable, CaseIterable, Identifiable {
    case typing, languages, layout, bottomRow, smart, dictation, cleanup, translate, sounds, appearance, tips, about, developer
    case learn // onboarding: the "Try it" lessons
    // words: Dictation › Your Words
    case myWords, learned, history

    var id: String { rawValue }

    var title: String {
        switch self {
        case .typing: return "Typing"
        case .languages: return "Languages"
        case .layout: return "Layout"
        case .bottomRow: return "Bottom Row"
        case .smart: return "Smart Suggestions"
        case .dictation: return "Dictation"
        case .cleanup: return "Dictation Cleanup"
        case .translate: return "Translate What I Say"
        case .sounds: return "Sounds & Haptics"
        case .appearance: return "Appearance"
        case .tips: return "Keyboard Tips"
        case .about: return "About"
        case .developer: return "Developer"
        case .learn: return "Learn \(AppBrand.appName)"
        case .myWords: return "My Words"
        case .learned: return "What Aere Learned"
        case .history: return "Dictation History"
        }
    }

    var systemImage: String {
        switch self {
        case .typing: return "textformat"
        case .languages: return "globe"
        case .layout: return "keyboard"
        case .bottomRow: return "rectangle.bottomhalf.inset.filled"
        case .smart: return AereFixMark.symbolName
        case .dictation: return "mic.fill"
        case .cleanup: return "wand.and.stars"
        case .translate: return "character.bubble"
        case .sounds: return "speaker.wave.2.fill"
        case .appearance: return "paintbrush.fill"
        case .tips: return "lightbulb.fill"
        case .about: return "info.circle.fill"
        case .developer: return "hammer.fill"
        case .learn: return "graduationcap.fill"
        case .myWords: return "character.book.closed"
        case .learned: return "graduationcap"
        case .history: return "clock.arrow.circlepath"
        }
    }

    var identifier: String { "nav.\(rawValue)" }
}

extension EnvironmentValues {
    /// Set in the unfolded split view: page rows select the detail page instead of pushing.
    @Entry var pageSelection: Binding<Page>? = nil
}

/// A Home row that opens a page: pushes when folded, selects the detail column when unfolded.
struct PageLink: View {
    var page: Page
    var subtitle: String?
    @Environment(\.pageSelection) private var selection

    var body: some View {
        Group {
            if let selection {
                let isSelected = selection.wrappedValue == page
                Button {
                    selection.wrappedValue = page
                } label: {
                    NavRowLabel(title: page.title, systemImage: page.systemImage, subtitle: subtitle,
                                isSelected: isSelected)
                }
                .accessibilityAddTraits(isSelected ? .isSelected : [])
            } else {
                NavigationLink(value: page) {
                    NavRowLabel(title: page.title, systemImage: page.systemImage, subtitle: subtitle)
                }
            }
        }
        .styledRowButton()
        .accessibilityIdentifier(page.identifier)
    }
}

struct PageDestination: View {
    var page: Page

    var body: some View {
        switch page {
        case .typing: TypingSettingsView()
        case .languages: LanguagesSettingsView()
        case .layout: LayoutSettingsView()
        case .bottomRow: BottomRowEditorView()
        case .smart: SmartSuggestionsView()
        case .dictation: DictationSettingsView()
        case .cleanup: DictationCleanupSettingsView()
        case .translate: DictationTranslationSettingsView()
        case .sounds: FeedbackSettingsView()
        case .appearance: AppearanceSettingsView()
        case .tips: KeyboardTipsView()
        case .about: AboutView()
        case .developer: DeveloperView()
        case .learn: LearnView()
        case .myWords: MyWordsView()
        case .learned: LearnedFixesView()
        case .history: DictationHistoryView()
        }
    }
}

/// Root: a navigation stack on every iPhone and the folded Duo; a split view (Home on the left, a page
/// on the right) when the window is at least 700pt wide, i.e. the unfolded Duo. The app's look (fonts, tint)
/// is applied here and on the onboarding cover.
struct ContentView: View {
    @Environment(AppModel.self) private var model
    @SceneStorage("app.selectedPage") private var selectedPageRaw = Page.typing.rawValue

    static let wideLayoutMinWidth: CGFloat = 700

    var body: some View {
        @Bindable var model = model
        GeometryReader { proxy in
            if proxy.size.width >= Self.wideLayoutMinWidth {
                wideLayout
            } else {
                compactLayout
            }
        }
        .appStyle()
        .fullScreenCover(isPresented: $model.isShowingOnboarding) {
            OnboardingView()
                .environment(model)
                .appStyle()
        }
        // onboarding: the lesson practice opened from Learn or What's New.
        .fullScreenCover(item: $model.lessonRun) { run in
            LessonRunView(run: run)
                .environment(model)
                .appStyle()
        }
        .onAppear {
            if let raw = model.launch.openPage, Page(rawValue: raw) != nil { selectedPageRaw = raw }
        }
        .onChange(of: model.isDeveloperMenuVisible) { _, visible in
            if !visible {
                model.path.removeAll { $0 == .developer }
                if selectedPage == .developer { selectedPageRaw = Page.typing.rawValue }
            }
        }
    }

    private var selectedPage: Page {
        let page = Page(rawValue: selectedPageRaw) ?? .typing
        return page == .developer && !model.isDeveloperMenuVisible ? .typing : page
    }

    private var compactLayout: some View {
        @Bindable var model = model
        return NavigationStack(path: $model.path) {
            HomeView()
                .navigationDestination(for: Page.self) { PageDestination(page: $0) }
        }
    }

    private var wideLayout: some View {
        let selection = Binding<Page>(
            get: { selectedPage },
            set: { selectedPageRaw = $0.rawValue }
        )
        return NavigationSplitView(columnVisibility: .constant(.all)) {
            HomeView()
                .environment(\.pageSelection, selection)
                .navigationSplitViewColumnWidth(min: 340, ideal: 400, max: 460)
                .toolbar(removing: .sidebarToggle)
        } detail: {
            NavigationStack {
                PageDestination(page: selectedPage)
                    // Links inside a page (Layout › Bottom Row, Dictation › Cleanup) push within the detail column.
                    .navigationDestination(for: Page.self) { PageDestination(page: $0) }
            }
            .id(selectedPage)
        }
        .navigationSplitViewStyle(.balanced)
        .environment(\.horizontalSizeClass, .regular)
    }
}
