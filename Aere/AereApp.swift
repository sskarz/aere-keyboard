import SwiftUI
import UIKit

@main
struct AereApp: App {
    @UIApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @State private var model = AppModel()
    @Environment(\.scenePhase) private var scenePhase

    init() {
        AppGroupConfig.removeLegacySettings()
        AppGroupConfig.removeDeveloperToolsDataIfCompiledOut()
        NavigationBarStyling.apply()
        #if DEBUG
        Self.applyParakeetSimulation()
        #endif
        // Dictate with Aere: the intents' commands reach the app's controller (OutsideDictationController.swift). Here,
        // not in a view: an intent can launch Aere in the background, with no scene.
        OutsideDictationController.registerCommands()
    }

    #if DEBUG
    /// `--simulate-keyboard-limit` / `--simulate-device-memory` (see `LaunchOptions`): the App Group's stand-ins.
    private static func applyParakeetSimulation() {
        let defaults = AppGroupConfig.defaults
        if let value = LaunchOptions.current.simulateKeyboardLimit {
            if let mb = Int(value) { defaults.set(mb * KeyboardParakeetBudget.megabyte, forKey: KeyboardParakeetSettings.keyboardLimitKey) }
            else { defaults.removeObject(forKey: KeyboardParakeetSettings.keyboardLimitKey) }
        }
        if let value = LaunchOptions.current.simulateDeviceMemory {
            if let gb = Double(value) { defaults.set(NSNumber(value: UInt64(gb * 1_073_741_824)), forKey: KeyboardParakeetSettings.physicalMemoryOverrideKey) }
            else { defaults.removeObject(forKey: KeyboardParakeetSettings.physicalMemoryOverrideKey) }
        }
    }
    #endif

    var body: some Scene {
        WindowGroup {
            ContentView()
                .scribbleGalleryLaunchOverride() // DEBUG-only `--scribble-gallery` / `--scribble-onboarding`
                .webFormTestLaunchOverride() // DEBUG-only `--web-form-test` (keyboard over a web form)
                .notesTestLaunchOverride() // DEBUG-only `--notes-test` (voice demos: a Notes-like page)
                .environment(model)
                .onAppear {
                    model.monitor.start()
                    model.monitor.prepareSpeechModel()
                    ParakeetModelDownload.shared.startIfWanted()
                    HostTouchTelemetry.shared.start()
                }
                .onChange(of: scenePhase) { _, phase in
                    guard phase == .active else { return }
                    // Keys iOS kept from an Aere that was deleted. Not at launch: an intent can start the app before the
                    // iPhone is first unlocked, when a mark in the App Group can't be read.
                    OwnKeySettings().removeKeysOfAnEarlierInstall(from: KeychainOwnKeyStore(),
                                                                  isUnlocked: UIApplication.shared.isProtectedDataAvailable)
                    // The keyboard may have changed settings (••• menu) or reported in while we were away.
                    model.settings.reload()
                    model.monitor.refresh()
                    model.monitor.prepareSpeechModel()
                    // The Parakeet download runs in the background session; this re-checks it, queues what's
                    // missing (after a force quit, say) and lands pieces that finished while we were away.
                    ParakeetModelDownload.shared.startIfWanted()
                    ClipFiles.shared.deleteExpired() // clips older than an hour, also when the keyboard isn't used
                    SystemClipboardReader.deleteLeftovers()
                }
        }
    }
}

/// Hands the Parakeet download's background-session events back when iOS wakes or relaunches Aere for them.
final class AppDelegate: NSObject, UIApplicationDelegate {
    func application(_ application: UIApplication, handleEventsForBackgroundURLSession identifier: String,
                     completionHandler: @escaping () -> Void) {
        guard identifier == ParakeetModelDownload.sessionIdentifier else {
            completionHandler()
            return
        }
        MainActor.assumeIsolated {
            ParakeetModelDownload.shared.handleBackgroundEvents(completion: completionHandler)
        }
    }
}
