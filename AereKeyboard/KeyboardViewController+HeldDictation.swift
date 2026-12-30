import Foundation
import ObjectiveC
import UIKit

/// The host app's lifecycle, for a dictation the keyboard is stopped in the middle of (HeldDictationRecovery.swift).
/// A keyboard sees no `UIApplication` notifications; iOS documents the `NSExtensionHost…` ones for app extensions
/// (Hex observes `NSExtensionHostDidEnterBackground` in its keyboard). In the simulator (iOS 27.2 and 27.3) none of
/// them, nor `UIScene`'s or `UIApplication`'s, reached the keyboard when its host went to the background: iOS froze the
/// keyboard without a word, and `viewWillDisappear` didn't come either. So these are a bonus, and the keyboard's own
/// freeze watch (`heldWatchTick`) and the in-progress record (`InProgressRecording`) do the work.
/// - Resigning active: the recording is checkpointed; recording goes on.
/// - In the background: the dictation stops and is held, as when the keyboard is dismissed.
/// - Active again: a held dictation is offered.
extension KeyboardViewController {
    /// Called from `viewWillAppear`.
    func heldDictationKeyboardWillAppear(_ viewModel: KeyboardViewModel) {
        if objc_getAssociatedObject(self, &HostLifecycleObserver.key) == nil {
            objc_setAssociatedObject(self, &HostLifecycleObserver.key, HostLifecycleObserver(viewModel: viewModel, keyboard: self),
                                     .OBJC_ASSOCIATION_RETAIN_NONATOMIC)
        }
        // Recordings a keyboard left without holding them (iOS ended it first), off the main thread.
        DispatchQueue.global(qos: .utility).async { HeldDictationStore.removeStrayAudio() }
    }
}

/// Watches the host's lifecycle for one controller's view model; goes with the controller.
@MainActor
private final class HostLifecycleObserver: NSObject {
    nonisolated(unsafe) static var key: UInt8 = 0
    private weak var viewModel: KeyboardViewModel?

    private weak var keyboard: KeyboardViewController?

    init(viewModel: KeyboardViewModel, keyboard: KeyboardViewController) {
        self.viewModel = viewModel
        self.keyboard = keyboard
        super.init()
        let center = NotificationCenter.default
        // Selector-based: removed when this object goes.
        center.addObserver(self, selector: #selector(willResignActive), name: .NSExtensionHostWillResignActive, object: nil)
        center.addObserver(self, selector: #selector(didEnterBackground), name: .NSExtensionHostDidEnterBackground, object: nil)
        center.addObserver(self, selector: #selector(didBecomeActive), name: .NSExtensionHostDidBecomeActive, object: nil)
    }

    @objc private func willResignActive() {
        guard let viewModel else { return }
        AppGroupConfig.appendLog("KeyboardExt", "Host resigning active (dictation \(viewModel.state.logName))")
        viewModel.checkpointDictation()
    }

    @objc private func didEnterBackground() {
        DispatchQueue.global(qos: .userInitiated).async { KeyboardRunRecord.shared.willFreeze() }
        keyboard?.hostWentToTheBackground()
        guard let viewModel else { return }
        AppGroupConfig.appendLog("KeyboardExt", "Host in the background (dictation \(viewModel.state.logName))")
        viewModel.interruptDictationForDisappearance()
    }

    @objc private func didBecomeActive() {
        viewModel?.hostDidBecomeActive()
    }
}
