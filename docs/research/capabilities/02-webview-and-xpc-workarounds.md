# 02: How far the WKWebView trick and other out-of-process loopholes go

Date: 2026-11-26. iOS 27.3 SDK (Xcode 27.3 beta), iOS 27.3 simulator.
This builds on `smart-features-and-autofill.md`, `password-manager-sheet-and-chips.md` and `hex-and-on-device-stt.md`, and doesn't repeat them.

Tags:
- **[Doc]** Apple docs, SDK headers or the App Review Guidelines.
- **[DTS]** an Apple engineer on the Developer Forums.
- **[Spike]** verified this pass on the simulator with a throwaway keyboard. See section 6.
- **[Community]** vendors, blogs, users, other apps' source code.
- **[Test]** plausible but unverified.

**Read this caveat before any [Spike] row.** The simulator does not enforce the keyboard sandbox. With Full Access **off**, the probe keyboard still reached the network, the microphone, location and the pasteboard. So a [Spike] result shows that an API **exists and runs** inside a keyboard's WKWebView. It does not show what a device allows without Full Access. On a device, assume network, location, pasteboard and Aere's microphone path all need Full Access, as Apple documents [Doc].

---

## 1. TL;DR

1. **The door is real, but it opens on compute and media more than on permissions.**
   - In the spike, a 1 GB WebAssembly heap lived in the WebContent process while the keyboard's own `phys_footprint` stayed at 19 MB [Spike]. A heavy live page (giphy.com) also cost the keyboard only about 25 MB [Spike].
   - Permissions are not bypassed. Geolocation went through the **containing app's** CoreLocation authorization, with a system prompt saying "Allow 'ProbeHost' to use your location?" [Spike]. WebAuthn hit WebKit's entitlement gate [Spike].
2. **The best new find is VisionKit's `ImageAnalyzer`, an out-of-process service.**
   - It ran OCR and QR detection from the keyboard for **+1.4 MB** footprint. Vision's `VNRecognizeTextRequest`, run in-process, cost **+142 MB** on the same image (simulator CPU path) [Spike].
   - `PHPickerViewController` is also out of process. It presented inside the keyboard with no Photos permission [Spike].
   - Together they give a safe **"Scan text from a photo into the field"** feature.
3. **The live camera is probably not reachable.**
   - `getUserMedia({video})` returned the simulator's mock camera [Spike]. On a phone, the camera belongs to the foreground app. DTS says the camera is "not available" in at least one extension type, and a WKWebView webcam page failed there too [DTS].
   - Calling `captureTextFromCamera` on a text field the keyboard owns made iOS **replace Aere with Apple's keyboard** [Spike].
   - Treat live camera as a dead end until a device spike proves otherwise.
4. **WebAuthn and passkeys from the keyboard's web view: only for Aere's own domain.**
   - The calls first failed with `NotAllowedError: The document is not focused`. After the web view was made first responder, they failed with the generic `NotAllowedError` [Spike].
   - WebKit allows WebAuthn in a WKWebView only for an entitled browser or for an RP ID in the app's `webcredentials` associated domains [Community: WebKit bug 250912 / DTS 714785].
   - So the web view can never sign the user in to the host app's site. At most it could sign in to Aere's own account.
5. **A link in a keyboard web view can launch other apps.** That breaks guideline 4.4.1.
   - Tapping an `https://maps.apple.com` link **opened the Maps app** from the keyboard, with Full Access off [Spike].
   - Custom schemes (`tel:`, `sms:`, `shortcuts:`, `app-settings:`) failed with "unsupported URL" [Spike]. `target=_blank` and `window.open` only call `createWebViewWith` [Spike].
   - Any visible web panel must cancel link navigations that leave its own origin.
6. **`evaluateJavaScript` from Swift counts as a user gesture.** That let native code run gesture-gated APIs without a tap: `navigator.share`, `clipboard.writeText`, `wakeLock`, the motion permission and `window.open` [Spike].
   - One exception: reading a *foreign* clipboard still shows WebKit's own "Paste" callout, and the page waits until it is tapped [Spike].
7. **Cloud features slot into the hidden web view naturally** (new scope).
   - WebSocket and WebRTC both work there. The spike opened a WebSocket, gathered host and STUN (srflx) ICE candidates, and sent a loopback data-channel message [Spike].
   - So the web view can stream the mic **straight to a cloud ASR** (Deepgram, AssemblyAI, OpenAI Realtime over WebRTC). The audio never passes through the keyboard's memory. Needs Full Access, an Aere token server and 5.1.2(i) consent.
8. **Visible web panels work:** GIF/sticker search, web search and mini-browsers all render inside the keyboard [Spike]. They cost about 4–8 MB in the keyboard [Spike].
   - The **Tenor API shut down on 2026-06-30** [Community]. Use GIPHY or Klipy.
   - A GIF can only reach the field through the pasteboard and a user paste.
9. **Other system sheets work from the keyboard** (all [Spike], simulator, Full Access off):
   - `SFSafariViewController`;
   - `ASWebAuthenticationSession`, which shows the system consent alert, so OAuth sign-in from inside the keyboard is possible;
   - QuickLook;
   - `.translationPresentation`;
   - `navigator.share` / `UIActivityViewController`.
   - EventKitUI is `NS_EXTENSION_UNAVAILABLE` [Doc].
10. **WebGPU was `null` in the simulator**, and nobody documents it for WKWebView on shipping iOS 26/27 [Community]. A "WebGPU LLM out of process" is a device spike, not a plan.
    - WebAssembly with SIMD works. It reports 8 cores, and WebContent's limit on an iPhone 17 Pro is reported as 2048 MB [Community].
    - So CPU-side "**bigger model out of process**" (for example a larger next-word model in WASM) is the more realistic version.

---

## 2. Findings in depth

### 2.1 How the trick works and where it stops

Aere's capture page (`AereKeyboard/WebViewDictationEngine.swift`) does three things:
- It loads inline HTML with an `https://*.example` base URL, for a secure context.
- It grants `requestMediaCapturePermissionFor`.
- It lets WebKit's out-of-process GPU/media service open the mic.

On iOS 27, WebKit's helpers are ExtensionKit extensions. In the simulator runtime, `WebContentExtension.appex` has `EXExtensionPointIdentifier = com.apple.web-browser-engine.webcontent` [Spike]. The keyboard is the WebKit "UI process", so three things follow:

| Work | Where it runs | Consequence for a keyboard |
|---|---|---|
| JS, WASM, DOM, layout, IndexedDB/OPFS logic | WebContent process | Doesn't count against the keyboard's jetsam budget. WebContent has its own limit (ActiveHard 2048 MB reported on iPhone 17 Pro / iOS 26.x) [Community, forum 823061]. The limit **when the host is an extension** is not documented [Test]. |
| Mic/camera capture, media decode, WebGL/WebGPU, canvas | GPU process | Capture is checked against the **UI process's** privacy permission (Aere's mic). Mic works, because audio is allowed for a non-frontmost process. The camera very likely doesn't (§2.3). |
| HTTP, WebSocket, WebRTC sockets | Networking process | On a device, the extension's sandbox should still deny networking without Full Access [Doc, archived keyboard guide: the default sandbox "disallows access to the network"]. Whether the separate Networking process inherits that denial is **unverified** [Test]. Do **not** use it to get network without Full Access: 4.4.1 says the keyboard must "remain functional without full network access", and Apple promises users that keystrokes can't leave the device without Full Access. That's a 5.1.1 trust violation. |
| Permission prompts (location, the paste callout, the share sheet) | The keyboard process, drawn in the keyboard window, attributed to the containing app | No new permission comes through WebKit. |

Measured in the spike (simulator, `phys_footprint` of the keyboard):
- Empty keyboard: 12–14 MB.
- `WKWebView` created: +3.6 MB.
- Probe page loaded and run: about 20–22 MB.
- giphy.com search page: about 25 MB, while the WebContent process's RSS was 534 MB on the Mac.
- `WebAssembly.Memory` of 1.07 GB, every page touched: the keyboard stayed at **19.3 MB**, and WebContent's RSS was **1.25 GB** [Spike].

### 2.2 JavaScript API surface inside a keyboard's WKWebView (iOS 27.3 simulator)

Collected by the probe page with `typeof`, `permissions.query` and calls. "Gesture" means the call was started with `evaluateJavaScript` from Swift, which WebKit treats as a user gesture [Spike].

| API | Result in keyboard web view [Spike] | Device expectation / notes |
|---|---|---|
| `getUserMedia({audio})` | OK (mock audio device) | Works on a device with Full Access; Aere ships it. |
| `getUserMedia({video})` | OK (mock video device, 640×480) | **Likely blocked or interrupted on a device**: the camera belongs to the foreground app, and DTS says the camera isn't available in at least the SSO extension type, where a WKWebView webcam page failed too [DTS 768456]. Device spike. |
| `enumerateDevices` | `audioinput`, `videoinput` (no labels) | — |
| `MediaRecorder` | `audio/mp4`, `audio/webm;codecs=opus`, `video/mp4` all supported | Opus/AAC encoding happens out of process, so compressed audio can go to a cloud ASR at about 1/10 the bytes. |
| WebCodecs | `VideoEncoder` H.264 supported, `AudioDecoder` Opus supported, `ImageDecoder` present | — |
| `AudioWorkletNode` | present | A better capture path than the deprecated `ScriptProcessorNode` Aere uses [Test: needs latency comparison]. |
| `RTCPeerConnection` | Loopback data channel OK; ICE gathered `host` and `srflx` (Google STUN) | Cloud ASR over WebRTC; phone↔desktop link. Needs Full Access on a device. |
| `WebSocket` | Opened `wss://echo.websocket.org` | Same. `WebTransport` is defined too. |
| `fetch` cross-origin | Fails without CORS (normal web rules); `no-cors` reaches the network | Cloud calls need CORS on Aere's server, or native `URLSession`. |
| WebAuthn (`navigator.credentials`, `PublicKeyCredential`) | Present. `getClientCapabilities()` claims passkey, hybrid, PRF and conditional support. `isUserVerifyingPlatformAuthenticatorAvailable()` = **false**. `get()`/`create()` with RP `probe.example` → `NotAllowedError: The document is not focused`; after `webView.becomeFirstResponder()` (returned true; `document.hasFocus()` = true) → generic `NotAllowedError` | Gate: the browser entitlement, or the RP ID in `webcredentials` associated domains [Community: WebKit bug 250912; DTS 714785; forum 837755]. See §2.4. |
| `navigator.geolocation` | **OK**, after the new iOS 27 `WKUIDelegate.webView(_:requestGeolocationPermissionFor:initiatedBy:)` [Doc: header, `API_AVAILABLE(ios(27.0))`] **and** the containing app's CoreLocation prompt, shown over the keyboard | Location is a Full Access capability [Doc]. Adds nothing over native `CLLocationManager`. |
| `speechSynthesis` | 68 voices; `speak()` ran to `end` | Runs AVSpeechSynthesizer in the keyboard process. Native `AVSpeechSynthesizer` also spoke from the keyboard (`isSpeaking=true`) [Spike]. |
| `webkitSpeechRecognition` | `start()` fired `onstart` | WebKit drives `SFSpeechRecognizer` from the UI process (the keyboard). **Not a loophole**, and worse than Aere's SpeechAnalyzer/Parakeet. |
| `navigator.gpu` (WebGPU) | Present, but `requestAdapter()` → **null** | The simulator has no WebGPU. Whether WKWebView exposes it on a device on iOS 26/27 is undocumented [Community, forums 770862/781602]. WebGPU stability fixes landed in 26.4 [Community, WebKit 301627]. Device spike. |
| WebGL2 | OK, "Apple GPU", max texture 8192 | GPU work runs in the GPU process. |
| WebAssembly | OK; SIMD = true; shared memory constructs; 1 GB heap allocated and touched | `SharedArrayBuffer` is **undefined** (`crossOriginIsolated` = false). Threads need COOP/COEP headers, which a custom `WKURLSchemeHandler` can serve [Test]. |
| `navigator.ml` (WebNN), `Translator`, `LanguageDetector`, `Summarizer`, `LanguageModel` (Chrome built-in AI) | absent | No on-device AI via the web; use native Foundation Models / Translation. |
| `BarcodeDetector`, `TextDetector`, `FaceDetector` | absent | Use VisionKit `ImageAnalyzer` natively (§2.3). |
| IndexedDB, Cache API, OPFS (`storage.getDirectory`) | All OK; `storage.estimate()` quota **10.31 GB** (simulator) | Big model weights can live in web storage, in the extension's WebKit data store. The quota is a fraction of the disk. |
| `navigator.serviceWorker` | **undefined** | WKWebView needs App-Bound Domains for service workers [Doc]. No offline PWA caching through a service worker. |
| `Notification`, `PushManager` | absent | No web push in WKWebView. |
| `navigator.clipboard.writeText` | OK (gesture) | Needs Full Access on a device (pasteboard) [Doc]. |
| `navigator.clipboard.readText` | Own content: OK. **Foreign content** (set with `simctl pbcopy`): WebKit drew its **"Paste" callout inside the keyboard**, and WebContent waited for the tap | Same user tap as `UIPasteControl`; no advantage over native. |
| `navigator.share` | Showed the **system share sheet** inside the keyboard window (Reminders, More, Copy, Save to Files) | Same as `UIActivityViewController` (§2.6). |
| `window.open` / `target=_blank` | `createWebViewWith` called; returns `null` if the delegate returns nil | Harmless if the delegate refuses. |
| Link taps (`click()` under a gesture) | `tel:`, `sms:`, `shortcuts://`, `app-settings:` → `NSURLErrorDomain -1002 unsupported URL`, nothing opened. **`https://maps.apple.com/?q=…` → Maps app opened** (status bar showed "◀ ProbeHost") | Universal links fire from a keyboard web view. 4.4.1 forbids launching other apps; see §2.5. |
| `wakeLock.request('screen')` | OK | Could keep the screen on during long dictation. Low value. |
| `DeviceMotionEvent.requestPermission` | `WKUIDelegate` motion callback → granted | Motion is available natively too. Low value. |
| `navigator.getGamepads`, `mediaSession`, PiP | present | No keyboard use. |
| Bluetooth, NFC (`NDEFReader`), USB, HID, Serial, MIDI, XR, Contacts Picker, `showOpenFilePicker`, `EyeDropper`, `EditContext`, `navigator.virtualKeyboard`, `vibrate` | absent | Dead ends. |
| `<input type=file>` | present (no `runOpenPanel` delegate means "Safari behaviour") | Would show the system photo/file menu inside the keyboard [Test]. Native PHPicker is simpler. |
| `ApplePaySession` / `PaymentRequest` | `canMakePayments()` = true; `PaymentRequest.canMakePayment()` = true; `show()` → `AbortError` | **Don't build.** Apple Pay in WKWebView is disabled when the app injects scripts [Doc], and it needs a merchant. Paying from a keyboard raises 4.4.1/3.1 and user-trust problems. |
| `navigator.userAgent` | `iPhone OS 18_7 … Mobile/15E148` (frozen) | — |

### 2.3 Camera, "Scan to field", and image work

What the spike showed:
- **`DataScannerViewController.isSupported`** = false in the simulator (no camera). `UIImagePickerController.isSourceTypeAvailable(.camera)` = true in the simulator; whether it presents a working camera inside a keyboard on a device is **unknown** [Spike / Test].
- **`captureTextFromCamera` (Live Text from camera)** on a `UITextField` the keyboard owns:
  - `canPerformAction` = true, and the field became first responder.
  - That focus change made iOS **swap Aere out for Apple's keyboard**, because a keyboard can't type into its own fields.
  - No camera UI appeared in the simulator [Spike].
  - A keyboard can't make the *host's* field run Scan Text either; that's the host edit menu's AutoFill › Scan Text [Doc, earlier report].
- **Camera through WebKit** (`getUserMedia({video})`): on iPhone, camera capture is reserved for the foreground app's scene. A keyboard is a separate process. DTS: "It is expected that the camera is not available in an SSO Extension", and a WKWebView webcam page also failed there [DTS 768456]. Expect the track to be interrupted or denied [Test: 15-minute device spike].
- **What works: photo → text, all out of process.**
  - `PHPickerViewController` presented at 402×420 inside the keyboard with **no Photos permission**. The banner read "Private Access to Photos … 'ProbeKB' can only access the items you select" [Spike].
  - VisionKit **`ImageAnalyzer`** (`.text`, `.machineReadableCode`) read "CALL 555 0199 TODAY" from a rendered image. The keyboard footprint went from 14.2 to 15.6 MB [Spike].
  - Vision's `VNRecognizeTextRequest` in-process read its test image but pushed the footprint from 16 to **158 MB**. The new `RecognizeDocumentsRequest` also worked, and left the keyboard at 91 MB [Spike]. On a device Vision uses the ANE, and the in-process numbers will differ, but **ImageAnalyzer is the safe route**.
  - The user takes a screenshot or photo in the Camera app first, then picks it in the keyboard.
- **Images can't be inserted.** `insertText` takes a `String`. The only route is the pasteboard. `UIPasteboard.general.image = …` set `hasImages = true` [Spike], and it needs Full Access on a device. Then a "Copied, touch and hold › Paste" hint. This is the Gboard GIF flow [Community].

### 2.4 WebAuthn and passkeys (WebKit mechanics only; the passkey agent covers the rest)

- `navigator.credentials` is fully present in the keyboard's web view [Spike].
- **Gate 1, focus.** WebAuthn needs a focused document. The keyboard's web view isn't focused while the host field is. `webView.becomeFirstResponder()` returned true (`isFirstResponder` read false a moment later), and `document.hasFocus()` became true. Only then did the call get past the focus check [Spike].
  - Side effect to verify on a device: does focusing a web view inside the keyboard steal the host's text input? [Test]
- **Gate 2, entitlement.** WebKit only allows WebAuthn in WKWebView when one of these holds:
  - the app is an entitled browser (`com.apple.developer.web-browser`, with passkeys via the browser public-key-credential entitlement); or
  - the RP ID is in the app's **`webcredentials:` associated domains**.
  - Otherwise: early `NotAllowedError` [Community: WebKit bug 250912; Apple forums 714785, 837755, 829169].
  - Aere is not a browser, and Apple only grants the browser entitlement to real default-browser candidates.
- **Conclusion:**
  - The keyboard web view **cannot** create or use passkeys for the site the user is on.
  - It *might* do passkey sign-in to **Aere's own server** (`webcredentials:aere.sanskar.dev` on the keyboard target), in a web view or natively with `ASAuthorizationPlatformPublicKeyCredentialProvider`. That's useful only if Aere has accounts (cloud features).
  - The earlier spike's `ASAuthorizationController` error 1004 came from ad-hoc signing [Spike, earlier report]. Device spike [Test].
- **`ASWebAuthenticationSession` works from the keyboard** [Spike]. It showed the system alert "'ProbeHost' Wants to Use 'www.apple.com' to Sign In". It shares Safari's cookies unless `prefersEphemeralWebBrowserSession` [Doc]. That's the right tool for **OAuth sign-in to an Aere account or a cloud provider** without leaving the keyboard.

### 2.5 Leaving the keyboard: links, universal links, openURL (guideline 4.4.1)

Guideline 4.4.1 (re-read today): keyboards "must not: Launch other apps besides Settings", and must "Remain functional without full network access and without requiring full access" [Doc].

| Route | Result | Verdict |
|---|---|---|
| `extensionContext.open(_:)` | `false` for both `https://maps.apple.com` and the container app's own scheme [Spike] | Doesn't work for keyboards. |
| Responder chain → `UIApplication.open` | `true`, container app scheme [Spike, simulator, Full Access off] | DTS: launching the **containing app** this way is allowed (App Review confirmed, Jan 2026). On iOS 26+ it **fails without Full Access** (`_LSIsRequestAllowed`, -54) [DTS 812091, 858612]. Aere can use it for "Open Aere" flows. |
| WKWebView link to a custom scheme (`tel:`, `sms:`, `shortcuts:`, `app-settings:`) | "unsupported URL", nothing opens [Spike] | Safe. |
| WKWebView link to a **universal link** (`https://maps.apple.com`) | **Opened Maps** [Spike, simulator, Full Access off] | **Rejection risk.** On a device the LaunchServices check may block it without Full Access [Test], but with Full Access it likely goes through. In every visible web panel, `decidePolicyFor` must return `.cancel` for `.linkActivated` navigations off the panel's origin. Then handle the URL yourself: `insertText(url)`, or open in `SFSafariViewController` inside the keyboard. The public `WKNavigationActionPolicy` has no "allow without app link" case [Doc: header]. |
| `SFSafariViewController` presented by the keyboard | Rendered apple.com inside the keyboard window [Spike] | Safe in-keyboard browsing (separate cookie jar since iOS 11 [Doc]). Its "Open in Safari" button would launch Safari [Test: may count against 4.4.1]. Prefer a plain WKWebView with link capture. |

### 2.6 Out-of-process sheets presented by the keyboard

All presented inside the keyboard window (402 pt wide; 420 pt tall in the spike), simulator, Full Access off [Spike]:

| Sheet | Result | Use |
|---|---|---|
| `PHPickerViewController` | Works, no permission | Scan text from a photo (§2.3); "send a photo" via pasteboard. |
| `SFSafariViewController` | Works | In-keyboard browsing. |
| `ASWebAuthenticationSession` | Works (system consent alert) | OAuth for Aere/cloud accounts. |
| `QLPreviewController` | Works (+6 MB) | Preview files. Low value. |
| SwiftUI `.translationPresentation` | Works. It showed the "content will be sent to Apple … translate offline in Settings" consent | Translate the selection with Replace. The earlier report's open question is now answered: **it presents in a keyboard** [Spike]. `TranslationSession` direct and `LanguageAvailability` said "unsupported" for es→en in the simulator (no assets). Device check. |
| `UIActivityViewController` / `navigator.share` | Works; lists share/action extensions | "Share-sheet bridge" (below). |
| `CNContactPickerViewController`, `UIDocumentPickerViewController` | Works (earlier report) | — |
| `EKEventEditViewController` | **`NS_EXTENSION_UNAVAILABLE_IOS("EventKitUI is not supported in extensions")`** [Doc, header] | Dead end. |
| `ImagePlaygroundViewController` | `isAvailable = false` (simulator) | Device check. The output is an image, so it could only go through the pasteboard. |
| `LAContext` | `canEvaluatePolicy` → "No identities are enrolled" in the simulator; API callable | Face ID for a "locked snippets" vault [Test]. |

**Share-sheet bridge to other apps' action extensions [Community + Test].**
- Bitwarden's current native iOS app (`bitwarden/ios`) still ships `BitwardenActionExtension`. Its activation rule accepts `org.appextension.find-login-action` (the old 1Password App Extension protocol), and it returns username/password to the caller (`ActionExtensionHelper.swift`, `Constants.swift`). 1Password dropped this API [Community: GitHub repos].
- So a keyboard could, in principle:
  1. present `UIActivityViewController` with an `NSItemProvider` of type `org.appextension.find-login-action`, holding `{url_string: "<domain>"}`;
  2. let the user pick Bitwarden;
  3. receive the login in `completionWithItemsHandler`.
- **But:**
  - the keyboard doesn't know the host's domain;
  - password fields swap to Apple's keyboard, so it could only type the username, or copy the password;
  - the keyboard would hold the user's password in its process.
- The system edit menu's **AutoFill › Passwords** (earlier report) does this better. Low value, Medium review risk (5.1.1 sensitive data). Not recommended.
- **Shortcuts from the share sheet:** a user's share-sheet shortcut could return output ("Stop and Output") to the caller [Test]. That would let power users wire any Shortcut action into the keyboard, for example "insert my next meeting" or "insert current address". Device spike. Review risk Medium (could read as launching Shortcuts).

### 2.7 Other out-of-process system services callable from the keyboard [Spike, simulator]

| Service | Result | Note |
|---|---|---|
| Foundation Models | `availability = available` (even in the simulator) | Already shipped. Out of process per DTS [earlier report]. |
| SpeechAnalyzer / `SpeechTranscriber` | `isAvailable = false`, 0 locales (simulator) | Known simulator limitation. |
| Translation (`TranslationSession`) | `unsupportedLanguagePairing` (no assets in the simulator); the sheet works | Device check. |
| VisionKit `ImageAnalyzer` | **Works, +1.4 MB** | The out-of-process OCR/QR engine. |
| Vision (`VNRecognizeTextRequest`, `RecognizeDocumentsRequest`) | Works, **in-process, +75–142 MB** (simulator) | Risky in a keyboard. |
| SoundAnalysis | 303 built-in classes | E.g. "music playing, pause dictation". Low value. |
| NaturalLanguage `NLEmbedding` | word + sentence embeddings for English load | Semantic snippet search, emoji search. |
| Core ML compute devices | GPU + CPU listed (the simulator has no ANE) | Parakeet already uses the ANE on a device. |
| `AVSpeechSynthesizer` | Speaks from the keyboard | "Read selection aloud" / proofreading by ear. |

### 2.8 Cloud through the web view (owner's scope update)

- **Why the web view and not `URLSession`?** With Full Access, the keyboard can already use `URLSession` and `URLSessionWebSocketTask` natively.
  - The web view adds media plumbing for free: WebRTC (Opus, echo cancellation, jitter buffer, congestion control) and `MediaRecorder` (Opus/AAC).
  - It also keeps the audio path in the GPU/WebContent processes, so 16 kHz PCM never crosses into the keyboard.
- **Streaming cloud ASR.**
  - The page already holds the `MediaStream`. It can open a WebSocket to Deepgram, AssemblyAI or ElevenLabs (all browser-documented), or connect to OpenAI's Realtime transcription over **WebRTC with an ephemeral key** [Community, vendor docs].
  - Partial transcripts come back over the socket or data channel to `postMessage` → the dictation bar.
  - Needs: Full Access (already required for dictation), an **Aere token server** (never ship API keys in the binary), opt-in, and a 5.1.2(i) disclosure: "clearly disclose where personal data will be shared with third parties, including with third-party AI, and obtain explicit permission" [Doc].
  - Cost: per-minute vendor pricing, not checked this pass (the cloud-ASR agent should own the numbers).
  - Latency: a few hundred ms to partials is typical for these services [Test]. Value: noisy rooms, accents, languages Parakeet lacks.
- **Desktop ↔ phone link.**
  - A WebRTC data channel between the keyboard's hidden web view and a page on the user's Mac, with signaling through an Aere server.
  - Uses: type or dictate on the Mac and have it land in the iPhone's focused field via `insertText`; or send the iPhone's field contents to the Mac.
  - Works only while the keyboard is up.
  - Review risk: 4.4.1 "collect user activity only to enhance the functionality of the keyboard" (fine, if user-initiated and end-to-end).
- **Web panels backed by online services:** GIF/sticker search (GIPHY; Klipy; Tenor's API is dead since 2026-06-30 [Community]), web search with "insert link", dictionary, maps-link lookup. All need Full Access and link capture (§2.5).
  - GIFs: 4.4.1 says keyboards must "Follow Sticker guidelines if the keyboard includes images", so content rating filters are needed (GIPHY `rating=pg-13` or lower).
- **Mini apps inside the keyboard** (third-party HTML5): allowed under 4.7, but 4.7.1–4.7.5 apply:
  - a content filter and a report button;
  - a public index with universal links;
  - age gating;
  - **4.7.2: no exposing native APIs to the mini app without Apple's permission**, so no `insertText` bridge for third-party code.
  - High effort and high review risk. First-party panels (Aere's own HTML) are just UI, not 4.7.

### 2.9 "Escape jetsam" with WebAssembly or WebGPU compute

- **What's proven:** a 1 GB WASM heap in WebContent while the keyboard stays near 19 MB [Spike].
- **What isn't:**
  - WebContent's jetsam limit and priority when its host is a keyboard extension;
  - whether WebKit attributes WebContent memory to the extension.
  - Reported WebContent ActiveHard on iPhone 17 Pro is 2048 MB, and "iPhones do indeed have stricter jetsam limits than iPads" [DTS-ish Frameworks Engineer, forum 823061].
- **The practical shape:** a bundled JS/WASM runtime (ONNX Runtime Web, or a hand-written WASM LSTM/transformer) in a hidden page. Weights are stored in IndexedDB/OPFS, or pushed in with the new iOS 27 `WKUserContentController.addBuffer(_:name:contentWorld:)` [Doc: header].
  - The keyboard posts the context and gets the top-k back by `postMessage`.
  - Round trip about 1–3 ms of IPC plus inference [Test].
  - CPU only unless WebGPU shows up on the device. **No ANE access from the web.**
- **Use cases:**
  - A **bigger next-word / rescoring model** to close the top-3 gap (35.7% vs Apple's 45.4%) without spending the 18.5 MB model-plus-LM budget in the keyboard.
  - A bigger spoken-symbol or cleanup model when Foundation Models is unavailable.
  - An LLM over WebGPU only if the device spike shows `navigator.gpu` in WKWebView, plus acceptable heat and latency. Foundation Models is already out of process and free, so a WebGPU LLM only makes sense for a custom model.
- **2.5.2:** ship the JS/WASM in the bundle. Downloading **weights** (data) is fine; downloading **code** that changes features is not [Doc].

---

## 3. Candidate list

| Idea | How it works (the API/trick) | Full Access? | App Review risk | Device-only? | Effort | User value (1-5) | Evidence | Spike needed? |
|---|---|---|---|---|---|---|---|---|
| **Scan text from a photo into the field** | `PHPickerViewController` (out of process, no permission) → VisionKit `ImageAnalyzer` (out of process, +1.4 MB) → pick lines → `insertText`. Also reads QR/barcodes. Keyboard raised to about 420 pt while the picker is up. | No (picker and analyzer) [Test on device] | Low | No (works in sim) | M | 4 | [Spike] | Device: memory and analyzer on ANE |
| **Cloud streaming dictation** (opt-in "Cloud accuracy") | Hidden web view: `MediaStream` → WebSocket (Deepgram/AssemblyAI) or WebRTC (OpenAI Realtime, ephemeral key) → partials via `postMessage`. Aere server mints short-lived tokens. | Yes | Med (5.1.2(i) third-party AI consent; 4.4.1 "collect user activity only to enhance") | Yes | M | 4 | [Spike] (WebSocket/WebRTC run), [Community] | Device: latency, Full Access off behaviour |
| **Bigger next-word model out of process** | ONNX Runtime Web / custom WASM in a hidden page; weights in OPFS/IndexedDB or `addBuffer` (iOS 27); keyboard sends context, gets top-k | No (local page, local weights) | Low (code bundled; 2.5.2 OK) | Yes (jetsam behaviour) | L | 4 | [Spike] 1 GB WASM out of process; [Test] for device limits | **Yes**: WebContent jetsam limit under a keyboard host; IPC latency |
| **GIF / sticker search panel** (Gboard-style) | Visible WKWebView or native grid over GIPHY/Klipy API; tap → `UIPasteboard` (GIF data) + "Paste" coach | Yes (network + pasteboard) | Med (4.4.1 sticker guidelines → rating filter; link capture mandatory) | No | M | 3 | [Spike] giphy.com rendered in keyboard at ~25 MB; [Community] Tenor dead | Device: paste of animated GIF in Messages |
| **Web search / mini-browser panel → insert link** | WKWebView in the keyboard; `decidePolicyFor` cancels off-origin `.linkActivated` and offers "Insert link" / "Copy"; or `SFSafariViewController` | Yes | Med (4.4.1 if any link escapes; must capture) | No | M | 3 | [Spike] universal link escaped to Maps without capture | No |
| **Translate selection with system sheet** | SwiftUI `.translationPresentation(isPresented:text:replacementAction:)` hosted in the keyboard; Replace → delete selection + `insertText` | Probably no [Test] | Low | Yes (assets) | M | 4 | [Spike] sheet presented | Device: `replacementAction`, offline assets |
| **Sign in to Aere / cloud provider inside the keyboard** | `ASWebAuthenticationSession` (Safari cookies) for OAuth; optional passkey for Aere's own RP via `webcredentials:` associated domain | Yes (network) | Low | Yes | S | 2 (enabler for cloud) | [Spike] consent alert shown | Device: associated-domain passkey in extension |
| **Desktop ↔ iPhone typing link** | WebRTC data channel between keyboard's hidden web view and an Aere web page on the Mac; signaling via Aere server; text → `insertText` | Yes | Med (4.4.1 data collection; must be user-initiated, E2E) | Yes | L | 2 | [Spike] data channel + STUN work | Yes |
| **Read aloud** (proofread by ear) | `AVSpeechSynthesizer` on `selectedText` / sentence | No [Test] | Low | No | S | 2 | [Spike] spoke from keyboard | Device: audio while host plays media |
| **Opus/AAC compression before upload** | `MediaRecorder` in the capture page (out of process) for any cloud ASR / Whisper batch | Yes | Low | No | S | 2 | [Spike] types supported | No |
| **AudioWorklet capture** | Replace `ScriptProcessorNode` with `AudioWorkletNode` in the capture page | Same as today | Low | Yes | S | 2 (robustness) | [Spike] present | Device: latency and stalls |
| **Share-sheet shortcuts as keyboard actions** | `UIActivityViewController` → user's Shortcuts with "Stop and Output" returning text in `completionWithItemsHandler` | No [Test] | Med (4.4.1 if it opens Shortcuts app) | Yes | S | 2 | [Test] | Yes |
| **Insert photo via pasteboard** | PHPicker → `UIPasteboard.general.image` → "Paste" coach | Yes | Low | No | S | 2 | [Spike] | No |
| **Face ID-locked snippets vault** | `LAContext.evaluatePolicy` from the keyboard | No [Test] | Low | Yes | S | 2 | [Spike] API callable | Device |
| **Open Aere app from keyboard** (settings, model download, account) | Responder chain `UIApplication.open(aere://…)` | Yes (iOS 26+) | Low (DTS: container app allowed) | Yes | S | 3 | [DTS] 812091, [Spike] | No |
| Bitwarden find-login bridge | `UIActivityViewController` + `org.appextension.find-login-action` item | No | Med (5.1.1 handling passwords; poor UX) | Yes | M | 1 | [Community] Bitwarden source | Not recommended |
| WebGPU LLM out of process | `navigator.gpu` + WebLLM in hidden page | Network for weights | Low–Med | Yes | L | 2 | [Spike] adapter null in sim; [Community] unclear in WKWebView | **Yes** before any design |

---

## 4. Dead ends (don't retry)

| Idea | Why not |
|---|---|
| Network without Full Access through WebKit's Networking process | Even if the process boundary let it through on a device [Test], it breaks Apple's promise that keystrokes can't leave the device without Full Access. 4.4.1 / 5.1.1 rejection or removal risk. Simulator results don't count (no sandbox). |
| Passkeys or WebAuthn **for the host app's site** from the keyboard's web view | WebKit gates on the browser entitlement or the RP being in Aere's `webcredentials` domains [Community: WebKit 250912]; the focus gate blocks it first [Spike]. |
| Live camera / "Scan Text" from camera in the keyboard | `captureTextFromCamera` on a keyboard-owned field swaps Aere out for Apple's keyboard [Spike]. The camera is reserved for the foreground app; DTS says the camera is unavailable in extensions like SSO, where WKWebView webcam also failed [DTS]. Only a device spike could revive `getUserMedia({video})`; low odds. |
| `DataScannerViewController` in the keyboard | Needs the live camera (above); `isSupported = false` in sim. |
| `extensionContext.open` | Returns false for keyboards [Spike]. Use the responder chain for the container app only. |
| Launching other apps via universal links, `tel:`/`sms:` | Custom schemes don't fire from WKWebView [Spike]; universal links do, and that is exactly what 4.4.1 bans. |
| EventKitUI (`EKEventEditViewController`) | `NS_EXTENSION_UNAVAILABLE_IOS` [Doc]. |
| Web Speech recognition as a mic or model loophole | Runs `SFSpeechRecognizer` in the keyboard process; no gain over SpeechAnalyzer/Parakeet. |
| WebNN, Chrome built-in AI (`Translator`, `LanguageModel`, `Summarizer`), Shape Detection (`BarcodeDetector`, `TextDetector`) | Not in WebKit [Spike]. Use Foundation Models, Translation, ImageAnalyzer. |
| Service workers, Web Push, Notifications | `navigator.serviceWorker` undefined without App-Bound Domains; `Notification`/`PushManager` absent [Spike]. |
| Web Bluetooth, NFC, USB, HID, Serial, MIDI, WebXR, File System Access pickers, Contacts Picker | Absent [Spike]. |
| Apple Pay / `PaymentRequest` from the keyboard | `show()` aborts [Spike]; Apple Pay is disabled in WKWebView with injected scripts [Doc]; merchant setup; paying from a keyboard is a trust and 4.4.1/3.1 problem. **Financial risk: do not build.** |
| Clipboard read without a prompt via `navigator.clipboard` | Foreign content shows WebKit's Paste callout and blocks until tapped [Spike]; no better than `UIPasteControl`. |
| Third-party mini apps with an `insertText` bridge | 4.7.2 forbids exposing native APIs to mini apps without Apple's permission [Doc]. |
| Tenor GIF API | Shut down for third parties on 2026-06-30 [Community]. |

---

## 5. Open questions for the owner

1. **Cloud dictation:** which vendor? Deepgram, AssemblyAI, OpenAI Realtime, or Groq Whisper (batch only).
   - Is it OK to run a small Aere token server (Cloudflare Worker or similar) so keys never ship in the app?
   - Per-minute cost: absorb it, or charge?
2. **GIFs and stickers:** they need Full Access, the pasteboard, a third-party API (GIPHY needs attribution and a rating filter), and a paste step. Worth it, given Gboard does the same and it's popular?
3. **"Scan text from a photo"** is the cleanest new feature and needs no permission. Should it go in the ••• menu, and as a chip on number/address fields?
4. **Bigger next-word model in a hidden web view:** worth a 1-day device spike to measure WebContent's limit under a keyboard host, and IPC latency, before committing?
5. Are Aere accounts (passkey or OAuth) wanted at all? They're only needed for cloud features and the desktop link.
6. **Device spikes** needed on the owner's iPhone (about half a day in total; one test build):
   - (a) Full Access off: WKWebView `fetch`/WebSocket, universal-link tap, `navigator.clipboard.readText`;
   - (b) `getUserMedia({video})` and `UIImagePickerController(.camera)` in the keyboard;
   - (c) `navigator.gpu` adapter in WKWebView;
   - (d) a 1–2 GB WASM heap with the keyboard up: does WebContent get killed, and does the keyboard?
   - (e) ImageAnalyzer and PHPicker footprint and latency;
   - (f) `.translationPresentation` replace;
   - (g) OpenAI Realtime / Deepgram from the hidden page with Full Access.

---

## 6. Spike notes (throwaway)

- **Code:** `/tmp/aere-capabilities/02-webview-and-xpc-workarounds/`.
  - A host app plus a keyboard extension (`KB/KeyboardViewController.swift`, `KB/probe.html`), built with `swiftc -application-extension` against the iOS 27.3 simulator SDK and ad-hoc signed. No Aere sources were used or changed.
  - Screenshots are in `out/`.
- **Simulator:** a dedicated iPhone 17 Pro / iOS 27.3 (`cap02-webview-probe`), keyboard clicks muted. It was **deleted** afterwards.
  - The probe keyboard was put first in `AppleKeyboards`. **Full Access was off throughout**, and the simulator didn't enforce it.
- **Driving it:**
  - The host app put `AUTO:<cmd;cmd…>` in its text view at launch. The keyboard read it from `documentContextBeforeInput` and ran the commands 4 s apart.
  - JS commands went through `evaluateJavaScript`, which WebKit treats as a user gesture.
  - Results went to a file in the extension's tmp directory and to os_log. Memory is `task_vm_info.phys_footprint`, plus host `ps` RSS for the WebKit processes.
  - No simulator tap access was granted. So system alerts couldn't be dismissed, and these weren't tested: picking a photo, completing the share sheet, and tapping the Paste callout.
- **Notable raw results:**
  - Keyboard 12–14 MB empty → +3.6 MB WKWebView → about 22 MB with the probe page.
  - 1.07 GB WASM: keyboard 19.3 MB, WebContent RSS 1.25 GB.
  - giphy.com: keyboard about 25 MB.
  - Vision OCR: 16 → 158 MB. ImageAnalyzer: 14.2 → 15.6 MB.
  - Maps launched from a link tap.
  - WebAuthn: "document is not focused", then `NotAllowedError`.
  - The geolocation prompt was attributed to the containing app.

---

## 7. Sources

- App Review Guidelines 4.4.1, 4.7–4.7.5, 2.5.2, 2.5.6, 5.1.2(i) (fetched 2026-11-26): https://developer.apple.com/app-store/review/guidelines/
- Custom keyboard guide (sandbox default disallows network; Full Access): https://developer.apple.com/library/archive/documentation/General/Conceptual/ExtensibilityPG/CustomKeyboard.html
- iOS 27.3 SDK headers:
  - `WebKit/WKUIDelegate.h`: `requestGeolocationPermissionForOrigin` iOS 27, `runOpenPanelWithParameters` iOS 18.4;
  - `WKUserContentController.h`: `addBuffer` iOS 27;
  - `EventKitUI` `NS_EXTENSION_UNAVAILABLE_IOS`;
  - `UIAction.h` / `UIResponder.h` `captureTextFromCamera`;
  - `UIApplication.h` `sharedApplication` extension-unavailable.
- Keyboard launching its container app via responder chain; Full Access needed on iOS 26 (DTS, Jan 2026): https://developer.apple.com/forums/thread/812091 ; https://developer.apple.com/forums/thread/858612
- WebAuthn in WKWebView gated on browser entitlement or associated domain: https://bugs.webkit.org/show_bug.cgi?id=250912 ; https://developer.apple.com/forums/thread/714785 ; https://developer.apple.com/forums/thread/837755 ; https://developer.apple.com/forums/thread/829169
- WebGPU in WKWebView (unclear): https://developer.apple.com/forums/thread/770862 ; https://developer.apple.com/forums/thread/781602 ; https://bugs.webkit.org/show_bug.cgi?id=301627 ; https://github.com/gpuweb/gpuweb/wiki/Implementation-Status
- WebContent jetsam (ActiveHard 2048 MB, iPhone 17 Pro): https://developer.apple.com/forums/thread/823061 ; increased-memory entitlement doesn't apply to WebContent: https://developer.apple.com/forums/thread/771787
- Camera not available in an extension type (SSO) and WKWebView webcam failing there (DTS): https://developer.apple.com/forums/thread/768456
- Tenor API shutdown 2026-06-30: https://9to5google.com/2026/06/30/google-tenor-api-gif-updates/ ; https://www.shacknews.com/article/149852/google-tenor-api-service-discontinued-twitter-discord-whatsapp-bluesky ; WhatsApp to GIPHY: https://wabetainfo.com/whatsapp-migrates-users-to-giphy-as-tenor-shuts-down-its-api/
- Gboard iOS GIF flow (copy, then paste): https://9to5google.com/2022/04/22/how-to-use-gboards-gif-keyboard-on-any-phone/
- Bitwarden action extension (find-login-action): https://github.com/bitwarden/ios (`BitwardenActionExtension/Application/Support/Info.plist`, `BitwardenShared/Core/Platform/Utilities/Constants.swift`); 1Password deprecation: https://github.com/agilebits/onepassword-app-extension
- WebLLM on iPhone (older numbers, Safari 18): https://jvoltci.github.io/mosaic/edge-ai/browser/webgpu-webllm
