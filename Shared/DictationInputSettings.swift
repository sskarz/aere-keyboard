import AVFAudio
import Foundation

// Settings › Dictation › Microphone and Voice Isolation, shared by the keyboard's capture page and the app's own
// recorder. Ported from Hex (https://github.com/anomalyco/hex, MIT): `ios/HEXShared/MicrophoneChoice.swift` and
// `ios/HEXShared/VoiceIsolationSettings.swift`. See docs/research/dictation-reliability.md.

/// What dictation records from while a car, headset or headphones are connected.
enum MicrophoneChoice: String, CaseIterable, Identifiable, Sendable {
    /// The microphone of whatever is connected (AirPods, a Bluetooth or wired headset, the car), else the iPhone's
    /// own: what iOS picks, as Aere always did. AirPods stay the default so dictation works away from the iPhone
    /// (owner's decision, 2026-11-27); other sound drops to call quality while dictating with them.
    case automatic
    /// Always the iPhone's own microphone (music in AirPods keeps full quality).
    case iPhone

    var id: String { rawValue }

    var title: String {
        switch self {
        case .automatic: return "Automatic"
        case .iPhone: return "iPhone Microphone"
        }
    }

    var detail: String {
        switch self {
        case .automatic: return "Your AirPods, headset or car when connected, so you can dictate away from your iPhone. Otherwise the iPhone."
        case .iPhone: return "Always the iPhone's own microphone. Music in your AirPods keeps playing at full quality."
        }
    }

    /// Whether a capture may record from a Bluetooth hands-free microphone (`.allowBluetoothHFP` in the category).
    var allowsBluetooth: Bool { self == .automatic }
}

/// An input iOS offers (`AVAudioSessionPortDescription`), as a value tests can make.
struct Microphone: Equatable, Sendable {
    let uid: String
    let name: String
    let port: AVAudioSession.Port

    init(uid: String, name: String, port: AVAudioSession.Port) {
        self.uid = uid
        self.name = name
        self.port = port
    }

    init(_ description: AVAudioSessionPortDescription) {
        self.init(uid: description.uid, name: description.portName, port: description.portType)
    }
}

/// Which input a dictation records from, for a recorder that owns an `AVAudioSession` (the app; the keyboard can't
/// run one, see `CaptureMicrophone` for what its web view can do).
enum MicrophoneRoute {
    /// The input to record from; nil when none of the choice's kinds is offered.
    static func capture(_ choice: MicrophoneChoice, from inputs: [Microphone]) -> Microphone? {
        let order: [AVAudioSession.Port]
        switch choice {
        case .iPhone: order = [.builtInMic]
        case .automatic: order = [.headsetMic, .usbAudio, .carAudio, .bluetoothHFP, .bluetoothLE, .builtInMic]
        }
        for port in order {
            if let input = inputs.first(where: { $0.port == port }) { return input }
        }
        return nil
    }

    /// Category options for recording: `.mixWithOthers` keeps other apps' sound playing, A2DP keeps headphones in
    /// stereo while another microphone records, and Bluetooth hands-free inputs are offered only when allowed.
    static func categoryOptions(allowingBluetooth: Bool) -> AVAudioSession.CategoryOptions {
        var options: AVAudioSession.CategoryOptions = [.mixWithOthers, .allowBluetoothA2DP, .defaultToSpeaker]
        if allowingBluetooth { options.insert(.allowBluetoothHFP) }
        return options
    }

    /// The session mode for recording: `.voiceChat` while Voice Isolation is on (iOS's voice processing, and
    /// Control Center's Mic Mode can offer Voice Isolation), `.measurement` (no processing) otherwise.
    static func mode(voiceIsolation: Bool) -> AVAudioSession.Mode {
        voiceIsolation ? .voiceChat : .measurement
    }

    /// An output the iPhone routes to over Bluetooth, which a capture with WebKit's default input would then
    /// record from in call audio (hands-free).
    static func isBluetooth(_ port: AVAudioSession.Port) -> Bool {
        port == .bluetoothA2DP || port == .bluetoothHFP || port == .bluetoothLE
    }
}

/// Which input the keyboard's capture page asks WebKit for. A keyboard extension can't run an audio session
/// (`AVAudioEngine.start()` fails, GEMINI.md), and WebKit records in its own process with its own session, which
/// only getUserMedia's `deviceId` steers. The page lists its inputs (`enumerateDevices`, labelled once it has had the
/// microphone) and picks by label: the iPhone's own reads "iPhone Microphone" (`/iphone|ipad|built-in/`).
enum CaptureMicrophone: String, Equatable, Sendable {
    /// WebKit's own choice, exactly as before the setting existed: the input of the route already playing.
    case system
    /// The iPhone's own microphone.
    case builtIn
    /// Any input that isn't the iPhone's (a headset, USB, the car, Bluetooth).
    case external

    /// What the page asks for. `outputs` are the ports the iPhone plays to now (`AVAudioSession.currentRoute`, which
    /// a keyboard can read without touching the session): with Automatic, WebKit's default (the connected
    /// headphones' or car's microphone, AirPods included), exactly as before the setting existed.
    static func resolve(_ choice: MicrophoneChoice, outputs: [AVAudioSession.Port]) -> CaptureMicrophone {
        switch choice {
        case .iPhone: return .builtIn
        case .automatic: return .system
        }
    }
}

/// What the keyboard's capture page passes getUserMedia: the audio constraints and the microphone to prefer.
struct CaptureRequest: Equatable, Sendable {
    var voiceIsolation: Bool
    var microphone: CaptureMicrophone

    /// Off: exactly the constraints the page always used (no echo cancellation, noise suppression, gain control).
    /// On: WebKit's echo cancellation too, its voice processing, like iOS's voice modes.
    var audioConstraints: [String: Bool] {
        ["echoCancellation": voiceIsolation, "noiseSuppression": true, "autoGainControl": true]
    }

    /// The argument for the page's `startCapture(request)`, as JSON.
    var javaScriptArgument: String {
        let object: [String: Any] = ["audio": audioConstraints, "microphone": microphone.rawValue]
        guard let data = try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys]),
              let json = String(data: data, encoding: .utf8) else { return "null" }
        return json
    }

    static let standard = CaptureRequest(voiceIsolation: false, microphone: .system)
}

extension AppGroupConfig {
    private enum InputKeys {
        static let voiceIsolation = "dictation.voiceIsolation"
        static let microphoneChoice = "dictation.microphoneChoice"
    }

    /// Settings › Dictation › Voice Isolation. Off by default. On, the keyboard's capture asks WebKit for echo
    /// cancellation and noise suppression, and the app's recorder records in `AVAudioSession.Mode.voiceChat`
    /// (`MicrophoneRoute.mode(voiceIsolation:)`). Off, both record exactly as before.
    static var voiceIsolationEnabled: Bool {
        get { defaults.bool(forKey: InputKeys.voiceIsolation) }
        set { defaults.set(newValue, forKey: InputKeys.voiceIsolation) }
    }

    /// Settings › Dictation › Microphone. The keyboard follows it through `CaptureMicrophone`, the app's recorder
    /// through `MicrophoneRoute`.
    static var microphoneChoice: MicrophoneChoice {
        get { defaults.string(forKey: InputKeys.microphoneChoice).flatMap(MicrophoneChoice.init(rawValue:)) ?? .automatic }
        set { defaults.set(newValue.rawValue, forKey: InputKeys.microphoneChoice) }
    }
}
