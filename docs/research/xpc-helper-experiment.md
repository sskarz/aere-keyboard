# XPC helper process for the keyboard (experiment X1)

> **Dropped on 2026-11-27, without a device test.** The owner decided not to pursue it. The code was deleted (it was Debug-only and never in main); this write-up keeps the simulator findings. Paths and branches named below no longer exist.

2026-11-26. Branch `worktree-agent-a8fce11c2422910c4`. The device test is in `xpc-helper-device-test.md`.

**Question:** can the keyboard start a second process of Aere's own, talk to it, and give it more memory than the keyboard has? If so, bigger models and crash-prone code could run there.

## Summary

- **It works in the simulator, inside the real Aere project.** The keyboard finds the helper, starts it and talks to it over XPC.
  - The helper runs the keyboard's own neural next-word model and gets the same answers: top-1 12 of 12, top-5 60 of 60, no difference in the log-probabilities.
  - A cold start takes 0.2–0.5 s. After that a call takes about 0.05 ms, and the model's word-boundary step costs about 0.3 ms more than in the keyboard.
  - If the helper crashes, the keyboard stays up, notices in 1 ms and starts a new helper in 0.18 s.
- **It stays alive.** The helper kept the same process after the keyboard was hidden for 30 s and 90 s, after 20 s of no calls, and after the Aere app was quit. The simulator never showed the 5 s idle timeout that Apple DTS saw on a device.
- **The three answers we need can only come from a device:**
  1. Does the keyboard sandbox allow the launch, with Full Access on and off? The simulator doesn't enforce the sandbox.
  2. How much memory does the helper get? The simulator reports no limit; 1 GB went through.
  3. Will App Store Connect accept it?
- **The App Store is the biggest risk, and the news isn't good:**
  - In Oct 2025 Apple DTS said, after asking App Review: "we don't currently support 3rd-party App Extensions on the iOS App Store". An app-defined extension point was rejected at upload (ITMS-90349, `EXExtensionPointIdentifier`).
  - The only upload Apple staff showed working was an **Enhanced Security** helper.
  - A developer reported in Oct 2026 that an Enhanced Security helper is killed at **35 MB** on iOS 26.6. That is a fifth of the keyboard's own limit (177 MB on an iPhone 17 Pro).
  - In the simulator, our Enhanced Security helper starts, answers one message, and is then stopped by ExtensionFoundation itself.
- **Recommendation: not for bigger models yet. Run the 15-minute device test first.**
  - Build on it only if the plain helper launches from the keyboard on a device, gets clearly more than the keyboard's 177 MB, and passes App Store validation.
  - For big models, the Neural Engine route the keyboard already uses (Parakeet: 468 MB on the ANE outside the footprint) works today and needs none of this.

## 1. What was built

All of it is Debug-only. Release builds don't embed the helpers, don't generate the extension-point file, and don't compile any of the code below into the app or the keyboard (checked in a Release archive, §4).

| Piece | File | What it does |
|---|---|---|
| Helper targets | `AereHelper/AereHelper.swift`, targets `AereHelper` and `AereHelperES` | ExtensionKit extensions (`com.apple.product-type.extensionkit-extension`) in `Aere.app/Extensions/`. One source file; `AERE_HELPER_ES` builds the Enhanced Security one. They bind to the points `Helper` / `HelperES` of host `com.sanskarthapa.aere`. Bundle IDs `com.sanskarthapa.aere.helper` / `.helper-es`. They share the App Group. |
| The model in the helper | `AereKeyboard/NeuralPredictor.swift`, compiled into the helpers unchanged | Two small shims (`AppGroupConfig.appendLog`, `KeyboardParakeet.memory`) sit at the end of `AereHelper.swift`. The model files are read from the keyboard's bundle (`Aere.app/PlugIns/AereKeyboard.appex`), so the 9 MB model isn't shipped twice. |
| Extension points | `Aere/XPCHelperDeveloperSection.swift` | `@Definition` of both points. `EX_ENABLE_EXTENSION_POINT_GENERATION = YES` (app target, Debug only) writes `Aere.app/Extensions/Aere.appexpt`. |
| Wire types, client, test runner | `Shared/XPCHelperExperiment.swift` | Codable `HelperRequest` / `HelperReply` over `XPCSession`. `XPCHelperClient` handles launch, calls, timeouts and crash detection. `XPCHelperRunner` runs Suite, Memory stress and Crash, and writes the report. |
| Keyboard hook | `AereKeyboard/XPCHelperKeyboardProbe.swift` + one line in `KeyboardViewController.viewDidAppear` (`#if DEBUG`) | When `diagnostics.xpcHelper` is set, every appearance runs the test and **types the report into the field**. This works without Full Access. Password, code and card fields are skipped. |
| Debug screen | `XPCHelperDeveloperSection` in the Developer page | Pick the test and the helper type. **Run From App** runs the same test with the app as the host. It shows and copies the last report. |
| Embedding switch | app target `AERE_XPC_HELPER_EMBED_PATH` | Debug: `$(EXTENSIONS_FOLDER_PATH)`. Release: `XPCHelperNotEmbedded`, a folder next to the app, never inside it. |
| Launch arguments (UI tests) | `XPCHelperLaunchHook`, one line in `AereApp.init` | `--xpc-helper-test`, `--xpc-helper-variant`, `--xpc-helper-stress-max`. |

Settings (App Group, Debug): `diagnostics.xpcHelper` (`off`/`suite`/`stress`/`crash`), `diagnostics.xpcHelperVariant` (`plain`/`enhancedSecurity`), `diagnostics.xpcHelperStressStepMB` (25), `diagnostics.xpcHelperStressMaxMB` (4096), and the last report in `diagnostics.xpcHelperReport`.

**What a test does:**
- **Suite:** launches the helper (or reuses it) and reports cold or reused, the pid and how long it sat idle.
  - Memory of the host and the helper, and whether the helper can read and write the App Group.
  - 100 pings of 16 B and 20 of 64 KB.
  - The neural model on 12 sentence starts: a full pass per sentence, then the live pattern (prefix cached, one step at the word boundary). The keyboard then runs the same passes in its own process and compares top-1, top-5 and the log-probabilities.
- **Memory stress:** allocates and touches 25 MB per call until the helper dies or reaches the cap. It reports `os_proc_available_memory()` along the way and the last step that answered.
- **Crash:** the helper calls `fatalError`. The report says how fast the keyboard noticed and how long the relaunch took.

## 2. How it fits together

- **Who hosts:** the keyboard launches the helper itself (`AppExtensionPoint.Monitor` → `AppExtensionProcess` → `makeXPCSession()`). The containing app doesn't need to run.
  - The keyboard finds the point by its identifier (`com.sanskarthapa.aere.Helper`) and needs no definition of its own.
  - The app's `Aere.appexpt` declares the point, and Xcode writes `EXAppExtensionAttributes.EXExtensionPointIdentifier` into the helper's generated Info.plist from the `@Bind`. Apple's article says to delete the helper's Info.plist file; we never had one (`GENERATE_INFOPLIST_FILE = YES`, no `INFOPLIST_FILE`).
- **Each host gets its own helper process** (the spike saw this for the app and the keyboard). It is not a channel between the app and the keyboard.
- **Transport: `XPCSession`, not NSXPC.**
  - The first version used `makeXPCConnection()` (NSXPC, like the spike). The plain helper accepted it.
  - The Enhanced Security helper refused it: `extensionKit error 6 "NSXPC connection type unavailable"`.
  - Both now use `XPCSession` with Codable messages, as Apple's Enhanced Security article shows. The latencies are the same either way.

## 3. Simulator measurements

iPhone 17 Pro simulator, iOS 27.3 (24C5049d), Xcode 27.3 beta. The keyboard was the host, in the Try It field. All the reports are in the UI test runs (`XPCHelperKeyboardTests`); the raw text is quoted below. The simulator has no Neural Engine and no jetsam limit, and it doesn't enforce the keyboard sandbox.

| Measurement | Result |
|---|---|
| Cold launch (find + start + first reply) | **181–513 ms**, median ~330 ms over 7 cold starts. Find takes 5–16 ms, the process start 46–161 ms, the first reply 129–1035 ms. The 1035 ms reply came while other builds were running. The spike measured 125 ms. |
| First call on reappearance | 1.1–8.4 ms |
| Round trip, 16 B | p50 0.04–0.08 ms, p95 0.09–0.58 ms |
| Round trip, 64 KB | p50 0.08–0.27 ms |
| Neural model, full pass (4–5 words) | helper p50 9.7–12.3 ms (call); keyboard p50 11.4–18.3 ms. Both run on the CPU in the simulator. |
| Neural model, one word-boundary step | call p50 3.2–4.0 ms, of which the model takes 2.9–3.7 ms: **XPC plus JSON adds ~0.3 ms** |
| Same answers? | top-1 **12/12**, top-5 **60/60**, max log-prob difference **0.000**, on every run |
| Helper memory | 5.2–5.4 MB idle, +1 MB with the model loaded (CPU) |
| Keyboard memory | 24–40 MB, with no change from the probe |
| Hidden 30 s / 90 s, then shown | **same pid**, idle 39 s / 99 s |
| Visible but no calls for 20 s | **same pid** |
| Aere app quit while the helper runs | **same pid** (the host here is the keyboard; the app was terminated and relaunched between runs) |
| Helper up for | 199 s and counting; never ended by idling |
| Full Access toggled in Settings | iOS restarts the keyboard process, so the next appearance makes a **new** helper |
| Full Access **off** | Launch, calls and App Group read/write all work. **Not meaningful:** the simulator doesn't enforce the sandbox. |
| Crash | the keyboard noticed in **1 ms** (XPCSession; NSXPC took 27 ms), relaunched in **176 ms** (NSXPC: 568 ms) and stayed up |
| Memory stress (plain) | 1000 MB allocated and survived; `os_proc_available_memory()` = 0 (no limit in the simulator) |
| Enhanced Security helper | Starts, accepts the session, answers `info`, then dies on the main thread: `EXRunningLibXPCServiceExtension.swift:57: Fatal error: Unable to set local state flag`. The same happens with the app as host. With NSXPC it never got that far (error 6). Device needed. |

Example report (keyboard, cold):
```
[Aere XPC helper, plain, host=keyboard, test=suite]
keyboard: fullAccess=true, appearance #1
host memory: fp 24.3 MB, avail n/a
cold launch 181 ms (find 6, start 47, first reply 129), pid 25866
helper: fp 5.2 MB, avail n/a, app group r/w y/y, model: keyboard bundle, Version 27.3 (Build 24C5049d)
ping 16 B: p50 0.05 / p95 0.10 ms (n=100)
ping 64 KB: p50 0.09 / p95 0.13 ms (n=20)
helper model load 15 ms, helper fp 6.1 MB, avail n/a, ANE mem 0.0 MB
helper full pass: call p50 11.9 / p95 17.0 ms (n=12), model p50 11.5 / p95 16.1 ms (n=12)
helper 1 step: call p50 3.70 / p95 5.39 ms (n=12), model p50 3.42 / p95 4.85 ms (n=12)
in-process full pass: model p50 12.6 / p95 17.0 ms (n=12)
same top-1 12/12, top-5 overlap 60/60, max log-prob diff 0.000
```

**Test note:** XCUITest treats a crash of the helper as a "critical process crashed" failure. The opt-in crash test (`testZZXPC4Crash`) therefore ends red by design. Its report lands in `diagnostics.xpcHelperReport`. The unit test `testLiveHelperRoundTripNeuralAndCrash` covers crash and relaunch with no such problem.

## 4. App Store packaging

**Archives (offline, `CODE_SIGNING_ALLOWED=NO`):**
- **Release:** `Aere.app` has no `Extensions/` folder, no helper and no `.appexpt`. Nothing new is linked: no ExtensionFoundation; libswiftXPC appears only as a weak force-load with no symbols used. Helper dSYMs were in the archive; the Release helpers now build with `DEBUG_INFORMATION_FORMAT = dwarf`, so the next archive has none.
- **Debug** (what the device test and any validation would use):
  - `Aere.app/Extensions/Aere.appexpt` (4 KB): `com.sanskarthapa.aere.Helper` {`EXExtensionPointName` Helper}; `com.sanskarthapa.aere.HelperES` {HelperES, `EXRequiresEnhancedSecurity` true, `EXPresentsUserInterface` false}; `EXVersion` 2.
  - `AereHelper.appex` (544 KB) and `AereHelperES.appex` (1.1 MB). Each has `CFBundlePackageType` `XPC!`, `MinimumOSVersion` 26.2, and `EXAppExtensionAttributes.EXExtensionPointIdentifier` = `com.sanskarthapa.aere.Helper` / `…HelperES`.
- **Signed device build** (`-allowProvisioningUpdates`, Debug): succeeded. Both helper App IDs were registered under team UK7W47N4TX. The ES helper is signed with all seven `com.apple.security.hardened-process*` entitlements plus the App Group. The device-test page has the build and install commands.

**What App Store Connect has said (forums):**
- **Thread 803753 / 803896 (a-Shell, Oct 2025).** An app-defined point, `EXExtensionPointIdentifier = AsheKube.app.a-Shell.localWebServer`, failed with ITMS-90349 "Invalid Info.plist value".
  - Kevin Elliott (DTS), after asking App Review: "we don't currently support 3rd-party App Extensions on the iOS App Store", and the identifier "isn't on our list of known bundle IDs". Filed as FB20710338.
  - A Feedback reply to the developer: "not supported … use the XPC framework".
- **Quinn (DTS), Nov 2025, same thread:** he built an **Enhanced Security** helper from Apple's article. It passed Xcode's Validate App, uploaded, and installed through internal TestFlight with "no App Store Connect roadblocks". He noted an appex idle timeout of "something like 5 seconds".
  - The developer then got an upload through after deleting the helper's Info.plist file and `INFOPLIST_FILE`, but the system ended the extension after ~5 s.
- **Thread 852862 (Oct 2026):** an Enhanced Security helper on iOS 26.6.2 was killed with "high watermark memory limit exceeded (limit=35 MB)".
  - `com.apple.developer.kernel.increased-memory-limit` can't be provisioned for the appex; Xcode lists it for applications only.
  - DTS: "I don't think you'll find a way around this limit." Filed as FB25356254.
- **No later Apple statement** says app-defined extension points are accepted on the iOS App Store. Apple's docs describe the Enhanced Security helper workflow on iOS, but they don't mention plain app-defined points or App Review.

**What this means:**
- The plain helper (`com.sanskarthapa.aere.Helper`) is exactly the case that was rejected.
- The Enhanced Security one is the documented, upload-tested route. Its reported 35 MB limit makes it useless for bigger models, though fine for crash isolation of small code.
- Only an Xcode **Validate App** run on our archive settles it. It needs the owner's account and no upload (device-test page).

## 5. Risks

- **App Review / distribution (high):**
  - The validator may reject the plain helper outright (ITMS-90349).
  - If it passes, 4.4 still asks extensions to follow the App Extension Programming Guide, which doesn't cover app-defined extensions.
  - 2.5.19 (Oct 2026) bans hidden or undocumented features. A helper process would have to be described in the Review Notes.
- **2.5.1 (low):** everything here is public API (ExtensionFoundation, XPC) used as documented. Model weights stay data (2.5.2). The helper reads the model from the keyboard's bundle; no code is downloaded.
- **Memory (unknown, the main open question):**
  - The Enhanced Security type reportedly gets 35 MB.
  - A plain generic extension's limit is unknown. Every extension point sets its own, and the increased-memory entitlement isn't available to extensions.
  - If the helper's limit is at or under the keyboard's 177 MB, it adds isolation, not headroom.
  - The Neural Engine route needs none of this: its memory sits outside the footprint (Parakeet in the keyboard: 468 MB on the ANE).
- **Lifetime (medium):** DTS saw a ~5 s idle timeout on a device; the simulator kept the helper for minutes. Either way, the client must expect the helper to go away and relaunch it (0.2–0.5 s cold). That is fine at a word boundary but not inside a keystroke.
- **Sandbox (unknown):** with Full Access off, the keyboard can't reach most system services on a device. Whether `AppExtensionProcess` counts is the first device question.
- **Platform (medium):** this is new on iOS (26.0, `@Bind` 26.2) and the docs are thin. The Enhanced Security runtime already fails in the simulator in a way that looks like a framework bug.
- **Maintenance (low):** two new targets, one more scheme dependency, about 1,000 lines of app code plus 290 of tests, all Debug-only.

## 6. Go / no-go

**No-go for bigger models until the device test.** Go only if all three hold:
1. The plain helper launches from the keyboard on a device, with Full Access on at least.
2. Its limit (footprint + available at the start of the stress test) is clearly above the keyboard's 177 MB. A gain of a few hundred MB is what would make a second model, say a larger LLM or a second ASR, worth it.
3. Xcode Validate App passes for the plain helper.

**If only the Enhanced Security helper passes validation:** use it at most for crash isolation of small, crash-prone code (35 MB). Keep big models on the Neural Engine in the keyboard.

**If none of it passes:** drop X1. Delete the two targets and the four files, or keep them parked on this branch.

## 7. Files

New:
- `AereHelper/AereHelper.swift`, `AereHelper/AereHelper.entitlements`, `AereHelper/AereHelperES.entitlements`
- `Shared/XPCHelperExperiment.swift`
- `AereKeyboard/XPCHelperKeyboardProbe.swift`
- `Aere/XPCHelperDeveloperSection.swift`
- `AereKeyboardTests/XPCHelperExperimentTests.swift`: pure logic, contexts, a live round trip with neural and crash, and the ES launch (skips in the simulator)
- `AereKeyboardUITests/XPCHelperKeyboardTests.swift`: the gate test plus the opt-in `testZZXPC1…4`

Changed (one marked line each):
- `KeyboardViewController.viewDidAppear`
- `DeveloperView`
- `AereApp.init`
- `project.pbxproj`: IDs `E6A…`, two targets, an "Embed ExtensionKit Extensions" phase, and two app build settings

**Run the measurements again:**
```bash
pkill -f "<sim udid>.*Aere.app/(PlugIns|Extensions)/"   # cold start
TEST_RUNNER_AERE_XPC_MEASURE=1 TEST_RUNNER_AERE_XPC_REPORT=/tmp/xpc.txt xcodebuild test-without-building \
  -project Aere.xcodeproj -scheme Aere -destination 'id=<sim udid>' -derivedDataPath <dd> \
  -only-testing:AereKeyboardUITests/XPCHelperKeyboardTests/testZZXPC1Lifecycle   # …2…, 3…, 4…
```

## Device results

(To be filled in after the device test.)

## Sources

- Apple, "Creating enhanced security helper extensions": https://developer.apple.com/documentation/xcode/creating-enhanced-security-helper-extensions
- Apple, ExtensionFoundation `AppExtensionPoint`: https://developer.apple.com/documentation/extensionfoundation/appextensionpoint
- Forums 803753 "ExtensionFoundation on iOS 26": https://developer.apple.com/forums/thread/803753
- Forums 803896 "Unable to upload an app with ExtensionFoundation": https://developer.apple.com/forums/thread/803896
- Forums 803961 "Unable to upload an iOS app with Extensions to the AppStore": https://developer.apple.com/forums/thread/803961
- Forums 852862 "Supported memory-limit increase for an iOS Enhanced Security helper extension": https://developer.apple.com/forums/thread/852862
- Forums 802846 (an app hosts only the extensions it contains): https://developer.apple.com/forums/thread/802846
- Report 06 §2.3 and its spike; report 07 (App Review rules)
- `docs/research/parakeet-in-keyboard.md` (the keyboard's 177 MB limit, Neural Engine memory outside the footprint)
