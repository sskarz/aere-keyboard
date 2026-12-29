import AVKit
import SwiftUI

// The small window that floats over the Shortcuts app and shows the steps (docs/research/style-per-app.md): Picture in Picture
// with pictures we draw ourselves (AppStylesGuideArt.swift). In the app only, and only from the tap on "Set Up in Shortcuts"
// until it closes: nothing of it exists before or after.

@MainActor @Observable
final class AppStylesGuideWindow {
    static let shared = AppStylesGuideWindow()

    /// From the tap until the window has closed.
    private(set) var isUp = false
    /// The action ran while the window was up.
    private(set) var showsOn = false
    /// Goes up whenever the action runs, for a page that is open.
    private(set) var runs = 0

    /// The card on the page the window lifts out of.
    @ObservationIgnored weak var card: UIView?
    @ObservationIgnored private var player: AppStylesGuidePlayer?
    @ObservationIgnored private var openLink: (() -> Void)?
    @ObservationIgnored private var isRecordingsSession = false

    /// Longer than this nobody waits for a window: Shortcuts opens without it.
    private static let patience: Duration = .seconds(3)
    private static let onSeconds: Duration = .milliseconds(2_500)

    /// Starts the window, then calls `open`. At once when there can't be a window; in any case exactly once.
    func start(_ steps: [AppStylesGuide.Step], stillPictures: Bool, open: @escaping () -> Void) {
        guard player == nil, let card, AVPictureInPictureController.isPictureInPictureSupported(),
              !OutsideDictationController.shared.phase.isBusy,
              let player = AppStylesGuidePlayer(steps: steps, stillPictures: stillPictures, in: card) else { return open() }
        self.player = player
        isUp = true
        openLink = open
        player.onStarted = { [weak self] in self?.follow() }
        player.onClosed = { [weak self, weak player] in
            guard let self, self.player === player else { return }
            close()
        }
        AppStylesGuideAudio.begin { [weak self, weak player] in
            guard let self, let player, self.player === player else { return }
            player.start()
        }
        Task { [weak self, weak player] in
            try? await Task.sleep(for: Self.patience)
            guard let self, let player, self.player === player, !player.hasStarted else { return }
            close()
        }
    }

    /// The action ran in this process: the setup works.
    func actionRan() {
        runs += 1
        guard let player, !showsOn else { return }
        showsOn = true
        player.showOn()
        Task { [weak self, weak player] in
            try? await Task.sleep(for: Self.onSeconds)
            player?.stop()
            // Normally the window has told us by now.
            try? await Task.sleep(for: .seconds(1))
            guard let self, let player, self.player === player else { return }
            close()
        }
    }

    /// There is nothing to float over: Shortcuts didn't open.
    func cancel() {
        player?.stop()
        close()
    }

    /// Dictate Anywhere is about to take the audio session, which is its own from then on.
    func endForRecording() {
        guard let player else { return }
        isRecordingsSession = true
        player.stop()
        close()
    }

    private func follow() {
        let open = openLink
        openLink = nil
        open?()
    }

    private func close() {
        guard let player else { return }
        self.player = nil
        player.tearDown()
        if !isRecordingsSession { AppStylesGuideAudio.end() }
        isRecordingsSession = false
        isUp = false
        showsOn = false
        follow()
    }
}

// MARK: - The audio session

/// Picture in Picture wants a playback session. We play nothing, so it mixes: the person's music goes on.
private enum AppStylesGuideAudio {
    static func begin(then: @escaping @MainActor () -> Void) {
        SystemOutsideDictationAudio.sessionQueue.async {
            let session = AVAudioSession.sharedInstance()
            try? session.setCategory(.playback, mode: .default, options: .mixWithOthers)
            try? session.setActive(true)
            DispatchQueue.main.async { MainActor.assumeIsolated { then() } }
        }
    }

    /// A recording that starts after this comes later on the same queue, so its session is never switched off here.
    static func end() {
        SystemOutsideDictationAudio.sessionQueue.async {
            let session = AVAudioSession.sharedInstance()
            try? session.setActive(false)
            try? session.setCategory(.soloAmbient)
        }
    }
}

// MARK: - The film in the window

@MainActor
private final class AppStylesGuidePlayer: NSObject {
    var onStarted: () -> Void = {}
    /// It closed, or never came.
    var onClosed: () -> Void = {}
    private(set) var hasStarted = false

    /// Three pixels for a point of the drawing: sharp in the largest window.
    private static let scale: CGFloat = 3
    private static let frameSeconds: Double = 1 / 15

    private let steps: [AppStylesGuide.Step]
    private let stillPictures: Bool
    private let card: UIView
    private let layer = AVSampleBufferDisplayLayer()
    private let timebase: CMTimebase
    private let pool: CVPixelBufferPool
    private var film: AppStylesGuideFilm
    private var onSeconds: Double?
    private var controller: AVPictureInPictureController?
    private var frames: Task<Void, Never>?
    private var drawn: AppStylesGuideArt.Content?
    private var drawnScheme: ColorScheme?
    private var scheme: ColorScheme

    init?(steps: [AppStylesGuide.Step], stillPictures: Bool, in card: UIView) {
        let pixels = CGSize(width: AppStylesGuideArt.size.width * Self.scale, height: AppStylesGuideArt.size.height * Self.scale)
        let attributes: [CFString: Any] = [
            kCVPixelBufferPixelFormatTypeKey: kCVPixelFormatType_32BGRA,
            kCVPixelBufferWidthKey: Int(pixels.width),
            kCVPixelBufferHeightKey: Int(pixels.height),
            kCVPixelBufferIOSurfacePropertiesKey: [CFString: Any](),
        ]
        var pool: CVPixelBufferPool?
        CVPixelBufferPoolCreate(nil, nil, attributes as CFDictionary, &pool)
        guard !steps.isEmpty, let pool, let timebase = try? CMTimebase(sourceClock: CMClockGetHostTimeClock()) else { return nil }
        self.steps = steps
        self.stillPictures = stillPictures
        self.card = card
        self.pool = pool
        self.timebase = timebase
        film = AppStylesGuideFilm(count: steps.count)
        scheme = card.traitCollection.userInterfaceStyle == .dark ? .dark : .light
        super.init()

        layer.frame = card.bounds
        layer.videoGravity = .resizeAspect
        layer.controlTimebase = timebase
        layer.preventsDisplaySleepDuringVideoPlayback = false
        card.layer.addSublayer(layer)
        setClock()
        show()
        frames = Task { [weak self] in
            var last = CACurrentMediaTime()
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(Self.frameSeconds))
                guard let self, !Task.isCancelled else { return }
                let now = CACurrentMediaTime()
                tick(min(now - last, 1))
                last = now
            }
        }
    }

    // MARK: Starting and ending

    /// iOS says a moment later that Picture in Picture is possible. When it doesn't, Shortcuts opens without the window.
    func start() {
        let source = AVPictureInPictureController.ContentSource(sampleBufferDisplayLayer: layer, playbackDelegate: self)
        let controller = AVPictureInPictureController(contentSource: source)
        controller.delegate = self
        self.controller = controller
        Task { [weak self] in
            for _ in 0..<20 {
                guard let self, self.controller === controller else { return }
                if controller.isPictureInPicturePossible { return controller.startPictureInPicture() }
                try? await Task.sleep(for: .milliseconds(50))
            }
            self?.onClosed()
        }
    }

    func stop() { controller?.stopPictureInPicture() }

    func tearDown() {
        frames?.cancel()
        frames = nil
        controller?.delegate = nil
        controller?.contentSource = nil
        controller = nil
        layer.sampleBufferRenderer.flush()
        layer.controlTimebase = nil
        layer.removeFromSuperlayer()
    }

    // MARK: The film

    func showOn() {
        onSeconds = 0
        film.isPaused = false
        setClock()
        show()
        // Nothing to skip to any more.
        controller?.requiresLinearPlayback = true
        controller?.invalidatePlaybackState()
    }

    private func tick(_ seconds: Double) {
        if let onSeconds { self.onSeconds = onSeconds + seconds }
        if film.advance(by: seconds) || abs(CMTimebaseGetTime(timebase).seconds - film.position) > 0.25 { setClock() }
        show()
    }

    /// Puts the window's clock where the film is. Frames from before the jump would count as later ones: they go.
    private func setClock() {
        layer.sampleBufferRenderer.flush()
        CMTimebaseSetTime(timebase, time: CMTime(seconds: film.position, preferredTimescale: 600))
        CMTimebaseSetRate(timebase, rate: film.isPaused ? 0 : 1)
        drawn = nil
    }

    private var content: AppStylesGuideArt.Content {
        let settled = AppStylesGuideArt.settled
        if let onSeconds { return .on(seconds: stillPictures ? settled : min(onSeconds, settled)) }
        // A step that is held shows its whole picture.
        return .step(film.step, of: steps, seconds: stillPictures || film.isPaused ? settled : min(film.secondsInStep, settled))
    }

    /// Draws only what changed.
    private func show() {
        // In the background iOS switches light and dark on its own, to photograph the app.
        if UIApplication.shared.applicationState == .active {
            scheme = card.traitCollection.userInterfaceStyle == .dark ? .dark : .light
        }
        let content = content
        guard content != drawn || scheme != drawnScheme, let sample = sample(of: content) else { return }
        let renderer = layer.sampleBufferRenderer
        if renderer.status == .failed || renderer.requiresFlushToResumeDecoding { renderer.flush() }
        renderer.enqueue(sample)
        drawn = content
        drawnScheme = scheme
    }

    private func sample(of content: AppStylesGuideArt.Content) -> CMSampleBuffer? {
        var made: CVPixelBuffer?
        CVPixelBufferPoolCreatePixelBuffer(nil, pool, &made)
        guard let buffer = made, let space = CGColorSpace(name: CGColorSpace.sRGB) else { return nil }
        CVBufferSetAttachment(buffer, kCVImageBufferCGColorSpaceKey, space, .shouldPropagate)
        CVPixelBufferLockBaseAddress(buffer, [])
        defer { CVPixelBufferUnlockBaseAddress(buffer, []) }
        let height = CVPixelBufferGetHeight(buffer)
        guard let cg = CGContext(data: CVPixelBufferGetBaseAddress(buffer), width: CVPixelBufferGetWidth(buffer), height: height,
                                 bitsPerComponent: 8, bytesPerRow: CVPixelBufferGetBytesPerRow(buffer), space: space,
                                 bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)
        else { return nil }
        cg.translateBy(x: 0, y: CGFloat(height))
        cg.scaleBy(x: Self.scale, y: -Self.scale)
        AppStylesGuideArt.draw(content, in: cg, scheme: scheme)
        guard let format = try? CMVideoFormatDescription(imageBuffer: buffer) else { return nil }
        let timing = CMSampleTimingInfo(duration: .invalid, presentationTimeStamp: CMTimebaseGetTime(timebase),
                                        decodeTimeStamp: .invalid)
        return try? CMSampleBuffer(imageBuffer: buffer, formatDescription: format, sampleTiming: timing)
    }
}

// MARK: - What Picture in Picture asks and says (on the main thread)

extension AppStylesGuidePlayer: AVPictureInPictureControllerDelegate {
    nonisolated func pictureInPictureControllerDidStartPictureInPicture(_ controller: AVPictureInPictureController) {
        MainActor.assumeIsolated {
            hasStarted = true
            onStarted()
        }
    }

    nonisolated func pictureInPictureController(_ controller: AVPictureInPictureController,
                                                failedToStartPictureInPictureWithError error: Error) {
        MainActor.assumeIsolated { onClosed() }
    }

    nonisolated func pictureInPictureControllerDidStopPictureInPicture(_ controller: AVPictureInPictureController) {
        MainActor.assumeIsolated { onClosed() }
    }

    nonisolated func pictureInPictureController(
        _ controller: AVPictureInPictureController,
        restoreUserInterfaceForPictureInPictureStopWithCompletionHandler completionHandler: @escaping (Bool) -> Void
    ) {
        completionHandler(true)
    }
}

extension AppStylesGuidePlayer: AVPictureInPictureSampleBufferPlaybackDelegate {
    nonisolated func pictureInPictureController(_ controller: AVPictureInPictureController, setPlaying playing: Bool) {
        MainActor.assumeIsolated {
            guard onSeconds == nil else { return }
            film.isPaused = !playing
            setClock()
            show()
            self.controller?.invalidatePlaybackState()
        }
    }

    /// With an end, so that the window has its skip buttons (without one iOS takes it for something live).
    nonisolated func pictureInPictureControllerTimeRangeForPlayback(_ controller: AVPictureInPictureController) -> CMTimeRange {
        MainActor.assumeIsolated {
            CMTimeRange(start: .zero, duration: CMTime(seconds: film.length, preferredTimescale: 600))
        }
    }

    nonisolated func pictureInPictureControllerIsPlaybackPaused(_ controller: AVPictureInPictureController) -> Bool {
        MainActor.assumeIsolated { film.isPaused }
    }

    nonisolated func pictureInPictureController(_ controller: AVPictureInPictureController,
                                                didTransitionToRenderSize newRenderSize: CMVideoDimensions) {}

    nonisolated func pictureInPictureController(_ controller: AVPictureInPictureController, skipByInterval skipInterval: CMTime,
                                                completion completionHandler: @escaping () -> Void) {
        MainActor.assumeIsolated {
            if onSeconds == nil {
                film.skip(forward: skipInterval.seconds >= 0)
                setClock()
                show()
            }
        }
        completionHandler()
    }
}

// MARK: - The card on the page

/// The same pictures on the page, going through the steps; the window lifts out of it.
struct AppStylesGuideCard: View {
    var steps: [AppStylesGuide.Step]
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var start = Date()
    private var window: AppStylesGuideWindow { .shared }

    var body: some View {
        ZStack {
            WindowHost()
            if window.showsOn {
                AppStylesGuidePicture(content: .on(seconds: AppStylesGuideArt.settled))
            } else if reduceMotion {
                TimelineView(.periodic(from: start, by: AppStylesGuideFilm.stepSeconds)) { timeline in
                    // Well inside the step: the dates fall on its very first moment.
                    AppStylesGuidePicture(content: content(at: timeline.date.timeIntervalSince(start) + 0.5, isStill: true))
                }
            } else {
                ScribbleTimeline(fps: 15) { clock in
                    AppStylesGuidePicture(content: content(at: clock.time, isStill: false))
                }
            }
        }
        .aspectRatio(AppStylesGuideArt.size.width / AppStylesGuideArt.size.height, contentMode: .fit)
        .frame(maxWidth: 420)
        .accessibilityElement()
        .accessibilityLabel(window.showsOn ? "It's on" : steps.enumerated().map { "Step \($0 + 1): \($1.text)." }.joined(separator: " "))
        .accessibilityIdentifier("appStyle.steps")
    }

    private func content(at seconds: Double, isStill: Bool) -> AppStylesGuideArt.Content {
        var film = AppStylesGuideFilm(count: steps.count)
        film.advance(by: seconds)
        let settled = AppStylesGuideArt.settled
        return .step(film.step, of: steps, seconds: isStill ? settled : min(film.secondsInStep, settled))
    }

    private struct WindowHost: UIViewRepresentable {
        func makeUIView(context: Context) -> UIView {
            let view = UIView()
            view.isUserInteractionEnabled = false
            AppStylesGuideWindow.shared.card = view
            return view
        }

        func updateUIView(_ view: UIView, context: Context) {}
    }
}

private struct AppStylesGuidePicture: View {
    var content: AppStylesGuideArt.Content
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let content = content, scheme = scheme
        Canvas { context, size in
            context.withCGContext { cg in
                let scale = min(size.width / AppStylesGuideArt.size.width, size.height / AppStylesGuideArt.size.height)
                cg.scaleBy(x: scale, y: scale)
                AppStylesGuideArt.draw(content, in: cg, scheme: scheme)
            }
        }
        .accessibilityHidden(true)
    }
}
