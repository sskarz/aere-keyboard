# Password manager in a sheet, and more suggestion-bar chips

Date: 2026-11-21. Current release: iOS 27.x. Developers report 27.0.1 and a 27.2 RC; Xcode 27.3 beta ships the iOS 27.3 SDK.
This builds on `docs/research/smart-features-and-autofill.md` and `docs/research/suggestion-bar-chips.md` and doesn't repeat them.

Tags:
- **[Doc]** Apple documentation, SDK headers or the App Review Guidelines.
- **[DTS]** an Apple engineer on the Developer Forums.
- **[Spike]** verified in this pass on the iOS 27.3 simulator with a throwaway keyboard. Full Access was off. See section 4.
- **[Community]** vendors, users or blogs.
- **[Test]** not verified; check on a device first.

---

## 0. Verdict

**Can a chip open a password manager in a sheet? Not from the keyboard; the system already offers that sheet from the host's edit menu.**

1. **A keyboard can present sheets [Spike].**
   - `present(_:animated:)` works from `UIInputViewController`. A plain sheet, `UIDocumentPickerViewController`, `UIActivityViewController` and `CNContactPickerViewController` all appeared, with Full Access off.
   - They are **confined to the keyboard's own window** (`_UIHostedWindow`, 402×216 pt on iPhone 17 Pro). They never cover the host app.
   - Growing the keyboard to 560 pt gave the picker a near full-height panel.
2. **None of those sheets can return a credential.**
   - Credential providers (Apple Passwords, 1Password, Bitwarden and others, via `ASCredentialProviderViewController`) are invoked only by the system AutoFill UI. A keyboard has no API to request them [Doc].
   - `ASAuthorizationController` with `ASAuthorizationPasswordProvider` failed in the keyboard with `AuthorizationError 1004`: "The calling process does not have an application identifier" [Spike].
     - The simulator build was ad-hoc signed. On a device, a signed Keyfold would at best get credentials for **Keyfold's own** associated domains, not the host site's [Doc].
   - The Passwords app has no "open" URL scheme. Launching any other app breaks guideline 4.4.1, which still says keyboards must not "Launch other apps besides Settings" (re-read today) [Doc].
3. **The sheet the user wants already exists, owned by the system.**
   - Since iOS 18, *touch and hold any text field › AutoFill › Passwords* opens a picker. It covers Apple Passwords and any third-party provider that sets `ProvidesTextToInsert` and implements `prepareInterfaceForUserChoosingTextToInsert()` [Doc, DTS 762705]. Proton Pass and Bitwarden document it [Community].
   - The host's edit menu shows the **AutoFill** item while a third-party keyboard is up [Spike].
   - The keyboard can't open that menu: "the keyboard has no access to it" [Doc].
4. **Best UX:** keep the existing 🔑 chip, which switches to Apple's keyboard and its AutoFill bar. Add a one-line coach tip that teaches *touch and hold › AutoFill › Passwords*. Do **not** build an in-keyboard credential list (section 1.6).

---

## 1. Password manager in a sheet

### 1.1 Option by option

| Option | Can the keyboard show it? | Returns a credential? | Full Access | App Store | Evidence |
|---|---|---|---|---|---|
| System AutoFill / Passwords picker (QuickType key icon, "Other Passwords") | **No.** Only Apple's keyboard and the host edit menu can open it. | n/a | — | — | [Doc] custom keyboard guide; `UIInputViewController` header has no such API in iOS 27.3 |
| Third-party provider (`ASCredentialProviderViewController`) | **No.** The system starts it from AutoFill UI only. | n/a | — | — | [Doc] |
| Apple Passwords app | **No.** No open scheme; only `otpauth`/`apple-otpauth`. 4.4.1 forbids launching it anyway. | n/a | Opening URLs needs FA since iOS 26 | Reject | Earlier doc §1.1, [Doc] 4.4.1 |
| `ASAuthorizationController` password/passkey request | Runs, then fails | **No** (error 1004 in spike; on device only Keyfold's own domains) | No | OK but useless | [Spike], [Doc] |
| Share sheet (`UIActivityViewController`) | **Yes**, inside the keyboard window | **No.** Share extensions receive data; they don't return credentials. | No | Grey: it runs other apps' share extensions from a keyboard | [Spike] |
| Document picker (`UIDocumentPickerViewController`) | **Yes**, inside the keyboard window | **No** (files only). `insertText` takes only `String`. | No | OK | [Spike] |
| Contact picker (`CNContactPickerViewController`) | **Yes**, inside the keyboard window | Contact fields, not passwords | No (no Contacts permission; banner says "Private Access to Contacts") | OK | [Spike] |
| Any other extension point | None gives a keyboard credentials. Keyboards can't host or start AutoFill, Safari, or Share extensions for data return. | — | — | — | [Doc] |

### 1.2 Sheets inside a keyboard [Spike]

- Presenting works from `UIInputViewController`, both a plain view controller and system pickers (out-of-process remote views).
  - It worked without Full Access.
  - It worked on iOS 27.3; earlier releases weren't tested.
- The presented view is limited to the keyboard's own window:
  - page sheet: 402×160 pt;
  - document picker: 402×180 pt;
  - share sheet: 384×171 pt;
  - at the default height, all of them are cramped.
- After the keyboard's height constraint was raised to 560 pt, the document picker and contact picker filled 402×560 pt. They were usable, and the host stayed visible above them.
- What a keyboard can't do: cover the host or present full screen. The archived guide says custom keyboards draw only within their primary view [Doc].
- On a device, test:
  - whether hosts and iOS clamp very tall keyboards (iPad, landscape);
  - how the sheet's own keyboard behaves when the picker has a search field. The keyboard can't type into its own sheet with itself; the system may show Apple's keyboard there.

### 1.3 Requesting credentials or triggering AutoFill: no API

- The `UITextDocumentProxy` surface is unchanged in the iOS 27.3 SDK [Doc, header]:
  - `insertText`, `deleteBackward`, context before and after, `selectedText`, `adjustTextPosition`, marked text, `documentIdentifier`, `documentInputMode`;
  - the traits.
- `UIInputViewController` adds nothing since iOS 11.
- **Traits are readable:** `textContentType`, `isSecureTextEntry`, `keyboardType`, `passwordRules`. New readable traits since iOS 18 are `writingToolsBehavior`, `conversationContext` (18.4), `allowsNumberPadPopover` (26) and `grammarCheckingType` (27).
  - Nothing among them *requests* data.
- **`UIResponder.captureTextFromCamera(_:)` / `UIAction.captureTextFromCamera`** act on the *host's* `UIKeyInput` responder. The keyboard can't reach it. The host edit menu's AutoFill › Scan Text is the user path [Doc, Community].
- **`UIConversationContext` (iOS 18.4).** Messaging hosts attach the thread to the field for Apple Intelligence Smart Reply [Doc].
  - In the spike, a field with a `UIMessageConversationContext` gave the third-party keyboard `textDocumentProxy.conversationContext == nil`, with Full Access off [Spike].
  - Treat it as system keyboard only. The owner also declined AI features.
- **iOS 18 credential-provider text insertion** (`prepareInterfaceForUserChoosingTextToInsert`, `completeRequest(withTextToInsert:)`) is for *providers*. Keyfold isn't a provider (section 1.6).
- **WWDC26 / iOS 27:** no keyboard API changes [Community, and the header diff above]. A 17 pt platter regression in iOS 27 is the only keyboard news (FB24460699).

### 1.4 What third-party keyboards get in credential fields

Spike on the iOS 27.3 simulator, non-secure `UITextField`s:

| Field | Keyboard shown | Notes |
|---|---|---|
| `isSecureTextEntry = true` | Apple's | Documented [Doc]. |
| `textContentType = .username` | **Apple's.** The custom keyboard never loaded, in two runs. | **New finding.** It matches reports that Gboard "disappears" on login screens [Community]. Check on a device whether this depends on AutoFill Passwords being on. |
| `.password` with secure entry off ("show password") | Custom | Privacy mode matters here (already built). |
| `.newPassword` (non-secure) | Custom | |
| `.emailAddress` | Custom | The 🔑 chip is most useful here: email is often the login name. |
| `.oneTimeCode` | Custom | Apple: with a custom input view, "iOS can't display the necessary AutoFill UI" [Doc]. |

**Consequence:** the 🔑 chip will mostly appear in email, OTP and "show password" fields, not in username fields. iOS already hands those to Apple's keyboard. `FieldRole.offersAutoFillSwitch` can keep `.username` as a harmless fallback.

### 1.5 How shipping keyboards and password managers handle it

- **Gboard, SwiftKey, Grammarly:** none shows iOS AutoFill. Users report Gboard vanishing on login screens [Community].
- **Password managers** (1Password, Bitwarden, Keeper, KeePassium, Proton Pass):
  - On iOS they ship **AutoFill credential provider extensions**, not keyboards. They fill through Apple's QuickType "Passwords" button and, since iOS 18, through *touch and hold › AutoFill › Passwords* in any field [Community: vendor docs].
  - I found no current iOS password manager that ships a custom keyboard for filling. That's expected: iOS swaps custom keyboards out of secure fields, and per the spike out of `.username` fields too.

### 1.6 Why not our own vault in the keyboard

A credential list inside Keyfold, read from Keyfold's own App Group store, is a bad idea:

1. **Security.**
   - Secrets would sit in a store shared by the containing app and an extension that processes every keystroke. A keyboard is a high-value target.
   - Users can't verify that Keyfold doesn't log what it inserts.
   - Keychain sharing with the extension needs Full Access and widens the attack surface.
   - There's no phishing protection: the system matches credentials to the host's verified domain or app, but a keyboard can't even learn the host's bundle ID (nil since iOS 26.4 [DTS 826851]).
2. **It doesn't reach the fields that matter.** Secure fields, and in the spike `.username` fields, never show Keyfold.
3. **Trust and review.**
   - 4.4.1 limits data collection to "enhance the functionality" of the keyboard.
   - A keyboard that stores passwords invites 5.1.1 scrutiny and a scary privacy label.
   - Users already have a vetted manager.
4. **It duplicates a system feature** that now works in every field (iOS 18 AutoFill › Passwords).

### 1.7 Recommended design

1. **Keep the 🔑 chip** (`.switchKeyboard`, `FieldRole.offersAutoFillSwitch`):
   - tap calls `advanceToNextInputMode()`;
   - hold opens the input-mode list;
   - labels: "Passwords" for email / show-password fields, "AutoFill Code" for OTP.

   No change needed.
2. **Add a one-time coach line in credential roles** (email / password / OTP, `state == .idle`): *"Or touch and hold the field › AutoFill › Passwords"*.
   - Show it in the bar for about 4 s, at most 3 times in total, counted in `AppGroupConfig`.
   - Users then reach Apple Passwords or their own manager **without leaving Keyfold**; the spike shows the AutoFill item with a custom keyboard up.
   - Effort: XS. No Full Access. No review risk.
3. **In-app onboarding card:** "Passwords, passkeys and codes come from iOS". Cover:
   - the long-press path;
   - putting the English keyboard right after Keyfold;
   - turning on your manager in Settings › General › AutoFill & Passwords (`ASSettingsHelper.openCredentialProviderAppSettings` from the app, earlier doc).
4. **Don't build:**
   - an in-keyboard vault;
   - a chip that opens a password app;
   - an `ASAuthorizationController` chip;
   - a share- or document-sheet "password" flow.

---

## 2. Chip ideas beyond the earlier docs

Already covered elsewhere, so not repeated here:
- Universal Undo, Date / time and time zone, snippets, symbols and kaomoji, language switch, and contacts via `CNContactStore`: `suggestion-bar-chips.md` §2.
- Calculator / units, My Info, email domains, paste code / link, emoji: shipped in `SmartChips.swift`.
- Translate via a `TranslationSession` spike: `smart-features-and-autofill.md` P2-4.

Memory budget: about 48–70 MB `phys_footprint`. Out-of-process pickers (remote view services) add little to Keyfold's own footprint, but their frameworks (ContactsUI, SwiftUI) still map pages. Measure with Instruments.

### 2.1 Ranked

| # | Chip | Value | API | Full Access | Effort | Memory | Review risk | Status |
|---|---|---|---|---|---|---|---|---|
| 1 | **Paste chip via `UIPasteControl`** (replaces the `UIPasteboard` read for the Paste-code / link chip) | High if it works: pasting without the "Allow Paste" alert, and possibly **without Full Access** | `UIPasteControl` with `target` = the input view controller, `pasteConfiguration = UIPasteConfiguration(forAccepting: NSString.self)`, override `paste(itemProviders:)` [Doc: `UIInputViewController` conforms to `UIPasteConfigurationSupporting`] | **Maybe not.** It rendered **active** with FA off once the simulator pasteboard had text. | S (0.5 d + device test) | ~0 | Low | [Spike] renders and enables; **tap-to-paste untested** (no tap access in the spike). Styling is limited to the system control: label/icon, tint, corner style. |
| 2 | **Insert contact** (pick a person, insert a phone / email / address) | Medium–high: "what's Sam's number" without leaving the chat. No Contacts permission. | `CNContactPickerViewController` presented in a keyboard temporarily raised to about 520–560 pt; insert `CNContactProperty` with `predicateForSelectionOfProperty` | **No** (the picker is out of process and gives "Private Access to Contacts") | M (1–1.5 d) | Small (remote view); ContactsUI mapped | Low–medium (a tall keyboard is unusual but allowed) | [Spike] presents at 402×560 with FA off. Selection callback untested. Trigger: a chip on "number is" / "email is" in free text, or the ••• menu. |
| 3 | **Translate selection** (system sheet with a Replace button) | Medium–high for bilingual users. On-device. | SwiftUI `.translationPresentation(isPresented:text:replacementAction:)` (iOS 17.4+) hosted in the keyboard and raised in height; `replacementAction` → delete the selection and `insertText` | Probably not [Test] | M (spike 0.5 d, build 1.5 d) | SwiftUI hosting plus Translation UI: **measure** | Low | Not spiked: Translation assets aren't reliable in the simulator. Fallback: the direct `TranslationSession` route in the earlier doc. Needs a selection (`selectedText`) or the current sentence. |
| 4 | **Cursor and selection helpers**: word-jump ◀ ▶, "start / end of field", and Copy / Cut when `selectedText` is non-empty | Medium. Keyfold already has the space-bar trackpad, so this is incremental. | `adjustTextPosition(byCharacterOffset:)` with offsets computed from `documentContextBefore/AfterInput` word boundaries. Copy: `UIPasteboard` write. Cut: copy, then `deleteBackward` (deletes the selection [Test per host]). | Jumps: no. Copy / Cut: **yes** | S (0.5 d) | ~0 | None | **Impossible:** Select All and text selection ("cannot select text" [Doc]); host Undo / Redo ("no access" to the edit menu [Doc]). Use Keyfold-owned Undo (earlier doc). |
| 5 | **Credential coach chip** (section 1.7 item 2) | Medium: unlocks every password manager without switching keyboards | none (static text) | No | XS | 0 | None | The edit-menu AutoFill item was shown with a custom keyboard [Spike]. |

### 2.2 Evaluated and rejected (not padding the list)

| Idea | Verdict | Why |
|---|---|---|
| Select all / host Undo / edit-menu actions as chips | No | The keyboard has no selection API and no access to the host edit menu or `UndoManager` [Doc]. Only Cut / Copy of an existing selection works (row 4). |
| "Scan text" / camera / QR scan | No | `captureTextFromCamera` targets the host responder. The camera isn't among the Full Access capabilities (Location, Contacts, Camera Roll) [Doc]. A `DataScannerViewController` would be confined to the keyboard window even if allowed. Teach *touch and hold › AutoFill › Scan Text* instead. |
| QR / URL detection | Already covered | Clipboard links via `detectPatterns` (shipped). QR needs the camera. |
| Writing Tools hooks | No | System edit-menu feature. A keyboard can only *read* `writingToolsBehavior`. AI rewrite was declined. |
| Genmoji | No | `insertText` takes a plain `String`. No `NSAdaptiveImageGlyph` path through `UITextDocumentProxy` [Doc, header]. |
| Text Replacements | Already done | `UILexicon` is fed into predictions (`TextPredictionEngine`). |
| Date / time and contact insert via data | Covered earlier / row 2 | Date / time is in `suggestion-bar-chips.md` §2.1. |
| Share selection (share sheet) | Low value, grey review | Works [Spike], but it runs other apps' share extensions from a keyboard. 4.4.1 reviewers may read it as launching apps. |
| Insert from Files (document picker) | Low value | Works [Spike], but only text files make sense, and the user has to browse. |
| Smart replies from `UIConversationContext` | No | `nil` for a third-party keyboard [Spike]. AI was declined. |

---

## 3. Spikes still worth doing on a device

1. Tap the `UIPasteControl` in the keyboard with Full Access off and then on.
   - Does it paste?
   - Does the "Allow Paste" alert appear?
   - Does `paste(itemProviders:)` receive the text?
2. `CNContactPickerViewController` selection callback from the keyboard, plus memory delta (Instruments).
3. `.translationPresentation` hosted in the keyboard: whether it renders, `replacementAction`, and memory.
4. `.username` field swap with AutoFill Passwords on and off. Also check Safari `autocomplete="username"`.
5. *Touch and hold › AutoFill › Passwords* end to end with Keyfold up, with Apple Passwords and with 1Password / Bitwarden as provider. Does the inserted text land in the field?

---

## 4. Spike notes (throwaway, deleted)

- **Setup:**
  - A standalone host app plus a keyboard extension, compiled with `swiftc` against the iOS 27.3 simulator SDK, ad-hoc signed.
  - Run on a dedicated simulator (iPhone 17 Pro, iOS 27.3) that was deleted afterwards.
  - No Keyfold sources, DerivedData or worktree were touched, because nothing from the repo was needed.
  - The keyboard was enabled with `defaults write -g AppleKeyboards` and placed first.
  - Each test was triggered by text in the focused field (the keyboard read `AUTO:<cmd>` from `documentContextBeforeInput`).
  - Results came from os_log plus screenshots. Full Access was off throughout.
- **Results:**
  - Sheet, document picker, share sheet and contact picker all presented, confined to the keyboard window. At 560 pt keyboard height the pickers filled 402×560.
  - `ASAuthorizationController` password request: error 1004 (no application identifier).
  - `textDocumentProxy.conversationContext`: `nil` even though the host field set a `UIMessageConversationContext`.
  - `textContentType` was readable for `password`, `new-password`, `email`, `one-time-code`, `nickname` and `given-name` (all with the custom keyboard up). `username` fields always got Apple's keyboard.
  - The host's edit menu (shown via `UIMenuController.showMenu`) offered "Select · Select All · **AutoFill**" with the custom keyboard up.
  - `UIPasteControl` with a paste configuration: rendered active, `isEnabled == true`, with FA off and text on the pasteboard. Without a configuration it was greyed out.
- **Not tested** (the agent had no simulator tap access): tapping AutoFill › Passwords, tapping Paste, picking a contact.

---

## 5. Sources

- App Store Review Guidelines 4.4 / 4.4.1 (re-read 2026-11-21): https://developer.apple.com/app-store/review/guidelines/
- Custom Keyboard, App Extension Programming Guide (draws only in its primary view; can't select text; no edit-menu access; secure and phone-pad replacement; Full Access capabilities): https://developer.apple.com/library/archive/documentation/General/Conceptual/ExtensibilityPG/CustomKeyboard.html
- `UIInputViewController`: https://developer.apple.com/documentation/uikit/uiinputviewcontroller. iOS 27.3 SDK header `UIInputViewController.h` (no new API).
- `prepareInterfaceForUserChoosingTextToInsert()` (iOS 18; `ProvidesTextToInsert`): https://developer.apple.com/documentation/authenticationservices/ascredentialproviderviewcontroller/prepareinterfaceforuserchoosingtexttoinsert()
- `completeRequest(withTextToInsert:)`: https://developer.apple.com/documentation/authenticationservices/ascredentialproviderextensioncontext/completerequest(withtexttoinsert:completionhandler:)
- DTS on triggering it (touch and hold any text field › AutoFill › Passwords): https://developer.apple.com/forums/thread/762705
- Insert-text reliability reports: https://developer.apple.com/forums/thread/776124 , https://developer.apple.com/forums/thread/782865
- Proton Pass, AutoFill any field on iOS 18: https://proton.me/support/pass-autofill-fields-ios18
- Bitwarden iOS AutoFill (long-press any field): https://bitwarden.com/help/auto-fill-ios/ ; Keeper: https://docs.keeper.io/en/user-guides/autofill-setup-for-ios ; KeePassium: https://github.com/keepassium/KeePassium/wiki
- Edit menu AutoFill › Passwords / Contact / Scan Text: https://www.cultofmac.com/how-to/autofill-passwords-email-iphone , https://www.techradar.com/how-to/how-to-use-iphones-built-in-text-scanner
- `UIMenu.Identifier.autoFill` (iOS 17): iOS 27.3 SDK `UIMenu.h`
- Smart Reply / `UIConversationContext` (iOS 18.4): https://developer.apple.com/documentation/uikit/adopting-smart-reply-in-your-messaging-or-email-app , https://developer.apple.com/documentation/uikit/uiconversationcontext
- `UIPasteControl`: https://developer.apple.com/documentation/uikit/uipastecontrol
- Host bundle ID unavailable: https://developer.apple.com/forums/thread/826851
- iOS 27 keyboard platter regression (27.0 to 27.2 RC): https://developer.apple.com/forums/thread/843093
- No WWDC26 keyboard APIs: https://developer.apple.com/wwdc26/guides/ios/ , https://techcrunch.com/2026/06/08/apple-introduces-systemwide-dictation
- Gboard disappearing on login screens: https://discussions.apple.com/thread/253384672 , https://discussions.apple.com/thread/255286740
- `.translationPresentation` (iOS 17.4+): https://developer.apple.com/documentation/swiftui/view/translationpresentation(ispresented:text:attachmentanchor:arrowedge:replacementaction:)
