# 07: App Store policy and risk for an ambitious keyboard (2026-11-26)

Scope: which rules in the current App Review Guidelines, the Developer Program License Agreement (DPLA) and Apple's keyboard documentation apply to Aere. It also covers what shipping keyboards show is accepted in practice, and a rubric for rating the other six reports' ideas. By the owner's update, cloud features (third-party LLM and ASR providers, Apple Private Cloud Compute, servers Aere runs itself) are covered in full in §2.6.

Tags: **[Doc]** Apple guidelines, DPLA, docs or SDK headers, re-read today. **[DTS]** an Apple engineer on the Developer Forums. **[Community]** vendors, press, blogs, GitHub. **[Spike]** checked this pass (here: a grep or read of the Aere repo or the Hex repo; no simulator was needed). **[Test]** my interpretation, plausible but not verified with App Review.

Quoting: the guideline and DPLA quotes below are short operative phrases. The full text is at the linked URLs, and section numbers are given so anyone can check them.

---

## 1. TL;DR

1. **The guidelines were last updated on October 16, 2026** [Doc]. That update added **2.5.19**: no hidden, dormant or undocumented features, and obfuscating them is "grounds for... termination of your developer account". It also widened 1.2 (UGC, including "AI content creation apps"). **Aere's Release build has a hidden Developer menu** (long-press Version in About) holding a keystroke "touch trace" [Spike]. Compile it out of Release or make it a visible, documented Diagnostics page **before App Store submission**. This is the most concrete policy defect in the repo today.
2. **4.4.1's text has not changed** [Doc]. A keyboard must type, must have a next-keyboard key, and must work "without full network access and without requiring full access". It must not "launch other apps besides Settings" or repurpose keys (the example given is holding return to open the camera). **DPLA 3.3.7(E)** adds two things: a keyboard must work with no network at all, and any keystroke logging must be disclosed **before** data leaves the device and used only for keyboard functionality [Doc].
3. **Correction to the brief: Hex is not on the App Store.** Its own README says "Internal TestFlight app", and its ROADMAP says "Hex Mobile is in TestFlight" [Spike, repo at bfa2520]. **The real App Store precedents are a week old.** Raycast for iOS 1.5.5 (App Store, Nov 19, 2026) moved dictation "right inside the keyboard". Wispr Flow's docs (updated this week) say its keyboard "records in place". Cult of Mac reports that Function, Aqua Voice, Superwhisper and Granola followed within hours [Community]. Raycast hasn't said how it does it, but Daniel Saidi (KeyboardKit) reports that Raycast's engineer described the same embedded-web-view mic [Community].
4. **WKWebView mic rating: Medium, not Low.** It uses only public APIs, has shipped App Store precedents and passed Aere's own Beta App Review. But 4.4 requires compliance with the App Extension Programming Guide, which still says keyboards "have no access to the device microphone" [Doc]. The precedent is under a week old. Apple has auto-rejected keyboard workarounds before (`LSApplicationWorkspace`), and it can patch the trick in an iOS release [Community]. The platform risk (Apple breaks it) is bigger than the review risk.
5. **Opening Aere's own app from the keyboard is allowed.** DTS asked App Review, which confirmed that launching the containing app is allowed. Since iOS 26 it needs Full Access, and DTS calls that intentional [DTS 812091]. **Opening any other app (password managers, Passwords, `prefs:`) is High risk** (4.4.1, 2.5.1). There is no public API to learn the host app or return to it [DTS 826851].
6. **No purchase UI in the keyboard.** 4.4 says extensions "may not include marketing, advertising, or in-app purchases". The DPLA IAP attachment, §1.3, forbids the IAP API inside a keyboard extension. 2.5.18 bans ads in keyboards [Doc]. Sell cloud usage as an auto-renewable subscription or credits **in the containing app** (3.1.1, 3.1.2(a) names SaaS and cloud support). The keyboard may say "needs Aere Pro" and open the app.
7. **Cloud LLM/ASR is acceptable with consent and disclosure.** In Nov 2025, 5.1.2(i) gained the rule that you must disclose where data goes "including with third-party AI" and obtain explicit permission first [Doc]. Grammarly, SwiftKey (Bing/Copilot) and Raycast all ship keyboards that send typed text to servers [Community]. You need: per-provider opt-in, an offline path that still works, a privacy policy naming the providers, honest nutrition labels, no training on user text, and keystroke-disclosure copy shown before the first send.
8. **Apple Private Cloud Compute is now open to third parties on iOS 27.** `PrivateCloudComputeLanguageModel` in the Foundation Models framework needs a **managed entitlement**, apps under 2M downloads are eligible, there are no API keys, and the user's iCloud account carries the quota [Doc]. The header has no extension-unavailable marker [Spike]. Whether it works from a keyboard is unverified, and it needs Full Access for the network [Test]. The PCC quota's iCloud+ upsell must not appear inside the keyboard (4.4) [Test].
9. **Privacy manifests:** both targets have one and the main reasons are declared [Spike]. Apple requires a manifest in each bundle whose executable uses a required-reason API [Doc], and the keyboard's is in place. Add `NSPrivacyAccessedAPICategoryFileTimestamp` / `C617.1` to both, because Aere and the statically linked FluidAudio 0.15.5 call `attributesOfItem` for file sizes, and FluidAudio has no manifest of its own [Spike, Test]. Never declare `3EC4.1` (active keyboards) unless you actually call `activeInputModes`.
10. **Also fix:** the app has no link to a privacy-policy URL (5.1.1(i)). `website/privacy.html` exists, but the in-app Privacy page links nowhere [Spike]. The in-app copy "The keyboard has no network code" will become false the day cloud features ship, so it and the nutrition labels must change together (2.3, 5.1.1).

---

## 2. Findings

### 2.1 The current rules, read for a keyboard
Source: https://developer.apple.com/app-store/review/guidelines/ ("Last Updated: October 16, 2026", fetched 2026-11-26) [Doc]. Change log: https://developer.apple.com/news?id=92th7e5i (Oct 16, 2026) [Doc].

| Rule | What it says (short quote or paraphrase) | What it means for Aere |
|---|---|---|
| **4.4** Extensions | Must comply with the App Extension Programming Guide. Disclose the extensions in marketing text. Extensions "may not include marketing, advertising, or in-app purchases." | No paywall, upsell banner or "Buy" button in the keyboard. A neutral lock ("Needs Aere Pro · Open Aere") is the most that's safe [Test]. Since the guide is incorporated, its statements matter in review (see the mic, §2.3). |
| **4.4.1** Keyboards (must) | Provide typed input. Follow the Sticker guidelines for images and emoji. Have a next-keyboard method. "Remain functional without full network access and without requiring full access". Collect user activity "only to enhance the functionality" of the keyboard. | Typing, autocorrect, prediction and emoji must work with Full Access off and in airplane mode. Every cloud or Full Access feature is additive. Analytics on typing must serve the keyboard itself and nothing else. |
| **4.4.1** Keyboards (must not) | "Launch other apps besides Settings". Repurpose keys, e.g. holding return "to launch the camera". | The containing app counts as allowed [DTS 812091]. Third-party apps don't. Long-press gestures that stay inside the keyboard's own UI (trackpad, accents, the dictation menu) are fine. A key that opens something outside the keyboard is the pattern Apple names. |
| **DPLA 3.3.7(E)** Extensions [Doc] | Keyboards "must be capable of operating independent of any network access". Keystroke logging must be "clearly disclosed to the end user prior to any such data being sent". Its use is limited to keyboard functionality ("not for serving advertising"). Extensions may not interfere "in an undisclosed or unexpected way" with other apps. No IAP offers "in their extension view". | This is the legal backstop for 4.4.1. **Disclosure before the first send** is a hard requirement for any cloud text feature. |
| **DPLA IAP attachment §1.3** [Doc] | Keyboard extensions "may not use the In-App Purchase API within the keyboard extension itself". | StoreKit purchase calls must never run in `AereKeyboard`. Reading an entitlement that the app writes to the App Group is fine [Test]. |
| **2.5.1** | "Apps may only use public APIs"; use APIs "for their intended purposes". DPLA 3.3.1(A) adds "must not use or call any private APIs". | The trick is public API (`WKUIDelegate` media-capture permission, `getUserMedia`), but "intended purposes" is the argument a reviewer could use. `prefs:`/`App-prefs:` and `_hostBundleID` are out. |
| **2.5.2** + DPLA 3.3.1(B) | No downloading code "which introduces or changes features". Interpreted code is allowed only if it doesn't change the app's primary purpose or bypass the sandbox. | Model weights are data (Apple documents downloading Core ML models: https://developer.apple.com/documentation/coreml/downloading-and-compiling-a-model-on-the-user-s-device [Doc]). Downloaded JS/WASM that adds features to the web view is the risky case. |
| **2.5.4** | Background services only "for their intended purposes" (audio, VoIP...). | A warm recording session in the app is real audio work. Silent-audio keep-alives are not. |
| **2.5.9** | Don't alter native UI behaviours users expect. | Don't break the globe key, the system's secure-field takeover, or the edit menu. |
| **2.5.14** + DPLA 3.3.3(A) | Explicit consent and "a clear visual and/or audible indication when recording". DPLA: a "reasonably conspicuous" indicator for any microphone recording. | System orange dot plus Aere's waveform. Never keep a mic track open when nothing is shown. |
| **2.5.16** | Extensions related to the app's functionality. | Fine. |
| **2.5.18** | No display ads in "keyboards". | No ads anywhere in the keyboard. |
| **2.5.19 (new, Oct 2026)** | No "hidden, dormant, or undocumented features". Obfuscating them is grounds for removal and "termination of your developer account". | **The hidden Developer menu must go or become visible (§2.8).** Disclose the hidden web view in the Review Notes so the mechanism isn't "undocumented". |
| **2.3 / 2.3.1(a) / 2.3.12** | Metadata, including privacy information, must reflect the app accurately. New features must be described "with specificity" in Notes for Review. Significant changes go in What's New. | Spell out in-keyboard dictation, the model download and any cloud features. (Raycast's App Store "What's New" for 1.5.5 didn't mention in-keyboard recording. Don't copy that; 2.3.12.) |
| **2.4.2** | Don't drain battery or strain resources. | Relevant to the warm mic session, model pre-warming and WebGPU. |
| **4.2 / 4.2.3(ii)** | A downloaded resource needed at launch: "disclose the size of the download and prompt users". | Aere's onboarding shows "464 MB · Wi-Fi recommended", has a cellular warning and offers "Use Apple for Now" [Spike]. This is compliant. |
| **4.7** | HTML5 mini apps, chatbots and plug-ins not embedded in the binary: you are responsible for them, plus 4.7.1 to 4.7.5 (filtering, an index, age gating). 4.7.2: no exposing native APIs to them without permission. | Only relevant if a web panel hosts third-party web apps. |
| **4.10** | Don't monetize built-in OS capabilities. | Charging only for Apple's free on-device speech or the PCC model, with nothing of Aere's own added, could be read this way. Sell Aere's own value (Parakeet, cleanup styles, a cloud relay) [Test]. |
| **5.1.1(i)** | Privacy policy link in App Store Connect **and "within the app in an easily accessible manner"**. It must name third parties and the retention and deletion rules. | Add the link (§2.8). Name Hugging Face (the model download) and every cloud provider. |
| **5.1.1(ii)** | Consent even for "anonymous" data. "Paid functionality must not be dependent on or require a user to grant access to this data." There must be an easy way to withdraw. | Paid cloud features can require sending the text they process. They can't require analytics or training consent [Test]. Every opt-in needs a matching off switch. |
| **5.1.1(iii)** | Data minimisation. Prefer out-of-process pickers. | Read `documentContextBeforeInput` only as far as the feature needs. Send the minimum to the cloud. |
| **5.1.1(v)** | Accounts are only needed for significant account-based features. If accounts exist, offer account deletion in the app. | Prefer no accounts: verify the subscription with StoreKit's signed transactions at the relay [Test]. |
| **5.1.1(vi)** | Surreptitiously discovering passwords means removal from the Program. | Any secrets or TOTP feature must be plainly user-entered and visible. |
| **5.1.1(viii)** | No compiling personal information that doesn't come directly from the user without explicit consent. | `conversationContext` carries **other people's** messages. Never store or upload it without explicit, per-use consent [Test]. |
| **5.1.2(i)** | Disclose sharing "including with third-party AI" and "obtain explicit permission before doing so". Removal from sale and from the Program for violations. | This is the cloud rule. See §2.6. |
| **5.1.2(ii)** | No repurposing data without further consent. | No training on user text or audio collected for a feature. |
| **1.2 (widened Oct 2026)** | UGC rules now explicitly include "AI content creation apps": filtering, reporting, blocking, published contact information. | Rewrites of the user's own text are probably not "AI content creation". A "write me a reply" generator might be. Add a "Report a bad result" path and a contact email [Test]. |
| **5.2.5 / 4.5.6** | Keyboards "may not include Apple emoji". Apple emoji must not be "embedded directly in your app binary". | Aere rasterises from the on-device system font at runtime and writes nothing to disk [Spike]. Keep it that way: no PNG emoji assets, no cached renders. |
| **2.1(b)** | IAPs must be visible to the reviewer and work. | The reviewer needs to reach the paid cloud features. |

The extension guide's keyboard rules (https://developer.apple.com/library/archive/documentation/General/Conceptual/ExtensibilityPG/CustomKeyboard.html) [Doc]:
- **Full Access unlocks:** Location, Address Book and Camera Roll (each with permission), a shared container, network, `UIPasteboard`, audio playback, iCloud, Game Center and IAP via the containing app, and MDM. **Camera and microphone are not on the list.**
- **Duties for networked keyboards:** "Do not store received keystroke or voice data except to provide services that are obvious to the user." Treat the lexicon as private user data.
- **Still says:** "Custom keyboards, like all app extensions in iOS 8.0, have no access to the device microphone". The guide is archived and this sentence is descriptive, but 4.4 incorporates the guide. That makes it the text a reviewer would cite against the web-view mic [Test].
- **Secure fields:** the system swaps in its own keyboard, so Aere can't type passwords into them. Phone pads are excluded, and an app can refuse all custom keyboards.

### 2.2 DPLA clauses that bite (https://developer.apple.com/support/terms/apple-developer-program-license-agreement/) [Doc]
- **3.3.7(E) Extensions:** network independence and keystroke-logging disclosure (quoted above).
- **3.3.3(A) Recordings:** a conspicuous indicator for any microphone recording, and the app "may not be designed to facilitate Recordings of others without their awareness". Don't build a dictation mode that records ambient conversations without a visible indicator.
- **3.2:** you may not "use output generated from an Apple model to train, fine-tune, or improve another artificial intelligence model". **Never distil the Foundation Models cleanup outputs into Aere's own cleanup or next-word models.** `tools/` has no Foundation Models use today [Spike]. Keep it that way, and keep `tools/train_nwp` inputs free of FM output.
- **3.3.11(A):** using Foundation Models means following its Acceptable Use Requirements (https://developer.apple.com/apple-intelligence/acceptable-use-requirements-for-the-foundation-models-framework/). They ban fraud and deception, harassment, and circumventing guardrails. Don't add prompts designed to get past the model's refusals.
- **3.3.1(C):** no unlocking features through anything other than the App Store, TestFlight or IAP. A license key typed into the keyboard is out (also 3.1.1).

### 2.3 Precedents: what has actually been accepted
| App | What it does in the keyboard | Distribution | Evidence |
|---|---|---|---|
| **Raycast** (Raycast Technologies) | v1.5.5 (Nov 19, 2026): "Dictation now happens right inside the keyboard". Pro feature, needs Full Access. On first use it may open the app, and falls back to recording in the app. AI commands, GIFs, quicklinks. | **App Store** (id6503428327, v1.5.6 today). Label: only Usage + Diagnostics, Not Linked. | Changelog https://www.raycast.com/changelog/ios. Manual https://manual.raycast.com/ios/keyboard. Listing [Community]. Mechanism reported via Saidi https://danielsaidi.com/blog/2026/11/24/some-thoughts-following-the-last-crazy-weekend-of-custom-keyboards [Community]. |
| **Wispr Flow** | Docs: "The Flow keyboard records in place". It opens the Flow app instead if in-keyboard dictation is off, if Flow is already recording in the background, or **under Lockdown Mode**. | **App Store** (id6497229487, 2.0.5, a day old). Label: tracking Identifiers and Usage, much Linked data. | https://docs.wisprflow.ai/articles/6269634092-adapting-to-ios-26-4 [Community] |
| Function, Aqua Voice, Superwhisper, Granola | Reported to ship "instant dictation" within hours of Raycast. | Not verified per app. | Cult of Mac, Nov 22, 2026 https://cultofmac.com/news/third-party-voice-typing-iphone-finally-works-way-should [Community] |
| **Hex** (anomalyco) | Same WKWebView trick, Live Activity, Control Center control, warm session. | **TestFlight only** ("Internal TestFlight app"). | Repo README and ROADMAP [Spike] |
| Open-source demos | stephancill/ios-keyboard-dictation and others: a 1×1, alpha 0.01 web view, a heartbeat dead-man switch that stops the mic after 3 s. | GitHub | https://github.com/stephancill/ios-keyboard-dictation [Community] |
| **Aere itself** | WKWebView mic plus Parakeet in the keyboard. | **Public TestFlight**, so it passed Beta App Review. | CLAUDE.md |
| Wispr Flow (long before this) / Vozzy / HushTalk | Keyboard opens the container app, and the app records under `UIBackgroundModes: audio`. | App Store | Forum 800500, 843118 [Community] |
| Grammarly | Sends typed text to Grammarly's servers. Without Full Access you can type but get no suggestions. | App Store | https://support.grammarly.com/hc/en-us/articles/115000730091 [Community] |
| SwiftKey (Microsoft) | Bing Search, Chat and Tone inside the keyboard since Apr 2023; account needed for Chat and Tone. | App Store | https://www.macrumors.com/2023/04/14/swiftkey-bing-chatbot-integration/ [Community] |
| Gboard (2016) | Google Search and GIF search inside the keyboard; network only for searches. | App Store | https://daringfireball.net/2016/05/gboard, Macworld test [Community] |
| Tenor GIF Keyboard | GIF search, Full Access. **Rated 17+** (web content). | App Store | apps.apple.com/app/id917932200 [Community] |
| My Passwords Keyboard, Passwordable | Keyboards that store and type or generate passwords; can't reach secure fields. | App Store | apps.apple.com id948274560, id1560259595 [Community] |
| **FlickType (rejected, 2018 and 2021)** | Rejected for "not working without Full Access" although it did with VoiceOver on. The appeal won once; in 2021 the developer pulled the app. | Removed | MacRumors https://www.macrumors.com/2021/08/16/flicktype-keyboard-app-store-rejection [Community] |

Rejection patterns found (no keyboard bans or account terminations specific to extensions turned up):
- **4.4.1, Full Access:** the most common rejection. A keyboard that blanks, nags or locks keys until Full Access is on [Community: FlickType; app-store-review-kit rule `keyboard-full-access`].
- **Auto-detected private API:** Saidi recounts Apple starting to "auto-detect" keyboards that used `LSApplicationWorkspace` and rejecting them, while older approved builds kept working [Community].
- **iOS 26.4 changes:** the `_hostBundleID` value now returns nil, which ended the automatic return to the host app. DTS: there is no public API to identify the host app, and the container app can't find out either. Quinn: "There's no such thing as a 'private API'", only implementation details that break [DTS 826851, 836168].
- **The 2.5.19 termination language** is new (Oct 2026). No cases yet.

**Reading the precedents.**
- App Review has now passed at least Raycast (a large, well-known developer) with in-keyboard capture, and Wispr Flow per its docs.
- All of this happened in the last 7 to 10 days. Apple's normal response time to a viral workaround is an iOS point release or a review-policy change, so "accepted today" ≠ "accepted in iOS 27.4".
- Raycast's label shows dictation and AI with no "User Content" or "Audio Data" collected. That implies they read real-time processing as not "collected" (see §2.7) [Test].

### 2.4 Opening apps from the keyboard
- **Containing app:** allowed [DTS 812091]. DTS asked App Review, which confirmed that a keyboard launching its containing app is fine ("to do something like barcode scanning").
  - Mechanism: walk the responder chain to `UIApplication` and call `open(_:options:completionHandler:)`. That method is public; only `sharedApplication` carries `NS_EXTENSION_UNAVAILABLE` [Doc, header].
  - Since iOS 26 it fails without Full Access (`-54`), and DTS says that's intentional.
  - There's no API to return to the host. The user taps the system's back crumb.
- **Settings:** 4.4.1 allows Settings. `UIApplication.openSettingsURLString` opens Aere's own page only [Doc]. `prefs:`/`App-prefs:` are private schemes (High, 2.5.1).
- **Any other app** (1Password, Bitwarden, the Passwords app, Camera, Shortcuts URLs): High under 4.4.1. A relay through Aere's app ("keyboard → Aere → bitwarden://") is the same violation with one extra step and easy to spot in the binary [Test].
- **`extensionContext.open`** does nothing in keyboards [Community: Hex, prior Aere research].

### 2.5 Monetisation in a keyboard
- **IAP:** purchase UI is never allowed in the keyboard (4.4, DPLA 3.3.7(E), IAP attachment §1.3).
  - The keyboard may show that a feature is locked and open Aere's app with Full Access. Keep that UI informational ("Cloud rewrite is part of Aere Pro. Open Aere"), not promotional. 4.4 bans "marketing", so no discount banners or countdowns [Test].
  - Raycast gates dictation behind Pro this way [Community].
- **In the app:**
  - Auto-renewable subscriptions are fine for "software as a service" and "cloud support" (3.1.2(a)). The period must be ≥7 days, and the app must state what the user gets (3.1.2(c)).
  - Consumable credits (Raycast sells AI credit packs) must not expire and need a restore path for restorable items (3.1.1).
  - US storefront: buttons and links to web purchase are allowed without an entitlement (3.1.1(a)). Elsewhere you need the entitlement.
- **Free trials:** use StoreKit introductory offers.
- **Entitlement inside the keyboard:** the app writes "isPro" plus the signed `Transaction` JWS to the App Group. The keyboard reads it (reading works without Full Access [Doc]). The cloud relay verifies the JWS server-side [Test].

### 2.6 Cloud features (owner update): the full policy picture
Applies to third-party LLMs (OpenAI, Anthropic, Gemini, Groq), ASR providers (Deepgram, OpenAI, Groq Whisper), an Aere-run relay, and Apple PCC.

**A. Network and Full Access (4.4.1, DPLA 3.3.7(E)).**
- A keyboard gets network only with Full Access [Doc, guide].
- Typing must still be complete with Full Access off and with no network. So cloud features are opt-in layers over an on-device baseline: Parakeet or Apple dictation, on-device cleanup, and n-gram plus LSTM prediction.
- If the network drops mid-request, fall back silently to the on-device path. Never show a blocking "No connection" state over the keys.

**B. Disclosure and consent (5.1.2(i), DPLA 3.3.7(E), 5.1.1(ii)).**
- 5.1.2(i), wording added Nov 13, 2025 (TechCrunch, https://techcrunch.com/2025/11/13/apples-new-app-review-guidelines-clamp-down-on-apps-sharing-personal-data-with-third-party-ai): disclose where data goes, "including with third-party AI", and get explicit permission first [Doc].
- What that means in practice [Test]:
  1. **A consent sheet in the containing app, per feature and per provider:** what is sent (the text you select or the last N characters, or the dictation audio), to whom ("OpenAI, Inc."), why, how long it is kept, and that the provider doesn't train on it. Buttons: "Turn On" and "Not Now", with "Not Now" as the default.
  2. **The keyboard checks the consent flag before every send.** With no consent, the feature isn't shown, or it routes to on-device.
  3. **A visible marker when a request leaves the device,** such as a small cloud glyph on the chip or button. This also covers DPLA's "disclosed prior to... being sent".
  4. **Withdrawal** in the app's Settings (5.1.1(ii)), taking effect immediately in the keyboard through the App Group.
  5. **Never send automatically from background context.** Every cloud call is started by the user. Exception: a "cloud predictions" opt-in that streams context continuously. That is the riskiest variant; give it its own consent screen and its own nutrition-label entry.
- 5.1.1(ii) forbids making paid functionality depend on granting data access. Sending the text that a paid rewrite processes is inherent to the feature. Bundling analytics or training consent into the Pro purchase is not [Test].

**C. Retention and use (5.1.2(ii), the guide's networked-keyboard rules, 5.1.1(i)).**
- Use provider endpoints with no-training terms, and zero data retention where offered. If the provider keeps data for abuse monitoring (often 30 days by default), say so.
- An Aere relay should hold nothing. No logs of request bodies.
- The privacy policy must confirm third parties give "the same or equal protection" (5.1.1(i)).

**D. Nutrition labels (https://developer.apple.com/app-store/app-privacy-details/) [Doc].**
- "Collect" means sending data off the device so that you or partners can access it "for a period longer than what is necessary to service the transmitted request in real time". Data "processed only on device is not 'collected'".
- If the relay and provider retain nothing, a real-time rewrite is arguably not collected. That appears to be Raycast's reading [Test].
- If any party retains text or audio (abuse-monitoring windows count), declare it:
  - **User Content › Other User Content** (typed text)
  - **Audio Data** (voice)
  - **Search History** (a web or GIF search panel)
  - Purpose **App Functionality**; Not Linked unless there are accounts; Tracking No.
- Disclosing when unsure is the safe side. An under-declared label is a 2.3 and 5.1.1 problem; an over-declared one only costs conversion.

**E. Accounts (5.1.1(v), 4.8).**
- Avoid accounts: authorise the relay with the StoreKit transaction JWS plus App Attest [Test].
- With accounts you need in-app account deletion (5.1.1(v)). If you offer Google or other third-party login, you also need an equivalent privacy-preserving login such as Sign in with Apple (4.8).
- Bring-your-own API key: allowed in practice [Community: many apps]. Enter it in the containing app, store it in the shared Keychain, and never type it into the keyboard.

**F. Paying for cloud usage:** see §2.5. Price Aere's value, not Apple's free PCC quota (4.10) [Test].

**G. Apple Private Cloud Compute** (https://developer.apple.com/documentation/foundationmodels/adding-server-side-intelligence-with-private-cloud-compute, WWDC26 session 319) [Doc].
- `PrivateCloudComputeLanguageModel` (iOS 27+). It needs a **managed entitlement** you request, and eligibility is apps with fewer than 2M downloads.
- There are no API keys and no token cost to the developer. Each user gets a daily quota tied to their iCloud account, raised by iCloud+.
- The SDK 27.3 header carries no `NS_EXTENSION_UNAVAILABLE` / `API_UNAVAILABLE(...extension)` [Spike]. Whether a keyboard process can reach it is unverified, and it needs Full Access for the network [Test].
- Policy reading [Test]:
  - Apple is the platform, not "third-party AI" in the 5.1.2(i) sense. 5.1.2(i)'s first sentence still requires permission to transmit personal data, so use the same opt-in sheet ("Sends your text to Apple's Private Cloud Compute, which doesn't store it").
  - The framework's quota UI offers an iCloud+ upgrade. Show it in the containing app, not in the keyboard (4.4 bans marketing and purchases in extensions).
  - Follow the FM Acceptable Use Requirements (DPLA 3.3.11(A)).
- Spike needed: call `PrivateCloudComputeLanguageModel` from `AereKeyboard` on a device with the entitlement.

**H. Age rating and 1.2.**
- Answer the AI and chatbot questions in the age-rating questionnaire. Apple says to consider "AI assistants and chatbot functionality" (https://developer.apple.com/news/?id=ks775ehf) [Doc].
- A free-form "ask AI anything" panel raises the rating. Rewrites of the user's own text shouldn't [Test].
- Add a published contact and a "Report output" link if you ship generation (1.2).

### 2.7 Privacy manifest and required-reason APIs
Docs: https://developer.apple.com/documentation/bundleresources/describing-use-of-required-reason-api and the NSPrivacyAccessedAPIType key reference [Doc].
- **Each bundle** whose executable uses a required-reason API needs its own manifest. Since May 1, 2024, App Store Connect rejects uploads with undeclared uses [Doc]. `AereKeyboard/PrivacyInfo.xcprivacy` and `Aere/PrivacyInfo.xcprivacy` both exist [Spike].
- Reason codes that matter for Aere [Doc]:
  - **UserDefaults:** `CA92.1` (app-only) and `1C8F.1` (App Group). Both are declared in both targets. Correct.
  - **System boot time:** `35F9.1` (measure elapsed time; may not leave the device except as elapsed intervals). Declared in both. The keyboard uses `mach_absolute_time` and `CACurrentMediaTime`. Correct.
  - **Disk space:** `E174.1` (check space before writing; you may skip a download when space is short). Declared in the app (`volumeAvailableCapacityForImportantUsage` in `ParakeetModelDownload.swift`). The keyboard has no disk-space calls [Spike]. Correct.
  - **File timestamp:** `C617.1` (timestamps, size or other metadata inside the app or App Group container). **Not declared anywhere.**
    - The app calls `FileManager.attributesOfItem` for sizes (`ParakeetDownloadPlan.swift:103`). FluidAudio 0.15.5, statically linked and shipping no manifest, does the same in `FileDownloader.swift` and `AudioSourceFactory.swift` [Spike].
    - `attributesOfItem` isn't named on Apple's list, but the file-metadata APIs underneath it (`stat`, `getattrlist`) are. Add `C617.1` to both manifests as cheap insurance [Test].
  - **Active keyboards:** `3EC4.1` covers a custom keyboard app checking which keyboards are active, and the data may not leave the device. Aere doesn't call `activeInputModes` [Spike]; it detects setup through its App Group heartbeat. Declare it only if you start calling the API.
- Keep `NSPrivacyCollectedDataTypes` in the manifests in sync with the App Store Connect labels once cloud features ship.

### 2.8 Aere repo audit (policy defects found today) [Spike]
| # | Finding | Guideline | Fix |
|---|---|---|---|
| 1 | Hidden **Developer menu** in Release: a 1 s long-press on Version in About, or `--developer`. It holds the touch trace that "records keystrokes and inserted text". | **2.5.19** (new), 4.4.1 (user activity), DPLA 3.3.7(E) | `#if DEBUG` the menu and the keyboard's `TouchTelemetry` recording, or make it a visible "Diagnostics" row, off by default, and describe it in Review Notes. |
| 2 | No link to a privacy-policy URL inside the app (there's a Privacy page, and `website/privacy.html`). | **5.1.1(i)** | Add "Privacy Policy" linking to aere.sanskar.dev/privacy in About › Privacy and in onboarding's Full Access step. |
| 3 | The Privacy page says the keyboard "has no network code and sends nothing anywhere". | 2.3, 5.1.1 | True today. Rewrite it in the same commit that adds any network call from the keyboard. |
| 4 | `C617.1` missing (see §2.7). | Required-reason rule | Add it to both manifests. |
| 5 | Parakeet download comes from Hugging Face. | 5.1.1(i) (third parties) | Name Hugging Face in the privacy policy (the in-app copy already does). |
| 6 | GEMINI.md still describes the background-audio bridge, but there is no `UIBackgroundModes`, and no BackgroundBridge code is left. | (docs only) | Update GEMINI.md. Good news for 2.5.4. |
| 7 | The keyboard opens no URLs, uses no `prefs:`, no `NSSelectorFromString`, no `_` KVC keys. Its one `perform` is on the public `documentIdentifier` getter. | 2.5.1, 4.4.1 | Keep it this way. |
| 8 | Typing works with Full Access off. Dictation shows "Enable 'Allow Full Access'" only when tapped. Every onboarding step has "Not Now". | 4.4.1 | Compliant. Don't add a Full Access nag on keyboard appear. |
| 9 | Emoji: the system's Apple Color Emoji file is memory-mapped and rasterised at runtime; nothing is written. | 5.2.5, 4.5.6, 2.5.2 (reads outside container) | Low risk [Test]. Never ship or cache emoji bitmaps. |

---

## 3. Risk rubric and ratings

**Rubric**
- **Low:** public API used for its documented purpose. No guideline text cuts against it. Shipping App Store precedent of at least 6 months, or Apple's own guidance endorses it. Fails gracefully.
- **Medium:** any one of these:
  - public API used beyond its documented purpose, or a rule that turns on the reviewer's interpretation ("intended purposes", "marketing", "launch");
  - precedent that is recent (<6 months) or thin;
  - acceptable only with specific disclosure, consent or UI (5.1.x), where getting the copy wrong means rejection;
  - Apple has broken or restricted the mechanism before.
- **High:** any one of these:
  - contradicts explicit "must not" text (4.4.1 must-not, 2.5.18, 4.4 IAP, the private-API ban);
  - depends on implementation details Apple has already changed;
  - exposure to Program removal or account termination (2.5.19, 5.1.1(vi), 2.3.1(b), 5.1.2(i) last sentence).

**Ratings of the idea classes** (the brief's columns; "User value" from a policy view only, "Effort" is for the compliance work)

| Idea | How it works (API/trick) | Full Access? | App Review risk | Device-only? | Effort | User value | Evidence | Spike? |
|---|---|---|---|---|---|---|---|---|
| WKWebView mic | Hidden 1×1 `WKWebView`, `getUserMedia`, `WKUIDelegate` grant | Yes | **Med**: 4.4 + guide's "no mic" line, 2.5.1 "intended purposes"; precedents only days old (Raycast, Wispr). Platform patch risk higher. | Yes | S (copy + notes) | 5 | Doc + Community + Aere's TestFlight | No (watch iOS 27.x betas) |
| WKWebView camera | `getUserMedia({video})` in the keyboard | Yes | **High**: camera isn't among Full Access capabilities; 4.4.1 names the camera in its "repurpose" example; 2.5.14; no precedent | Yes | M | 2 | Doc | Only if pursued (does it even work?) |
| Visible web panel / mini-browser | Visible `WKWebView` in the keyboard area | Yes (network) | **Med** for scoped panels (search results, GIFs, docs); **High** for a general browser (DPLA 3.3.7(E) "interfere", 4.4.1 "provide keyboard input", 4.7 if it hosts web apps, age rating) | No | M | 3 | Community (Gboard, SwiftKey, Tenor 17+) | No |
| Open containing app | Responder chain → `UIApplication.open(aere://)` | Yes (iOS 26+) | **Low**: App Review confirmed via DTS | No | S | 4 | DTS 812091 | No |
| Open OTHER apps (password managers, Passwords) | Same trick with third-party schemes, or a relay through the app | Yes | **High**: 4.4.1 must-not | — | — | — | Doc | No: dead end |
| Share-sheet bridge | `UIActivityViewController` presented from the keyboard | Works without (prior spike) | **Med**: runs other apps' extensions; "Open in…" activities launch apps (4.4.1); no precedent found | No | S | 2 | Spike (prior report) + Test | No |
| Secrets / TOTP keyboard | Vault in shared Keychain, typed via `insertText` | Yes (Keychain sharing) | **Med**: 5.1.1(vi) scrutiny, 1.6, 2.5.1 (AutoFill credential providers are the intended path); secure fields bounce to the system keyboard. Precedent: My Passwords Keyboard | No | L | 2 | Community | No |
| Clipboard history | `UIPasteboard` on tap; opt-in history; skip `org.nspasteboard.ConcealedType`/`TransientType`; expiry | Yes | **Low** with those rules (4.4.1 "enhance functionality"; Gboard and SwiftKey ship it); **Med** if history syncs off device | No | S | 4 | Doc + Community | No |
| conversationContext smart replies | `UITextDocumentProxy.conversationContext` → on-device FM | Probably | **Low** on device; **Med** if sent to cloud (other people's messages: 5.1.1(viii), 5.1.2(i)) | Yes | M | 4 | Doc + prior spike (nil for third parties in sim) | Yes (device) |
| Cloud LLM rewrite (opt-in) | HTTPS to provider or relay from the keyboard | Yes | **Low** with §2.6 consent, disclosure, labels and offline path; **Med** without them | No | M | 4 | Doc + Community (Grammarly, SwiftKey, Raycast) | No |
| Cloud ASR (opt-in) | Stream PCM from the web-view capture to the provider | Yes | **Low–Med**: same as above plus Audio Data label, DPLA 3.3.3(A) indicator | Yes | M | 4 | Doc + Community (Wispr, Raycast) | No |
| Apple PCC model | `PrivateCloudComputeLanguageModel` | Yes | **Low** policy; managed entitlement; no iCloud+ upsell in the keyboard | Yes | S | 4 | Doc + Test | **Yes** (keyboard access) |
| On-device LLM rewrites | Foundation Models in the keyboard | Yes (per prior research) | **Low**: FM AUP; DPLA 3.2: never train on its output | Yes | S | 4 | Doc | No |
| Background warm mic session in the app | `UIBackgroundModes: audio`, live `AVAudioEngine`, App Group commands | n/a (the app) | **Med**: 2.5.4 OK for real recording, but 2.4.2, 2.5.14 (a persistent orange dot needs explaining), user-set timeout. **High** if silent-audio keep-alive | Yes | M | 3 | Community (Wispr long-standing, Hex) | No |
| Live Activity while the app records | ActivityKit from the app's dictation session | n/a | **Low**: reflects a real ongoing activity | Yes | S | 2 | Community (Hex) | No |
| Control Center control → start dictation | `ControlWidget` + App Intent opening the app's session | n/a | **Low**: 2.5.11, DPLA 3.3.11(C) | Yes | S | 3 | Community (Hex) | No |
| Large model download after install | Background `URLSession`, Core ML compile, exclude from backup | No (the app) | **Low**: 4.2.3(ii) satisfied; Apple documents runtime model download | No | done | 5 | Doc + Spike | No |
| Downloaded JS/WASM that adds features to the web view | Fetch scripts at runtime | Yes | **High**: 2.5.2 / DPLA 3.3.1(B). Bundled JS only: **Low** | — | — | — | Doc | No |
| WebGPU/ML in the web view | Bundled JS running a model in WebKit | Yes | **Med**: 2.5.1 "intended purposes", 2.4.2 power; fine if bundled and disclosed | Yes | L | 2 | Test | Yes (memory/thermal) |
| Private URL schemes (`prefs:`, `App-prefs:`) | `open(URL("App-prefs:..."))` | Yes | **High**: 2.5.1; `CFBundleURLIsPrivate` on iOS 27 (prior research) | — | — | — | Doc | No: dead end |
| Private APIs (`_hostBundleID`, `LSApplicationWorkspace`, KVC on `_` keys) | Runtime introspection | — | **High**: 2.5.1, DPLA 3.3.1(A); **termination** if obfuscated (2.5.19) | — | — | — | Doc + DTS | No: dead end |
| Paywall or IAP inside the keyboard | StoreKit in the extension | — | **High**: 4.4, DPLA IAP §1.3 | — | — | — | Doc | No: dead end |
| "Pro" lock + "Open Aere" | Informational lock, opens the containing app | Yes | **Low–Med**: keep it non-promotional (4.4 "marketing") | No | S | 3 | Community (Raycast) | No |
| Ads in the keyboard | Any ad SDK | — | **High**: 2.5.18 | — | — | — | Doc | No: dead end |
| Typing analytics sent to Aere | Aggregate correction stats | Yes | **Med**: 4.4.1 + DPLA (only to improve the keyboard, disclosed before sending), 5.1.1(ii) consent, label | No | M | 2 | Doc | No |
| Contacts / Location in the keyboard | `CNContactStore`, Core Location with permission | Yes | **Low** (listed Full Access capabilities); never in the background, never uploaded | Yes | M | 3 | Doc | No |

### 3.1 Policy-safe design rules (instead of a feature list)
| # | Rule | Protects against |
|---|---|---|
| R1 | The keyboard types, corrects, predicts and shows emoji with Full Access off and in airplane mode. No nag, blank state or locked keys. | 4.4.1, DPLA 3.3.7(E) (FlickType precedent) |
| R2 | Every network feature is opt-in, user-initiated, has an on-device fallback, and fails silently to it. | 4.4.1, DPLA 3.3.7(E) |
| R3 | Show keystroke and audio disclosure **before** the first send, per provider, in the containing app. A cloud glyph appears whenever a request leaves the device. | DPLA 3.3.7(E), 5.1.2(i), 5.1.1(ii) |
| R4 | Name every third party (AI providers, Hugging Face, Apple PCC) in the privacy policy, with retention. No training on user data. Zero retention where available. | 5.1.1(i), 5.1.2(i)/(ii), guide "do not store keystroke or voice data" |
| R5 | Nutrition labels and the in-app Privacy page change in the same commit as any new off-device flow. | 2.3, 5.1.1 |
| R6 | No StoreKit, prices, discounts or upsell art in the keyboard. At most a neutral lock that opens Aere. | 4.4, DPLA 3.3.7(E), DPLA IAP §1.3 |
| R7 | Sell cloud usage via IAP in the app. Credits never expire. Subscriptions state what they include. | 3.1.1, 3.1.2(a)/(c) |
| R8 | The keyboard opens only Aere and Settings (`openSettingsURLString`). No third-party schemes, no relays, no `prefs:`. | 4.4.1, 2.5.1 |
| R9 | Public APIs only, nothing obfuscated, no `_` KVC. If something works only through an implementation detail, file an enhancement request and don't ship it. | 2.5.1, DPLA 3.3.1(A), 2.5.19 |
| R10 | No hidden features in Release. Debug hooks stay under `#if DEBUG`. Anything diagnostic is visible and documented. | **2.5.19** |
| R11 | The mic opens only on a user tap. Show a visible in-keyboard indicator while recording. A dead-man switch stops capture within ~3 s of the keyboard hiding. Pre-warm the web view without the mic. | 2.5.14, DPLA 3.3.3(A) |
| R12 | Lockdown Mode or a WebKit capture failure falls back to the app path or to typing, with a clear message. | 2.1 (no broken features) [Community: Wispr's Lockdown route] |
| R13 | Model downloads: show the size, prompt, warn on cellular, offer "Use Apple for Now", exclude from backup. Data only, never code. | 4.2.3(ii), 2.5.2, DPLA 3.3.1(B) |
| R14 | Never use Foundation Models or PCC output to train Aere's own models. Don't prompt around FM guardrails. | DPLA 3.2, 3.3.11(A) |
| R15 | Don't log, store or upload `conversationContext` or other people's messages. On-device use only unless the user explicitly sends them. | 5.1.1(viii), 5.1.2(i) |
| R16 | Never claim to fill passwords or passkeys. Point users to the system keyboard and AutoFill (globe or input-mode list). | 2.3, 5.1.1(vi), 2.5.1 |
| R17 | Emoji come from Unicode and the system font only. No bundled or cached emoji bitmaps. | 5.2.5, 4.5.6 |
| R18 | No ads, no typing analytics for anything except improving the keyboard, no ATT in the extension. | 2.5.18, 4.4.1, DPLA 3.3.7(E) |
| R19 | Required-reason APIs: a manifest in each bundle. Update reasons whenever a new API category appears, including in SPM dependencies. | Privacy-manifest rule |
| R20 | Every new capability gets a specific paragraph in Notes for Review and in What's New. | 2.3.1(a), 2.3.12 |
| R21 | If accounts ever exist: in-app deletion, and Sign in with Apple wherever third-party login is offered. | 5.1.1(v), 4.8 |
| R22 | If text generation ships: a "Report a bad result" path, a published support email, and the AI questions in the age-rating questionnaire answered honestly. | 1.2 (Oct 2026), age ratings |

### 3.2 Review notes, demo video and Full Access copy
**Notes for Review (draft; adapt per release)** [Test]:
> Aere is a custom keyboard. Typing, autocorrect, predictions, swipe and emoji work with "Allow Full Access" off and with no network.
>
> **Dictation (optional, requires Full Access + microphone permission).**
> - Tap the mic key in the keyboard. The keyboard records through a WebKit web view inside its own view, using the standard `getUserMedia` API. The microphone permission is granted once in the Aere app.
> - The system's orange microphone indicator and Aere's waveform show while recording. Recording stops when you tap the key again or the keyboard closes.
> - Speech is transcribed on the iPhone (Apple Speech, or the downloaded NVIDIA Parakeet model, 464 MB, shown and confirmed in onboarding). No audio leaves the device.
>
> **The keyboard opens only the Aere app (to finish setup) and Settings.** It contains no purchases or ads.
>
> **To test:** install, open Aere, follow setup (Settings › General › Keyboard › Keyboards › Add › Aere, turn on Allow Full Access). Open Notes, switch to Aere with the globe key, tap the mic and speak. Demo video: <link>.
>
> **Cloud features (if present):** off by default. Each asks for explicit permission naming the provider before any text or audio is sent. They can be turned off in Aere › Settings › Privacy.

**Demo video.** 60 to 90 s, on a real iPhone, screen recording with narration captions:
1. Add the keyboard, Full Access off: typing works.
2. Turn Full Access on.
3. Dictate in Notes and in Messages: the orange dot shows, then stops.
4. Turn on a cloud feature: show the consent sheet, then the cloud glyph.
5. Show a locked Pro feature opening the app, and the purchase happening in the app.

Link it in Notes. The reviewer may not have a working mic setup, and 2.1(a) expects features to be "accessible for review".

**Full Access explanation (in-app, before sending the user to Settings).** Current copy (AboutView, Onboarding) is good: "Aere uses it only for dictation and to read the settings you choose here". Suggested additions:
- One line on what iOS's warning means: "iOS warns that a keyboard with Full Access could send what you type. Aere's keyboard sends nothing unless you turn on a cloud feature, and then only what that feature needs."
- One line that typing works without it.

Vendor phrasing for comparison [Community]:
- Grammarly: needs Full Access "to connect to the internet". Without it you can still type but get no suggestions.
- Raycast: Full Access "lets the keyboard connect to the internet for AI, Dictation, and GIFs". Analytics "never include what you type".
- Wispr: "Dictation requires both keyboard Full Access and microphone permission."
- Hex: "Allow Full Access to dictate".

---

## 4. Dead ends (don't retry)
- **Opening the Passwords app, third-party password managers, Camera or Shortcuts from the keyboard.** 4.4.1 must-not. A relay through Aere's app is the same violation.
- **`prefs:` / `App-prefs:` / `settings-navigation:`.** Private schemes (2.5.1), marked private on iOS 27 (prior research).
- **Identifying the host app or auto-returning to it.** DTS says no public API (826851), and `_hostBundleID` is nil since iOS 26.4. Only the system back crumb remains.
- **`extensionContext.open` in a keyboard.** A no-op. The responder-chain `UIApplication.open` is the only working path, and it needs Full Access.
- **IAP, StoreKit, ads or discount banners in the keyboard.** 4.4, 2.5.18, DPLA.
- **Typing into secure fields or phone pads.** The system swaps keyboards [Doc]. A "password keyboard" can't reach real password fields.
- **`AVAudioEngine` / `AVAudioRecorder` in the extension.** Blocked (GEMINI.md, hardware-verified).
- **Downloading executable code or feature-adding JS/WASM at runtime.** 2.5.2 / DPLA 3.3.1(B).
- **Training Aere models on Foundation Models or PCC outputs.** DPLA 3.2.
- **Silent-audio keep-alive for a warm session.** 2.5.4 / 2.4.2. A real recording session is the only defensible use of the audio background mode.
- **Treating Hex as App Store proof.** It's TestFlight only. Cite Raycast and Wispr Flow instead, and note how new they are.

## 5. Open questions for the owner
1. Should the Developer menu ship at all in App Store builds (rule R10, 2.5.19)? My recommendation: Debug only, with a TestFlight-only flag if you still want field traces.
2. For cloud features: will Aere run a relay (which needs StoreKit JWS checks and a zero-log policy), or use bring-your-own key, or both? This decides the accounts (5.1.1(v)) and nutrition-label answers.
3. Which provider retention terms can you get (zero data retention)? That decides whether the label says "Not Collected" or declares User Content and Audio Data.
4. Pricing: one subscription for cloud usage, or credits like Raycast? Is anything sold on the web in the US storefront (3.1.1(a))?
5. Do you want to apply for the PCC managed entitlement now (Aere is under 2M downloads)? If so, a device spike should confirm it works from the keyboard process.
6. Accept the WKWebView mic as a **platform** risk: a plan for the day iOS breaks it (app-path fallback, as Wispr keeps). Is that fallback worth building before 1.0?

---

### Sources (beyond those inline)
- App Review Guidelines (Oct 16, 2026): https://developer.apple.com/app-store/review/guidelines/
- Oct 16, 2026 change list: https://developer.apple.com/news?id=92th7e5i
- DPLA (current): https://developer.apple.com/support/terms/apple-developer-program-license-agreement/
- Custom Keyboard chapter: https://developer.apple.com/library/archive/documentation/General/Conceptual/ExtensibilityPG/CustomKeyboard.html
- Required-reason API: https://developer.apple.com/documentation/bundleresources/describing-use-of-required-reason-api
- App privacy details: https://developer.apple.com/app-store/app-privacy-details/
- DTS threads: https://developer.apple.com/forums/thread/812091, https://developer.apple.com/forums/thread/826851, https://developer.apple.com/forums/thread/836168, https://developer.apple.com/forums/thread/843118, https://developer.apple.com/forums/thread/800500
- PCC: https://developer.apple.com/documentation/foundationmodels/adding-server-side-intelligence-with-private-cloud-compute, https://developer.apple.com/videos/play/wwdc2026/319/
- FM Acceptable Use: https://developer.apple.com/apple-intelligence/acceptable-use-requirements-for-the-foundation-models-framework/
- Raycast listing: https://apps.apple.com/us/app/raycast/id6503428327. Wispr listing: https://apps.apple.com/us/app/wispr-flow-ai-voice-keyboard/id6497229487
- Hex repo (TestFlight status): https://github.com/anomalyco/hex (commit bfa2520, `ios/README.md`, `ROADMAP.md`)
- app-store-review-kit keyboard rule: https://github.com/Khizanag/app-store-review-kit/blob/main/rules/capabilities/keyboard-full-access.toml
