import Foundation
import Observation

// The small window that floats over the Shortcuts app and shows the steps (docs/research/style-per-app.md): when it comes, when
// Shortcuts opens, and when it goes. The window itself, Picture in Picture, is in AppStylesGuidePlayer.swift; tests put a
// stand-in there. Nothing of it exists before the tap on "Set Up in Shortcuts" or after it has closed.

/// The window as `AppStylesGuideWindow` needs it.
@MainActor
protocol AppStylesGuidePlaying: AnyObject {
    var onStarted: () -> Void { get set }
    /// It closed, or never came.
    var onClosed: () -> Void { get set }
    func start()
    func showOn()
    func stop()
    func tearDown()
}

/// The audio session the window needs, although nothing is heard.
@MainActor
protocol AppStylesGuideSound {
    /// False: iOS refused, so there can't be a window.
    func begin(then: @escaping @MainActor (Bool) -> Void)
    func end()
}

@MainActor @Observable
final class AppStylesGuideWindow {
    typealias MakePlayer = @MainActor (_ steps: [AppStylesGuide.Step], _ stillPictures: Bool) -> (any AppStylesGuidePlaying)?

    /// From the tap until the window has closed.
    private(set) var isUp = false
    /// The action ran while the window was up.
    private(set) var showsOn = false
    /// Goes up whenever the action runs, for a page that is open.
    private(set) var runs = 0

    @ObservationIgnored private let makePlayer: MakePlayer
    @ObservationIgnored private let sound: any AppStylesGuideSound
    @ObservationIgnored private let isRecording: @MainActor () -> Bool
    /// Longer than this nobody waits for a window: Shortcuts opens without it.
    @ObservationIgnored private let patience: Duration
    /// How long "It's on" stays.
    @ObservationIgnored private let onTime: Duration
    /// How long iOS gets to close the window before we let go of it.
    @ObservationIgnored private let closingTime: Duration

    @ObservationIgnored private var player: (any AppStylesGuidePlaying)?
    @ObservationIgnored private var hasStarted = false
    @ObservationIgnored private var openLink: (() -> Void)?

    /// `makePlayer` gives nil when this iPhone can't show the window.
    init(makePlayer: @escaping MakePlayer, sound: any AppStylesGuideSound, isRecording: @escaping @MainActor () -> Bool,
         patience: Duration = .seconds(3), onTime: Duration = .milliseconds(2_500), closingTime: Duration = .seconds(1)) {
        self.makePlayer = makePlayer
        self.sound = sound
        self.isRecording = isRecording
        self.patience = patience
        self.onTime = onTime
        self.closingTime = closingTime
    }

    /// Starts the window, then calls `open`; at once when there can't be a window. A tap opens the link once: while the window
    /// is still starting, another tap does nothing, because the first one is about to open it.
    func start(_ steps: [AppStylesGuide.Step], stillPictures: Bool, open: @escaping () -> Void) {
        guard player == nil else {
            if hasStarted { open() }
            return
        }
        guard !isRecording(), let player = makePlayer(steps, stillPictures) else { return open() }
        self.player = player
        hasStarted = false
        isUp = true
        openLink = open
        player.onStarted = { [weak self, weak player] in
            guard let self, let player, self.player === player else { return }
            hasStarted = true
            follow()
        }
        player.onClosed = { [weak self, weak player] in
            guard let self, let player, self.player === player else { return }
            close()
        }
        sound.begin { [weak self, weak player] isReady in
            guard let self, let player, self.player === player else { return }
            if isReady, !isRecording() { player.start() } else { close() }
        }
        Task { [weak self, weak player, patience] in
            try? await Task.sleep(for: patience)
            guard let self, let player, self.player === player, !hasStarted else { return }
            close()
        }
    }

    /// The action ran in this process: the setup works. Returns once the window has closed, because iOS may stop the app as
    /// soon as the action is done.
    func actionRan() async {
        runs += 1
        guard let player, hasStarted, !showsOn else { return }
        showsOn = true
        player.showOn()
        try? await Task.sleep(for: onTime)
        guard self.player === player else { return }
        player.stop()
        let deadline = ContinuousClock.now + closingTime
        while self.player === player, ContinuousClock.now < deadline, !Task.isCancelled {
            try? await Task.sleep(for: .milliseconds(20))
        }
        if self.player === player { close() }
    }

    /// There is nothing to float over: Shortcuts didn't open.
    func cancel() { close() }

    /// Dictate Anywhere is about to take the audio session, which is its own from then on.
    func endForRecording() { close(keepingSound: true) }

    private func follow() {
        let open = openLink
        openLink = nil
        open?()
    }

    private func close(keepingSound: Bool = false) {
        guard let player else { return }
        self.player = nil
        hasStarted = false
        player.tearDown()
        if !keepingSound { sound.end() }
        isUp = false
        showsOn = false
        follow()
    }
}
