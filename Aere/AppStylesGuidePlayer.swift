import AVKit
import os
import SwiftUI

// The window of `AppStylesGuideWindow`: Picture in Picture with pictures we draw ourselves (AppStylesGuideArt.swift), its audio
// session, and the card on the page it lifts out of. In the app only.

extension AppStylesGuideWindow {
    static let shared = AppStylesGuideWindow(
        makePlayer: { steps, stillPictures in
            guard AppStylesGuide.usesFloatingWindow, AVPictureInPictureController.isPictureInPictureSupported(),
                  let card = AppStylesGuidePlayer.card else { return nil }
            return AppStylesGuidePlayer(steps: steps, stillPictures: stillPictures, in: card)
        },
        sound: AppStylesGuideAudio(),
        isRecording: { OutsideDictationController.shared.phase.isBusy }
    )
}

// MARK: - The audio session

/// Picture in Picture wants a playback session. We play nothing, so it mixes: the person's music goes on. Afterwards the session
/// is as it was: Dictate Anywhere can't always change it from the background (OutsideDictationEngine.swift).
private struct AppStylesGuideAudio: AppStylesGuideSound {
    private struct Settings {
        let category: AVAudioSession.Category
        let mode: AVAudioSession.Mode
        let options: AVAudioSession.CategoryOptions

        init(of session: AVAudioSession) {
            category = session.category
            mode = session.mode
            options = session.categoryOptions
        }
    }

    /// What to go back to. Only touched on the session queue.
    private nonisolated(unsafe) static var before: Settings?

    func begin(then: @escaping @MainActor (Bool) -> Void) {
        SystemOutsideDictationAudio.sessionQueue.async {
            let session = AVAudioSession.sharedInstance()
            // Still ours when going back failed the last time: then the older settings count.
            if Self.before == nil || session.category != .playback { Self.before = Settings(of: session) }
            var isReady = false
            do {
                try session.setCategory(.playback, mode: .default, options: .mixWithOthers)
                try session.setActive(true)
                isReady = true
            } catch {
                AppGroupConfig.appendLog("Styles", "No audio session for the window: \(error.localizedDescription)")
            }
            DispatchQueue.main.async { MainActor.assumeIsolated { then(isReady) } }
        }
    }

    /// A recording that starts after this comes later on the same queue, so its session is never switched off here.
    func end() {
        SystemOutsideDictationAudio.sessionQueue.async {
            guard AVAudioSession.sharedInstance().category == .playback else { return Self.before = nil }
            try? AVAudioSession.sharedInstance().setActive(false)
            guard !Self.goBack() else { return }
            // iOS may refuse it in the background: once more when Aere is in front.
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    var observer: NSObjectProtocol?
                    observer = NotificationCenter.default.addObserver(forName: UIApplication.didBecomeActiveNotification,
                                                                      object: nil, queue: .main) { _ in
                        if let observer { NotificationCenter.default.removeObserver(observer) }
                        observer = nil
                        SystemOutsideDictationAudio.sessionQueue.async { _ = Self.goBack() }
                    }
                }
            }
        }
    }

    /// Nothing to do when a recording has set its own by now.
    private nonisolated static func goBack() -> Bool {
        let session = AVAudioSession.sharedInstance()
        if let before, session.category == .playback {
            do { try session.setCategory(before.category, mode: before.mode, options: before.options) } catch { return false }
        }
        before = nil
        return true
    }
}

// MARK: - The film in the window

@MainActor
final class AppStylesGuidePlayer: NSObject, AppStylesGuidePlaying {
    /// The card on the page the window lifts out of.
    static weak var card: UIView?

    var onStarted: () -> Void = {}
    var onClosed: () -> Void = {}

    /// Three pixels for a point of the drawing: sharp in the largest window.
    private static let scale: CGFloat = 3
    private static let frameSeconds: Double = 1 / 15
    /// A picture that stands still is drawn again this often: iOS can drop it, for one when the iPhone is locked.
    private static let redrawSeconds: Double = 1

    /// What Picture in Picture asks for, on whatever thread.
    private struct Reported {
        var length: Double
        var isPaused = false
    }
    private let reported: OSAllocatedUnfairLock<Reported>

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
    private var drawnAt: CFTimeInterval = 0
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
        reported = OSAllocatedUnfairLock(initialState: Reported(length: film.reportedLength))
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
        // Also when it never came: iOS may still be starting it.
        controller?.stopPictureInPicture()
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
    }

    private func tick(_ seconds: Double) {
        if let onSeconds { self.onSeconds = onSeconds + seconds }
        if film.advance(by: seconds) || abs(CMTimebaseGetTime(timebase).seconds - film.position) > 0.25 { setClock() }
        show()
    }

    /// Puts the window's clock where the film is, and tells iOS. Frames from before the jump would count as later ones: they go.
    private func setClock() {
        layer.sampleBufferRenderer.flush()
        CMTimebaseSetTime(timebase, time: CMTime(seconds: film.position, preferredTimescale: 600))
        CMTimebaseSetRate(timebase, rate: film.isPaused ? 0 : 1)
        drawn = nil
        let isPaused = film.isPaused
        reported.withLock { $0.isPaused = isPaused }
        controller?.invalidatePlaybackState()
    }

    private var content: AppStylesGuideArt.Content {
        let settled = AppStylesGuideArt.settled
        if let onSeconds { return .on(seconds: stillPictures ? settled : min(onSeconds, settled)) }
        // A step that is held shows its whole picture.
        return .step(film.step, of: steps, seconds: stillPictures || film.isPaused ? settled : min(film.secondsInStep, settled))
    }

    /// Draws only what changed, and what iOS may have dropped.
    private func show() {
        // In the background iOS switches light and dark on its own, to photograph the app.
        if UIApplication.shared.applicationState == .active {
            scheme = card.traitCollection.userInterfaceStyle == .dark ? .dark : .light
        }
        let renderer = layer.sampleBufferRenderer
        if renderer.status == .failed || renderer.requiresFlushToResumeDecoding {
            renderer.flush()
            drawn = nil
        }
        let content = content, now = CACurrentMediaTime()
        guard content != drawn || scheme != drawnScheme || now - drawnAt >= Self.redrawSeconds,
              let sample = sample(of: content) else { return }
        renderer.enqueue(sample)
        drawn = content
        drawnScheme = scheme
        drawnAt = now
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

// MARK: - What Picture in Picture asks and says

/// Apple doesn't say on which thread it calls: at once on the main thread, else a moment later there.
private func onMain(_ body: @escaping @MainActor () -> Void) {
    if Thread.isMainThread { MainActor.assumeIsolated { body() } } else { DispatchQueue.main.async { body() } }
}

extension AppStylesGuidePlayer: AVPictureInPictureControllerDelegate {
    nonisolated func pictureInPictureControllerDidStartPictureInPicture(_ controller: AVPictureInPictureController) {
        onMain { self.onStarted() }
    }

    nonisolated func pictureInPictureController(_ controller: AVPictureInPictureController,
                                                failedToStartPictureInPictureWithError error: Error) {
        onMain { self.onClosed() }
    }

    nonisolated func pictureInPictureControllerDidStopPictureInPicture(_ controller: AVPictureInPictureController) {
        onMain { self.onClosed() }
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
        onMain {
            guard self.onSeconds == nil else { return }
            self.film.isPaused = !playing
            self.setClock()
            self.show()
        }
    }

    /// With an end, so that the window has its skip buttons (without one iOS takes it for something live).
    nonisolated func pictureInPictureControllerTimeRangeForPlayback(_ controller: AVPictureInPictureController) -> CMTimeRange {
        CMTimeRange(start: .zero, duration: CMTime(seconds: reported.withLock { $0.length }, preferredTimescale: 600))
    }

    nonisolated func pictureInPictureControllerIsPlaybackPaused(_ controller: AVPictureInPictureController) -> Bool {
        reported.withLock { $0.isPaused }
    }

    nonisolated func pictureInPictureController(_ controller: AVPictureInPictureController,
                                                didTransitionToRenderSize newRenderSize: CMVideoDimensions) {}

    nonisolated func pictureInPictureController(_ controller: AVPictureInPictureController, skipByInterval skipInterval: CMTime,
                                                completion completionHandler: @escaping () -> Void) {
        onMain {
            if self.onSeconds == nil {
                self.film.skip(forward: skipInterval.seconds >= 0)
                self.setClock()
                self.show()
            }
            completionHandler()
        }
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
            AppStylesGuidePlayer.card = view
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
