# Dictation cleanup with your own API key (2026-12-29)

A user asked for cloud cleanup as an alternative to Apple Intelligence, with an automatic way back to the phone. Off by
default. Only dictated text goes out, only to the provider the person set up, with their own key and straight from the phone.
Speech recognition, Fix, Writing Tools, voice edits and translation stay on the phone.

Code: `Shared/OwnKeyCleanup.swift` (settings, consent, pauses, key), `AereKeyboard/OwnKeyCleaner.swift` (request,
connection, answer, fallback, Turn On), `Aere/OwnKeySettingsView.swift` (pages). Tests: `OwnKeyCleanupTests.swift`.

**Status: written and parsed. Not yet built, tested or run on an iPhone** (see "Still to check").

## How a dictation goes

1. Formatting, My Words and the filler rules, as before. `DictationCleanupFastPath` still answers clean English dictations
   in Remove Fillers without any model, so nothing is sent for those.
2. `OwnKeyCleaner` asks the provider, with the same instructions, prompt, output check and finish as Apple's model.
3. If that fails, Apple's model on the phone. If that fails too, the rules (`FillerWordCleaner`).

- **Time:** 3 s for the provider, plus 1 s per 40 words beyond 60, at most 6 s. The on-device limit comes on top, so a slow
  provider doesn't use up both. After a failure Apple's model gets only its own usual time, counted from the failure, and then the
  rules' text goes in. With the provider paused the limit is exactly the old one.
- **The longest wait after ✓**, from these limits:

  | Dictation | No own key, or paused | Provider refuses in 0.5 s | Provider doesn't answer |
  |---|---|---|---|
  | Up to 40 words, Remove Fillers | 4 s | 4.5 s | 7 s |
  | Up to 40 words, other styles | 7 s | 7.5 s | 10 s |
  | Very long, Remove Fillers | 8 s | 8.5 s | 14 s |
  | Very long, other styles | 12 s | 12.5 s | 18 s |

  Translating may add 4 s, and has at least 8 s in all.
- **One text per dictation.** Provider, Apple's model and rules are tried one after another, and the first to deliver in time is the
  only one inserted. The pieces said before typing (`DictationTyping`) and Dictate Anywhere run the same `process` and limits.
- Not done: starting Apple's model next to a provider that is slow would shorten the longest wait, for more code and more tests.
- **Warm-up:** Apple's model is prewarmed when recording starts if the provider won't be asked, and otherwise when a request
  goes out, so that a timeout isn't followed by a cold start. The model runs in a process of iOS's. The keyboard holds one session
  with the instructions, as it did for every dictation before this feature. That is from the code; the memory isn't measured yet.
- **In the bar:** "Cleaning up with Groq…" while a request is out. Problems show only on the app's page.
- Cancel cancels the request, and a late answer is never inserted. So does leaving the keyboard, also for the pieces typing ended
  during a dictation. In Dictate Anywhere, Cancel ends the cleanup with its request.
- **The answer is a stranger's text.** `OwnKeyAnswer.plainText` turns every kind of line break into "\n", drops control
  characters, direction overrides, tags and zero-width characters (joiners and variation selectors stay where a script or an emoji
  needs them), and refuses an answer over 4 times the input plus 200 characters. Then come the same checks as for Apple's model.
  Line breaks that weren't said are kept only in the styles that rewrite (not Remove Fillers or Casual), and never where the
  return key is Send, Go, Search or anything else but plain return.
- Without a provider, `DictationPostProcessing.fromSettings()` gives the plain `DictationCleaner`, as before.

## What is never sent

- Anything from a field where `keepsNothing` is true: password, code and card fields, Incognito, and fields iOS says nothing
  about. Decided at the start and whenever it changes: `dictationIsPrivate` stays on once set and marks the cleaners already made.
  Asked again on the main thread right before every request, also the second one after a 400 (`OwnKeyCleaner.permit`), with
  the consent and the settings. If the keyboard hides or ✕ is tapped between that answer and the request, it doesn't go out.
- A dictation kept for Paste Dictation that was private at any time, or that doesn't say (`HeldDictation.mayLeavePhone`), and
  everything said together with private words that were carried over.
- Dictate Anywhere when Incognito was on at its start, during it or at its end.
- The audio, text around the cursor (but see below), app names, and anything about the person or the app in the headers.
- Dictations over 16,000 characters: the phone does those.

What does go along: My Words' replacements and spellings are applied before the cleanup, and so is the spelling of a name that
stands in the text box ("vercel" becomes "Vercel"). The app's Try It sends the text in its box, typed or dictated. About and
the privacy policy say all of this. The provider's page only adds Try It, to keep it short.

## Requests

Ephemeral session per request, invalidated when it ends: no cache, no cookies, no waiting for a connection. Redirects are
refused. An answer over 64 KB is cut off while it arrives. `OwnKeyConnection.cancelAll()` runs when the keyboard hides, at a
memory warning and on cancel. The key is read off the main thread, for each request. Logs have the provider, status and time.

| Provider | Address | Default model | Options |
|---|---|---|---|
| Groq | api.groq.com/openai/v1 | openai/gpt-oss-120b | `reasoning_effort: low`, `include_reasoning: false` |
| Cerebras | api.cerebras.ai/v1 | qwen-3.8-27b | `reasoning_effort: none` |
| OpenRouter | openrouter.ai/api/v1 | openai/gpt-oss-120b | `reasoning: {effort: low, exclude: true}`, always `provider: {data_collection: deny, zdr: true}` |

A model picked from the live list may turn the reasoning options down with a 400. It is asked once more without them, and that
is remembered. An empty, cut-off or unreadable answer counts as a failure.

### What happens after a failure

| Answer | Then |
|---|---|
| 401, or 403 from Groq and Cerebras; no key on this phone | Stops until something changes in the app |
| 402 (no credit); the keyboard can't read the key | 10 minutes |
| 429 | Retry-After, between 1 s and 1 hour; 60 s without one |
| 404 (the model is gone) | 1 hour |
| 400, 413, 422; 403 from OpenRouter | 60 s |
| Timeout, no connection, 408, 498, 5xx | 60 s after two in a row |
| Empty, cut off, too big, not a rewrite | 60 s after two in a row |

The two "in a row" rows share one count, because the person waited for nothing each time. A usable answer sets it back to 0.

OpenRouter's 403 isn't treated as a bad key, because it can be about one text (moderation) or a region.

## Provider facts (their docs, read 2026-12-29)

- **Groq:** gpt-oss takes low, medium and high. No retention by default; logs up to 30 days for troubleshooting or abuse, and
  the user can switch on zero retention. Its docs didn't say whether text is used for training. The limits table for
  gpt-oss-120b read 10 requests a minute, 100 a day, 8,000 tokens a minute and 200,000 a day. The page didn't clearly say that
  this is the free plan, so that is an assumption. The instructions alone take a good part of 8,000 tokens in the longer styles, so
  a few dictations in one minute can reach the limit; the phone then takes over.
- **Cerebras:** qwen-3.8-27b takes `none`, gpt-oss doesn't. New accounts get $5 of trial credit for 30 days, with 300
  requests a minute for qwen and 5 for gpt-oss, which is why qwen is the default. Its privacy policy
  says it does not retain inputs and outputs of its inference services.
- **OpenRouter:** errors can come with status 200. `zdr: true` still allows companies that keep text only to prevent abuse and
  don't train on it, and the page in the app says so. Free models allow 20 requests a minute and 50 a day
  (1,000 with at least 10 credits bought).

Models and limits change often, so check them again before a release.

## The key

In the iOS Keychain only: one per provider, `kSecAttrAccessibleWhenUnlockedThisDeviceOnly`, not synchronizable. The access
group is the App Group (`AppGroupConfig.suiteName`), passed explicitly on every call. iOS lets an app group serve as a keychain
access group without another entitlement. The key is never shown again, logged or put in UserDefaults, and it is never typed in
the keyboard.

- **Signed with another account** (someone building Aere themselves, or a re-signed .ipa): the group may be missing or not
  shared. If saving fails, Turn On says "The key couldn't be saved on this iPhone, so Groq stays off." and nothing is stored.
  If the keyboard can't read the key, the phone cleans up at once and the app's page says why. There is no other place for
  a key. Both cases have tests with a fake key store.
- **After deleting the app:** iOS can keep Keychain items. The App Group goes with the app, so a new install finds no mark there
  and deletes the old key when the app is first opened (`removeKeysOfAnEarlierInstall`). This runs when the app comes to the
  front with the phone unlocked, not in `init`: a Shortcuts action can start the app before the first unlock, when the App
  Group only looks empty.
- **Consent:** Turn On on the provider's page. It checks the key without any dictated text, saves it, then turns the provider
  on. Raise `OwnKeySettings.consentVersion` when that page says something new: nothing is sent until people turn it on again.

## Testing without a provider

Debug builds only: App Group key `diagnostics.ownKeyServer` = `http://localhost:8766` sends requests to a local server at
`/<host>/<path>`, with the key `debug-key`. A real key never goes there, only localhost is taken, and the code
isn't in Release builds.

By name, not 127.0.0.1: Apple's page on `NSAllowsLocalNetworking` says that since iOS 17 App Transport Security no longer lets
plain http to an IP address through by default, while names without a dot and .local still pass. So no Info.plist needs an
exception. The page doesn't mention "localhost" itself: check it at the first run in the simulator. If it is blocked, the exception goes
into Debug builds only.

## Still to check

- The build, the unit tests and the pages on an iPhone and the Duo.
- The Keychain through the App Group on a **signed** build: saved in the app, read in the keyboard, and after a reinstall.
- Memory in the keyboard while a request is out (budget: 1 MB at rest, 4 MB at the peak).
- Real answers from each provider, with a key Sanskar enters himself in the app: quality per style, and time on mobile data.
- That Release builds have no trace of the local test server.

## Drafts for App Store Connect (not published; Sanskar decides)

**Privacy label.** Aere's developer never receives the text, and the person picks the company and has the account there. Apple
defines collecting as sending data off the device so that the developer or its partners can keep it, so "Data Not Collected" may
still be defensible. The careful answer, and what both `PrivacyInfo.xcprivacy` files now say:

- Other User Content: yes. Purpose: App Functionality. Linked to the user: yes (it is sent under their own account).
  Tracking: no.

The label, the two manifests and section 1 of the privacy policy must say the same thing. If Sanskar chooses "Data Not
Collected", change all three.

Published answers show on the store page at once, not with the next version (Apple's help, "Manage app privacy"). Publish them
right before submitting: until the release the page then says more than the version people have, which is harmless.

**Review notes.**

> Dictation cleanup can optionally use the user's own API key for Groq, Cerebras or OpenRouter. It is off by default. To see
> it: Aere › Dictation Cleanup › Cleaned Up By. The page says what is sent and to whom before the user taps Turn On (guideline
> 5.1.2). Only the dictated text is sent, never audio, and never from password, code or card fields or in Incognito. The
> keyboard works fully without it and without a network connection. Aere sells no keys or credit.

**Website.** `website/` here and `sskarz/aere-site` have the new text on the same branch name. Publish the site when the
version with this feature ships, not before, and set the policy's effective date to that day. Until then it is a placeholder, and
`scripts/publish-website.sh` refuses to publish with it.

The screenshots and the launch video in `marketing/` still say that nothing leaves the phone. That is true by default, but
decide before the next store update whether they need "by default".
