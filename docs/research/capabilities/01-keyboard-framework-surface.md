# 01: What a third-party iOS keyboard can do (iOS 27.3)

Date: 2026-11-26. SDK: iOS 27.3 (Xcode 27.3 beta, 27C5035i). This report covers a third-party `UIInputViewController` extension, not Apple's keyboard. It builds on `smart-features-and-autofill.md`, `password-manager-sheet-and-chips.md`, `suggestion-bar-chips.md`, `hex-and-on-device-stt.md` and `parakeet-in-keyboard.md`, and doesn't repeat them.

Tags:
- **[Doc]** Apple docs, SDK headers or the App Review Guidelines.
- **[DTS]** an Apple engineer on the forums.
- **[Spike]** verified this pass on an iOS 27.3 simulator with a throwaway keyboard (section 2.9).
- **[Community]** vendors, blogs, other developers.
- **[Test]** plausible but unverified.

The simulator doesn't enforce the keyboard's network or pasteboard sandbox. It has no jetsam limit, no camera, no Neural Engine and no haptics. Any **[Spike]** about those is a code-path check only, and the report says so wherever it matters.

---

## 1. TL;DR

1. **The keyboard API hasn't changed since iOS 18.4.**
   - In the 27.3 headers, `UIInputViewController` is unchanged since iOS 11 [Doc].
   - The `UITextDocumentProxy` methods are unchanged since iOS 13 [Doc].
   - Everything new is a readable trait: `grammarCheckingType` (27), `allowsNumberPadPopover` (26), `conversationContext` (18.4) and the `writingTools*` traits (18) [Doc].
   - There's still no attributed text, image, Genmoji, selection or host-identity API. The proxy is `_UITextDocumentInterface`, which isn't `UITextInput` and implements none of those selectors [Spike].
2. **Permissions granted to the containing app carry over to the keyboard once Full Access is on** [Spike]. That covers Location, Contacts, Calendars and Photos.
   - TCC files every keyboard request under the **containing app's bundle ID**.
   - The usage strings must be in the **app's** Info.plist. A Contacts request from the keyboard with the string only in the extension's plist crashed the keyboard with a TCC "missing usage description" abort [Spike].
   - So **calendar, location and contact chips are buildable**: ask in the app, read in the keyboard.
3. **Face ID works inside the keyboard** [Spike, simulator].
   - `LAContext.evaluatePolicy` showed the system Face ID sheet over the host app and returned success after a simulated match.
   - That makes **Face ID-locked snippets** (personal ID numbers, addresses, account numbers) feasible. Check it on a device.
4. **Notification permission can be requested from the keyboard.**
   - The system alert reads "Aere Would Like to Send You Notifications", because it's attributed to the containing app [Spike].
   - Prompting from a keyboard is unexpected UI, so do it in the app.
5. **Live Activities, BackgroundTasks, NFC and `UIApplication.shared` are dead from a keyboard.**
   - `Activity.request` throws `unsupportedTarget` [Spike].
   - `BGTaskScheduler` says "not available on this platform" [Spike].
   - CoreNFC and `UIApplication.shared` fail to compile in an extension [Spike/Doc].
   - The DTS-blessed workaround, walking the responder chain to `UIApplication.open`, still works. It opened `app-settings:` [Spike]. It needs Full Access on iOS 26+ [DTS], and only Settings or **Aere's own app** may be opened (guideline 4.4.1, DTS).
6. **Conversation context is a dead end for us.**
   - `textDocumentProxy.conversationContext` is nil even when the host set a `UIMessageConversationContext`.
   - The host's `inputDelegate.conversationContext(_:didChange:)` goes to the host-side `_UIKeyboardStateManager` and never reaches the extension [Spike].
   - Smart reply has to use the context we *can* see: `documentContextBefore/AfterInput` (quoted text in mail), the clipboard, or the user's own draft.
7. **Context is a paragraph window, not the document.**
   - In a 9,919-character `UITextView`, the keyboard saw 289 characters before the cursor (the previous paragraph plus the current one) and 210 after (to the end of the paragraph) [Spike].
   - Design every "rewrite" feature around a visible paragraph or a selection.
8. **Private Cloud Compute is reachable from the Foundation Models API in a keyboard, but only with a managed entitlement.**
   - `PrivateCloudComputeLanguageModel` (iOS 27) isn't marked extension-unavailable [Doc]. In the keyboard it reported `.available`, then `respond` **trapped** with "Missing entitlement: com.apple.developer.private-cloud-compute" [Spike].
   - Access is by application through Apple's request form, with a < 2M-download eligibility rule and per-user daily iCloud quotas [Doc].
   - Whether Apple grants the entitlement to a **keyboard extension's App ID** is unknown: apply and ask.
   - The on-device `SystemLanguageModel` answered in the keyboard in 0.9–2.5 s with a +4 MB footprint, Full Access on and off [Spike, simulator].
9. **Memory is better than folklore, but iOS 27 moved the goalposts.**
   - Hex measured a 177 MB keyboard limit on iPhone 17 Pro, iOS 27.2 [Community].
   - The iOS 27 release notes say Neural Engine memory "is now attributed to your app process" and that background Neural Engine access is restricted [Doc].
   - One forum report says Xcode 27-built Core ML apps on iOS 27 now get *jetsam-relevant* footprint growth [Community].
   - Parakeet-in-keyboard rests on the opposite observation (`ledger_tag_neural_nofootprint`). Aere builds with Xcode 27, so **re-measure on a device with an Xcode 27.3 build** before trusting it.
   - Vision text recognition run in process cost **+67 MB** in the keyboard [Spike, simulator CPU]. Don't run OCR in the keyboard.
10. **Cloud is technically open with Full Access.**
    - Without Full Access the sandbox blocks network and App Group writes [Doc].
    - With Full Access, `URLSession` and WebSocket work while the keyboard is up. Background `URLSession` needs the App Group as `sharedContainerIdentifier`, and iOS relaunches the **app**, not the keyboard [Doc/DTS].
    - Review hinges on 4.4.1 ("collect user activity only to enhance the functionality of the user's keyboard") and the new 5.1.2(i) text: "clearly disclose where personal data will be shared with third parties, including with third-party AI, and obtain explicit permission" [Doc].

---

## 2. Findings in depth

### 2.1 `UIInputViewController` and `UITextDocumentProxy`: the complete surface (27.3 headers)

`UIInputViewController` (header copyright 2014–2018; nothing added since iOS 11) [Doc]:

| API | Since | What it enables | Notes |
|---|---|---|---|
| `inputView: UIInputView?` | 8 | The keyboard's root view. `UIInputView.allowsSelfSizing` (iOS 9) lets Auto Layout set the height. | Height is set with a constraint on `view`. A 560 pt keyboard worked in an earlier spike. The default on iPhone 18 Pro is 402×216 pt inside a `_UIHostedWindow` [Spike]. |
| `textDocumentProxy` | 8 | All text I/O (below). | |
| `primaryLanguage` (settable) | 8 | Overrides plist `PrimaryLanguage` at runtime, which affects the system spell checker and dictation language. | Lets one extension switch languages without separate targets [Doc]. It was nil in the spike. |
| `hasDictationKey` | 8 | `true` disables the system mic key under the keyboard (Face ID iPhones). | Aere uses it (`AppGroupConfig.showSystemDictationKey`). |
| `hasFullAccess` | 11 | Gate. | Verified false/true across TCC states [Spike]. |
| `needsInputModeSwitchKey` | 11 | Whether to draw a globe. It's false on Face ID iPhones, where iOS draws the globe in the chin [Doc, Spike]. | |
| `dismissKeyboard()` | 8 | Hides the keyboard. | |
| `advanceToNextInputMode()` | 8 | Next keyboard. You can't target Apple's keyboard. | |
| `handleInputModeList(from:with:)` | 10 | Tap → next, long-press → system list. | |
| `requestSupplementaryLexicon` | 8 | `UILexicon`: unpaired contact first/last names, Text Replacements, common words [Doc]. | Already used. |
| `UITextInputDelegate` methods: `textWill/DidChange`, `selectionWill/DidChange` | 8 | Change notifications. The argument is always nil [Doc]. | |
| `UITextInputDelegate.conversationContext(_:didChange:)` | 18.4 | In theory, thread updates. | **Not forwarded to the extension** [Spike]. |
| `UIResponder`/`UIViewController` | — | `present(_:)` of sheets and pickers, confined to the keyboard window (earlier spike). `UIPasteControl` via `UIPasteConfigurationSupporting` (earlier doc). | |

`UITextDocumentProxy` (`UIKeyInput` + `UITextInputTraits`) [Doc]:

| API | Since | Enables |
|---|---|---|
| `insertText(_:)`, `deleteBackward()`, `hasText` | 8 | Plain `String` only. |
| `documentContextBeforeInput` / `AfterInput` | 8 | A host-defined window. A `UITextView` gives the previous paragraph plus the current one before the cursor, and the rest of the current paragraph after it [Spike, numbers in TL;DR 7]. Other reports: two sentences after a paste; leading spaces in Safari search fields (forum 772158) [Community]. |
| `adjustTextPosition(byCharacterOffset:)` | 8 | Cursor moves. Counts UTF-16 units (CLAUDE.md). After −3000, the window moved (265 before / 218 after) [Spike]. This is the only way to "read further" in a document. |
| `selectedText` | 11 | Read the selection. Keyboards can't create a selection [Doc]. |
| `documentIdentifier` | 11 | A UUID per text session. Use it to reset per-field state. |
| `documentInputMode` | 10 | The language the host stored for the document. It was nil in a plain text view [Spike]. |
| `setMarkedText(_:selectedRange:)`, `unmarkText()` | 13 | Inline composition (CJK-style). Usable for **ghost-text previews** of a suggestion: mark it, then commit or cancel [Test per host]. |
| Traits: `keyboardType`, `returnKeyType`, `keyboardAppearance`, `autocapitalizationType`, `autocorrectionType`, `spellCheckingType`, `smartQuotes/Dashes/InsertDeleteType`, `isSecureTextEntry`, `textContentType`, `passwordRules`, `enablesReturnKeyAutomatically` | 8–12 | Field intent (already used in `FieldContext.swift`). |
| `inlinePredictionType` | 17 | The host's wish for inline predictions. Honour it with the marked-text ghost idea. |
| `mathExpressionCompletionType` | 18 | Whether the host wants math completion. Gate Aere's calculator chip on it. |
| `writingToolsBehavior`, `allowedWritingToolsResultOptions` | 18 | Read only. They were nil in a plain text view [Spike]. |
| `conversationContext` | 18.4 | **nil for third-party keyboards** [Spike ×2]. |
| `allowsNumberPadPopover` | 26 | iPad number-pad popover preference. |
| `grammarCheckingType` | 27 | The host's grammar-checking preference. It returned nil in a plain text view [Spike]. Gate a grammar feature on it. |
| New `UITextContentType`s in 27 | 27 | `cellularIMEI1`, `cellularIMEI2`, `cellularNAL`. Irrelevant. |

Other iOS 26/27 SDK items that matter to a keyboard [Doc, headers]:
- **`UITextChecker.requestGrammarChecking(of:range:waitForAllResults:completionHandler:)` and `ignoreGrammarRange(_:inSentence:)` (iOS 27).** This is the first public grammar API on iOS. It ran in the keyboard but returned 0 results for "She go to school yesterday and buyed a apple." in the simulator [Spike]. That is probably a missing asset or model in the simulator; test on a device.
- **`UIPasteboard` `concealed:` option and `UIPasteboardOptionConcealed` (27.3).** Copies are marked concealed, so they don't show in clipboard history or previews. Use it when the keyboard copies a secret.
- **`UIInputSuggestion` / `UIPhotoSearchSuggestion` (18.4 / 27).** These are host-side delegate callbacks (`textField(_:insertInputSuggestion:)`) driven by the **system** keyboard. A third-party keyboard can't emit them.
- **`UIWritingToolsCoordinator` grammar presentation (27).** Host-side only.

### 2.2 Info.plist keys and entitlements

`NSExtensionAttributes` for `com.apple.keyboard-service` [Doc, "Creating a custom keyboard"]:
- `IsASCIICapable`, `PrefersRightToLeft`, `PrimaryLanguage`, `RequestsOpenAccess`. There are no other documented keyboard keys.
- `NSExtensionPrincipalClass`.
- **`UIDeviceFamily` is required in practice.** Without it, the keyboard was silently left out of `UITextInputMode.activeInputModes`, even though it was registered with PlugInKit and listed in `AppleKeyboards` [Spike].

Usage strings:
- TCC checks the **containing app's** Info.plist for keyboard requests [Spike]. Keep them in the app; a copy in the extension doesn't hurt. Aere puts `NSMicrophoneUsageDescription` in the keyboard plist; it works because the app also has it.

Entitlements an extension can carry (all per App ID, set in the developer portal):
- **App Groups**: needed for shared writes (Full Access).
- **Keychain sharing** (`keychain-access-groups`). Shared items in the app's group are readable from the keyboard [Test: the ad-hoc spike got −34018, missing entitlement, so it's inconclusive]. Community reports say keychain reads in keyboards need Full Access [Community].
- **iCloud / CloudKit / key-value store.** Docs explicitly allow "the keyboard can use iCloud to ensure settings and the autocorrect lexicon are up to date on all devices" with open access [Doc].
- **`com.apple.developer.private-cloud-compute`**: a managed entitlement; see 2.6.
- **Associated domains**: no use. A keyboard can't do passkeys or `ASAuthorization` for the host's domain (earlier doc).
- **Push notifications**: the extension can't register for remote notifications (that needs `UIApplication`). The app receives the push and writes to the App Group.
- **`increased-memory-limit`**: Hex doesn't use it, and it isn't documented for extensions [Community].
- **`com.apple.developer.background-tasks.continued-processing.inference`** (iOS 27): Neural Engine access in the background [Doc]. Whether a visible keyboard counts as "background" is unknown. Hex's Parakeet works on 27.2 without it [Community].

### 2.3 What Full Access unlocks, exactly

From "Configuring open access for a custom keyboard" [Doc]:

| Without Full Access | With Full Access |
|---|---|
| Typing, the common-words lexicon, Text Replacements | All of that |
| Own container only; **read-only** App Group | Read/write App Group shared with the app |
| **"No access to microphone and speaker"** | Mic via the WebKit trick; sounds |
| No network | "Send keystrokes … for server-side processing" |
| No iCloud, Game Center or IAP | iCloud in the keyboard; Game Center and IAP "through the containing app" |
| — | "Location Services and Contacts, with user permission" |
| — | MDM managed-app support |

Observed beyond the doc [Spike, simulator]:
- Calendars and Photos permissions granted to the app also showed as authorized in the keyboard (`EKEventStore` status 3, reading next-7-days events worked; Photos status 3).
- The docs only name Location and Contacts. Calendar access is undocumented but works, so it carries some review exposure.
- iOS 26+: opening URLs (responder chain) requires Full Access [DTS 812091]. In the simulator it worked with Full Access off; the simulator doesn't enforce it.
- Pasteboard and network worked with Full Access off in the simulator. **Don't trust that**: the sandbox isn't enforced there, and the docs and every device report say otherwise.
- Without Full Access, `requestWhenInUseAuthorization` returned "denied" with no prompt, and `requestLocation` failed with `kCLErrorDomain 1`. With Full Access and the app's grant, the keyboard got a location fix [Spike].

### 2.4 Framework by framework

Compile-time (`-application-extension`, 27.3 SDK) [Spike]:
- `UIApplication.shared` fails ("Use view controller based solutions").
- CoreNFC (`NFCNDEFReaderSession`, `NFCNDEFMessage`, all tag sessions) fails.

Other SDK extension-unavailable markers [Doc, grep]:
- `SKOverlay`; `PKPassLibrary` suppression; `INUserContext.becomeCurrent`; the workout intent success codes.
- `EKEventEditViewController` / `EKEventViewController` ("EventKitUI is not supported in extensions"). It still type-checked, so the marker isn't enforced on the class. Don't use it.
- AppIntents `ForegroundContinuableIntent`.
- iOS 27 `NowPlaying.MediaSession`.
- Everything else compiles.

Runtime results in the keyboard [Spike unless tagged otherwise]:

| Framework / call | Result | Verdict for a keyboard |
|---|---|---|
| **AVFoundation capture** | `AVAudioEngine.start` succeeded in the simulator, which doesn't enforce the sandbox. On a device it fails with `'what'` (GEMINI.md, hardware-verified). No camera in the simulator. Camera isn't in the Full Access list [Doc]. | Mic only through the WKWebView trick. **No camera.** |
| **CoreLocation** | Full Access off: denied, no prompt. On, with the app's grant: authorized, fix received. | Yes (FA + app grant). Apple: "Don't use Location Services in the background" [Doc]. |
| **Contacts** | Off: status 0. On, with the grant: authorized; requestAccess ok. | Yes (FA + app grant). |
| **EventKit** | On, with the grant: full access; event query worked. | Yes (FA + app grant), undocumented. EventKitUI is unavailable. |
| **Photos / PHPicker** | Status mirrors the app grant. `PHPickerViewController` compiles; out of process; the window-confined picker was shown in the earlier spike (document/contact pickers). | Picker yes (no permission needed). Library reads need FA + grant. |
| **MusicKit / MediaPlayer** | `MusicAuthorization` .notDetermined; `MPMediaLibrary` 0; `MPNowPlayingInfoCenter` shows only our own info. | Now-playing of other apps: no public route [Test]. |
| **CoreBluetooth** | State 2 (unsupported, simulator); auth 3. | No useful keyboard feature. |
| **NearbyInteraction** | Not probed. | No keyboard use. |
| **CoreMotion** | Not available in the simulator. | Usable on a device [Test]; little value. |
| **HealthKit** | `isHealthDataAvailable` true. Extensions request auth, and the app must implement `handleAuthorizationForExtension` [Doc]. | Possible, no keyboard value. |
| **HomeKit** | Not probed; needs an entitlement. | No. |
| **CoreNFC** | Compile error. | **No.** |
| **LocalAuthentication** | `canEvaluatePolicy(.deviceOwnerAuthentication)` true with FA off. Biometrics usable once enrolled. `evaluatePolicy` showed the **Face ID sheet over the host** and returned success on a simulated match. | **Yes** [Spike, simulator]; verify on a device (where `NSFaceIDUsageDescription` must live, the app or extension plist). |
| **Keychain** | −34018 (ad-hoc build, no `application-identifier`). | Inconclusive; device spike needed. |
| **UserNotifications** | `requestAuthorization` from the keyboard **shows the system alert, attributed to the containing app**. `add` not reached (alert unanswered). | Possible; ask in the app instead. |
| **BackgroundTasks** | "BGTaskScheduler is not available on this platform." | **No.** |
| **ActivityKit** | `areActivitiesEnabled` true; `Activity.request` → `unsupportedTarget`. | **No.** Start Live Activities from the app or by push. |
| **App Intents** | `donate()` → `LNTranscriptErrorDomain 1003`. A swiftc build lacks App Intents metadata, so it's inconclusive. | [Test] in a real Xcode build. Running intents isn't possible: there's no `UIApplication`, and keyboards can't launch Shortcuts (4.4.1). |
| **WidgetKit** | `reloadAllTimelines()` no error; `getCurrentConfigurations` → 0. | Yes: reload Aere's widgets after writing the App Group (FA). |
| **Translation** | `LanguageAvailability` "unsupported" and `TranslationSession(installedSource:target:)` `unsupportedLanguagePairing` in the simulator. | Device spike needed (earlier doc P2-4). |
| **Vision** | `VNRecognizeTextRequest` worked in process. **Footprint 18 → 85 MB** (simulator CPU). | Too heavy for the keyboard. Do OCR in the app or not at all. |
| **VisionKit `DataScannerViewController`** | `isSupported` false (no camera). | No camera in keyboards. |
| **NaturalLanguage** | `NLLanguageRecognizer` ok; `NLEmbedding.wordEmbedding(.english)` loaded, **+5.5 MB**. | Yes; budget the embedding. |
| **Speech** | `SFSpeechRecognizer` available. SpeechAnalyzer is already shipped in Aere's keyboard (out-of-process model). | Yes (shipped). |
| **SoundAnalysis** | Not probed; in-process Core ML. | [Test]; little value. |
| **Foundation Models (on device)** | `.available`. A one-word reply in 2.47 s (FA off, cold) / 0.89 s (FA on, warm). **+4 MB** footprint. One run failed with a SensitiveContentAnalysisML guardrail backend error. | Yes; already shipped. Keep the fallback. |
| **Foundation Models PCC** | `.available` without the entitlement, then **fatal trap** on `respond`: "Missing entitlement". | Only with the managed entitlement (2.6). Wrap it in an entitlement check, because the trap kills the keyboard. |
| **Writing Tools** | No invocation API for a keyboard; traits only. | No. Use FM-based rewrite (shipped pattern). |
| **Image Playground / Genmoji** | The proxy has no `insertAdaptiveImageGlyph`/attributed selectors. Image Playground needs a sheet in the host. | **No insertion.** Copy to pasteboard is the only path. |
| **Haptics** | `CHHapticEngine` error −4815 (no simulator hardware). `UIImpactFeedbackGenerator` silent in the simulator. Community: haptics need FA in keyboards [Community, parity doc]. | Shipped (UIKit generator). Core Haptics patterns [Test] on a device. |
| **Audio playback** | `AudioServicesPlaySystemSound` returned. "No access to … speaker" without FA [Doc]; `playInputClick` is the sanctioned click. | Shipped. Custom sounds need FA. |
| **Metal / GPU** | `MTLCreateSystemDefaultDevice` works. Hex: keyboards get `gpuRole:Background` [Community]. | Light use only (ink and streak views). |
| **Core ML / ANE** | Compute devices list GPU+CPU in the simulator (no ANE). On a device Hex/Aere run Parakeet on the ANE. | Yes, but see 2.5 on iOS 27 attribution. |
| **Accelerate** | In process, pure CPU. | Yes. |
| **Network framework** | `NWPathMonitor` satisfied. | Yes (FA on a device). |
| **MetricKit** | iOS 27: "`MemoryExceptionDiagnostic` are available when your app or app extension is terminated for exceeding its memory limit" [Doc]. | Use it to get real jetsam data from TestFlight users. |

### 2.5 Hardware and resource limits

- **Memory (jetsam, `phys_footprint`).**
  - Unpublished [Doc gap].
  - Measured points:
    - 177 MB on iPhone 17 Pro, iOS 27.2 (Hex, `footprint + os_proc_available_memory`) [Community].
    - "about 60–90 MB depending on the model" (Hex README, older) [Community].
    - 30–48 MB in forum folklore (826851) [Community].
  - Other extension types on iOS 26 report 35–50 MB caps (forums 852862, packet tunnel), so keyboards are treated generously [Community].
  - `os_proc_available_memory()` returns 0 in the simulator [Spike] and can be wrong on iPadOS 26.4 [Community]. Keep the measured limit in the App Group, as Aere does.
- **iOS 27 Neural Engine change** [Doc, release notes]: "The system now restricts background access to the Neural Engine, similar to GPU usage restrictions … Neural Engine memory usage is now attributed to your app process instead of the system, and appears in the Allocations instrument."
  - Forum 839109 reports footprint growth to more than 5 GB and jetsam with Xcode 27-linked Core ML apps on iOS 27 [Community].
  - Hex saw the weights in `ledger_tag_neural_nofootprint` on 27.2 [Community].
  - **Risk:** Aere's Parakeet budget assumes the ANE weights are free. Verify with an Xcode 27.3-built keyboard on the owner's iPhone: footprint, peak and `MemoryExceptionDiagnostic`.
- **Measured costs in the keyboard** [Spike, simulator]:
  - idle probe 9.5 MB;
  - +3 MB UIKit;
  - `NLEmbedding` +5.5 MB;
  - Vision OCR +67 MB;
  - Foundation Models +4 MB.
- **Out of process (escapes the limit):**
  - SpeechAnalyzer models [Doc WWDC25-277].
  - Foundation Models inference [DTS 833575].
  - PCC (server).
  - WebKit content, networking and GPU (`getUserMedia` capture runs in `com.apple.WebKit.GPU`; GEMINI.md).
  - Remote view controllers: document, contact and PHPicker, share sheet. These map UI frameworks into our process but don't count for much.
  - `UITextChecker` (IPC to the spell server).
  - Translation [Test].
- **CPU and thermal:**
  - `ProcessInfo.thermalState` and `isLowPowerModeEnabled` are readable [Spike]. Back off heavy work at `.serious` or in Low Power Mode.
  - Foundation Models rate limits for extensions apply "on battery AND … in the background" [DTS 789788].
- **Lifecycle:**
  - In the simulator the keyboard process stayed **alive with timers firing ≥ 2.5 min after dismissal** (window nil). It died only when the host app was reinstalled [Spike].
  - On devices the extension is suspended when hidden and can be relaunched any time. Each show creates a new view controller [Community].
  - Don't count on work after `viewDidDisappear`. Hand long work to the app (background `URLSession`, App Group, Darwin notifications).
- **Disk:** the extension container on the data volume; 255 GB free in the simulator. The App Group is the place for models (Parakeet 464 MB already there).
- **Network:**
  - FA only.
  - No documented bandwidth cap.
  - Standard `URLSession` and WebSocket work while visible.
  - Background sessions need `sharedContainerIdentifier = group…`; file-based uploads only; the **app** is relaunched for events [Doc/DTS 706218, 76659].
  - iOS 27 stricter TLS applies only to system processes (MDM, installs) [Doc].
- **ANE/GPU:**
  - ANE from the keyboard works on 27.2 (Hex).
  - GPU role is background (Hex).
  - Prefer `.cpuAndNeuralEngine`, never `.all`.

### 2.6 Private Cloud Compute and cloud from a keyboard

- **API:** `LanguageModelSession(model: PrivateCloudComputeLanguageModel())` (iOS 27) [Doc].
  - 32K context.
  - Reasoning levels `.light/.moderate/.deep`.
  - Same `@Generable` and tools.
  - Needs a network connection.
  - Per-user daily quota tied to iCloud, with `quotaUsage.limitIncreaseSuggestion.show()` for the iCloud+ upsell.
  - No developer billing.
  - Eligibility: apps under 2M downloads; apply for the **managed entitlement** at developer.apple.com/contact/request/private-cloud-compute/ [Doc, WWDC26-319].
- **In a keyboard:**
  - The symbol isn't extension-unavailable [Doc].
  - Without the entitlement, availability lies (`.available`), then `respond` **crashes the process** [Spike].
  - With it: unknown. Managed entitlements attach to an App ID, and the keyboard has its own (`com.sanskarthapa.aere.keyboard`).
  - Ask Apple in the request for both App IDs. Also ask whether the quota UI (`suggestion.show()`) can present from an extension; it would be clipped to the keyboard window.
  - Network to PCC goes through system daemons, so it might work without Full Access [Test]. Assume FA anyway.
- **Third-party models:** WWDC26-339 adds the `LanguageModel` protocol, so an Anthropic/OpenAI-backed provider can sit behind the same session API [Doc]. Calling it from the keyboard is ordinary networking (FA).
- **Review rules for any cloud feature:**
  - 4.4.1: "Remain functional without full network access and without requiring full access", and "Collect user activity only to enhance the functionality of the user's keyboard extension".
  - 5.1.2(i): third-party AI disclosure plus explicit permission.
  - Apple's keyboard doc: "don't store received keystroke or voice data beyond the time needed to provide text back to the user" [Doc].
  - Make every cloud feature opt-in, per feature, tap-triggered, never on raw keystrokes. Off in sensitive fields (privacy mode). Disclosed in the privacy label.

### 2.7 Host-side limits

- **Secure and phone-pad fields:** the system keyboard replaces ours [Doc].
- **`.username` fields** got Apple's keyboard in the earlier spike.
- **Apps can refuse all custom keyboards** via `shouldAllowExtensionPointIdentifier` (banks, some messengers) [Doc].
- **Context per host:**
  - `UITextView` gives paragraph windows [Spike].
  - Safari and WKWebView fields give odd whitespace and short windows (forum 772158; WebKit implements little of `UITextInput`) [Community].
  - Messages gives the draft only. No thread for us (conversation context is nil).
  - WhatsApp-style chat fields give the draft only [Test].
  - Mail gives the reply body with quoted text after the cursor in many cases [Test, earlier doc].
- **The host's bundle ID is unavailable** (nil since 26.4). Quinn: no public API [DTS 826851]. There is no API to return to the host after opening the app; the user taps the "‹ Back" breadcrumb [DTS 812091].
- **iPad:**
  - With a hardware keyboard the software keyboard (ours included) is suppressed. Picking it from the globe list can show it [Community, forum 766595].
  - Floating mode can't be triggered from a custom keyboard (forum 124356) [Community].
  - Stage Manager and resizing just change the width, so lay out flexibly [Doc].
- **Height and drawing:**
  - Only within the primary view; no drawing outside [Doc].
  - Sheets and pickers present inside the keyboard window (earlier spike).
  - iOS 27 adds a 17 pt platter regression above custom keyboards after returning to a host (forum 843093) [Community].
- **Long-press callouts:** drawn by us within our own frame. The top row's callouts can't rise above the keyboard's top edge, so the frame must leave room (as Aere does).

### 2.8 Things the 2026-11-21 docs said that this pass corrects or sharpens

- "Contacts beyond names need the Contacts permission. Whether it's granted in the app and inherited by the keyboard … is undocumented [Test]." **Now: inherited, with FA** [Spike]. Calendars and Photos behave the same way.
- "Foundation Models needs Full Access in the keyboard sandbox." In the simulator it ran with FA off. The device sandbox may differ, so keep the gate until a device check.
- "Keyboard memory about 48–60 MB." It's 177 MB on a current Pro (Hex). Keep the dynamic gate.
- `parakeet-in-keyboard.md` assumes ANE memory is off-footprint. The iOS 27 release note says it's attributed to the process. Recheck.

### 2.9 Spike notes (throwaway, deleted)

- **Setup:**
  - Code in `/tmp/aere-capabilities/01-keyboard-framework-surface/` (`src/Host.swift`, `src/Keyboard.swift`, `build.sh`), built with `swiftc` against the iOS 27.3 simulator SDK and ad-hoc signed.
  - Run on a dedicated iPhone 18 Pro simulator (iOS 27.3), clicks muted, then deleted.
  - Four runs: Full Access off; Full Access on with Location, Contacts, Calendar and Photos granted to the host app via `simctl privacy`; Face ID enrolled; a fourth run for conversation-context forwarding and PCC.
- **Recipe for future agents (saves an hour):**
  - The keyboard plist needs `UIDeviceFamily`.
  - Set `defaults write -g AppleKeyboardsExpanded -int 1` plus `AppleKeyboards` to make a keyboard switchable without UI taps. The keyboard then appears after a relaunch of the host.
  - Full Access is the TCC row `kTCCServiceKeyboardNetwork` for both the app and keyboard bundle IDs. Insert it into `data/Library/TCC/TCC.db` while the simulator is shut down.
  - Face ID: `notifyutil -s com.apple.BiometricKit.enrollmentChanged 1; notifyutil -p …enrollmentChanged`, then `notifyutil -p com.apple.BiometricKit_Sim.pearl.match`.
  - iOS 27 apps must adopt the scene lifecycle, or UIKit traps at launch.
- **Not verified (simulator limits):** the network and pasteboard sandbox, the jetsam limit, haptics, the camera, the ANE, Translation, keychain with real signing, grammar-checker results.

---

## 3. Candidate list

FA = Full Access. Review-risk guideline numbers refer to the App Review Guidelines.

| Idea | How it works (the API/trick) | Full Access? | App Review risk | Device-only? | Effort | User value (1-5) | Evidence | Spike needed? |
|---|---|---|---|---|---|---|---|---|
| **Face ID-locked snippets** (passport number, IBAN, address, insurance ID) | Snippets in the shared keychain group; `LAContext.evaluatePolicy(.deviceOwnerAuthenticationWithBiometrics)` from the keyboard, then `insertText`. Copy path uses `UIPasteboard` `concealed: true` (27.3). Never passwords. | Yes (keychain/App Group) | Low–Med (5.1.1; say "not a password manager") | Yes | M | 4 | [Spike] Face ID sheet + success in the simulator | Yes: device Face ID from the keyboard, keychain-group read with FA |
| **Calendar availability chip** ("free Tue 2–5, Wed after 4") | Calendar permission granted in the app; keyboard reads `EKEventStore` when context matches "when are you free / does … work"; inserts a formatted list | Yes | Med (Calendar isn't in Apple's FA capability list; justify as text-input help; 4.4.1, 5.1.1) | No | M | 4 | [Spike] read events in the keyboard | Light: device check |
| **Location chip** ("I'm at …", "my ETA") | App grants When In Use; keyboard calls `requestLocation()` only on tap; `CLGeocoder`/MapKit reverse geocode needs network | Yes | Low–Med (Apple: no background location, don't send to servers) | No | S–M | 3 | [Spike] fix received | No |
| **Contact details by name** (type "Sam's number" → chip with phone/email) | `CNContactStore` with the app's grant; fetch only phone/email keys; trigger on a name from `UILexicon` + "number/email/address" | Yes | Low (Apple's own documented example) | No | M | 4 | [Spike] authorized in the keyboard | No |
| **Contact names into dictation** | Feed contact names as `contextualStrings` to SpeechAnalyzer / Parakeet vocabulary boost | Yes | Low | Yes (speech) | S | 4 | [Spike] Contacts read; [Doc] AnalysisContext | Device quality check |
| **Location-aware lexicon** (nearby place names autocorrect correctly) | `MKLocalSearch` around a one-shot location, words into the LM user layer | Yes | Low (Apple's own example) | No | M | 2 | [Doc] | No |
| **Grammar underline / fix chip** | iOS 27 `UITextChecker.requestGrammarChecking` on the visible paragraph; chip "Fix 2 issues"; honour `grammarCheckingType` | No (probably IPC) | Low | Probably (simulator gave 0 results) | M | 4 | [Spike] callable, empty in the simulator | **Yes**: results on a device, latency, FA |
| **PCC "rewrite/expand" and long smart reply** | `LanguageModelSession(model: PrivateCloudComputeLanguageModel())` for paragraph rewrite, email reply from the quoted text in `documentContextAfterInput`, reasoning `.light` | Assume yes | Low (Apple's own privacy story) if gated and disclosed | Yes | M (+ entitlement application) | 4 | [Spike] entitlement trap; [Doc] | **Yes**: apply for the entitlement for the keyboard App ID; guard against the crash |
| **On-device smart reply from the clipboard or quoted mail** | FM `@Generable` replies from the copied bubble or the quoted text after the cursor (no `conversationContext`) | Yes (pasteboard) | Low | Yes | M | 3 | [Spike] context nil; [Doc] FM | No |
| **Opt-in cloud dictation** (Deepgram / Groq Whisper / OpenAI) for noisy rooms and other languages | Stream PCM from the WKWebView capture over a `URLSessionWebSocketTask`; Aere proxy server holds keys; fall back to Parakeet/Apple | Yes | Med (5.1.2(i) third-party AI consent; privacy label "audio data"; 4.4.1 OK as keyboard function) | Yes | M–L | 3 | [Doc] | Latency spike on cellular |
| **Opt-in cloud LLM provider** (Claude/GPT behind the FM `LanguageModel` protocol) for tone, translate, long compose | WWDC26-339 provider; Aere server proxy | Yes | Med (5.1.2(i), cost) | No | M–L | 3 | [Doc] | Yes |
| **Live currency conversion chip** | Existing unit chip plus a rates API (cached daily via the app) | Yes | Low | No | S | 3 | [Doc] | No |
| **Link title chip** (paste a URL as "Title – url") | `LPMetadataProvider` or a plain fetch of `<title>` on tap | Yes | Low | No | S | 3 | [Test] | No |
| **GIF / sticker / Genmoji "copy to paste"** | Search Tenor/GIPHY (network) or Aere stickers; write the image to `UIPasteboard`; coach "tap Paste" | Yes | Med (4.4.1 must follow Sticker guidelines; GIF API ToS) | No | M | 3 | [Spike] no image insertion API | No |
| **Ghost-text inline completion** | `setMarkedText` with the suggestion as marked text; space or tab commits, typing replaces; honour `inlinePredictionType` | No | Low | No | M | 3 | [Doc]; host behaviour [Test] | **Yes**: hosts render marked text differently (underline) |
| **Open Aere for heavy jobs** (long dictation in the app with Parakeet, settings, downloads) | Responder-chain `UIApplication.open("aere://…")`; user returns with the ‹ Back breadcrumb | Yes (iOS 26+) | Low for Aere's own app (DTS); High for any other app (4.4.1) | No | S | 3 | [Spike] open works; [DTS] | No |
| **Home-screen widget fed by the keyboard** (clipboard pins, words saved, streak) | Keyboard writes to the App Group, then `WidgetCenter.shared.reloadAllTimelines()` | Yes | Low | No | S | 2 | [Spike] call OK | No |
| **Real jetsam telemetry** | MetricKit `MemoryExceptionDiagnostic` for the extension (iOS 27), collected by the app | No (app side) | Low | Yes | S | 3 (quality) | [Doc] | No |
| **"Remind me" chip** (text like "call mom at 6" → local notification) | `UNUserNotificationCenter.add` from the keyboard; permission asked in the app | Probably no (needs device check) | Med (4.4.1 "keyboard functionality") | No | S | 2 | [Spike] prompt appears | Yes: does `add` fire from the keyboard on a device? |
| **Insert text from a screenshot** | `PHPickerViewController` in the raised keyboard, then OCR in the **app** (open the app) or a small Vision request with a memory gate | No for the picker | Low | Yes | M | 2 | [Spike] Vision +67 MB | Yes: memory on a device |
| **Translate selection inline** | `TranslationSession(installedSource:target:)` (26.4) or `.translationPresentation`; models installed via the app | Probably no | Low | Yes | M | 3 | [Spike] simulator unsupported | **Yes** |
| **iCloud-synced personal dictionary and snippets** | App syncs via CloudKit; keyboard reads the App Group (or uses iCloud directly with FA) | No (read) / Yes (write) | Low | No | M | 3 | [Doc] | No |
| **Thermal / Low Power Mode adaptive features** | Skip Parakeet/FM/neural LM when `thermalState ≥ .serious` or Low Power is on | No | None | Yes | S | 2 | [Spike] readable | No |
| **Concealed copies** | Every keyboard-initiated copy of a sensitive value uses `concealed: true` + expiration | Yes | None | No | XS | 2 | [Doc] 27.3 header | No |

---

## 4. Dead ends (don't retry)

| Looks possible | Why not | Evidence |
|---|---|---|
| Start a Live Activity from the keyboard (e.g. a "dictating" pill) | `Activity.request` → `ActivityAuthorizationError.unsupportedTarget` | [Spike] |
| Schedule background work from the keyboard | `BGTaskScheduler` unavailable to the extension | [Spike] |
| NFC reading/tag writes | CoreNFC session inits are extension-unavailable | [Spike compile], [Doc] |
| `UIApplication.shared` / `extensionContext.open(url)` | The first doesn't compile. The second returned `false` for an https URL. Only the responder-chain hack works, and only for Settings and Aere's own app | [Spike], [DTS] |
| Smart Reply from `UIConversationContext` | Nil on the proxy, and `didChange` isn't forwarded to the extension | [Spike ×2] |
| Insert Genmoji, images, stickers or attributed text | The proxy is `_UITextDocumentInterface`; no attributed or adaptive-glyph selectors; `insertText` is a `String` | [Spike], [Doc] |
| Know which app we're typing in | Host bundle ID nil since 26.4; Quinn: "No." | [DTS 826851] |
| Return to the host after opening Aere | No API; the user taps ‹ Back | [DTS 812091] |
| PCC without the entitlement | `respond` traps with "Missing entitlement" and kills the keyboard | [Spike] |
| Camera / Live Text / QR scanning in the keyboard | Camera not granted to keyboards; `DataScannerViewController` unsupported | [Doc], [Spike] |
| OCR/Vision text recognition in process | +67 MB footprint | [Spike, simulator] |
| `AVAudioEngine`/`AVAudioRecorder` mic in the keyboard | Fails on a device with `'what'` (the simulator lies and succeeds) | [Doc GEMINI.md], [Spike] |
| Writing Tools, AutoFill, passkeys, OTP from Messages | System-keyboard or host features only | [Doc] (earlier docs) |
| EventKitUI event editor in the keyboard | Marked "not supported in extensions" | [Doc] |
| Drawing over the host, or full-screen sheets | Confined to the keyboard window | [Doc], earlier spike |
| Running Shortcuts or App Intents from the keyboard | No `UIApplication`; launching other apps breaks 4.4.1; donation failed | [Spike], [Doc] |
| Trusting simulator results for network or pasteboard without Full Access | The simulator doesn't enforce the keyboard sandbox | [Spike] vs [Doc] |

---

## 5. Open questions for the owner

1. **PCC entitlement:** apply now, naming both App IDs (app + keyboard)? Aere is well under 2M downloads. PCC quota is per user iCloud; is an in-keyboard "limit reached, upgrade iCloud+" state acceptable?
2. **Cloud providers:** which (if any) for opt-in cloud dictation or LLM, and would you run an Aere proxy server (keys, rate limiting, no logging)? That decides the privacy label and the 5.1.2(i) consent screen.
3. **Calendar access:** Apple's Full Access doc names only Location and Contacts. Are you comfortable shipping a calendar-availability chip, which works but is undocumented for keyboards?
4. **Face ID snippets:** which data types? Never passwords (earlier doc). Should snippets sync via iCloud Keychain?
5. **Device checks only you can run** (in priority order):
   1. Footprint and jetsam with the Xcode 27.3 build while Parakeet is loaded (the iOS 27 ANE attribution change).
   2. Face ID from the keyboard.
   3. Grammar checker results.
   4. Translation in the keyboard.
   5. A notification `add` from the keyboard.
   6. Keychain-group read with and without Full Access.
6. **iPad:** is iPad (hardware keyboard, floating) in scope? Third-party keyboards are largely suppressed there.

---

## 6. Sources

- iOS 27.3 SDK headers: `UIInputViewController.h`, `UITextInputTraits.h`, `UITextInput.h`, `UIConversationContext.h`, `UIMessageConversationContext.h`, `UIInputSuggestion.h`, `UIPhotoSearchSuggestion.h`, `UITextChecker.h`, `UIPasteboard.h`, `UIApplication.h`, CoreNFC, EventKitUI, StoreKit `SKOverlay.h`, `PKPassLibrary.h`, Intents, AppIntents and NowPlaying swiftinterfaces, `FoundationModels.swiftinterface`.
- Creating a custom keyboard: https://developer.apple.com/documentation/uikit/creating-a-custom-keyboard
- Configuring open access for a custom keyboard: https://developer.apple.com/documentation/uikit/configuring-open-access-for-a-custom-keyboard
- Handling text interactions in custom keyboards: https://developer.apple.com/documentation/uikit/handling-text-interactions-in-custom-keyboards
- UIInputViewController: https://developer.apple.com/documentation/uikit/uiinputviewcontroller
- Adopting Smart Reply in your messaging or email app: https://developer.apple.com/documentation/uikit/adopting-smart-reply-in-your-messaging-or-email-app
- App Store Review Guidelines (4.4.1, 5.1.2(i), re-read 2026-11-26): https://developer.apple.com/app-store/review/guidelines/
- iOS & iPadOS 27 release notes (Core AI, MetricKit, Foundation Models, Keyboard): https://developer.apple.com/documentation/ios-ipados-release-notes/ios-ipados-27-release-notes
- Adding server-side intelligence with Private Cloud Compute: https://developer.apple.com/documentation/foundationmodels/adding-server-side-intelligence-with-private-cloud-compute
- WWDC26 319, Build with the new Apple Foundation Model on PCC: https://developer.apple.com/videos/play/wwdc2026/319/
- WWDC26 339, Bring an LLM provider to Foundation Models: https://developer.apple.com/videos/play/wwdc2026/339/
- PCC entitlement error report: https://developer.apple.com/forums/thread/846131
- PCC access request: https://developer.apple.com/private-cloud-compute/
- `ActivityAuthorizationError.unsupportedTarget`: https://developer.apple.com/documentation/activitykit/activityauthorizationerror/unsupportedtarget
- Opening the container app; Full Access needed on iOS 26; no return to host (DTS): https://developer.apple.com/forums/thread/812091
- No host identity API (Quinn): https://developer.apple.com/forums/thread/826851
- Core ML memory on iOS 27 with Xcode 27 builds: https://developer.apple.com/forums/thread/839109
- `os_proc_available_memory` unreliability on iPadOS 26.4: https://developer.apple.com/forums/thread/826325
- Other extension memory caps on iOS 26: https://developer.apple.com/forums/thread/852862
- Foundation Models in extensions (DTS): https://developer.apple.com/forums/thread/833575 , https://developer.apple.com/forums/thread/789788
- Background URLSession from extensions: https://developer.apple.com/forums/thread/706218 , https://developer.apple.com/forums/thread/76659
- Context oddities in custom keyboards: https://developer.apple.com/forums/thread/772158
- iPad hardware keyboard and custom keyboards: https://developer.apple.com/forums/thread/766595 ; floating mode: https://developer.apple.com/forums/thread/124356
- iOS 27 keyboard platter regression: https://developer.apple.com/forums/thread/843093
- Hex measurements: `docs/research/parakeet-in-keyboard.md`, `docs/research/hex-and-on-device-stt.md` (anomalyco/hex `ae1cdf7`)
