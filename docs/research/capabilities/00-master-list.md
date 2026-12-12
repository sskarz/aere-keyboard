# 00: What else Aere can do: the combined list (2026-11-26)

Combined from seven research reports in this folder (01–07). Each idea links back to the report with the details, sources and evidence tags.
"FA" = Full Access. Risk = App Review risk, using the rubric in 07 §3. "Spike" = an experiment we haven't run yet.

## 0. The short version

1. **Most of the big wins are dictation features that competitors have already shipped.** These are: words appearing in the field as you speak, voice commands, editing by voice, a vocabulary editor, learning from your fixes, and dictation history. They are all low risk, use public APIs and need no new permissions (04, 05).
2. **Apple Private Cloud Compute is open to third-party apps on iOS 27** (`PrivateCloudComputeLanguageModel`: 32K context, no API key, free for apps under 2M downloads). Aere has to **apply for a managed entitlement**. Without it, a call from the keyboard crashes it (01 [Spike]). It's the cheapest safe cloud tier.
3. **Passkeys from a third-party keyboard are impossible.** The host app owns the challenge, and a keyboard can only insert text (02, 03). Passwords are partly possible: **Bitwarden's share-sheet extension can hand a login back to the keyboard** (03 [Spike], with a fake vault on the simulator). 1Password 8 can't.
4. **New "ways in" from outside the keyboard:** a "Dictate with Aere" App Shortcut that the Action button, Back Tap and Siri can run, a Control Center / Lock Screen control, a Live Activity, a "Rewrite with Aere" share extension, and Focus filters for style (06).
5. **The hidden web view can also:**
   - stream cloud speech recognition (WebSocket/WebRTC), so the audio never passes through the keyboard's memory;
   - run large WebAssembly memory outside the keyboard's limit (1 GB heap while the keyboard stayed at 19 MB) (02 [Spike]).

   What it **can't** do: use the camera, sign in with passkeys for other sites, or open other apps safely. A tapped universal link launched Maps, which breaks 4.4.1.
6. **Permissions granted in the app reach the keyboard once Full Access is on:** Location, Contacts, Calendars, Photos and Face ID (01 [Spike]). That makes calendar-availability, contact-detail and Face ID-locked snippet chips buildable.
7. **Smart Reply from the conversation is dead.** `conversationContext` is nil for third-party keyboards with Full Access both off and on (01 [Spike ×2]). The workaround is replying to a *copied* message.
8. **Two risks to check on your iPhone, ahead of any feature work.** See §1.

## 1. Fix or check first (not features)

| # | What | Why | Where |
|---|---|---|---|
| F1 | **Release builds have a hidden Developer menu** (long-press Version in About) with a keystroke "touch trace" | The new 2.5.19 rule (Oct 16, 2026) bans hidden or undocumented features, with account termination for obfuscated ones. About does mention the trace, so it's a judgement call, but `#if DEBUG` (or a visible Diagnostics page) removes the risk | `Aere/AboutView.swift:28`, `DeveloperView.swift` (07) |
| F2 | **Re-measure Parakeet memory on the iPhone with the Xcode 27.3 build** | The iOS 27 release notes say Neural Engine memory "is now attributed to your app process", and background Neural Engine access is restricted. `parakeet-in-keyboard.md` assumes the Neural Engine weights don't count against the keyboard's limit. Hex measured a 177 MB keyboard limit on an iPhone 17 Pro (04) | 01 §2 |
| F3 | No privacy-policy link in the app. The "keyboard has no network code" claim will be false once cloud ships. Add the file-timestamp reason `C617.1` to both privacy manifests (FluidAudio has none of its own). Name Hugging Face in the privacy policy | 5.1.1(i), privacy-manifest rules | 07 |
| F4 | GEMINI.md still describes `BackgroundBridgeManager.swift` and `DarwinNotifier.swift`, which were deleted in 21e9539 (2026-11-21) | Stale docs mislead agents | 06 |
| F5 | **The mic trick is a platform risk.** Keep the fallback ready: if `getUserMedia` fails (Lockdown Mode, or an iOS update), show a clear message and record in the app instead | An Apple engineer repeated in Nov 2026 that keyboards have no mic access. Lockdown Mode turns off WebKit's mic (07 R12, 04 #21) | 04, 07 |

## 2. The ranked list

### Tier A: build next (high value, low risk, already shipped by competitors)

| # | Idea | How | FA | Risk | Effort | Report |
|---|---|---|---|---|---|---|
| A1 | **Live words in the field while you speak** (Pixel style), swapped for the Parakeet + cleanup text at the end | `setMarkedText` partials from `DictationTranscriber`, then `setMarkedText(final)` + `unmarkText()`. Keep the bar caption as a fallback in hosts that handle marked text badly | Yes (mic) | Low | M | 05 #1, 04 #12 |
| A2 | **Voice commands:** delete, clear, undo, stop, new paragraph, send (only where return is Send) | Commands only count when said on their own, at a pause (reuse the `SpokenSymbols` boundary rule). A record of what Aere inserted makes undo exact | Yes | Low | M | 05 #2 |
| A3 | **Edit by voice:** "change Saturday to Sunday", "make it shorter", "more professional", over the selection or the last dictation | Foundation Models on the instruction plus the target text, then replace and Undo. PCC for long text | Yes | Low | M | 04 #1, 05 #3 |
| A4 | **Vocabulary and word-replacement editor**, with sound-alike name spelling, import/export, and contact names fed into dictation | Aere already passes up to 100 `contextualStrings`. Add contacts and an editor, and port Hex's `VocabularySpelling` / `SoundAlikeSpelling` (MIT). Parakeet needs its own post-pass | Write: yes | Low | S–M | 04 #2–3, 05 #8, 01 |
| A5 | **Learn from dictation edits** | Diff what the user changes after a dictation; after 2 consistent fixes, auto-apply and add to the vocabulary hints. Show a "What Aere learned" list (port Hex `DictationEditTracker`) | Yes | Low | M | 04 #4 |
| A6 | **Dictation history + "Paste last"** (long-press the mic) | App Group ring buffer (20 items / 7 days), never from sensitive fields | Yes | Low | S | 04 #5 |
| A7 | **Clipboard v2:** a chip for any fresh copy, chips for the phone/address/link inside it, pinned history of Aere's own copies | `changeCount` + `detectPatterns`, read on tap. Skip concealed and transient items (iOS 27.3 `concealed`) | Yes | Low | M | 05 #4, 07 |
| A8 | **"✨ Fix it" proofread chip** at sentence end; writing-tools panel (Rephrase, Shorten, Friendly…) | iOS 27 `UITextChecker.requestGrammarChecking` (first public grammar API) plus Foundation Models on tap, with Undo. **Earlier docs say you declined AI rewrite; please confirm** | Yes | Low | M | 01, 05 #5–6, 04 #8 |
| A9 | **Scan text from a photo into the field** (and QR codes) | The photo picker (out of process, no permission) plus VisionKit `ImageAnalyzer` (out of process, +1.4 MB), then pick lines and `insertText` | No | Low | M | 02 |
| A10 | **Slide left from delete to delete words**, with a preview and a Restore chip | Touch tracking on the delete key (port Hex `DeleteWordSwipe`) | No | Low | S | 05 #7, 04 #25 |
| A11 | Deterministic spoken lists, numbers and emails, before the LLM | Port Hex `SpokenLists` / `SpokenNumbers` with their tests | No | Low | S | 04 #14 |
| A12 | Small Gboard touches: text-editing panel, one-handed mode, long-press symbols on letters, `:emoji` shortcodes, manual incognito, open-mic mode, pause/resume | Keyboard-side only | Mostly no | Low | S each | 05 #9–17, 04 |

### Tier B: new ways into Aere (outside the keyboard)

| # | Idea | How | Risk | Effort | Report |
|---|---|---|---|---|---|
| B1 | **"Dictate with Aere" App Shortcut** → the Action button, Back Tap, Siri, Lock Screen | `AudioRecordingIntent` + Live Activity in the app. The result goes to the clipboard and a "pending insert" chip the keyboard offers next time | Low | M | 06 A, 04 #6 |
| B2 | **Control Center / Lock Screen control** "Start dictation" | `ControlWidget` → the B1 intent (port Hex `HexDictationControl`) | Low | S after B1 | 06, 04 |
| B3 | **Share extension "Rewrite / Summarize / Translate with Aere"** | Foundation Models or PCC inside the extension, then Copy (hosts rarely take text back) | Low | M | 06 B |
| B4 | **Focus filters** set the writing style (Work → Professional) | `SetFocusFilterIntent` → App Group | Low | S | 06 |
| B5 | **Snippets in Spotlight and Shortcuts**; "Rewrite clipboard" / "Translate clipboard" intents | `AppEntity` + `IndexedEntity` | Low | S–M | 06 |
| B6 | **The app does the heavy work, the keyboard memory-maps the results** (personal model, contact lexicon, synced data) | Atomic files in the App Group plus a Darwin notification. Works even **without Full Access** | Low | M | 06 C |
| B7 | iCloud sync of dictionary, snippets, styles and layout | `CKSyncEngine` in the app only; the keyboard reads compiled files | Low | M | 06 D |

### Tier C: cloud (opt-in)

| # | Idea | How | Risk | Effort | Report |
|---|---|---|---|---|---|
| C1 | **Apple PCC as the "smart" tier** for A3, A8, long cleanup, replies | `LanguageModelSession(model: PrivateCloudComputeLanguageModel())`. Handle the quota and offline cases. **Apply for the entitlement for the app and keyboard App IDs.** Keep the iCloud+ upsell out of the keyboard | Low | S on top of the on-device feature | 01, 05 C1, 06, 07 |
| C2 | **Cloud streaming dictation** ("Max accuracy / multilingual", code-switching) | Hidden web view → WebSocket (Deepgram, AssemblyAI) or WebRTC (OpenAI Realtime) with short-lived tokens from an Aere server | Med (5.1.2(i)) | M | 02, 05 C2 |
| C3 | Aere relay (App Attest + StoreKit) and/or bring-your-own key (shared Keychain) | Keys never ship in the binary. Sold as an in-app subscription or credits **in the app only** | Low–Med | M–L | 06 D, 07 R6–R7 |

Rules for every cloud feature (07): consent per provider before the first send (5.1.2(i)); a cloud glyph whenever data leaves the device; an offline fallback; providers named in the privacy policy; honest privacy labels; no purchases inside the keyboard.

### Tier D: passwords, codes and personal data

| # | Idea | How | FA | Risk | Report |
|---|---|---|---|---|---|
| D1 | **One "Keys" chip with three options:** relabel the existing chip "Passkey / Passwords" (switches to Apple's keyboard, whose bar offers passkeys), plus a one-time tip *touch and hold › AutoFill › Passwords* (verified to appear with Aere up) | Existing `.switchKeyboard` chip | No | Low | 03 C4–C5 |
| D2 | **Fill from Bitwarden** through its share-sheet extension, with a site hint; the password goes to the clipboard (device only, expires after 60 s) for secure fields | `UIActivityViewController` + `org.appextension.find-login-action` in a 560 pt keyboard. **The reports disagree:** 03 rates it Low–Med and worth building for Bitwarden users; 02 and 07 rate it Med and low value. Only Bitwarden and Pass support it | Password step: yes | Med | 03 C1–C3 |
| D3 | **Face ID-locked snippets** (passport, IBAN, insurance ID; never passwords) | Shared Keychain + `LAContext` from the keyboard (worked on the simulator) | Yes | Low–Med | 01 |
| D4 | **Aere Authenticator:** 2FA codes from imported `otpauth` secrets behind Face ID; a credential-provider extension so the codes also show on Apple's keyboard | CryptoKit TOTP; `ProvidesOneTimeCodes` | Yes | Med | 03 C6–C8 |
| D5 | **Calendar availability chip** ("free Tue 2–5") | `EKEventStore` with the app's grant (worked in the keyboard on the simulator). Calendar isn't in Apple's Full Access list, so justify it | Yes | Med | 01 |
| D6 | **Contact details by name** ("Sam's number" → chip); location chip | `CNContactStore` / one-shot `CLLocationManager`, on tap only | Yes | Low | 01 |

### Tier E: nice to have

- Translate typed text or a copied message (`TranslationSession`; Aere already uses it for Translate What I Say); the system Translation sheet presents inside the keyboard (02).
- Reply to a copied message with Foundation Models (04 #9, 05 #18).
- GIF search via GIPHY/Klipy, copy then paste (Tenor shut down 2026-06-30) (02, 05 C3). Med risk: content rating and sticker rules.
- Automatic style from the field (Send return key → Casual, email → Professional), since per-app styles died in 26.4 (04 #20).
- Phrase completion chip, Smart Compose-lite (05 #14).
- Live currency and link-title chips, read aloud, a widget fed by the keyboard, thermal-aware feature dropping, MetricKit memory reports (iOS 27 covers extensions) (01, 02).

### Experimental (worth a spike; might unlock a lot)

| # | Idea | What it would unlock | Report |
|---|---|---|---|
| X1 | **Dropped 2026-11-27** (`../xpc-helper-experiment.md`). **An ExtensionKit helper process the keyboard launches** (iOS 26): Aere's own XPC helper inside the app bundle | A second process the keyboard controls, for bigger models or crash-prone code. Worked in the simulator (125 ms first call, ~60 µs after). Unknown on a device: sandbox, memory limit, App Store upload | 06 §2.3 |
| X2 | **Dropped 2026-11-27** (`../wasm-model-experiment.md`). **A bigger model in the web view's WebContent process** (WASM, maybe WebGPU) | Escapes the keyboard's memory limit (1 GB WASM heap, keyboard at 19 MB). WebContent's limit under a keyboard host is unknown; WebGPU had no adapter in the simulator | 02 |
| X3 | iPhone ↔ Mac typing link over WebRTC | Type on the Mac into the phone's field | 02 |

## 3. Dead ends (don't retry)

Completing a passkey for the host · inline AutoFill chips · Smart Reply from the conversation · knowing the host app (gone since 26.4) · returning to the host automatically · opening other apps (password managers, Shortcuts, Camera, `prefs:` URLs) · the live camera or Live Text from the camera in the keyboard · inserting images, GIFs, stickers or Genmoji directly · starting a Live Activity or background task from the keyboard · NFC · Mach-service XPC between app and keyboard · silent-audio keep-alive · purchases or ads in the keyboard · downloading code or JS at runtime · cloud vault login (Bitwarden/1Password APIs) inside the keyboard · Writing Tools / Siri model provider (`_ModelDelegationIntent` is internal) · Apple Pay in the web view · in-process Vision OCR (+67–142 MB) · trusting the simulator about Full Access (it doesn't enforce the keyboard sandbox).
Details for each are in the reports' "Dead ends" sections.

## 4. Where the reports disagreed, and what I settled

- **Is Hex on the App Store?** 07 said TestFlight only, from its README. 04 said live. **It is live:** the iTunes lookup API returns "Hex: voice dictation keyboard" 1.0.4, released 2026-11-23, by Anomaly Innovations, 4.8★ from 60 ratings (checked 2026-11-26). It joins Raycast and Wispr Flow as App Store examples of in-keyboard recording. They're all under two weeks old.
- **Does Aere pass vocabulary to SpeechAnalyzer?** 05 said no. **It does** (`SpeechRecognitionBackends.swift:243`, up to 100 strings). The gap is contact names and a user-editable list.
- **Bitwarden share-sheet fill:** a judgement call (D2). It only matters if you use Bitwarden.
- **`conversationContext`:** 04 suggested rechecking with Full Access on. 01 did, twice: nil.

## 5. Proposed experiments

**One device test build on your iPhone (about half a day, needs you there):**
1. Parakeet memory under iOS 27 (F2).
2. Face ID and the shared Keychain from the keyboard, with Full Access on and off.
3. `requestGrammarChecking` results.
4. The Translation sheet's replace step.
5. Bitwarden share-sheet fill with the real app (if you use Bitwarden).
6. ~~ExtensionKit helper launch and its memory limit (X1).~~ Dropped.
7. ~~The WebContent memory limit with a large WASM heap (X2).~~ Dropped.
8. WebGPU adapter.
9. Cloud speech latency from the hidden web view (needs a provider key).
10. Network and link behaviour with Full Access off.

**Prototypes that start on the simulator:** A1 live words in the field (host behaviour still needs a device), A2 voice commands (false-trigger rate using injected audio clips), A4/A5 vocabulary editor and learning, A9 scan from photo, A10 delete-swipe, B1/B2 the dictation shortcut and control.

**Needs you, not code:** apply for the PCC entitlement (C1).

## 6. Questions for you

1. **AI rewrite:** earlier docs say you declined it. Do you want Fix it, the writing-tools panel and "make it professional" by voice now?
2. **Live words in the field:** the default, or a setting?
3. **Cloud:** PCC first only, or also a paid tier (an Aere relay or your own key)? Which speech provider?
4. **Which password manager do you use?** That decides whether D2 is worth building.
5. **2FA authenticator inside Aere (D4):** yes or no?
6. **Dictation history and clipboard history:** opt-in or opt-out?
7. **Languages other than English?**
8. **Developer menu in Release:** remove it (Debug only), or turn it into a visible Diagnostics page?
