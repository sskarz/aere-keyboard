# Keyfold suggestion-bar chips: password-manager chip, chip catalogue, arbitration

Date: 2026-11-21. This builds on `docs/research/smart-features-and-autofill.md` (the "earlier doc") and does not repeat it.
Scope: `UIInputViewController` keyboard, iOS 18+ target, iOS 27 SDK, App Store, on-device only.
It also reflects the uncommitted `AereKeyboard/SmartChips.swift` and `FieldContext.swift`.

Tags:
- **[Doc]** Apple documentation or the App Review Guidelines.
- **[DTS]** an Apple engineer on the Developer Forums.
- **[Verified]** checked in this pass on the local iOS 27 simulator runtime or macOS 27.
- **[Community]** vendors, users or blogs, not re-verified.
- **[Test]** unverified; prove it on a device first.

---

## 0. TL;DR

1. **A chip that opens 1Password, Bitwarden, Dashlane, Proton Pass or Apple's Passwords app is not App Store-safe.**
   - Guideline 4.4.1 says keyboards must not "Launch other apps besides Settings" [Doc].
   - DTS reads "other apps" as excluding the *containing* app, which App Review confirmed is allowed [DTS 812091]. Third-party apps remain forbidden.
   - Apple's Passwords app has no "open" URL scheme at all [Verified]. It registers only `otpauth`, `apple-otpauth`, `otpauth-migration` and `apple-otpauth-migration`. Those start an add-verification-code flow; they don't open the list.
2. **A "Settings › Passwords" chip isn't viable either.**
   - Settings is the one allowed target [Doc]. But the only public URL, `UIApplication.openSettingsURLString`, opens *Keyfold's own* Settings page [Doc].
   - The deep paths (`prefs:`, `App-prefs:root=PASSWORDS`) use private schemes. On iOS 27, Settings marks `prefs` and `settings-navigation` `CFBundleURLIsPrivate` [Verified]. Using them risks rejection under 2.5.1 and breaks between releases [Community].
   - Since iOS 26, opening any URL from a keyboard needs Full Access, and Apple calls that change intentional [DTS 812091].
3. **Best safe design: a three-part "AutoFill bridge".**
   - **(a) Keep the 🔑 chip** that switches to the next keyboard, with smarter labels and a first-use hint.
   - **(b) In-app onboarding** that teaches the host's edit-menu path (*touch and hold the field › AutoFill › Passwords*) [Community / Test with Keyfold up]. It also explains keyboard order and links the AutoFill provider settings from the *app* via `ASSettingsHelper.openCredentialProviderAppSettings` (iOS 17+) [Doc; whether a non-provider app may call it is Test].
   - **(c) A content-blind "Paste" chip** in non-secure credential fields: never stored, never shown, read only on tap.
   - A dedicated "Paste password" chip adds risk and little value. iOS already swaps Keyfold out of secure fields, so it would only appear in "show password" fields.
4. **Top 5 chips to build next**, beyond paste code/link, calculator/units, My Info/domains and emoji:
   1. Universal **Undo** for any chip insert.
   2. **Date / time / time-zone** chip.
   3. **Snippets and signature**.
   4. **Symbols and kaomoji**.
   5. **Language-switch** chip.

   Next after those: contacts' phone/email (after a permission spike) and selection actions (Copy, Cut, case).
5. **Arbitration:** use one priority resolver with 8 classes and 1 context chip at most, plus a same-family exception.
   - The autocorrect candidate is never displaced.
   - Each chip has an explicit expiry and a per-trigger dismiss memory.
   - All evaluators together stay under 1 ms on the main thread per keystroke.
   - The clipboard is never read to decide anything.

---

## 1. Password-manager chip

### 1.1 Can a keyboard open another app?

| Mechanism | Works in a keyboard? | Review status | Source |
|---|---|---|---|
| `UIApplication.shared.open` | Not at compile time. `shared` is marked unavailable to extensions. | — | [Doc] |
| `extensionContext?.open(_:)` | Documented for Today widgets and iMessage. In a keyboard it silently does nothing. Hex's notes say the same of SwiftUI `Link` and the `openURL` environment action. | — | Hex `ios/HEXKeyboard/ContainingAppOpener.swift`; [Community] |
| Responder-chain `UIApplication` plus `open(_:options:completionHandler:)` through the ObjC runtime | **Yes.** DTS's own accepted answer walks `next` to a `UIApplication` and calls `open`. Hex does the same via `NSSelectorFromString("openURL:options:completionHandler:")`. The bare `openURL:` is a no-op since iOS 18. | **Allowed for the containing app only**: "launching the container app from a keyboard extension was confirmed as allowed by App Review" [DTS 812091]. Since iOS 26 it fails without Full Access ("sandbox extension" error); Apple says that is intentional. | [DTS 812091], Hex README §Opening Hex |
| Same trick to `onepassword://`, `bitwarden://` and so on | Technically it would open them. | **Violates 4.4.1** ("must not … Launch other apps besides Settings"). It's a binary-visible scheme string, so it's easy for review to spot. | [Doc] |
| Two hops: keyboard → Keyfold app → `UIApplication.open("bitwarden://")` | Technically works (the app needs `LSApplicationQueriesSchemes` only for `canOpenURL`). | **High risk**: it is plainly a keyboard launching a third-party app through a relay. The user also lands in the manager with no way back except the status-bar "◀ App" crumb. There is no API to return to the host [DTS 826851]. | Inference from [Doc] / [DTS] |
| `canOpenURL` to detect which manager is installed | Unavailable (needs `UIApplication`). | — | [Doc] |

**URL schemes found:**

| App | Scheme | Source |
|---|---|---|
| Bitwarden | `bitwarden`, `otpauth`, `org-appextension-feature-password-management` | Read from `bitwarden/ios` `Info.plist` [Verified] |
| Apple Passwords (iOS 27, bundle `com.apple.Passwords`) | `otpauth`, `apple-otpauth`, `otpauth-migration`, `apple-otpauth-migration` only. No `passwords://`. Its home-screen quick actions (`search`, add) aren't URL-addressable. | iOS 27 simulator runtime and macOS 27 `Passwords.app/Info.plist` [Verified] |
| Settings (iOS 27) | `prefs` (private), `settings-navigation` (private), `app-prefs` ("Installed Application Settings", the one behind `openSettingsURLString`), `prefs-prebuddy`, `os-automatic-updates`, `os-beta-updates`, `prefs-tvprovider` | iOS 27 simulator runtime `Preferences.app/Info.plist` [Verified] |
| 1Password | `onepassword://` | [Community, not verified] |
| Dashlane | `dashlane://` | [Community, not verified] |
| Proton Pass | Unknown. Its repo path didn't resolve in this pass. | — |

**Shipping keyboards:**
- In this pass I found no App Store keyboard that opens third-party apps.
- Keyboards that open apps open their own containing app: Gboard and SwiftKey for settings and sign-in, Wispr Flow and Hex/Keyfold for dictation sessions [Community], which DTS confirms is allowed.
- Password managers don't ship keyboards for this: iOS swaps any custom keyboard out of secure fields anyway [Doc].

### 1.2 Sanctioned routes to AutoFill, and who owns each

| Route | Who triggers it | Usable by Keyfold? |
|---|---|---|
| QuickType AutoFill bar (key icon, suggested logins, codes) | System keyboard only | **No.** Only via the 🔑 switch. |
| `ASCredentialProviderViewController` (1Password, Bitwarden and other providers) | The system AutoFill UI → the provider. Surfaced only in the system bar or sheet. | **No** (Keyfold would have to *be* a password manager). |
| Host **edit menu › AutoFill › Passwords / Contact** (iOS 17+), and **Scan Text** (`captureTextFromCamera`, iOS 15+) | The **host** text view's edit menu after a touch and hold | **Not triggerable.** "If that app provides an editing menu… the keyboard has no access to it" [Doc]. The menu belongs to the host, so it should still appear with Keyfold up **[Test]**. Teach it in onboarding. |
| `ASSettingsHelper.openCredentialProviderAppSettings` / `openVerificationCodeAppSettings` (iOS 17+) | An app | **App only.** Use it as an "Set up AutoFill" button in Keyfold's onboarding. Whether it works for an app that isn't a provider is **[Test]**; the fallback is text instructions. |
| `UIApplication.openSettingsURLString` | App, or keyboard via the responder chain plus Full Access | Opens **Keyfold's** Settings page only. Not Passwords. |

### 1.3 Recommended App-Store-safe design

1. **🔑 chip (keep and refine).**
   - Today `offersAutoFillSwitch` covers username, email, password, newPassword and oneTimeCode.
   - In `decorate` the chip is suppressed for sensitive roles; `KeyboardView.autoFillChip` shows it full-width instead.
   - Proposed changes:
     - **Labels:** `.username` / `.email` → "🔑 Passwords"; `.password` / `.newPassword` in show-password fields → "🔑 AutoFill"; `.oneTimeCode` → "AutoFill Code" (already the case).
     - **Tap:** `advanceToNextInputMode()`. **Long-press:** `handleInputModeList`. Both are already in place.
     - **First-use hint**, shown once in the bar after the first tap: "Switch back with 🌐". iOS gives no way to list enabled keyboards, so if the next keyboard is Emoji the hint helps.
2. **In-app "Passwords & codes" onboarding card.** No keyboard work is needed.
   - (a) Put "English (US)" right after Keyfold in Settings › General › Keyboard › Keyboards.
   - (b) "Touch and hold the field › AutoFill › Passwords" works without switching (**verify on iOS 18 and 27 with Keyfold active first**).
   - (c) A **Set up AutoFill** button that calls `ASSettingsHelper.openCredentialProviderAppSettings` from the app, so the user can turn on 1Password or Bitwarden as a provider. The fallback is the text path.
   - (d) Verification codes: Settings › General › AutoFill & Passwords › Delete After Use.
3. **No Settings › Passwords chip, and no manager-launch chip.** Reasons: private schemes (2.5.1), 4.4.1, the Full Access requirement since iOS 26, and no return path to the host.
4. **"Paste" in credential fields (privacy review).**
   - **Acceptable** if:
     - the label is content-blind ("📋 Paste", never "Paste password", since `detectPatterns` can't recognise a password);
     - it shows only in **non-secure** `.username` / `.email` / `.password` / `.newPassword` fields while `changeCount` has changed within the last **90 s** (managers clear the clipboard at about 90 s [Community]);
     - it reads `UIPasteboard.general.string` **only on tap**, which is equivalent to the edit menu's Paste;
     - it doesn't keep the string beyond the `insertText` call, and doesn't feed the n-gram, Undo buffer, telemetry, Paste Dictation recovery or LLM;
     - it requires Full Access, and accepts the one-time "Allow Paste" prompt.
   - Secure fields never show Keyfold, so this mainly helps "show password" toggles and username fields.
   - Value: low to medium. Review risk: low (4.4.1 "collect user activity only to enhance functionality"). **Fold it into the in-progress paste chip, not a separate chip.**
   - **Don't** inspect the string to decide whether it "looks like a password".
   - **Don't** offer Paste in `.creditCard*` fields.

---

## 2. Chip catalogue

Columns:
- **FA:** Full Access needed.
- **Mem / lat:** extra resident memory and per-keystroke cost.
- **Risk:** App Review risk.

Competitor notes are [Community]: Apple QuickType (proactive "my number is", "I'm at", "I'm free", Text Replacements, emoji); Gboard and SwiftKey (clipboard, translate, GIF/search, cloud); Grammarly (rewrites, cloud); Fleksy (gesture undo/redo, in-keyboard "apps", cloud); Typewise (offline-first, swipe gestures); KeyboardKit (autocomplete, emoji, open source).

### 2.1 Feasible and recommended

| Chip | Trigger | Inserts / does | API | FA | Privacy | Mem / lat | Value | Risk |
|---|---|---|---|---|---|---|---|---|
| **Universal Undo** | Right after any chip insert, autocorrect, Paste, domain or calc result (generalizes Undo Cleanup) | Restores the previous text: `deleteBackward` × inserted length (after checking `documentContextBeforeInput` still ends with it), then re-inserts the original | `UITextDocumentProxy` | No | Hold only the last inserted string, in memory, ≤ 8 s; nothing in sensitive roles | ~0 / ~0 | **High.** It builds trust for every other chip. | None |
| **Date / time** | `today`, `tomorrow`, `tonight`, `next fri`, `in 3 weeks`, `now`, `;date`, or a phrase `NSDataDetector(.date)` detects at the end of the context | "Fri, 28 Nov", "3:40 PM", ISO date on long-press | `NSDataDetector`, `DateFormatter` (locale), `Calendar` | No | Context only | <1 MB / ~0.3 ms (run only after a word boundary) | **High.** No competitor does this offline. | None |
| **Time-zone conversion** (with the calculator) | `3pm PST`, `15:00 CET`, `9am in Tokyo` (a bundled city→TZ table) | "6:00 PM EST" (the user's zone) | `TimeZone`, `DateFormatter` | No | — | ~50 KB / ~0.1 ms | Medium | None |
| **Snippets / templates / signature** | `;sig`, `;addr`, or a shortcut that exactly matches the typed word; Text Replacements from `UILexicon` | The expansion; tokens `{date}`, `{time}`, `{name}` (from My Info) | App Group JSON (read-only without FA [Doc]), `requestSupplementaryLexicon` | No | User-authored. Never in sensitive roles. | <100 KB / hash lookup | **High** (Apple has only Text Replacements, which many people don't know) | None |
| **Symbols** | `->` → `→`, `(c)` → `©`, `tm` → `™`, `1/2` → `½`, `deg` / `°c` → `°`, `+-` → `±`, `!=` → `≠`, `x` between digits → `×`, `eur` → `€` | The symbol, replacing the trigger | Bundled table | No | — | ~10 KB / ~0 | Medium | None |
| **Kaomoji** | `shrug`, `tableflip`, `lenny`, `:shrug:` | `¯\_(ツ)_/¯` and so on | Bundled table of about 50; needs a settings toggle | No | — | ~5 KB | Medium (fun) | Low (4.4.1 sticker clause covers images, and this is text) |
| **Language switch** | `NLLanguageRecognizer` over the last 8+ words gives a language Keyfold supports with confidence > 0.9 ≠ the active one; once per field | Switches Keyfold's language model and layout (not iOS's) | `NLLanguageRecognizer`, Keyfold's `primaryLanguage` | No | Context only | <1 MB / ~0.2 ms on word boundaries | High for bilingual users; nil for monolingual | None |
| **Contacts' phone / email** | `<Contact name>'s number/email is`, or `@` + a name in an email field | `+1 555…`, `sam@…` | `CNContactStore` with Full Access and permission [Doc], predicate `predicateForContacts(matchingName:)` with only the needed keys | **Yes + permission** | Only after an explicit trigger; nothing cached across launches; needs `NSContactsUsageDescription` | ~1–2 MB transient / 2–10 ms async | Medium | Low to medium (5.1.1 purpose string; 4.4.1 "obvious use"). **Spike** whether the permission the app grants carries over to the keyboard. |
| **Selection: Copy / Cut / Aa** | `selectedText` non-empty | Copy: write to `UIPasteboard`. Cut: copy, then `deleteBackward` (**[Test]**: deleting the selection per host). Aa: cycles UPPER / Title / lower and replaces via `insertText` (**[Test]** per host). | Proxy, `UIPasteboard` | Copy/Cut: Yes. Aa: No. | Never in sensitive roles | ~0 | Medium (the host menu already offers Copy and Cut; case change is unique) | None |
| **Tracking / flight number paste** | Field `.shipmentTrackingNumber` / `.flightNumber` plus `detectPatterns` `\.shipmentTrackingNumbers` / `\.flightNumbers` | The number | `UIPasteboard.detectPatterns` (silent) | Yes | Read on tap | async | Low (rare fields). **Make it a `PasteKind`, not a new chip.** | None |
| **Numeric OTP layout** | `.oneTimeCode` or `keyboardType` `.numberPad` / `.decimalPad` / `.asciiCapableNumberPad` (only phone pads are swapped out [Doc]) | Opens on a big digit pad plus the Paste-code chip | Traits | No | Privacy mode on | — | Medium. It's a layout feature, not a chip. | None |
| **Hashtag completion** | `#` + 2 letters in `.standard` free text | The user's own previously typed tags (local, opt-in) | n-gram store | No | Learned locally; off in sensitive roles | ~50 KB | Low to medium | None |
| **@mention** | `@` + letters in non-email free text | Names from `UILexicon` | Existing | No | — | — | Low (hosts often have their own pickers) | None |
| **Recent dictations** | Long-press Paste Dictation | A list of the last 3 transcripts | App Group (existing recovery) | No | Expire after 24 h; never in sensitive roles | ~0 | Low (incremental) | None |
| **`.com` / URL** | `.url` / `.webSearch` role, token without a TLD | `.com`, `.org`, long-press for a country TLD | — | No | — | — | Low to medium (Apple has a `.com` key) | None |

### 2.2 Not recommended or not feasible

| Chip | Why |
|---|---|
| **"My location" / current address** | Location Services are allowed with Full Access and permission [Doc], but turning coordinates into an address needs `CLGeocoder`, which is network-backed and breaks on-device only. A location prompt from a keyboard also feels intrusive. **Use My Info Home/Work addresses instead.** |
| **Recent screenshots / photos** | Camera Roll access needs Full Access and permission [Doc]. `insertText` accepts only `String`, so the image would have to go through the clipboard and the user pastes it. Thumbnails also strain the ~48–60 MB budget. Skip. |
| **Currency conversion** | Rates need the network. A static or user-entered rate goes stale and misleads. Skip (units only). |
| **Host Undo / Redo** | The keyboard can't reach the host's `UndoManager` or responder chain [Doc]: "no access" to the edit menu. Use Keyfold-owned Undo (above), and mention shake or three-finger-swipe undo in onboarding. |
| **Select all** | A keyboard "cannot select text" [Doc]. `adjustTextPosition` only moves the caret. |
| **Switch to emoji/123 shortcut chips** | Keys already exist, and bar space is precious. Use the auto numeric layout instead. |
| **Translate** | Spike only (earlier doc, P2-4). |
| **GIF / sticker / web search** (Gboard, SwiftKey, Fleksy) | Network only. |
| **Synonyms / thesaurus** | No on-device API. `NLEmbedding` costs tens of MB [Test]. |
| **AI rewrite** | Declined by the owner. |

---

## 3. Top-row arbitration

The existing `SmartChips.decorate` does this:
- domain completion replaces everything;
- the calculator is inserted at index 0, ahead of 🔑 and Paste;
- emoji appears only when there are no chips;
- literals are dropped first, the autocorrect candidate is kept, and the cap is 3.

Replace the ad-hoc ordering with a **scored resolver**.

**Classes (highest first).** One class wins slot 1.

| # | Class | Examples | Slots | Expires |
|---|---|---|---|---|
| P0 | State | Recording, cleaning, Paste Dictation recovery | Whole bar | With the state |
| P1 | Repair | Undo Cleanup, Universal Undo, autocorrect revert | Slot 1 (full width if nothing else) | Next non-space keystroke, or 8 s |
| P2 | Field intent | 🔑 Passwords / AutoFill Code; Paste code in an OTP field; domain list after `@` | Full width in sensitive roles; domains take all 3 | While the role or token holds |
| P3 | Exact answer | `= 90`, `≈ 3.1 mi`, `Fri, 28 Nov`, `6:00 PM EST`, symbol replacement | Slot 1 | Next char that breaks the trigger |
| P4 | Fresh clipboard | Paste link / address / code / tracking | Slot 1 | 120 s, once per `changeCount`, or 3 keystrokes ignored |
| P5 | Personal data | My Info, contacts, snippets, language switch | Up to 2 if same family (two emails), otherwise 1 | Trigger broken |
| P6 | Decorative | Emoji, kaomoji | Slot 3 only, never over autocorrect | Next word |
| P7 | Predictions | n-gram, autocorrect | Remaining slots | Per keystroke |

**Rules:**
1. **Cap: 1 context chip** (P1–P5). The exception is a same-family pair, such as two emails or two My Info values. Domain completion is the only class allowed all 3 slots.
2. In free text, **keep at least 1 prediction slot** whenever the winner is P3–P5. **Never drop the autocorrect candidate** (it is applied on space; keep the existing `result[2] = auto` rule).
3. **Ties within a class:** trigger exactness first (an explicit `;sig` beats a heuristic "my email is"), then recency (clipboard), then user tap-through rate (local counter, no content).
4. **Dismiss memory:** if a chip is shown and the user types 3 characters without tapping, suppress that trigger hash for the field (`documentIdentifier`). For the clipboard, suppress that `changeCount`.
5. **Stability:** a chip must hold ≥ 300 ms before another class can replace it in the same slot (hysteresis), except P0 and P1. This avoids slot jumping during fast typing.
6. **Sensitive roles** (`isSensitive`): only P0, P2 and the content-blind P4 Paste. No P3, P5, P6 or P7.
7. **Budget:**
   - All synchronous evaluators run on word or char boundaries in **< 1 ms total** (measure with the existing signposts in `KeyboardSignpost.swift`).
   - `detectPatterns` runs async, only when `changeCount` changes, and requires Full Access.
   - Contacts run async with a 50 ms cap; if late, drop the chip.
   - Nothing reads clipboard contents before a tap.
8. **Settings:** one toggle per family (Calculator & units, Dates, Snippets, Symbols & kaomoji, Emoji, Clipboard, Contacts, Passwords chip), with `AppGroupConfig` flags as today.

**Five highest-value chips to build next** (beyond paste code/link, calc/units, My Info/domains, emoji):

| Rank | Chip | Effort | Why |
|---|---|---|---|
| 1 | **Universal Undo** (generalize Undo Cleanup to every chip insert) | ~0.5 day | Makes every other chip safe to accept; no permissions |
| 2 | **Date / time and time zone** | ~1 day | Offline, no FA, distinctive (`NSDataDetector` + `DateFormatter`) |
| 3 | **Snippets and signature** (App Group, `;` shortcuts, Text Replacement surfacing, `{date}` tokens) | ~1 day plus an app editor | Works without Full Access; high daily value |
| 4 | **Symbols and kaomoji** | ~0.5 day | Tiny tables, fun, zero risk |
| 5 | **Language switch** (if Keyfold ships ≥ 2 languages; otherwise contacts' phone/email after a permission spike) | ~0.5 day | Fixes a real pain for bilingual typists using `NLLanguageRecognizer` |

**Spikes before shipping:**
- Edit-menu AutoFill availability with Keyfold active (iOS 18 / 26 / 27; Safari, a UIKit field, a SwiftUI field).
- `ASSettingsHelper.openCredentialProviderAppSettings` called from a non-provider app.
- `deleteBackward` and `insertText` on a selection across hosts.
- Contacts authorization as seen from the keyboard.

---

## 4. Sources

- App Store Review Guidelines 4.4, 4.4.1, 2.5.1: https://developer.apple.com/app-store/review/guidelines/
- Custom Keyboard, App Extension Programming Guide (no selection, no edit-menu access; Location, Address Book and Camera Roll need Full Access and permission; network): https://developer.apple.com/library/archive/documentation/General/Conceptual/ExtensibilityPG/CustomKeyboard.html
- DTS: opening the container app from a keyboard via responder-chain `UIApplication.open`; App Review allows the container app; Full Access required since iOS 26 (intentional): https://developer.apple.com/forums/thread/812091
- DTS: no API to return to the host: https://developer.apple.com/forums/thread/826851
- `ASSettingsHelper` (iOS 17+: `openCredentialProviderAppSettings`, `openVerificationCodeAppSettings`, `requestToTurnOnCredentialProviderExtension`): https://developer.apple.com/documentation/authenticationservices/assettingshelper
- `UIApplication.openSettingsURLString` (the app's own settings): https://developer.apple.com/documentation/uikit/uiapplication/opensettingsurlstring
- `UIInputViewController` members: https://developer.apple.com/documentation/uikit/uiinputviewcontroller
- `UITextDocumentProxy` members (no selection API; `adjustTextPosition`, `selectedText`): https://developer.apple.com/documentation/uikit/uitextdocumentproxy
- `UIPasteboard.DetectionPattern` (calendarEvent, emailAddress, flightNumber, link, moneyAmount, number, phoneNumber, postalAddress, probableWebSearch/URL, shipmentTrackingNumber): https://developer.apple.com/documentation/uikit/uipasteboard/detectionpattern
- Apple Support, filling passwords (AutoFill button, "Other Passwords"): https://support.apple.com/guide/iphone/automatically-fill-in-passwords-iphf9219d8c9/ios
- Bitwarden iOS `Info.plist` URL schemes: https://github.com/bitwarden/ios (`Bitwarden/Application/Support/Info.plist`)
- Local verification (iOS 27 simulator runtime 24A5355p): `RuntimeRoot/Applications/Passwords.app/Info.plist` (URL types `otpauth`, `apple-otpauth`, `otpauth-migration`, `apple-otpauth-migration`) and `Preferences.app/Info.plist` (`prefs` and `settings-navigation` private; `app-prefs` public); macOS 27 `/System/Applications/Passwords.app` gives the same list.
- Hex: `ios/HEXKeyboard/ContainingAppOpener.swift`, `ios/README.md` §Opening Hex.
- Earlier Keyfold research: `docs/research/smart-features-and-autofill.md`.

Not verified in this pass, because web search was blocked by bot checks:
- 1Password, Dashlane and Proton Pass schemes.
- Whether any shipping keyboard opens third-party apps.
- The exact iOS version and wording of the edit-menu "AutoFill › Passwords / Contact" item.
