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
        // Dictate with Aere: the intents' commands reach the app's controller (OutsideDictationController.swift). Here,
        // not in a view: an intent can launch Aere in the background, with no scene.
        OutsideDictationController.registerCommands()
    }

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
                    // The keyboard may have changed settings (••• menu) or reported in while we were away.
                    model.settings.reload()
                    model.monitor.refresh()
                    model.monitor.prepareSpeechModel()
                    // The Parakeet download runs in the background session; this re-checks it, queues what's
                    // missing (after a force quit, say) and lands pieces that finished while we were away.
                    ParakeetModelDownload.shared.startIfWanted()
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
