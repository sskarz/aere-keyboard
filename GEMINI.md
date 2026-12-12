# GEMINI.md — Keyboard Dictation (iOS)

Project instructions and hardware-verified iOS findings for Aere (repo folder `aere`).

## Overview

`Aere` is an iOS app + custom keyboard extension (`AereKeyboard`) demonstrating **inline voice dictation inside a third-party iOS keyboard without app switching, without a Live Activity, and with the containing app completely force-closed**.

## Key Architecture & Hardware-Verified iOS Findings

Tested on physical iPhone hardware (iOS 27.3 beta 2 / Xcode 27.3):

1. **Direct `AVAudioEngine` inside `UIInputViewController` is blocked by iOS**
   - Even with `RequestsOpenAccess = true` ("Allow Full Access") and pre-granted mic permission, `AVAudioEngine.start()` inside a keyboard extension fails with `com.apple.coreaudio.avfaudio error 2003329396` (`'what'`).
   - Do **not** waste time trying to record directly via `AVAudioEngine` / `AVAudioRecorder` in the keyboard extension.

2. **Hidden `WKWebView` + `getUserMedia()` works with the main app force-closed (Primary Mechanism)**
   - Implemented in `AereKeyboard/WebViewDictationEngine.swift`.
   - Embed a tiny `1×1` `WKWebView` (`alpha = 0.01`, `isUserInteractionEnabled = false`, **never** `isHidden = true` or detached from the view hierarchy) inside `KeyboardViewController`.
   - Load inline HTML/JS with an RFC 2606 HTTPS origin: `baseURL: URL(string: "https://keyboard-dictation.example/")`. `navigator.mediaDevices.getUserMedia({ audio: true })` requires an HTTPS Secure Context.
   - Implement `WKUIDelegate`'s `webView(_:requestMediaCapturePermissionFor:initiatedByFrame:type:decisionHandler:)` and call `decisionHandler(.grant)` to avoid browser permission prompts (requires mic permission to be granted once in the main app).
   - WebKit delegates hardware mic capture out-of-process to Apple's `com.apple.WebKit.GPU` XPC service, bypassing the keyboard extension's CoreAudio sandbox block. (Control Center attributes the mic to `Unknown`, and Dynamic Island shows the `.example` origin briefly as a Web media session.)
   - **Critical `evaluateJavaScript` pitfall:** Calling an `async` JS function directly (e.g. `"window.startCapture();"`) returns a JS `Promise`, causing `WKWebView` to throw `"JavaScript execution returned a result of an unsupported type"`. Always suffix with `; 0;` (e.g. `"window.startCapture(); 0;"`).
   - Capture Int16 PCM + normalized RMS via `AudioContext` + `ScriptProcessorNode`, post chunks to Swift via `WKScriptMessageHandler`, and feed them into Apple `SFSpeechRecognizer` (`SFSpeechAudioBufferRecognitionRequest.append`) or wrap into a 44-byte WAV buffer for `WhisperAPIClient`.
   - On stop/cancel, call `stream.getTracks().forEach(t => t.stop())` and `audioCtx.close()` so the orange mic dot disappears immediately.

3. **Background Audio Bridge (Comparison / Secondary Mode)**
   - Implemented in `Aere/BackgroundBridgeManager.swift` using `UIBackgroundModes = ["audio"]`, Darwin notifications (`CFNotificationCenterGetDarwinNotifyCenter()`), and App Group `UserDefaults`.
   - Pitfalls observed on hardware:
     - Re-calling `AVAudioSession.setCategory` / `setActive(true)` from the background fails with `OSStatus 560557684` (`'!int'` / `AVAudioSessionErrorCodeCannotInterruptOthers`).
     - Opening a new `AVAudioEngine.inputNode` from the background fails with `2003329396`.
     - Keeping `inputNode` armed in the foreground works across other apps, but keeps the orange mic dot lit continuously and breaks if the main app is force-closed.
   - All `AVAudioSession` / `AVAudioEngine` calls must run off the main thread (`AudioEngineHost.queue`) to avoid Xcode main-thread responsiveness warnings.

## Repository Layout

- `Shared/` — Compiled into **both** targets:
  - `AppGroupConfig.swift` — App Group (`group.com.sanskarthapa.aere`), mode enum (`.webView`, `.directExtension`, `.backgroundBridge`), shared settings & diagnostic log.
  - `DarwinNotifier.swift` — Cross-process Darwin notification wrapper.
  - `DictationEngine.swift` — Native `AVAudioEngine` + `SFSpeechRecognizer` / Whisper wrapper (used by Direct mode).
  - `WhisperAPIClient.swift` — Multipart `.wav` / `.caf` client for OpenAI / Groq Whisper endpoints.
- `Aere/` — Containing SwiftUI app (`ContentView.swift`, `BackgroundBridgeManager.swift`, `AereApp.swift`).
- `AereKeyboard/` — Keyboard extension target (`KeyboardViewController.swift`, `KeyboardViewModel.swift`, `KeyboardView.swift`, `NativeKeyboardGridView.swift`, `TextPredictionEngine.swift`, `KeyboardLayoutData.swift`, `KeyboardFeedbackEngine.swift`, `WebViewDictationEngine.swift`).
- `AereKeyboardTests/` — Unit & behavioral tests (`AutocorrectBehaviorTests.swift`, `KeyboardFeaturesUnitTests.swift`).
- `AereKeyboardUITests/` — End-to-end Simulator UI tests (`KeyboardEndToEndTests.swift`).
- `scripts/verify.sh` — Single verification gate running all unit tests, E2E UI tests, and device build checks.
- `docs/architecture.svg` — Visual comparison diagram (traditional app-switch bounce vs. hidden `WKWebView` XPC).

## Build & Mandatory Pre-Completion Verification

Make sure `xcode-select` points to Xcode (not CommandLineTools).

**Mandatory rule before concluding any code change:** Always run `./scripts/verify.sh` and confirm **all unit tests (`AereKeyboardTests`), end-to-end UI tests (`AereKeyboardUITests`), and the `iphoneos` build pass with zero failures** before saying a task is done.

```bash
./scripts/verify.sh
```

Or build Simulator only:

```bash
xcodebuild \
  -project Aere.xcodeproj \
  -scheme Aere \
  -configuration Debug \
  -sdk iphonesimulator \
  -destination 'generic/platform=iOS Simulator' \
  -derivedDataPath build \
  CODE_SIGNING_ALLOWED=NO build
```

- **Device testing is mandatory** for any audio/microphone/extension change — the iOS Simulator does not enforce real `mediaserverd` extension sandboxing or Dynamic Island mic indicators.
- Both targets must share the same Apple Developer Team and matching App Group identifier (`Aere.entitlements`, `AereKeyboard.entitlements`, and `AppGroupConfig.suiteName`).
- Keep `SWIFT_STRICT_CONCURRENCY = minimal` (or isolate CoreAudio callbacks in lock-protected non-actor classes) when modifying audio tap code.
