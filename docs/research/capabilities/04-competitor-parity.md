# 04: Competitor parity. Aere vs every serious iOS keyboard, and the tricks each one uses

Date: 2026-11-26. iOS 27.x, Xcode 27.3 beta, iOS 27.3 SDK.
This builds on `hex-and-on-device-stt.md`, `hex-performance.md`, `smart-features-and-autofill.md`, `password-manager-sheet-and-chips.md` and `suggestion-bar-chips.md`, and doesn't repeat them. Android Gboard in depth is in `05-android-gboard-features.md`; this report covers only its parity row.

Tags:
- **[Doc]** Apple docs, SDK headers, App Review Guidelines.
- **[DTS]** an Apple engineer on the forums.
- **[Spike]** checked in this pass. No simulator spikes were run. The Hex source read and the SDK header greps count as [Spike].
- **[Community]** vendor pages, App Store listings, press, users.
- **[Test]** plausible but unverified.

Scope: on-device and cloud features. The owner widened the scope after launch; cloud is covered in §2.3.

---

## 1. TL;DR

1. **The WKWebView mic trick is the category standard on the App Store now, not a Hex-only quirk.**
   - Hex 1.0.5 is live, rated 4.8 (64 ratings). Since 1.0.4 it runs Parakeet *inside* the keyboard, as Aere does [Community].
   - Wispr Flow (4.8, 21K ratings) says its keyboard "records and transcribes on its own". It falls back to opening the app only when **Lockdown Mode** is on, because Lockdown Mode "blocks what the keyboard needs to record in place" [Community].
   - Lockdown Mode turns off WebKit's `getUserMedia` and Web Audio [Community]. That points to the same WebKit capture path [Test].
   - Aqua Voice (iOS 26+) also says dictation "happens inside the keyboard" [Community].
2. **The remaining risk is technical, not App Review.** A DTS engineer restated in November 2026 that keyboards have "no access to the device microphone". He called undocumented behaviour "an implementation detail that is not intended to be relied on" [DTS 854736]. Apple could close the path in an OS update; no app has been pulled for using it.
3. **Aere already leads on typing intelligence and on-device cleanup.**
   - Nobody else ships a neural next-word model, real-word rescoring, space-aware multi-word splits or a vertical trackpad.
   - Nobody else runs Foundation Models cleanup with Rambler-style restructuring, seven styles and a custom instruction, in the keyboard by default.
4. **Aere's biggest gaps, ranked:**
   1. Edit by voice (Aqua, Typeless, Gboard Rambler, Willow).
   2. A real custom-vocabulary and word-replacement editor (every dictation competitor has one).
   3. Learning from dictation edits (Hex, Typeless, Wispr).
   4. Action Button, Control Center and Live Activity dictation (Hex, Wispr, Monologue).
   5. Dictation history.
   6. A dictation language picker and multilingual input (Aere uses `Locale.current` only).
   7. Live words typed into the field (Hex, Apple, Gboard).
   8. Proofread or rewrite of *typed* text (Grammarly, Apple, SwiftKey, Typewise).
   9. Snippets by voice (Wispr).
5. **Hex has around 25 user-facing features that Aere lacks** (§2.1.3). Most can be ported straight from Hex's MIT code:
   - spoken lists, numbers as digits, spoken "@" emails;
   - sound-alike name spelling;
   - word replacements;
   - the dictation-edit tracker;
   - the language picker;
   - the "Into field" live typing with send detection;
   - the Control Center control and `AudioRecordingIntent`.
6. **Cloud competitors buy their quality with latency and privacy work.**
   - **Wispr Flow:** a 700 ms end-to-end budget, an in-house ASR model (Canto 1), Llama served on Baseten, and LLM subprocessors OpenAI, Anthropic, Cerebras and Fireworks. Privacy Mode is zero retention but still keeps metadata, including "the application where dictation occurred" [Community].
   - **Grammarly:** text and context go to AWS, generative calls go to third-party LLMs, and speech-to-text needs internet [Community].
   - **Aere's edge:** it already runs offline. A cloud tier should be opt-in "Max quality" only.
7. **iOS 27 gives third-party apps Apple's Private Cloud Compute model.**
   - The API is `PrivateCloudComputeLanguageModel` (iOS 27, in the 27.3 SDK, no extension-unavailable marker) [Spike/Doc]. It is free for Small Business Program developers under 2 M first-time downloads [Doc].
   - No competitor uses it yet that I could find. It is the cheapest App Store-safe cloud upgrade for Aere's cleanup and rewrites. Whether it works inside a *keyboard* still needs a device test.
8. **Apple's own iOS 27 keyboard closed part of the gap.** Advanced Dictation Preview (on-device AFM Core Advanced, iPhone 17 Pro/Air only, off by default in beta), proofreading as you type, Smart Reply in Messages, and one-tap paste in the bar.
   - It still has no styles, no vocabulary list, no edit by voice and no translation of dictation.
   - On the **iPhone Duo the system dictation key sits inside Apple's keyboard**, so it is gone whenever a third-party keyboard is up [DTS 854736]. That makes Aere's own dictation more valuable there.
9. **General keyboards are stagnant on iOS.**
   - Gboard for iOS hasn't been updated since May 2022 (2.3.19).
   - Fleksy is gone.
   - SwiftKey (4.6, 122K) adds Copilot and a Duo split mode.
   - Grammarly (4.7, 230K) is the one to beat for AI rewrite in a keyboard. It is cloud-only and $29.99/month.
10. **No competitor solved host-app detection after iOS 26.4.**
    - Wispr removed per-app styles and added a "Quick Style Switcher" whose choice resets after 15 min.
    - App-bounce products (Superwhisper, Monologue, VoiceInk, Grammarly without its "Background Microphone") now make users swipe back by hand.
    - Aere's in-keyboard path avoids all of that. Keep it as the headline.

---

## 2. Findings

### 2.1 Hex (anomalyco/hex)

**Clone:**
- Path: `/tmp/aere-capabilities/04-competitor-parity/hex`.
- Commit `bfa25200aef7bce802c6c87aa9914dfd83626c69` (2026-11-26 09:39 −0800).
- `ios/project.yml` sets `MARKETING_VERSION: 9.0.0`. That is the TestFlight version, kept above every App Store release on purpose (`ios/docs/releasing.md`).
- App Store version: **1.0.5**, "Hex: voice dictation keyboard", Anomaly Innovations. Free, no IAP, 4.8★ from 64 ratings, 86 MB, iOS 18+ (in-keyboard dictation needs iOS 26+). App ID 6836837368 ([App Store](https://apps.apple.com/us/app/id6836837368)) [Community].

**What changed since our 2026-11-21 study:**
- Hex now runs **Parakeet V2 inside the keyboard process**: `HEXKeyboard/KeyboardParakeet.swift`, FluidAudio linked into the extension, 464 MB download, about 700 MB with the keyboard's compiled copy, on iPhones with 6 GB or more.
- It measured the **keyboard memory limit at 177 MB on an iPhone 17 Pro (iOS 27.2)** (`ios/docs/dictation.md` §Live words).
- So Aere and Hex now have the same engine architecture.
- Release notes for 1.0.4: "Hex's own English speech model in the keyboard on recent iPhones; live word display; spoken numbers as digits; iPad keyboard". 1.0.5 adds Dutch, Swedish and Slovak keyboards, emoji suggestions, word replacements, "dictations kept when the phone locks", a Multilingual model option and Labs [Community: App Store page].

**App Review-relevant facts from Hex:**
- **Approved builds already do the following:** in-keyboard WKWebView `getUserMedia` capture; Parakeet loaded in the extension; `UIBackgroundModes: audio` in the app for the warm session; an `AudioRecordingIntent` plus a Live Activity; a URL scheme that opens the containing app from the keyboard via the responder chain (`ContainingAppOpener.swift`) [Spike: source].
- **Hex designs around three guidelines:**
  - **4.4.1:** the keyboard types fully without Full Access, and "nothing else opens Hex" unless the user taps an explicit **Open Hex** chip.
  - **5.1.1(iv):** the permission button says "Continue", never "Allow".
  - **2.5.14:** typing logs are opt-in behind a consent dialog.

  See `ios/docs/onboarding-and-setup.md` and `keyboard.md` [Spike].
- **App privacy label:** contact info, user content, identifiers and diagnostics, "linked to you". These come from its Bellhop feedback form. Even a no-server app needs this if it has a feedback form [Community].

#### 2.1.1 Every Hex user-facing feature and system integration (iOS)

From `ios/docs/{keyboard,dictation,settings-and-home,onboarding-and-setup}.md` and the source tree [Spike]:

| Area | Hex feature |
|---|---|
| Engines | Apple `SpeechTranscriber` / `DictationTranscriber` (iOS 26+) in the keyboard; Parakeet V2 in the keyboard ("Speech model in keyboard", 6 GB+ iPhones); **Multilingual Parakeet Ultra** (25 languages, mixed within a sentence, 632 MB); `SFSpeechRecognizer` before iOS 26; app-side Parakeet. Memory gates of 32/24 MB headroom; the keyboard writes its measured jetsam limit to the App Group so the app decides whether to download |
| Capture | Pre-arm on touch-down; push to talk (0.35 s hold, release ends); hold on an empty strip slot is also push to talk; auto-start on keyboard switch (Never / On switch / Always, `KeyboardSwitchGuess`); voice isolation (`getUserMedia` echo cancellation and noise suppression, `.voiceChat` in the app); microphone choice (Bluetooth / wired, `MicrophoneChoice`); capture watchdogs; dictation kept when the phone locks |
| Live words | **Off / In bar / Into field**. Into field types the volatile words into the host, retypes only the changed tail, and **detects a chat "Send"** (host empties the field and it stays empty 0.3 s). After a Send the mic stays on and a new dictation starts, so "talk, Send, talk, Send" works hands-free |
| Styles | Polished, Casual, Notes, Verbatim; Lowercase; End with a period |
| Deterministic formatting | Format lists ("first … second", "bullet" twice, EN/ES); spoken punctuation in 6 languages with prose guards (141 guard sentences); spoken "@" emails ("john at the rate gmail dot com"); spoken counts; **numbers as digits** ("five point five" → 5.5, times, money, dates); French spacing; mid-sentence lowercasing using `UITextChecker` to spot names |
| Cleanup | BERT L-4 KEEP/DELETE tagger (28.5 MB int8 Core ML, 150 ms) for fillers and repairs; word rules for ES/DE/NO; Apple Intelligence cleanup (Labs, 2 s budget, guarded) |
| Vocabulary | Custom vocabulary (≤100 terms) used as recognition hints, as spelling rewrites before and after formatting, and as protection from autocorrect; **sound-alike name spelling** ("Stacy" → "Stacey", Metaphone-style); **Word replacements** (≤1,000 heard → written); **.hexwords file** import and export via AirDrop / Files, with a review sheet and Undo import; "Add to vocabulary" by holding a strip word |
| Learning | **Learn how I type**: retype slips, rejected autocorrections; **dictation edit tracking** (`DictationEditTracker` + `DictationEditInference`: a substitution seen twice and never contradicted is auto-applied and added to hints); Typing insights view with a switch per learned fix; per-language learning (Labs); Delete what Hex learned |
| Languages | Dictation language picker (Automatic = first iPhone language Apple supports); quick-switch chips in the bar and the Hex key menu; "More languages…"; long-press Remove; two-language dictation (two `SpeechAnalyzer`s plus a Viterbi merge, Labs); **20+ keyboard layouts** (FR, DE, ES, PL, CS, SV, NL, SK, HU, NB, EL, KO Hangul, …) with bilingual "English & Spanish" autocorrect and a space-bar swipe to switch language; Hinglish and Greeklish romanizers |
| Translation | Translate what I say (Apple Translation), toggled from the Hex key menu or a bar chip; the Hex key shows "EN"; on failure, "Couldn't translate, pasted as spoken" |
| Keyboard | Spatial autocorrect (noisy-channel decoder), adaptive touch (Labs), swipe typing (EN/ES, more in Labs), auto-capitalization switch, smart punctuation with per-language quotes and em dash, delete-after-autocorrect revert, **delete-swipe word by word** (`DeleteWordSwipe`), slides from 123/shift, quick accents (Labs), **emoji shortcodes `:pizza`** (Labs), emoji suggestions, private emoji glyph renderer, own **number pad with phone letters**, the **web-search "." key**, number row, two-thumb selection (Labs), hide word suggestions, suggest swear words toggle, key pop-ups, haptic strength, key colors (Labs, keys only), iPad docked rows and **key flicks**, split keyboard on the iPhone Duo, "Join the keyboard when unfolded" |
| Strip chips | Paste (only when the field is empty, read on tap); Code from Messages (switches to Apple's keyboard in OTP fields); Passwords (same route in username/password fields); Paste dictation; "Allow Paste" prompt notice deep-linking to Settings › Apps › Hex; new-speech-model notice (at most once a day, three times in all) |
| System integration | `DictateWithHexIntent` (`AudioRecordingIntent` + `LiveActivityIntent`); `HexDictationControl` (`ControlWidget`, Control Center / Lock Screen / Action Button); **Back Tap** via Shortcuts; Live Activity with Stop/Cancel, then **copy to clipboard**; `WarmHexKeyboardIntent`; App Shortcuts with Siri phrases; warm session (Keep mic warm 5m/15m/1h, background audio); `hex-dictation://` URL scheme; `.hexwords` document type |
| App | Onboarding with a try-it field; live setup status (keyboard, Full Access, mic, model); What's New sheet; Send feedback (Bellhop); Typing logs recorder (consent); Acknowledgements; Simplified Chinese localization |

#### 2.1.2 What Aere has that Hex lacks

From `AereKeyboard/`, `Aere/`, `Shared/` [Spike]:
- **Neural next-word LSTM** (Core ML, 0.7/0.3 mix) plus a **conversational Kneser-Ney 4-gram**. Hex uses n-gram typing models only.
- **Real-word rescorer**, **space merge** and **space-aware 2- and 3-word splits** ("seevyou" → "see you"), and short-word context.
- **Foundation Models cleanup on by default in the keyboard**, Rambler-style: it restructures, resolves changes of mind, and has 7 styles including Professional, Concise, Bullet List and a **Custom instruction**, with Undo Cleanup. Hex's AI cleanup is Labs-only and limited to "fixes misheard words".
- **Spoken emoji names** ("laughing emoji") and a broader spoken-symbol table for every engine.
- **Vertical trackpad** with line navigation and `TrackpadTextMap`, plus two-thumb selection with Delete/Cut/Copy/**Dictate** actions.
- **Bottom-row editor** (reorder and resize keys, emoji/period/comma, key height S–XL).
- **Smart chips:** calculator and unit conversion, My Info, email domains, paste link and paste code.
- **Scribble ink and glow dictation visuals**, and the emoji momentum scroller.
- **Translate What I Say with source detection** (`NLLanguageRecognizer`) and Undo Translation.
- A perf judge with dev400/locked300 (process, not a user feature).

#### 2.1.3 What Hex has that Aere lacks

Ranked by user value. "Port" means MIT code exists in Hex.

1. Custom vocabulary editor with word replacements, sound-alike name spelling, and import/export (port).
2. Dictation edit learning plus a Typing insights view (port).
3. Control Center control, Action Button / Back Tap `AudioRecordingIntent`, Live Activity and copy to clipboard (port).
4. Live words **Into field** with Send detection for hands-free chat (port).
5. Dictation language picker and quick chips; Multilingual Parakeet; two-language merge (port).
6. Deterministic formatting: lists, numbers as digits, spoken "@" emails, spoken counts (port; cheaper and more predictable than the LLM).
7. 20+ keyboard layouts with bilingual autocorrect and the space-bar language swipe (L; port layouts).
8. Delete-swipe word by word (S, port).
9. Voice isolation and microphone choice (S, port).
10. Emoji shortcodes `:name` (S, port).
11. Own number pad with phone letters, and the web-search "." key (S, port). Check what Aere draws today in `.numberPad`.
12. Auto-start on keyboard switch (S, port, unproven on device).
13. App Shortcuts / Siri phrases, and a warm-session intent (S).
14. Feedback form, What's New sheet, consented typing logs (S, product hygiene).
15. Key colors on the keycaps only. It proves keycap-only theming works where full themes didn't.
16. "Allow Paste" notice deep-linking to Aere's Settings page.
17. Hide word suggestions; swear-word toggle.
18. iPad layouts and key flicks (Aere builds for iPad, `TARGETED_DEVICE_FAMILY 1,2`, but has no iPad-specific rows).

### 2.2 Other dictation keyboards

How each one gets the mic matters most for UX after iOS 26.4. Since 26.4 a keyboard can't return the user to the host app automatically. FB22247647 asked for an API and was answered "No" [DTS 826851, via the earlier doc].

| App (version, rating) | Mic path | ASR / LLM | Key features | Price (US) | Review / store notes |
|---|---|---|---|---|---|
| **Hex** 1.0.5, 4.8 (64) | In-keyboard WKWebView `getUserMedia` | On-device: Apple Speech, Parakeet in keyboard | §2.1 | Free | Approved with the trick plus Parakeet in the extension [Community] |
| **Wispr Flow** 2.0.5, 4.8 (21K) | **In-keyboard** ("records and transcribes on its own"); opens the app only when sign-in is stale or **Lockdown Mode** is on [Community: [setup doc](https://docs.wisprflow.ai/articles/7453988911-set-up-the-flow-keyboard-on-iphone)]. Earlier versions used Flow Sessions (app bounce + background audio) | **Cloud only** ("transcription always occurs on the cloud"): Canto 1 in-house ASR; Llama fine-tunes on Baseten; LLM subprocessors OpenAI, Anthropic, Cerebras, Fireworks | Personal dictionary, snippets (plain text on iOS), styles with a Quick Style Switcher (15 min reset), whisper mode, 100+ languages, Notetaker (Nov 19), Notes/Scratchpad sync, **Action Button "Quick Dictation to Notes"**, Live Activity timer on every dictation, Lock Screen widget, Control Center, interrupted-dictation notifications with retry, "auto-switchback" plus "native switchback for Claude, ChatGPT, Gemini, Grok, Perplexity, LinkedIn" | Free tier (weekly words); Pro $15/mo, $143.99/yr; Student $7.49/mo | Needs network ("No Network" in the keyboard); 5-minute cap; calls stop recording. Reviews: "reopens and you swipe", lost long dictations with AirPods [Community] |
| **Superwhisper** 3.6, 4.4 (865) | App bounce plus swipe back since 26.4 ([docs](https://superwhisper.com/docs/common-issues/ios-26-keyboard-changes)) | Local Whisper/Parakeet, its own cloud S1, BYO keys | Modes (Message, Mail, Note, custom) with a tone slider, swipe keyboard, autocorrect, translation to English, Shortcuts, speaker segmentation | $8.49/mo, $84.99/yr, $249.99 lifetime | iOS 26+. Complaints: no pause button, older devices fail [Community] |
| **Willow** | Not documented | Cloud | Full keyboard, 100+ languages, custom/team vocabulary, styles per app category, AI rewrite | Free with weekly limit; Pro (pricing pages conflict) | "Actually edit what you said" (TechCrunch headline) [Community] |
| **Aqua Voice** 1.1.18, 4.4 (118) | **In-keyboard** ("Dictation happens inside the keyboard"), iOS 26+ | Cloud, proprietary model tuned for technical terms | **Edit mode: select text, tap Edit, say the change**; dictionary and instructions synced with desktop; 49 languages / auto-detect; Notetaker | Pro $12.99/mo, $119/yr; Max $29.99/mo | No typing keyboard of its own: you switch back to Apple's [Community] |
| **Typeless** 2.14.0, 4.5 (855) | Not stated; "hold Speak" | Cloud ("no cloud data" retention) | **Speak to edit**, **Help me write**, translate with a target switch in the keyboard, **automatic dictionary additions from corrections** (2.9.0), per-app tone, auto lists, mixed-language speech, **iPhone Duo support** (2.12) | Pro $30–$143.99 | Complaints: over-editing, paraphrasing, early stops [Community] |
| **Spokenly** | Keyboard; details not public | **Local Parakeet free and unlimited**; cloud Pro; BYOK (OpenAI, Deepgram, Groq) | 100+ languages, VoiceOver support | Free local; Pro cloud | [Community] |
| **VoiceInk** 1.40, 4.3 (42) | Reviewer says they must swipe back from the app (app bounce) | Local models, BYOK (Groq, Deepgram, Cerebras, Gemini), ElevenLabs Scribe v3 | Swipe keyboard, autocorrect, searchable history, word replacement, vocabulary, Shortcuts widget | Free | [Community] |
| **Monologue** (Every) | App bounce; "after iOS 26.4… switch back manually" | Cloud | Cleanup, lexicon synced with Mac, Action Button Shortcut | $12.99/mo early bird; 1,000 free words | [Community] |
| **Yaps** | Keyboard; needs Full Access for "the on-device speech models and your local notes" | On-device ASR, cleanup **and read-aloud TTS** | ~25 languages with auto-detect; long dictation ("a pause is just a pause"); notes vault; guest mode | Free plus paid | [Community] |
| **Grammarly** 16.5.1, 4.7 (230K) | Mic tap shows a "Grammarly-branded screen" (app bounce), then you swipe back; or **"Background Microphone"** (a warm session) to skip it | Cloud STT; AWS; third-party LLMs | Rewrites, tone detection, proofreading, multi-word predictions, **math results and unit conversions** (13.2), one-handed (16.0), **split keyboard** (16.2), free unlimited STT (16.5) | $29.99/mo, $139.99/yr; mobile-only $17.99/mo | Shows that a background-audio warm session for a keyboard passes review at scale [Community: [help](https://support.grammarly.com/hc/en-us/articles/46245126716941-Introducing-speech-to-text)] |
| Others seen: HushTalk, Local Dictation, Voxboard, LocalWhisper, Sayboard (open source), KeyVox, VocaPhone (AGPL; app records), Diction, Murmur, Sparkle, Paraspeech, Onit | Mostly the app holds the mic over an App Group | Whisper/Parakeet local | — | — | Shows the category is crowded; differentiation is quality and no app hop |

**Rejection stories:**
- **FlickType (2021):** pulled after repeated rejections over Full Access [Community: MacRumors].
- **No keyboard rejected for the WKWebView path** that I could find.
- **Unanswered request:** a keyboard developer asked Apple in August 2026 for a written 4.4.1-compliant way to make the containing app start capture. They ship release builds that never launch the app. There was no Apple answer [Community: [forum 843118](https://developer.apple.com/forums/thread/843118)].
- **2.5.4 rejections for background audio** are common when reviewers can't trigger the feature. A screen recording in the Resolution Center fixed it for others. The thread is about a TTS app, not a keyboard [Community: [forum 826849](https://developer.apple.com/forums/thread/826849)]. Relevant if Aere ever brings back the bridge or warm mode.

### 2.3 Cloud features competitors use (owner's scope update)

| Product | Cloud ASR | Cloud LLM | Latency | Privacy | Price |
|---|---|---|---|---|---|
| Wispr Flow | Canto 1, in-house; it replaced a setup that ran several recognizers per dictation and picked the best | Llama fine-tunes on Baseten (100+ tokens in <250 ms at p99); OpenAI, Anthropic, Cerebras, Fireworks as subprocessors | **Budget <700 ms** from end of speech to text, LLM ~200 ms; Canto cut >1 s dictations by 37% on mobile. Superwhisper's benchmark of Wispr raw: 8.7% WER, 1.28 s response | Privacy Mode = zero retention with ZDR contracts; still keeps metadata (app name, word counts, latency, device); "screen context" on desktop; HIPAA BAA | Pro $15/mo |
| Grammarly | Cloud STT (provider not public) | Third-party LLMs via Grammarly's cloud, "won't store the request" | Not published | Writing requests include "context from the application you are using", IP and user ID; AWS US | $29.99/mo |
| Aqua Voice | Proprietary | Edit-mode LLM | Claims sub-500 ms | SOC 2 Type II | $12.99/mo |
| Superwhisper | S1 Voice (6.6% WER on its own benchmark), BYOK | Modes | — | "Not stored on our servers" | $8.49/mo |
| Gboard Rambler (Android) | Google cloud plus Gemini Nano v3 on device | Gemini | Not real time; text appears at the end | "Temporarily processed… deleted right after"; works offline with basic cleanup | Free, Pixel 10/11 |
| Apple iOS 27 | **On-device** AFM Core Advanced (Advanced Dictation Preview) | Writing Tools / Smart Reply (Apple Intelligence; PCC for larger requests) | — | Apple | Free, iPhone 17 Pro/Air |

Sources: [Wispr data controls](https://wisprflow.ai/data-controls), [Wispr Privacy Mode](https://docs.wisprflow.ai/articles/6274675613-privacy-mode-data-retention), [Canto 1](https://wisprflow.ai/canto-1-results), [Baseten case study](https://www.baseten.co/resources/customers/wispr-flow/), [Wispr technical challenges](https://wisprflow.ai/post/technical-challenges), [Superwhisper benchmarks](https://superwhisper.com/benchmarks), [Grammarly technical specifications](https://grammarly.com/technical-specifications), [Rambler help](https://support.google.com/gboard/answer/17468539?hl=en).

**Benchmark context** (Superwhisper's own leaderboard, a vendor, all datasets): Superwhisper S1 6.6% WER, ElevenLabs Scribe v2 7.5%, OpenAI GPT Transcribe 7.8%, Gemini 3.5 Transcribe 8.2%, Wispr raw 8.7%, Deepgram Nova 3 10.1% [Community]. Parakeet V2's published Open ASR average is 6.05% (from the earlier doc) on a different test set. **Aere's on-device Parakeet is in the same accuracy class as the cloud leaders.** The cloud's real advantage is the LLM layer (edits, rewrites, context), not raw ASR.

**Apple Private Cloud Compute for third parties (iOS 27):**
- **SDK:** the 27.3 SDK's `FoundationModels.swiftinterface` declares `final public class PrivateCloudComputeLanguageModel`, `@available(iOS 27.0…)`. It has `availability` (`deviceNotEligible`, `systemNotReady`), `quotaUsage`, `contextSize`, `supportedLanguages`, and errors `networkFailure`, `quotaLimitReached` and `serviceUnavailable`. It conforms to `LanguageModel`, so it drops into `LanguageModelSession`. I found **no `API_UNAVAILABLE(... extension)` / `NS_EXTENSION_UNAVAILABLE` marker** [Spike: header grep].
- **Eligibility:** Small Business Program members with fewer than 2 million first-time downloads get it "at no cloud API cost" [Doc: [WWDC26 Apple Intelligence guide](https://developer.apple.com/wwdc26/guides/apple-intelligence/), [Newsroom](https://www.apple.com/au/newsroom/2026/06/apple-aids-app-development-with-new-intelligence-frameworks-and-advanced-tools/)].
- **The same framework takes Claude, Gemini or any `LanguageModel` provider** [Doc]. Aere could keep one cleanup pipeline and swap the backend: on-device, then PCC, then BYOK.
- **Not verified:**
  - whether an entitlement is needed;
  - whether a keyboard extension counts as eligible and gets quota;
  - latency from a keyboard.

  These need a device spike [Test].
- **No competitor uses PCC yet.** No dictation keyboard I found advertises it.

**Implications for Aere if it adds cloud:**
- **Full Access:** already required for dictation, so cloud adds no new switch. Apple's guidance asks for full functionality without network, and 4.4.1 requires the keyboard to work without Full Access [Doc].
- **Privacy disclosures:**
  - 5.1.1: the privacy policy must name what is sent and to whom.
  - 5.1.2(i): if any audio or text goes to a third-party AI, App Review requires clear disclosure and consent. Apple's November 2025 guideline update named third-party AI explicitly [Community; confirm the exact guideline wording with the agent covering cloud].
  - The App Store privacy label changes from "Data Not Collected" to at least "User Content – not linked".
  - Never send text from secure, OTP or card fields.
- **Latency:** Wispr spends a team on a 700 ms budget. Aere's on-device Parakeet plus Foundation Models path is already offline-fast. Cloud should run only on ✓ for "Max quality" or for rewrites, never per keystroke.
- **Cost:** Apple PCC is free for Aere's size [Doc]. BYOK costs Aere nothing. An Aere-run proxy means ongoing ASR/LLM bills and a subscription, which is Wispr's model.

### 2.4 General keyboards on iOS, and their tricks

| Keyboard | Version / rating | Smart features | The clever bit |
|---|---|---|---|
| **Apple (iOS 27)** | System | **Inherited from iOS 15–26:** inline predictive text (iOS 17), autocorrect underline and tap to revert, multilingual typing, QuickPath slide-to-type, one-handed, hold-space trackpad, dictation with auto punctuation and spoken emoji plus typing while dictating, Live Text "Scan Text", Password/passkey/OTP/contact AutoFill, Math results, Genmoji, Writing Tools button, text replacements, emoji search, stickers. **New in iOS 27:** Advanced Dictation Preview (on-device AFM Core Advanced, iPhone 17 Pro/Air, Settings › General › Keyboards, off by default in beta), proofreading as you type, Smart Reply and a composition assistant in Messages/Mail, **one-tap paste of text, links and images from the bar**, new keyboard languages, an emoji scroll bar | System privileges: AutoFill, OTP and the host's grey inline text are system-only [Doc, earlier docs]. Sources: [9to5Mac](https://9to5mac.com/2026/06/12/ai-advanced-dictation-preview-ios-27-beta/), [MacRumors](https://www.macrumors.com/2026/06/08/apple-intelligence-gains-smarter-writing-tools/), [TechCrunch](https://techcrunch.com/2026/06/09/ios-27-features-we-didnt-see-on-stage/) |
| **Gboard iOS** | 2.3.19, **last updated May 2022**, 4.1 (61K) | Glide typing, Google Search in the keyboard, GIF / emoji / sticker search, translate, voice typing (cloud) | Search results and GIFs go in as text/links or via **the clipboard**. Effectively abandoned on iOS; the Pixel experience is Android-only (see 05) [Community] |
| **SwiftKey** | 4.3.8, 4.6 (122K) | Copilot (web, tone change), translator, clipboard (hold the globe), themes, flow typing, OneDrive backup, **Split Mode for iPhone Duo** (4.3.8) | Clipboard drawer behind a globe-hold; the Copilot panel inside the keyboard's own height [Community] |
| **Grammarly** | 16.5.1, 4.7 (230K) | Rewrites in 20+ languages, tone, proofreading, multi-word predictions, synonyms, STT, math and units, one-handed, split | Reads "context from the application you are using" (field text through `documentContextBefore/AfterInput`, plus the app identity before 26.4); generative calls in the cloud; the "Background Microphone" warm session [Community] |
| **Typewise** | Offline and online apps | Offline app learns autocorrect on device; online app adds translate, proofread, tone, shorten/extend, inclusive language | Two separate App Store apps, one fully offline for privacy buyers [Community] |
| **Fleksy** | Gone from iOS | Gesture keyboard (swipe to delete/space/punctuate), hotkeys, GIF search | Users still miss it [Community] |
| **Yandex** | Active | Built-in translator tab, search | Translator panel above the keys; voice input in the translator [Community] |
| **iTranslate Keyboard** | Active | Type, then tap → translated text goes in; **copy an incoming message, tap the bubble → its translation shows** | Clipboard-driven translation of the *other person's* text [Community] |
| **GIPHY / Tenor / Bitmoji** | Active | GIF and sticker search | **Copy the image to `UIPasteboard`, the user pastes**: iOS can't insert images through the proxy. Needs Full Access for network [Community] |
| **Typeless / Willow / Aqua** | See §2.2 | AI rewrite plus voice | Edit by voice on the selection [Community] |

### 2.5 The parity matrix

Y = has it, ~ = partial, – = no, ? = not documented. "Others" lists who else has it.

| Feature | Aere | Apple 27 | Hex | Gboard iOS | SwiftKey | Grammarly | Wispr | Superwhisper | Aqua | Typeless | Others |
|---|---|---|---|---|---|---|---|---|---|---|---|
| Full typing keyboard with autocorrect | Y | Y | Y | Y | Y | Y | ~ | Y | – | ~ | Willow Y, VoiceInk Y |
| Swipe typing | Y | Y | Y | Y | Y | Y | ? | Y | – | ? | VoiceInk Y |
| Neural / transformer next-word | **Y (LSTM + 4-gram)** | Y | ~ (n-gram) | Y | Y | Y | ? | ? | – | ? | |
| Inline ghost-text prediction | – | Y | – | – | – | – | – | – | – | – | needs `setMarkedText` spike |
| Real-word / multi-word decoding | **Y** | Y | ~ | ? | ? | ~ | – | – | – | – | |
| Learns typing / adaptive touch | Y | Y | Y | Y | Y | ? | – | ? | – | – | |
| Multi-language layouts / bilingual | – | Y | Y (20+) | Y | Y | ~ (6) | – | ~ | – | – | |
| Space trackpad (2D) | **Y (vertical too)** | Y | Y | ~ | ? | ? | – | ? | – | – | |
| Two-thumb selection actions | Y | – | Y (Labs) | – | – | – | – | – | – | – | |
| Delete-swipe by word | ~ | – | Y | – | ? | ? | ~ | ? | – | – | Gboard Android Y |
| One-handed mode | – | Y | – | Y | Y | Y | – | ? | – | – | |
| iPhone Duo split / unfolded | Y | Y | Y | – | Y | Y | ? | ? | ? | Y | |
| Key-layout editor | **Y** | – | – | – | ~ | – | – | – | – | – | |
| Themes / key colors | – | – | ~ | Y | Y | – | – | – | – | – | |
| Emoji panel + search | Y | Y | Y | Y | Y | Y | – | ? | – | – | |
| Emoji prediction / shortcodes | Y / – | Y / – | Y / Y | Y | Y | Y | – | – | – | – | |
| GIF / sticker search | – | ~ (stickers, Genmoji) | – | Y | Y | – | – | – | – | – | GIPHY, Tenor |
| Paste chip / clipboard history | Y / – | Y / – | Y / – | – | Y / Y | ? | – | – | – | – | |
| Calculator / units | **Y** | Y (math) | – | – | – | Y | – | – | – | – | |
| My Info / snippets | ~ | Y (AutoFill, text replacement) | – | – | ~ | – | Y (voice snippets) | – | ~ | – | |
| Password / OTP access | ~ (handoff chip) | Y | ~ (handoff chip) | – | – | – | – | – | – | – | |
| Search in keyboard | – | – | – | Y | Y | – | – | – | – | – | Yandex |
| Translate typed / incoming text | – | ~ (Live Translation in Messages) | – | Y | Y | – | – | – | – | – | iTranslate, Yandex |
| Proofread / rewrite typed text | – | Y | – | – | Y | **Y** | – | – | Y (Edit) | Y | Typewise |
| Help me write / smart reply | – | Y (Messages/Mail) | – | – | ~ | – | – | – | – | Y | |
| **In-keyboard dictation, no app hop** | **Y** | Y | Y | Y (cloud) | ? | ~ | Y | – | Y | ? | Yaps ? |
| On-device ASR | **Y (Parakeet + Apple)** | Y | Y | – | – | – | – | Y | – | – | Spokenly, VoiceInk |
| Live words while speaking | ~ (bar) | Y (field) | Y (bar / field) | ? | – | – | – | – | – | – | Gboard Android Y |
| Filler / change-of-mind cleanup | **Y** | ~ | Y | – | – | Y | Y | Y | Y | Y | Willow, Rambler |
| Styles / tones | **Y (7 + custom)** | – | Y (4) | – | – | ~ | Y | Y | ~ | Y | Willow Y |
| Automatic per-app style | – | – | – | – | – | – | – (removed 26.4) | – | – | Y (claimed) | Willow (claimed) |
| **Edit by voice** | ~ (Dictate over selection) | – | ~ | – | – | – | ~ (desktop) | – | **Y** | **Y** | Rambler, Willow |
| Custom vocabulary editor | ~ | ~ | **Y** | – | – | – | Y | Y | Y | Y | Willow, VoiceInk, Monologue |
| Word replacements | – | ~ (text replacements) | Y | – | – | – | Y | ? | ? | ? | VoiceInk |
| Learns from dictation edits | – | – | **Y** | – | – | – | Y | – | – | Y | |
| Spoken punctuation / symbols / emoji | **Y (emoji names)** | Y | Y | – | – | – | ~ | ~ | ~ | ~ | |
| Deterministic lists / numbers / emails | ~ (LLM style) | ~ | **Y** | – | – | – | Y | ? | Y | Y | |
| Dictation language picker | – | Y | Y | Y | – | ? | Y (100+) | Y | Y (49) | Y | Willow, Yaps |
| Mixed-language sentences | – | ? | ~ (Labs) | – | – | – | ? | ? | ? | Y | Rambler |
| Translate what I say | **Y** | – | Y | – | – | – | ? | ~ | – | Y | |
| Whisper / quiet mode | – | – | – | – | – | – | Y | – | – | – | |
| Voice isolation / mic choice | – | – | Y | – | – | – | ? | ? | – | – | |
| Push to talk (hold) | Y | – | Y | – | – | – | ? | ? | ? | Y | Rambler |
| Dictation history / notes | ~ (recovery chip) | – | ~ | – | – | – | Y | Y | ~ | Y | VoiceInk, Yaps |
| Interruption recovery | Y | – | Y | – | – | – | Y (notifications) | ? | ? | ? | |
| Action Button / Control Center / Lock Screen | – | Y | **Y** | – | – | – | Y | ~ (Shortcuts) | – | – | Monologue |
| Live Activity | – | – | Y | – | – | – | Y | – | – | – | |
| App Shortcuts / Siri | – | Y | Y | – | – | – | Y | Y | – | – | VoiceInk |
| Warm / background mic session | – (bridge removed) | n/a | Y (opt-in) | – | – | Y | ~ | ? | – | – | |
| Cross-device sync | – | iCloud | ~ (file) | – | ~ (OneDrive) | Y | Y | ? | Y | Y | Monologue |
| Cloud LLM | – | PCC | – | Y | Y | Y | Y | Y | Y | Y | |
| BYO API key | – | – | – | – | – | – | – | Y | – | – | VoiceInk, Spokenly |
| Works fully offline | **Y** | Y | Y | – | ~ | – | – | Y | – | – | Yaps, Spokenly |
| Price | Free (beta) | Free | Free | Free | Free | $29.99/mo | $15/mo | $8.49/mo | $12.99/mo | $30+ | |

---

## 3. Gaps worth closing, ranked, and the candidate list

**Ranking:** user value × how many competitors prove it × effort. A cloud row's ranking assumes the owner opts in.

1. **Edit by voice.**
   - The user speaks an instruction instead of text, over the selection or the last dictation: "make it shorter", "change Saturday to Sunday", "add a sushi emoji".
   - Proven by Aqua, Typeless, Rambler and Willow.
   - Aere already has two-thumb selection with a Dictate action, `DictationCleaner` and Undo Cleanup.
2. **A custom vocabulary and word-replacement editor**, with sound-alike name spelling and import/export. Every dictation competitor has one. Port from Hex.
3. **Learn from dictation edits.** Shown by Hex, Typeless 2.9 and Wispr Canto.
4. **Dictation history and Paste last**: a 7-day ring buffer in the App Group, search in the app, and a long-press on the mic for Paste last. Shown by Wispr, VoiceInk, Typeless, Yaps.
5. **Action Button / Control Center / Lock Screen dictation**: `AudioRecordingIntent` + `ControlWidget` + Live Activity, then the clipboard or Notes. Shown by Hex, Wispr, Monologue.
6. **Proofread / rewrite typed text** with a ✨ chip, on device first, PCC opt-in. Grammarly's core feature, and Apple iOS 27 does it system-wide.
7. **Dictation language picker plus multilingual Parakeet.** Hex, plus everyone else's "100+ languages".
8. **Live words into the field**, with Send detection. Shown by Hex, Apple and Gboard; see 05 for the `setMarkedText` variant.
9. **Snippets by voice** ("insert my address / my Calendly"). Extends My Info. Shown by Wispr.
10. **Deterministic formatting** (lists, numbers, emails, counts), ported from Hex. It cuts LLM latency and keeps working when Foundation Models is unavailable.
11. **An opt-in cloud "Max quality" tier through PCC first, then BYOK.** No competitor uses PCC yet; it is free at Aere's size.
12. **Translate typed text and incoming copied text** (iTranslate, Yandex, SwiftKey, Gboard).
13. Then the smaller ones: delete-swipe, emoji shortcodes, voice isolation and mic choice, one-handed mode, Lockdown Mode fallback, App Shortcuts, pause/resume, keycap colors, GIF via clipboard, multi-language layouts.

### Candidate table

| # | Idea | How it works (the API / trick) | Full Access? | App Review risk | Device-only? | Effort | Value (1-5) | Evidence | Spike? |
|---|---|---|---|---|---|---|---|---|---|
| 1 | **Edit by voice** ("Edit" chip on a selection, or "Edit last dictation") | Capture as now; the transcript becomes an *instruction*. `LanguageModelSession` with the instruction plus the selected or last-dictation text (`selectedText` iOS 11+ [Doc]; Aere's `TextSelection.selectedText`); replace with delete + insert; Undo. Optional PCC for long text | Yes (mic) | Low | Partly (FM, ASR) | M | 5 | [Community] Aqua, Typeless, Rambler; [Doc] `selectedText` | No |
| 2 | **Custom vocabulary editor plus word replacements** | App Group lists; hints via `AnalysisContext.contextualStrings` (Aere already passes up to 100); post-ASR rewrite with case, hyphen and possessive matching; sound-alike spelling; protect from autocorrect. Port Hex's `VocabularySpelling`, `SoundAlikeSpelling`, `WordReplacementsSettings` (MIT) | Write needs it | Low | No | S–M | 5 | [Spike] Hex source; [Community] all competitors | No |
| 3 | **Vocabulary import / export file** | Own UTType document, Files / AirDrop, review sheet (port `HexWords*`) | No (app) | Low | No | S | 2 | [Spike] Hex | No |
| 4 | **Learn from dictation edits** | Remember each dictation by its surrounding text; diff on `textDidChange` / hide; a substitution seen twice and never contradicted is auto-applied and added to hints; "What Aere learned" list with switches (port `DictationEditTracker`, `DictationEditInference`) | Yes | Low (on device, 5.1.1 disclosure) | No | M | 4 | [Spike] Hex; [Community] Typeless 2.9, Wispr Canto | No |
| 5 | **Dictation history and Paste last** | App Group ring buffer (20 items / 7 days, opt-out); app list with search; long-press on the mic → Paste last; never from secure fields | Yes | Low | No | S | 4 | [Community] Wispr, VoiceInk, Typeless | No |
| 6 | **Control Center / Lock Screen / Action Button dictation** | Widget extension: `ControlWidget` + `AudioRecordingIntent` + `LiveActivityIntent`; the app records (Parakeet in the app), cleans up, copies to `UIPasteboard` or saves to history; Live Activity Stop/Cancel. Port `HexDictationControl`, `DictateWithHexIntent` | n/a (app) | Low (Hex and Wispr shipped it); 2.5.4 only if background audio is declared, so record with the Live Activity in front | Yes (Action Button, Live Activity) | M | 4 | [Spike] Hex source; [Community] Wispr, Monologue | Device |
| 7 | **App Shortcuts / Siri** ("Dictate with Aere", "Clean up text", "Translate text") | `AppShortcutsProvider`; text intents run Foundation Models in the app | n/a | Low | No | S | 3 | [Spike] Hex `HexIntents.swift` | No |
| 8 | **✨ Proofread / Rewrite typed text** | Chip when the sentence before the cursor is long or there is a selection; `documentContextBeforeInput` (partial context; Aere's `TrackpadTextMap` knows the limits) → Foundation Models → replace + Undo. Tap-triggered only. Opt-in PCC for longer text | Yes | Low on device; Med for cloud (5.1.1/5.1.2 disclosure) | FM on device | M | 4 | [Community] Grammarly, SwiftKey, Typewise, Apple iOS 27 | No |
| 9 | **Help me write / reply to copied message** | User copies the incoming message → chip "Reply" → Foundation Models drafts 2–3 replies in the bar → insert. Clipboard read only on tap | Yes | Low | FM | M | 3 | [Community] Typeless, Apple Smart Reply, iTranslate pattern | No |
| 10 | **Dictation language picker plus chips** | Automatic = first preferred language Apple supports; recents; `DictationTranscriber` fallback; language chip in Aere's existing tray (port `DictationLanguageSwitch`) | Yes | Low | Speech models | M | 4 | [Spike] Hex | No |
| 11 | **Multilingual Parakeet (v3 / Ultra) in the keyboard** | FluidAudio v3 models (632 MB) on 6 GB+ iPhones, picked per language; code-switching within a sentence | Yes | Low | Yes | M | 3 | [Spike] Hex `ParakeetUltraModel` | Device memory |
| 12 | **Live words into the field** | Type volatile words with insert / delete of the changed tail (or marked text, see 05); clear before the final text; **Send detection** (field emptied and still empty 0.3 s) keeps the mic on for the next message | Yes | Low | ASR | M | 4 | [Spike] Hex `LiveFieldTyping`; [Community] Apple, Gboard | Device |
| 13 | **Snippets by voice** | My Info → named snippets ("my address", "Zoom link"); the pipeline replaces a spoken trigger ("insert my Zoom link") before cleanup; also offered as bar chips | Yes | Low | No | S | 4 | [Community] Wispr snippets | No |
| 14 | **Deterministic spoken formatting** | Port Hex `SpokenLists`, `SpokenNumbers`, spoken "@" and counts, with their guard-sentence tests, before the LLM; also the fallback when FM is unavailable | No | Low | No | S | 3 | [Spike] Hex (MIT) | No |
| 15 | **Cloud "Max quality" via Apple PCC** | `PrivateCloudComputeLanguageModel()` in `LanguageModelSession` for long cleanup and rewrites; handle `quotaLimitReached`, `networkFailure`; offline → on device | Yes (network) | Low–Med: 5.1.1 disclosure; PCC is Apple's own | Yes | S–M | 3 | [Spike] SDK header; [Doc] WWDC26 guide | **Yes**: keyboard eligibility, latency, entitlement |
| 16 | **BYOK cloud ASR / LLM** (OpenAI, Groq, Deepgram, Anthropic) | Key in the app (Keychain, shared access group); keyboard posts the audio or text over URLSession on ✓ only; never from sensitive fields | Yes (network) | Med: 5.1.2(i) third-party AI disclosure and consent; the privacy label changes | No | M | 2 | [Community] Superwhisper, VoiceInk, Spokenly | No |
| 17 | **Aere-run cloud ASR / LLM** (Wispr model) | Own proxy, ZDR contracts, subscription | Yes | Med (5.1.1, 5.1.2, 3.1.1 IAP) | No | L | 2 | [Community] Wispr, Aqua | No |
| 18 | **Translate typed text** (before sending) | Chip "→ ES" on the sentence before the cursor; `TranslationSession(installedSource:target:)` (Aere already uses it for dictation) | Yes | Low | Packs | S | 3 | [Community] Gboard, SwiftKey, Yandex | No |
| 19 | **Translate copied incoming message** | On tap read `UIPasteboard.string`, translate, show in a bar panel (not inserted) | Yes | Low | Packs | S | 3 | [Community] iTranslate | No |
| 20 | **Automatic style by field** (replaces per-app styles lost in 26.4) | Heuristic from readable traits: `returnKeyType == .send` → Casual; `.emailAddress` / multi-line / Mail → Professional; plus a sticky manual choice that resets after 15 min (Wispr's pattern) | No | Low | No | S | 3 | [Doc] traits; [Community] Wispr Quick Style Switcher | No |
| 21 | **Lockdown Mode fallback** | Detect a `getUserMedia` failure → bar notice "Lockdown Mode blocks keyboard dictation" + Open Aere (app records, clipboard) | Yes | Low | Yes | S | 2 | [Community] Wispr docs; Lockdown disables gUM/Web Audio | Device |
| 22 | **Voice isolation and mic choice** | `getUserMedia({echoCancellation, noiseSuppression, deviceId})` | Yes | Low | Yes | S | 2 | [Spike] Hex | Device |
| 23 | **Whisper / quiet mode** | Higher gain (`autoGainControl` or a Web Audio gain node) plus a lower VAD threshold | Yes | Low | Yes | S | 2 | [Community] Wispr | Device |
| 24 | **Pause / resume long dictation** | Pause button stops feeding the analyzer and buffer and keeps the page alive; resume continues one transcript | Yes | Low | ASR | S | 3 | [Community] Superwhisper review complaint; Yaps long-form | No |
| 25 | **Delete-swipe by word** | Hold delete, slide left: one word per key width; slide back retypes (port `DeleteWordSwipe`) | No | Low | No | S | 3 | [Spike] Hex; Gboard Android | No |
| 26 | **Emoji shortcodes** `:pizza` | Port `EmojiShortcode` over Aere's emoji search index | No | Low | No | S | 2 | [Spike] Hex | No |
| 27 | **One-handed mode** | Narrow the keyboard to one side with an arrow to swap; the bottom-row editor already sizes keys | No | Low | No | S | 2 | [Community] Apple, Gboard, Grammarly 16.0 | No |
| 28 | **Number pad with phone letters / web-search "." key** | Own pad in `.numberPad` / `.decimalPad`; "." beside space in `.webSearch` | No | Low | No | S | 2 | [Spike] Hex | No |
| 29 | **Auto-start on switch** | `documentIdentifier` equal to the last hide, and no host background since → start after 0.8 s | Yes | Low | Yes | S | 2 | [Spike] Hex (unproven on device) | Device |
| 30 | **Keycap colors** | Theme only the keycaps, pop-ups and labels; the background stays system glass | No | Low | No | S | 2 | [Spike] Hex Labs | No |
| 31 | **GIF / sticker search** | Tenor/GIPHY API → copy the image to `UIPasteboard` → "Paste" coach | Yes (network) | Med: 5.1.1 (queries to a third party), 1.1 content filtering | No | M | 2 | [Community] GIPHY, Tenor, Gboard | No |
| 32 | **Clipboard of Aere's own copies** | Keep only what the user copied *with Aere's* Copy/Cut actions (no pasteboard sniffing); pinned clips chip | Yes (App Group) | Low (Med if it reads other apps' clipboard) | No | S | 3 | [Community] SwiftKey; see 05 | No |
| 33 | **Read aloud** (proofread by ear) | `AVSpeechSynthesizer` in the keyboard on tap | Yes? | Low | Yes | S | 1 | [Community] Yaps | **Yes**: audio output in the extension |
| 34 | **Multi-language layouts and bilingual autocorrect** | Port Hex layouts plus per-language LMs (the size budget matters) | No | Low | No | L | 2 (owner is English) | [Spike] Hex | No |
| 35 | **Warm session (background mic) for an instant cloud or bounce path** | App `UIBackgroundModes: audio`, Darwin + App Group commands | Yes | **Med: 2.5.4** (reviewers must see the recording purpose; orange dot) | Yes | M | 1 (Aere doesn't need it) | [Community] Grammarly, Hex | No |
| 36 | **Feedback form, What's New, consented typing logs** | In-app form to Aere's endpoint; What's New sheet; 2.5.14 consent | n/a | Low (privacy label) | No | S | 2 | [Spike] Hex | No |
| 37 | **Inline ghost-text completion** | `setMarkedText` of the predicted tail, then `unmarkText` / delete; hosts draw marked text underlined | No | Low | No | M | 3 | [Doc] header; [Test] rendering | **Yes**: see 05 |

---

## 4. Dead ends (don't retry)

- **Host-app identity after iOS 26.4** (for per-app styles or auto-return). There's no API; FB22247647 was answered "No" [DTS 826851]. Wispr removed its per-app styles. Typeless and Willow still *claim* per-app tone. Treat those as unverified or as trait-based heuristics, not a hidden API [Community].
- **Auto-return to the host app after an app bounce.** Gone since 26.4 [DTS/Community]. Wispr's "native switchback for Claude, ChatGPT…" most likely opens *those* apps' URL schemes. Under 4.4.1 a keyboard flow that opens third-party apps is risky, and Aere doesn't need a bounce anyway [Test].
- **System dictation from a third-party keyboard on the iPhone Duo.** The system mic key lives inside Apple's keyboard there, and there is no API to trigger it [DTS 854736]. Aere's own dictation is the only route.
- **AutoFill, passkeys and OTP from the keyboard.** These are system-only; see the earlier docs. Hex uses the same "switch to Apple's keyboard" chip Aere has.
- **`conversationContext` for smart replies.** It was nil for a third-party keyboard in the earlier spike with Full Access off. Recheck with Full Access on before giving up [Spike, earlier doc].
- **Inserting images or GIFs directly.** `UITextDocumentProxy` inserts text only; every GIF keyboard uses the clipboard [Community].
- **Gboard iOS as a parity bar.** It's frozen at the 2022 release, so use Android Gboard (05).
- **Copying Wispr's cloud latency stack.** An in-house ASR plus Baseten p99 tuning is a company-sized effort. PCC or BYOK gets most of the LLM value.

## 5. Open questions for the owner

1. **Cloud tier.** Is the first step Apple PCC only (free, Apple's privacy story), or BYOK as well? An Aere-run server means a subscription and 5.1.2 consent screens.
2. **Edit by voice.** Should it be a separate "Edit" chip (Aqua) or detected automatically from what you say (Rambler)? Auto-detection risks rewriting text you meant to dictate.
3. **Languages.** Do you dictate or type in anything besides English? That decides whether #10/#11/#34 matter.
4. **Action Button / Control Center** (#6): worth a widget extension target now, or after the App Store launch?
5. **History** (#5): is a local 7-day transcript history acceptable for Aere's privacy story ("nothing stored") if it is opt-out, or should it be opt-in?
6. **Positioning.** Hex is the closest twin (free, on-device, same engine). Should Aere's App Store pitch lead with smarter typing (neural predictions, trackpad) and Rambler-style styles, which Hex lacks?

---

## Sources

- **Hex:** source at commit `bfa2520` (`ios/docs/*.md`, `HEXMobile/HexIntents.swift`, `HEXActivity/HexControlIntents.swift`, `HEXShared/FullKeyboard/*`); [App Store](https://apps.apple.com/us/app/id6836837368).
- **Wispr Flow:**
  - [App Store](https://apps.apple.com/us/app/id6497229487), [What's new](https://wisprflow.ai/whats-new), [March 2026](https://wisprflow.ai/whats-new/march-2026)
  - [Keyboard setup](https://docs.wisprflow.ai/articles/7453988911-set-up-the-flow-keyboard-on-iphone), [iOS 26.4](https://docs.wisprflow.ai/articles/6269634092-adapting-to-ios-26-4), [Action Button](https://docs.wisprflow.ai/articles/4500510662-set-up-the-action-button-for-flow-on-iphone)
  - [Data controls](https://wisprflow.ai/data-controls), [Privacy Mode](https://docs.wisprflow.ai/articles/6274675613-privacy-mode-data-retention), [Canto 1](https://wisprflow.ai/canto-1-results), [Baseten](https://www.baseten.co/resources/customers/wispr-flow/)
- **Other dictation keyboards:**
  - Superwhisper: [App Store](https://apps.apple.com/us/app/superwhisper/id6471464415), [iOS 26.4](https://superwhisper.com/docs/common-issues/ios-26-keyboard-changes), [benchmarks](https://superwhisper.com/benchmarks)
  - Willow: [TechCrunch](https://techcrunch.com/2025/11/12/willows-voice-keyboard-lets-you-type-across-all-your-ios-apps-and-actually-edit-what-you-said)
  - Aqua: [App Store](https://apps.apple.com/us/app/id6759074969)
  - Typeless: [App Store](https://apps.apple.com/us/app/id6749257650)
  - Spokenly: [iPhone](https://spokenly.app/dictation-for-iphone)
  - VoiceInk: [App Store](https://apps.apple.com/us/app/id6751431158)
  - Monologue: [launch](https://every.to/on-every/introducing-monologue-for-ios)
  - Yaps: [launch](https://www.yaps.ai/blog/yaps-ios-app-launch)
  - Grammarly: [STT help](https://support.grammarly.com/hc/en-us/articles/46245126716941-Introducing-speech-to-text), [App Store](https://apps.apple.com/us/app/id1158877342), [tech specs](https://grammarly.com/technical-specifications)
- **General keyboards:** Gboard iOS [App Store](https://apps.apple.com/us/app/id1091700242), SwiftKey [App Store](https://apps.apple.com/us/app/id911813648), [Rambler](https://support.google.com/gboard/answer/17468539?hl=en), [iTranslate Keyboard](https://itranslate.com/keyboard-extension/), [Yandex translate](https://www.yandex.com/support/keyboard-ios/en/translate), [GIPHY Keys](https://techcrunch.com/2016/05/03/giphy-launches-a-keyboard-for-ios-called-giphy-keys).
- **Apple:**
  - iOS 27: [TechCrunch dictation](https://techcrunch.com/2026/06/08/apple-introduces-systemwide-dictation), [9to5Mac Advanced Dictation](https://9to5mac.com/2026/06/12/ai-advanced-dictation-preview-ios-27-beta/), [MacRumors Writing Tools](https://www.macrumors.com/2026/06/08/apple-intelligence-gains-smarter-writing-tools/), [TechCrunch tidbits](https://techcrunch.com/2026/06/09/ios-27-features-we-didnt-see-on-stage/)
  - PCC: [WWDC26 Apple Intelligence guide](https://developer.apple.com/wwdc26/guides/apple-intelligence/), [MacRumors State of the Union](https://macrumors.com/2026/06/09/apple-outlines-major-ai-and-developer-tool-updates)
  - SDK: `FoundationModels.swiftinterface`
- **Forums:** [843118](https://developer.apple.com/forums/thread/843118), [854736](https://developer.apple.com/forums/thread/854736), [826849](https://developer.apple.com/forums/thread/826849), [826851](https://developer.apple.com/forums/thread/826851).
- **Lockdown Mode web restrictions:** [sevarg analysis](https://sevarg.net/2022/07/20/ios16-lockdown-mode-browser-analysis), [9to5Mac](https://9to5mac.com/2022/07/25/lockdown-mode-ios-16-restricts-web-browsing/).
