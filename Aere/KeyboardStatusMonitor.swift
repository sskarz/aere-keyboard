import AVFAudio
import Observation
import Speech
import UIKit

/// Tracks setup: whether the keyboard has reported in (shared-container heartbeat + Darwin events), whether
/// it is up in this app right now, and the microphone / speech permissions. Public APIs only.
@MainActor
@Observable
final class KeyboardStatusMonitor {
    private(set) var heartbeat: KeyboardHeartbeat?
    /// True after the keyboard reported in while this app was active, until the input mode changes.
    private(set) var isActiveInThisApp = false
    private(set) var microphone: PermissionState = .notDetermined
    private(set) var speechRecognition: PermissionState = .notDetermined
    /// Apple's newest on-device speech model (SpeechAnalyzer, iOS 26+) for the iPhone's language.
    private(set) var speechModel: OnDeviceSpeechModel.Choice?
    private(set) var speechModelStatus: OnDeviceSpeechModel.Status?
    /// 0…1 while the model downloads.
    private(set) var speechModelProgress: Double?
    @ObservationIgnored private var speechModelTask: Task<Void, Never>?

    var status: KeyboardSetupStatus {
        KeyboardSetupStatus.resolve(heartbeat: heartbeat, microphone: microphone, speechRecognition: speechRecognition)
    }

    var dictationPermissionsGranted: Bool { microphone == .granted && speechRecognition == .granted }

    @ObservationIgnored private var darwinObserver: DarwinNotificationObserver?
    @ObservationIgnored private var inputModeObserver: NSObjectProtocol?

    private enum LocalKeys {
        static let lastSeenAt = "app.keyboardLastSeenAt"
        static let lastSeenFullAccess = "app.keyboardLastSeenFullAccess"
    }

    func start() {
        guard darwinObserver == nil else { return }
        darwinObserver = DarwinNotificationObserver(names: KeyboardDarwinEvent.allCases.map(\.rawValue)) { [weak self] name in
            guard let event = KeyboardDarwinEvent(rawValue: name) else { return }
            MainActor.assumeIsolated { self?.keyboardDidAppear(event) }
        }
        inputModeObserver = NotificationCenter.default.addObserver(
            forName: UITextInputMode.currentInputModeDidChangeNotification, object: nil, queue: .main
        ) { [weak self] _ in
            // Switching keyboards with 🌐: ours reports in again from its viewWillAppear if it's the new one.
            MainActor.assumeIsolated { self?.isActiveInThisApp = false }
        }
        refresh()
    }

    /// Re-reads the shared heartbeat and permissions (on launch and whenever the app becomes active).
    func refresh() {
        let local: KeyboardHeartbeat? = {
            let time = UserDefaults.standard.double(forKey: LocalKeys.lastSeenAt)
            guard time > 0 else { return nil }
            return KeyboardHeartbeat(
                date: Date(timeIntervalSince1970: time),
                hasFullAccess: UserDefaults.standard.bool(forKey: LocalKeys.lastSeenFullAccess)
            )
        }()
        let merged = KeyboardHeartbeat.latest(AppGroupConfig.keyboardHeartbeat, local)
        if merged != heartbeat { heartbeat = merged }
        refreshPermissions()
    }

    func refreshPermissions() {
        let mic: PermissionState
        switch AVAudioApplication.shared.recordPermission {
        case .granted: mic = .granted
        case .denied: mic = .denied
        default: mic = .notDetermined
        }
        let speech: PermissionState
        switch SFSpeechRecognizer.authorizationStatus() {
        case .authorized: speech = .granted
        case .denied, .restricted: speech = .denied
        default: speech = .notDetermined
        }
        if microphone != mic { microphone = mic }
        if speechRecognition != speech { speechRecognition = speech }
    }

    /// Checks Apple's on-device speech model and downloads it if it's missing, so the keyboard can
    /// dictate with it (the keyboard uses the classic on-device recognizer until then).
    func prepareSpeechModel() {
        guard speechModelTask == nil else { return }
        speechModelTask = Task { [weak self] in
            defer { self?.speechModelTask = nil }
            let (choice, status) = await OnDeviceSpeechModel.currentStatus()
            self?.speechModel = choice
            self?.speechModelStatus = status
            guard #available(iOS 26.0, *), let self, let choice,
                  status == .downloadable || status == .downloading else { return }
            self.speechModelStatus = .downloading
            let monitor = self
            do {
                try await OnDeviceSpeechModel.install(choice) { fraction in
                    Task { @MainActor in monitor.speechModelProgress = fraction }
                }
                self.speechModelStatus = .installed
                AppGroupConfig.appendLog("MainApp", "Speech model installed: \(choice.displayName)")
            } catch {
                self.speechModelStatus = await OnDeviceSpeechModel.status(of: choice)
                AppGroupConfig.appendLog("MainApp", "Speech model download failed: \(error.localizedDescription)")
            }
            self.speechModelProgress = nil
        }
    }

    func requestMicrophone() async {
        _ = await AVAudioApplication.requestRecordPermission()
        refreshPermissions()
        AppGroupConfig.appendLog("MainApp", "Mic permission: \(microphone)")
    }

    func requestSpeechRecognition() async {
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            SFSpeechRecognizer.requestAuthorization { _ in continuation.resume() }
        }
        refreshPermissions()
        AppGroupConfig.appendLog("MainApp", "Speech permission: \(speechRecognition)")
    }

    /// Asks for whatever hasn't been asked yet; if something was turned off, opens Settings instead.
    func requestDictationPermissions() async {
        if microphone == .denied || speechRecognition == .denied {
            Self.openAppSettings()
            return
        }
        if microphone == .notDetermined { await requestMicrophone() }
        if speechRecognition == .notDetermined { await requestSpeechRecognition() }
    }

    static func openAppSettings() {
        if let url = URL(string: UIApplication.openSettingsURLString) {
            UIApplication.shared.open(url)
        }
    }

    /// Developer tool: forget every heartbeat so setup detection can be re-tested.
    func resetHeartbeat() {
        AppGroupConfig.clearKeyboardHeartbeat()
        UserDefaults.standard.removeObject(forKey: LocalKeys.lastSeenAt)
        UserDefaults.standard.removeObject(forKey: LocalKeys.lastSeenFullAccess)
        isActiveInThisApp = false
        refresh()
    }

    private func keyboardDidAppear(_ event: KeyboardDarwinEvent) {
        let now = Date()
        UserDefaults.standard.set(now.timeIntervalSince1970, forKey: LocalKeys.lastSeenAt)
        UserDefaults.standard.set(event.hasFullAccess, forKey: LocalKeys.lastSeenFullAccess)
        heartbeat = KeyboardHeartbeat.latest(heartbeat, KeyboardHeartbeat(date: now, hasFullAccess: event.hasFullAccess))
        if UIApplication.shared.applicationState == .active {
            isActiveInThisApp = true
        }
    }
}

extension KeyboardSetupStatus {
    /// "today at 3:41 PM", "yesterday at 9:02 AM", or "12 Nov at 9:02 AM".
    static func lastUsedText(_ date: Date, now: Date = Date(), calendar: Calendar = .current) -> String {
        let time = date.formatted(date: .omitted, time: .shortened)
        if calendar.isDate(date, inSameDayAs: now) { return "today at \(time)" }
        if let yesterday = calendar.date(byAdding: .day, value: -1, to: now), calendar.isDate(date, inSameDayAs: yesterday) {
            return "yesterday at \(time)"
        }
        return "\(date.formatted(.dateTime.day().month(.abbreviated))) at \(time)"
    }
}
