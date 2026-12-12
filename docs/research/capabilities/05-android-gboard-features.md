# 05: Android keyboard smart features (Gboard on Pixel first), and what Aere can copy on iOS

Date: 2026-11-26. iOS 27.x, Xcode 27.3 beta, iOS 27.3 SDK.
Builds on `smart-features-and-autofill.md`, `password-manager-sheet-and-chips.md`, `suggestion-bar-chips.md` and `hex-and-on-device-stt.md`. It doesn't repeat their API details; it points to them.

Tags:
- **[Doc]** Apple docs, SDK headers, the App Review Guidelines, or Google/Android developer docs.
- **[DTS]** an Apple engineer on the forums.
- **[Spike]** verified this pass. No spikes were run this pass; the SDK header greps count as [Doc].
- **[Community]** vendor help pages for Android products, press, blogs, other keyboards' source code.
- **[Test]** plausible, unverified.

Google's help pages count as [Community] here: they document Android products, not iOS.

---

## 1. TL;DR

1. **What makes Pixel feel smart in late 2026 is mostly voice:**
   - Standard voice typing streams words into the field as you speak.
   - It takes spoken edit commands ("delete", "clear", "undo", "send", "stop", "next").
   - **Rambler** (Gemini, Pixel 10/11, since the November 2026 Pixel Drop) adds filler removal, resolving changes of mind, rewriting by voice ("make this sound more professional", "change Saturday to Sunday"), switching languages mid-sentence and emoji on request.
   - Rambler is **not** real-time: its text appears only when you finish, like Aere's.
2. **Aere already matches Rambler's core.** Fillers, changes of mind, styles, spoken symbols and emoji, push-to-talk and Translate What I Say all ship today.
   - **The two biggest gaps to Pixel are:**
     - (a) **live words in the field** while dictating. Aere shows them only in the bar.
     - (b) **spoken commands and spoken edits** ("delete that", "send", "change X to Y", a tone request at the end of a dictation).
   - Both are feasible. (a) uses `textDocumentProxy.setMarkedText`/`unmarkText` (iOS 13+, in the 27.3 header [Doc]). At least four open-source voice keyboards already stream this way [Community]. (b) builds on `DictationCleaner` plus `documentContextBeforeInput`.
3. **"Send" by voice is only partly possible.** A keyboard can't press the host's Send button. It can insert `"\n"`, which sends only where the field's `returnKeyType` is `.send` (readable [Doc]). Most iOS chat apps use a separate Send button, so the command often won't work.
4. **Gboard's clipboard is the next biggest habit:**
   - The newest copy appears as a chip in the strip, and you pin items in a history panel. Unpinned items are kept for 1 hour [Community].
   - Aere today has only "Paste code" and "Paste link".
   - iOS allows a fuller version with Full Access: a chip for any fresh copy, chips for the parts `detectPatterns` finds (phone, address, email, link), and a history of items Aere saw or copied itself. Pinned items persist.
   - Android lets the default keyboard watch every copy. On iOS the keyboard can't see copies made while it's hidden, and reads raise the "Allow Paste" prompt.
   - **New in the iOS 27.3 SDK:** `UIPasteboard` gains a `concealed:` option and `UIPasteboardOption.concealed` [Doc, header]. A history must skip concealed items (copied passwords). Whether a reader can tell an item is concealed is [Test].
5. **Gboard Writing tools have direct iOS equivalents in Foundation Models:**
   - The tools are Proofread, Rephrase, Professional, Friendly, Emojify, Elaborate and Shorten, behind a ✏️✨ button in the strip, with "Use this" and Undo [Community].
   - Gboard's older one-tap **"Fix it"** chip inline with suggestions also maps over.
   - Earlier docs record that the owner **declined AI rewrite**. This brief asks for Android-class features, so it's open question #1.
6. **Not possible on iOS, so don't retry. Cloud doesn't help; these are about access, not compute:**
   - Inline Autofill chips (passwords, passkeys, cards).
   - Smart Reply from the conversation or notifications (`conversationContext` is nil for third-party keyboards [Spike, earlier doc]).
   - Magic Cue and Now Nudge style cross-app context.
   - Pixel 11 "Personalized suggestions" (it reads a screenshot of the screen).
   - Circle to Search, Live Translate in calls, floating keyboard, host-drawn spell-check underlines, and Emoji Kitchen or Genmoji inserted inline.
7. **Cheap Gboard gestures Aere lacks (all feasible, no Full Access):**
   - **Slide left from delete** to delete whole words, with a restore chip.
   - A **text-editing panel**: arrows, word and line jumps, start and end, Aere's own select, Copy/Cut/Paste, "Clear all".
   - **One-handed mode.**
   - **Long-press symbols on letters** (a → @).
   - **Inline `:emoji` search** (HeliBoard).
8. **Pixel's voice typing spells contact names correctly.** Aere can come close by passing `UILexicon` contact names, learned words and My Info as `AnalysisContext.contextualStrings` to SpeechAnalyzer. Aere passes no contextual strings today (grep). Parakeet would need its own vocabulary boost [Test].
9. **Translate while typing** (Gboard's toolbar Translate) is feasible:
   - Aere already runs `TranslationSession(installedSource:target:)` inside the keyboard for Translate What I Say (`Shared/DictationTranslation.swift`).
   - The typed version needs an Aere-owned compose buffer, with the translation streamed into the host as marked text.
10. **Cloud is now allowed (owner update), so Gemini-class quality is reachable, opt-in. See section 2.8.**
    - iOS 27 adds **`PrivateCloudComputeLanguageModel`** to Foundation Models: 32K context, reasoning levels, no API key, a per-user daily quota counted against iCloud, free for apps under 2M downloads after applying [Doc: WWDC26 session 319, 27.3 swiftinterface].
    - The header has no extension-unavailable marker, but **whether a keyboard extension may call it is [Test]**.
    - Third-party clouds work from the keyboard over `URLSession` with Full Access:
      - Gemini, Claude or OpenAI for Rambler-grade rewrites;
      - Deepgram or OpenAI realtime for multilingual, code-switching ASR;
      - GIPHY for GIFs.
    - Each needs a 5.1.1 / 5.1.2 disclosure and per-feature opt-in.
    - Competitors: Google ships the offline **AI Edge Eloquent** dictation app on iOS ("Keyboard coming soon"); SwiftKey dropped Copilot; iOS 27 has Apple's own AI dictation.

---

## 2. Findings

### 2.1 Pixel voice typing (standard, formerly "Assistant voice typing")

What it does [Community: Computerworld 2025 guide, XDA Pixel 6 teardown, Google help 11197787 via search snippets]:
- **Live text.** Words appear in the field as you speak.
  - Auto-punctuation (setting "Add punctuation").
  - Auto-switching between configured languages ("Auto-switch language").
  - "Faster voice typing" downloads an offline engine.
- **Open mic.** Double-tap the mic and it keeps listening until you tap again, leave the keyboard or say **"Stop"**. A single tap also keeps listening through pauses while the keyboard is up.
- **Commands:**
  - **"Delete"** removes the last word or the selected word.
  - **"Clear"** removes the last sentence or fragment; **"Clear all"** empties the field.
  - **"Undo"** reverses the last Delete or Clear.
  - **"Send"** sends in supporting apps (Google Messages, Slack).
  - **"Next" / "Previous"** move between form fields.
  - In Gmail: "Set recipient", "Set subject", Cc.
  - **"Hey Google, type"** starts hands-free.
- **Fix one word.** Tap the wrong word, then say or spell the replacement.
- **Spoken punctuation and emoji:**
  - "comma", "open parenthesis", "new line", "new paragraph" ("enter, enter" gives two breaks).
  - "lol emoji", "heart emoji", "thumbs up emoji" and about ten more.
- **Toolbar mode.** The keyboard can collapse to a draggable voice toolbar, horizontal or vertical.

How it works:
- An on-device RNN-T recognizer on Tensor. Personal-context biasing for contact names is reported, not verified [Community].
- Commands are recognized from the live stream. In practice a command needs to be a separate utterance, so "send" mid-sentence is typed as the word [Community / Test].

Polish that makes it feel smart (from the sources plus common reports; treat details as [Community, not re-verified]):
- Zero-latency feedback: the first words land in the field within a few hundred ms.
- Commands act at once and stay undoable by "Undo".
- The keyboard never makes you confirm. Leaving the field ends the session cleanly.

### 2.2 Rambler (Gemini voice input, Pixel 10/11)

From Google's support page 17468539 [Community]:
- **Requirements:** Pixel 11 and Pixel 10 (not 10a). It reached the Pixel 10 in the November 2026 Pixel Drop. Gboard must be the default keyboard. Internet gives full features; offline gives basic cleanup, punctuation and capitalization only.
- **Interaction:**
  - Tap the mic, speak freely, tap **Done**. Or **hold the mic and release**.
  - "Text appears in the field after capture ends. Nothing is typed in real time."
  - A **glowing animation** shows that Rambler is listening or working.
  - Offline, a **Retry** button appears after you finish.
- **Edits:**
  - A style or tone request at the end of a dictation, or as its own command: "Make this sound more professional."
  - "Change Saturday to Sunday" on text already in the field.
  - Ask for emoji.
  - Tap words to fix them.
- **Languages:** Arabic, English, French, German, Hindi and other Indian languages, Italian, Japanese, Korean, Portuguese, Russian and Spanish, with switching mid-sentence.
- **Privacy:** audio and text are processed by Google temporarily and "not saved". There are usage limits and a safety refusal.
- **How it works:** a mix of on-device and cloud Gemini (TechCrunch) [Community]. It is aimed squarely at Wispr Flow and Typeless.

**Aere vs Rambler:**

| | Rambler | Aere |
|---|---|---|
| Fillers removed, changes of mind resolved | Yes | Yes (`DictationCleaner`, Rambler-style by design) |
| Push-to-talk (hold and release) | Yes | Yes (`pushToTalkThreshold` 0.35 s) |
| Styles, including Casual | Yes | Yes |
| Spoken emoji | Yes | Yes |
| Translate What I Say | — | Yes |
| On-device | Partly | Fully, with Parakeet on the Neural Engine |
| Retry when offline | Yes | Not needed: it never needs a network |
| Voice instructions (a tone at the end, "change X to Y") | Yes | **Missing** |
| Language switching mid-sentence | Yes | **Missing** (English LM and Parakeet v2 are English) |

### 2.3 Gboard Writing tools, Proofread, Smart Compose

- **Writing tools** (Pixel 10 onwards, then other Gemini Nano v2+ phones) [Community: Google help 16515540]:
  - Options: Proofread, Rephrase, Professional, Friendly, Emojify, Elaborate, Shorten.
  - Opened from a ✏️✨ icon in the suggestion strip or the menu.
  - Flow: review the result, tap **"Use this"** to replace the text, **Undo** to restore. While one style loads you can tap another, and it loads instead.
  - Long text is trimmed to a segment you can adjust. In Gmail with no selection it takes the current and previous paragraph.
  - Runs "on your device or in the cloud".
  - After dictating you can say "Rephrase this" or "Make it longer" [Community].
- **Pixel 11 "Personalized suggestions"** [Community: 9to5Google 2026-08-20]:
  - A "Suggested" tab in Writing tools proposes replies.
  - It uses "a snapshot of your screen only at the time of use" plus typing history. Processing goes through Private AI Compute.
  - Only in some chat apps (Messages, Chat, Line); not in the EEA.
- **Beta teardown (May 2026)** [Community: Android Authority]: custom prompts, "help me write", screenshot context, "less robotic" and "make a joke" chips.
- **Proofread** (Pixel 8, 2024) [Community: Google help 14164531, 9to5Google]:
  - A **"Fix it"** chip appears inline with the suggestions when errors are found; tap applies the fixes. Then "More fixes".
  - The chip later turned blue and purple to stand out.
  - Underneath: an LLM served on TPUs in the cloud (ACL 2024 demo paper "Proofread: Fixes All Errors with One Tap", arXiv 2406.04523).
- **Smart Compose and smart completion** [Community: 9to5Google 2020]:
  - In Google Messages and some apps, the next few words appear as a ghost suggestion; **swipe right** to accept.
  - "Smart completion" in almost any app completes the *current word*; tapping **space** accepts it.
  - **Undo autocorrect on backspace** is the companion feature. Aere has it (`tryRevertLastAutocorrect`).

### 2.4 Smart Reply, Magic Cue, autofill

- **Smart Reply in Gboard** (Gemini Nano, Pixel 8 Pro onwards): reply suggestions appear in the strip "in response to incoming messages" in WhatsApp, Line and KakaoTalk [Community: Google blog Dec 2023, 9to5Google]. The keyboard gets the conversation from the platform (Android AiCore / app integration).
- **Magic Cue** (Pixel 10): chips with your flight, order or address pulled from other apps.
  - They showed in Gboard's top row and in app UIs.
  - At I/O 2026 the chip moved to the bottom of the display, likely to work with third-party keyboards [Community].
- **Gemini autofill:** fills forms from "Personal Intelligence", shown in Gboard's strip with a ✨ badge, opt-in [Community: 9to5Google, May 2026].
- **Android inline Autofill** (Android 11+) [Doc, developer.android.com]:
  - The IME declares `supportsInlineSuggestions`. The platform calls `onCreateInlineSuggestionsRequest()`, and the password manager returns `InlinePresentation`s.
  - The IME inflates them as chips **without seeing their contents** until the user picks one.
  - This is how 1Password and Google Password Manager chips appear in Gboard's strip. iOS has no equivalent for third-party keyboards (earlier docs).
- **OTP:**
  - Android apps use the SMS Retriever and User Consent APIs.
  - Google Messages shows "Copy code" in the notification. Gboard then offers the copied code as a clipboard chip [Community].
  - Since Android 15, OTPs are hidden from untrusted notification listeners [Community].

### 2.5 Clipboard (Gboard)

[Community: 9to5Google and Android Central 2019–2021, Android Authority 2026 teardown]
- The newest copy appears in the strip as a chip; tap pastes. Several recent items scroll horizontally. A dismiss button is in testing (August 2026).
- In the clipboard panel, **long-press pins** an item. **Unpinned items are deleted after 1 hour.**
- Recent **screenshots** appear in the clipboard and the strip in supported fields. Copied passwords show as dots.
- Extra chips for parts of copied text (phone, email, address) are widely reported but **not verified** this pass.
- Underneath: Android 10+ lets only the default IME read the clipboard in the background, and the IME listens for clip changes. Android 13 adds `ClipDescription.EXTRA_IS_SENSITIVE` so keyboards hide passwords [Community / Doc-Android].

### 2.6 Everything else in Gboard, Samsung, SwiftKey, AOSP-family

- **Emoji:**
  - Suggestions as you type, and emoji search.
  - **Draw-to-search** for emoji (handwriting).
  - **Emoji Kitchen** mashup stickers: hand-made art, sent as images, Gboard only.
  - GIF and sticker search (Tenor), Bitmoji.
  - On Android, images go through `commitContent` (rich content insertion) [Community].
- **Typing:**
  - Glide typing.
  - **Slide left from the delete key** to select words, then release to delete [Community, not re-verified].
  - Space-bar cursor slide.
  - Long-press letters for symbols (a → @, with hints on keys).
  - A number row.
  - A **text-editing panel**: arrows, select, select all, copy, paste, home and end.
  - One-handed, floating and resize modes.
  - Handwriting mode.
  - Multilingual typing without switching (two or more languages at once).
- **Toolbar tools:**
  - **Translate**: type in your language and the translated text lands in the field live, cloud-backed.
  - **Scan text**: camera OCR.
  - Search (legacy).
  - Themes.
- **Privacy:**
  - **Federated learning** of the next-word model, which Google publicized for Gboard in 2017.
  - **Incognito**: no learning when the app sets `IME_FLAG_NO_PERSONALIZED_LEARNING`, for example Chrome incognito tabs [Doc-Android].
  - A personal dictionary that syncs.
- **Samsung Keyboard (Galaxy AI)** [Community: Samsung support ANS10000943, SamMobile, Samsung ANS10010355]:
  - A ✨ toolbar button opens **Writing Assist / Chat Assist**:
    - Chat translation (the translation appears under your text).
    - Composer: format × tone, refresh, insert or copy.
    - Writing style: Professional, Casual, #social, Emojify and more.
    - Spelling and grammar: replace or copy.
  - Since One UI 7, Writing Assist also works over other keyboards on selected text.
  - **Now Nudge** (S26, One UI 8.5) puts suggestions in the keyboard toolbar: Gallery photos when a friend asks for trip pictures, calendar conflicts and "save to calendar" when a time is mentioned, form autofill, contacts.
  - Live Translate for phone calls is a Phone-app feature, not a keyboard one.
- **SwiftKey Android:**
  - Microsoft's FAQ says the **Copilot and Compose integration was removed**.
  - An **AI voice mode** like Rambler is in beta (Android Authority, September 2026).
  - Standalone SwiftKey accounts ended on 2026-05-31 [Community].
- **HeliBoard (AOSP LatinIME fork; FlorisBoard is similar)** [Community: HeliBoard wiki, read this pass]:
  - Clipboard history with pins; swipe left removes an item.
  - Incognito: no learning and no emoji recents.
  - Toolbar keys with long-press variants: move → word jump, word jump → line start/end, copy → cut, select word ↔ select all, undo ↔ redo.
  - Long-press comma → clipboard, emoji, one-handed, settings, language.
  - **Inline emoji search by typing `:` + words** (CLDR and Signal keywords).
  - Long-press a suggestion to see more or delete it.
  - Select text, then press shift to cycle case.
  - Swipe from shift or 123 to a key for one capital or symbol.
  - Backspace reverts autocorrect; "Remove redundant popups"; TLD popups on "." in URL and email fields.
- **Android platform:**
  - Inline Autofill (above).
  - Stylus handwriting in any field (Android 14, `HandwritingGesture`: Select, Delete, Insert, JoinOrSplit, RemoveSpace, with `getFallbackText()`) [Doc-Android].
  - Rich content `commitContent`.
  - The IME is told about incognito.
  - The default IME gets background clipboard access.
  - I found no Android 17 IME API changes [Community: search found none].

### 2.7 iOS mechanisms that matter here (new this pass, or reused from earlier docs)

- **Marked text: live words in the field.**
  - `UITextDocumentProxy.setMarkedText(_:selectedRange:)` and `unmarkText()`, iOS 13+ [Doc, iOS 27.3 header].
  - Open-source keyboards use it for exactly this: Just Speak To It's issue #1004 "Words appear in the field as you speak: marked-text streaming", plus openless, voicekey and parley [Community].
  - Their recipe:
    - `setMarkedText(interim, selectedRange: end)` on every partial.
    - `setMarkedText(final)` + `unmarkText()` to commit.
    - `setMarkedText("")` + `unmarkText()` to remove.
    - Fall back to plain append if `documentIdentifier` changes or the text before the cursor disagrees.
    - Always unmark when the keyboard goes away.
  - Known risk: "Host apps handle marked text inconsistently". Gmail and Notion quirks were reported. Never leave orphan marked text [Community].
  - Marked text is drawn by the host, usually underlined, like Apple's own dictation and CJK input.
- **Reading the field's intent.** `returnKeyType`, `textContentType`, `grammarCheckingType` (iOS 27), `inlinePredictionType` (iOS 17), `writingToolsBehavior` and `conversationContext` are readable traits [Doc header]. `conversationContext` was nil for a third-party keyboard [Spike, earlier doc].
  - `inlinePredictionType == .no` and `grammarCheckingType == .no` are hosts saying "don't".
  - **Honor them for ghost completions and Proofread.** It's cheap goodwill.
- **Concealed clipboard items (27.3).** `UIPasteboard.setItemProviders(_:localOnly:expirationDate:concealed:)` and `UIPasteboardOption.concealed` are new in iOS 27.3 [Doc header]. Password managers will mark copies as concealed. A clipboard history must never store them. Reader-side detection is [Test]: look for a concealed-type marker in `pasteboardTypes`.
- **Foundation Models:** works in the keyboard (DictationCleaner ships it). Latency and rate-limit notes are in the earlier doc.
- **Translation:** `TranslationSession(installedSource:target:)` works in the keyboard. Aere ships it; the app downloads languages.
- **Speech biasing:** SpeechAnalyzer's `AnalysisContext.contextualStrings` (Hex passes vocabulary this way, per the Hex doc). `UILexicon` already gives contact first and last names and Text Replacements without Full Access [Doc].
- **Opening the host's Send button or another field:** no API. `"\n"` goes through the host's return handling. Moving focus between fields is impossible.
- **App Review 4.4.1 (re-read today):** keyboards must work "without full network access and without requiring full access", "Collect user activity only to enhance the functionality of the user's keyboard", must not "Launch other apps besides Settings", and must not "Repurpose keyboard buttons for other behaviors". Delete-swipe and comma long-press are keyboard behaviors, so they're fine.

### 2.8 Cloud mechanisms (owner update: cloud is allowed, opt-in)

Gboard's best features (Rambler's rewrites, Writing tools, Proofread, Translate, GIFs) partly or fully run in Google's cloud. With cloud allowed, the iOS question is reach, not compute.

**Today's keyboard has no network code.** `URLSession` appears only in the app's Parakeet download. The Whisper client GEMINI.md mentions is gone from `Shared/`.

| Mechanism | What it gives | From the keyboard? | Full Access | Latency / cost | Privacy disclosure |
|---|---|---|---|---|---|
| **Apple PCC: `PrivateCloudComputeLanguageModel`** (iOS 27, FoundationModels) | Same `LanguageModelSession` API as on-device (`@Generable`, tools), 32K context, `ContextOptions(reasoningLevel:)`. Availability reasons are `.deviceNotEligible` / `.systemNotReady`. Errors: `networkFailure`, `quotaLimitReached`, `serviceUnavailable`. `quotaUsage.isLimitReached` / `isApproachingLimit` and `limitIncreaseSuggestion` [Doc: 27.3 swiftinterface, WWDC26 session 319] | **[Test].** There is no `@available(*Extension*, unavailable)` in the interface [Doc]. Like the on-device model it goes through XPC, which works in Aere's keyboard with Full Access today. Unknown: does PCC also need the app's eligibility approval or entitlement in the extension, and can quota UI (`suggestion.show()`) present from a keyboard? | Yes (network, XPC) | No token cost for developers; per-user daily quota, higher with iCloud+. Apple Intelligence devices only. Latency not published; expect about 1–3 s for a short rewrite [Test] | Lowest burden: Apple's PCC guarantees (no retention, verifiable). Still say in the app and privacy label that text goes to Apple's servers when the feature is used |
| **Third-party LLM** (Gemini, Claude, OpenAI, Groq) via HTTPS | Best rewrite, proofread, help me write and reply quality; Gemini matches Gboard's own model family | Yes, with Full Access (`URLSession` in extensions is allowed [Doc]). The API key must not ship in the binary: use an **Aere-run proxy** that holds the key and rate-limits | Yes | About 0.5–2 s for a short rewrite on fast models [Community]. Cost is per token, so it needs a free-tier cap or a subscription | 5.1.1 / 5.1.2: name the processor and get consent before the first send. 5.1.2(i): "You must clearly disclose where personal data will be shared with third parties, including with third-party AI, and obtain explicit permission before doing so" [Doc, re-read today]. Privacy label "data used for app functionality, not linked or linked". Opt-in per feature; never in sensitive roles |
| **Cloud ASR, streaming** (Deepgram, OpenAI realtime, Google STT, AssemblyAI) via WebSocket | Live partials for marked-text streaming; **multilingual and code-switching**, which Parakeet v2 can't do; custom vocabulary (contact names) | Yes: the WebView already gives PCM chunks in Swift; send them on a `URLSessionWebSocketTask` | Yes (mic already needs it) | About 300 ms to the first partial on good networks; per-minute cost | Audio leaves the device: the clearest disclosure of all. Keep Parakeet as the default and make cloud a per-language or "Max accuracy" opt-in |
| **Apple server speech** (`SFSpeechRecognizer` with `requiresOnDeviceRecognition = false`) | Apple's server dictation, more languages | Works in principle with buffers from the WebView [Test in the keyboard]. Apple's per-device request limits apply [Doc] | Yes | Free, rate-limited | Apple processes the audio; disclose |
| **Cloud translate** (Google / DeepL API) | Language pairs Apple's Translation lacks; better idioms | Yes, via HTTPS | Yes | Fast; per-character cost | Disclose |
| **GIF / sticker search** (GIPHY or KLIPY API) | Gboard's GIF tab | Yes. The result can only be **copied** to the pasteboard (no image insert) | Yes | Fast; free tiers with attribution | The search terms go to the provider; disclose |

Rules that apply to every cloud feature:
- **4.4.1:** the keyboard must "remain functional without full network access", so every cloud feature degrades to the on-device path or hides.
- **Full Access:** network needs it [Doc].
- **Sensitive roles:** never send text from them, even if opted in (privacy mode exists).
- **Latency:** a keyboard can't block typing. All cloud calls are tap-triggered or end-of-dictation, with the existing 4 s-style timeout and fallback.

---

## 3. Feature-by-feature verdicts

Abbreviations: **F** Feasible, **P** Partial, **N** Not possible. "Aere" says what ships today (checked in `AereKeyboard/`, `Aere/`, `Shared/`).

### 3.1 Voice

| Android feature | Verdict | iOS mechanism | Aere today |
|---|---|---|---|
| Live words in the field while speaking | **F** [Community evidence; needs a device matrix] | `setMarkedText` streaming of SpeechAnalyzer partials, then `setMarkedText(final)+unmarkText()` with the Parakeet/cleanup text | **No.** The caption shows only in the bar; text is inserted at ✓ |
| Open mic / continuous listening, "stop" | F | WKWebView mic stays live while the keyboard is visible; a stop keyword from the live stream | Partly: tap to start, ✓ to end, 8 s silence auto-stop, push-to-talk |
| "Delete", "clear", "clear all", "undo" | F | `deleteBackward` × n, computed from Aere's own record of what it inserted. "Clear all": move to the end and delete while `hasText` (context is truncated, so loop) | **No** |
| "Send" | **P** | `insertText("\n")` only when `returnKeyType == .send`; otherwise show "Tap Send" | No |
| "Next" / "Previous" field | P / N | "\n" works where `returnKeyType == .next` and the host handles it. "Previous": N | No |
| Tap a word, then say the replacement | P | A keyboard can't see taps in the host. Instead: a "Fix word" chip for the word at the cursor (the user moves the cursor with the trackpad), then dictate a replacement | No |
| "Change X to Y" on existing text | F | Find X in `documentContextBeforeInput`; `adjustTextPosition`, delete, insert; Undo chip. Context is truncated in some hosts, so only visible text | No |
| A tone request at the end of a dictation ("make it more professional") | F | Detect the trailing instruction in `DictationCleaner` and pass it as the style | No (styles are picked from the tray) |
| Spoken punctuation, new line, paragraph | F | — | **Yes** (`SpokenSymbols.swift`) |
| Spoken emoji, "add emoji" | F | — | Yes for named emoji; "add some emoji" is No |
| Auto-punctuation | F | — | Yes (Parakeet + cleanup) |
| Offline model | F | — | **Yes** (Parakeet TDT v2 + Apple) |
| Fillers and changes of mind (Rambler) | F | — | **Yes** |
| Language switching mid-sentence | P | SpeechTranscriber per locale; Parakeet v2 is English-only. Code-switching needs a multilingual model (Parakeet v3 is 25 languages but too big for the keyboard per the Hex doc) | No |
| Contact names spelled right | F [Test] | `contextualStrings` from `UILexicon` + learned words + My Info (SpeechAnalyzer). Parakeet needs a FluidAudio vocabulary boost or a post-pass against the lexicon | No |
| "Hey Google, type" hands-free start | N | No wake word from a keyboard. The closest is an App Intent / Shortcut that opens the app's recorder; not inline | — |
| Voice toolbar (keyboard collapses to a draggable bar) | P | A keyboard can shrink its own height but can't float. A compact "voice-only" height with a big mic is possible | No |

### 3.2 Writing help

| Android feature | Verdict | iOS mechanism | Aere today |
|---|---|---|---|
| Proofread / "Fix it" chip | F | Foundation Models guided output on the sentence or field context. A "Fix it" chip in slot 1 when a cheap pre-check (UITextChecker + the autocorrect decoder) flags errors. Undo chip. Honor `grammarCheckingType` | No |
| Writing tools: Rephrase, Professional, Friendly, Emojify, Elaborate, Shorten, "Use this", Undo | F | Foundation Models. Replace the selection via `insertText`, or the sentence via deletes and inserts. Show results in a panel inside the keyboard (taller keyboard), as Gboard does | No (owner declined AI rewrite earlier; question 1) |
| Personalized suggestions from the screen | N | No screen access | — |
| Smart Reply to incoming messages | N / P | `conversationContext` is nil. P: "✨ Reply" to a *copied* message | No |
| Smart Compose (multi-word ghost text) | P | No gray ghost text in the host. Marked text would be underlined and real content (search fields fire on it), so don't use it for this. Instead: a phrase chip in the bar ("see you tomorrow →"), accepted with a tap | No (single-word predictions only) |
| Smart completion (space accepts the completed word) | F | Already close: the autocorrect decoder completes on space when confident | Mostly yes |
| Undo autocorrect on backspace | F | — | **Yes** |
| Samsung Composer / "help me write" | F | Foundation Models from a short prompt typed into Aere's own buffer | No |
| Summarize (Gemini Nano) | P | Foundation Models on copied text; low value inside a keyboard | No |

### 3.3 Clipboard, autofill, codes

| Android feature | Verdict | iOS mechanism | Aere today |
|---|---|---|---|
| Newest copy as a chip | F (FA) | `changeCount` + `hasStrings` → "📋 Paste" chip; read on tap | Only for codes and links |
| Chips for the parts of copied text | F (FA) | `detectPatterns` (silent) for phone, email, address, link, flight, tracking; `detectedValues` on tap | Code and link only |
| History panel with pins | P (FA) | Aere can only record items it saw while visible, or copied itself (two-thumb Copy/Cut). Store in the App Group, encrypted, unpinned for 1 h. Skip concealed (27.3) and sensitive roles | No |
| Recent screenshots in the strip | P (FA + Photos permission) | PhotoKit fetch of the newest screenshot; tap copies the image to the pasteboard; the user pastes. Watch memory | No |
| Inline Autofill (passwords, passkeys, cards, addresses) | **N** | No API. Keep the 🔑 switch chip and the "touch and hold › AutoFill" coach line (earlier docs) | 🔑 chip yes |
| OTP from SMS | N / P | P: "Paste code" after the user copies the code | **Yes** (Paste code) |
| Gemini / Magic Cue / Now Nudge personal chips | P | My Info (shipped). Contacts via the picker or `CNContactStore` (spike). Calendar and photos need permissions; low value | My Info yes |

### 3.4 Emoji, images, handwriting

| Android feature | Verdict | iOS mechanism | Aere today |
|---|---|---|---|
| Emoji suggestions while typing | F | — | **Yes** |
| Emoji search | F | — | **Yes** (panel) |
| Inline `:emoji` search in the strip (HeliBoard) | F | Reuse the emoji table; `:` + letters → emoji chips | No |
| Draw an emoji to find it | P | Strokes → a small classifier (own model) | No; low value |
| Emoji Kitchen stickers | N inline, P via copy | Google's art is Google's (5.2.1). Own art would need copy-to-pasteboard and a manual paste. Skip | — |
| GIF / sticker search | P | **Cloud**: GIPHY / KLIPY over the network with Full Access; tap copies to the pasteboard and the user pastes (no image insert). Opt-in now that cloud is allowed | No |
| Bitmoji / Genmoji | N | `insertText` is `String` only; no adaptive glyphs through the proxy [Doc header] | — |
| Handwriting typing | P | PencilKit strokes → Vision text recognition (offline) inside the keyboard | No; low value on iPhone |
| Scan text (camera OCR) | N | No camera in the keyboard; teach the host's edit menu › Scan Text | — |

### 3.5 Typing, gestures, layout

| Android feature | Verdict | iOS mechanism | Aere today |
|---|---|---|---|
| Glide typing | F | — | **Yes** |
| Slide left from delete to delete words, with a restore chip | F | Word boundaries from `documentContextBeforeInput`. Preview the doomed words in the bar (the host can't be highlighted); delete on lift; "Restore" chip | No (hold-delete speeds up to words) |
| Space-bar cursor | F | — | **Yes**, vertical too |
| Text-editing panel | P | Arrows and jumps via `adjustTextPosition`. Select via Aere's own selection strip. Copy/Cut (FA)/Paste. "Select all": N (no host selection); "Copy all" via the KeyboardKit full-context walk is P | Partly: the two-thumb selection strip has Delete/Cut/Copy/Dictate |
| Undo/redo of typing | P | Aere-owned undo of its own last inserts. The host's `UndoManager` is unreachable | Undo Cleanup and autocorrect revert only |
| Select text + shift cycles case | P | On `selectedText`, replace via `insertText` [Test per host] | No |
| One-handed mode | F | Narrower key grid docked left or right within the keyboard's width | No |
| Floating keyboard | N | The system owns the window | — |
| Split | F | — | **Yes** (Duo unfolded) |
| Resize / key height | F | — | **Yes** (S/M/L/XL) |
| Number row | F | — | **Yes** |
| Long-press digits | F | — | **Yes** (top-row digit hints) |
| Long-press symbols on letters (a→@, s→#…) with hints | F | `KeyboardLayoutData.alternates` | Accents and digits only |
| Swipe from shift or 123 to a key for one character | F | — | **Yes** for 123 ("Quick numbers"); shift [unchecked] |
| TLD popup on "." in URL and email fields | F | — | Partly (email domain chips) |
| Long-press a suggestion: more options / delete | F | — | Hold adds to the dictionary; delete a learned word: [unchecked] |
| Multilingual typing without switching | P | Per-language LMs memory-mapped; `NLLanguageRecognizer` picks. 15 MB per language; size budget question | No (English only) |
| Themes | P | The system frame can't be painted (removed) | Removed by design |

### 3.6 Translate, search, privacy

| Android feature | Verdict | iOS mechanism | Aere today |
|---|---|---|---|
| Translate as you type (toolbar) | F | Aere-owned compose buffer in the bar (keys type into it, as emoji search does). `TranslationSession` per word boundary, debounced; the result streams into the host as marked text; commit on ✓ | Dictation only (Translate What I Say) |
| Translate the selection or a copied message (Samsung Chat translation) | F | `TranslationSession` on `selectedText` or the clipboard (tap); show the result in the bar; Replace / Insert | No |
| Live Translate in calls | N | The keyboard isn't up during calls; no call audio | — |
| Google Search in the keyboard | P | Network; low value | — |
| Circle to Search / screen context | N | — | — |
| Personal dictionary learning | F | — | **Yes** (learned words, touch model, reset) |
| Federated learning | Not needed | On-device personalization already; no server | — |
| Automatic incognito in private fields | P | No iOS incognito signal from Safari private tabs. Auto for sensitive roles; add a manual 🕶 toggle | Sensitive-role privacy mode yes; manual toggle no |
| Smart suggestions: contacts, location, calendar availability | P | Contacts: picker (no permission) or `CNContactStore` (FA + permission, spike). Location: FA + permission, but geocoding needs the network. Calendar: EventKit isn't in the keyboard's Full Access list [Doc earlier]; the app could write free/busy to the App Group when opened (stale) | No |

---

### 3.7 What changes with cloud allowed

Unless a row above says otherwise, its mechanism runs **on-device**. With cloud allowed, these verdicts or quality levels move:

| Feature | Without cloud | With cloud: mechanism |
|---|---|---|
| Rambler-grade rewrite and voice edits ("make it professional", "change X to Y", long dictations) | F, on-device FM (8K context on iOS 27; weaker model) | F, better: **PCC** (32K, reasoning; keyboard support [Test]) or a Gemini / Claude / OpenAI call via an Aere proxy |
| Writing tools, Proofread, Help me write, Composer | F, on-device FM | F, better: PCC or a cloud LLM, same UI |
| ✨ Reply to a copied message | F, on-device FM | F, better: PCC / cloud |
| Language switching mid-sentence in dictation | P | **F**: cloud streaming ASR with code-switching (Deepgram / OpenAI / Google) |
| Other languages' dictation quality | P (Apple SpeechTranscriber per locale) | F: cloud ASR, or Apple server `SFSpeechRecognizer` [Test] |
| Translate as you type, rarer pairs | F for pairs Apple's Translation covers | F for more pairs: cloud translate API |
| GIF / sticker search | P ("breaks on-device stance") | **F (copy and paste only)**: GIPHY / KLIPY |
| Google-style search in the keyboard | P | F but low value (4.4.1 allows network with Full Access; must degrade offline) |
| Contact / place smart chips needing geocoding ("I'm at…") | P (no network geocoding) | F: `CLGeocoder` with Full Access + location permission (spike the permission prompt in a keyboard) |
| Smart Reply from the conversation, Magic Cue, screen context, inline Autofill, host Send button, floating keyboard | N | **Still N**: they need access, not compute |

## 4. Pixel polish to copy (the "feel")

Details that make Pixel feel smart, with an Aere design for each:

1. **Words appear where you're looking.**
   - Pixel puts words in the field, not in a caption.
   - Aere: stream SpeechAnalyzer partials as marked text from the first partial (~0.3–0.5 s). On finish, swap in the Parakeet + cleanup text in one `setMarkedText(final)` + `unmarkText()`, then show **Undo Cleanup** (it exists).
   - Keep the bar caption as a fallback in hosts where marked text misbehaves. Detect that from `documentContextBeforeInput` not ending with the marked string after one run-loop turn.
2. **Commands never need confirmation and are always undoable.**
   - "Delete", "clear", "clear all" act at once; "undo" reverses them.
   - Aere: keep a per-session edit ledger (what Aere inserted and deleted), so "undo" is exact. Show a one-line bar message: "Cleared last sentence · Undo".
3. **A command is a command only when said on its own.**
   - "send" mid-sentence is a word.
   - Aere already has a boundary rule for spoken symbols (`SpokenSymbols.swift`, "a command at a pause"). Reuse it. Live SpeechAnalyzer results carry audio time ranges, so pause detection can use real gaps [Doc, Test].
4. **One tap fixes.**
   - The "Fix it" chip sits inline with the predictions and only shows when there's something to fix.
   - Aere: run a cheap check on each sentence end (`.`, `?`, `!`, return): `UITextChecker` misspelled ranges plus decoder disagreement. Show "✨ Fix 2" in slot 1 only then. The LLM runs only on tap.
5. **Results replace in place with Undo, and you can switch style while one loads.**
   - Aere: tapping another tone cancels the in-flight session (`Task.cancel`) and starts the new one. Show a shimmer in the slot.
6. **The clipboard is "just there".**
   - The newest copy shows in the strip with no extra tap; it fades after a while.
   - Aere: one "📋 <first 20 chars>" chip in slot 1 for 120 s after a `changeCount` change (silent). Tap pastes and shows "Allow Paste" once. Long-press opens the history panel.
7. **Delete gestures preview what will go.**
   - Aere: while sliding left from delete, the bar shows the words that will be deleted, struck through, growing word by word. Lift deletes. A "Restore" chip lasts 5 s.
8. **The mic survives pauses.**
   - Pixel doesn't stop at a breath.
   - Aere: the 8 s silence stop is a good default for tap-to-talk. Add **open mic** (double-tap the mic): no silence stop, "stop" or leaving the field ends it, and the orange dot stays lit by design.

---

## 5. Candidate list (ranked by value for someone coming from a Pixel)

| # | Idea | How it works (the API/trick) | Runs (on-device / cloud) | Full Access? | App Review risk | Device-only? | Effort | User value (1-5) | Evidence tag | Spike needed? |
|---|---|---|---|---|---|---|---|---|---|---|
| 1 | **Live dictation in the field** | `setMarkedText` streaming of `DictationTranscriber` partials; final Parakeet/cleanup swap with `setMarkedText(final)+unmarkText()`; fallback to append; unmark on `viewWillDisappear` / `textWillChange` from outside | On-device (SpeechAnalyzer partials + Parakeet); cloud ASR optional for live partials in other languages | Yes (mic already needs it) | Low (public API, 2.5.1 fine) | Yes: speech models and real hosts | M | 5 | [Doc] API, [Community] 4 keyboards | **Yes**: host matrix (Messages, Notes, Mail, Gmail, WhatsApp, Slack, Safari, Notion, Google Docs) |
| 2 | **Spoken commands**: delete, clear, clear all, undo, stop, new paragraph, send (only with `.send`) | Keyword spotting on live results at pause boundaries; an edit ledger for exact deletes and undo; `returnKeyType` gate for send | On-device | Yes | Low. "Send" inserts `\n` only; no host button pressing | Yes (speech) | M | 5 | [Community] Pixel; [Doc] traits | Yes, small: false-trigger rate on dev clips |
| 3 | **Voice edits and tone at the end** ("change Saturday to Sunday", "make it more professional", "add emoji") | `DictationCleaner` detects a trailing instruction; "change X to Y" via context search + `adjustTextPosition` + replace; Undo | On-device FM; **cloud** (PCC or Gemini/Claude via the Aere proxy) for better rewrites | Yes (FM via XPC) | Low | Yes (FM) | M | 4 | [Community] Rambler | Yes: context truncation per host |
| 4 | **Clipboard v2**: chip for any fresh copy, chips per detected part, history panel with pins (Aere-seen and Aere-copied items, 1 h expiry, skip concealed) | `changeCount`, `detectPatterns`, read on tap; App Group store, encrypted; iOS 27.3 `concealed` | On-device | Yes | Low–Med (5.1.1 / 4.4.1: local only, an opt-in for history, disclosed) | No | M | 4 | [Doc] header + earlier docs | Yes: concealed detection on the reader side; "Allow Paste" per-app setting for keyboards |
| 5 | **"Fix it" proofread chip** | Cheap pre-check on sentence end → chip; FM fix on tap; Undo; honor `grammarCheckingType` | On-device FM; PCC/cloud as a "better fixes" opt-in | Yes | Low | Yes (FM) | M | 4 | [Community] Gboard; [Doc] FM | No (pattern exists in cleanup) |
| 6 | **Writing tools panel** (Rephrase, Professional, Friendly, Emojify, Elaborate, Shorten, "Use this", Undo) | FM, a taller keyboard panel, selection or sentence target | On-device FM, or PCC (32K context for long text) / cloud LLM | Yes | Low | Yes | M–L | 4 | [Community] Gboard / Samsung | No; needs owner OK (declined earlier) |
| 7 | **Slide-left-from-delete word deletion** with preview and Restore | Touch tracking on the delete key; word boundaries from context; batch `deleteBackward` | On-device | No | Low (a keyboard behavior, not a repurposed key) | No | S | 4 | [Community] Gboard / AOSP | No |
| 8 | **Contact names and own words in speech** | `contextualStrings` (UILexicon names, learned words, My Info, Text Replacement phrases) for SpeechAnalyzer; lexicon post-pass for Parakeet | On-device (cloud ASR custom vocabulary if cloud ASR is used) | No for UILexicon | Low | Yes | S–M | 4 | [Doc] Speech, Hex precedent | Yes: does it move Parakeet's output (needs a boost API)? |
| 9 | **Open-mic mode** (double-tap the mic, no silence stop, "stop" ends) | WebView mic held while visible; existing capture watchdog | On-device | Yes | Low | Yes (battery, mic dot) | S | 3 | [Community] Pixel | No |
| 10 | **Text-editing panel** (arrows, word and line jumps, start/end, Aere select, Copy/Cut/Paste, Clear all) from ••• | `adjustTextPosition`; existing `TextSelection`; full-context walk for start/end | On-device | Copy/Cut/Paste: Yes | Low | No | S–M | 3 | [Doc] proxy | No |
| 11 | **Translate as you type** | Compose buffer in the bar + `TranslationSession` debounced + marked text into the host | On-device Translation; cloud translate for missing pairs | No [Test] (Translate What I Say works today; check whether it needs FA) | Low | Yes (language packs) | M | 3 | Aere code, [Doc] | Small: latency per word boundary |
| 12 | **Translate selection / copied message** | `TranslationSession` on `selectedText` or the clipboard; Replace / Insert chip | On-device Translation; cloud optional | Clipboard: Yes | Low | Yes | S | 3 | Aere code | No |
| 13 | **One-handed mode** | Narrow grid docked left/right with an arrow to swap sides | On-device | No | Low | No | M | 3 | [Community] Gboard | No; check on the Duo |
| 14 | **Phrase completion chip** (Smart Compose-lite) | Multi-word continuation from the n-gram/LSTM beam when confident (≥2 words); FM on pause as an option; honor `inlinePredictionType` | On-device n-gram/LSTM; FM or PCC on pause as an option | No (n-gram) | Low | No | M | 3 | [Community] Gboard | Yes: acceptance rate on dev400 |
| 15 | **Long-press symbol hints on letters** (a→@, s→#, d→$ …) | `KeyboardLayoutData.alternates` + key hints | On-device | No | Low | No | S | 2 | [Community] Gboard | No |
| 16 | **Inline `:emoji` search** | Emoji table lookup on `:`+text | On-device | No | Low | No | S | 2 | [Community] HeliBoard | No |
| 17 | **Manual incognito toggle** (no learning, no history, no clipboard capture) | A flag in the ••• menu; auto in sensitive roles (exists) | On-device | No | Low (a privacy plus) | No | S | 2 | [Doc] 4.4.1 spirit | No |
| 18 | **"✨ Reply" to a copied message** | Clipboard text on tap → FM 3 replies in the slots | On-device FM or PCC/cloud | Yes | Low | Yes | M | 2 | earlier doc P3 | No |
| 19 | **Insert contact / screenshot** | `CNContactPickerViewController` in a raised keyboard; PhotoKit newest screenshot → pasteboard | On-device | Contacts: No; Photos: Yes + permission | Low–Med (5.1.1 purpose strings) | No | M | 2 | [Spike, earlier doc] picker | Yes: selection callback, memory |
| 20 | **Second language** (multilingual LM + Apple speech locale) | Another kbdict + `NLLanguageRecognizer`; SpeechTranscriber locale | On-device LM; **cloud ASR** is the practical route to code-switching | No | Low | No | L | 2 for most, 5 for bilinguals | [Community] | Yes: memory and size budget |
| C1 | **PCC as the "smart" tier** for #3, #5, #6, #18 (one `LanguageModelSession(model: PrivateCloudComputeLanguageModel())` swap) | FoundationModels iOS 27; check `isAvailable` and `quotaUsage`; fall back to on-device | Cloud (Apple PCC) | Yes | Low (Apple API; disclose server processing) | Yes | S on top of the on-device feature | 4 | [Doc] header + WWDC26 319 | **Yes**: does it work inside the keyboard extension, and is eligibility approval needed? |
| C2 | **Cloud Rambler mode**: multilingual, code-switching dictation plus rewrite (cloud ASR stream → cloud LLM cleanup) | WebView PCM → `URLSessionWebSocketTask` to Deepgram / OpenAI realtime via the Aere proxy; LLM cleanup; marked-text partials | Cloud (third party + Aere proxy) | Yes | Med (5.1.2(i) third-party AI consent; audio leaves the device) | Yes | L | 3 (5 for bilinguals) | [Community] | Yes: latency and cost per minute |
| C3 | **GIF search tab** | GIPHY / KLIPY API; tap copies the GIF to the pasteboard with a "Copied, paste it" hint | Cloud (third party) | Yes | Low–Med (4.4.1 sticker clause; content rating 1.1) | No | M | 2 | [Community] Gboard iOS does the same | No |
| C4 | **"Help me write" / Composer** (prompt → draft) | Aere compose buffer → PCC or a cloud LLM | Cloud preferred (on-device FM works for short text) | Yes | Low | Yes | M | 2 | [Community] Gboard / Samsung | No |

---

## 6. Dead ends (don't retry)

- **Inline Autofill chips (passwords, passkeys, cards) in Aere's bar.** Android has `onCreateInlineSuggestionsRequest`; iOS has nothing comparable for keyboards. Credential fields often swap to Apple's keyboard anyway (earlier docs) [Doc].
- **Smart Reply from the conversation.** `textDocumentProxy.conversationContext` is nil for third-party keyboards [Spike, earlier doc]. There's no notification access.
- **Pixel 11 "Personalized suggestions", Magic Cue, Now Nudge, Circle to Search.** All need the screen, other apps' data or system privileges a keyboard doesn't have.
- **Pressing the host's Send button, or moving focus to the next or previous field.** There's no API. `"\n"` is the only lever and depends on `returnKeyType`.
- **Real selection, Select All, and the host's undo/redo.** "Cannot select text", and there's no edit-menu access [Doc]. Use Aere-owned selection and undo.
- **Gray inline ghost text (Smart Compose look).** The keyboard can't draw in the host. Marked text is real, usually underlined content that search fields and some hosts act on, so don't use it for suggestions.
- **Spell-check underlines drawn by the keyboard.** The host owns rendering.
- **Floating keyboard, and painting the frame around the keyboard.** The system owns the window (themes were already removed for this reason).
- **A cloud model doesn't unlock access-bound features.** Smart Reply from the thread, Magic Cue, screen context, Autofill chips and the host's Send button stay impossible with any server.
- **Shipping a vendor API key in the keyboard binary.** It's extractable. Route through an Aere proxy, or use PCC, which needs no key.
- **Inserting stickers, GIFs, Bitmoji, Genmoji or Emoji Kitchen images inline.** `insertText` takes only `String` and the proxy has no adaptive-glyph path [Doc header]. The best case is copy then paste. Emoji Kitchen art is Google's (5.2.1).
- **Wake word ("Hey Google, type"), background listening, call audio for Live Translate.** The keyboard runs only while visible; there's no call audio.
- **Camera Scan Text in the keyboard.** No camera; teach the host's edit menu › Scan Text.
- **Watching every copy like Android's default IME.** iOS keyboards don't run while hidden. History can only hold what Aere saw or copied.

---

## 7. Open questions for the owner

1. **AI rewrite.** Earlier docs say you declined AI rewrite and AI replies. Pixel's Writing tools, Proofread and Rambler's "make it professional" are exactly that. Do you now want #5, #6 and the tone half of #3, all on-device through Foundation Models with Undo?
2. **Live text in the field (#1).** Do you want Pixel-style words in the field while you speak, even though a few hosts may handle marked text oddly? Or keep the bar caption as the default and offer live text as a setting?
3. **Spoken "send".** OK that it works only where the return key is Send, with a "tap Send" hint elsewhere?
4. **Clipboard history (#4).** Is it OK to store copied text in the App Group (encrypted, 1 h unless pinned, opt-in)? Or chips only, with no history?
5. **Open mic (#9).** It keeps the orange mic dot lit while the keyboard is up. Acceptable as an opt-in?
6. **Languages.** Is a second language (#20) on the roadmap? It drives speech model, LM and size-budget decisions.
7. **Cloud tier.**
   - Prefer Apple PCC first (no key, no cost, Apple's privacy story; quota per user, Apple Intelligence devices only)?
   - Or Gemini / Claude via an Aere-run proxy (any device, costs money, needs 5.1.2(i) consent)?
   - Is a subscription acceptable to cover the cost of cloud ASR and LLM use?
8. **Delete-swipe direction.** Gboard uses slide-left from delete. Any conflict with your muscle memory from the space-bar trackpad?

---

## 8. Sources

Google / Android (as [Community] for product behavior, [Doc] for the Android APIs):
- Rambler help: https://support.google.com/gboard/answer/17468539?hl=en
- Writing tools help: https://support.google.com/gboard/answer/16515540?hl=en
- Proofread help: https://support.google.com/gboard/answer/14164531?hl=en
- Advanced voice typing help (404 on fetch, via search snippets): https://support.google.com/gboard/answer/11197787
- Android voice typing guide (Computerworld): https://www.computerworld.com/article/4026831/android-voice-typing.html
- Pixel 6 voice typing teardown (XDA): https://www.xda-developers.com/gboard-assistant-voice-typing-on-pixel-6/
- Gemini Intelligence / Rambler (9to5Google, 2026-05-12): https://9to5google.com/2026/05/12/gemini-intelligence-announcement/
- Rambler (TechCrunch, 2026-05-12): https://techcrunch.com/2026/05/12/google-adds-gemini-powered-dictation-to-gboard-which-could-be-bad-news-for-dictation-startups/
- November 2026 Pixel Drop: https://jetstream.blog/en/pixel-drop-november-2026/
- Pixel 11 personalized suggestions: https://9to5google.com/2026/08/20/pixel-11-personalized-suggestions/
- Writing tools teardown (May 2026): https://www.androidauthority.com/gboard-writing-tools-upgrade-3668502/
- Magic Cue expansion: https://9to5google.com/2026/05/20/google-pixel-10-magic-cue-more-apps/
- Smart Reply with Gemini Nano: https://9to5google.com/2024/01/29/gboard-smart-reply-gemini-nano-apps/
- Smart completion and undo autocorrect: https://9to5google.com/2020/08/10/gboard-undo-autocorrect-smart-completion/
- Smart Compose in Gboard: https://9to5google.com/2020/06/30/gboard-android-smart-compose-google-messages/
- Clipboard in the strip: https://www.androidcentral.com/gboard-rolling-out-clipboard-horizontal-scroll-list ; https://9to5google.com/2020/05/20/gboard-android-clipboard-suggestions/
- Emoji Kitchen: https://9to5google.com/2022/07/18/emoji-kitchen/
- Proofread paper: https://www.arxiv.org/pdf/2406.04523
- IME inline Autofill: https://developer.android.com/guide/topics/text/ime-autofill
- HandwritingGesture: https://developer.android.com/reference/android/view/inputmethod/HandwritingGesture
- HeliBoard wiki (Hidden features, Toolbar, Text correction), cloned this pass: https://github.com/Helium314/HeliBoard/wiki
- FlorisBoard: https://github.com/florisboard/florisboard

Samsung / Microsoft:
- Writing Assist: https://www.samsung.com/us/support/answer/ANS10000943/
- Now Nudge: https://www.samsung.com/us/support/answer/ANS10010355/ ; https://www.sammobile.com/news/galaxy-s26-now-nudge-explained-what-can-this-new-ai-tool-do
- Writing Assist over other keyboards (One UI 7): https://www.phonearena.com/news/Samsungs-One-UI-7-frees-Galaxy-AI-writing-tools-from-its-own-keyboard_id167226
- SwiftKey Copilot removal FAQ: https://support.microsoft.com/topic/faqs-for-copilot-changes-in-swiftkey-c02289e6-c5b3-401c-af8d-f6c88409a2d2
- SwiftKey AI voice mode: https://androidauthority.com/swiftkey-ai-voice-mode-3709656

Apple and iOS:
- App Review Guidelines 4.4.1, 5.1.1, 2.5.1 (re-read 2026-11-26): https://developer.apple.com/app-store/review/guidelines/
- iOS 27.3 SDK headers: `UIInputViewController.h` (`setMarkedText`/`unmarkText` on `UITextDocumentProxy`, iOS 13), `UITextInputTraits.h` (`inlinePredictionType` 17, `grammarCheckingType` 27, `conversationContext` 18.4), `UIPasteboard.h` (`concealed`, 27.3)
- WWDC26 session 319, "Build with the new Apple Foundation Model on Private Cloud Compute": https://developer.apple.com/videos/play/wwdc2026/319/ ; FoundationModels 27.3 swiftinterface (`PrivateCloudComputeLanguageModel`, iOS 27.0)
- WWDC26 iOS guide (PCC free under 2M downloads; any `LanguageModel` provider): https://developer.apple.com/wwdc26/guides/ios/
- Apple systemwide dictation in iOS 27 (TechCrunch): https://techcrunch.com/2026/06/08/apple-introduces-systemwide-dictation
- Google AI Edge Eloquent on iOS: https://techcrunch.com/2026/04/06/google-quietly-releases-an-offline-first-ai-dictation-app-on-ios/ ; https://apps.apple.com/app/id6756505519

Other keyboards' code (marked-text streaming):
- Just Speak To It, issue #1004 and `JustSpeakKeyboard/KeyboardViewController.swift`: https://github.com/crmitchelmore/justspeaktoit/issues/1004
- openless: https://github.com/Open-Less/openless (`openless-all/ios/Keyboard/KeyboardViewController.swift`)
- voicekey: https://github.com/J3n5en/voicekey (`ios/Keyboard/KeyboardViewController.swift`)
- parley: https://github.com/pathorsAI/parley
