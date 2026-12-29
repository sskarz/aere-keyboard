import SwiftUI

// Every Scribble component and animation on one screen, plus a self-contained onboarding preview that uses
// only the kit (the real onboarding is OnboardingView, built from StyledComponents.swift).
//
// DEBUG launch arguments (see `scribbleGalleryLaunchOverride()`):
//   --scribble-gallery [overview|controls|marks|art]   open the gallery on a page
//   --scribble-onboarding [0-4]                        open the onboarding preview at a step
//   --scribble-autoplay                                flip controls / advance onboarding by itself (recordings)

struct ScribbleGallery: View {
    enum Page: String, CaseIterable, Identifiable {
        case overview, controls, marks, art
        var id: String { rawValue }
        var title: String {
            switch self {
            case .overview: "Overview"
            case .controls: "Controls"
            case .marks: "Marks"
            case .art: "Art"
            }
        }
    }

    @State private var page: Page
    private let autoplay: Bool

    init(page: Page = .overview, autoplay: Bool = false) {
        _page = State(initialValue: page)
        self.autoplay = autoplay
    }

    @State private var showsOnboarding = false
    @State private var toggleA = true
    @State private var toggleB = false
    @State private var choice = 1
    @State private var checks = [true, false, true]
    @State private var progress = 1
    @State private var replay = 0
    @State private var circled = true

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 28) {
                header
                switch page {
                case .overview: overview
                case .controls: controls
                case .marks: marks
                case .art: art
                }
            }
            .padding(.horizontal, 16)
            .padding(.top, 8)
            .padding(.bottom, 40)
            .frame(maxWidth: 600)
            .frame(maxWidth: .infinity)
        }
        .background(ScribblePaperBackground())
        .fontDesign(ScribbleKit.fontDesign)
        .tint(ScribbleKit.accent)
        .fullScreenCover(isPresented: $showsOnboarding) { ScribbleOnboardingPreview() }
        .task(id: autoplay) {
            guard autoplay else { return }
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(1.6))
                toggleB.toggle()
                choice = (choice + 1) % 3
                checks[1].toggle()
                progress = (progress + 1) % 5
                circled.toggle()
            }
        }
    }

    // MARK: Header + page picker

    private var header: some View {
        VStack(alignment: .leading, spacing: 14) {
            ScribblePageTitle("Scribble")
            Text("A hand-drawn, animated style. Ink that draws itself on, a red cursor, paper.")
                .font(ScribbleKit.bodyFont(.subheadline))
                .foregroundStyle(ScribbleKit.inkSecondary)
            HStack(spacing: 18) {
                ForEach(Page.allCases) { item in
                    Button(item.title) { withAnimation(.easeInOut(duration: 0.3)) { page = item } }
                        .buttonStyle(ScribbleTextButtonStyle(secondary: page != item))
                        .scribbleCircled(page == item, seed: item.title.count, inset: CGSize(width: 8, height: -2))
                }
            }
            .padding(.leading, 6)
        }
    }

    // MARK: Overview

    @ViewBuilder private var overview: some View {
        ScribbleCard(seed: 4) {
            VStack(spacing: 10) {
                ScribbleUntangleView(mode: .hero)
                    .frame(height: 170)
                Text("Untangle — the signature animation")
                    .scribbleHandFont(15, relativeTo: .footnote)
                    .foregroundStyle(ScribbleKit.inkSecondary)
            }
            .padding(16)
        }

        ScribbleCardSection(title: "Ink & Paper") {
            HStack(spacing: 14) {
                swatch(ScribbleKit.ink, "Ink")
                swatch(ScribbleKit.inkSecondary, "Ink 2")
                swatch(ScribbleKit.inkFaint, "Faint")
                swatch(ScribbleKit.accent, "Cursor")
                swatch(ScribbleKit.paper, "Paper")
            }
            .scribbleRow()
            VStack(alignment: .leading, spacing: 6) {
                Text("Page Title").scribbleTitleFont()
                Text("Section header").scribbleHeadingFont()
                Text("Body text is SF Rounded, friendly like a felt-tip.").font(ScribbleKit.bodyFont())
                Text("Secondary text for details and footers.").font(ScribbleKit.bodyFont(.subheadline))
                    .foregroundStyle(ScribbleKit.inkSecondary)
                Text("a handwritten note, used sparingly").scribbleHandFont(17)
                    .foregroundStyle(ScribbleKit.accent)
            }
            .foregroundStyle(ScribbleKit.ink)
            .scribbleRow()
        }

        ScribbleCardSection(title: "Working") {
            HStack(spacing: 14) {
                ScribbleUntangleView(mode: .working, showsShadow: false)
                    .frame(width: 54, height: 40)
                VStack(alignment: .leading, spacing: 2) {
                    Text("Cleaning up your dictation…").font(ScribbleKit.bodyFont(.body, weight: .semibold))
                    Text("The loading indicator: the coil keeps turning and pulling straight.")
                        .font(ScribbleKit.bodyFont(.footnote)).foregroundStyle(ScribbleKit.inkSecondary)
                }
                .foregroundStyle(ScribbleKit.ink)
            }
            .scribbleRow()
        }

        Button("Preview Onboarding") { showsOnboarding = true }
            .buttonStyle(ScribblePrimaryButtonStyle(seed: "Preview Onboarding"))
    }

    private func swatch(_ color: Color, _ name: String) -> some View {
        VStack(spacing: 6) {
            ScribbleBlob(seed: name.count)
                .fill(color)
                .overlay(ScribbleBlob(seed: name.count).stroke(ScribbleKit.ink, lineWidth: 1.2))
                .frame(width: 34, height: 34)
            Text(name).font(ScribbleKit.bodyFont(.caption2, weight: .medium)).foregroundStyle(ScribbleKit.inkSecondary)
        }
        .frame(maxWidth: .infinity)
    }

    // MARK: Controls

    @ViewBuilder private var controls: some View {
        VStack(alignment: .leading, spacing: 18) {
            ScribbleSectionHeader("Buttons").padding(.leading, 4)
            Button("Continue") {}
                .buttonStyle(ScribblePrimaryButtonStyle(seed: "Continue"))
            ScribbleButtonFace(label: Text("Continue (pressed)"), seed: "Continue (pressed)", isPressed: true, primary: true, fullWidth: true)
            HStack(spacing: 16) {
                Button("Open Settings") {}
                    .buttonStyle(ScribbleSecondaryButtonStyle(seed: "Open Settings"))
                ScribbleButtonFace(label: Text("Pressed"), seed: "Pressed", isPressed: true, primary: false, fullWidth: false)
            }
            HStack(spacing: 24) {
                Button("Not Now") {}.buttonStyle(ScribbleTextButtonStyle(secondary: true))
                Button("Learn More") {}.buttonStyle(ScribbleTextButtonStyle())
                Button("Off") {}.buttonStyle(ScribbleSecondaryButtonStyle(seed: "Off")).disabled(true)
            }
        }

        ScribbleCardSection(title: "Settings", footer: "Rows, toggles, a row button with a chevron, and a status tag.") {
            Toggle(isOn: $toggleA) { rowLabel("mic.fill", "Dictation", "Tap the mic in the suggestion bar.") }
                .toggleStyle(ScribbleToggleStyle(seed: "Dictation"))
                .scribbleRow()
            Toggle(isOn: $toggleB) { rowLabel("wand.and.stars", "Clean up filler words", nil) }
                .toggleStyle(ScribbleToggleStyle(seed: "Clean up filler words"))
                .scribbleRow()
            Toggle(isOn: .constant(false)) { rowLabel("lock.fill", "Disabled toggle", nil) }
                .toggleStyle(ScribbleToggleStyle(seed: "Disabled toggle"))
                .disabled(true)
                .scribbleRow()
            Button {} label: {
                HStack(spacing: 12) {
                    rowLabel("text.book.closed", "Learned words", nil)
                    Spacer(minLength: 8)
                    ScribbleTag("Active", tone: .ok)
                    ScribbleChevron()
                }
                .scribbleRow()
            }
            .buttonStyle(ScribbleRowButtonStyle())
        }

        ScribbleCardSection(title: "Cleanup Style") {
            ForEach(Array(["Light", "Tidy", "Polished"].enumerated()), id: \.offset) { index, name in
                Button { choice = index } label: {
                    HStack {
                        Text(name)
                            .font(ScribbleKit.bodyFont(.body, weight: choice == index ? .semibold : .regular))
                            .foregroundStyle(ScribbleKit.ink)
                            .scribbleCircled(choice == index, seed: index + 3)
                        Spacer()
                        Text(["Fillers only", "Fillers and repeats", "Full rewrite"][index])
                            .font(ScribbleKit.bodyFont(.subheadline)).foregroundStyle(ScribbleKit.inkSecondary)
                    }
                    .scribbleRow()
                }
                .buttonStyle(ScribbleRowButtonStyle())
                .accessibilityAddTraits(choice == index ? .isSelected : [])
            }
        }

        ScribbleCardSection(title: "In Settings") {
            ForEach(0..<3, id: \.self) { i in
                Button { checks[i].toggle() } label: {
                    HStack(spacing: 12) {
                        ScribbleCheckbox(isOn: checks[i], seed: 41 + i)
                        Text(["Tap Keyboards", "Turn on the keyboard", "Allow Full Access"][i])
                            .font(ScribbleKit.bodyFont()).foregroundStyle(ScribbleKit.ink)
                        Spacer()
                        ScribbleTag(checks[i] ? "Done" : "Not yet", tone: checks[i] ? .ok : .neutral, seed: "check \(i)")
                    }
                    .scribbleRow()
                }
                .buttonStyle(ScribbleRowButtonStyle())
            }
        }
    }

    private func rowLabel(_ symbol: String, _ title: String, _ detail: String?) -> some View {
        HStack(spacing: 12) {
            ScribbleIconTile(systemName: symbol, accent: symbol == "mic.fill")
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(ScribbleKit.bodyFont(.body, weight: .semibold)).foregroundStyle(ScribbleKit.ink)
                if let detail {
                    Text(detail).font(ScribbleKit.bodyFont(.subheadline)).foregroundStyle(ScribbleKit.inkSecondary)
                }
            }
        }
    }

    // MARK: Marks

    @ViewBuilder private var marks: some View {
        ScribbleCardSection(title: "Marks") {
            HStack(spacing: 22) {
                Text("underline").font(ScribbleKit.bodyFont(.body, weight: .semibold)).scribbleUnderline(seed: 2)
                Text("highlight").font(ScribbleKit.bodyFont(.body, weight: .semibold)).scribbleHighlight(seed: 3)
                Text("circled").font(ScribbleKit.bodyFont(.body, weight: .semibold)).scribbleCircled(circled, seed: 9)
            }
            .foregroundStyle(ScribbleKit.ink)
            .scribbleRow()
            HStack(spacing: 26) {
                ScribbleCheckShape(seed: 2).stroke(ScribbleKit.ink, style: .init(lineWidth: 2.6, lineCap: .round, lineJoin: .round))
                    .frame(width: 22, height: 22)
                ScribbleCrossShape(seed: 3).stroke(ScribbleKit.accent, style: .init(lineWidth: 2.4, lineCap: .round))
                    .frame(width: 18, height: 18)
                ScribbleArrowShape(bend: -8, seed: 4).stroke(ScribbleKit.ink, style: .init(lineWidth: 2, lineCap: .round, lineJoin: .round))
                    .frame(width: 64, height: 22)
                ScribbleCursiveShape(seed: 5).stroke(ScribbleKit.ink, style: .init(lineWidth: 1.6, lineCap: .round, lineJoin: .round))
                    .frame(width: 70, height: 12)
            }
            .scribbleRow()
            VStack(spacing: 14) {
                ScribbleDivider(seed: 3)
                ScribbleRowDivider(seed: 4)
            }
            .scribbleRow()
            HStack(spacing: 10) {
                ScribbleTag("Done", tone: .ok)
                ScribbleTag("Not yet")
                ScribbleTag("Denied", tone: .warning)
                Spacer()
                ScribbleIconTile(systemName: "mic.fill", accent: true)
                ScribbleIconTile(systemName: "waveform")
            }
            .scribbleRow()
        }

        ScribbleCardSection(title: "Progress", footer: "Done is straight ink, the cursor is this step, loops are still to untangle.") {
            VStack(spacing: 16) {
                ScribbleProgressLine(count: 5, current: progress)
                HStack {
                    Button("Back") { progress = max(0, progress - 1) }.buttonStyle(ScribbleTextButtonStyle(secondary: true))
                    Spacer()
                    Text("\(progress + 1)/5").font(.system(.caption, design: .monospaced, weight: .bold))
                        .foregroundStyle(ScribbleKit.ink)
                    Spacer()
                    Button("Next") { progress = min(4, progress + 1) }.buttonStyle(ScribbleTextButtonStyle())
                }
            }
            .scribbleRow()
        }

        ScribbleCardSection(title: "Boil") {
            HStack(spacing: 16) {
                ScribbleBoil(fps: 6) { offset in
                    ScribbleLoop(seed: 20 + offset)
                        .stroke(ScribbleKit.accent, style: .init(lineWidth: 2.4, lineCap: .round))
                        .frame(width: 76, height: 40)
                        .overlay(Text("live").scribbleHandFont(17).foregroundStyle(ScribbleKit.ink))
                }
                Text("Re-seeds the wobble six times a second. Hero moments only.")
                    .font(ScribbleKit.bodyFont(.footnote)).foregroundStyle(ScribbleKit.inkSecondary)
            }
            .scribbleRow()
        }

        ScribbleCard(seed: 12, padding: 16) {
            VStack(alignment: .leading, spacing: 8) {
                Text("A plain card").scribbleHeadingFont(.headline).foregroundStyle(ScribbleKit.ink)
                Text("Card fill, one confident ink loop for the border, hard checkerboard shadow.")
                    .font(ScribbleKit.bodyFont(.subheadline)).foregroundStyle(ScribbleKit.inkSecondary)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    // MARK: Art

    @ViewBuilder private var art: some View {
        HStack {
            Text("Onboarding art").scribbleHeadingFont().foregroundStyle(ScribbleKit.ink)
            Spacer()
            Button("Replay") { replay += 1 }.buttonStyle(ScribbleTextButtonStyle())
        }
        ForEach(ScribbleOnboardingArt.Step.allCases) { step in
            ScribbleCard(seed: 30 + step.rawValue, padding: 12) {
                VStack(spacing: 6) {
                    ScribbleOnboardingArt(step: step, height: 176)
                        .id("\(step.rawValue)-\(replay)")
                    Text("\(step.rawValue + 1). \(ScribbleOnboardingPreview.title(for: step))")
                        .scribbleHandFont(15, relativeTo: .footnote)
                        .foregroundStyle(ScribbleKit.inkSecondary)
                }
            }
        }
    }
}

// MARK: - Onboarding preview (kit only)

/// The five onboarding steps built only from the Scribble kit, with the redraw transition and the progress
/// thread. Copy mirrors OnboardingView; it is a reference for phase 2, not shipped UI.
struct ScribbleOnboardingPreview: View {
    typealias Step = ScribbleOnboardingArt.Step
    @State private var step: Step
    private let autoplay: Bool

    init(step: Step = .welcome, autoplay: Bool = false) {
        _step = State(initialValue: step)
        self.autoplay = autoplay
    }
    @Environment(\.dismiss) private var dismiss
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var tryText = ""

    static func title(for step: Step) -> String {
        switch step {
        case .welcome: "Welcome to \(AppBrand.appName)"
        case .addKeyboard: "Add the Keyboard"
        case .fullAccess: "Why Full Access"
        case .dictation: "Allow Dictation"
        case .tryIt: "Try It"
        }
    }

    private func subtitle(for step: Step) -> String {
        switch step {
        case .welcome: "Say it messy. Get it tidy."
        case .addKeyboard: "Turn on \(AppBrand.keyboardName) in Settings."
        case .fullAccess: "iOS shows a warning when you allow Full Access. Here's what it's used for."
        case .dictation: "Your voice never leaves your iPhone, and by default your text doesn't either."
        case .tryIt: "Tap 🌐 and choose \(AppBrand.keyboardName)."
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            topBar
            ZStack {
                page(step)
                    .id(step)
                    .transition(reduceMotion ? AnyTransition.opacity : AnyTransition(ScribbleRedrawTransition()))
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .safeAreaInset(edge: .bottom) { bottomBar }
        .background(ScribblePaperBackground())
        .fontDesign(ScribbleKit.fontDesign)
        .tint(ScribbleKit.accent)
        .task(id: autoplay) {
            guard autoplay else { return }
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(4.6))
                go(to: Step(rawValue: (step.rawValue + 1) % Step.allCases.count) ?? .welcome)
            }
        }
    }

    private var topBar: some View {
        HStack(spacing: 12) {
            Button {
                go(to: Step(rawValue: step.rawValue - 1) ?? .welcome)
            } label: {
                ScribbleChevronShape(seed: 2)
                    .stroke(ScribbleKit.ink, style: StrokeStyle(lineWidth: 2.4, lineCap: .round, lineJoin: .round))
                    .frame(width: 7, height: 14)
                    .rotationEffect(.degrees(180))
                    .frame(width: 44, height: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .opacity(step == .welcome ? 0 : 1)
            .disabled(step == .welcome)
            .accessibilityLabel("Back")

            ScribbleProgressLine(count: Step.allCases.count, current: step.rawValue)

            Text("\(step.rawValue + 1)/\(Step.allCases.count)")
                .font(.system(.caption, design: .monospaced, weight: .bold))
                .foregroundStyle(ScribbleKit.ink)
                .frame(minWidth: 44)
                .accessibilityHidden(true)
        }
        .padding(.horizontal, 12)
        .frame(maxWidth: 600)
    }

    private var bottomBar: some View {
        VStack(spacing: 2) {
            Button { primary() } label: {
                Text(step == .addKeyboard ? "Open Settings" : (step == .dictation ? "Allow" : (step == .tryIt ? "Done" : "Continue")))
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(ScribblePrimaryButtonStyle(seed: "gallery.onboarding"))
            Button("Not Now") { dismiss() }
                .buttonStyle(ScribbleTextButtonStyle(secondary: true))
        }
        .padding(.horizontal, 20)
        .padding(.top, 10)
        .frame(maxWidth: 560)
        .frame(maxWidth: .infinity)
        .background {
            ScribbleKit.paper
                .overlay(alignment: .top) { ScribbleRowDivider(seed: 9).padding(.horizontal, 12).offset(y: -1) }
                .ignoresSafeArea()
        }
    }

    private func primary() {
        if step == .tryIt { dismiss() } else { go(to: Step(rawValue: step.rawValue + 1) ?? .tryIt) }
    }

    private func go(to target: Step) {
        if reduceMotion { step = target } else { withAnimation(.easeInOut(duration: 0.6)) { step = target } }
    }

    private func page(_ step: Step) -> some View {
        ScrollView {
            VStack(spacing: 26) {
                VStack(spacing: 14) {
                    ScribbleOnboardingArt(step: step, height: 186)
                    ScribblePageTitle(Self.title(for: step), alignment: .center)
                    Text(subtitle(for: step))
                        .font(ScribbleKit.bodyFont())
                        .foregroundStyle(ScribbleKit.inkSecondary)
                        .multilineTextAlignment(.center)
                        .fixedSize(horizontal: false, vertical: true)
                }
                content(step)
            }
            .padding(.horizontal, 16)
            .padding(.top, 8)
            .padding(.bottom, 24)
            .frame(maxWidth: 560)
            .frame(maxWidth: .infinity)
        }
        .scrollDismissesKeyboard(.interactively)
    }

    @ViewBuilder private func content(_ step: Step) -> some View {
        switch step {
        case .welcome:
            ScribbleCardSection(title: "What's Inside") {
                feature("hand.draw", "Feels like the iPhone keyboard", "Tuned for iPhone Duo, folded and unfolded.")
                feature("mic.fill", "Dictate without switching apps", "Tap the mic in the suggestion bar. It all happens on your iPhone.")
                feature("scribble", "Swipe, emoji and smarter autocorrect", "Slide to type, search emoji, and fix earlier words.")
            }
        case .addKeyboard:
            ScribbleCardSection(title: "In Settings", footer: "Or go to General › Keyboard › Keyboards › Add New Keyboard.") {
                checklist(1, "Tap Open Settings below", nil)
                checklist(2, "Tap Keyboards", nil)
                checklist(3, "Turn on \(AppBrand.keyboardName)", true)
                checklist(4, "Turn on Allow Full Access", false)
            }
        case .fullAccess:
            ScribbleCardSection(title: "Full Access Lets") {
                feature("mic.fill", "Dictation", "The keyboard needs Full Access to use the microphone.")
                feature("slider.horizontal.3", "Your settings", "Settings you choose here reach the keyboard.")
            }
            ScribbleCardSection(title: "Never") {
                feature("wifi.slash", "By default, nothing leaves your iPhone", "Unless you turn on cleanup with your own key.")
            }
        case .dictation:
            ScribbleCardSection(title: "Permissions", footer: "Dictation needs both.") {
                HStack { feature("mic", "Microphone", nil); Spacer(); ScribbleTag("Allowed", tone: .ok) }
                HStack { feature("waveform", "Speech Recognition", nil); Spacer()
                    Button("Allow") {}.buttonStyle(ScribbleTextButtonStyle()) }
            }
        case .tryIt:
            ScribbleCardSection(title: "Try It") {
                TextField("Type something…", text: $tryText, axis: .vertical)
                    .font(ScribbleKit.bodyFont())
                    .foregroundStyle(ScribbleKit.ink)
                    .lineLimit(3...6)
                    .padding(.horizontal, 16)
                    .padding(.vertical, 14)
                    .frame(maxWidth: .infinity, minHeight: 88, alignment: .topLeading)
            }
        }
    }

    private func feature(_ symbol: String, _ title: String, _ detail: String?) -> some View {
        HStack(alignment: .top, spacing: 12) {
            ScribbleIconTile(systemName: symbol, accent: symbol == "mic.fill")
            VStack(alignment: .leading, spacing: 3) {
                Text(title).font(ScribbleKit.bodyFont(.body, weight: .semibold)).foregroundStyle(ScribbleKit.ink)
                if let detail {
                    Text(detail).font(ScribbleKit.bodyFont(.subheadline)).foregroundStyle(ScribbleKit.inkSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
        .scribbleRow()
        .accessibilityElement(children: .combine)
    }

    private func checklist(_ number: Int, _ title: String, _ done: Bool?) -> some View {
        HStack(spacing: 12) {
            Text("\(number)")
                .scribbleTitleFont(.headline, weight: .semibold)
                .foregroundStyle(ScribbleKit.ink)
                .frame(width: 28, height: 28)
                .background { ScribbleLoop(seed: number, extraTurn: 0.1).stroke(ScribbleKit.ink, lineWidth: 1.4) }
            Text(title).font(ScribbleKit.bodyFont()).foregroundStyle(ScribbleKit.ink)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 8)
            if let done { ScribbleTag(done ? "Done" : "Not yet", tone: done ? .ok : .neutral, seed: "step \(number)") }
        }
        .scribbleRow()
        .accessibilityElement(children: .combine)
    }
}

// MARK: - DEBUG launch override

extension View {
    /// DEBUG only: `--scribble-gallery [page]` / `--scribble-onboarding [step]` replace the app's UI with the
    /// Scribble gallery or onboarding preview. A no-op otherwise (and always in Release).
    @ViewBuilder
    func scribbleGalleryLaunchOverride() -> some View {
        #if DEBUG
        if let root = ScribbleGalleryLaunch.current {
            root.view
        } else {
            self
        }
        #else
        self
        #endif
    }
}

#if DEBUG
private struct ScribbleGalleryLaunch {
    enum Root {
        case gallery(ScribbleGallery.Page, autoplay: Bool)
        case onboarding(Int, autoplay: Bool)

        @ViewBuilder var view: some View {
            switch self {
            case let .gallery(page, autoplay): ScribbleGallery(page: page, autoplay: autoplay)
            case let .onboarding(step, autoplay):
                ScribbleOnboardingPreview(step: ScribbleOnboardingArt.Step(rawValue: step) ?? .welcome, autoplay: autoplay)
            }
        }
    }

    static let current: Root? = {
        let args = ProcessInfo.processInfo.arguments
        let autoplay = args.contains("--scribble-autoplay")
        func value(after flag: String) -> String? {
            guard let i = args.firstIndex(of: flag), args.indices.contains(i + 1), !args[i + 1].hasPrefix("--") else { return nil }
            return args[i + 1]
        }
        if args.contains("--scribble-onboarding") {
            return .onboarding(Int(value(after: "--scribble-onboarding") ?? "0") ?? 0, autoplay: autoplay)
        }
        if args.contains("--scribble-gallery") {
            return .gallery(ScribbleGallery.Page(rawValue: value(after: "--scribble-gallery") ?? "") ?? .overview, autoplay: autoplay)
        }
        return nil
    }()
}
#endif

// MARK: - Previews

#Preview("Gallery") { ScribbleGallery() }
#Preview("Gallery – dark") { ScribbleGallery(page: .controls).preferredColorScheme(.dark) }
#Preview("Onboarding") { ScribbleOnboardingPreview() }
#Preview("Art") { ScribbleGallery(page: .art) }
#Preview("Untangle hero") {
    ScribbleUntangleView(mode: .hero).frame(height: 220).padding().background(ScribblePaperBackground())
}
#Preview("Working") {
    ScribbleUntangleView(mode: .working, showsShadow: false).frame(width: 60, height: 44).padding()
        .background(ScribblePaperBackground())
}

