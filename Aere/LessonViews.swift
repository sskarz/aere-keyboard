import SwiftUI
import UIKit

// MARK: - "Try it" lessons: the practice screen, the Learn page and What's New
//
// The practice screen is the last step of first-run onboarding and the cover the Learn page and What's New open.
// A card says what to try, the person does it for real in the field below with the Aere keyboard up, and the
// session (Lessons.swift) notices it worked: a red tick draws on, then the next lesson comes.

/// One run of the practice screen from Learn or What's New.
struct LessonRun: Identifiable {
    let id = UUID()
    var lessonIDs: [String]
    var start = 0
    /// What's New: seeing these marks the newest lessons as seen.
    var marksSeen = false
}

extension AppModel {
    /// What this iPhone has set up for the lessons (Debug: `--lesson-scripted-dictation` / `--lesson-no-dictation`).
    var lessonEnvironment: LessonEnvironment {
        let cleanup = settings.dictationCleanupEnabled
        #if DEBUG
        if launch.lessonNoDictation {
            return LessonEnvironment(keyboardHasFullAccess: false, dictationPermissionsGranted: false, cleanupEnabled: cleanup)
        }
        if launch.lessonScriptedDictation {
            return LessonEnvironment(keyboardHasFullAccess: true, dictationPermissionsGranted: true, cleanupEnabled: cleanup)
        }
        #endif
        return LessonEnvironment(keyboardHasFullAccess: monitor.heartbeat?.hasFullAccess == true,
                                 dictationPermissionsGranted: monitor.dictationPermissionsGranted,
                                 cleanupEnabled: cleanup)
    }

    func makeLessonSession(_ lessons: [Lesson], start: Int = 0) -> LessonSession {
        LessonSession(lessons: lessons, start: start, environment: lessonEnvironment,
                      scriptedDictation: launch.lessonScriptedDictation)
    }

    /// Opens the practice cover.
    func openLessons(_ lessons: [Lesson], start: Int = 0, marksSeen: Bool = false) {
        guard !lessons.isEmpty else { return }
        lessonRun = LessonRun(lessonIDs: lessons.map(\.id), start: start, marksSeen: marksSeen)
    }

    /// What's New: the newest lessons were shown (or dismissed).
    func markLessonsSeen() {
        LessonProgress.markSeen()
        lessonsSeenRelease = LessonProgress.seenRelease()
    }

    var newLessons: [Lesson] { LessonCatalog.newLessons(seenRelease: lessonsSeenRelease) }
}

// MARK: - Practice screen

struct LessonPracticeView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State var session: LessonSession
    /// First run left the dictation lessons out (no Full Access or permissions): say why.
    var hidDictation = false
    /// One line above the first lesson (onboarding).
    var intro: String?
    /// Learn / What's New: a Close button and a title on top (onboarding has its own top bar).
    var showsHeader = false
    var finishTitle = "Finish Later"
    var onFinish: () -> Void
    @FocusState private var fieldFocused: Bool

    var body: some View {
        VStack(spacing: 0) {
            if showsHeader { header }
            ScrollViewReader { proxy in
                ScrollView {
                    VStack(alignment: .leading, spacing: 14) {
                        if let intro, session.index == 0 {
                            Text(intro)
                                .font(.subheadline)
                                .foregroundStyle(ScribbleKit.inkSecondary)
                                .padding(.horizontal, 6)
                                .accessibilityIdentifier("lesson.intro")
                        }
                        if hidDictation { dictationNotice }
                        if let lesson = session.current {
                            LessonCard(session: session, lesson: lesson)
                                .id(session.lessonSerial)
                                .transition(reduceMotion ? .opacity : AnyTransition(ScribbleRedrawTransition()))
                            field
                                .id("field")
                            if !model.monitor.isActiveInThisApp && fieldFocused {
                                Text("Not seeing \(AppBrand.keyboardName)? Tap 🌐 below the keys and choose it.")
                                    .font(.footnote)
                                    .foregroundStyle(ScribbleKit.inkSecondary)
                                    .padding(.horizontal, 6)
                                    .accessibilityIdentifier("lesson.switchKeyboard")
                            }
                        }
                    }
                    .padding(.horizontal, 16)
                    .padding(.top, 8)
                    .padding(.bottom, 16)
                    .frame(maxWidth: 560)
                    .frame(maxWidth: .infinity)
                    .animation(reduceMotion ? nil : .easeInOut(duration: 0.5), value: session.lessonSerial)
                }
                .scrollDismissesKeyboard(.never)
                .onChange(of: session.lessonSerial) { _, _ in
                    withAnimation { proxy.scrollTo("field", anchor: .bottom) }
                }
            }
        }
        .safeAreaInset(edge: .bottom) { controls }
        .background { if showsHeader { ScribblePaperBackground() } }
        .sensoryFeedback(.success, trigger: session.succeededIDs.count)
        .onAppear {
            session.onFinish = onFinish
            session.environment = model.lessonEnvironment
            session.start()
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { fieldFocused = true }
        }
        .onDisappear { session.stop() }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active {
                model.monitor.refresh()
                session.start()
            } else if phase == .background {
                session.stop()
            }
        }
        .onChange(of: model.lessonEnvironment) { _, environment in session.environment = environment }
    }

    private var header: some View {
        HStack(spacing: 12) {
            Button {
                session.finish()
            } label: {
                Image(systemName: "xmark").font(.body.weight(.bold)).frame(width: 44, height: 44)
            }
            .textButtonStyle()
            .accessibilityLabel("Close")
            .accessibilityIdentifier("lesson.close")
            Spacer()
            Text("Learn \(AppBrand.appName)")
                .scribbleHeadingFont(.headline)
                .foregroundStyle(ScribbleKit.ink)
            Spacer()
            Color.clear.frame(width: 44, height: 44)
        }
        .padding(.horizontal, 12)
        .frame(maxWidth: 600)
        .frame(maxWidth: .infinity)
    }

    private var dictationNotice: some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: "mic.slash").foregroundStyle(ScribbleKit.warningText)
            VStack(alignment: .leading, spacing: 6) {
                Text("Dictation and a few other lessons are waiting for Full Access and the microphone. Try them later from Learn \(AppBrand.appName).")
                    .font(.footnote)
                    .foregroundStyle(ScribbleKit.inkSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(.horizontal, 6)
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("lesson.notice.dictation")
    }

    private var field: some View {
        // Default text traits, like the Try It field (the live keyboard tests depend on them).
        TextField("Your words land here…", text: $session.text, axis: .vertical)
            .font(.body)
            .foregroundStyle(.ink)
            .lineLimit(2...5)
            .focused($fieldFocused)
            .padding(.horizontal, 14)
            .padding(.vertical, 12)
            .frame(maxWidth: .infinity, minHeight: 64, alignment: .topLeading)
            .scribbleCard(seed: ScribbleKit.seed(for: "lesson.field"))
            .accessibilityIdentifier("lesson.field")
    }

    private var controls: some View {
        HStack(spacing: 12) {
            Button(finishTitle) { session.finish() }
                .textButtonStyle(secondary: true)
                .accessibilityIdentifier("lesson.finishLater")
            Spacer(minLength: 8)
            LessonDots(session: session)
            Spacer(minLength: 8)
            Button {
                session.primaryAction()
            } label: {
                Text(session.primaryTitle).frame(minWidth: 64)
            }
            .primaryCTAStyle(seed: "lesson.primary", fullWidth: false)
            .fixedSize()
            .accessibilityIdentifier("lesson.primary")
        }
        .padding(.horizontal, 16)
        .padding(.top, 8)
        .padding(.bottom, 4)
        .frame(maxWidth: 560)
        .frame(maxWidth: .infinity)
        .background {
            ScribbleKit.paper
                .overlay(alignment: .top) { ScribbleRowDivider(seed: 13).padding(.horizontal, 12).offset(y: -1) }
                .ignoresSafeArea()
        }
    }
}

// MARK: - The card

/// What to try: title, the line to say or the thing to do, a hint; "Show Me" swaps in the looping illustration and
/// steps. When the lesson needs something that isn't set up, it says what and offers the fix.
struct LessonCard: View {
    @Environment(AppModel.self) private var model
    var session: LessonSession
    let lesson: Lesson

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 10) {
                IconTile(systemName: lesson.symbol)
                Text(lesson.title)
                    .scribbleHeadingFont(.title3)
                    .foregroundStyle(ScribbleKit.ink)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityAddTraits(.isHeader)
                Spacer(minLength: 8)
                if session.unmetRequirement == nil {
                    Button(session.isShowingDemo ? "Got It" : "Show Me") {
                        withAnimation(.easeInOut(duration: 0.25)) { session.isShowingDemo.toggle() }
                    }
                    .textButtonStyle(secondary: true)
                    .accessibilityIdentifier("lesson.showMe")
                }
            }
            if let unmet = session.unmetRequirement {
                unmetContent(unmet)
            } else if session.isShowingDemo {
                LessonDemoView(demo: lesson.demo)
                    .frame(height: 104)
                    .accessibilityIdentifier("lesson.demo")
                VStack(alignment: .leading, spacing: 6) {
                    ForEach(Array(lesson.steps.enumerated()), id: \.offset) { i, step in
                        HStack(alignment: .firstTextBaseline, spacing: 8) {
                            Text("\(i + 1).").font(ScribbleKit.bodyFont(.subheadline, weight: .bold))
                            Text(step).font(.subheadline).fixedSize(horizontal: false, vertical: true)
                        }
                        .foregroundStyle(ScribbleKit.ink)
                    }
                }
                .accessibilityElement(children: .combine)
            } else {
                promptContent
            }
            setupContent
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .overlay {
            if session.phase != .trying {
                LessonCelebration(cheer: lesson.cheer, seed: ScribbleKit.seed(for: lesson.id))
                    .accessibilityIdentifier("lesson.success")
            }
        }
        .scribbleCard(seed: ScribbleKit.seed(for: lesson.id))
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("lesson.card.\(lesson.id)")
    }

    private var promptContent: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .firstTextBaseline, spacing: 10) {
                ScribbleTag(lesson.prompt.label, tone: .neutral)
                Text(lesson.prompt.isSay ? "“\(lesson.prompt.text)”" : lesson.prompt.text)
                    .scribbleHandFont(lesson.prompt.isSay ? 21 : 18, relativeTo: .title3)
                    .foregroundStyle(ScribbleKit.ink)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .accessibilityElement(children: .combine)
            .accessibilityIdentifier("lesson.prompt")
            Text(lesson.hint)
                .font(.subheadline)
                .foregroundStyle(ScribbleKit.inkSecondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    @ViewBuilder
    private func unmetContent(_ requirement: LessonRequirement) -> some View {
        let environment = session.environment
        VStack(alignment: .leading, spacing: 10) {
            switch requirement {
            case .dictation:
                Text(environment.keyboardHasFullAccess
                     ? "Dictation needs the microphone and speech recognition."
                     : "Dictation needs Full Access. In Settings, tap Keyboards and turn on Allow Full Access.")
                    .font(.subheadline)
                    .foregroundStyle(ScribbleKit.ink)
                    .fixedSize(horizontal: false, vertical: true)
                Button(environment.keyboardHasFullAccess && !permissionsDenied ? "Allow" : "Open Settings") {
                    if environment.keyboardHasFullAccess && !permissionsDenied {
                        Task { await model.monitor.requestDictationPermissions() }
                    } else {
                        KeyboardStatusMonitor.openAppSettings()
                    }
                }
                .secondaryButtonStyle(seed: "lesson.allow", compact: true)
            case .fullAccess:
                Text("This one needs Full Access. In Settings, tap Keyboards and turn on Allow Full Access.")
                    .font(.subheadline)
                    .foregroundStyle(ScribbleKit.ink)
                    .fixedSize(horizontal: false, vertical: true)
                Button("Open Settings") { KeyboardStatusMonitor.openAppSettings() }
                    .secondaryButtonStyle(seed: "Open Settings", compact: true)
            case .cleanup:
                Text("This one uses Dictation Cleanup, which is off.")
                    .font(.subheadline)
                    .foregroundStyle(ScribbleKit.ink)
                Button("Turn On Cleanup") { model.settings.dictationCleanupEnabled = true }
                    .secondaryButtonStyle(seed: "Turn On Cleanup", compact: true)
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("lesson.unmet")
    }

    private var permissionsDenied: Bool {
        model.monitor.microphone == .denied || model.monitor.speechRecognition == .denied
    }

    @ViewBuilder
    private var setupContent: some View {
        switch lesson.setup {
        case .none:
            EmptyView()
        case .cleanupStylePicker:
            LessonStylePicker()
        case .copyToClipboard(let text):
            Button {
                UIPasteboard.general.string = text
            } label: {
                Label("Copy “\(text)”", systemImage: "doc.on.doc")
            }
            .secondaryButtonStyle(seed: "lesson.copy", compact: true)
            .accessibilityIdentifier("lesson.copy")
        case .keyColorPicker:
            LessonKeyColorPicker(session: session)
        }
    }
}

private extension LessonPrompt {
    var isSay: Bool { if case .say = self { return true } else { return false } }
}

/// Remove Fillers / Casual / Professional: changes the real cleanup style (Dictation Cleanup shows all of them).
private struct LessonStylePicker: View {
    @Environment(AppModel.self) private var model
    private let styles: [DictationCleanupStyle] = [.removeFillers, .casual, .professional]

    var body: some View {
        HStack(spacing: 8) {
            ForEach(styles) { style in
                let selected = model.settings.dictationCleanupStyle == style
                Button {
                    model.settings.dictationCleanupStyle = style
                } label: {
                    Text(style.title)
                        .font(ScribbleKit.bodyFont(.subheadline, weight: .semibold))
                        .foregroundStyle(selected ? ScribbleKit.paper : ScribbleKit.ink)
                        .lineLimit(1)
                        .minimumScaleFactor(0.8)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 7)
                        .background {
                            ScribbleRoughRect(seed: ScribbleKit.seed(for: style.rawValue), cornerRadius: 10, wobble: 0.6, outline: false)
                                .fill(selected ? ScribbleKit.ink : ScribbleKit.card)
                            ScribbleRoughRect(seed: ScribbleKit.seed(for: style.rawValue), cornerRadius: 10, wobble: 0.6, outline: true)
                                .stroke(ScribbleKit.ink, style: StrokeStyle(lineWidth: 1.4, lineCap: .round))
                        }
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(selected ? .isSelected : [])
                .accessibilityIdentifier("lesson.style.\(style.rawValue)")
            }
        }
    }
}

/// Appearance › Keyboard Look's swatches on the card: changes the real setting, and tells the lesson a look was picked.
private struct LessonKeyColorPicker: View {
    var session: LessonSession
    @State private var theme = AppGroupConfig.keyColorTheme

    var body: some View {
        KeyColorSwatches(selection: $theme)
            .onChange(of: theme) { _, new in
                AppGroupConfig.keyColorTheme = new
                session.receive(.keyColorsPicked)
            }
    }
}

// MARK: - Progress dots

/// One mark per lesson: an ink blob for one that worked, a ring for one skipped, the red loop for this one, faint
/// rings for those to come.
struct LessonDots: View {
    var session: LessonSession
    /// More lessons than this show as "5 of 21" (dots would push the buttons off a phone's width).
    static let maxDots = 9

    var body: some View {
        let count = session.lessons.count
        Group {
            if count <= Self.maxDots {
                HStack(spacing: 5) {
                    ForEach(Array(session.lessons.enumerated()), id: \.element.id) { i, lesson in
                        dot(index: i, done: session.succeededIDs.contains(lesson.id))
                    }
                }
            } else {
                // Too many for dots on a phone: "5 of 21" with the current dot.
                HStack(spacing: 6) {
                    dot(index: session.index, done: session.current.map { session.succeededIDs.contains($0.id) } ?? false)
                    Text("\(session.index + 1) of \(count)")
                        .font(ScribbleKit.bodyFont(.footnote, weight: .semibold))
                        .foregroundStyle(ScribbleKit.inkSecondary)
                        .monospacedDigit()
                }
            }
        }
        .fixedSize()
        .accessibilityElement()
        .accessibilityLabel("Lesson \(session.index + 1) of \(count)")
        .accessibilityIdentifier("lesson.dots")
    }

    @ViewBuilder
    private func dot(index i: Int, done: Bool) -> some View {
        let size: CGFloat = i == session.index ? 11 : 8
        ZStack {
            if done {
                ScribbleBlob(seed: i + 3).fill(i == session.index ? ScribbleKit.accent : ScribbleKit.ink)
            } else if i == session.index {
                ScribbleLoop(seed: i + 3, extraTurn: 0.2)
                    .stroke(ScribbleKit.accent, style: StrokeStyle(lineWidth: 2, lineCap: .round))
            } else {
                ScribbleLoop(seed: i + 3, extraTurn: 0.1)
                    .stroke(i < session.index ? ScribbleKit.ink : ScribbleKit.inkFaint,
                            style: StrokeStyle(lineWidth: 1.4, lineCap: .round))
            }
        }
        .frame(width: size, height: size)
    }
}

// MARK: - Celebration

/// It worked: the card's ink washes over, a red tick draws itself on with a few sparks around it, then "Nice!" and
/// the lesson's line. About a second; a still frame under Reduce Motion.
struct LessonCelebration: View {
    var cheer: String
    /// The card's, so that the wash has its shape.
    var seed: Int

    var body: some View {
        ScribbleTimeline(fps: 30, duration: 1.1) { clock in
            let t = clock.isStatic ? 1.1 : clock.time
            ZStack {
                ScribbleRoughRect(seed: seed, cornerRadius: ScribbleKit.cornerRadius, outline: false, anchored: true)
                    .fill(ScribbleKit.card.opacity(0.94 * ScribbleEase.segment(t, 0, 0.18)))
                HStack(spacing: 14) {
                    ZStack {
                        sparks(t)
                        ScribbleCheckShape(seed: 7)
                            .trim(from: 0, to: ScribbleEase.easeOut(ScribbleEase.linear(t, 0.08, 0.42)))
                            .stroke(ScribbleKit.accent, style: StrokeStyle(lineWidth: 5, lineCap: .round, lineJoin: .round))
                            .frame(width: 40, height: 32)
                    }
                    .frame(width: 64, height: 64)
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Nice!")
                            .scribbleHandFont(26, relativeTo: .title2)
                            .foregroundStyle(ScribbleKit.ink)
                        Text(cheer)
                            .font(.subheadline)
                            .foregroundStyle(ScribbleKit.inkSecondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .opacity(ScribbleEase.segment(t, 0.35, 0.3))
                    .offset(y: 6 * (1 - ScribbleEase.segment(t, 0.35, 0.3)))
                    Spacer(minLength: 0)
                }
                .padding(.horizontal, 18)
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Nice! \(cheer)")
        .accessibilityAddTraits(.updatesFrequently)
    }

    /// Eight short ink strokes bursting out from behind the tick, then fading.
    private func sparks(_ t: Double) -> some View {
        Canvas { ctx, size in
            let center = CGPoint(x: size.width / 2, y: size.height / 2)
            let grow = ScribbleEase.easeOut(ScribbleEase.linear(t, 0.3, 0.45))
            let fade = 1 - ScribbleEase.segment(t, 0.75, 0.35)
            guard grow > 0.01, fade > 0.01 else { return }
            for i in 0..<8 {
                let angle = Double(i) / 8 * 2 * .pi + 0.3
                let r0 = 20 + 4 * grow
                let r1 = r0 + 9 * grow + CGFloat(ScribbleNoise.hash(i, 5)) * 3
                var path = Path()
                path.move(to: CGPoint(x: center.x + cos(angle) * r0, y: center.y + sin(angle) * r0))
                path.addLine(to: CGPoint(x: center.x + cos(angle) * r1, y: center.y + sin(angle) * r1))
                ctx.stroke(path, with: .color((i.isMultiple(of: 2) ? ScribbleKit.accent : ScribbleKit.ink).opacity(fade)),
                           style: StrokeStyle(lineWidth: 2.2, lineCap: .round))
            }
        }
        .accessibilityHidden(true)
    }
}

// MARK: - "Show me" illustrations

/// A short looping sketch of what to do (still under Reduce Motion), drawn in a 300×104 design space.
struct LessonDemoView: View {
    let demo: LessonDemo
    @Environment(\.colorScheme) private var scheme

    static let designSize = CGSize(width: 300, height: 104)

    private var period: Double {
        switch demo {
        case .speak: return 5.2
        case .trackpad: return 4.6
        case .swipe: return 4.0
        case .chip: return 4.0
        case .deleteSwipe: return 4.6
        case .flick: return 3.6
        }
    }

    var body: some View {
        let demo = demo
        let period = period
        ScribbleTimeline(fps: 30) { clock in
            let t = clock.isStatic ? period * 0.8 : clock.time.truncatingRemainder(dividingBy: period)
            Canvas { ctx, size in
                let s = min(size.width / Self.designSize.width, size.height / Self.designSize.height)
                var c = ctx
                c.translateBy(x: (size.width - Self.designSize.width * s) / 2, y: (size.height - Self.designSize.height * s) / 2)
                c.scaleBy(x: s, y: s)
                LessonDemoDrawing(ctx: c).draw(demo, t)
            }
            .fontDesign(nil)
        }
        .accessibilityElement()
        .accessibilityLabel("Illustration")
        .accessibilityAddTraits(.isImage)
    }
}

/// The drawings. `t` runs 0…period and loops.
private struct LessonDemoDrawing {
    var ctx: GraphicsContext

    private let ink = ScribbleKit.ink
    private let faint = ScribbleKit.inkFaint
    private let red = ScribbleKit.accent

    func draw(_ demo: LessonDemo, _ t: Double) {
        switch demo {
        case .speak(let said, let result): speak(said: said, result: result, t)
        case .trackpad: trackpad(t)
        case .swipe(let word): swipe(word, t)
        case .chip(let label, let before, let after): chip(label: label, before: before, after: after, t)
        case .deleteSwipe(let before, let after): deleteSwipe(before: before, after: after, t)
        case .flick(let letter, let character): flick(letter: letter, character: character, t)
        }
    }

    // Helpers

    private func stroke(_ path: Path, _ width: CGFloat = 1.8, _ color: Color? = nil, opacity: Double = 1) {
        ctx.stroke(path, with: .color((color ?? ink).opacity(opacity)),
                   style: StrokeStyle(lineWidth: width, lineCap: .round, lineJoin: .round))
    }

    private func rough(_ rect: CGRect, radius: CGFloat = 8, seed: Int, fill: Color? = nil, color: Color? = nil, width: CGFloat = 1.6) {
        if let fill { ctx.fill(ScribblePen.roughRoundedRect(rect, radius: radius, seed: seed, outline: false), with: .color(fill)) }
        stroke(ScribblePen.roughRoundedRect(rect, radius: radius, seed: seed, outline: true), width, color)
    }

    private func text(_ string: String, in rect: CGRect, size: CGFloat = 12, hand: Bool = false, color: Color? = nil,
                      opacity: Double = 1, alignment: Alignment = .leading) {
        guard !string.isEmpty, opacity > 0.01 else { return }
        let font: Font = hand ? ScribbleKit.handFont(fixed: size) : .system(size: size, weight: .medium)
        let resolved = ctx.resolve(Text(string).font(font).foregroundStyle((color ?? ink).opacity(opacity)))
        let measured = resolved.measure(in: rect.size)
        var origin = rect.origin
        origin.y = rect.midY - measured.height / 2
        if alignment == .center { origin.x = rect.midX - measured.width / 2 }
        ctx.draw(resolved, in: CGRect(origin: origin, size: CGSize(width: rect.width, height: measured.height)))
    }

    private func finger(at point: CGPoint, pressed: Bool, opacity: Double = 1) {
        guard opacity > 0.01 else { return }
        let r: CGFloat = pressed ? 9 : 11
        let rect = CGRect(x: point.x - r, y: point.y - r, width: 2 * r, height: 2 * r)
        ctx.fill(ScribbleBlob(seed: 9).path(in: rect), with: .color(red.opacity(0.28 * opacity)))
        stroke(ScribbleBlob(seed: 9).path(in: rect), 1.6, red, opacity: opacity)
    }

    private func typed(_ string: String, _ progress: Double) -> String {
        let n = Int((Double(string.count) * min(max(progress, 0), 1)).rounded(.down))
        return String(string.prefix(n))
    }

    // 🎤 → speech bubble → field

    private func speak(said: String, result: String, _ t: Double) {
        let fade = 1 - ScribbleEase.segment(t, 4.7, 0.4)
        // Mic blob, pulsing while "listening".
        let listening = t < 2.6
        let pulse = listening ? 0.5 + 0.5 * sin(t * 2 * .pi * 1.6) : 0
        let mic = CGRect(x: 10, y: 30, width: 44, height: 44)
        ctx.fill(ScribbleBlob(seed: 3).path(in: mic), with: .color(ScribbleKit.card))
        stroke(ScribbleBlob(seed: 3).path(in: mic), 2, listening ? red : ink)
        ctx.draw(Text(Image(systemName: "mic.fill")).font(.system(size: 18, weight: .semibold)).foregroundStyle(listening ? red : ink),
                 at: CGPoint(x: mic.midX, y: mic.midY))
        if listening {
            for i in 0..<2 {
                let r = 28 + CGFloat(i) * 8 + CGFloat(pulse) * 3
                var arc = Path()
                arc.addArc(center: CGPoint(x: mic.midX, y: mic.midY), radius: r, startAngle: .degrees(-40), endAngle: .degrees(40), clockwise: false)
                stroke(arc, 1.6, ink, opacity: 0.5 - Double(i) * 0.2)
            }
        }
        // Speech bubble with the words as they're said.
        let bubble = CGRect(x: 84, y: 4, width: 210, height: 40)
        let bubbleIn = ScribbleEase.segment(t, 0.1, 0.25) * fade
        if bubbleIn > 0.01 {
            var c = ctx
            c.opacity = bubbleIn
            LessonDemoDrawing(ctx: c).rough(bubble, radius: 14, seed: 5, fill: ScribbleKit.card)
            var tail = Path()
            tail.move(to: CGPoint(x: bubble.minX + 10, y: bubble.maxY - 8))
            tail.addLine(to: CGPoint(x: bubble.minX - 14, y: bubble.maxY + 6))
            tail.addLine(to: CGPoint(x: bubble.minX + 22, y: bubble.maxY - 1))
            LessonDemoDrawing(ctx: c).stroke(tail, 1.6)
            LessonDemoDrawing(ctx: c).text(typed(said, ScribbleEase.linear(t, 0.3, 2.1)),
                                           in: bubble.insetBy(dx: 10, dy: 3), size: 12, hand: true)
        }
        // The field: the result writes itself in after ✓.
        let field = CGRect(x: 84, y: 58, width: 210, height: 40)
        rough(field, radius: 8, seed: 8, fill: ScribbleKit.card, color: faint)
        let written = typed(result, ScribbleEase.linear(t, 2.9, 1.0))
        text(written, in: field.insetBy(dx: 10, dy: 3), size: 12, opacity: fade)
        if t >= 2.6 && t < 2.9 {
            // ✓ tapped.
            ctx.draw(Text(Image(systemName: "checkmark")).font(.system(size: 16, weight: .bold)).foregroundStyle(red),
                     at: CGPoint(x: mic.midX, y: mic.midY))
        }
        if result.isEmpty && t > 2.9 {
            text("(gone)", in: field.insetBy(dx: 10, dy: 3), size: 12, color: faint, opacity: fade)
        }
    }

    // Space bar trackpad

    private func trackpad(_ t: Double) {
        let lines = ["Buy milk", "Call Sam", "Book flights"]
        let note = CGRect(x: 60, y: 2, width: 180, height: 56)
        rough(note, radius: 8, seed: 12, fill: ScribbleKit.card, color: faint)
        for (i, line) in lines.enumerated() {
            text(line, in: CGRect(x: note.minX + 10, y: note.minY + 4 + CGFloat(i) * 16, width: 150, height: 16), size: 11)
        }
        // Keys fade to blank while the space bar is a trackpad.
        let held = t > 0.8 && t < 3.6
        let keyRow = CGRect(x: 30, y: 66, width: 240, height: 14)
        for k in 0..<10 {
            let r = CGRect(x: keyRow.minX + CGFloat(k) * 24 + 2, y: keyRow.minY, width: 20, height: keyRow.height)
            rough(r, radius: 3, seed: 20 + k, color: held ? faint : ink, width: 1.1)
        }
        let space = CGRect(x: 90, y: 86, width: 120, height: 16)
        rough(space, radius: 4, seed: 33, fill: held ? ScribbleKit.card : nil, color: held ? red : ink, width: 1.4)
        // Finger: lands on space, holds, slides up, lifts.
        let down = t > 0.3 && t < 3.6
        let slide = ScribbleEase.segment(t, 1.2, 1.6)
        let fingerPoint = CGPoint(x: space.midX + CGFloat(slide) * 10, y: space.midY - CGFloat(slide) * 26)
        finger(at: fingerPoint, pressed: down, opacity: down ? 1 : 0)
        // Cursor: end of line 3, climbing a line at a time with the finger.
        let line = 2 - min(2, Int(slide * 2.999))
        let widths: [CGFloat] = [46, 46, 64]
        let x = note.minX + 10 + (line == 2 ? widths[2] : 30)
        let y = note.minY + 6 + CGFloat(line) * 16
        let blink = t > 3.6 ? (sin(t * 2 * .pi * 2) > 0 ? 1.0 : 0.25) : 1.0
        var cursor = Path()
        cursor.move(to: CGPoint(x: x, y: y))
        cursor.addLine(to: CGPoint(x: x, y: y + 12))
        stroke(cursor, 2, red, opacity: blink)
    }

    // Slide to type

    private func swipe(_ word: String, _ t: Double) {
        let rows = ["qwertyuiop", "asdfghjkl", "zxcvbnm"]
        let pitch: CGFloat = 25
        let keyW: CGFloat = 21, keyH: CGFloat = 20
        var centers: [Character: CGPoint] = [:]
        for (r, row) in rows.enumerated() {
            let offset = CGFloat(10 - row.count) * pitch / 2
            for (i, ch) in row.enumerated() {
                let rect = CGRect(x: 25 + offset + CGFloat(i) * pitch, y: 30 + CGFloat(r) * 24, width: keyW, height: keyH)
                rough(rect, radius: 4, seed: r * 10 + i, fill: ScribbleKit.card, width: 1.1)
                text(String(ch), in: rect, size: 10, alignment: .center)
                centers[ch] = CGPoint(x: rect.midX, y: rect.midY)
            }
        }
        let points = word.compactMap { centers[$0] }
        guard points.count > 1 else { return }
        let progress = ScribbleEase.linear(t, 0.4, 1.8)
        let trail = ScribblePen.curve(through: points)
        if progress > 0 {
            stroke(trail.trimmedPath(from: 0, to: progress), 3.2, red, opacity: t < 3.4 ? 0.8 : 0.8 * (1 - ScribbleEase.segment(t, 3.4, 0.4)))
        }
        if progress > 0, progress < 1 {
            let head = trail.trimmedPath(from: 0, to: progress).currentPoint ?? points[0]
            finger(at: head, pressed: true)
        }
        // The word appears once the finger lifts.
        let wordIn = ScribbleEase.segment(t, 2.3, 0.3) * (1 - ScribbleEase.segment(t, 3.5, 0.4))
        text(word, in: CGRect(x: 0, y: 2, width: 300, height: 24), size: 17, hand: true, opacity: wordIn, alignment: .center)
    }

    // Tap a chip in the bar

    private func chip(label: String, before: String, after: String, _ t: Double) {
        let field = CGRect(x: 30, y: 4, width: 240, height: 40)
        rough(field, radius: 8, seed: 14, fill: ScribbleKit.card, color: faint)
        let swapped = ScribbleEase.segment(t, 1.6, 0.35)
        text(before, in: field.insetBy(dx: 10, dy: 3), size: 12, opacity: 1 - swapped)
        text(after, in: field.insetBy(dx: 10, dy: 3), size: 12, opacity: swapped)
        let bar = CGRect(x: 10, y: 58, width: 280, height: 40)
        stroke(ScribblePen.curve(through: ScribblePen.linePoints(from: CGPoint(x: bar.minX, y: bar.minY),
                                                                 to: CGPoint(x: bar.maxX, y: bar.minY), seed: 4)), 1, faint)
        let chipRect = CGRect(x: bar.midX - 60, y: bar.minY + 6, width: 120, height: 28)
        let pressed = t > 1.2 && t < 1.6
        rough(chipRect, radius: 12, seed: 15, fill: pressed ? ScribbleKit.ink.opacity(0.85) : ScribbleKit.card)
        let labelColor = pressed ? ScribbleKit.paper : ink
        if label == LessonDemo.fixChipLabel {
            // The keyboard's Fix mark (AereFixMark, shared with the keyboard) before the label, centred together.
            let labelWidth = ctx.resolve(Text(label).font(.system(size: 12, weight: .medium))).measure(in: chipRect.size).width
            let mark: CGFloat = 12, gap: CGFloat = 4
            let startX = chipRect.midX - (mark + gap + labelWidth) / 2
            stroke(AereFixMark().path(in: CGRect(x: startX, y: chipRect.midY - mark / 2, width: mark, height: mark)), 1.3,
                   labelColor)
            text(label, in: CGRect(x: startX + mark + gap, y: chipRect.minY, width: labelWidth + 4, height: chipRect.height),
                 size: 12, color: labelColor)
        } else {
            text(label, in: chipRect, size: 12, color: labelColor, alignment: .center)
        }
        let approach = ScribbleEase.segment(t, 0.3, 0.9)
        let start = CGPoint(x: chipRect.midX + 70, y: chipRect.midY + 26)
        let target = CGPoint(x: chipRect.midX + 8, y: chipRect.midY + 4)
        let p = CGPoint(x: start.x + (target.x - start.x) * approach, y: start.y + (target.y - start.y) * approach)
        finger(at: p, pressed: pressed, opacity: t > 0.3 && t < 2.2 ? 1 : 0)
    }

    // Pull a key down for the character above its letter

    private func flick(letter: String, character: String, _ t: Double) {
        let field = CGRect(x: 30, y: 4, width: 240, height: 34)
        rough(field, radius: 8, seed: 18, fill: ScribbleKit.card, color: faint)
        let pull = ScribbleEase.segment(t, 0.7, 0.6)
        let lifted = t > 1.7
        text(lifted ? character : "", in: field.insetBy(dx: 10, dy: 3), size: 13, opacity: 1 - ScribbleEase.segment(t, 3.1, 0.4))
        let keys: [(String, String)] = [("w", "2"), (letter, character), ("r", "4")]
        for (i, key) in keys.enumerated() {
            let isTarget = i == 1
            let drop: CGFloat = isTarget && !lifted ? CGFloat(pull) * 8 : 0
            let rect = CGRect(x: 96 + CGFloat(i) * 38, y: 52 + drop, width: 32, height: 40)
            rough(rect, radius: 5, seed: 40 + i, fill: ScribbleKit.card, color: isTarget && pull > 0.5 && !lifted ? red : ink, width: 1.3)
            text(key.1, in: CGRect(x: rect.minX, y: rect.minY + 2, width: rect.width, height: 14), size: 9,
                 color: isTarget && pull > 0.5 && !lifted ? red : faint, alignment: .center)
            text(key.0, in: CGRect(x: rect.minX, y: rect.minY + 14, width: rect.width, height: 24), size: 14, alignment: .center)
        }
        let target = CGPoint(x: 96 + 38 + 16, y: 76)
        let down = t > 0.4 && !lifted
        finger(at: CGPoint(x: target.x, y: target.y + CGFloat(pull) * 12), pressed: down, opacity: down ? 1 : 0)
    }

    // Slide left from delete

    private func deleteSwipe(before: String, after: String, _ t: Double) {
        let field = CGRect(x: 10, y: 4, width: 280, height: 40)
        rough(field, radius: 8, seed: 16, fill: ScribbleKit.card, color: faint)
        let all = before.split(separator: " ").map(String.init)
        let keep = after.split(separator: " ").count
        let slide = ScribbleEase.segment(t, 1.0, 1.4)
        let lifted = t > 2.6
        let marked = Int((Double(all.count - keep) * slide).rounded())
        let kept = all.prefix(all.count - marked).joined(separator: " ")
        let gone = all.suffix(marked).joined(separator: " ")
        text(kept, in: field.insetBy(dx: 10, dy: 3), size: 12, opacity: 1)
        if !lifted, !gone.isEmpty {
            let keptWidth = ctx.resolve(Text(kept + " ").font(.system(size: 12, weight: .medium))).measure(in: field.size).width
            text(gone, in: CGRect(x: field.minX + 10 + keptWidth, y: field.minY + 3, width: field.width - keptWidth - 20, height: field.height - 6),
                 size: 12, color: red)
        }
        let key = CGRect(x: 240, y: 62, width: 46, height: 30)
        rough(key, radius: 6, seed: 17, fill: ScribbleKit.card)
        ctx.draw(Text(Image(systemName: "delete.left")).font(.system(size: 14, weight: .semibold)).foregroundStyle(ink),
                 at: CGPoint(x: key.midX, y: key.midY))
        let x = key.midX - CGFloat(slide) * 150
        finger(at: CGPoint(x: x, y: key.midY), pressed: true, opacity: t > 0.6 && !lifted ? 1 : 0)
        if t > 0.6 && !lifted && slide > 0.05 {
            var arrow = Path()
            arrow.move(to: CGPoint(x: key.midX, y: key.midY + 20))
            arrow.addLine(to: CGPoint(x: x, y: key.midY + 20))
            stroke(arrow, 1.4, red, opacity: 0.6)
        }
    }
}

// MARK: - Learn page

/// Help › Learn Aere: every lesson, to replay one or all.
struct LearnView: View {
    @Environment(AppModel.self) private var model
    @State private var completed = LessonProgress.completed()

    var body: some View {
        let lessons = LessonCatalog.available
        let environment = model.lessonEnvironment
        StyledPage(title: Page.learn.title) {
            StyledSection(footer: "Short lessons you do for real, with the keyboard up. About 30 seconds each.") {
                VStack(alignment: .leading, spacing: 12) {
                    Text("Learn by doing")
                        .scribbleHeadingFont(.title3)
                        .foregroundStyle(ScribbleKit.ink)
                    Text("Each lesson tells you one thing to say or do. Try it in the box, and \(AppBrand.appName) shows you it worked.")
                        .font(.subheadline)
                        .foregroundStyle(ScribbleKit.inkSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                    Button("Practice All") { model.openLessons(lessons) }
                        .primaryCTAStyle(seed: "Practice All", fullWidth: false)
                        .fixedSize()
                        .accessibilityIdentifier("learn.practiceAll")
                }
                .padding(16)
            }
            StyledSection(title: "Lessons") {
                ForEach(Array(lessons.enumerated()), id: \.element.id) { i, lesson in
                    Button {
                        model.openLessons([lesson])
                    } label: {
                        row(lesson, environment: environment)
                    }
                    .styledRowButton()
                    .accessibilityIdentifier("learn.lesson.\(lesson.id)")
                }
            }
        }
        .onAppear { completed = LessonProgress.completed() }
        .onChange(of: model.lessonRun == nil) { _, closed in if closed { completed = LessonProgress.completed() } }
    }

    private func row(_ lesson: Lesson, environment: LessonEnvironment) -> some View {
        HStack(spacing: 12) {
            IconTile(systemName: lesson.symbol)
            VStack(alignment: .leading, spacing: 3) {
                Text(lesson.title).font(.body.weight(.semibold)).foregroundStyle(.ink)
                Text(lesson.prompt.text).font(.subheadline).foregroundStyle(.inkSecondary)
                    .lineLimit(2)
            }
            Spacer(minLength: 8)
            if lesson.feature.isPending {
                StatusTag(text: "Preview", tone: .neutral, seed: lesson.id)
            } else if completed.contains(lesson.id) {
                StatusTag(text: "Done", tone: .ok, seed: lesson.id)
            } else if environment.unmet(lesson)?.skipsFirstRun == true {
                StatusTag(text: "Needs setup", tone: .warning, seed: lesson.id)
            }
            RowChevron()
        }
        .rowPadding()
        .accessibilityElement(children: .combine)
    }
}

// MARK: - What's New (Home)

/// Lessons added since the person last saw the lessons (after an update): try them, or put it off.
struct WhatsNewSection: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        let lessons = model.newLessons
        // The live keyboard tests (`--focus-test-field`) measure the keyboard against Home as it was before What's
        // New; a card next to the Try It field changes what's behind the platter and where the field lands on a fold.
        if !lessons.isEmpty && !model.isShowingOnboarding && !model.launch.focusTestField {
            StyledSection(title: "What's New") {
                VStack(alignment: .leading, spacing: 12) {
                    HStack(alignment: .top, spacing: 12) {
                        IconTile(systemName: AereFixMark.symbolName)
                        VStack(alignment: .leading, spacing: 3) {
                            Text(lessons.count == 1 ? "1 new thing to try" : "\(lessons.count) new things to try")
                                .font(.headline).foregroundStyle(.ink)
                            Text(lessons.prefix(4).map(\.title).joined(separator: " · ") + (lessons.count > 4 ? " …" : ""))
                                .font(.subheadline).foregroundStyle(.inkSecondary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                    HStack(spacing: 12) {
                        Button("Try Them") { model.openLessons(lessons, marksSeen: true) }
                            .primaryCTAStyle(seed: "Try Them", fullWidth: false)
                            .fixedSize()
                            .accessibilityIdentifier("whatsNew.try")
                        Button("Later") { model.markLessonsSeen() }
                            .textButtonStyle(secondary: true)
                            .accessibilityIdentifier("whatsNew.later")
                    }
                }
                .padding(styledCardPadding)
                .accessibilityElement(children: .contain)
                .accessibilityIdentifier("home.whatsNew")
            }
        }
    }
}

// MARK: - The cover Learn and What's New open

struct LessonRunView: View {
    @Environment(AppModel.self) private var model
    let run: LessonRun

    var body: some View {
        let lessons = run.lessonIDs.compactMap(LessonCatalog.lesson)
        LessonPracticeView(session: model.makeLessonSession(lessons, start: run.start), showsHeader: true,
                           finishTitle: "Close") {
            if run.marksSeen { model.markLessonsSeen() }
            model.lessonRun = nil
        }
    }
}
