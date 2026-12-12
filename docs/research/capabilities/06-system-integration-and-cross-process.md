# 06: System integration and cross-process work

Scope: everything outside the keyboard process that can make Aere smarter or give people more ways in. That means the containing app, other extension types Aere could ship, how they talk to the keyboard, keeping the app alive to do heavy work, cloud paths, and sync.

Date: 2026-11-26. SDK: iOS 27.3 (Xcode 27.3 beta). Tags: [Doc] Apple docs, headers or guidelines; [DTS] Apple engineer on the forums; [Spike] verified this pass; [Community] vendors, blogs, users; [Test] plausible but unverified.

Policy detail (guideline wording, Full Access rules, disclosure sheets) is in `07-app-store-policy.md`. This report cites guideline numbers but doesn't repeat that analysis.

---

## 1. TL;DR

1. **Every keyboard↔app channel is fast; the problem is keeping the app alive.**
   - Spike (simulator, quiet Mac), round trips:

     | Channel | Median |
     |---|---|
     | Darwin notification | 52 µs |
     | `CFMessagePort` | 34 µs |
     | TCP to 127.0.0.1 | 100 µs |
     | Unix socket in the App Group | 16 µs |
     | App Group `UserDefaults` + Darwin | 1.5 ms |

   - Once the app had been in the background ~100 s without background audio, **all of them failed** [Spike].
   - Pick the channel for convenience, then budget for liveness.
2. **New: the keyboard can launch its own helper process over real XPC.**
   - iOS 26 added app-defined extension points (ExtensionFoundation): `AppExtensionPoint`, `AppExtensionProcess`, `makeXPCConnection` [Doc].
   - In the simulator, **the Aere-style keyboard launched an ExtensionKit helper shipped inside the containing app and talked to it over NSXPC.** Cold start was 125 ms; later calls took about 60 µs [Spike].
   - On iOS an app can host only the extensions it contains [DTS 802846].
   - Needs a device spike: the keyboard sandbox, the helper's memory limit, and App Store upload. One developer hit an App Store Connect error on `EXExtensionPointIdentifier` [Community, forum 803753].
3. **The simulator doesn't enforce the keyboard sandbox.**
   - With `hasFullAccess == false` the spike keyboard still wrote to the App Group, opened sockets and used `CFMessagePort` [Spike].
   - On a device, without Full Access the shared container is read-only and there's no network [Doc].
   - Every "works in sim" result here needs a device check.
4. **Read-only App Group access without Full Access is underused.**
   - The app can do sync, contacts, personal-model training and cloud fetches, then write compiled files to the App Group.
   - The keyboard memory-maps them read-only, even with Full Access off [Doc].
   - Most "smarter" data can flow this way with no new keyboard permissions.
5. **Warm session (background audio in the app): legitimate only while it really records.**
   - It is the only way to keep the app alive on demand. A recording mic session is "intended purpose" audio (2.5.4) and is how Wispr Flow and Superwhisper work [Community].
   - A silent-playback keep-alive with no mic is not, and is a real 2.5.4 risk [Doc].
   - Aere no longer needs a warm session for speech, since Parakeet runs in the keyboard. It is only worth it for models that can't fit there.
6. **Opening Aere from the keyboard is allowed; going back isn't automatic.**
   - Opening the containing app is allowed [DTS 812091]. It needs Full Access since iOS 26 and goes through the responder chain to `UIApplication`.
   - Since iOS 26.4 no third-party keyboard can send the user back automatically [Community: Wispr, Superwhisper]. Use the system "◀ App" breadcrumb or the swipe on the home bar.
   - Nothing new in iOS 27.3 headers [Doc].
7. **Cheap new "ways in" that are clearly allowed:**
   - App Intents + App Shortcuts (Siri, Spotlight, Action button, Back Tap via Shortcuts)
   - Control Center and Lock Screen controls (`ControlWidget`)
   - Focus filters (`SetFocusFilterIntent`)
   - A Share/Action extension ("Rewrite with Aere" from any app's share sheet)
   - Spotlight-indexed snippets
   - A Live Activity during recording, which `AudioRecordingIntent` requires [Doc]
8. **Apple Private Cloud Compute (PCC) is open to third-party apps on iOS 27.**
   - API: `PrivateCloudComputeLanguageModel` in FoundationModels [Doc, header]. 32K context, reasoning levels, no API keys, no token cost.
   - Quota is per user and tied to iCloud, for apps under 2M downloads, on application [Doc, WWDC26 319].
   - Whether a keyboard extension can call it is unverified: header has no extension marker [Spike], device spike needed.
   - iOS 27 also has a hidden `_ModelDelegationIntent` (Writing Tools / Siri / Visual Intelligence model providers). It is underscored and internal, so treat it as partner-only for now [Spike, header].
9. **Cloud APIs go straight from the keyboard (Full Access) through an Aere relay.**
   - Use App Attest, plus StoreKit for paid tiers.
   - Bring-your-own-key is an option, stored in a shared Keychain group.
   - Disclose and get consent before the first send (5.1.2(i), DPLA 3.3.7(E)). Don't keep voice or keystrokes after the response [Doc].
10. **Sync:** the app owns CloudKit (`CKSyncEngine`, private DB, silent-push wake-ups) and the keyboard only reads compiled files. **Mac:** no third-party keyboards on macOS, and input methods are impractical on the Mac App Store. An Aere Mac app would be a separate dictation app [Community].

---

## 2. Findings

### 2.1 What exists in the repo today

- **Older docs name files that are gone.** `Aere/BackgroundBridgeManager.swift`, `Shared/DarwinNotifier.swift` and `Shared/DictationEngine.swift` were deleted in `21e9539` (2026-11-21, "removed the Direct and Bridge modes"). GEMINI.md still describes them.
  - The bridge used background audio: a silent output engine kept the app alive, the mic was armed on command, and the RMS waveform plus results went through App Group keys and Darwin notifications.
  - `AppGroupConfig.removeLegacySettings()` still clears its old keys (`dictation.bridgeActive`, `dictation.latestRMS`, …).
- **IPC still in use:**
  - App Group `UserDefaults`: settings, the heartbeat (`keyboard.lastAppearedAt`, written only with Full Access), logs, and the lifecycle trace.
  - Darwin notifications through `DarwinNotificationObserver` (`Shared/KeyboardSetupStatus.swift`):
    - `KeyboardDarwinEvent` (appeared with or without Full Access, which reaches the app even without Full Access)
    - `ParakeetModelStore.readyNotification`
    - `BottomRowLayoutNotification`
- **Entitlements:** App Group only, on both targets. There is no Keychain sharing, iCloud, push or background mode (`Aere/Aere.entitlements`, `AereKeyboard/AereKeyboard.entitlements`, `Aere/Info.plist`).

### 2.2 Keyboard ↔ containing app channels

| Channel | On a device without Full Access | With Full Access | Spike RTT (sim, quiet / loaded Mac) | App must be running? | Notes |
|---|---|---|---|---|---|
| App Group files / `UserDefaults` (keyboard **reads**) | **Works, read-only** [Doc] | Read and write [Doc] | ~1.5 ms write→notify→app write→read (with Darwin) | No, for data at rest | The best channel for app-computed artifacts. `UserDefaults` has no cross-process KVO. The spike saw 3/30 stale replies while the app was being suspended [Spike]. |
| Memory-mapped file in the App Group | Read-only mmap works [Doc: read access] | Read and write | ≈ memory speed | No | Good for big read-mostly data (personal LM, lexicons, contact names). Writers must replace files atomically (write temp, then rename), never edit in place. |
| Darwin notifications (`notify_post` / `CFNotificationCenterGetDarwinNotifyCenter`) | Works (Aere relies on this today) [Spike in repo] | Works | **52 µs** / 1.8 ms | Yes, the observer must be alive | No payload, coalesced. Use it as a doorbell, never as data. |
| `CFMessagePort`, name prefixed `group.<id>.` | Unknown on device [Test] | Probably works (bootstrap names prefixed with the group ID are the documented sandbox rule on macOS) [Community, forum 755911] | **34 µs**; 1 MB echo 0.66 ms [Spike] | Yes, and `CreateRemote` returns NULL when it isn't | Synchronous request/reply with payload. No sender authentication. A 2022 report of breakage on iOS 16 (`CFMachPortGetPort`) [Community, forum 715283]. |
| NSXPC / `xpc_session` to the app | **No.** `initWithMachServiceName`, `xpc_listener_create`, `xpc_session_create_mach_service` are `API_UNAVAILABLE(ios)` [Doc, header] | No | — | — | Only via ExtensionKit (below). |
| TCP to `127.0.0.1` | Blocked (no network without Full Access) [Doc] | Expected to work (Full Access gives the network) [Test] | **100 µs**; connect 156 µs | Yes. `ECONNREFUSED` when the app is gone | Any port, any protocol (HTTP, WebSocket, gRPC). Easy to debug with curl. A local listener in a backgrounded app is fine only while it is alive. |
| Unix domain socket in the App Group container | Probably blocked (it is a write into the container) [Test] | Expected to work [Test] | **16 µs** | Yes | The fastest stream. `sun_path` is limited to 104 bytes, so `chdir` to the container and bind a relative name. Device paths (~90 chars) usually fit. |
| Shared Keychain access group | Unknown without Full Access [Test] | Works [Community] | — | No | For secrets only (BYOK API key, relay token). Needs the `keychain-access-groups` entitlement on both targets. |
| `NSFileCoordinator` / `NSFilePresenter` across app and extension | — | — | — | — | Avoid. Presenters across processes and suspended processes deadlock. Plain atomic writes plus Darwin doorbells are simpler. |
| SQLite (or any locked file) in the App Group | — | — | — | — | **0xdead10cc risk:** iOS kills a process that holds a file lock in a shared container when it is suspended [Community: mjtsai 2025, GRDB docs]. Keep databases in each process's own container and exchange snapshots. |
| ExtensionKit helper (2.3) | Unknown [Test] | Unknown [Test] | Cold 125 ms; then **57–84 µs** per XPC call [Spike] | **No.** The keyboard launches it | A process separate from both. App and keyboard each got their **own** helper instance, so it is not a channel to the app. |

**Spike setup** (`/tmp/aere-capabilities/06-system-integration-and-cross-process/spike`, xcodegen):
- A host app (`UIBackgroundModes: audio`, silent `AVAudioEngine`) serving all five channels.
- An Aere-style keyboard (`RequestsOpenAccess`) that runs 30 round trips per channel when it appears.
- A typing app that focuses a text field.
- An ExtensionKit helper.

The simulator was an iPhone 17 Pro on iOS 27.3. Raw numbers are in `spike-results.txt` in the same folder.

**Liveness results** [Spike]:

| App state | Darwin RTT | `UserDefaults` + Darwin | `CFMessagePort` | TCP | Unix socket |
|---|---|---|---|---|---|
| Background audio running | 52 µs | 1.5 ms | 34 µs | 100 µs | 16 µs |
| Just backgrounded, no audio (seconds) | 330 ms median, 2/30 timeouts | 674 ms, 6/30 timeouts, 3 stale | 190 ms | 179 ms | failed |
| ~100 s backgrounded, no audio | 30/30 timeouts | 30/30 timeouts | `CreateRemote` → NULL | `ECONNREFUSED` | `ECONNREFUSED` |

Takeaways:
- Device numbers will be higher than these simulator figures (slower cores, real power management) [Test]. They will still be far below a frame for everything except `UserDefaults`.
- **Design rule:** anything the keyboard needs right now must either be in the App Group already, or come from a process Aere controls the lifetime of: the keyboard itself, an ExtensionKit helper, or an app held alive by a real recording session.

### 2.3 New: an ExtensionKit helper launched from the keyboard

**What iOS 26 added** [Doc]:
- `ExtensionFoundation` on iOS. A host defines an extension point in code:

  ```swift
  extension AppExtensionPoint {
      @Definition static var x: AppExtensionPoint { Name("Helper") }
  }
  ```

  It also needs the build setting `EX_ENABLE_EXTENSION_POINT_GENERATION=YES`, which writes `Aere.app/Extensions/Aere.appexpt`.
- The extension is an `extensionkit-extension` in `Aere.app/Extensions/`. It binds with `@AppExtensionPoint.Bind var extensionPoint { Identifier(host: "com.sanskarthapa.aere", name: "Helper") }` (iOS 26.2+) and accepts connections with `ConnectionHandler(onConnection:)`.
- The host finds it with `AppExtensionPoint.Monitor`, starts it with `AppExtensionProcess(configuration:)`, and gets `makeXPCConnection()` / `makeXPCSession()`.
- The error enum includes `hostMustBeApplicationOrAppExtension`, which implies an app extension can be a host [Doc, header].
- On iOS, `Scope.Restriction.none` is unavailable, so only the containing app's own extensions can bind ("an app can only host extensions that it contains") [DTS 802846].

**What the spike showed** [Spike, simulator only]:
- From inside the keyboard, `Monitor` found the helper, both through the shared definition and through `AppExtensionPoint(identifier: "com.example.ipcspike.Helper")`.
- `AppExtensionProcess` launched it and the first NSXPC reply came back in 125 ms; later calls took 57–69 µs.
- The app launching the same helper got a different pid, so each host gets its own process.

**Why Aere might want it:**
- **Memory and crash isolation for heavy models.** The keyboard's jetsam footprint stays small while a separate process holds a bigger model (a larger LLM, a second ASR model, a spell-check transformer). If it is killed, the keyboard survives and falls back.
- **Lifetime Aere controls.** It runs while the keyboard is up, with no app hop, no background mode, and no orange dot.
- **Typed XPC instead of string keys in `UserDefaults`.**

**Unknowns that need a device spike:**
1. Does the keyboard sandbox allow `AppExtensionProcess` (the launch goes through system XPC services that a keyboard sandbox might deny), with and without Full Access?
2. What jetsam limit does a generic ExtensionKit extension get on iOS? The simulator reports `os_proc_available_memory() == 0`. If the limit is about the keyboard's, it adds isolation but not headroom.
3. Can the helper use the Neural Engine, the GPU and `FoundationModels`? Can it get the network?
4. Is it suspended while the keyboard idles?
5. **App Store Connect upload:** one developer hit "Invalid Info.plist value" for `EXExtensionPointIdentifier` [Community, forum 803753]. Do a TestFlight upload before building anything on this.

**Plan, about half a day on a device:**
- Reuse the spike project, signed with Aere's team.
- In the helper, report `os_proc_available_memory()`, load a 300 MB Core ML model, and call `SystemLanguageModel`.
- Run from the keyboard with Full Access on and off.
- Upload to TestFlight.

### 2.4 Keeping the containing app alive to work for the keyboard

| Mechanism | What it gives | Limits | App Review |
|---|---|---|---|
| **Background audio with the mic recording (warm session)** (Wispr "Flow sessions", Superwhisper, Hex "Keep mic warm") | The app keeps running as long as the audio session is active. The keyboard sends start/stop. The app records, transcribes with any model, and returns text. | Cold start needs an app hop. The orange dot shows while the input node is open. iOS 26 fails `setActive` / `inputNode` when started from the background (the old bridge hit `'!int'` and `'what'`), so the session must start while the app is in the foreground. Battery cost. | Recording is "intended purpose" audio (**2.5.4**). Shipping apps do it [Community]. Say the session length in the UI and stop on timeout. **Low–Med.** |
| Background audio with **silent playback only** (the old bridge's idle state) | Keeps the app alive with no mic dot. | — | **High, 2.5.4.** Silent audio played only to stay alive is the textbook rejection [Doc: 2.5.4 "intended purposes"]. Don't ship. |
| **`BGContinuedProcessingTask`** (iOS 26) | A task the **user starts in the foreground** that keeps running in the background. The system shows its progress in a Live Activity and the user can cancel. GPU in the background is an option where `supportedResources` allows it [Doc]. | Must start in the foreground. Must report `Progress`; tasks with little progress are killed first [Doc]. Not for serving the keyboard on demand. A report says the handler didn't fire on iOS 26.0 GA [Community, forum 801126]. | Fine for real long work. **Low.** For Aere: model compile/re-download, a big personal-LM rebuild, bulk "clean up my notes" jobs. |
| **`BGProcessingTask` / `BGAppRefreshTask`** | Opportunistic runs, usually overnight and on power. | When it runs is up to the system. Not interactive. | **Low.** For Aere: rebuild the personal n-gram / LSTM adapter from learned words, merge CloudKit changes, prefetch lexicon updates. |
| **Silent push (`content-available`) / CloudKit subscription push** | Wakes the app briefly (~30 s) to fetch and merge. | Throttled, not guaranteed, nothing after a force-quit [Doc]. | **Low.** Use it for sync, not for keyboard requests. |
| **Live Activity** | Visible state (recording, "Aere session active, 12 min left"). Push updates. Push-to-start from a server (iOS 17.2+). | A Live Activity doesn't keep the app running. `Activity.request` from the background fails ("Target is not foreground") [Community, forum 815725]. A keyboard calling `Activity.request` is untested and probably fails for the same reason [Test]. | **Low** as a UI for a real session. Required for `AudioRecordingIntent` [Doc]. |
| Picture in Picture | Keeps a video-playing app alive. | Needs real video playback. | **High** (2.5.4, 2.3). Dead end. |
| VoIP / CallKit / PushKit | — | PushKit VoIP pushes must report a call, or the app is killed. | **High.** Dead end. |
| Location background modes | — | — | **High** (2.5.4, 5.1.1). Dead end. |

**Memory** (decides whether the app should host models at all):
- **Keyboard:** Hex measured a 177 MB limit on an iPhone 17 Pro on iOS 27.2. Neural Engine weights are counted outside `phys_footprint` (`ledger_tag_neural_nofootprint`), which is why Parakeet runs in the keyboard (`docs/research/parakeet-in-keyboard.md`) [Community]. GPU (Metal) buffers and CPU weights do count [Test].
- **Foreground app:** gigabytes on 8–12 GB iPhones. The `com.apple.developer.kernel.increased-memory-limit` entitlement raises it further [Doc]. A background app is a prime jetsam target under memory pressure [Doc].
- **What this means:**
  - **Parakeet TDT v3 (multilingual, 0.6B, ~same size as v2) probably fits in the keyboard the same way v2 does.** It doesn't need the app [Test, by analogy with v2].
  - **Whisper large-v3-turbo** (~1.6 GB Core ML) and a **3–4B-parameter LLM** (2–2.5 GB at 4-bit, GPU/CPU) can't run in the keyboard. Background-app hosting is fragile: it is killed when the user opens a heavy app.
  - For bigger LLM work, **PCC (2.8) is better than any app-hosted model**: zero memory, 32K context, no warm session.
  - The ExtensionKit helper is the open question (2.3).

### 2.5 Opening the containing app from the keyboard, and getting back

Already established (`suggestion-bar-chips.md`, `07-app-store-policy.md`); briefly:
- **How:** walk `next` from the input view controller to a `UIApplication` and call `open(_:options:completionHandler:)` through the ObjC runtime (`openURL:options:completionHandler:`).
  - The bare `openURL:` does nothing since iOS 18.
  - `extensionContext?.open` does nothing in keyboards (Hex `ContainingAppOpener.swift`) [DTS 812091, Community].
- **Since iOS 26 it needs Full Access**, and Apple calls that intentional [DTS 812091].
- **Opening the containing app is allowed by App Review** [DTS 812091]. Any other app is High risk (4.4.1).
- **Going back:**
  - No API reveals the host app [DTS 826851]. Since 26.4 even Wispr Flow can't return automatically except in some hosts [Community: Wispr "Adapting to iOS 26.4", Superwhisper docs, Swift Forums 83988].
  - The system breadcrumb ("◀ Host" in the status bar) appears when one app opens another, and the spike showed it [Spike].
  - The home-bar swipe right also returns to the previous app.
- **UX pattern that works:**
  - Do the work in the app with a big "← Swipe right on the bar to go back" hint, and point at the breadcrumb.
  - Keep any result in the App Group, so the keyboard inserts it the next time it appears (`viewWillAppear` → check "pending result", then `insertText`).
  - Aere already has the pieces: `interruptedDictationText` and `interruptedDictationAt`.
- iOS 27.3 headers add no new keyboard API to open apps or return [Spike, header grep of `UIInputViewController.h` / `UITextInput.h`].

### 2.6 Other extension points: "ways in"

**From system surfaces, without the keyboard on screen:**

1. **App Intents + App Shortcuts.** These are the base for Siri, Spotlight, Shortcuts, the Action button, Back Tap (Accessibility → Back Tap → a shortcut) and Control Center [Doc]. Candidate intents:
   - "Dictate with Aere": `AudioRecordingIntent` plus a Live Activity. The result goes to the clipboard and to the App Group "pending insert".
   - "Clean up clipboard" / "Rewrite clipboard (tone)": Foundation Models or PCC, with no UI. Shortcuts can chain it.
   - "Add snippet" / "Insert snippet" (an `AppEntity` for snippets, which also makes them show in Spotlight via `IndexedEntity`).
   - "Translate clipboard".
   - **Caveat:** starting `AudioRecordingIntent` from a cold or locked state is reported to fail `AVAudioSession.setActive` on iOS 26 (forum 836958, no answer) [Community]. Hex ships the Control Center and Action button path [Community]. Spike it on a device.
2. **Control Center / Lock Screen controls (`ControlWidget`, iOS 18).**
   - A "Start Aere dictation" button running the intent above.
   - A toggle for the warm session ("Aere mic ready for 15 min").
   - An "Aere style" picker (Casual/Formal) written to the App Group, so the keyboard picks it up next time.
   - Needs a WidgetKit extension target [Doc].
3. **Lock Screen and Home Screen widgets.** Small value: recent dictations, "copy last". Each needs a WidgetKit extension.
4. **Live Activity / Dynamic Island** while a dictation-to-clipboard or warm session runs, with Stop and Copy buttons as `LiveActivityIntent`s [Doc].
5. **Focus filters (`SetFocusFilterIntent`, iOS 16).**
   - Under Work Focus, set cleanup to Formal and turn off emoji suggestions. Under Personal Focus, set it to Casual.
   - The app writes the App Group setting and the keyboard reads it, with no Full Access needed [Doc].
   - Cheap and distinctive.
6. **Spotlight.** Index snippets and recent dictations (CoreSpotlight / `IndexedEntity`). Searching "addr" in Spotlight then offers "Copy address" [Doc].

**From inside other apps, without Aere's keyboard:**

7. **Share extension ("Aere: Rewrite / Summarize / Translate").**
   - Appears in the share sheet of any app that shares text, including the edit menu's **Share…** for selected text.
   - Runs Foundation Models or PCC and offers Copy, or Replace where the host accepts it.
   - Share extensions **can't write back** into the host text field [Doc].
8. **Action extension (`NSExtensionActionWantsFullScreenPresentation`, `completeRequest(returningItems:)`).**
   - It can return modified text, but almost no host applies returned text to a field [Test]. Treat it as "Copy result".
   - It shows in the same share sheet row as actions.
9. **Default translation app (`TranslationUIProviderExtension`, iOS 18.4).**
   - Makes Aere the system's Translate target for selected text everywhere.
   - Needs the **Default Translation App entitlement** (managed), a network usage key, and a translation extension with UI [Doc]. Google Translate qualifies [Community].
   - Only worth it if Aere's translation is better than Apple's, for example LLM or PCC translation with style. Value is Medium; the entitlement grant is uncertain.
10. **Writing Tools as a provider.**
    - The public API is only `UIWritingToolsCoordinator` for an app's *own* text views [Doc]. A keyboard can't invoke or provide Writing Tools (see `password-manager-sheet-and-chips.md`).
    - iOS 27 headers contain `_ModelDelegationIntent` with `_ModelDelegationFeatures.writingTools`, `.systemAssistant`, `.visualIntelligence`, `.imagePlayground`, `.shortcuts`, plus `IntentResponseStream.append(writingToolsOutput:)` [Spike, AppIntents.swiftinterface].
    - This matches reports of iOS 27 "Extensions" for choosing a third-party model provider [Community: Bloomberg via MacRumors, TheNextWeb]. It is `@_documentation(visibility: internal)` and underscored, and Apple hasn't announced it to developers.
    - Today it is partner-only and **not buildable for Aere**. Watch the iOS 27.x releases.
11. **Visual Intelligence (iOS 26).** Apps can return results for an on-screen or camera capture via `IntentValueQuery` + `SemanticContentDescriptor` [Doc]. Aere has nothing to search, so low value. Skip.
12. **Messages app extension / sticker pack.** An iMessage app sees only its own `MSMessage`s, not the conversation text [Doc]. No smart-reply value. A sticker pack is decoration only. Skip.
13. **Credential provider extension.** It would make Aere a password manager. It can't proxy other managers' items. Out of scope; dead end for "reach passkeys" (see `password-manager-sheet-and-chips.md`).
14. **Notification Service / Content extensions.** They see only Aere's own pushes [Doc]. **They can't read other apps' messages for smart reply.** Confirmed dead end.
15. **Screen Time / DeviceActivity, Accessibility.** No public API to read other apps' text. Dead end.
16. **`SuggestedActions` (new in iOS 27).** `SuggestedActionsView` generates actions from a `SuggestedActionsMessage` (sender, body, previous messages) [Spike, header]. It is meant for messaging apps rendering their own messages.
    - Aere could use it only in its own app, for example in a "paste a message, get actions" screen. Low value.

### 2.7 Cloud side

**A. Apple Private Cloud Compute (iOS 27)** [Doc: WWDC26 319; header]
- **API:** `LanguageModelSession(model: PrivateCloudComputeLanguageModel())`.
  - Check `availability` (`.unavailable(.deviceNotEligible | .systemNotReady)`) and `quotaUsage` (`isLimitReached`, `isApproachingLimit`, `limitIncreaseSuggestion`).
  - Context is 32K, with `ContextOptions(reasoningLevel: .light/.moderate/.deep)`. `@Generable` and tools work.
- **Terms:**
  - No account setup, auth or keys, and no token cost to the developer.
  - Each user has a daily limit, which iCloud+ raises.
  - Apple Intelligence devices only; for apps under 2M downloads, on application.
  - `07-app-store-policy.md` notes it needs a managed entitlement.
- **From the keyboard:**
  - The class has no extension-unavailable marker [Spike]. The request probably goes through a system daemon, the same as the on-device model.
  - So it may work from the keyboard. Whether it needs Full Access is unknown, since the system process makes the network request [Test].
  - Rate limiting of extensions is a known issue for the on-device model [Community, forum 789788] and may apply too.
  - **Device spike:** call PCC from the keyboard with Full Access on and off, 10 calls in a row, on battery.
  - Fallback path: the app's Share extension or the app itself.
- **Uses:** rewrite/tone, long-form cleanup of dictation over 4K tokens, smart reply from a pasted thread, translation with style, and "Ask Aere" Q&A from the keyboard.
- **UI rule:** never show iCloud+ upsell UI inside the keyboard (no purchase UI in extension views, DPLA 3.3.7(E)) [Doc]. Show "limit reached" and link to the app.

**B. Third-party LLM and ASR (OpenAI, Anthropic, Gemini, Groq, Deepgram, …)**

Call directly from the keyboard (with Full Access) or through the app?
- **Direct from the keyboard is right.** With Full Access the keyboard has the network [Doc], and the app may be suspended (2.2), so going through the app adds a liveness dependency for no benefit.
- Streaming ASR fits the existing WKWebView capture: PCM chunks go to Swift and then to a WebSocket. Memory cost is small.
- Long uploads can use a background `URLSession` with `sharedContainerIdentifier`, which extensions may use, so the upload outlives the keyboard [Doc: app extension programming guide].

Where the API keys live:
- **Aere relay (recommended for a paid tier):** a small server (for example Cloudflare Workers) holds the vendor keys.
  - **App Attest:** the app attests, the relay issues a short-lived token, and the token goes into the shared Keychain or App Group. Whether `DCAppAttestService.isSupported` is true inside a keyboard is unknown, so attest in the app [Test].
  - **StoreKit 2:** the relay verifies the signed transaction (JWS) to grant the paid tier.
  - Per-user quotas.
  - The relay also hides which vendor is used and lets Aere switch vendors without an app update.
- **Bring your own key (power users):** the key is entered in the app and stored in a Keychain access group shared with the keyboard. Never put it in `UserDefaults` or the App Group plist. No relay costs.
- **Never** embed vendor keys in the binary.

Rules ([Doc] Apple's open-access page; 5.1.2(i); DPLA 3.3.7(E)):
- Every cloud feature is opt-in, and the keyboard must stay fully usable without it (4.4.1).
- Disclose the provider by name and get explicit consent before the first send ("including with third-party AI").
- Apple's page says: "don't store received keystroke or voice data beyond the time needed to provide text back to the user".
- Privacy nutrition label: "User Content / Audio", not linked, not used for tracking. Check the `PrivacyInfo.xcprivacy` files.

Latency (typical, not measured here) [Community]:
- Groq Whisper or Deepgram streaming returns final text ~300–800 ms after you stop talking.
- A small LLM rewrite takes 0.5–2 s.
- PCC is unmeasured. Plan for 1–3 s with reasoning off.

Cost:
- Groq whisper-large-v3-turbo and Deepgram cost cents per hour of audio. LLM rewrites cost about $0.0005–0.005 each with small models [Community; check current price sheets].
- PCC is free to Aere.

**C. Push notifications.** The keyboard can't receive pushes. The app can use:
- CloudKit subscription pushes for sync
- Live Activity updates
- Push-to-start Live Activities

Nothing a keyboard needs in real time. Low priority.

**D. iCloud / CloudKit sync** (personal dictionary, snippets, learned words, touch model, styles, bottom-row layout)
- **The app owns sync.** Use `CKSyncEngine` (iOS 17+) on the private database. It brings subscription pushes and `BGProcessingTask` merges.
- **The keyboard:**
  - With Full Access, it writes new learned words to an append-only journal file in the App Group. Use a journal, not SQLite (0xdead10cc).
  - The app ingests the journal, syncs, and writes back compiled read-only files (lexicon, personal LM delta) that the keyboard memory-maps. Without Full Access, the keyboard still gets synced data from other devices.
  - Apple says Full Access keyboards "can use iCloud" directly [Doc]. Doing it in the app is simpler and doesn't depend on Full Access.
- Small settings could use `NSUbiquitousKeyValueStore` (1 MB) in the app.
- **Privacy:** synced words are keystroke-derived. Show a separate toggle ("Sync learned words via iCloud"), off by default.
- Whether data in the user's private CloudKit database counts as "collected" for the privacy label is an open question; check Apple's App Privacy definitions.

### 2.8 Mac

- macOS has no keyboard extensions. Aere's keyboard doesn't run when the iPhone app runs on Apple silicon Macs [Doc].
- macOS input methods (InputMethodKit) must install in `/Library/Input Methods`. They are reported impractical or rejected on the Mac App Store and are distributed outside it [Community, forums 43817 and 134115].
- A Mac "Aere" would be a separate hotkey-dictation app (Parakeet and Foundation Models on the Mac, paste via Accessibility). That is outside the sandbox, so Developer ID distribution, not the Mac App Store [Community].
- The shared Swift packages (`SpokenSymbols`, `FillerWordCleaner`, `DictationCleaner`) would port.
- CloudKit sync (2.7 D) would carry snippets and the personal dictionary across.
- Separate product decision.

---

## 3. Candidate list

Effort: S < 1 day, M = 1–5 days, L > 1 week. Value 1–5. "Full Access?" refers to the keyboard.

### A. Ways in from system surfaces (no keyboard needed)

| Idea | How it works (API / trick) | Full Access? | App Review risk | Device-only? | Effort | Value | Evidence | Spike needed? |
|---|---|---|---|---|---|---|---|---|
| **App Shortcuts: "Dictate with Aere" → clipboard + pending insert** | `AudioRecordingIntent` + Live Activity in the app. Parakeet or Apple speech, then cleanup. The result goes to `UIPasteboard` and the App Group `pendingInsert`, which the keyboard offers as a chip | No (reading the pending insert works read-only) | Low (2.5.11) | Yes (mic, speech) | M | 4 | [Doc] [Community: Hex] | Yes: cold start from the Action button and from the Lock Screen |
| **Control Center / Lock Screen control: Start dictation** | `ControlWidget` button → the intent above (WidgetKit extension) | No | Low | Yes | S (after the above) | 4 | [Doc] | With the above |
| **Action button / Back Tap** | The user maps the App Shortcut; nothing extra to build. Document it in onboarding | No | Low | Yes | S | 3 | [Doc] | No |
| **"Rewrite clipboard" / "Translate clipboard" intents** | App Intent, no UI: Foundation Models or PCC → pasteboard. Chainable in Shortcuts | No | Low | AI needs a device | S | 3 | [Doc] | No |
| **Focus filters for writing style** | `SetFocusFilterIntent` writes style, emoji and autocorrect strictness to the App Group | No | Low | No | S | 3 | [Doc] | No |
| **Snippets as App Entities + Spotlight** | `AppEntity` + `IndexedEntity` / CoreSpotlight; "Copy snippet" intent; the same data the keyboard's snippet chips use | No | Low | No | M | 3 | [Doc] | No |
| **Live Activity while dictating / warm session** | ActivityKit with Stop, Copy and Extend buttons (`LiveActivityIntent`) | No | Low | Yes | M | 3 | [Doc] | No |
| **Siri: "Ask Aere …"** | App Shortcut phrase → intent → PCC or on-device model → spoken/visual answer, copied | No | Low (2.5.11 phrase rules) | Yes | S | 2 | [Doc] | No |

### B. Ways in from other apps (share sheet, edit menu)

| Idea | How it works (API / trick) | Full Access? | App Review risk | Device-only? | Effort | Value | Evidence | Spike needed? |
|---|---|---|---|---|---|---|---|---|
| **Share extension "Rewrite / Summarize / Translate with Aere"** | `NSExtensionActivationSupportsText`; Foundation Models / PCC inside the extension; Copy result | n/a | Low (2.5.16) | AI needs a device | M | 4 | [Doc] | Rate limits of FM/PCC in a share extension [Test] |
| **Action extension "Fix with Aere" returning text** | `completeRequest(returningItems:)` | n/a | Low | Yes | S (shares code with the above) | 2 | [Doc]; hosts rarely apply returned text [Test] | Yes: which hosts honor it |
| **Default translation app** | `TranslationUIProviderExtension` + managed entitlement | n/a | Med (entitlement grant) | Yes | M | 2 | [Doc] | Entitlement request |
| **Writing Tools / Siri model provider** | `_ModelDelegationIntent` (internal, iOS 27) | n/a | High: private or unannounced | — | — | (4 if opened up) | [Spike, header] [Community] | Watch future releases |

### C. Keyboard ↔ app infrastructure

| Idea | How it works (API / trick) | Full Access? | App Review risk | Device-only? | Effort | Value | Evidence | Spike needed? |
|---|---|---|---|---|---|---|---|---|
| **App-computed artifacts, mmapped read-only by the keyboard** | The app builds the personal LM, contact-name lexicon and synced snippets into files in the App Group (atomic rename) → Darwin doorbell → the keyboard remaps | **No** | Low | No | M | 5 | [Doc] [Spike] | No |
| **Typed request channel when the app is alive** | Unix socket in the App Group (fastest) or `CFMessagePort` (`group.`-prefixed). Darwin + `UserDefaults` only as a fallback | Yes on a device [Test] | Low | — | S | 2 (only matters with a warm session) | [Spike] | Device check of the sandbox |
| **ExtensionKit helper process launched by the keyboard** | `AppExtensionPoint` + `AppExtensionProcess` + NSXPC. Helper in `Aere.app/Extensions` hosts heavy models and crash-prone code | Unknown | Med: new on iOS; possible ASC plist issue [Community] | **Yes** | M (spike ½ day) | 4 if the memory limit is large, 2 otherwise | [Spike] (sim) [Doc] [DTS 802846] | **Yes** (plan in 2.3) |
| **Warm session ("Aere mic ready")** | App: background audio with an open mic for N min (Off/5/15/60). Keyboard commands go through the App Group or socket. Live Activity shows state and Stop | Yes (open the app; App Group writes) | Low–Med (2.5.4, mic-indicator honesty) | Yes | M | 2 now (Parakeet is in the keyboard); 4 if a bigger app-only model ships | [Community: Wispr, Hex] [Doc] | Yes: iOS 26+ background `setActive` |
| **"Open Aere" from the keyboard + pending-result handoff** | Responder chain → `UIApplication.open("aere://…")`. The result is stored and inserted on the keyboard's next appearance, with a breadcrumb and swipe-back hint | Yes | Low (containing app only) [DTS 812091] | Yes | S | 3 | [DTS] [Community] | No |
| **BGContinuedProcessingTask for model re-download / personal-model rebuild** | User-started in the app; system Live Activity shows progress | No | Low | Yes | S | 2 | [Doc] | No |
| **Overnight personal-model rebuild** | `BGProcessingTask` (requires power) merges learned words, retrains the LSTM adapter / n-gram deltas, writes artifacts | No | Low | Yes | M | 3 | [Doc] | No |

### D. Cloud and sync

| Idea | How it works (API / trick) | Full Access? | App Review risk | Device-only? | Effort | Value | Evidence | Spike needed? |
|---|---|---|---|---|---|---|---|---|
| **PCC rewrite / long cleanup / smart reply from the keyboard** | `PrivateCloudComputeLanguageModel`, 32K, reasoning levels; quota UI in the app only | Unknown (system daemon makes the request) | Low–Med (5.1.2(i) consent; managed entitlement; 4.10 if sold by itself) | Yes | M | 5 | [Doc] [Spike: no extension marker] | **Yes**: keyboard with and without Full Access, rate limits |
| **PCC in the app and Share extension (fallback)** | Same API in contexts known to be allowed | n/a | Low | Yes | S | 4 | [Doc] | No |
| **Cloud ASR "Max accuracy / multilingual" (Deepgram / Groq Whisper)** | WKWebView PCM → WebSocket from the keyboard; final text replaces Parakeet's | Yes | Med (5.1.2(i), 4.4.1 must stay optional) | Yes | M | 3 | [Doc] [Community] | No |
| **Aere relay with App Attest + StoreKit** | Worker holds vendor keys; the app attests and buys; short-lived token shared via Keychain | Yes (to call it) | Low if disclosed | Partly | M–L | 4 (enables paid cloud) | [Doc] | Is App Attest available in the keyboard? [Test] |
| **Bring your own API key** | Key entered in the app → shared Keychain group → the keyboard calls the vendor directly | Yes | Low | No | S | 2 | [Doc] | No |
| **CloudKit sync of dictionary, snippets, styles, layout** | `CKSyncEngine` in the app; keyboard journal → app → compiled files | No for reading; writing learned words needs Full Access | Low (separate opt-in toggle) | Partly | M | 4 | [Doc] | No |

---

## 4. Dead ends (don't retry)

- **NSXPC / `xpc_session` / mach-service listeners between app and keyboard.** `initWithMachServiceName`, `xpc_listener_create`, `xpc_session_create_mach_service` and `xpc_session_create_xpc_service` are `API_UNAVAILABLE(ios)` [Doc, iOS 27.3 headers]. ExtensionKit (2.3) is the only XPC path.
- **Silent-audio keep-alive** (the old bridge's idle state). It violates 2.5.4. Also, iOS refuses `setActive` and `inputNode` from the background (the old bridge logged `'!int'` 560557684 and `'what'` 2003329396) [repo history, GEMINI.md].
- **PiP, VoIP/PushKit, location modes to stay alive.** They violate 2.5.4, and PushKit kills apps that don't report a call [Doc].
- **Keyboard starting a Live Activity or recording intent directly.** Live Activities start from the foreground app ("Target is not foreground") [Community]. The keyboard isn't that app [Test].
- **Returning to the host app automatically** (`suspend`, `_hostBundleID`, private selectors). There is no public API [DTS 826851], it has been broken for everyone since 26.4 [Community], and private API is 2.5.1.
- **Relaying to third-party apps through the containing app** (keyboard → Aere → `bitwarden://`). This is 4.4.1 with an extra step (see 07).
- **Reading other apps' notifications or messages for smart reply.** Notification Service/Content extensions see only Aere's pushes, and iMessage apps see only their own messages. Accessibility and Screen Time give no text [Doc].
- **Becoming a Writing Tools provider with public API.** Only the internal `_ModelDelegationIntent` exists; `UIWritingToolsCoordinator` is for the app's own text views [Doc, header].
- **Mac App Store input method.** It has install-location and sandbox problems [Community].
- **Trusting the simulator about Full Access.** The keyboard sandbox isn't enforced there [Spike].
- **SQLite or file locks in the App Group shared between keyboard and app.** This causes 0xdead10cc on suspension [Community]. Use journals and snapshots.

---

## 5. Open questions for the owner

1. **ExtensionKit helper:** worth a half-day device spike (plan in 2.3)? It's the only route to a second, crash-isolated process the keyboard controls.
2. **PCC:** apply now for the PCC entitlement? It's free to Aere and the best path for rewrite, smart reply and long cleanup. A device spike from the keyboard decides whether it lives in the keyboard or only in the app and Share extension.
3. **Paid cloud tier:** an Aere relay (App Attest + StoreKit), bring-your-own-key, or both? Which vendors first (Groq/Deepgram ASR; an LLM)?
4. **"Ways in" priority:** suggested order:
   1. Dictate-to-clipboard App Shortcut + Control Center control + Live Activity
   2. Share extension "Rewrite with Aere"
   3. Focus filters
   4. Snippets in Spotlight
5. **Warm session:** park it unless an app-only model is planned (Whisper large, a 3B LLM)? Parakeet in the keyboard removed the main reason for it.
6. **Sync:** iCloud sync of learned words as a separate, default-off toggle, or sync only snippets and settings?
7. **Mac:** a separate Developer ID Mac dictation app reusing the Swift cleanup and spoken-symbol code: interested, or out of scope?

---

## Sources

- iOS 27.3 SDK headers and swiftinterfaces:
  - `CFMessagePort.h`
  - `NSXPCConnection.h`
  - `usr/include/xpc/{session,listener}.h`
  - `ExtensionFoundation`, `ExtensionKit`
  - `FoundationModels` (`PrivateCloudComputeLanguageModel`)
  - `AppIntents` (`_ModelDelegationIntent`)
  - `SuggestedActions`, `TranslationUIProvider`, `VisualIntelligence`, `ActivityKit`
  - `UIApplication.h` (`NS_EXTENSION_UNAVAILABLE_IOS`)
- Apple, open access for keyboards: https://developer.apple.com/documentation/uikit/configuring-open-access-for-a-custom-keyboard
- Apple, adding support for app extensions (ExtensionFoundation): https://developer.apple.com/documentation/extensionfoundation/adding-support-for-app-extensions-to-your-app
- DTS, iOS 26 apps can host only their own extensions: https://developer.apple.com/forums/thread/802846
- ExtensionFoundation on iOS 26, launch and App Store Connect plist issue: https://developer.apple.com/forums/thread/803753
- WWDC26 319, Apple Foundation Model on Private Cloud Compute: https://developer.apple.com/videos/play/wwdc2026/319/
- iOS 27 third-party model "Extensions" (reports): https://www.macrumors.com/2026/06/09/ios-27-third-party-chatbots-apple-intelligence/ and https://thenextweb.com/news/apple-siri-extensions-third-party-ai-missing-wwdc
- App Review Guidelines (2.5.4, 2.5.11, 2.5.16, 4.4.1, 5.1.2(i)): https://developer.apple.com/app-store/review/guidelines/
- BGContinuedProcessingTask: https://developer.apple.com/documentation/backgroundtasks/bgcontinuedprocessingtask; iOS 26.0 report: https://developer.apple.com/forums/thread/801126
- AudioRecordingIntent (Live Activity required): https://developer.apple.com/documentation/appintents/audiorecordingintent; background start: https://developer.apple.com/forums/thread/815725; Lock Screen `setActive` failure: https://developer.apple.com/forums/thread/836958
- Opening the containing app needs Full Access, allowed by App Review: https://developer.apple.com/forums/thread/812091; no host-app API: https://developer.apple.com/forums/thread/826851
- iOS 26.4 return-to-app change: https://docs.wisprflow.ai/articles/6269634092-adapting-to-ios-26-4, https://superwhisper.com/docs/common-issues/ios-26-keyboard-changes, https://forums.swift.org/t/how-do-voice-dictation-keyboard-apps-like-wispr-flow-return-users-to-the-previous-app-automatically/83988
- CFMessagePort naming in sandbox: https://developer.apple.com/forums/thread/755911; iOS 16 breakage: https://developer.apple.com/forums/thread/715283
- SQLite in App Group containers (0xdead10cc): https://mjtsai.com/blog/2025/05/15/sqlite-databases-in-app-group-containers-dont/
- Default translation app: https://developer.apple.com/documentation/translationuiprovider
- Mac input methods and the App Store: https://developer.apple.com/forums/thread/134115, https://developer.apple.com/forums/thread/43817
- Foundation Models rate limiting in extensions: https://developer.apple.com/forums/thread/789788
- Spike code and raw numbers: `/tmp/aere-capabilities/06-system-integration-and-cross-process/spike/`, `spike-results.txt` (its simulator has been deleted)
