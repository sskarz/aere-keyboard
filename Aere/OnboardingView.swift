import SwiftUI

/// First-run setup, seven short steps (six where the iPhone can't run Parakeet). Every step has "Not Now" (the speech
/// model step has "Use Apple for Now" instead, the lessons "Skip All"); finishing or skipping marks onboarding as
/// done, and the status card on Home carries on from there. Reopen it from Home › Setup Guide. The last step is the
/// "Try it" lessons (LessonViews.swift), which Home › Learn Aere replays.
///
/// The speech model step comes second so Parakeet's 464 MB downloads while the person adds the keyboard, allows Full
/// Access and grants permissions. It's left out silently where the iPhone doesn't qualify (memory, iOS, language,
/// keyboard limit), where Apple was chosen, or where the model is already in.
struct OnboardingView: View {
    /// Raw values are the `--onboarding-step` numbers; `speechModel` came later, so it's 5 but shown second.
    /// `practice` (6), the "Try it" lessons (LessonViews.swift), is always last.
    enum Step: Int, CaseIterable {
        case welcome, addKeyboard, fullAccess, dictation, tryIt, speechModel, practice
    }

    @Environment(AppModel.self) private var model
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.scenePhase) private var scenePhase
    @State private var step: Step = .welcome
    /// Fixed when onboarding opens, so a download finishing mid-way doesn't renumber the steps.
    @State private var steps = Self.steps(offeringSpeechModel: Self.offersSpeechModel)
    @State private var download = ParakeetModelDownload.shared
    /// The lessons of the last step, made when it opens (with what's set up by then).
    @State private var practice: (session: LessonSession, hidDictation: Bool)?

    /// Whether this run shows the speech model step: Parakeet is the default (or chosen) and this iPhone could use it,
    /// but it isn't downloaded yet.
    static var offersSpeechModel: Bool { KeyboardParakeetPlan.current() == .awaitingDownload }

    static func steps(offeringSpeechModel: Bool) -> [Step] {
        [.welcome] + (offeringSpeechModel ? [.speechModel] : []) + [.addKeyboard, .fullAccess, .dictation, .tryIt, .practice]
    }

    private var index: Int { steps.firstIndex(of: step) ?? 0 }

    var body: some View {
        VStack(spacing: 0) {
            topBar
            if step == .practice, let practice {
                // The lessons bring their own controls (Skip / Next above the keyboard).
                LessonPracticeView(session: practice.session, hidDictation: practice.hidDictation,
                                   intro: "Last step: try a few things for real. Skip any of them.",
                                   finishTitle: "Skip All") {
                    model.finishOnboarding()
                }
                .transition(reduceMotion ? .opacity : AnyTransition(ScribbleRedrawTransition()))
            } else {
                StyledPage(maxWidth: 560) {
                    stepContent
                }
                .id(step)
                // The next step is painted over the current one with broad marker strokes.
                .transition(reduceMotion ? .opacity : AnyTransition(ScribbleRedrawTransition()))
            }
        }
        .safeAreaInset(edge: .bottom) { if step != .practice { bottomBar } }
        .background(ScribblePaperBackground())
        .environment(\.sharedPageBackground, true)
        .onAppear {
            if let raw = model.launch.onboardingStep, let start = Step(rawValue: raw) {
                step = steps.contains(start) ? start : .addKeyboard
            }
            download.refresh()
        }
        .onChange(of: step, initial: true) { _, step in
            guard step == .practice, practice == nil else { return }
            let firstRun = LessonCatalog.firstRun(model.lessonEnvironment)
            practice = (model.makeLessonSession(firstRun.lessons), firstRun.hidDictation)
            // The newest lessons have been offered: Home's What's New won't offer them again.
            model.markLessonsSeen()
        }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active {
                model.monitor.refresh()
                download.refresh()
            }
        }
    }

    // MARK: Chrome

    private var topBar: some View {
        HStack(spacing: 12) {
            Button {
                go(to: steps[max(index - 1, 0)])
            } label: {
                Image(systemName: "chevron.left").font(.body.weight(.bold))
                    .frame(width: 44, height: 44)
            }
            .textButtonStyle()
            .opacity(step == .welcome ? 0 : 1)
            .disabled(step == .welcome)
            .accessibilityLabel("Back")
            .accessibilityIdentifier("onboarding.back")

            // The progress thread: straight ink for done steps, the red cursor here, loops still to untangle.
            ScribbleProgressLine(count: steps.count, current: index)
                .frame(maxWidth: .infinity)
                .accessibilityHidden(true)

            Text("\(index + 1)/\(steps.count)")
                .font(.caption.weight(.bold))
                .foregroundStyle(.ink)
                .frame(minWidth: 44)
                .accessibilityLabel("Step \(index + 1) of \(steps.count)")
        }
        .padding(.horizontal, 12)
        .frame(maxWidth: 600)
        .frame(maxWidth: .infinity)
    }

    private var bottomBar: some View {
        VStack(spacing: 4) {
            Button(action: primaryAction) {
                Text(primaryTitle).frame(maxWidth: .infinity)
            }
            .primaryCTAStyle(seed: "onboarding.continue")
                .accessibilityIdentifier("onboarding.continue")
            if step == .speechModel && offersDownload {
                // Here "Not Now" would read as "not the download": this skips only the download.
                Button("Use Apple for Now") {
                    download.useAppleForNow()
                    next()
                }
                .textButtonStyle(secondary: true)
                .accessibilityIdentifier("onboarding.useApple")
            } else {
                Button("Not Now") { model.finishOnboarding() }
                    .textButtonStyle(secondary: true)
                    .accessibilityIdentifier("onboarding.notNow")
            }
        }
        .padding(.horizontal, 20)
        .padding(.top, 12)
        .padding(.bottom, 4)
        .frame(maxWidth: 560)
        .frame(maxWidth: .infinity)
        .background {
            ScribbleKit.paper
                .overlay(alignment: .top) { ScribbleRowDivider(seed: 9).padding(.horizontal, 12).offset(y: -1) }
                .ignoresSafeArea()
        }
    }

    private var primaryTitle: String {
        switch step {
        case .welcome: return "Continue"
        case .addKeyboard: return "Open Settings"
        case .fullAccess: return "Continue"
        case .dictation: return model.monitor.dictationPermissionsGranted ? "Continue" : (permissionsDenied ? "Open Settings" : "Allow")
        case .tryIt: return "Continue"
        case .practice: return "Done"
        case .speechModel:
            guard offersDownload else { return "Continue" }
            return download.isOnExpensiveNetwork ? "Download on Cellular" : "Download"
        }
    }

    /// The speech model step can start the download: it isn't in or running, and there's room for it.
    private var offersDownload: Bool {
        !download.isDownloaded && !download.state.isActive && download.hasSpace
    }

    private var permissionsDenied: Bool {
        model.monitor.microphone == .denied || model.monitor.speechRecognition == .denied
    }

    private func primaryAction() {
        switch step {
        case .welcome, .fullAccess:
            next()
        case .addKeyboard:
            KeyboardStatusMonitor.openAppSettings()
            next()
        case .dictation:
            if model.monitor.dictationPermissionsGranted {
                next()
            } else {
                Task {
                    await model.monitor.requestDictationPermissions()
                    if model.monitor.dictationPermissionsGranted { next() }
                }
            }
        case .tryIt:
            next()
        case .practice:
            model.finishOnboarding()
        case .speechModel:
            // Starts now and keeps going through the other steps, in the background too.
            if offersDownload { download.requestDownload() }
            next()
        }
    }

    private func next() {
        if index + 1 < steps.count { go(to: steps[index + 1]) }
    }

    private func go(to target: Step) {
        if reduceMotion { step = target } else { withAnimation(.easeInOut(duration: 0.6)) { step = target } }
    }

    // MARK: Steps

    @ViewBuilder
    private var stepContent: some View {
        switch step {
        case .welcome:
            HeroHeader(title: "Welcome to \(AppBrand.appName)", subtitle: AppBrand.tagline,
                       symbol: "keyboard.fill", illustration: .welcome)
                .accessibilityIdentifier("onboarding.welcome")
            StyledSection(title: "What's Inside") {
                featureRow("keyboard", "Feels like the iPhone keyboard", "Tuned for iPhone Duo, folded and unfolded.")
                featureRow("mic.fill", "Dictate without switching apps", "Tap 🎤 in the suggestion bar. It all happens on your iPhone.")
                featureRow("scribble", "Swipe, emoji and smarter autocorrect", "Slide to type, search emoji, and fix earlier words.")
            }

        case .addKeyboard:
            let heartbeat = model.monitor.heartbeat
            HeroHeader(title: "Add the Keyboard", subtitle: "Turn on \(AppBrand.keyboardName) in Settings.",
                       symbol: "keyboard.badge.ellipsis", illustration: .addKeyboard)
                .accessibilityIdentifier("onboarding.addKeyboard")
            StyledSection(title: "In Settings",
                          footer: "Or go to General › Keyboard › Keyboards › Add New Keyboard. These tick off once the keyboard shows up.") {
                checklistRow(1, "Tap Open Settings below", done: nil)
                checklistRow(2, "Tap Keyboards", done: nil)
                checklistRow(3, "Turn on \(AppBrand.keyboardName)", done: heartbeat != nil)
                checklistRow(4, "Turn on Allow Full Access", done: heartbeat?.hasFullAccess == true)
            }

        case .fullAccess:
            HeroHeader(title: "Why Full Access",
                       subtitle: "iOS shows a warning when you allow Full Access. Here's what \(AppBrand.appName) uses it for.",
                       symbol: "hand.raised.fill", illustration: .fullAccess)
                .accessibilityIdentifier("onboarding.fullAccess")
            StyledSection(title: "Full Access Lets") {
                featureRow("mic.fill", "Dictation", "The keyboard needs Full Access to use the microphone.")
                featureRow("slider.horizontal.3", "Your settings", "Settings you choose here reach the keyboard.")
            }
            StyledSection(title: "Never") {
                featureRow("wifi.slash", "By default, nothing leaves your iPhone", "What you type and say stays on this iPhone, unless you turn on cleanup with your own key.")
                featureRow("text.book.closed", "Only what helps you", "It keeps words it learns from you and your recent dictations, on this iPhone.")
            }
            StyledSection(seed: "onboarding.privacyPolicy") {
                Link(destination: AppBrand.privacyPolicyURL) {
                    NavRowLabel(title: "Privacy Policy", systemImage: "doc.text.magnifyingglass")
                }
                .styledRowButton()
                .accessibilityIdentifier("onboarding.privacyPolicy")
            }

        case .dictation:
            let monitor = model.monitor
            HeroHeader(title: "Allow Dictation",
                       subtitle: "Your voice never leaves your iPhone, and by default your text doesn't either.",
                       symbol: "mic.fill", illustration: .dictation)
                .accessibilityIdentifier("onboarding.dictation")
            StyledSection(title: "Permissions",
                          footer: "Dictation needs both. If you turned one off, turn it on in Settings.") {
                PermissionRow(title: "Microphone", systemImage: "mic", state: monitor.microphone,
                              identifier: "onboarding.microphone") {
                    Task { await monitor.requestMicrophone() }
                }
                PermissionRow(title: "Speech Recognition", systemImage: "waveform", state: monitor.speechRecognition,
                              identifier: "onboarding.speech") {
                    Task { await monitor.requestSpeechRecognition() }
                }
            }

        case .tryIt:
            let active = model.monitor.isActiveInThisApp
            HeroHeader(title: active ? "You're All Set" : "Try It",
                       subtitle: active ? "\(AppBrand.keyboardName) is working. Type away." : "Tap 🌐 and choose \(AppBrand.keyboardName).",
                       symbol: active ? "checkmark.circle.fill" : "globe", illustration: .tryIt(active: active))
                .accessibilityIdentifier("onboarding.tryIt")
            StyledSection(title: "Try It") {
                TryItField(identifier: "onboarding.tryField")
                if active {
                    HStack {
                        StatusTag(text: "\(AppBrand.keyboardName) is active", tone: .ok)
                        Spacer()
                    }
                    .rowPadding()
                    .accessibilityIdentifier("onboarding.keyboardActive")
                }
            }
            if steps.contains(.speechModel) || download.plan.keyboardLoads {
                // The download, then the keyboard getting Parakeet ready (it does that here, the first time it opens
                // after the download, with Full Access).
                StyledSection(title: "Speech Model") {
                    ParakeetStatusRow(showsActions: false)
                }
            }

        case .speechModel:
            speechModelStep

        case .practice:
            // Drawn by LessonPracticeView in `body`; this shows only for the moment before its session exists.
            EmptyView()
        }
    }

    // MARK: Speech model

    @ViewBuilder
    private var speechModelStep: some View {
        let state = download.state
        let progress: Double? = {
            switch state {
            case .downloading(let fraction): return fraction
            case .verifying: return 1
            case .waitingForWiFi, .waitingForConnection: return 0
            case .idle, .failed: return nil
            }
        }()
        HeroHeader(title: "Faster Dictation",
                   subtitle: "Parakeet is a speech model that runs on your iPhone. It writes your words faster.",
                   symbol: "waveform", illustration: .download(progress: progress, done: download.isDownloaded))
            .accessibilityIdentifier("onboarding.speechModel")
        StyledSection(title: "Parakeet",
                      footer: "Until it's ready, Apple's speech writes your text. The first time the keyboard opens after the download, it takes about 15 seconds to get Parakeet ready.") {
            if download.isDownloaded {
                statusRow("checkmark.seal.fill", "Downloaded", detail: "Parakeet is on this iPhone.",
                          tag: "Done", tone: .ok)
                    .accessibilityIdentifier("onboarding.speechModel.done")
            } else if state.isActive {
                downloadingRow(state)
            } else {
                statusRow("arrow.down.circle", "\(download.sizeText) · Wi-Fi recommended",
                          detail: "From Hugging Face, once. It keeps going while you set up, even if you leave the app.")
                    .accessibilityIdentifier("onboarding.speechModel.size")
                if download.isOnExpensiveNetwork {
                    statusRow("antenna.radiowaves.left.and.right", "You're on cellular",
                              detail: "Download now, or use Apple for now and download on Wi-Fi later from Home.",
                              tag: "Cellular", tone: .warning)
                        .accessibilityIdentifier("onboarding.speechModel.network")
                } else if !download.isOnline {
                    statusRow("wifi.slash", "You're offline",
                              detail: "It starts when you're back online.", tag: "Offline", tone: .warning)
                        .accessibilityIdentifier("onboarding.speechModel.network")
                }
                spaceRow
                if case .failed(let failure) = state, failure == .network || failure == .badFile {
                    statusRow("exclamationmark.arrow.circlepath", "It didn't finish",
                              detail: "Check your connection and try again.", tag: "Stopped", tone: .warning)
                }
            }
        }
    }

    private var spaceRow: some View {
        let free = download.freeBytes
        let needed = download.spaceNeeded
        return Group {
            if download.hasSpace {
                statusRow("internaldrive", "Free space",
                          detail: "Needs about \(ParakeetStatus.gigabytes(needed)), with room for the keyboard to prepare it.",
                          tag: free.map { "\(ParakeetStatus.gigabytes($0)) free" } ?? "OK", tone: .ok)
            } else {
                statusRow("internaldrive", "Not enough space",
                          detail: "Needs \(ParakeetStatus.gigabytes(needed)) free; this iPhone has \(ParakeetStatus.gigabytes(free ?? 0)). Use Apple for now and download later from Home.",
                          tag: "Needs space", tone: .warning)
            }
        }
        .accessibilityIdentifier("onboarding.speechModel.space")
    }

    private func downloadingRow(_ state: ParakeetModelDownload.State) -> some View {
        let (tag, title, detail): (String, String, String) = {
            switch state {
            case .downloading(let fraction):
                let done = ParakeetStatus.gigabytes(Int64(fraction * Double(download.totalBytes)))
                return ("\(Int(fraction * 100))%", "Downloading",
                        "\(done) of \(download.sizeText). Carry on with setup; it keeps going.")
            case .waitingForWiFi:
                return ("Waiting", "Waiting for Wi-Fi", "It starts when you're on Wi-Fi. Carry on with setup.")
            case .waitingForConnection:
                return ("Waiting", "Waiting for a connection", "It starts when you're online. Carry on with setup.")
            default:
                return ("Checking", "Checking the download", "Almost there.")
            }
        }()
        let fraction: Double = { if case .downloading(let f) = state { return f }; return state == .verifying ? 1 : 0 }()
        return HStack(alignment: .top, spacing: 12) {
            IconTile(systemName: "arrow.down.circle")
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 8) {
                    Text(title).font(.body.weight(.semibold)).foregroundStyle(.ink)
                    Spacer(minLength: 8)
                    StatusTag(text: tag, tone: .neutral, seed: "speechModel")
                }
                StyledProgressBar(value: fraction, seed: "speechModel.download").padding(.vertical, 2)
                Text(detail).font(.subheadline).foregroundStyle(.inkSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .rowPadding()
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("onboarding.speechModel.progress")
    }

    private func statusRow(_ symbol: String, _ title: String, detail: String, tag: String? = nil,
                           tone: StatusTag.Tone = .neutral) -> some View {
        HStack(alignment: .top, spacing: 12) {
            IconTile(systemName: symbol)
            VStack(alignment: .leading, spacing: 3) {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text(title).font(.body.weight(.semibold)).foregroundStyle(.ink)
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 8)
                    if let tag { StatusTag(text: tag, tone: tone, seed: title) }
                }
                Text(detail).font(.subheadline).foregroundStyle(.inkSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .rowPadding()
        .accessibilityElement(children: .combine)
    }

    // MARK: Rows

    private func featureRow(_ symbol: String, _ title: String, _ detail: String) -> some View {
        HStack(alignment: .top, spacing: 12) {
            IconTile(systemName: symbol)
            VStack(alignment: .leading, spacing: 3) {
                Text(title).font(.body.weight(.semibold)).foregroundStyle(.ink)
                Text(detail).font(.subheadline).foregroundStyle(.inkSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .rowPadding()
        .accessibilityElement(children: .combine)
    }

    /// Numbered step; `done` nil = an instruction that can't be detected, true/false = detected state.
    private func checklistRow(_ number: Int, _ title: String, done: Bool?) -> some View {
        HStack(spacing: 12) {
            StepNumber(number: number, done: done == true)
            Text(title).font(.body).foregroundStyle(.ink)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 8)
            if let done {
                StatusTag(text: done ? "Done" : "Not yet", tone: done ? .ok : .neutral, seed: title)
            }
        }
        .rowPadding()
        .accessibilityElement(children: .combine)
        .accessibilityValue(done.map { $0 ? "Done" : "Not done" } ?? "")
    }
}
