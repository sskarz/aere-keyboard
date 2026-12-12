# 03: Passkeys and password managers from the keyboard

Date: 2026-11-26. iOS 27.3 SDK (Xcode 27.3 beta). Builds on `docs/research/password-manager-sheet-and-chips.md` (2026-11-21) and `smart-features-and-autofill.md`. Those docs are not repeated here.

Tags:
- **[Doc]** Apple docs, SDK headers, or the App Review Guidelines.
- **[DTS]** an Apple engineer on the forums.
- **[Spike]** verified in this pass on an iOS 27.3 simulator (iPhone 17 Pro, own simulator, since deleted), with Full Access **off**.
- **[Spike-sim]** a spike result the simulator may not enforce the way a device does.
- **[Community]** vendors, users, GitHub source.
- **[Test]** plausible but unverified.

---

## 1. TL;DR

1. **The earlier conclusion ("a keyboard can't get credentials") is partly wrong.**
   - A keyboard can present `UIActivityViewController` with an `org.appextension.find-login-action` item, the 2014 1Password App Extension protocol.
   - The user picks a password manager's **Action extension**. It returns `{username, password}` to the keyboard through `completionWithItemsHandler`, and the keyboard calls `insertText`.
   - I ran the full loop end to end with Full Access off: sheet → fake vault action extension → returned dictionary → text inserted in the host field [Spike].
2. **Which managers answer that protocol today:**
   - **Bitwarden** ships it in its current Swift app (`BitwardenActionExtension`, activation rule includes `org.appextension.find-login-action`, returns `username`/`password`) [Community: source].
   - **Pass** (passforios) also ships it [Community: source].
   - **1Password 8** does not: removed in 7.8 and "not something we're looking to bring back" [Community].
   - **KeePassium**, **Proton Pass** and **Strongbox** do not (source checked). Proton's Action extension only imports CSV.
   - **Dashlane** and **Enpass** are closed source: [Test].
   - So this is a **Bitwarden-first** feature, not a universal one.
3. **Passkeys can never be completed by a third-party keyboard.**
   - The challenge comes from the host's relying party, and the assertion must go back to the host's WebAuthn/`ASAuthorizationController` call. A keyboard can only `insertText`.
   - `ASAuthorizationController` in the keyboard runs, but it is bound to the **keyboard's own** app ID. The spike returned 1004: "Application with identifier …com.cap03.host.kb is not associated with domain github.com" [Spike].
   - The closest experience is a chip that drops to Apple's keyboard. `.username` fields already get Apple's keyboard automatically [Spike, re-confirmed], so the QuickType passkey offer appears there with no action from Aere.
4. **New in iOS 27: `ASDeliveredVerificationCodesManager.oneTimeCodes(...)`** streams SMS and email codes to **enabled credential providers** [Doc: SDK].
   - From the keyboard, it failed with "Could not connect to the calling application" (code 0).
   - From the containing app, it failed with "The app is not enabled as a credential provider" (code 2) [Spike].
   - The keyboard is rejected before the provider check, so treat it as an app-only API. Needs a device spike with an enabled provider.
5. **`LAContext` works in a keyboard.** The Face ID sheet appeared over the keyboard, and a simulated match returned `ok=true` with Full Access off [Spike-sim]. A Face ID gate on keyboard-side secrets is feasible.
6. **The keyboard read a Keychain item that the app wrote to a shared access group** (`group.…`), with Full Access off [Spike-sim]. On a device, expect this to need Full Access [Test]. The simulator also let the keyboard write the pasteboard without Full Access, which devices don't allow.
7. **Expiring, local-only pasteboard items work.** `setItems(_:options: [.expirationDate, .localOnly])` was readable at 5 s and gone at 20 s, for a 15 s expiry [Spike].
   - This is the right way to hand a password to a **secure** field, which always gets Apple's keyboard.
8. **Cloud vault access** (Bitwarden/Vaultwarden client API, 1Password Connect or service accounts, the Proton Pass and Dashlane CLIs) is **not recommended**.
   - It would put a master password or vault token plus a decrypted vault inside a keyboard extension.
   - 1Password service accounts can't reach Personal or Private vaults.
   - The rest are desktop or business tools. App Review risk is high under 4.4.1 and 5.1.1 (section 2.8).
9. **Recommended design: a "Keys" chip with three lanes.**
   - (a) **Fill from your manager** through the Action-extension bridge (Bitwarden today).
   - (b) **Use iOS AutoFill**: switch to Apple's keyboard, plus a coach line for *touch and hold › AutoFill › Passwords*. The spike shows that submenu, with Contact, Passwords, Credit Card and Scan Text, while a custom keyboard is up.
   - (c) **Codes**: the existing Paste-code chip, plus an optional **Aere Authenticator** (TOTP from imported `otpauth` secrets, Face ID gated). Ship (c) with an Aere credential-provider extension, so the same codes also work on Apple's keyboard.
10. **App Review:**
    - The bridge uses only public API and doesn't leave the keyboard (no app launch). I rate it **Low–Med** under 4.4.1. It hasn't been tried in review, so note it in the review notes.
    - An Aere vault for passwords stays **Don't build**.
    - A TOTP-only authenticator is **Med**.

---

## 2. Findings in depth

### 2.1 The target: how Android does it

- **Autofill inline suggestions (Android 11, API 30):**
  - The IME implements `InputMethodService.onCreateInlineSuggestionsRequest(Bundle)`, which returns an `InlineSuggestionsRequest` with its slot count and styles.
  - It also implements `onInlineSuggestionsResponse(InlineSuggestionsResponse)`.
  - The framework asks **every enabled autofill service** (Google, 1Password, Bitwarden …) and hands the IME `InlineSuggestion` views. The IME inflates them into its strip.
  - The IME never sees the secret: the service fills the field directly [Doc: https://developer.android.com/reference/android/inputmethodservice/InputMethodService].
- **Credential Manager (Android 14+), autofill integration from Android 15:**
  - Apps attach a `GetCredentialRequest` to a username or password view with `setPendingGetCredentialRequest`.
  - Passkeys, passwords and Sign in with Google from **all** providers are merged and shown "in autofill UIs such as keyboard inline suggestions" [Doc: https://developer.android.com/identity/autofill/credential-manager-autofill].
- **The UX the owner wants:** focus a login field, and the keyboard strip shows "sam@… (Bitwarden)" and "Passkey for github.com". One tap fills it, with a biometric prompt from the provider.
- **iOS equivalent:** only Apple's keyboard. Its QuickType bar is fed by the same kind of provider set (`ASCredentialIdentityStore`). `UIInputViewController` has no counterpart to `onCreateInlineSuggestionsRequest` in the iOS 27.3 headers [Doc: header diff in the earlier doc, re-checked].

### 2.2 iOS mechanics, API by API

| API | Can the keyboard use it to fill a host field? | Evidence |
|---|---|---|
| `ASCredentialProviderViewController` (be a provider) | Only as a *provider*: the system calls it from its own AutoFill UI (QuickType on Apple's keyboard, edit menu › AutoFill). Aere can **be** one (section 3, C7), but it can't **call** other providers. | [Doc] |
| `ProvidesTextToInsert` / `prepareInterfaceForUserChoosingTextToInsert()` (iOS 18) | Provider side only. The user reaches it through *touch and hold › AutoFill › Passwords*. The spike shows that submenu (Contact, Passwords, Credit Card, Scan Text) **with a custom keyboard up**. The keyboard can't open the edit menu. | [Spike] screenshot; [Doc] |
| iOS 26.2 provider additions: `performWithoutUserInteraction(savePasswordRequest:)`, generate-password requests, `ASCredentialDataManager.save(password:for:title:anchor:)`, `ASCredentialServiceIdentifierTypeApp` | Saving and generating for providers and apps. Nothing that lets a non-provider *read* credentials. | [Doc: iOS 27.3 SDK headers] |
| Credential Exchange (`ASCredentialImportManager.importCredentials(token:)`, `ASCredentialExportManager`, iOS 26) | Manager-to-manager transfer that the **user starts in the exporting app**. The importer receives a full `ASExportedCredentialData`, including `.totp`. This turns Aere into a password manager, so not wanted for passwords. Possibly useful to import **TOTP only** into Aere Authenticator: the importer must be a credential provider [Test]. | [Doc: SDK] |
| **`ASDeliveredVerificationCodesManager` (iOS 27, new)** | `oneTimeCodes(preferredDuration:anchor:)` streams `ASVerificationCode {code, timestamp, domain, embeddedDomains}`. The doc comment says: "Only enabled credential providers may call this method", and the user decides. **Keyboard:** error code 0, "Could not connect to the calling application." **App (provider not enabled):** code 2, `appIsNotEnabledCredentialProvider`. The 27.3 add-on `presentAccountsToSetUp(_:reason:anchor:)` suggests Mail setup. | [Spike], [Doc: swiftdoc] |
| `ASAuthorizationController` (password + passkey requests) | It runs in the keyboard, but it is scoped to the keyboard's own app ID and associated domains. With proper simulator signing the earlier "no application identifier" error became "…`com.cap03.host.kb` is not associated with domain github.com" (1004). A device-signed Aere could at most get credentials for **aere.sanskar.dev**. | [Spike] |
| Browser passkey API (`ASAuthorizationWebBrowserPublicKeyCredentialManager`, `ASAuthorizationWebBrowserPlatformPublicKeyCredentialProvider`) | Needs the `com.apple.developer.web-browser` / public-key-credential entitlement, which Apple grants only to apps eligible to be the default browser. A keyboard extension isn't a browser. Even then, the assertion would be for a page *Aere* loaded, not the host's. | [Doc] |
| WebAuthn in the keyboard's hidden `WKWebView` | `navigator.credentials.get` in a non-browser `WKWebView` is limited to the app's own associated domains. The page is Aere's (`keyboard-dictation.example`), not the host's, and the RP's challenge lives in the host. Dead end. | [Doc] |
| `LAContext` | Works. `canEvaluatePolicy` was true (biometryType 2 = Face ID), the system Face ID sheet appeared over the keyboard, and the match returned `ok=true`, with Full Access off. On a device, check that the prompt isn't refused as "not interactive", as reported in some other extension types. | [Spike-sim]; forum 129480 |
| Shared Keychain (`kSecAttrAccessGroup` = App Group ID) | The keyboard read an item the app wrote, with Full Access off. On a device, the Keychain may need Full Access; the archived guide ties shared-container access to open access. | [Spike-sim], [Test] |
| `UIPasteboard.setItems(_:options:[.expirationDate, .localOnly])` | Works. The item expired between 5 s and 20 s for a 15 s expiry. The keyboard needs Full Access to write on a device; the simulator allowed it without. | [Spike], [Spike-sim] |

### 2.3 The Action-extension bridge (the main new finding)

**Protocol**: 1Password App Extension, 2014, open spec (`onepassword-app-extension`).
1. The caller builds `NSItemProvider(item: ["version_number": 184, "url_string": "https://site"], typeIdentifier: "org.appextension.find-login-action")`.
2. It presents `UIActivityViewController(activityItems: [provider])`.
3. The manager's Action extension (`NSExtensionPointIdentifier = com.apple.ui-services`) matches through its `NSExtensionActivationRule`.
4. It shows its own UI: unlock with Face ID, then a list filtered by `url_string`.
5. It calls `extensionContext.completeRequest(returningItems: [item])`, where the item is a `com.apple.property-list` dictionary with `username` and `password`.
6. The caller's `completionWithItemsHandler(activityType, completed, returnedItems, error)` receives it.

**Spike** (Full Access off, throwaway host + keyboard + a fake vault Action extension, driven by XCUITest):
- The keyboard raised its height to 560 pt and presented the share sheet, at 384×364 pt.
- The sheet listed **only Copy, More and "FakeVault Fill"**. The activation rule filters out everything that doesn't speak the protocol.
- Tapping FakeVault opened its UI **inside the keyboard's window**, full keyboard height.
- The vault received `url_string = https://github.com`.
- Its Fill button completed the request.
- The keyboard logged `type=com.cap03.host.vault completed=true`, with returned attachment `com.apple.property-list` = `{username = demo@example.com; password = hunter2}`.
- `insertText` put it into the host field.

**Bitwarden ships the receiving side today** [Community: github.com/bitwarden/ios]:
- `BitwardenActionExtension/Application/Support/Info.plist`:
  - display name "Autofill with Bitwarden";
  - `com.apple.ui-services`;
  - the activation rule accepts `public.url`, `public.plain-text`, `org.appextension.find-login-action`, `save-login-action`, `change-password-action`, `fill-webview-action`, `fill-browser-action`.
- `BitwardenShared/Core/Autofill/Utilities/ActionExtensionHelper.swift`:
  - `processFindLoginProvider` reads `url_string`;
  - `itemDataToCompleteRequest` returns `username`/`password` for `find-login-action`;
  - `ActionViewController.completeRequest(returningItems:)`.
- The autofill list has a search field (`VaultAutofillListProcessor`), so an empty or rough URL still lets the user search.

**Constraints and how to design around them:**
- **Aere can't know the host's domain or app.** The host bundle ID has been nil since iOS 26.4 [DTS 826851]. Options:
  - let the user type a site hint into an **Aere-internal** mini field (typed on Aere's own keys, not into the host) and send `https://<hint>`;
  - or send an empty URL and let the manager's search do the work [Test: Bitwarden behaviour with empty `url_string`].
- **Search fields inside the manager's sheet:** the extension is hosted in Aere's keyboard window. Which keyboard types into *its* search field is unknown [Test, device]; it may be Apple's, or none. The site hint above avoids the problem.
- **The password usually can't be typed by Aere.** Secure fields always swap to Apple's keyboard [Doc]. The flow is:
  - insert the **username** when the field is Aere's (email or un-annotated fields);
  - put the **password on the pasteboard with `localOnly` and a 60 s expiry** (needs Full Access), then show "Password copied · expires in 60 s";
  - or insert directly when the field is a non-secure password field ("show password", in-app web fields, terminals and SSH apps, notes).
- **The managers also return to plain text and URL shares.** Bitwarden's rule matches `public.url`, so it would also appear in an Aere "share" sheet. Keep the bridge's item set to the single find-login provider.
- **`activityType` in the completion is the extension's bundle ID**, which tells Aere which manager the user picked. Remember it to label the chip "Bitwarden" next time.
- **What's left out:**
  - 1Password 8 users get nothing from the bridge; they use lane (b).
  - TOTP isn't in the returned dictionary. Bitwarden can copy TOTP to the clipboard after autofill if the user enabled it [Test for the action extension].

**App Review:**
- 4.4.1 says keyboards must "not launch other apps besides Settings". This doesn't launch an app: a system sheet runs an extension in place.
- 2.5.1 is met: public API only.
- 5.1.1: Aere receives a secret it must not log, learn or persist. Privacy mode already does this for `.password` roles; apply it to this path too.
- Risk **Low–Med**, unprecedented for keyboards. Say in the review notes: "the user can fill from their password manager's share extension; Aere never stores credentials."

### 2.4 Password managers' own surfaces

| Manager | AutoFill provider | Action ext (`find-login-action`) | URL scheme / other | Own keyboard? |
|---|---|---|---|---|
| Bitwarden | Yes (`BitwardenAutoFillExtension`) | **Yes** | `bitwarden://` (opening it from a keyboard breaks 4.4.1). Bitwarden Authenticator is a separate TOTP app that syncs with the password manager (`AuthenticatorBridgeKit`). | No |
| 1Password 8 | Yes (passwords, passkeys, OTP) | **No** (removed in 7.8) | — | No (iOS 8-era discussion: "would not be allowed in password fields") |
| Apple Passwords | System | No | `otpauth`, `apple-otpauth` only; no open scheme | — |
| Proton Pass | Yes (incl. text to insert) | No (its Action extension is CSV import) | — | No |
| KeePassium | Yes: `ProvidesPasswords`, `ProvidesOneTimeCodes`, `ProvidesTextToInsert`, `ProvidesPasskeys` | No | Registers `otpauth` | No |
| Strongbox | Yes | Not found in source | — | No |
| Pass (passforios) | Yes | **Yes** (`passExtension`) | — | No |
| Dashlane, Enpass, Keeper | Yes | [Test] (closed source) | — | No |

- **Keyboard-based password managers do exist on the App Store**, which shows Apple accepts keyboards that type stored credentials:
  - Passboard;
  - My Passwords Keyboard;
  - PassKeyboard (Face ID);
  - Passwordable (generator).

  All note that secure fields fall back to the system keyboard [Community: App Store listings]. None of the big managers do this.

### 2.5 Passkeys specifically

Why a keyboard can't do a passkey sign-in, exactly:
1. **The ceremony belongs to the host.**
   - A website's JS calls `navigator.credentials.get({publicKey: {challenge, rpId}})`, or an app calls `ASAuthorizationController`. The server's random challenge is in *that* call.
   - The keyboard can't read it: the proxy exposes only text around the cursor.
2. **The result must return into that call**, as a signed assertion bound to the origin (`clientDataJSON.origin`). A keyboard's only output is `insertText` of a `String`. There is no text form of an assertion that the host accepts.
3. **Aere's own `ASAuthorizationController` is bound to Aere's app ID and associated domains** [Spike: 1004 "not associated with domain github.com"]. The browser entitlement that lifts the domain check is for default-browser apps only [Doc], and it still gives Aere's own page an assertion, not the host's.
4. **Passkey providers (`ProvidesPasskeys`) are only invoked by the system** [Doc].

Closest experiences:
- **Automatic:** fields marked `.username` already swap to Apple's keyboard [Spike, two passes]. Apps and sites that use conditional mediation (`performAutoFillAssistedRequests` / `mediation: "conditional"`) show "Passkey for site" in QuickType there. Aere needs to do nothing.
- **The "Sign in with passkey" chip** (email or un-annotated login fields): `advanceToNextInputMode()`. This is the existing 🔑 chip, re-labelled "Passkey / Passwords".
- **Coach:** "Touch and hold the field › AutoFill › Passwords" also lists passkeys from Apple Passwords and from providers that support text insertion [Doc]. The spike shows the submenu with Aere up.

### 2.6 OTP and 2FA

- **Already shipped:** a Paste-code chip from the clipboard (`SmartChips.pasteChip`, `.oneTimeCode` role).
- **Codes from Messages or Mail:** Apple keyboard only [Doc]. The iOS 27 stream API didn't connect from the keyboard [Spike].
  - Possible device-only path to test: Aere's containing app as an enabled provider streams codes while in the foreground. Useless for the keyboard, because the app isn't running.
- **Aere Authenticator (TOTP):**
  - **Import:**
    - In the app: scan a QR or paste an `otpauth://totp/...` URI. Register the `otpauth` scheme, as KeePassium does.
    - Since iOS 18 the user can pick the app that receives codes; this needs the provider with `ProvidesOneTimeCodes` [Doc].
    - Credential Exchange import of `.totp` [Test].
  - **Storage:** secret in the Keychain, access group shared with the keyboard, `kSecAttrAccessibleWhenUnlockedThisDeviceOnly`. Full Access is likely required on a device [Test].
  - **Keyboard:**
    - in a `.oneTimeCode` field, or after the user types a matching site hint, show a chip "123 456 · GitHub · 18 s";
    - Face ID gate through `LAContext` [Spike-sim], at most once per 5 min;
    - `insertText` the code.
  - **TOTP code:** HMAC-SHA1/256/512 with CryptoKit, about 30 lines. No network.
  - **Same codes on Apple's keyboard:** ship an Aere credential-provider extension with `ProvidesOneTimeCodes`, publishing `ASOneTimeCodeCredentialIdentity`.
- **Risk:**
  - **Security:** TOTP secrets are a second factor, not a password. Leaking them to a process that also handles keystrokes is a real but bounded risk.
  - **App Review:** an authenticator is a normal app category. Inside a keyboard, 4.4.1's "collect user activity only to enhance the keyboard" is satisfied because nothing leaves the device. **Med**, because it is unusual.

### 2.7 Workaround patterns, ranked by App Store risk

| # | Pattern | Verdict | Risk |
|---|---|---|---|
| a | Switch to the system keyboard (🔑 chip) | Ship (shipped). Relabel for passkeys. | **Low**: `advanceToNextInputMode` is the documented API |
| b | Teach *touch and hold › AutoFill › Passwords / Contact / Scan Text* | Ship (XS). Verified that the menu shows with a custom keyboard. | **Low** |
| c | Share sheet → manager Action extension (`find-login-action`) | **Build (new)**. Works end to end [Spike]; Bitwarden supports it. | **Low–Med** (4.4.1 wording is about launching apps; this launches none) |
| d1 | Aere container app as a credential provider (codes and snippets via `ProvidesOneTimeCodes` / `ProvidesTextToInsert`) | Build with C6/C7 | **Med**: 4.2 / 2.3.1, the provider must do something real (TOTP, snippets / My Info text insertion) |
| d2 | Aere vault for passwords in the shared Keychain behind Face ID | **Don't** | **High**: 5.1.1, 4.4.1, trust, phishing (no domain binding) |
| e | Expiring local-only pasteboard for the password after a bridge fill | Build with (c) | **Low** (needs Full Access to write) |
| f | TOTP generator in the keyboard; copied-code detection | Build TOTP (opt-in); copied-code already shipped | **Med** / **Low** |
| g | iOS 27 delivered codes | Not from the keyboard [Spike]. Device spike only. | n/a |

### 2.8 Network and cloud vault access (owner's scope update)

| Route | What it is | Reaches personal vaults? | Security inside a keyboard | App Review | Verdict |
|---|---|---|---|---|---|
| Bitwarden / Vaultwarden client API (prelogin → KDF → `/identity/connect/token` → `/api/sync`, decrypt locally) | The protocol every Bitwarden client uses; Vaultwarden is compatible | Yes | **Bad**: the master password or derived key, plus the whole decrypted vault, would sit in a keyboard process that handles every keystroke. You'd also have to handle 2FA and new-device email verification, and keep a 60–70 MB jetsam budget while decrypting. | **High**: 4.4.1 (keyboards may collect data only to enhance the keyboard), 5.1.1 (third-party credentials), likely Bitwarden ToS/SDK licence questions | Don't |
| Bitwarden `bw serve` (Vault Management API) | Local REST server from the desktop CLI | Desktop only | n/a | n/a | Dead end on iOS |
| Bitwarden Secrets Manager SDK and access tokens | Machine secrets for organisations | No (separate product) | Token scoped to projects | Med | Niche (developers' API keys) |
| 1Password Connect server / service accounts / SDKs | Self-hosted Connect or a service-account token | **No**: service accounts can't access Personal, Private or Employee vaults [Doc: 1password.dev] | Token gives the scoped vault to whoever holds it | **Med–High** | Only for business shared vaults; skip |
| 1Password CLI | Desktop; can use the desktop app's sign-in | Desktop only | n/a | n/a | Dead end |
| Proton Pass CLI (GA Dec 2025), Dashlane CLI | Terminal and CI tools, paid plans | Desktop only | n/a | n/a | Dead end on iOS |
| Aere-run sync server for secrets | Aere becomes a cloud password manager | — | Aere becomes a breach target | High | Don't |

All network routes also need Full Access (network) and a 5.1.2 disclosure. The on-device bridge (c) gives most of the value with none of this.

---

## 3. Candidate list

| # | Idea | How it works (API / trick) | Full Access? | App Review risk | Device-only? | Effort | User value (1–5) | Evidence | Spike needed? |
|---|---|---|---|---|---|---|---|---|---|
| C1 | **"Fill from password manager" (Action-extension bridge)** | Raise the keyboard to about 560 pt. Present `UIActivityViewController([NSItemProvider(["version_number":184,"url_string":hint], "org.appextension.find-login-action")])` and exclude the built-in activities. On completion, read the `com.apple.property-list` dict (`username`, `password`) and `insertText`. Remember `activityType` for the chip label. | No for username insert. Yes for the password-to-clipboard step. | **Low–Med** (4.4.1: no app launch; 2.5.1 public API) | Bitwarden check on a device | M (2–3 d) | 4 (Bitwarden users), 1 (1Password users) | [Spike] loop; [Community] Bitwarden source | **Yes**: real Bitwarden on a device (empty or hint URL, search-field keyboard, Face ID unlock inside the sheet, memory) |
| C2 | Site hint before C1 | Aere-internal one-line field ("Which site?") typed on Aere's keys, with domain completion from the user's history. Sent as `url_string`. | No | Low | No | S | 3 | [Test] | With C1 |
| C3 | Password handoff to a secure field | After C1, `UIPasteboard.general.setItems([[UTType.utf8PlainText.identifier: pw]], options: [.localOnly: true, .expirationDate: +60 s])`. Chip "Password copied · 60 s", then `advanceToNextInputMode()` if the next field is secure. | **Yes** | Low | Pasteboard rules | S | 3 | [Spike] expiry | Device check of Full Access |
| C4 | Passkey / Passwords chip relabel | The existing `.switchKeyboard` chip: "Passkey / Passwords" in email or login-like fields. `.username` already swaps to Apple's keyboard. | No | Low | No | XS | 3 | [Spike] `.username` → Apple's keyboard | No |
| C5 | Coach line: *touch and hold › AutoFill › Passwords* | Static bar text, 3 times max, counted in `AppGroupConfig`. Also teaches Contact and Scan Text. | No | None | No | XS | 3 | [Spike] submenu shown with custom keyboard | No |
| C6 | **Aere Authenticator** (TOTP chip) | App: import `otpauth://` (QR, paste, URL scheme). Keychain shared access group, `WhenUnlockedThisDeviceOnly`. Keyboard: CryptoKit HMAC TOTP, `LAContext` gate, chip in `.oneTimeCode` fields or on a site hint. | **Yes** on a device (Keychain sharing) [Test] | **Med** (unusual for a keyboard; secrets) | Face ID and Keychain need a device | M–L (4–6 d) | 4 | [Spike-sim] Face ID and Keychain | **Yes**: device Face ID prompt from the keyboard; Keychain with and without Full Access |
| C7 | Aere credential-provider extension | `com.apple.authentication-services-credential-provider-ui` with `ProvidesOneTimeCodes` (C6 codes in Apple's QuickType) and `ProvidesTextToInsert` (snippets / My Info in *AutoFill › Passwords*). Enable with `ASSettingsHelper.requestToTurnOnCredentialProviderExtension`. | n/a (separate extension) | Med (4.2 minimum functionality; must be real) | Yes | M | 3 | [Doc]; [Spike] enable call returned false on the ad-hoc simulator build | Yes, on a signed build |
| C8 | Register as the `otpauth` handler ("Set up codes in Aere") | `CFBundleURLSchemes: otpauth`, plus C7 with `ProvidesOneTimeCodes` so iOS lists Aere | No | Low | Yes | S | 2 | [Community] KeePassium does it | No |
| C9 | Import TOTP through Credential Exchange | `ASCredentialImportManager.importCredentials(token:)` when the user exports from Apple Passwords, Bitwarden …; keep only `.totp` | n/a | Med | Yes | M | 2 | [Doc: SDK] | Yes: does the importer have to be a provider? |
| C10 | Delivered SMS/email codes | `ASDeliveredVerificationCodesManager.oneTimeCodes` | n/a | Low | Yes | S | 1 (not from the keyboard) | [Spike] keyboard error 0, app error 2 | Device, with C7 enabled, called from the keyboard: expect the same failure |
| C11 | Privacy mode on the bridge path | Treat inserted bridge text as `isSensitive`: no learning, no logging, no undo history with the secret | No | Lowers risk | No | XS | — | — | No |

---

## 4. Dead ends (don't retry)

- **Completing a passkey from a keyboard.** The host owns the challenge and receives the assertion, and the keyboard only has `insertText`. `ASAuthorizationController` is bound to Aere's own domains [Spike 1004]. The browser entitlement is for default browsers only.
- **`ASAuthorizationPasswordProvider` for the host's site.** Returns only credentials for the keyboard's associated domains [Spike].
- **WebAuthn in the keyboard's `WKWebView`.** Wrong origin, no challenge, no way back.
- **Calling another provider's `ASCredentialProviderViewController`.** Only the system invokes it.
- **`ASDeliveredVerificationCodesManager` from the keyboard.** "Could not connect to the calling application" [Spike].
- **Opening a manager app** (`bitwarden://`, `onepassword://`). Breaks 4.4.1, and Passwords has no open scheme.
- **1Password through the Action extension.** Removed in 1Password 7.8; never in 8.
- **Proton Pass, KeePassium and Strongbox through the Action extension.** Not implemented (source checked). Proton's Action extension only imports CSV.
- **Cloud vault APIs from the keyboard** (section 2.8). Unsafe and high review risk; 1Password service accounts can't see personal vaults; the CLIs are desktop-only.
- **An Aere password vault.** Same reasons as the earlier doc §1.6, plus no domain binding means no phishing protection.
- **Typing into secure fields.** iOS always swaps in Apple's keyboard [Doc].
- **Trusting simulator results for pasteboard writes or the Keychain without Full Access.** The simulator allowed both; devices enforce Full Access.

---

## 5. Open questions for the owner

1. **Which manager do you use daily?** If it's Bitwarden, C1 is worth building now. If it's 1Password or Apple Passwords, C1 does nothing for you and C4/C5 are the whole story.
2. **Is a 560 pt keyboard acceptable while the manager's sheet is up?** The host stays visible above it.
3. **TOTP in Aere (C6–C8)?** It makes Aere an authenticator app too: a Face ID gate, secrets on the device, and a likely Full Access requirement. Yes or no?
4. **For C1's password step,** is "copy for 60 s, then switch to Apple's keyboard for the password field" acceptable? Aere can't type into secure fields.
5. **May I do a device spike (about 1 h)** with Bitwarden installed? It would check C1 (unlock, search-field keyboard, memory) and C6's Face ID and Keychain behaviour with Full Access on and off.

---

## 6. Spike notes

- **Setup:**
  - XcodeGen project under `/tmp/aere-capabilities/03-passkeys-and-password-managers/spike`.
  - Targets: host app, keyboard (`RequestsOpenAccess` true, but Full Access never granted), fake vault Action extension (`com.apple.ui-services`, find-login activation rule), credential-provider extension (`ProvidesTextToInsert`, `ProvidesOneTimeCodes`), and an XCUITest driver.
  - Signed with the simulator's local identity; app ID prefix `UK7W47N4TX`.
  - Own simulator `aere-cap03-spike` (iOS 27.3), deleted afterwards. No Aere sources were touched.
- **Results** (keyboard logs, `NSLog "CAP03"`):
  - Share sheet: listed Copy, More, FakeVault Fill. Vault got `url_string`. Keyboard got `{username, password}` and inserted "USER=demo@example.com PASS=hunter2".
  - `LAContext`: `canEvaluate=true type=2`; the Face ID sheet was shown over the keyboard; a simulated match returned `evaluate ok=true`.
  - `ASAuthorizationController` (password + passkey for github.com): 1004 "not associated with domain github.com".
  - Keychain: the app wrote to `group.cap03.spike` and the keyboard read it (status 0), with Full Access off (simulator).
  - `oneTimeCodes`: keyboard code 0 "Could not connect to the calling application"; app code 2 "not enabled as a credential provider". `requestToTurnOnCredentialProviderExtension` returned false with no prompt (ad-hoc provider), so the "enabled" case is untested.
  - Pasteboard expiry: present at 5 s, gone at 20 s (15 s expiry). The keyboard wrote the pasteboard with Full Access off (simulator only).
  - `.username` field: Apple's keyboard. Edit menu: AutoFill › Contact / Passwords / Credit Card / Scan Text with the custom keyboard up.

## 7. Sources

- iOS 27.3 SDK: `AuthenticationServices.framework` headers and `arm64e-apple-ios.swiftinterface` / `.swiftdoc`:
  - `ASDeliveredVerificationCodesManager` and `ASVerificationCode` (iOS 27, 27.3);
  - `ASCredentialImportManager` / `ASCredentialExportManager` (iOS 26);
  - `ASCredentialDataManager` (26.2);
  - provider save and generate (26.2).
- `ASDeliveredVerificationCodesManager` overview: https://developer.apple.com/documentation/authenticationservices/asdeliveredverificationcodesmanager
- iOS 27 domain-bound SMS code regression (context for code APIs): https://developer.apple.com/forums/thread/852595
- Bitwarden iOS source: https://github.com/bitwarden/ios (`BitwardenActionExtension/Application/Support/Info.plist`, `BitwardenShared/Core/Autofill/Utilities/ActionExtensionHelper.swift`, `BitwardenActionExtension/ActionViewController.swift`, `BitwardenShared/Core/Platform/Utilities/Constants.swift`)
- KeePassium AutoFill Info.plist: https://github.com/keepassium/KeePassium
- Proton Pass iOS (`Action/Info.plist`, CSV only): https://github.com/protonpass/ios-pass
- passforios `passExtension`: https://github.com/mssun/passforios
- ownCloud's `PasswordManagerAccess.swift` (a current host using the protocol): https://github.com/owncloud/ios-app
- 1Password share-sheet extension retired (7.8, not in 8): https://www.1password.community/discussions/1password/share-sheet-extension/151911 , https://1password.community/discussion/comment/615883
- 1Password service accounts can't access Personal/Private vaults: https://www.1password.dev/service-accounts/get-started.md
- Proton Pass CLI: https://proton.me/blog/proton-pass-cli , https://www.privacyguides.org/news/2025/11/25/proton-launches-beta-access-for-proton-pass-cli/
- Android IME inline suggestions: https://developer.android.com/reference/android/inputmethodservice/InputMethodService ; Credential Manager + autofill: https://developer.android.com/identity/autofill/credential-manager-autofill
- Keyboard password managers on the App Store: https://apps.apple.com/app/id1017164646 (Passboard), https://apps.apple.com/us/app/id948274560 (My Passwords Keyboard), https://apps.apple.com/lc/app/passwordable/id1560259595
- LAContext in other extensions (not-interactive reports): https://developer.apple.com/forums/thread/129480
- ASAuthorization 1004 = associated-domain mismatch: https://developer.apple.com/forums/thread/769692 , https://developer.apple.com/forums/thread/787629
- App Review Guidelines 4.4.1, 5.1.1, 2.5.1, 4.2: https://developer.apple.com/app-store/review/guidelines/
