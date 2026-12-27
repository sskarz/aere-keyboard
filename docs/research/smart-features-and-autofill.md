# Keyfold: AutoFill and "smart" suggestion-bar features — what iOS allows, and what to build

Research date: 2026-11-21. Scope: a third-party custom keyboard (`UIInputViewController`), iOS 18+ deployment, iOS 27 SDK, public APIs only, on-device only.

Confidence tags used below:
- **[Doc]**: Apple documentation or App Review Guidelines.
- **[DTS]**: an Apple engineer's answer on the Developer Forums. Informal, but from Apple.
- **[Community]**: shipping-keyboard vendors, user reports, blogs.
- **[Test]**: plausible but unverified. Prove it on a device before building on it.

---

## 0. TL;DR

1. **No public API lets a third-party keyboard show Password AutoFill, passkeys, Hide My Email, contact AutoFill, or Messages/Mail verification codes.** That bar belongs to the system keyboard. Apple says that with a custom input view on a security-code field "iOS can't display the necessary AutoFill UI" [Doc]. Secure-text and phone-pad fields always switch to the system keyboard [Doc]. A custom keyboard can't read SMS, Mail, the Passwords app, or iCloud Keychain.
2. **What you *can* read is the field's intent.** `textDocumentProxy` inherits `UITextInputTraits`, so `textContentType` (`.username`, `.emailAddress`, `.password`, `.newPassword`, `.oneTimeCode`, address, name, phone, credit-card and other types), `keyboardType`, `isSecureTextEntry` and `passwordRules` are all readable [Doc]. Keyfold reads `keyboardType` and `isSecureTextEntry` today but **does not read `textContentType`** (`KeyboardViewController.currentFieldTraits()`, `FieldTraits` in `KeyboardViewModel.swift`). Reading it is the foundation for every item in section 4.
3. **Legitimate AutoFill-like features:**
   - **(a)** A "🔑 Passwords" chip on credential fields that hands off to the next keyboard with `advanceToNextInputMode()` or the input-mode list. You can't target Apple's keyboard specifically, and you can't open the Passwords app: guideline 4.4.1 says keyboards "must not launch other apps besides Settings" [Doc].
   - **(b)** A "My Info" card the user fills in the Keyfold app (emails, phones, addresses, name), offered as chips in matching fields.
   - **(c)** A "Paste code" or "Paste link" chip driven by `UIPasteboard.detectPatterns`, which checks the clipboard type without notifying the user [Doc / DTS].
   - **(d)** A privacy mode in sensitive fields: no learning, no LLM, no clipboard capture.
4. **Foundation Models works in a keyboard extension** (Keyfold's `DictationCleaner` already ships it). Per Apple DTS, the system model runs outside the extension's process and "doesn't count on the memory limit of your extension" [DTS]. The constraint is latency, not memory: about 0.6 ms per prompt token plus about 30 tokens/s on an iPhone 15 Pro (Apple's 2024 figures) [Doc]. Rate limits apply on battery for background processes [DTS]. So: **LLM features should be tap-triggered, never per keystroke.**
5. **Build order:**
   - **P0:** field-context engine, sensitive-field privacy mode, Passwords handoff chip.
   - **P1:** clipboard/code chip, My Info chips with email-domain completion, ✨ Proofread/Rewrite of the selection or sentence with Undo.
   - **P2:** emoji prediction and search, calculator and unit chips, snippets, Translate (after a feasibility spike).
   - **P3:** "Reply to copied message", LLM sentence completion.

---

## 1. Credential and secure fields: exactly what a custom keyboard can and cannot do

### 1.1 What the system does

| Field | What happens with Keyfold selected | Source |
|---|---|---|
| `isSecureTextEntry = true` (most password fields) | "The system temporarily replaces your custom keyboard with the system keyboard." Keyfold comes back on the next non-secure field. | [Doc] App Extension Programming Guide, Custom Keyboard |
| `keyboardType = .phonePad / .namePhonePad` | Also replaced with the system keyboard. | [Doc] same |
| Host app returns `false` from `application(_:shouldAllowExtensionPointIdentifier:)` (banks, HIPAA apps) | Keyfold never appears in that app. | [Doc] same |
| Login screens in general | Users report Gboard disappears from the keyboard menu on login screens and returns afterwards. 1Password users get the AutoFill bar only on the stock keyboard. | [Community] Apple Support thread 255286740, 1Password Community |
| `.oneTimeCode` field with a custom input view | "If you use a custom input view for a security code input text field, iOS can't display the necessary AutoFill UI." | [Doc] Password AutoFill docs, reported via search; matches 2018 Stack Overflow reports |
| Username/email field (`.username`, `.emailAddress`) that is *not* secure | Keyfold stays up. The QuickType AutoFill bar (key icon, suggested logins) does not appear above a third-party keyboard. Apple lists only the system, Control Center, Remote and Continuity keyboards. | [Doc] / [Community] |
| Password field with "show password" (secure entry turned off but `textContentType = .password`) | Keyfold stays up, because the swap keys off `isSecureTextEntry`, not content type. **Keyfold must handle this case privately** (see section 4, P0). | Inference from [Doc] |

**`.oneTimeCode` doesn't always mean a code field.** Apps also set it on ordinary boxes to hide iOS's password bar ([Apple forum 108085](https://developer.apple.com/forums/thread/108085)). A chat app's message box did (owner's report, 2026-12-25), and Aere kept it in privacy mode with only "AutoFill Code" in the bar. Since then `FieldTraits.isMessageBoxLabelledAsCode` treats the label as wrong when every other trait is a message box's: default keys, sentence capitals, autocorrect not off, a default or Send return key, not secure. A real app field declared with nothing but `.oneTimeCode`, or with autocorrect turned on besides, looks the same to a keyboard, so it also types as an ordinary field; 🌐 still reaches Apple's keyboard and its codes.

**Telling that box from a web page's code field.** The chat app's box has autocorrect turned on (read from the keyboard's log on the iPhone), and so has a web page's bare `<input autocomplete="one-time-code">`. Of every `UITextInputTraits` property the proxy answers to, only `keyboardAppearance` separates the two (measured on the iOS 27.3 simulator, 2026-12-25): 2 (light) or 1 (dark) in all 5 native fields tried, 0 in all 11 web fields, light or dark. So autocorrect turned on counts as a message box's only when the appearance isn't 0; otherwise the field stays private. Limits:
- All 5 native fields were in Aere's own app, and the chat box's own appearance wasn't read yet. If it is 0, the box stays private; the "Keyboard appeared" log line shows it.
- Hybrid apps can force a light or dark keyboard onto their web view (Capacitor's and Cordova's keyboard plugins do, by their source; not tested). A code field there with no other sign (no number keys, no form, capitals and autocorrect left on) would type as an ordinary field.

**Settings that iOS doesn't send.** Measured on the iOS 27.3 simulator (2026-12-25) with the keyboard open the whole time:

| The person goes | What the keyboard has afterwards |
|---|---|
| app field to app field, web page to app field | the new field's settings |
| app field to web page | none: no content type, autocorrect 0, appearance 0 |
| one field to another on a web page | the old field's; no change notice at all |

- `adjustTextPosition(byCharacterOffset: 0)` makes iOS send the real ones, in 1 to 114 ms. The page got no event, and its text, cursor and selection stayed as they were.
- No ordinary field was blank like that, so "blank" means "not told yet". `FieldSettingsCheck` asks when a field is blank. Right after an app starts, the first web field can answer "blank" at first (1 of 6 cold starts; asked again 1.5 s later it gave the real ones), so it asks every 0.3 s until iOS answers. Meanwhile, for 1.6 s at most, nothing is corrected. Nothing is learned, recorded or put in a history for as long as the field stays blank (`keepsNothing`): it may be for a password or a code. A letter typed before the first real answer ends the answers, and the field stays blank.
- **One field to another on a web page isn't solved.** iOS stops answering once the keyboard has typed a letter in the page. Only a real cursor move (back one, and forward 30 ms later) got an answer then, and the page sees that move. Asking at every touch after a pause was tried: it missed this case, and waiting for the answer stopped autocorrect.

### 1.2 API-by-API answer

| API / idea | Can a keyboard use it for AutoFill? | Notes |
|---|---|---|
| `textDocumentProxy.textContentType` | **Readable, yes.** It doesn't return credentials, only the field's semantic type. | `UITextDocumentProxy` inherits `UITextInputTraits` [Doc]. The full constant list is on the `UITextContentType` page: name parts, address parts, `username`, `password`, `newPassword`, `oneTimeCode`, `emailAddress`, `telephoneNumber`, `creditCard*`, `birthdate*`, `dateTime`, `flightNumber`, `shipmentTrackingNumber`, `URL`, `location`, `cellular*` [Doc]. Whether WebKit maps HTML `autocomplete=` to this for Safari/WKWebView fields is **[Test]**. |
| `passwordRules` | Readable. | Only useful for a "generate strong password" chip, which you shouldn't build. See below. |
| `requestSupplementaryLexicon` / `UILexicon` | Yes, but it only contains unpaired first and last names from Contacts, the user's Text Replacements, and common words [Doc]. **No emails, phones or addresses.** | Already used (`KeyboardViewController` line ~106, `KeyboardViewModel.updateLexicon`). |
| `hasFullAccess` | Gate for Contacts, Location, shared-container writes, pasteboard, network [Doc]. | Without Full Access the keyboard can still *read* the containing app's App Group [Doc]. So app-written data such as My Info and snippets works without Full Access. |
| `UITextInputAssistantItem` | No. | It belongs to the host's first responder (the iPad shortcuts bar). The keyboard process can't change the host's item. |
| `ASCredentialProviderViewController` (AuthenticationServices) | Not from a keyboard. | This is the extension type password *managers* ship. iOS calls it from the system AutoFill UI, which only the system keyboard shows. Keyfold could only use it by becoming a password manager, which is out of scope. |
| `ASAuthorizationController` / `ASAuthorizationPasswordProvider` | No. | It's scoped to the calling app's own associated domains, so it would return Keyfold's credentials, not the host site's. It also needs a presentation anchor in an app context. |
| Passwords app or Settings > Passwords deep link | No. | No documented URL scheme. Guideline 4.4.1 forbids launching apps other than Settings [Doc]. `UIApplication.openSettingsURLString` opens only Keyfold's own Settings page. Opening URLs from a keyboard also needs Full Access on iOS 26 (forum thread 812091) [Community]. |
| Hide My Email, iCloud Keychain verification codes (TOTP), contact-card AutoFill ("My Card") | No public API. | On iOS, `CNContactStore` can't read the "Me" card. `unifiedMeContactWithKeys` is macOS-only. |
| Passkeys | No. | System UI only. |
| Host app identity (to tailor per app) | No. The host bundle ID returns nil since iOS 26.4 and still does on iOS 27 [Community]. | Apple DTS (Quinn): "No" public API to identify the host [DTS, thread 826851]. |
| WWDC26 / iOS 27 keyboard API changes | None found. KeyboardKit: WWDC26 "came and went without any major announcements" affecting custom keyboards [Community]. | `UIInputViewController` docs list no new symbols [Doc]. |

### 1.3 What we can legitimately do with `textContentType`

- **Credential fields** (`.username`, `.password`, `.newPassword`, `.oneTimeCode`):
  - Show a **"🔑 Passwords" handoff chip**. Tapping it calls `advanceToNextInputMode()`. Long-press calls `handleInputModeList(from:with:)`, which Keyfold already uses for the globe.
  - Caveat: this switches to the *next* enabled keyboard, not necessarily Apple's. Onboarding should tell users to keep "English (US)" right after Keyfold in Settings > Keyboards. After the field, the user swipes or uses the globe to return.
  - This is the only App Store-safe way to get real AutoFill, codes, passkeys and Hide My Email.
- **Email/username fields:**
  - Offer the user's own addresses from **My Info**, stored in the App Group by the Keyfold app.
  - The app can import them with `CNContactPickerViewController`, which needs no Contacts permission, or the user can type them.
  - Also offer domain completions after `@` (`gmail.com`, `icloud.com`, `outlook.com`, plus any domain from My Info).
- **Name, address and phone fields** (`.name`, `.givenName`, `.fullStreetAddress`, `.postalCode`, `.telephoneNumber` with a normal keyboard type, and so on): offer the matching My Info value as one chip. Phone-pad fields never reach Keyfold.
- **`.URL` / `.webSearch`:** offer a clipboard URL chip (silent detection) plus `.com`.
- **Privacy:**
  - In `.password`, `.newPassword`, `.oneTimeCode` and `.creditCard*`, turn off n-gram learning, `UITextChecker.learnWord`, LLM features, clipboard capture and predictions, even when the field isn't secure.
  - In `.username` and `.emailAddress`, keep predictions but don't learn.
  - This fits Apple's guidance to use keystroke data only for "purposes that are obvious to the user" [Doc].

---

## 2. One-time verification codes

- **Reading SMS or Mail codes: impossible for a keyboard.** Apple's "From Messages / From Mail" code suggestion is a system-keyboard feature. A custom input view gets no AutoFill UI [Doc], and no public API reads Messages or Mail.
  - Message Filter extensions (IdentityLookup) only see unknown-sender SMS for classification. They aren't a data source a keyboard can use. Apple designs them to be isolated [not verified in this pass].
  - iCloud Keychain TOTP codes in Passwords aren't accessible either.
- **Legitimate alternatives:**
  1. **Passwords handoff chip** (section 1.3). In a `.oneTimeCode` field, label it **"Get code from Messages"**, which switches keyboards so the system shows the code.
  2. **Clipboard code chip.**
     - Users often copy codes, and iOS's code banner offers "Copy".
     - `UIPasteboard.general.detectPatterns(for: [\.number])` (iOS 15+ key-path API) or the iOS 14 `detectPatterns(for:completionHandler:)` with `.number` "determines whether pasteboard items match patterns **without notifying the user**" [Doc / DTS thread 649996].
     - Call it only when `changeCount` changed and `hasStrings` is true.
     - On a match in a `.oneTimeCode` or number-pad field, show **"Paste code"**. Read the string only on tap.
     - `detectValues…` / `detectedValues(for:)` *does* notify the user [Doc], so use it only on tap too.
     - Validate with a 4–8 digit regex before inserting. The `.number` pattern also matches long non-code numbers.
  3. **Paste prompt caveat [Test].**
     - Since iOS 16, a programmatic read raises "Allow Paste" unless it goes through the edit menu, a keyboard shortcut or `UIPasteControl` [Doc].
     - Users can set "Paste from Other Apps" per app (iOS 16.1) [Community, MacRumors].
     - `UIInputViewController` conforms to `UIPasteConfigurationSupporting` [Doc]. So a `UIPasteControl` in the bar with the input view controller as its `target` might paste without a prompt.
     - That is unverified in an extension. Spike it first. If it doesn't work, the one-time "Allow Paste" after a user tap is acceptable.
  4. All pasteboard access needs Full Access [Doc].

---

## 3. Smart features: API, feasibility, cost

Platform constraints that apply to every row:

- **Memory:**
  - No official figure exists. Community measurements put the cap around 48–60 MB `phys_footprint`, enforced by jetsam with no crash log (React Native docs: 48 MB; a dev.to write-up measured about 60 MB) [Community].
  - The system language model doesn't count against it [DTS]. Your own bundled models do.
- **Foundation Models context:**
  - 4096 tokens on iOS 26.
  - Use `SystemLanguageModel.contextSize` and `tokenCount(for:)` (iOS 26.4+, back-deployed) instead of hard-coding [Doc / InfoQ]. The WWDC26 session shows `contextSize` printing `8192` on the iOS 27 model [Doc].
  - Overflow throws `.exceededContextWindowSize` (TN3193).
- **Foundation Models latency:**
  - Apple measured about 0.6 ms per prompt token time-to-first-token and about 30 tokens/s on an iPhone 15 Pro (2024) [Doc]. A beta-era forum thread saw 20 s+ caused by schema compilation [Community].
  - Practical budget: 3 short replies (about 40 output tokens) take about 1.5–2 s. A 1-sentence rewrite takes 1–2.5 s. Use `prewarm()` when the user opens the ✨ menu, as Keyfold already does for cleanup.
- **Foundation Models rate limits:**
  - Apple: limits apply "when your device is on battery AND when your process is running in the background". In the background, use `respond` rather than streaming. A known bug also limited apps on power (153216632) [DTS, thread 789788].
  - Whether a visible keyboard counts as "foreground" is undocumented **[Test]**. Design for limits: user-initiated calls only, at most about 1 in flight, cached by context hash, a graceful timeout (Keyfold uses a 4 s cap for cleanup).
- **Foundation Models availability:**
  - Check `SystemLanguageModel.default.availability` (`.deviceNotEligible`, `.appleIntelligenceNotEnabled`, `.modelNotReady`) every time the bar appears. Hide ✨ features when unavailable.
  - Keyfold's comment says the model needs Full Access in the keyboard sandbox (XPC). DTS confirms "some extensions don't allow XPC" [DTS, thread 833575]. Keep the Full Access gate.
- **Foundation Models guardrails:** false positives on innocuous text happen and were reduced in iOS 26.4 and 27 [Doc, WWDC26 session 241]. Always fall back to the original text.

| Feature | API | Feasible in Keyfold? | Cost / notes |
|---|---|---|---|
| **Smart replies to a received message** | Foundation Models, `@Generable struct Replies { @Guide(.count(3)) var replies: [String] }` | **Partly.** The keyboard only sees the *field's* text (`documentContextBeforeInput` / `AfterInput` / `selectedText`), not the conversation. In Messages the incoming bubble is invisible to us. Feasible variants: (1) **"Reply to copied message"**: the user copies the bubble and the bar shows "✨ Reply" (clipboard detection, read on tap); (2) email reply fields where quoted text sits in `documentContextAfterInput` [Test, host-dependent]; (3) "continue my draft". | About 1.5–2 s with guided generation. Show a shimmer in the slots. P3. |
| **Proofread / grammar fix of the selection or current sentence** | Foundation Models with guided generation (`@Generable struct Fixed { var text: String }`), greedy sampling, output validation (reuse the `DictationCleanupOutputCheck` pattern). Fallback: `UITextChecker` (spelling only) plus Keyfold's autocorrect decoder. | **Yes.** Read `selectedText`, or the last sentence of `documentContextBeforeInput` via `NLTokenizer(.sentence)`. Replace: if there's a selection, `insertText` replaces it [Test per host]. Otherwise `deleteBackward()` × sentence length, then `insertText`. The context proxy is truncated in some hosts, so only rewrite what you can see. Always show **Undo** (Keyfold already has the "Undo Cleanup" chip pattern). | 1–2.5 s. No grammar API exists on iOS without the LLM. |
| **Rewrite / tone** (Friendly, Professional, Concise, Fix) | Same, with a tone parameter in the instructions. | **Yes.** It is a Writing Tools-like feature. Apple's own Writing Tools UI can't be invoked by a keyboard. Note: the host text view's own edit-menu Writing Tools still exist regardless of keyboard [Test]. | Same as proofread. |
| **Translate as you type** | Translation framework: `TranslationSession(installedSource:target:preferredStrategy:)` (iOS 26.4+; `.highFidelity` uses Apple Intelligence when available, else `.lowLatency`) [Doc]. Source detection with `NLLanguageRecognizer` (cheap). | **Unknown: spike it.** The direct initializer needs no SwiftUI view, but it "will throw errors" if a language isn't installed [Doc]. Downloads need the SwiftUI `.translationTask` sheet, so do that in the **Keyfold app**. Nobody documents whether the keyboard sandbox allows Translation's XPC [Test]. Translate the sentence or selection on tap, not per keystroke. | Likely out of process (unverified). iOS 26.4+ only. Fallback: Foundation Models translation (lower quality) or hide the feature. |
| **Emoji prediction** (word → emoji in a slot, like Apple's) | A bundled keyword → emoji table (Unicode CLDR annotations), memory-mapped. Keyfold has `EmojiData` / `EmojiStore`. | **Yes**, cheap. | Table is about 1–2 MB mmap'd. Avoid `NLEmbedding` in the extension: measure first, it may cost tens of MB [Test]. |
| **Emoji search** | The same keyword table plus a search field inside the emoji panel (keys typed into Keyfold's own field, not the host). | **Yes.** KeyboardKit-style. | Negligible. |
| **Genmoji / stickers / GIFs** | — | **No for Genmoji and stickers.** `insertText` takes a plain `String`, and Genmoji is system-only. GIFs need network search plus copy-to-pasteboard, which conflicts with on-device only. Skip. | — |
| **Contact name/phone/email autocomplete** | Names: `UILexicon` (already used). Emails and phones: `CNContactStore` with Full Access "with user permission" [Doc], *or* My Info for the user's own data. | **Yes.** Contacts beyond names need the Contacts permission. Whether it's granted in the app and inherited by the keyboard, or prompted in the keyboard, is undocumented [Test]. Start with My Info (no permission) and names from `UILexicon`. | Fetch only the needed keys once and cache in memory; a small footprint. |
| **Data detectors → quick actions** | `NSDataDetector` (dates, addresses, phones, links) on the last sentence. `UIPasteboard` detect patterns for the clipboard (link, phone, address, email, flight, tracking, money, number) [Doc]. | **Partly.** Actions can't launch other apps (4.4.1), and EventKit isn't in the Full Access capability list. So actions must be *textual*: "Paste address", "Insert formatted date (Tue 24 Nov, 1 PM)", "Insert my address" after "my address is". | About 1 ms per sentence, in process. |
| **Clipboard suggestions** | `changeCount`, `hasStrings`, `detectPatterns` (silent). Read on tap. | **Yes**, with Full Access. Gboard and SwiftKey ship clipboard features [Community]. | Keep no history by default. Optional opt-in history in memory only; never from sensitive fields. |
| **Next-word prediction with the LLM** | Foundation Models | **No** for per-keystroke use. There's no logits/top-k API, a round trip is hundreds of ms or more, and rate limits are undocumented for keyboards. Keep the n-gram model. Optional: a "complete my sentence" ghost suggestion on a ≥1.5 s pause [P3]. | — |
| **Text expansion / snippets** | `UILexicon` already returns the user's Text Replacements [Doc]. Add Keyfold snippets written by the app to the App Group (read-only from the keyboard works without Full Access [Doc]). | **Yes.** | Trivial. |
| **Calculator in the bar** | A small expression parser of your own. Don't use `NSExpression` on user text: malformed input raises Objective-C exceptions that Swift can't catch. | **Yes.** Context ends in `12*7.5` or `12×7.5=`, so the bar shows `= 90`. Tapping inserts it. | Negligible. |
| **Unit conversion** | Foundation `Measurement` / `UnitLength` / `UnitMass` / `UnitTemperature` plus `MeasurementFormatter`. | **Yes** for physical units ("5 km" gives "3.1 mi"). **No** for currency without network (on-device rule). | Negligible. |
| **Language auto-detection** for multilingual predictions | `NLLanguageRecognizer` | Yes. | Small. |

What competitors ship (for positioning):
- **Gboard iOS:** search, Translate (since 2019), GIF/sticker/emoji search; cloud-backed [Community].
- **SwiftKey iOS:** clipboard in the top row, Copilot rewrite, tone and replies; cloud [Community].
- **Grammarly iOS:** tone detection, rewrites, speech-to-text cleanup; cloud, Full Access, Premium-gated [Community / App Store].
- **Typewise:** translate, proofread, tone, shorten and extend "with just one click"; claims on-device, with some features online [Community / App Store].
- **Wispr Flow:** a dictation-first keyboard; needs Full Access and network, and records in its app via "Flow Sessions" [Community].
- **None of them can show iOS Password AutoFill** in their own bar.

Keyfold's differentiator is that *all* of this runs **on-device**, with Apple Intelligence when present and graceful fallbacks when not.

---

## 4. Prioritized recommendation and concrete designs

### Top-row arbitration (applies to everything below)

Keep the bar at 3 slots plus the mic. One state resolver picks the highest-priority content:

1. Dictation states (recording, cleaning)
2. One-shot undo chips ("Undo Cleanup", "Undo Rewrite", autocorrect revert)
3. **Context chip**: credential handoff, Paste code, My Info, clipboard, calculator
4. ✨ results (rewrite or reply candidates)
5. Normal predictions

A context chip takes **slot 1** (left) and leaves 2 prediction slots. In fields where predictions are off (credential/OTP), it takes the full width, reusing the `undoCleanupChip` full-span tap zone in `KeyboardView` / `SuggestionTapLayer`.

Chips expire on the next keystroke that contradicts them, or after 120 s (clipboard).

### P0-1: Field-context engine (prerequisite, about 0.5 day)

- Add `textContentType: UITextContentType?` (plus `spellCheckingType`, `smartQuotesType`) to `FieldTraits`. Fill it in `currentFieldTraits()` from `textDocumentProxy.textContentType`.
- Refresh on `textWillChange` / `textDidChange` / `selectionDidChange` and on `documentIdentifier` change, as now.
- Derive `FieldRole`: `.credentialUser`, `.credentialSecret` (password, newPassword), `.otp`, `.payment` (creditCard*), `.email`, `.phone`, `.name`, `.address`, `.url`, `.search`, `.freeText`.
- Log the role (never the content) in the existing telemetry to build a **host test matrix**: Safari web forms with `autocomplete=` attributes, WKWebView apps, native UIKit and SwiftUI login screens, Messages, Mail.

### P0-2: Sensitive-field privacy mode (about 0.5 day)

- **When:** role is `.credentialSecret`, `.otp` or `.payment`, even if the field isn't secure, such as "show password" toggles.
- **What:**
  - No n-gram learning, no `UITextChecker.learnWord`, no autocorrect, no predictions, no swipe-word learning, no LLM, no clipboard capture, no dictation cleanup.
  - Lowercase start. Telemetry records nothing.
  - For `.credentialUser` / `.email`: autocorrect off, predictions limited to My Info and domains, no learning.
- **Why:** this matches Apple's privacy guidance [Doc] and is an App Review talking point ("keystrokes in password fields are never learned").

### P0-3: "🔑 Passwords" handoff chip (about 1 day including onboarding)

- **When:** role is `.credentialUser`, `.credentialSecret` (non-secure) or `.otp`.
- **Chip:**
  - Credential fields: key icon plus **"Passwords"**.
  - `.otp`: **"Code from Messages"**.
  - Full width, because predictions are off in these fields.
- **Tap:** `advanceToNextInputMode()`. **Long-press:** `handleInputModeList(from:with:)` so the user can pick the Apple keyboard explicitly.
- **Onboarding (in the app):**
  - "Passwords, passkeys and verification codes are filled by Apple's keyboard. Keyfold can switch to it for you."
  - Settings tip: put the system English keyboard right after Keyfold.
  - Offer a Settings link via `UIApplication.openSettingsURLString` from the *app*, not the keyboard.
- **Setting:** "Show Passwords button in login fields" (default on).
- **Fallback:** if `needsInputModeSwitchKey` is false and the user has only Keyfold plus Emoji, the next keyboard may be Emoji. Detect that via the user's onboarding answer and explain in the app. There's no API to list enabled keyboards [Doc, parity doc].
- **Don't:** label it as if Keyfold fills passwords, deep-link to Passwords (4.4.1), or build a password generator (users would trust it with secrets the system manages better).

### P1-1: Clipboard chip and "Paste code" (about 1–1.5 days plus a `UIPasteControl` spike)

- **Trigger:**
  - On `viewWillAppear` and each `textDidChange`, if `hasFullAccess`, `UIPasteboard.general.changeCount != lastSeen`, and `hasStrings`, run `detectPatterns(for: [\.number, \.probableWebURL, \.emailAddress?, \.phoneNumber?, \.postalAddress?])` (silent).
  - Use the key-path variants that exist (`DetectedValues` exposes `number`, `probableWebURL`, `links`, `emailAddresses`, `phoneNumbers`, `postalAddresses`, `calendarEvents`, `flightNumbers`, `moneyAmounts`, `shipmentTrackingNumbers`) [Doc].
- **Chip (slot 1):**
  - `.otp` or number-pad plus `.number` → "📋 Paste code".
  - `.url` / `.search` plus a URL → "📋 Paste link".
  - Address field plus a postal address → "📋 Paste address".
  - Otherwise → "📋 Paste" (only within 120 s of the copy, max once per `changeCount`).
- **Tap:** read `UIPasteboard.general.string` (user-initiated, so a single "Allow Paste" prompt is acceptable). For codes, extract the first 4–8 digit run and `insertText`. Or use a `UIPasteControl` with `target` = the input view controller if the spike shows it works with no prompt [Test].
- **Without Full Access:** no chip (and no nagging).
- **Privacy:**
  - Never read without a tap. Never persist.
  - Clear `lastSeen` content when the bar hides. No history unless an explicit opt-in ships later.
  - Don't show the chip in `.credentialSecret` fields: pasting a copied password is the user's job via the edit menu.

### P1-2: My Info chips and email-domain completion (about 1.5 days)

- **App side:**
  - A "My Info" screen: emails (multiple), phones, addresses, name parts, company.
  - Import from a contact with `CNContactPickerViewController` (no Contacts permission; the user picks their own card), or type the details.
  - Store JSON in the App Group. Data-protection class: complete until first unlock.
- **Keyboard side:** read-only App Group access works even without Full Access [Doc].

| Role | Chip(s) |
|---|---|
| `.email` / `.credentialUser` | Up to 2 of the user's emails (most-used first). After `@`, domain completions. |
| `.telephoneNumber` (only reachable with a non-phone-pad keyboard type) | My phone |
| `.name` / `.givenName` / `.familyName` / `.organizationName` | The matching part |
| `.fullStreetAddress` / `.streetAddressLine1` / `.addressCity` / `.postalCode` / `.countryName` | The matching part of the default address |
| Free text: context ends with "my email is", "my number is" or "my address is" | The matching value |

- **Fallback:** an empty My Info shows nothing. A one-time "Add your email in Keyfold" tip is acceptable only in the app, not the keyboard.
- **Later (P2):** contacts' emails and phones via `CNContactStore` (Full Access plus permission) when typing a contact's name in free text. Spike the permission flow first [Test].

### P1-3: ✨ Proofread / Rewrite (about 3–4 days)

- **Entry point:** a ✨ button on the bar. Reuse the "•••" position, or long-press the mic. Show it only when:
  - `availability == .available`,
  - Full Access is on,
  - the role is `.freeText` / `.search`, and
  - there's a selection or at least 3 words in the current sentence.
- **Tap:** a 4-chip row replaces the predictions: **Fix**, **Friendly**, **Professional**, **Shorter**. If the selection is empty, the target is the current sentence, highlighted by the chip label ("Fix sentence").
- **Generation:**
  - One fresh `LanguageModelSession` per request with instructions per tone. `prewarm()` when ✨ opens.
  - `respond(to:generating: Rewritten.self, options: .init(samplingMode: .greedy, maximumResponseTokens: ~1.5× input))`.
  - Check `tokenCount(for:)` against `contextSize` (iOS 26.4+). Cap the input at about 600 characters.
  - 4 s timeout. Reject outputs that add preambles or change meaning drastically (length ratio, quotes, "Here is"). Reuse the `DictationCleanupOutputCheck` heuristics.
- **Apply:**
  - Selection: `insertText(result)`, which replaces it [Test per host].
  - Sentence: `deleteBackward()` × the target's character count (verify `documentContextBeforeInput` still ends with the target first, using the existing `isProxySyncedForAutocorrect` idea), then `insertText`.
  - Then show **"Undo Rewrite"** (the same mechanics as Undo Cleanup).
- **Fallback:** when unavailable, ✨ isn't shown. "Fix" can degrade to running Keyfold's autocorrect decoder plus `UITextChecker` over the sentence (spelling only).
- **Privacy:** on-device only. Never in sensitive roles. No logging of inputs or outputs.

### P2-1: Emoji prediction and emoji search (about 2 days)

- Bundle a compact CLDR annotations table (keywords → emoji, English first), memory-mapped.
- **Prediction:** when the last completed word matches (pizza, love, lol, congrats), put the emoji in slot 3, as Apple does. Respect a setting.
- **Search:** a search field at the top of `EmojiKeyboardView`. Keys type into Keyfold's own buffer, and results come from the same table. Optional ✨ "suggest emoji for this sentence" via Foundation Models (tap-only).

### P2-2: Calculator and unit chips (about 1 day)

- **Trigger:** the context's last token run matches `^[\d.,\s+\-*/×÷()%^]+=?$` with at least one operator, or `<number> <unit>` (km, mi, kg, lb, °C, °F, cm, in, ft, m, L, gal).
- **Chip (slot 1):** `= 90` or `≈ 3.1 mi`. Tap inserts the result (replacing a trailing `=` if present).
- **APIs:** your own recursive-descent parser; `Measurement` / `UnitConverter` / `MeasurementFormatter` with the user's locale.
- No currency (that would need network).

### P2-3: Snippets / text expansion (about 1 day)

- Text Replacements already arrive via `UILexicon`. Make sure shortcut → phrase pairs are offered in slot 1 when the typed word equals a shortcut, as Apple does.
- **Keyfold snippets** (app-managed, App Group): `;addr`, `;sig`, and dynamic tokens `{date}`, `{time}`, `{clipboard}` (the last one only on tap, with Full Access).

### P2-4: Translate (spike first: about 0.5 day spike, 2 days build)

- **Spike:** in the keyboard, with Full Access, on a device with English and Spanish already downloaded, call `TranslationSession(installedSource: .init(identifier: "en"), target: .init(identifier: "es"), preferredStrategy: .lowLatency).translate("Hello")`. Measure success and the memory delta.
- **If it works:**
  - A ✨ → **Translate** chip with a language picker set in the app.
  - Download languages in the app with `.translationTask`.
  - Translate the selection or sentence on tap. Replace with Undo, as in Rewrite.
  - `NLLanguageRecognizer` picks the source.
- **If it fails:** use Foundation Models translation on Apple Intelligence devices (mark it "beta"), or skip.

### P3: "Reply to copied message" and sentence completion

- **Reply:** if the clipboard chip detects a fresh string longer than 15 characters while in an empty or nearly empty free-text field, show "✨ Reply". On tap, read the clipboard, generate 3 short replies (`@Generable` array of 3, ≤ 12 words each), and show them in the 3 slots. Tapping inserts one.
- **Sentence completion:** on a ≥ 1.5 s pause mid-sentence in free text, request ≤ 8 tokens with greedy sampling and show the result as a single "…continuation" chip. Cache by context hash. Cancel on any keystroke. Ship it behind a setting and watch for rate-limit errors.

---

## 5. Spikes and tests to run before committing

1. `textContentType` values seen by Keyfold in:
   - Safari (`<input autocomplete="username|email|one-time-code|street-address|tel">`),
   - a WKWebView app,
   - UIKit and SwiftUI `.textContentType(...)` fields,
   - "show password" toggles.
2. Whether iOS swaps Keyfold out on non-secure `.username` / `.oneTimeCode` fields in some hosts. User reports suggest login screens may hide third-party keyboards.
3. `detectPatterns` from the keyboard with and without Full Access: is it silent, and does it fire after copying from Messages' code banner?
4. `UIPasteControl` in the bar targeting the `UIInputViewController`: does it render and paste without the "Allow Paste" alert?
5. Foundation Models in the keyboard:
   - Run 10 rewrites in a row on battery to look for rate limiting.
   - Profile memory with Instruments (expect a flat footprint per DTS).
   - Measure p50/p95 latency on iPhone 15 Pro and newer.
6. `TranslationSession` direct init inside the keyboard.
7. `CNContactStore` authorization as seen from the keyboard after granting it in the app.
8. Selection replacement via `insertText` in Notes, Messages, Mail, Safari text areas, Google Docs and Slack.

---

## 6. Corrections to existing project docs

- `docs/ios-keyboard-parity.md` lines 259 and 372 say AutoFill/OTP/contacts autofill are "System only", with "Workaround: None". The system part is accurate, but there are partial workarounds: the handoff chip, the clipboard code chip, and My Info chips.
- Line 373 says "Writing Tools … System only, None". A custom Foundation Models rewrite is a viable substitute on Apple Intelligence devices.

---

## 7. Sources

Apple documentation and guidelines
- Custom Keyboard, App Extension Programming Guide (secure-field and phone-pad replacement, UILexicon, privacy, host opt-out): https://developer.apple.com/library/archive/documentation/General/Conceptual/ExtensibilityPG/CustomKeyboard.html
- Configuring open access for a custom keyboard (capability lists, Contacts and Location with permission, read-only App Group without Full Access): https://developer.apple.com/documentation/uikit/configuring-open-access-for-a-custom-keyboard
- Handling text interactions in custom keyboards: https://developer.apple.com/documentation/uikit/handling-text-interactions-in-custom-keyboards
- UITextDocumentProxy (inherits UITextInputTraits): https://developer.apple.com/documentation/uikit/uitextdocumentproxy
- UIInputViewController (members; conforms to UIPasteConfigurationSupporting): https://developer.apple.com/documentation/uikit/uiinputviewcontroller
- requestSupplementaryLexicon (contents): https://developer.apple.com/documentation/uikit/uiinputviewcontroller/requestsupplementarylexicon(completion:)
- UITextContentType (all constants): https://developer.apple.com/documentation/uikit/uitextcontenttype
- UITextContentType.oneTimeCode: https://developer.apple.com/documentation/uikit/uitextcontenttype/onetimecode
- Password AutoFill and enabling it on a text input view (QuickType bar contexts; the custom-input-view caveat): https://developer.apple.com/documentation/security/password-autofill and https://developer.apple.com/documentation/security/enabling-password-autofill-on-a-text-input-view
- UIPasteboard.DetectionPattern: https://developer.apple.com/documentation/uikit/uipasteboard/detectionpattern
- UIPasteboard.DetectedValues: https://developer.apple.com/documentation/uikit/uipasteboard/detectedvalues
- detectValuesForPatterns (notifies the user): https://developer.apple.com/documentation/uikit/uipasteboard/detectvaluesforpatterns:initemset:completionhandler:
- detectPatterns (without notifying): https://developer.apple.com/documentation/uikit/uipasteboard/detectpatterns(for:initemset:completionhandler:)-29iwn
- UIPasteControl: https://developer.apple.com/documentation/uikit/uipastecontrol
- App Store Review Guidelines 4.4.1 (keyboards must not launch other apps besides Settings; must work without Full Access): https://developer.apple.com/app-store/review/guidelines/
- TranslationSession init(installedSource:target:preferredStrategy:) (iOS 26.4+): https://developer.apple.com/documentation/translation/translationsession/init(installedsource:target:preferredstrategy:)
- Foundation Models, managing the context window and TN3193: https://developer.apple.com/documentation/foundationmodels/managing-the-context-window and https://developer.apple.com/documentation/technotes/tn3193-managing-the-on-device-foundation-model-s-context-window
- WWDC26 "What's new in the Foundation Models framework" (new on-device model, contextSize 8192 example, image input, guardrail tuning): https://developer.apple.com/videos/play/wwdc2026/241/
- WWDC26 iOS guide: https://developer.apple.com/wwdc26/guides/ios/
- Apple ML Research, on-device latency (0.6 ms per prompt token, 30 tok/s on iPhone 15 Pro): https://machinelearning.apple.com/research/introducing-apple-foundation-models

Apple Developer Forums
- Foundation Models in extensions (system model outside the extension's memory; some extensions block XPC): https://developer.apple.com/forums/thread/833575
- Foundation Models rate limits in app extensions (battery plus background; use respond, not streaming): https://developer.apple.com/forums/thread/789788
- Foundation Models performance reports: https://developer.apple.com/forums/thread/791993
- No public API to identify or return to the host app (Quinn, DTS): https://developer.apple.com/forums/thread/826851
- Pasteboard detection without the notice: https://developer.apple.com/forums/thread/649996
- Paste prompt avoided only via edit menu, shortcut or UIPasteControl: https://developer.apple.com/forums/thread/823447
- Keyboard openURL needs Full Access on iOS 26: https://developer.apple.com/forums/thread/812091

Community and industry
- KeyboardKit, Q2 2026 wrap-up (no WWDC26 keyboard changes; host bundle ID nil since 26.4): https://keyboardkit.com/blog/2026/06/15/wrapping-up-an-eventful-q2
- InfoQ, Foundation Models contextSize and tokenCount (iOS 26.4): https://infoq.com/news/2026/03/apple-foundation-models-context
- Keyboard memory ceiling measurements: https://dev.to/tbds_2dadf2b626f315902eae/the-three-hard-constraints-of-an-ios-keyboard-extension-46af ; React Native app-extension limits: https://reactnative.dev/docs/0.78/app-extensions
- Gboard on login screens: https://discussions.apple.com/thread/255286740 ; 1Password community on the stock keyboard's Passwords button: https://1password.community/discussion/comment/687810
- iOS 16.1 per-app paste permission: https://www.macrumors.com/2022/10/17/ios-16-1-paste-from-other-apps-settings/
- Gboard iOS translate: https://www.gsmarena.com/gboard_for_ios_now_has_inapp_translation_capabilities_-news-36048.php ; keyboard roundup (Gboard/SwiftKey features): https://www.bgr.com/2235008/powerful-iphone-keyboard-alternatives/
- Grammarly App Store listing: https://apps.apple.com/us/app/-/id1158877342 ; Typewise App Store listing: https://apps.apple.com/us/app/typewise-custom-keyboard/id1470215025
- Wispr Flow iPhone keyboard setup (Full Access, network, Flow Sessions): https://docs.wisprflow.ai/articles/7453988911-set-up-the-flow-keyboard-on-iphone
